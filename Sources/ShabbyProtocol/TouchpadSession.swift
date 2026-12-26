import Foundation
import ShabbyTouchpadDomain

public enum TouchpadLifecycleEvent: Equatable, Sendable {
    case foreground
    case rotation
    case interruption
    case background
    case termination
    case openSettings
    case closeSettings
}

public final class TouchpadSession {
    private let client: TouchpadClient
    private let lock = NSRecursiveLock()
    private var input: TouchpadInput
    private var preferences: TouchpadPreferences
    private var foreground = false
    private var settingsOpen = false
    private var connected = false
    private var lastClientState: ClientState = .stopped
    private var stateObserver: ((ClientState) -> Void)?
    private var invalidationObserver: (() -> Void)?

    public init(
        client: TouchpadClient,
        preferences: TouchpadPreferences = .standard,
        surface: TouchSurface? = nil
    ) {
        self.client = client
        self.preferences = preferences
        input = TouchpadInput(preferences: preferences, surface: surface)
        client.onStateChange = { [weak self] state in
            self?.receiveClientState(state)
        }
    }

    public var onStateChange: ((ClientState) -> Void)? {
        get {
            withLock { stateObserver }
        }
        set {
            withLock { stateObserver = newValue }
        }
    }

    public var onInputInvalidated: (() -> Void)? {
        get {
            withLock { invalidationObserver }
        }
        set {
            withLock { invalidationObserver = newValue }
        }
    }

    public var state: ClientState {
        withLock { lastClientState }
    }

    public var isConnected: Bool {
        withLock { connected }
    }

    public var isInteractive: Bool {
        withLock { foreground && !settingsOpen && connected }
    }

    public var isInertiaActive: Bool {
        withLock { input.isInertiaActive }
    }

    @discardableResult
    public func handle(_ event: TouchpadLifecycleEvent) -> [TouchpadEffect] {
        switch event {
        case .foreground:
            let shouldStart = withLock { () -> Bool in
                guard !foreground else { return false }
                foreground = true
                return true
            }
            if shouldStart {
                client.start()
            }
            return []
        case .rotation:
            let outcome = withLock { () -> (effects: [TouchpadEffect], invalidated: Bool, emit: Bool) in
                guard foreground else {
                    return ([], false, false)
                }
                let effects = input.cancelCurrentGesture()
                return (effects, true, connected)
            }
            if outcome.emit {
                emit(outcome.effects)
            }
            if outcome.invalidated {
                notifyInputInvalidated()
            }
            return outcome.emit ? outcome.effects : []
        case .interruption, .background, .termination:
            let shouldStop = withLock { () -> Bool in
                guard foreground else { return false }
                foreground = false
                connected = false
                _ = input.cancelCurrentGesture()
                return true
            }
            guard shouldStop else { return [] }
            notifyInputInvalidated()
            client.stop()
            return []
        case .openSettings:
            let outcome = withLock { () -> (effects: [TouchpadEffect], changed: Bool, emit: Bool) in
                guard !settingsOpen else {
                    return ([], false, false)
                }
                settingsOpen = true
                let effects = input.pause()
                return (effects, true, foreground && connected)
            }
            if outcome.emit {
                emit(outcome.effects)
            }
            if outcome.changed {
                notifyInputInvalidated()
            }
            return outcome.emit ? outcome.effects : []
        case .closeSettings:
            let changed = withLock { () -> Bool in
                guard settingsOpen else { return false }
                settingsOpen = false
                if foreground, connected {
                    input.resume(with: preferences)
                }
                return true
            }
            if changed {
                notifyInputInvalidated()
            }
            return []
        }
    }

    @discardableResult
    public func handle(_ sample: TouchSample) -> [TouchpadEffect] {
        handle([sample])
    }

    @discardableResult
    public func handle(_ samples: [TouchSample]) -> [TouchpadEffect] {
        let effects = withLock { () -> [TouchpadEffect] in
            guard foreground, !settingsOpen, connected else { return [] }
            return samples.flatMap { input.handle($0) }
        }
        emit(effects)
        return effects
    }

    @discardableResult
    public func advance(to timestamp: TimeInterval) -> [TouchpadEffect] {
        let effects = withLock { () -> [TouchpadEffect] in
            guard foreground, !settingsOpen, connected else { return [] }
            return input.advance(to: timestamp)
        }
        emit(effects)
        return effects
    }

    public func updatePreferences(_ updated: TouchpadPreferences) {
        withLock {
            preferences = updated
        }
    }

    public func updateSurface(_ surface: TouchSurface?) {
        withLock {
            input.updateSurface(surface)
        }
    }

    private func receiveClientState(_ state: ClientState) {
        var invalidated = false
        var invalidatedObserver: (() -> Void)?
        let observer = withLock { () -> ((ClientState) -> Void)? in
            let wasConnected = connected
            lastClientState = state
            if case .connected = state {
                connected = true
                if foreground, !settingsOpen {
                    input.resume(with: preferences)
                }
            } else {
                connected = false
                if wasConnected {
                    _ = input.cancelCurrentGesture()
                    invalidated = true
                    invalidatedObserver = invalidationObserver
                }
            }
            return stateObserver
        }
        observer?(state)
        if invalidated {
            invalidatedObserver?()
        }
    }

    private func emit(_ effects: [TouchpadEffect]) {
        for effect in effects {
            switch effect {
            case .dragStarted:
                client.beginDrag()
            case .pointerMoved(let delta):
                client.movePointer(by: delta)
            case .leftClick(let count):
                client.leftClick(count)
            case .rightClick:
                client.rightClick()
            case .scroll(let delta):
                client.scroll(by: delta)
            case .dragEnded:
                client.endDrag()
            }
        }
    }

    private func notifyInputInvalidated() {
        let observer = withLock { invalidationObserver }
        observer?()
    }

    private func withLock<Result>(_ body: () -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
