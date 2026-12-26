import Foundation
import Network
import ShabbyTouchpadDomain

enum SessionTransportState {
    case ready
    case waiting
    case failed
    case cancelled
}

protocol SessionTransport: AnyObject {
    func start(queue: DispatchQueue, stateUpdate: @escaping (SessionTransportState) -> Void)
    func send(_ data: Data, completion: @escaping (Error?) -> Void)
    func receive(
        minimumIncompleteLength: Int,
        maximumLength: Int,
        completion: @escaping (Data?, Bool, Error?) -> Void
    )
    func cancel()
}

final class NetworkSessionTransport: SessionTransport {
    private let connection: NWConnection

    init(connection: NWConnection) {
        self.connection = connection
    }

    func start(queue: DispatchQueue, stateUpdate: @escaping (SessionTransportState) -> Void) {
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                stateUpdate(.ready)
            case .failed:
                stateUpdate(.failed)
            case .cancelled:
                stateUpdate(.cancelled)
            default:
                stateUpdate(.waiting)
            }
        }
        connection.start(queue: queue)
    }

    func send(_ data: Data, completion: @escaping (Error?) -> Void) {
        connection.send(content: data, completion: .contentProcessed { error in
            completion(error.map { $0 as Error })
        })
    }

    func receive(
        minimumIncompleteLength: Int,
        maximumLength: Int,
        completion: @escaping (Data?, Bool, Error?) -> Void
    ) {
        connection.receive(
            minimumIncompleteLength: minimumIncompleteLength,
            maximumLength: maximumLength
        ) { data, _, isComplete, error in
            completion(data, isComplete, error.map { $0 as Error })
        }
    }

    func cancel() {
        connection.cancel()
    }
}

public final class SessionChannel {
    static let defaultMaximumInFlightSends = 8
    static let maximumTerminalDrainDuration: TimeInterval = 1

    public var onSessionEvent: ((SessionEvent) -> Void)?
    public var onTransportFailure: (() -> Void)?
    public var onFinished: (() -> Void)?

    private let transport: any SessionTransport
    private let session: SecureSession
    private let queue: DispatchQueue
    private let queueKey = DispatchSpecificKey<Void>()
    private let connectionTimeout: TimeInterval
    private let timing: SessionTiming
    private let clock: () -> TimeInterval
    private let maximumInFlightSends: Int
    private var timer: DispatchSourceTimer?
    private var cancelled = false
    private var finished = false
    private var terminalDrainPending = false
    private var terminalDrainStartedAt: TimeInterval?
    private var receivePending = false
    private var inFlightSends = 0
    private var beganAt: TimeInterval?
    private var outboundBytes = Data()

    public convenience init(
        connection: NWConnection,
        session: SecureSession,
        queue: DispatchQueue,
        connectionTimeout: TimeInterval = 5
    ) {
        self.init(
            transport: NetworkSessionTransport(connection: connection),
            session: session,
            queue: queue,
            connectionTimeout: connectionTimeout
        )
    }

    init(
        transport: any SessionTransport,
        session: SecureSession,
        queue: DispatchQueue,
        connectionTimeout: TimeInterval = 5,
        timing: SessionTiming = .standard,
        clock: @escaping () -> TimeInterval = SessionChannel.now,
        maximumInFlightSends: Int = SessionChannel.defaultMaximumInFlightSends
    ) {
        self.transport = transport
        self.session = session
        self.queue = queue
        self.connectionTimeout = connectionTimeout
        self.timing = timing
        self.clock = clock
        self.maximumInFlightSends = max(1, maximumInFlightSends)
        queue.setSpecific(key: queueKey, value: ())
    }

    deinit {
        timer?.cancel()
        transport.cancel()
    }

    public func start() {
        queue.async { [weak self] in
            self?.beginLocked()
        }
    }

