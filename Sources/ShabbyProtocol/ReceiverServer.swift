import Foundation
import Network

public enum ReceiverFailure: Error, Equatable, Sendable {
    case configuration(CredentialLoadError)
    case listening(String)
}

public struct ReceiverStatus: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case stopped
        case starting
        case waiting
        case connected
        case error
    }

    public var phase: Phase
    public var advertisement: ReceiverAdvertisement?
    public var connectedClient: SessionInfo?
    public var lastClientError: SessionError?
    public var error: ReceiverFailure?

    public init(
        phase: Phase = .stopped,
        advertisement: ReceiverAdvertisement? = nil,
        connectedClient: SessionInfo? = nil,
        lastClientError: SessionError? = nil,
        error: ReceiverFailure? = nil
    ) {
        self.phase = phase
        self.advertisement = advertisement
        self.connectedClient = connectedClient
        self.lastClientError = lastClientError
        self.error = error
    }
}

public final class ReceiverServer {
    public var onStatusChange: ((ReceiverStatus) -> Void)?
    public var onLog: ((String) -> Void)?
    public private(set) var status = ReceiverStatus()

    private let credentials: CredentialSet
    private let serviceName: String
    private let queue = DispatchQueue(label: "dev.shabby.touchpad.receiver")
    private let queueKey = DispatchSpecificKey<UInt8>()
    private var listener: NWListener?
    private var activeChannel: SessionChannel?
    private var running = false

    public init(credentials: CredentialSet, serviceName: String? = nil) {
        self.credentials = credentials
        if let serviceName {
            self.serviceName = serviceName
        } else {
            let prefix = credentials.activeKeyID?.redactedPrefix ?? "unconfigured"
            self.serviceName = "Shabby Touchpad \(prefix)"
        }
        queue.setSpecific(key: queueKey, value: 1)
    }

    public func start() {
        queue.async { [weak self] in
            self?.startLocked()
        }
    }

