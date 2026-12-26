import Foundation
import Network
import ShabbyTouchpadDomain

public final class SessionChannel {
    public var onSessionEvent: ((SessionEvent) -> Void)?
    public var onTransportFailure: (() -> Void)?
    public var onFinished: (() -> Void)?

    private let connection: NWConnection
    private let session: SecureSession
    private let queue: DispatchQueue
    private var timer: DispatchSourceTimer?
    private var cancelled = false
    private var finished = false
    private var receivePending = false
    private var beganAt: TimeInterval?
    private let connectionTimeout: TimeInterval

    public init(
        connection: NWConnection,
        session: SecureSession,
        queue: DispatchQueue,
        connectionTimeout: TimeInterval = 5
    ) {
        self.connection = connection
        self.session = session
        self.queue = queue
        self.connectionTimeout = connectionTimeout
    }

    deinit {
        timer?.cancel()
        connection.cancel()
    }

    public func start() {
        queue.async { [weak self] in
            self?.beginLocked()
        }
    }

    public func cancel() {
        queue.async { [weak self] in
            self?.cancelLocked()
        }
    }

    public func sendPointerMove(_ delta: PointerDelta) {
        queue.async { [weak self] in
            guard let self, !self.cancelled, !self.finished else { return }
            self.accept(self.session.sendPointerMove(delta))
        }
    }

    public func sendLeftClick(_ count: PointerClickCount) {
        queue.async { [weak self] in
            guard let self, !self.cancelled, !self.finished else { return }
            self.accept(self.session.sendLeftClick(count))
        }
    }

    public func sendRightClick() {
        queue.async { [weak self] in
            guard let self, !self.cancelled, !self.finished else { return }
            self.accept(self.session.sendRightClick())
        }
    }

    public func sendScroll(_ delta: ScrollDelta) {
        queue.async { [weak self] in
            guard let self, !self.cancelled, !self.finished else { return }
            self.accept(self.session.sendScroll(delta))
        }
    }

    public func sendDragStart() {
        queue.async { [weak self] in
            guard let self, !self.cancelled, !self.finished else { return }
            self.accept(self.session.sendDragStart())
        }
    }

    public func sendDragEnd() {
        queue.async { [weak self] in
            guard let self, !self.cancelled, !self.finished else { return }
            self.accept(self.session.sendDragEnd())
        }
    }

    private func beginLocked() {
        guard !cancelled, !finished else { return }
        beganAt = Self.now()
        connection.stateUpdateHandler = { [weak self] state in
            self?.connectionStateChanged(state)
        }
        connection.start(queue: queue)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            self?.tickLocked()
        }
        self.timer = timer
        timer.resume()
    }

    private func connectionStateChanged(_ state: NWConnection.State) {
        guard !cancelled, !finished else { return }
        switch state {
        case .ready:
            accept(session.start(at: Self.now()))
        case .failed:
            transportAbortedLocked()
        case .waiting:
            break
        case .cancelled:
            break
        default:
            break
        }
    }

    private func tickLocked() {
        guard !cancelled, !finished else { return }
        if !session.isConnected, let beganAt, Self.now() - beganAt >= connectionTimeout {
            transportAbortedLocked()
            return
        }
        accept(session.tick(at: Self.now()))
    }

    private func receiveMoreLocked() {
        guard !cancelled, !finished, !receivePending else { return }
        receivePending = true
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            self?.received(data, isComplete: isComplete, error: error)
        }
    }

    private func received(_ data: Data?, isComplete: Bool, error: NWError?) {
        guard !cancelled, !finished else { return }
        receivePending = false
        if let data, !data.isEmpty {
            accept(session.receive(data, at: Self.now()))
            guard !cancelled, !finished else { return }
        }
        if isComplete || error != nil {
            transportAbortedLocked()
            return
        }
    }

    private func accept(_ output: SessionOutput) {
        guard !cancelled, !finished else { return }
        for event in output.events {
            onSessionEvent?(event)
        }
        let terminal: Bool
        switch session.state {
        case .failed, .closed:
            terminal = true
        default:
            terminal = false
        }
        var bytes = Data()
        for chunk in output.ciphertext {
            bytes.append(chunk)
        }
        if bytes.isEmpty {
            if terminal {
                finishLocked()
            } else {
                receiveMoreLocked()
            }
            return
        }
        connection.send(content: bytes, completion: .contentProcessed { [weak self] sendError in
            guard let self, !self.cancelled, !self.finished else { return }
            if sendError != nil {
                self.transportAbortedLocked()
            } else if terminal {
                self.finishLocked()
            } else {
                self.receiveMoreLocked()
            }
        })
    }

    private func transportAbortedLocked() {
        guard !cancelled, !finished else { return }
        finished = true
        receivePending = false
        timer?.cancel()
        timer = nil
        connection.cancel()
        onTransportFailure?()
        onFinished?()
    }

    private func finishLocked() {
        guard !cancelled, !finished else { return }
        finished = true
        receivePending = false
        timer?.cancel()
        timer = nil
        connection.cancel()
        onFinished?()
    }

    private func cancelLocked() {
        guard !cancelled else { return }
        cancelled = true
        finished = true
        receivePending = false
        timer?.cancel()
        timer = nil
        connection.cancel()
    }

    private static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }
}
