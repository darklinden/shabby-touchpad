import Foundation
import Network
import ShabbyTouchpadDomain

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
        case injectionUnavailable(PointerInjectionFailure)
        case error
    }

    public var phase: Phase
    public var advertisement: ReceiverAdvertisement?
    public var connectedClient: SessionInfo?
    public var lastClientError: SessionError?
    public var error: ReceiverFailure?
    public var injectionAvailability: PointerInjectionAvailability

    public init(
        phase: Phase = .stopped,
        advertisement: ReceiverAdvertisement? = nil,
        connectedClient: SessionInfo? = nil,
        lastClientError: SessionError? = nil,
        error: ReceiverFailure? = nil,
        injectionAvailability: PointerInjectionAvailability = .available
    ) {
        self.phase = phase
        self.advertisement = advertisement
        self.connectedClient = connectedClient
        self.lastClientError = lastClientError
        self.error = error
        self.injectionAvailability = injectionAvailability
    }
}

public final class ReceiverServer {
    private enum HeldButton {
        case left(PointerClickCount)
        case dragLeft(PointerClickCount)
        case releasingDragLeft(PointerClickCount)
        case right
    }

    public var onStatusChange: ((ReceiverStatus) -> Void)?
    public var onLog: ((String) -> Void)?
    public private(set) var status = ReceiverStatus()

    private var credentials: CredentialSet
    private let serviceName: String
    private let pointerInjector: PointerInjecting
    private let queue = DispatchQueue(label: "dev.shabby.touchpad.receiver")
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let sessionTiming: SessionTiming
    private let clock: () -> TimeInterval
    private var listener: NWListener?
    private var activeChannel: SessionChannel?
    private var availabilityTimer: DispatchSourceTimer?
    private var pointerAccumulator = PointerMotionAccumulator()
    private var scrollAccumulator = ScrollMotionAccumulator()
    private var heldButton: HeldButton?
    private var ignoresMotionUntilDragEnd = false
    private var observedInjectionAvailability: PointerInjectionAvailability
    private var injectionRejection: PointerInjectionFailure?
    private var running = false

    public init(
        credentials: CredentialSet,
        serviceName: String? = nil,
        pointerInjector: PointerInjecting,
        sessionTiming: SessionTiming = .standard,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.credentials = credentials
        self.pointerInjector = pointerInjector
        self.sessionTiming = sessionTiming
        self.clock = clock
        observedInjectionAvailability = pointerInjector.availability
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

    @discardableResult
    public func stop() -> Bool {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return stopLocked()
        } else {
            return queue.sync {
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
        let actual = pointerInjector.availability
        observedInjectionAvailability = actual
        if attemptReleaseHeldButtonLocked() {
            injectionRejection = nil
        }
        let availability = reportedAvailabilityLocked(actual: actual)
        pointerAccumulator.reset()
        scrollAccumulator.reset()
        ignoresMotionUntilDragEnd = false
        running = true
        publish(ReceiverStatus(phase: .starting, injectionAvailability: availability))
        log("starting receiver \(serviceName), protocol \(TouchpadProtocol.version), key id \(credential.keyID)")
        startAvailabilityTimerLocked()
        attemptListener(on: TouchpadProtocol.preferredPort, isPreferred: true)
    }

    @discardableResult
    public func updateCredentials(_ updated: CredentialSet) -> Bool {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return updateCredentialsLocked(updated)
        }
        return queue.sync {
            updateCredentialsLocked(updated)
        }
    }

    @discardableResult
    public func deactivateCredential(_ keyID: KeyID) -> Bool {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return deactivateCredentialLocked(keyID)
        }
        return queue.sync {
            deactivateCredentialLocked(keyID)
        }
    }

    private func updateCredentialsLocked(_ updated: CredentialSet) -> Bool {
        guard let active = updated.activeCredential, !updated.entries.isEmpty else {
            return false
        }
        credentials = updated
        if running, let listener {
            listener.service = makeService(activeKeyID: active.keyID)
            if let current = status.advertisement {
                var next = status
                next.advertisement = ReceiverAdvertisement(
                    serviceName: current.serviceName,
                    port: current.port,
                    protocolVersion: current.protocolVersion,
                    keyID: active.keyID
                )
                publish(next)
            }
        }
        log("credential configuration updated: advertising key id \(active.keyID), enabled \(updated.entries.count) credential(s)")
        if let channel = activeChannel {
            if let connectedKeyID = status.connectedClient?.keyID {
                if updated.matching(keyID: connectedKeyID) == nil {
                    log("terminating session authenticated with disabled key id \(connectedKeyID)")
                    channel.terminate(with: .authenticationFailed)
                }
            }
        }
        return true
    }

