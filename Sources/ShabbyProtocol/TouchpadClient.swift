import Foundation
import Network
import ShabbyTouchpadDomain

public enum ClientFailure: Error, Equatable, Sendable {
    case credentialMissing(keyID: String?)
    case authenticationFailed(SessionError)
    case protocolMismatch
    case discoveryUnavailable(DiscoveryFailure)
    case configuration(CredentialLoadError)
}

public enum ClientState: Equatable, Sendable {
    case stopped
    case notConfigured
    case searching
    case connecting(DiscoveredReceiver)
    case connected(DiscoveredReceiver, SessionInfo)
    case failed(ClientFailure)
}

public final class TouchpadClient {
    public var onStateChange: ((ClientState) -> Void)?
    public var onLog: ((String) -> Void)?
    public private(set) var state: ClientState = .stopped

    private struct ActiveAttempt {
        let candidate: DiscoveredReceiver
        let channel: SessionChannel
        let session: SecureSession
    }

    private let discovery: ReceiverDiscovering
    private let credentials: CredentialSet
    private let configurationError: CredentialLoadError?
    private let sessionTiming: SessionTiming
    private let clock: () -> TimeInterval
    private let queue = DispatchQueue(label: "dev.shabby.touchpad.client")
    private var running = false
    private var snapshot = DiscoverySnapshot()
    private var active: ActiveAttempt?
    private var blockedFingerprints: [String: ClientFailure] = [:]
    private var transportSkip: Set<String> = []
    private var retryWorkItem: DispatchWorkItem?
    private var pathMonitor: NWPathMonitor?
    private var lastPathSignature: String?

    public init(
        credentials: CredentialSet,
        configurationError: CredentialLoadError? = nil,
        discovery: ReceiverDiscovering = BonjourReceiverDiscovery(),
        sessionTiming: SessionTiming = .standard,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.credentials = credentials
        self.configurationError = configurationError
        self.discovery = discovery
        self.sessionTiming = sessionTiming
        self.clock = clock
        discovery.onSnapshot = { [weak self] snapshot in
            self?.queue.async { self?.receive(snapshot) }
        }
        discovery.onFailure = { [weak self] failure in
            self?.queue.async { self?.discoveryFailed(failure) }
        }
    }

    public func start() {
        queue.async { [weak self] in
            self?.startLocked()
        }
    }

    public func stop() {
        queue.async { [weak self] in
            self?.stopLocked()
        }
    }

    public func retry() {
        queue.async { [weak self] in
            guard let self, self.running, self.active == nil, self.configurationError == nil else { return }
            self.blockedFingerprints.removeAll()
            self.transportSkip.removeAll()
            self.retryWorkItem?.cancel()
            self.retryWorkItem = nil
            self.setState(.searching)
            self.evaluateLocked()
        }
    }

    public func movePointer(by delta: PointerDelta) {
        queue.async { [weak self] in
            guard let self, self.running,
                  let current = self.active,
                  current.session.isConnected else {
                return
            }
            current.channel.sendPointerMove(delta)
        }
    }

    public func leftClick(_ count: PointerClickCount) {
        queue.async { [weak self] in
            guard let self, self.running,
                  let current = self.active,
                  current.session.isConnected else {
                return
            }
            current.channel.sendLeftClick(count)
        }
    }

    public func rightClick() {
        queue.async { [weak self] in
            guard let self, self.running,
                  let current = self.active,
                  current.session.isConnected else {
                return
            }
            current.channel.sendRightClick()
        }
    }

    public func scroll(by delta: ScrollDelta) {
        queue.async { [weak self] in
            guard let self, self.running,
                  let current = self.active,
                  current.session.isConnected else {
                return
            }
            current.channel.sendScroll(delta)
        }
    }

    public func beginDrag() {
        queue.async { [weak self] in
            guard let self, self.running,
                  let current = self.active,
                  current.session.isConnected else {
                return
            }
            current.channel.sendDragStart()
        }
    }

    public func endDrag() {
        queue.async { [weak self] in
            guard let self, self.running,
                  let current = self.active,
                  current.session.isConnected else {
                return
            }
            current.channel.sendDragEnd()
        }
    }

