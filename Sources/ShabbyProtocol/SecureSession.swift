import Foundation
import ShabbyTouchpadDomain

public struct SessionTiming: Equatable, Sendable {
    public static let standard = SessionTiming()

    public let heartbeatInterval: TimeInterval
    public let livenessTimeout: TimeInterval

    public init(heartbeatInterval: TimeInterval = 1, livenessTimeout: TimeInterval = 5) {
        self.heartbeatInterval = heartbeatInterval
        self.livenessTimeout = livenessTimeout
    }

    var isValid: Bool {
        heartbeatInterval.isFinite
            && livenessTimeout.isFinite
            && heartbeatInterval >= 0.05
            && livenessTimeout >= heartbeatInterval * 2
    }
}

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
    private static let maximumPendingInputRuns = 128
    private static let maximumProjectedPendingFrames = 256

    private enum PendingInput {
        case pointerMove(PointerDelta)
        case scroll(ScrollDelta)
        case leftClick(PointerClickCount)
        case rightClick
        case dragStart
        case dragEnd
    }

    public let role: SessionRole
    public private(set) var credentialKeyID: KeyID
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
    private var pendingInputs: [PendingInput] = []
    private var projectedPendingFrameCount = 0

    public convenience init(
        role: SessionRole,
        credential: Credential,
        protocolVersion: UInt8 = TouchpadProtocol.version,
        randomBytes: @escaping (Int) -> Data = SecureSession.systemRandomBytes,
        heartbeatInterval: TimeInterval = 1,
        livenessTimeout: TimeInterval = 5
    ) throws {
        try self.init(
            role: role,
            credentials: [credential],
            protocolVersion: protocolVersion,
            randomBytes: randomBytes,
            heartbeatInterval: heartbeatInterval,
            livenessTimeout: livenessTimeout
        )
    }

    public init(
        role: SessionRole,
        credentials: [Credential],
        protocolVersion: UInt8 = TouchpadProtocol.version,
        randomBytes: @escaping (Int) -> Data = SecureSession.systemRandomBytes,
        heartbeatInterval: TimeInterval = 1,
        livenessTimeout: TimeInterval = 5
    ) throws {
        guard protocolVersion == TouchpadProtocol.version,
              !credentials.isEmpty,
              role == .server || credentials.count == 1,
              Set(credentials.map(\.keyID)).count == credentials.count,
              SessionTiming(
                heartbeatInterval: heartbeatInterval,
                livenessTimeout: livenessTimeout
              ).isValid else {
            throw SessionError.internalFailure
        }
        self.role = role
        credentialKeyID = credentials[0].keyID
        self.protocolVersion = protocolVersion
        self.randomBytes = randomBytes
        self.heartbeatInterval = heartbeatInterval
        self.livenessTimeout = livenessTimeout
        do {
            tls = try TLSConnection(role: role, credentials: credentials)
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
        if case .connected = state, hasExpiredHeartbeat(at: now) {
            fail(.heartbeatTimeout, output: &output)
            appendOutbound(to: &output)
            return output
        }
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
        if hasExpiredHeartbeat(at: now) {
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

    private func hasExpiredHeartbeat(at now: TimeInterval) -> Bool {
        if let lastValidInboundAt, now - lastValidInboundAt >= livenessTimeout {
            return true
        }
        if pendingPing != nil, let lastPingSentAt, now - lastPingSentAt >= livenessTimeout {
            return true
        }
        return false
    }

    public func close() -> SessionOutput {
        var output = SessionOutput()
        switch state {
        case .closed, .failed:
            return output
        default:
            pendingInputs.removeAll(keepingCapacity: true)
            projectedPendingFrameCount = 0
            state = .closed
            output.events.append(.stateChanged(.closed))
        }
        return output
    }

    func terminate(with error: SessionError) -> SessionOutput {
        var output = SessionOutput()
        fail(error, output: &output)
        appendOutbound(to: &output)
        return output
    }

    @discardableResult
    public func enqueuePointerMove(_ delta: PointerDelta) -> SessionOutput {
        var output = SessionOutput()
        guard role == .client, case .connected = state,
              PointerMovePayload.encode(delta) != nil else {
            return output
        }
        guard delta.dx != 0 || delta.dy != 0 else { return output }
        if case .pointerMove(let accumulated)? = pendingInputs.last {
            let combined = PointerDelta(
                dx: accumulated.dx + delta.dx,
                dy: accumulated.dy + delta.dy
            )
            guard combined.isFinite else {
                fail(.internalFailure, output: &output)
                return output
            }
            pendingInputs[pendingInputs.count - 1] = .pointerMove(
                combined
            )
            let frames = projectedFrameCount(for: combined)
            let previousFrames = projectedFrameCount(for: accumulated)
            guard projectedPendingFrameCount - previousFrames + frames
                    <= Self.maximumProjectedPendingFrames else {
                fail(.internalFailure, output: &output)
                return output
            }
            projectedPendingFrameCount += frames - previousFrames
        } else {
            guard pendingInputs.count < Self.maximumPendingInputRuns,
                  projectedPendingFrameCount < Self.maximumProjectedPendingFrames else {
                fail(.internalFailure, output: &output)
                return output
            }
            pendingInputs.append(.pointerMove(delta))
            projectedPendingFrameCount += 1
        }
        return output
    }

    @discardableResult
    public func enqueueScroll(_ delta: ScrollDelta) -> SessionOutput {
        var output = SessionOutput()
        guard role == .client, case .connected = state,
              ScrollPayload.encode(delta) != nil else {
            return output
        }
        guard delta.dx != 0 || delta.dy != 0 else { return output }
        if case .scroll(let accumulated)? = pendingInputs.last {
            let combined = ScrollDelta(
                dx: accumulated.dx + delta.dx,
                dy: accumulated.dy + delta.dy
            )
            guard combined.isFinite else {
                fail(.internalFailure, output: &output)
                return output
            }
            pendingInputs[pendingInputs.count - 1] = .scroll(
                combined
            )
            let frames = projectedFrameCount(for: combined)
            let previousFrames = projectedFrameCount(for: accumulated)
            guard projectedPendingFrameCount - previousFrames + frames
                    <= Self.maximumProjectedPendingFrames else {
                fail(.internalFailure, output: &output)
                return output
            }
            projectedPendingFrameCount += frames - previousFrames
        } else {
            guard pendingInputs.count < Self.maximumPendingInputRuns,
                  projectedPendingFrameCount < Self.maximumProjectedPendingFrames else {
                fail(.internalFailure, output: &output)
                return output
            }
            pendingInputs.append(.scroll(delta))
            projectedPendingFrameCount += 1
        }
        return output
    }

    @discardableResult
    public func enqueueLeftClick(_ count: PointerClickCount) -> SessionOutput {
        enqueueBoundary(.leftClick(count))
    }

    @discardableResult
    public func enqueueRightClick() -> SessionOutput {
        enqueueBoundary(.rightClick)
    }

    @discardableResult
    public func enqueueDragStart() -> SessionOutput {
        enqueueBoundary(.dragStart)
    }

    @discardableResult
    public func enqueueDragEnd() -> SessionOutput {
        enqueueBoundary(.dragEnd)
    }

    public func flushPendingInput() -> SessionOutput {
        var output = SessionOutput()
        let inputs = pendingInputs
        pendingInputs.removeAll(keepingCapacity: true)
        projectedPendingFrameCount = 0
        guard role == .client, case .connected = state else {
            return output
        }
        for input in inputs {
            guard !isTerminal else { break }
            switch input {
            case .pointerMove(let delta):
                transmitPointerMove(delta, output: &output)
            case .scroll(let delta):
                transmitScroll(delta, output: &output)
            case .leftClick(let count):
                transmit(.leftClick, payload: PointerClickPayload.encode(count), output: &output)
            case .rightClick:
                transmit(.rightClick, payload: Data(), output: &output)
            case .dragStart:
                transmit(.dragStart, payload: Data(), output: &output)
            case .dragEnd:
                transmit(.dragEnd, payload: Data(), output: &output)
            }
        }
        appendOutbound(to: &output)
        return output
    }

    func discardPendingInput() {
        pendingInputs.removeAll(keepingCapacity: true)
        projectedPendingFrameCount = 0
    }

    public func sendPointerMove(_ delta: PointerDelta) -> SessionOutput {
        var output = flushPendingInput()
        guard role == .client, case .connected = state,
              let payload = PointerMovePayload.encode(delta) else {
            return output
        }
        transmit(.pointerMove, payload: payload, output: &output)
        appendOutbound(to: &output)
        return output
    }

    public func sendLeftClick(_ count: PointerClickCount) -> SessionOutput {
        var output = flushPendingInput()
        guard role == .client, case .connected = state else {
            return output
        }
        transmit(.leftClick, payload: PointerClickPayload.encode(count), output: &output)
        appendOutbound(to: &output)
        return output
    }

    public func sendRightClick() -> SessionOutput {
        var output = flushPendingInput()
        guard role == .client, case .connected = state else {
            return output
        }
        transmit(.rightClick, payload: Data(), output: &output)
        appendOutbound(to: &output)
        return output
    }

    public func sendScroll(_ delta: ScrollDelta) -> SessionOutput {
        var output = flushPendingInput()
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
        var output = flushPendingInput()
        guard role == .client, case .connected = state else {
            return output
        }
        transmit(type, payload: Data(), output: &output)
        appendOutbound(to: &output)
        return output
    }

    private func enqueueBoundary(_ input: PendingInput) -> SessionOutput {
        var output = SessionOutput()
        guard role == .client, case .connected = state else {
            return output
        }
        guard pendingInputs.count < Self.maximumPendingInputRuns,
              projectedPendingFrameCount < Self.maximumProjectedPendingFrames else {
            fail(.internalFailure, output: &output)
            return output
        }
        pendingInputs.append(input)
        projectedPendingFrameCount += 1
        return output
    }

    private func projectedFrameCount(for delta: PointerDelta) -> Int {
        projectedFrameCount(
            dx: delta.dx,
            dy: delta.dy,
            maximum: PointerMovePayload.maximumComponentMagnitude
        )
    }

    private func projectedFrameCount(for delta: ScrollDelta) -> Int {
        projectedFrameCount(
            dx: delta.dx,
            dy: delta.dy,
            maximum: ScrollPayload.maximumComponentMagnitude
        )
    }

    private func projectedFrameCount(dx: Double, dy: Double, maximum: Double) -> Int {
        let largest = max(abs(dx), abs(dy))
        let needed = ceil(largest / maximum)
        let limit = Double(Self.maximumProjectedPendingFrames + 1)
        return Int(min(limit, max(1, needed)))
    }

    private func transmitPointerMove(_ delta: PointerDelta, output: inout SessionOutput) {
        var remainingX = delta.dx
        var remainingY = delta.dy
        let maximum = PointerMovePayload.maximumComponentMagnitude
        while abs(remainingX) > maximum || abs(remainingY) > maximum {
            let chunk = PointerDelta(
                dx: max(-maximum, min(maximum, remainingX)),
                dy: max(-maximum, min(maximum, remainingY))
            )
            guard let payload = PointerMovePayload.encode(chunk) else {
                fail(.internalFailure, output: &output)
                return
            }
            transmit(.pointerMove, payload: payload, output: &output)
            guard !isTerminal else { return }
            remainingX -= chunk.dx
            remainingY -= chunk.dy
        }
        let remainder = PointerDelta(dx: remainingX, dy: remainingY)
        guard remainder.dx != 0 || remainder.dy != 0,
              let payload = PointerMovePayload.encode(remainder) else {
            return
        }
        transmit(.pointerMove, payload: payload, output: &output)
    }

    private func transmitScroll(_ delta: ScrollDelta, output: inout SessionOutput) {
        var remainingX = delta.dx
        var remainingY = delta.dy
        let maximum = ScrollPayload.maximumComponentMagnitude
        while abs(remainingX) > maximum || abs(remainingY) > maximum {
            let chunk = ScrollDelta(
                dx: max(-maximum, min(maximum, remainingX)),
                dy: max(-maximum, min(maximum, remainingY))
            )
            guard let payload = ScrollPayload.encode(chunk) else {
                fail(.internalFailure, output: &output)
                return
            }
            transmit(.scroll, payload: payload, output: &output)
            guard !isTerminal else { return }
            remainingX -= chunk.dx
            remainingY -= chunk.dy
        }
        let remainder = ScrollDelta(dx: remainingX, dy: remainingY)
        guard remainder.dx != 0 || remainder.dy != 0,
              let payload = ScrollPayload.encode(remainder) else {
            return
        }
        transmit(.scroll, payload: payload, output: &output)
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
        pendingInputs.removeAll(keepingCapacity: true)
        projectedPendingFrameCount = 0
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
        guard let authenticatedKeyID = tls.selectedCredentialKeyID else {
            fail(.authenticationFailed, output: &output)
            return
        }
        credentialKeyID = authenticatedKeyID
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