    public func cancel() {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            cancelLocked()
        } else {
            queue.sync {
                cancelLocked()
            }
        }
    }

    public func sendPointerMove(_ delta: PointerDelta) {
        queue.async { [weak self] in
            guard let self else { return }
            self.enqueueLocked(self.session.enqueuePointerMove(delta))
        }
    }

    public func sendLeftClick(_ count: PointerClickCount) {
        queue.async { [weak self] in
            guard let self else { return }
            self.enqueueLocked(self.session.enqueueLeftClick(count))
        }
    }

    public func sendRightClick() {
        queue.async { [weak self] in
            guard let self else { return }
            self.enqueueLocked(self.session.enqueueRightClick())
        }
    }

    public func sendScroll(_ delta: ScrollDelta) {
        queue.async { [weak self] in
            guard let self else { return }
            self.enqueueLocked(self.session.enqueueScroll(delta))
        }
    }

    public func sendDragStart() {
        queue.async { [weak self] in
            guard let self else { return }
            self.enqueueLocked(self.session.enqueueDragStart())
        }
    }

    public func sendDragEnd() {
        queue.async { [weak self] in
            guard let self else { return }
            self.enqueueLocked(self.session.enqueueDragEnd())
        }
    }

    func terminate(with error: SessionError) {
        queue.async { [weak self] in
            self?.terminateLocked(with: error)
        }
    }

    private func terminateLocked(with error: SessionError) {
        guard !cancelled, !finished, !terminalDrainPending else { return }
        accept(session.terminate(with: error))
    }

    func tick(at now: TimeInterval) {
        queue.async { [weak self] in
            self?.tickLocked(at: now)
        }
    }

    private func beginLocked() {
        guard !cancelled, !finished else { return }
        beganAt = clock()
        transport.start(queue: queue) { [weak self] state in
            self?.transportStateChanged(state)
        }
        let interval = max(0.01, min(0.25, timing.heartbeatInterval / 4))
        let milliseconds = Int(interval * 1_000)
        let leeway = max(1, min(50, milliseconds / 10))
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + .milliseconds(milliseconds),
            repeating: .milliseconds(milliseconds),
            leeway: .milliseconds(leeway)
        )
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.tickLocked(at: self.clock())
        }
        self.timer = timer
        timer.resume()
    }

    private func transportStateChanged(_ state: SessionTransportState) {
        guard !cancelled, !finished, !terminalDrainPending else { return }
        switch state {
        case .ready:
            let now = clock()
            accept(session.start(at: now))
            guard !cancelled, !finished else { return }
            pumpLocked(at: now)
        case .failed:
            transportAbortedLocked()
        case .waiting, .cancelled:
            break
        }
    }

    private func enqueueLocked(_ output: SessionOutput) {
        guard !cancelled, !finished else { return }
        accept(output)
        guard !cancelled, !finished else { return }
        pumpLocked(at: clock())
    }

    private func tickLocked(at now: TimeInterval) {
        guard !cancelled, !finished else { return }
        if terminalDrainPending {
            if let terminalDrainStartedAt,
               now - terminalDrainStartedAt >= Self.maximumTerminalDrainDuration {
                finishLocked()
            }
            return
        }
        if !session.isConnected, let beganAt, now - beganAt >= connectionTimeout {
            transportAbortedLocked()
            return
        }
        accept(session.tick(at: now))
        guard !cancelled, !finished else { return }
        pumpLocked(at: now)
    }

    private func receiveMoreLocked() {
        guard !cancelled, !finished, !receivePending else { return }
        receivePending = true
        transport.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, isComplete, error in
            self?.received(data, isComplete: isComplete, error: error)
        }
    }

    private func received(_ data: Data?, isComplete: Bool, error: Error?) {
        guard !cancelled, !finished, !terminalDrainPending else { return }
        receivePending = false
        let now = clock()
        if let data, !data.isEmpty {
            accept(session.receive(data, at: now))
            guard !cancelled, !finished else { return }
        }
        if isComplete || error != nil {
            transportAbortedLocked()
            return
        }
        pumpLocked(at: now)
    }

    private func pumpLocked(at now: TimeInterval) {
        guard !cancelled, !finished else { return }
        while inFlightSends < maximumInFlightSends {
            accept(session.flushPendingInput())
            guard !cancelled, !finished else { return }
            guard !outboundBytes.isEmpty else { break }
            let bytes = outboundBytes
            outboundBytes = Data()
            inFlightSends += 1
            transport.send(bytes) { [weak self] error in
                guard let self, !self.cancelled, !self.finished else { return }
                self.inFlightSends -= 1
                if error != nil {
                    if self.terminalDrainPending {
                        self.finishLocked()
                    } else {
                        self.transportAbortedLocked()
                    }
                    return
                }
                self.pumpLocked(at: self.clock())
            }
        }
        if terminalDrainPending {
            if outboundBytes.isEmpty, inFlightSends == 0 {
                finishLocked()
            }
            return
        }
        receiveMoreLocked()
    }

    private func accept(_ output: SessionOutput) {
        guard !cancelled, !finished else { return }
        for event in output.events {
            onSessionEvent?(event)
            guard !cancelled, !finished else { return }
        }
        for chunk in output.ciphertext {
            outboundBytes.append(chunk)
        }
        switch session.state {
        case .failed, .closed:
            guard !output.ciphertext.isEmpty || !output.events.isEmpty else { return }
            if outboundBytes.isEmpty {
                finishLocked()
            } else {
                terminalDrainPending = true
                terminalDrainStartedAt = clock()
            }
        default:
            break
        }
    }

    private func transportAbortedLocked() {
        guard !cancelled, !finished else { return }
        finished = true
        receivePending = false
        inFlightSends = 0
        outboundBytes.removeAll(keepingCapacity: true)
        session.discardPendingInput()
        timer?.cancel()
        timer = nil
        transport.cancel()
        onTransportFailure?()
        onFinished?()
    }

    private func finishLocked() {
        guard !cancelled, !finished else { return }
        finished = true
        receivePending = false
        inFlightSends = 0
        outboundBytes.removeAll(keepingCapacity: true)
        session.discardPendingInput()
        timer?.cancel()
        timer = nil
        transport.cancel()
        onFinished?()
    }

    private func cancelLocked() {
        guard !cancelled else { return }
        cancelled = true
        finished = true
        receivePending = false
        inFlightSends = 0
        outboundBytes.removeAll(keepingCapacity: true)
        session.discardPendingInput()
        timer?.cancel()
        timer = nil
        transport.cancel()
    }

    private static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }
}