    private func startLocked() {
        guard !running else { return }
        running = true
        blockedFingerprints.removeAll()
        transportSkip.removeAll()
        snapshot = DiscoverySnapshot()
        lastPathSignature = nil
        if let configurationError {
            if configurationError == .missing {
                setState(.notConfigured)
                log("no preset credentials; discovery is disabled")
            } else {
                setState(.failed(.configuration(configurationError)))
                log("invalid preset credential configuration: \(configurationError)")
            }
            return
        }
        guard !credentials.isEmpty else {
            setState(.notConfigured)
            log("no preset credentials; discovery is disabled")
            return
        }
        setState(.searching)
        log("searching via Bonjour \(TouchpadProtocol.bonjourServiceType)")
        discovery.start()
        startPathMonitorLocked()
    }

    private func stopLocked() {
        guard running else { return }
        running = false
        retryWorkItem?.cancel()
        retryWorkItem = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        lastPathSignature = nil
        active?.channel.onSessionEvent = nil
        active?.channel.onTransportFailure = nil
        active?.channel.onFinished = nil
        active?.channel.cancel()
        active = nil
        blockedFingerprints.removeAll()
        transportSkip.removeAll()
        snapshot = DiscoverySnapshot()
        discovery.stop()
        setState(.stopped)
    }

    private func receive(_ newSnapshot: DiscoverySnapshot) {
        guard running, !credentials.isEmpty else { return }
        snapshot = newSnapshot
        let advertised = Set(newSnapshot.candidates.map(fingerprint))
        let stillAdvertised = blockedFingerprints.filter { advertised.contains($0.key) }
        if stillAdvertised.count != blockedFingerprints.count {
            blockedFingerprints = stillAdvertised
            transportSkip.removeAll()
        }
        if active == nil {
            evaluateLocked()
        }
    }

    private func discoveryFailed(_ failure: DiscoveryFailure) {
        guard running, active == nil else { return }
        setState(.failed(.discoveryUnavailable(failure)))
        log("Bonjour discovery unavailable: \(failure)")
    }

    private func evaluateLocked() {
        guard running, active == nil, !credentials.isEmpty else { return }
        let candidates = snapshot.candidates
        if candidates.isEmpty {
            if !snapshot.rejected.isEmpty {
                setState(.failed(.protocolMismatch))
                log("ignored incompatible receiver advertisements: \(snapshot.rejected.count)")
            } else if case .failed(.discoveryUnavailable) = state {
                return
            } else {
                setState(.searching)
            }
            return
        }
        let matching = candidates.filter { credentials.matching(keyID: $0.keyID) != nil }
        guard !matching.isEmpty else {
            let advertised = candidates[0].keyID.rawValue
            setState(.failed(.credentialMissing(keyID: advertised)))
            log("receiver \(candidates[0].name) advertises key id \(advertised), which is not preset")
            return
        }
        let eligible = matching.filter {
            let ident = fingerprint($0)
            return blockedFingerprints[ident] == nil && !transportSkip.contains(ident)
        }
        if let candidate = eligible.first {
            connectLocked(to: candidate)
            return
        }
        if matching.contains(where: { blockedFingerprints[fingerprint($0)] == nil && transportSkip.contains(fingerprint($0)) }) {
            setState(.searching)
            scheduleRetryLocked()
            return
        }
        if let failure = matching.compactMap({ blockedFingerprints[fingerprint($0)] }).first {
            setState(.failed(failure))
            return
        }
        setState(.searching)
    }

    private func connectLocked(to candidate: DiscoveredReceiver) {
        guard running, active == nil,
              let credential = credentials.matching(keyID: candidate.keyID),
              let port = NWEndpoint.Port(rawValue: candidate.port) else {
            return
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = false
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(candidate.hostName), port: port)
        let connection = NWConnection(to: endpoint, using: parameters)
        let session: SecureSession
        do {
            session = try SecureSession(
                role: .client,
                credential: credential,
                heartbeatInterval: sessionTiming.heartbeatInterval,
                livenessTimeout: sessionTiming.livenessTimeout
            )
        } catch {
            setState(.failed(.authenticationFailed(.internalFailure)))
            return
        }
        let channel = SessionChannel(
            transport: NetworkSessionTransport(connection: connection),
            session: session,
            queue: queue,
            connectionTimeout: 4,
            timing: sessionTiming,
            clock: clock
        )
        active = ActiveAttempt(candidate: candidate, channel: channel, session: session)
        setState(.connecting(candidate))
        log("discovered receiver \(candidate.name) at \(candidate.hostName):\(candidate.port) protocol \(candidate.protocolVersion) key id \(candidate.keyID); authenticating")
        channel.onSessionEvent = { [weak self, weak channel] event in
            guard let self, let channel else { return }
            self.handle(event, from: channel)
        }
        channel.onTransportFailure = { [weak self, weak channel] in
            guard let self, let channel else { return }
            self.transportFailed(for: channel)
        }
        channel.onFinished = { [weak self, weak channel] in
            guard let self, let channel else { return }
            self.channelFinished(channel)
        }
        channel.start()
    }