    private func deactivateCredentialLocked(_ keyID: KeyID) -> Bool {
        guard credentials.matching(keyID: keyID) != nil else { return false }
        let remaining = credentials.entries.filter { $0.keyID != keyID }
        guard !remaining.isEmpty else { return false }
        let activeKeyID = credentials.activeKeyID == keyID ? remaining[0].keyID : credentials.activeKeyID
        do {
            let updated = try CredentialSet(entries: remaining, activeKeyID: activeKeyID)
            log("deactivating public key id \(keyID)")
            return updateCredentialsLocked(updated)
        } catch {
            return false
        }
    }

    @discardableResult
    private func stopLocked() -> Bool {
        _ = attemptReleaseHeldButtonLocked()
        running = false
        stopAvailabilityTimerLocked()
        pointerAccumulator.reset()
        scrollAccumulator.reset()
        ignoresMotionUntilDragEnd = false
        if heldButton == nil {
            injectionRejection = nil
        }
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        activeChannel?.onSessionEvent = nil
        activeChannel?.onTransportFailure = nil
        activeChannel?.onFinished = nil
        activeChannel?.cancel()
        activeChannel = nil
        let actual = pointerInjector.availability
        observedInjectionAvailability = actual
        let next = ReceiverStatus(
            phase: .stopped,
            injectionAvailability: reportedAvailabilityLocked(actual: actual)
        )
        if next != status {
            publish(next)
        }
        return heldButton == nil
    }

