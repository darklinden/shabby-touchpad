import Foundation
import ShabbyTouchpadDomain

public struct SessionInfo: Equatable, Sendable {
    public let keyID: KeyID
    public let protocolVersion: UInt8
    public let tlsVersion: String
    public let cipherSuite: String
    public let serverNonce: Data
}

public enum SessionState: Equatable, Sendable {
    case handshakingTLS
    case negotiatingProtocol
    case connected(SessionInfo)
    case failed(SessionError)
    case closed
}

public enum SessionEvent: Equatable, Sendable {
    case stateChanged(SessionState)
    case heartbeatSent(UInt64)
    case heartbeatReceived(UInt64)
    case heartbeatAcknowledged(UInt64)
    case pointerMoved(PointerDelta)
    case leftClick(PointerClickCount)
    case rightClick
    case scroll(ScrollDelta)
    case dragStarted
    case dragEnded
}

public struct SessionOutput: Sendable {
    public var ciphertext: [Data] = []
    public var events: [SessionEvent] = []

    public init() {}
}

public final class SecureSession {
    public let role: SessionRole
    public let credentialKeyID: KeyID
    public let protocolVersion: UInt8
    public private(set) var state: SessionState = .handshakingTLS

    private let tls: TLSConnection
    private let randomBytes: (Int) -> Data
    private let heartbeatInterval: TimeInterval
    private let livenessTimeout: TimeInterval
    private var decoder = FrameDecoder()
    private var started = false
    private var pendingInitialHeader = Data()
    private var initialRecordInspected = false
    private var outboundSequence: UInt64 = 0
    private var expectedInboundSequence: UInt64 = 0
    private var clientNonce: Data?
    private var serverNonce: Data?
    private var nextHeartbeat: UInt64 = 0
    private var pendingPing: UInt64?
    private var lastPingSentAt: TimeInterval?
    private var nextPingAt: TimeInterval?
    private var lastValidInboundAt: TimeInterval?

    public init(
        role: SessionRole,
        credential: Credential,
        protocolVersion: UInt8 = TouchpadProtocol.version,
        randomBytes: @escaping (Int) -> Data = SecureSession.systemRandomBytes,
        heartbeatInterval: TimeInterval = 1,
        livenessTimeout: TimeInterval = 5
    ) throws {
        guard protocolVersion == TouchpadProtocol.version,
              heartbeatInterval > 0,
              livenessTimeout > heartbeatInterval else {
            throw SessionError.internalFailure
        }
        self.role = role
        credentialKeyID = credential.keyID
        self.protocolVersion = protocolVersion
        self.randomBytes = randomBytes
        self.heartbeatInterval = heartbeatInterval
        self.livenessTimeout = livenessTimeout
        do {
            tls = try TLSConnection(role: role, credential: credential)
        } catch {
            throw SessionError.internalFailure
        }
    }