    private func handle(_ event: SessionEvent, from channel: SessionChannel) {
        guard running, let current = active, current.channel === channel else { return }
        switch event {
        case .stateChanged(.connected(let info)):
            transportSkip.removeAll()
            setState(.connected(current.candidate, info))
            log("connected to \(current.candidate.name) with \(info.tlsVersion) \(info.cipherSuite), protocol \(info.protocolVersion), key id \(info.keyID)")
        case .stateChanged(.failed(let error)):
            sessionFailed(error, for: current)
        default:
            break
        }
    }

    private func sessionFailed(_ error: SessionError, for current: ActiveAttempt) {
        let failure: ClientFailure
        switch error {
        case .transportClosed, .heartbeatTimeout:
            transportFailed(for: current.channel)
            return
        case .authenticationFailed, .integrityFailure, .missingCredential:
            failure = .authenticationFailed(error)
            setState(.failed(failure))
            log("authentication failed for \(current.candidate.name): \(error)")
        case .protocolMismatch, .unexpectedMessage, .malformedFrame, .unsupportedProtocolVersion:
            failure = .protocolMismatch
            setState(.failed(failure))
            log("receiver \(current.candidate.name) failed protocol negotiation: \(error)")
        default:
            failure = .authenticationFailed(error)
            setState(.failed(failure))
            log("session rejected for \(current.candidate.name): \(error)")
        }
        blockedFingerprints[fingerprint(current.candidate)] = failure
    }

    private func transportFailed(for channel: SessionChannel) {
        guard running, let current = active, current.channel === channel else { return }
        active = nil
        transportSkip.insert(fingerprint(current.candidate))
        if case .connected = state {
            log("connection to \(current.candidate.name) was interrupted; searching again")
        }
        evaluateLocked()
    }

    private func channelFinished(_ channel: SessionChannel) {
        guard let current = active, current.channel === channel else { return }
        active = nil
        if running {
            evaluateLocked()
        }
    }

    private func scheduleRetryLocked() {
        guard running, retryWorkItem == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.retryWorkItem = nil
            guard self.running, self.active == nil else { return }
            self.transportSkip.removeAll()
            self.evaluateLocked()
        }
        retryWorkItem = work
        queue.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func startPathMonitorLocked() {
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            let interfaces = path.availableInterfaces.map(\.name).sorted().joined(separator: ",")
            let signature = "\(available)|\(interfaces)"
            self?.queue.async {
                self?.pathChanged(available: available, signature: signature)
            }
        }
        monitor.start(queue: DispatchQueue(label: "dev.shabby.touchpad.path"))
    }

    private func pathChanged(available: Bool, signature: String) {
        guard running else { return }
        let previous = lastPathSignature
        lastPathSignature = signature
        if previous != nil, previous != signature {
            blockedFingerprints.removeAll()
            transportSkip.removeAll()
            retryWorkItem?.cancel()
            retryWorkItem = nil
            if let current = active {
                current.channel.onSessionEvent = nil
                current.channel.onTransportFailure = nil
                current.channel.onFinished = nil
                current.channel.cancel()
                active = nil
            }
            setState(available ? .searching : .failed(.discoveryUnavailable(.networkUnavailable)))
            if available {
                evaluateLocked()
            }
            return
        }
        if !available, active == nil {
            setState(.failed(.discoveryUnavailable(.networkUnavailable)))
        }
    }

    private func setState(_ newState: ClientState) {
        guard state != newState else { return }
        state = newState
        onStateChange?(newState)
    }

    private func log(_ message: String) {
        onLog?(message)
    }

    private func fingerprint(_ candidate: DiscoveredReceiver) -> String {
        "\(candidate.hostName)|\(candidate.port)|\(candidate.keyID.rawValue)"
    }
}