    private func startAvailabilityTimerLocked() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(200), repeating: .milliseconds(200), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            self?.refreshInjectionAvailabilityLocked()
        }
        availabilityTimer = timer
        timer.resume()
    }

    private func stopAvailabilityTimerLocked() {
        availabilityTimer?.cancel()
        availabilityTimer = nil
    }

    private func attemptListener(on port: UInt16?, isPreferred: Bool) {
        guard running, let credential = credentials.activeCredential else { return }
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
        listener.service = makeService(activeKeyID: credential.keyID)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener else { return }
            self.listenerStateChanged(state, listener: listener, isPreferred: isPreferred)
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    private func listenerStateChanged(
        _ state: NWListener.State,
        listener: NWListener,
        isPreferred: Bool
    ) {
        guard running, self.listener === listener else { return }
        switch state {
        case .ready:
            guard let credential = credentials.activeCredential,
                  let actualPort = listener.port?.rawValue, actualPort > 0 else {
                reportListeningFailure("listener did not expose an actual TCP port")
                return
            }
            let advertisement = ReceiverAdvertisement(
                serviceName: serviceName,
                port: actualPort,
                protocolVersion: Int(TouchpadProtocol.version),
                keyID: credential.keyID
            )
            let actual = pointerInjector.availability
            observedInjectionAvailability = actual
            let availability = reportedAvailabilityLocked(actual: actual)
            publish(
                ReceiverStatus(
                    phase: .waiting,
                    advertisement: advertisement,
                    injectionAvailability: availability
                )
            )
            log("advertising service=\(serviceName) type=\(TouchpadProtocol.bonjourServiceType) port=\(actualPort) protocol=\(TouchpadProtocol.version) kid=\(credential.keyID)")
        case .failed(let error):
            self.listener = nil
            listener.stateUpdateHandler = nil
            listener.newConnectionHandler = nil
            listener.cancel()
            if isPreferred, Self.isAddressInUse(error) {
                log("preferred port \(TouchpadProtocol.preferredPort) unavailable; binding another high port")
                attemptListener(on: nil, isPreferred: false)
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
                attemptListener(on: nil, isPreferred: false)
            } else {
                log("listener waiting: \(error)")
            }
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        acceptLocked(transport: NetworkSessionTransport(connection: connection))
    }

    func acceptTransport(_ transport: any SessionTransport) {
        queue.async { [weak self] in
            self?.acceptLocked(transport: transport)
        }
    }

    private func acceptLocked(transport: any SessionTransport) {
        let enabled = credentials.entries
        guard running, activeChannel == nil, credentials.activeCredential != nil, !enabled.isEmpty else {
            transport.cancel()
            return
        }
        let session: SecureSession
        do {
            session = try SecureSession(
                role: .server,
                credentials: enabled,
                heartbeatInterval: sessionTiming.heartbeatInterval,
                livenessTimeout: sessionTiming.livenessTimeout
            )
        } catch {
            transport.cancel()
            return
        }
        var next = status
        if next.phase == .waiting {
            next.lastClientError = nil
            publish(next)
        }
        let channel = SessionChannel(
            transport: transport,
            session: session,
            queue: queue,
            timing: sessionTiming,
            clock: clock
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
            guard credentials.matching(keyID: info.keyID) != nil else {
                log("rejecting completed handshake authenticated with disabled key id \(info.keyID)")
                channel.terminate(with: .authenticationFailed)
                return
            }
            ignoresMotionUntilDragEnd = false
            pointerAccumulator.reset()
            scrollAccumulator.reset()
            let availability = pointerInjector.availability
            observedInjectionAvailability = availability
            if heldButton != nil {
                markDragReleasePendingLocked()
                if availability == .available, releaseHeldButtonLocked() {
                    injectionRejection = nil
                }
            } else {
                injectionRejection = nil
            }
            let reported = reportedAvailabilityLocked(actual: availability)
            var next = status
            next.connectedClient = info
            next.lastClientError = nil
            next.error = nil
            next.injectionAvailability = reported
            switch reported {
            case .available:
                next.phase = .connected
            case .unavailable(let failure):
                next.phase = .injectionUnavailable(failure)
            }
            publish(next)
            log("connected using TLS 1.3 PSK, cipher \(info.cipherSuite), protocol \(info.protocolVersion)")
            if case .unavailable(let failure) = reported {
                log("pointer injection unavailable: \(failure)")
            }
        case .heartbeatSent:
            break
        case .heartbeatReceived:
            break
        case .heartbeatAcknowledged:
            break
        case .pointerMoved(let delta):
            injectPointerMove(delta, from: channel)
        case .leftClick(let count):
            injectLeftClick(count, from: channel)
        case .rightClick:
            injectRightClick(from: channel)
        case .scroll(let delta):
            injectScroll(delta, from: channel)
        case .dragStarted:
            injectDragStart(from: channel)
        case .dragEnded:
            injectDragEnd(from: channel)
        case .stateChanged(.failed(let error)):
            clientSessionEndedLocked(error: error)
            log("rejected client session: \(error)")
        case .stateChanged(.closed):
            clientSessionEndedLocked(error: .transportClosed)
            log("client session closed")
        case .stateChanged:
            break
        }
    }

    private func injectPointerMove(_ delta: PointerDelta, from channel: SessionChannel) {
        guard prepareInjection(from: channel, allowingActiveDrag: true) else { return }
        scrollAccumulator.reset()
        let pixels = pointerAccumulator.consume(delta)
        guard !pixels.isZero else { return }
        do {
            try pointerInjector.injectPointerMove(pixels)
        } catch {
            pointerAccumulator.reset()
            let failure = error as? PointerInjectionFailure ?? .unavailable(String(describing: error))
            injectionRejection = failure
            if heldButton != nil {
                if case .dragLeft = heldButton {
                    ignoresMotionUntilDragEnd = true
                }
                markDragReleasePendingLocked()
                _ = releaseHeldButtonLocked()
            }
            reportInjectionUnavailable(injectionRejection ?? failure)
        }
    }

    private func injectLeftClick(_ count: PointerClickCount, from channel: SessionChannel) {
        pointerAccumulator.reset()
        scrollAccumulator.reset()
        guard prepareInjection(from: channel) else { return }
        do {
            try pointerInjector.injectLeftButtonDown(count)
            heldButton = .left(count)
            try pointerInjector.injectLeftButtonUp(count)
            heldButton = nil
        } catch {
            let failure = error as? PointerInjectionFailure ?? .unavailable(String(describing: error))
            if heldButton != nil {
                if releaseHeldButtonLocked() {
                    injectionRejection = nil
                    return
                }
            }
            injectionRejection = failure
            reportInjectionUnavailable(failure)
        }
    }

    private func injectRightClick(from channel: SessionChannel) {
        pointerAccumulator.reset()
        scrollAccumulator.reset()
        guard prepareInjection(from: channel) else { return }
        do {
            try pointerInjector.injectRightButtonDown()
            heldButton = .right
            try pointerInjector.injectRightButtonUp()
            heldButton = nil
        } catch {
            let failure = error as? PointerInjectionFailure ?? .unavailable(String(describing: error))
            if heldButton != nil {
                if releaseHeldButtonLocked() {
                    injectionRejection = nil
                    return
                }
            }
            injectionRejection = failure
            reportInjectionUnavailable(failure)
        }
    }

    private func injectScroll(_ delta: ScrollDelta, from channel: SessionChannel) {
        guard prepareInjection(from: channel) else { return }
        pointerAccumulator.reset()
        let pixels = scrollAccumulator.consume(delta)
        guard !pixels.isZero else { return }
        do {
            try pointerInjector.injectScroll(pixels)
        } catch {
            scrollAccumulator.reset()
            let failure = error as? PointerInjectionFailure ?? .unavailable(String(describing: error))
            injectionRejection = failure
            reportInjectionUnavailable(failure)
        }
    }

    private func injectDragStart(from channel: SessionChannel) {
        pointerAccumulator.reset()
        scrollAccumulator.reset()
        guard prepareInjection(from: channel) else { return }
        do {
            try pointerInjector.injectLeftButtonDown(.single)
            heldButton = .dragLeft(.single)
            ignoresMotionUntilDragEnd = false
        } catch {
            let failure = error as? PointerInjectionFailure ?? .unavailable(String(describing: error))
            injectionRejection = failure
            reportInjectionUnavailable(failure)
        }
    }

    private func injectDragEnd(from channel: SessionChannel) {
        pointerAccumulator.reset()
        scrollAccumulator.reset()
        guard running, activeChannel === channel, status.connectedClient != nil else {
            return
        }
        let availability = pointerInjector.availability
        if availability != observedInjectionAvailability {
            observedInjectionAvailability = availability
            injectionRejection = nil
        }
        var needsRelease = false
        if let heldButton {
            switch heldButton {
            case .dragLeft(let count), .releasingDragLeft(let count):
                self.heldButton = .releasingDragLeft(count)
                needsRelease = true
            case .left, .right:
                return
            }
        } else if !ignoresMotionUntilDragEnd {
            return
        }
        ignoresMotionUntilDragEnd = false
        if needsRelease {
            if case .unavailable(let failure) = availability {
                injectionRejection = failure
                reportInjectionUnavailable(failure)
                return
            }
            if !releaseHeldButtonLocked(), !releaseHeldButtonLocked() {
                reportInjectionUnavailable(injectionRejection ?? .unavailable("held button release failed"))
                return
            }
        }
        injectionRejection = nil
        refreshInjectionAvailabilityLocked()
    }

    private func releaseHeldButtonLocked() -> Bool {
        guard let heldButton else {
            return true
        }
        do {
            switch heldButton {
            case .left(let count), .dragLeft(let count), .releasingDragLeft(let count):
                try pointerInjector.injectLeftButtonUp(count)
            case .right:
                try pointerInjector.injectRightButtonUp()
            }
            self.heldButton = nil
            return true
        } catch {
            injectionRejection = error as? PointerInjectionFailure ?? .unavailable(String(describing: error))
            return false
        }
    }

    private func markDragReleasePendingLocked() {
        if case .dragLeft(let count) = heldButton {
            heldButton = .releasingDragLeft(count)
        }
    }

    private func releaseHeldButtonAfterSessionEndLocked() {
        pointerAccumulator.reset()
        scrollAccumulator.reset()
        ignoresMotionUntilDragEnd = false
        if heldButton != nil {
            if case .dragLeft(let count) = heldButton {
                heldButton = .releasingDragLeft(count)
            }
            if releaseHeldButtonLocked() {
                injectionRejection = nil
            }
        } else {
            injectionRejection = nil
        }
    }

    private func reportedAvailabilityLocked(
        actual: PointerInjectionAvailability
    ) -> PointerInjectionAvailability {
        if let rejection = injectionRejection, actual == .available {
            return .unavailable(rejection)
        }
        return actual
    }

    @discardableResult
    private func attemptReleaseHeldButtonLocked() -> Bool {
        guard let heldButton else {
            return true
        }
        markDragReleasePendingLocked()
        guard pointerInjector.availability == .available else {
            return false
        }
        return releaseHeldButtonLocked()
    }

    private func prepareInjection(from channel: SessionChannel, allowingActiveDrag: Bool = false) -> Bool {
        guard running, activeChannel === channel, status.connectedClient != nil else {
            return false
        }
        guard !ignoresMotionUntilDragEnd else {
            return false
        }
        let wasAvailable = observedInjectionAvailability == .available
        let availability = pointerInjector.availability
        if availability != observedInjectionAvailability {
            observedInjectionAvailability = availability
            injectionRejection = nil
        }
        switch heldButton {
        case .dragLeft(let count):
            guard availability == .available else {
                if case .unavailable(let failure) = availability {
                    reportInjectionUnavailable(failure)
                }
                return false
            }
            if allowingActiveDrag, wasAvailable {
                break
            }
            if wasAvailable {
                return false
            }
            ignoresMotionUntilDragEnd = true
            heldButton = .releasingDragLeft(count)
            _ = releaseHeldButtonLocked()
            return false
        case .some:
            if availability == .available {
                if releaseHeldButtonLocked() {
                    injectionRejection = nil
                } else {
                    reportInjectionUnavailable(injectionRejection ?? .unavailable("held button release failed"))
                    return false
                }
            }
        case .none:
            break
        }
        if let rejection = injectionRejection {
            reportInjectionUnavailable(rejection)
            return false
        }
        if case .unavailable(let failure) = availability {
            reportInjectionUnavailable(failure)
            return false
        }
        return true
    }

    private func reportInjectionUnavailable(_ failure: PointerInjectionFailure) {
        guard running, status.connectedClient != nil else { return }
        let reported = PointerInjectionAvailability.unavailable(failure)
        let phase = ReceiverStatus.Phase.injectionUnavailable(failure)
        guard status.phase != phase || status.injectionAvailability != reported else { return }
        var next = status
        next.phase = phase
        next.injectionAvailability = reported
        publish(next)
        log("pointer injection unavailable: \(failure)")
    }

    private func refreshInjectionAvailabilityLocked() {
        guard running else { return }
        let wasAvailable = observedInjectionAvailability == .available
        let actual = pointerInjector.availability
        if actual != observedInjectionAvailability {
            observedInjectionAvailability = actual
            injectionRejection = nil
        }
        if let heldButton, actual == .available {
            let shouldAttemptRelease: Bool
            switch heldButton {
            case .dragLeft(let count):
                if !wasAvailable {
                    ignoresMotionUntilDragEnd = true
                    self.heldButton = .releasingDragLeft(count)
                    shouldAttemptRelease = true
                } else {
                    shouldAttemptRelease = false
                }
            case .left, .releasingDragLeft, .right:
                shouldAttemptRelease = true
            }
            if shouldAttemptRelease, releaseHeldButtonLocked() {
                injectionRejection = nil
            }
        }
        let reported = reportedAvailabilityLocked(actual: actual)
        var next = status
        var changed = false
        if next.injectionAvailability != reported {
            next.injectionAvailability = reported
            changed = true
        }
        if next.connectedClient != nil {
            let desiredPhase: ReceiverStatus.Phase
            switch reported {
            case .available:
                desiredPhase = .connected
            case .unavailable(let failure):
                desiredPhase = .injectionUnavailable(failure)
            }
            if next.phase != desiredPhase {
                next.phase = desiredPhase
                changed = true
            }
        }
        if changed {
            publish(next)
        }
    }

    private func transportFailed(for channel: SessionChannel?) {
        guard running, let channel, activeChannel === channel else { return }
        guard status.connectedClient != nil || status.phase == .connected else { return }
        clientSessionEndedLocked(error: .transportClosed)
        log("client transport closed")
    }

    private func clientSessionEndedLocked(error: SessionError) {
        releaseHeldButtonAfterSessionEndLocked()
        let availability = pointerInjector.availability
        observedInjectionAvailability = availability
        var next = status
        next.phase = next.advertisement == nil ? .error : .waiting
        next.connectedClient = nil
        next.lastClientError = error
        next.injectionAvailability = reportedAvailabilityLocked(actual: availability)
        publish(next)
    }

    private func reportListeningFailure(_ detail: String) {
        _ = attemptReleaseHeldButtonLocked()
        running = false
        stopAvailabilityTimerLocked()
        pointerAccumulator.reset()
        scrollAccumulator.reset()
        if heldButton == nil {
            injectionRejection = nil
        }
        ignoresMotionUntilDragEnd = false
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        let availability = pointerInjector.availability
        observedInjectionAvailability = availability
        publish(
            ReceiverStatus(
                phase: .error,
                error: .listening(detail),
                injectionAvailability: reportedAvailabilityLocked(actual: availability)
            )
        )
        log(detail)
    }

    private func makeService(activeKeyID: KeyID) -> NWListener.Service {
        NWListener.Service(
            name: serviceName,
            type: TouchpadProtocol.bonjourServiceType,
            domain: nil,
            txtRecord: BonjourTXTRecord.encode(keyID: activeKeyID)
        )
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