    public func stop() {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            stopLocked()
        } else {
            queue.sync {
                stopLocked()
            }
        }
    }

    private func startLocked() {
        guard !running else { return }
        guard let credential = credentials.activeCredential else {
            publish(ReceiverStatus(phase: .error, error: .configuration(.missing)))
            return
        }
        running = true
        publish(ReceiverStatus(phase: .starting))
        log("starting receiver \(serviceName), protocol \(TouchpadProtocol.version), key id \(credential.keyID)")
        attemptListener(on: TouchpadProtocol.preferredPort, isPreferred: true, credential: credential)
    }

    private func stopLocked() {
        running = false
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        activeChannel?.onSessionEvent = nil
        activeChannel?.onTransportFailure = nil
        activeChannel?.onFinished = nil
        activeChannel?.cancel()
        activeChannel = nil
        if status.phase != .stopped {
            publish(ReceiverStatus(phase: .stopped))
        }
    }

    private func attemptListener(on port: UInt16?, isPreferred: Bool, credential: Credential) {
        guard running else { return }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = false
        let endpointPort = port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters, on: endpointPort)
        } catch {
            reportListeningFailure("TCP listener could not be created: \(error)")
            return
        }
        let txtRecord = BonjourTXTRecord.encode(keyID: credential.keyID)
        listener.service = NWListener.Service(
            name: serviceName,
            type: TouchpadProtocol.bonjourServiceType,
            domain: nil,
            txtRecord: txtRecord
        )
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener else { return }
            self.listenerStateChanged(state, listener: listener, isPreferred: isPreferred, credential: credential)
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    private func listenerStateChanged(
        _ state: NWListener.State,
        listener: NWListener,
        isPreferred: Bool,
        credential: Credential
    ) {
        guard running, self.listener === listener else { return }
        switch state {
        case .ready:
            guard let actualPort = listener.port?.rawValue, actualPort > 0 else {
                reportListeningFailure("listener did not expose an actual TCP port")
                return
            }
            let advertisement = ReceiverAdvertisement(
                serviceName: serviceName,
                port: actualPort,
                protocolVersion: Int(TouchpadProtocol.version),
                keyID: credential.keyID
            )
            publish(ReceiverStatus(phase: .waiting, advertisement: advertisement))
            log("advertising service=\(serviceName) type=\(TouchpadProtocol.bonjourServiceType) port=\(actualPort) protocol=\(TouchpadProtocol.version) kid=\(credential.keyID)")
        case .failed(let error):
            self.listener = nil
            listener.stateUpdateHandler = nil
            listener.newConnectionHandler = nil
            listener.cancel()
            if isPreferred, Self.isAddressInUse(error) {
                log("preferred port \(TouchpadProtocol.preferredPort) unavailable; binding another high port")
                attemptListener(on: nil, isPreferred: false, credential: credential)
            } else {
                reportListeningFailure("TCP listener failed: \(error)")
            }
        case .waiting(let error):
            if isPreferred, Self.isAddressInUse(error) {
                self.listener = nil
                listener.stateUpdateHandler = nil
                listener.newConnectionHandler = nil
                listener.cancel()
                log("preferred port \(TouchpadProtocol.preferredPort) unavailable; binding another high port")
                attemptListener(on: nil, isPreferred: false, credential: credential)
            } else {
                log("listener waiting: \(error)")
            }
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        guard running, activeChannel == nil, let credential = credentials.activeCredential else {
            connection.cancel()
            return
        }
        let session: SecureSession
        do {
            session = try SecureSession(role: .server, credential: credential)
        } catch {
            connection.cancel()
            return
        }
        var next = status
        if next.phase == .waiting {
            next.lastClientError = nil
            publish(next)
        }
        let channel = SessionChannel(
            connection: connection,
            session: session,
            queue: queue
        )
        activeChannel = channel
        channel.onSessionEvent = { [weak self] event in
            self?.handle(event, from: channel)
        }
        channel.onTransportFailure = { [weak self, weak channel] in
            self?.transportFailed(for: channel)
        }
        channel.onFinished = { [weak self, weak channel] in
            guard let self, let channel, self.activeChannel === channel else { return }
            self.activeChannel = nil
        }
        channel.start()
    }

    private func handle(_ event: SessionEvent, from channel: SessionChannel) {
        guard running, activeChannel === channel else { return }
        switch event {
        case .stateChanged(.connected(let info)):
            var next = status
            next.phase = .connected
            next.connectedClient = info
            next.lastClientError = nil
            next.error = nil
            publish(next)
            log("connected using TLS 1.3 PSK, cipher \(info.cipherSuite), protocol \(info.protocolVersion)")
        case .heartbeatSent:
            break
        case .heartbeatReceived:
            break
        case .heartbeatAcknowledged:
            break
        case .stateChanged(.failed(let error)):
            var next = status
            next.phase = next.advertisement == nil ? .error : .waiting
            next.connectedClient = nil
            next.lastClientError = error
            publish(next)
            log("rejected client session: \(error)")
        case .stateChanged:
            break
        }
    }

    private func transportFailed(for channel: SessionChannel?) {
        guard running, let channel, activeChannel === channel else { return }
        guard status.connectedClient != nil || status.phase == .connected else { return }
        var next = status
        next.phase = next.advertisement == nil ? .error : .waiting
        next.connectedClient = nil
        publish(next)
        log("client transport closed")
    }

    private func reportListeningFailure(_ detail: String) {
        running = false
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        publish(ReceiverStatus(phase: .error, error: .listening(detail)))
        log(detail)
    }

    private func publish(_ newStatus: ReceiverStatus) {
        status = newStatus
        onStatusChange?(newStatus)
    }

    private func log(_ message: String) {
        onLog?(message)
    }

    private static func isAddressInUse(_ error: NWError) -> Bool {
        if case .posix(let code) = error, code == .EADDRINUSE {
            return true
        }
        return false
    }
}