    public static func systemRandomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        var bytes = Data(capacity: count)
        for _ in 0..<count {
            bytes.append(UInt8.random(in: UInt8.min...UInt8.max, using: &generator))
        }
        return bytes
    }

    public var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    public var canSendApplicationData: Bool {
        isConnected
    }

    public var diagnostic: String {
        tls.diagnostic
    }

    public func start(at now: TimeInterval = 0) -> SessionOutput {
        var output = SessionOutput()
        guard !started else { return output }
        started = true
        pumpHandshake(at: now, output: &output)
        appendOutbound(to: &output)
        return output
    }

    public func receive(_ ciphertext: Data, at now: TimeInterval) -> SessionOutput {
        var output = SessionOutput()
        if !started {
            started = true
            pumpHandshake(at: now, output: &output)
            appendOutbound(to: &output)
        }
        guard !isTerminal, !ciphertext.isEmpty else { return output }
        var inbound = ciphertext
        if !tls.isHandshakeComplete, !initialRecordInspected {
            pendingInitialHeader.append(ciphertext)
            guard pendingInitialHeader.count >= 5 else { return output }
            inbound = pendingInitialHeader
            pendingInitialHeader.removeAll(keepingCapacity: true)
            initialRecordInspected = true
            let header = [UInt8](inbound.prefix(5))
            let length = Int(header[3]) << 8 | Int(header[4])
            let validVersion = header[1] == 3 && header[2] <= 4
            if validVersion, header[0] == 0x17, length <= 16_640 {
                fail(.unauthenticatedApplicationData, output: &output)
                appendOutbound(to: &output)
                return output
            }
        }
        do {
            try tls.feed(inbound)
        } catch let error as SessionError {
            fail(error, output: &output)
            appendOutbound(to: &output)
            return output
        } catch {
            fail(.internalFailure, output: &output)
            appendOutbound(to: &output)
            return output
        }
        if !tls.isHandshakeComplete {
            pumpHandshake(at: now, output: &output)
        }
        if tls.isHandshakeComplete, !isTerminal {
            processPlaintext(at: now, output: &output)
        }
        appendOutbound(to: &output)
        return output
    }

    public func tick(at now: TimeInterval) -> SessionOutput {
        var output = SessionOutput()
        guard case .connected = state else { return output }
        if let lastValidInboundAt, now - lastValidInboundAt >= livenessTimeout {
            fail(.heartbeatTimeout, output: &output)
            appendOutbound(to: &output)
            return output
        }
        if pendingPing != nil, let lastPingSentAt, now - lastPingSentAt >= livenessTimeout {
            fail(.heartbeatTimeout, output: &output)
            appendOutbound(to: &output)
            return output
        }
        if pendingPing == nil, let nextPingAt, now >= nextPingAt {
            sendPing(at: now, output: &output)
        }
        appendOutbound(to: &output)
        return output
    }

    public func close() -> SessionOutput {
        var output = SessionOutput()
        switch state {
        case .closed, .failed:
            return output
        default:
            state = .closed
            output.events.append(.stateChanged(.closed))
        }
        return output
    }

    public func sendPointerMove(_ delta: PointerDelta) -> SessionOutput {
        var output = SessionOutput()
        guard role == .client, case .connected = state,
              let payload = PointerMovePayload.encode(delta) else {
            return output
        }
        transmit(.pointerMove, payload: payload, output: &output)
        appendOutbound(to: &output)
        return output
    }

    public func sendLeftClick(_ count: PointerClickCount) -> SessionOutput {
        var output = SessionOutput()
        guard role == .client, case .connected = state else {
            return output
        }
        transmit(.leftClick, payload: PointerClickPayload.encode(count), output: &output)
        appendOutbound(to: &output)
        return output
    }

    public func sendRightClick() -> SessionOutput {
        var output = SessionOutput()
        guard role == .client, case .connected = state else {
            return output
        }
        transmit(.rightClick, payload: Data(), output: &output)
        appendOutbound(to: &output)
        return output
    }

    public func sendScroll(_ delta: ScrollDelta) -> SessionOutput {
        var output = SessionOutput()
        guard role == .client, case .connected = state,
              let payload = ScrollPayload.encode(delta) else {
            return output
        }
        transmit(.scroll, payload: payload, output: &output)
        appendOutbound(to: &output)
        return output
    }

    public func sendDragStart() -> SessionOutput {
        sendDragBoundary(.dragStart)
    }

    public func sendDragEnd() -> SessionOutput {
        sendDragBoundary(.dragEnd)
    }

    private func sendDragBoundary(_ type: WireMessageType) -> SessionOutput {
        var output = SessionOutput()
        guard role == .client, case .connected = state else {
            return output
        }
        transmit(type, payload: Data(), output: &output)
        appendOutbound(to: &output)
        return output
    }

    private var isTerminal: Bool {
        switch state {
        case .failed, .closed:
            return true
        default:
            return false
        }
    }

    private func fail(_ error: SessionError, output: inout SessionOutput) {
        guard !isTerminal else { return }
        state = .failed(error)
        output.events.append(.stateChanged(state))
    }

    private func appendOutbound(to output: inout SessionOutput) {
        output.ciphertext.append(contentsOf: tls.drainOutbound())
    }

    private func pumpHandshake(at now: TimeInterval, output: inout SessionOutput) {
        while !tls.isHandshakeComplete, !isTerminal {
            do {
                if try tls.handshake() {
                    onTLSReady(at: now, output: &output)
                } else {
                    break
                }
            } catch let error as SessionError {
                fail(error, output: &output)
            } catch {
                fail(.internalFailure, output: &output)
            }
        }
    }

    private func onTLSReady(at now: TimeInterval, output: inout SessionOutput) {
        guard tls.cipherName == "TLS_AES_256_GCM_SHA384" else {
            fail(.protocolMismatch, output: &output)
            return
        }
        state = .negotiatingProtocol
        output.events.append(.stateChanged(state))
        guard role == .client else { return }
        let nonce = randomBytes(32)
        guard nonce.count == 32 else {
            fail(.internalFailure, output: &output)
            return
        }
        clientNonce = nonce
        var payload = Data()
        let identity = Array(credentialKeyID.rawValue.utf8)
        payload.append(UInt8(identity.count))
        payload.append(contentsOf: identity)
        payload.append(nonce)
        transmit(.clientHello, payload: payload, output: &output)
    }

    private func processPlaintext(at now: TimeInterval, output: inout SessionOutput) {
        while !isTerminal {
            do {
                guard let plaintext = try tls.readPlaintext() else { return }
                try decoder.append(plaintext)
                while !isTerminal, let envelope = try decoder.next() {
                    try handle(envelope, at: now, output: &output)
                }
            } catch let error as SessionError {
                fail(error, output: &output)
                return
            } catch {
                fail(.malformedFrame, output: &output)
                return
            }
        }
    }

    private func handle(_ envelope: WireEnvelope, at now: TimeInterval, output: inout SessionOutput) throws {
        guard envelope.version == protocolVersion else {
            throw SessionError.unsupportedProtocolVersion(envelope.version)
        }
        guard envelope.sequence == expectedInboundSequence else {
            throw SessionError.replayedMessage
        }
        expectedInboundSequence &+= 1

        switch state {
        case .negotiatingProtocol:
            if role == .server {
                guard envelope.type == WireMessageType.clientHello.rawValue else {
                    throw SessionError.unexpectedMessage
                }
                let hello = try parseClientHello(envelope.payload)
                guard hello.keyID == credentialKeyID else {
                    throw SessionError.authenticationFailed
                }
                let nonce = randomBytes(32)
                guard nonce.count == 32 else {
                    throw SessionError.internalFailure
                }
                clientNonce = hello.nonce
                serverNonce = nonce
                var payload = Data()
                let identity = Array(credentialKeyID.rawValue.utf8)
                payload.append(UInt8(identity.count))
                payload.append(contentsOf: identity)
                payload.append(hello.nonce)
                payload.append(nonce)
                transmit(.serverHello, payload: payload, output: &output)
                guard !isTerminal else { return }
                markConnected(at: now, output: &output)
            } else {
                guard envelope.type == WireMessageType.serverHello.rawValue else {
                    throw SessionError.unexpectedMessage
                }
                let hello = try parseServerHello(envelope.payload)
                guard hello.keyID == credentialKeyID,
                      let expectedClientNonce = clientNonce,
                      hello.clientNonce == expectedClientNonce else {
                    throw SessionError.authenticationFailed
                }
                serverNonce = hello.serverNonce
                markConnected(at: now, output: &output)
                guard !isTerminal else { return }
                sendPing(at: now, output: &output)
            }
        case .connected:
            switch envelope.type {
            case WireMessageType.ping.rawValue:
                let counter = try parseHeartbeat(envelope.payload)
                lastValidInboundAt = now
                transmit(.pong, payload: envelope.payload, output: &output)
                guard !isTerminal else { return }
                output.events.append(.heartbeatReceived(counter))
            case WireMessageType.pong.rawValue:
                let counter = try parseHeartbeat(envelope.payload)
                guard pendingPing == counter else {
                    throw SessionError.heartbeatMismatch
                }
                pendingPing = nil
                lastValidInboundAt = now
                output.events.append(.heartbeatAcknowledged(counter))
            case WireMessageType.pointerMove.rawValue:
                guard role == .server else {
                    throw SessionError.unexpectedMessage
                }
                let delta = try PointerMovePayload.decode(envelope.payload)
                output.events.append(.pointerMoved(delta))
            case WireMessageType.leftClick.rawValue:
                guard role == .server else {
                    throw SessionError.unexpectedMessage
                }
                let count = try PointerClickPayload.decode(envelope.payload)
                output.events.append(.leftClick(count))
            case WireMessageType.rightClick.rawValue:
                guard role == .server else {
                    throw SessionError.unexpectedMessage
                }
                guard envelope.payload.isEmpty else {
                    throw SessionError.malformedFrame
                }
                output.events.append(.rightClick)
            case WireMessageType.scroll.rawValue:
                guard role == .server else {
                    throw SessionError.unexpectedMessage
                }
                let delta = try ScrollPayload.decode(envelope.payload)
                output.events.append(.scroll(delta))
            case WireMessageType.dragStart.rawValue:
                guard role == .server else {
                    throw SessionError.unexpectedMessage
                }
                guard envelope.payload.isEmpty else {
                    throw SessionError.malformedFrame
                }
                output.events.append(.dragStarted)
            case WireMessageType.dragEnd.rawValue:
                guard role == .server else {
                    throw SessionError.unexpectedMessage
                }
                guard envelope.payload.isEmpty else {
                    throw SessionError.malformedFrame
                }
                output.events.append(.dragEnded)
            default:
                throw SessionError.unexpectedMessage
            }
        default:
            throw SessionError.unexpectedMessage
        }
    }

    private func markConnected(at now: TimeInterval, output: inout SessionOutput) {
        guard let serverNonce else {
            fail(.internalFailure, output: &output)
            return
        }
        let info = SessionInfo(
            keyID: credentialKeyID,
            protocolVersion: protocolVersion,
            tlsVersion: "TLSv1.3",
            cipherSuite: tls.cipherName,
            serverNonce: serverNonce
        )
        state = .connected(info)
        lastValidInboundAt = now
        nextPingAt = now + heartbeatInterval
        output.events.append(.stateChanged(state))
    }

    private func sendPing(at now: TimeInterval, output: inout SessionOutput) {
        let counter = nextHeartbeat
        var payload = Data()
        payload.appendBigEndian(counter)
        transmit(.ping, payload: payload, output: &output)
        guard !isTerminal else { return }
        pendingPing = counter
        nextHeartbeat &+= 1
        lastPingSentAt = now
        nextPingAt = now + heartbeatInterval
        output.events.append(.heartbeatSent(counter))
    }

    private func transmit(_ type: WireMessageType, payload: Data, output: inout SessionOutput) {
        do {
            let envelope = WireEnvelope(
                version: protocolVersion,
                type: type,
                sequence: outboundSequence,
                payload: payload
            )
            let encoded = try envelope.encoded()
            try tls.writePlaintext(encoded)
            outboundSequence &+= 1
        } catch let error as SessionError {
            fail(error, output: &output)
        } catch {
            fail(.internalFailure, output: &output)
        }
    }

    private func parseClientHello(_ payload: Data) throws -> (keyID: KeyID, nonce: Data) {
        let parsed = try parseIdentityAndNonce(payload, expectedNonceCount: 1)
        return (parsed.keyID, parsed.nonces[0])
    }

    private func parseServerHello(_ payload: Data) throws -> (keyID: KeyID, clientNonce: Data, serverNonce: Data) {
        let parsed = try parseIdentityAndNonce(payload, expectedNonceCount: 2)
        return (parsed.keyID, parsed.nonces[0], parsed.nonces[1])
    }

    private func parseIdentityAndNonce(_ payload: Data, expectedNonceCount: Int) throws -> (keyID: KeyID, nonces: [Data]) {
        let bytes = Array(payload)
        guard let first = bytes.first else { throw SessionError.malformedFrame }
        let identityLength = Int(first)
        let nonceBytes = expectedNonceCount * 32
        guard identityLength > 0, bytes.count == 1 + identityLength + nonceBytes else {
            throw SessionError.malformedFrame
        }
        let identityBytes = Data(bytes[1..<(1 + identityLength)])
        guard let identityString = String(data: identityBytes, encoding: .utf8),
              let keyID = try? KeyID(identityString) else {
            throw SessionError.malformedFrame
        }
        var nonces: [Data] = []
        for index in 0..<expectedNonceCount {
            let start = 1 + identityLength + index * 32
            nonces.append(Data(bytes[start..<(start + 32)]))
        }
        return (keyID, nonces)
    }

    private func parseHeartbeat(_ payload: Data) throws -> UInt64 {
        guard payload.count == 8 else { throw SessionError.malformedFrame }
        return payload.readBigEndianUInt64(at: payload.startIndex)
    }
}
