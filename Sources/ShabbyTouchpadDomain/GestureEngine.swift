import Foundation

public final class GestureEngine {
    public let configuration: GestureConfiguration

    private struct Candidate {
        let identifier: TouchIdentifier
        let origin: TouchPoint
        let startedAt: TimeInterval
        let clickCount: PointerClickCount
        var lastLocation: TouchPoint
        var lastTimestamp: TimeInterval
        var buffered: PointerDelta = .zero
        var isMoving = false
        var isClickEligible = true
    }

    private struct CompletedClick {
        let timestamp: TimeInterval
        let count: PointerClickCount
    }

    private var activeTouches: Set<TouchIdentifier> = []
    private var candidate: Candidate?
    private var lastCompletedClick: CompletedClick?

    public init(configuration: GestureConfiguration = .standard) {
        self.configuration = configuration
    }

    @discardableResult
    public func handle(_ sample: TouchSample) -> [TouchpadEffect] {
        switch sample.phase {
        case .began:
            return began(sample)
        case .moved:
            return moved(sample)
        case .ended:
            return ended(sample)
        case .cancelled:
            return cancelled(sample.identifier)
        }
    }

    public func cancel() {
        activeTouches.removeAll()
        candidate = nil
        lastCompletedClick = nil
    }

    private func began(_ sample: TouchSample) -> [TouchpadEffect] {
        let wasEmpty = activeTouches.isEmpty
        activeTouches.insert(sample.identifier)
        guard wasEmpty else {
            candidate = nil
            lastCompletedClick = nil
            return []
        }
        let clickCount: PointerClickCount
        if let previous = lastCompletedClick,
           previous.count == .single,
           sample.timestamp >= previous.timestamp,
           sample.timestamp - previous.timestamp <= configuration.doubleClickInterval {
            clickCount = .double
        } else {
            clickCount = .single
        }
        lastCompletedClick = nil
        candidate = Candidate(
            identifier: sample.identifier,
            origin: sample.location,
            startedAt: sample.timestamp,
            clickCount: clickCount,
            lastLocation: sample.location,
            lastTimestamp: sample.timestamp
        )
        return []
    }

    private func moved(_ sample: TouchSample) -> [TouchpadEffect] {
        guard activeTouches.count == 1,
              var current = candidate,
              current.identifier == sample.identifier else {
            return []
        }
        let delta = PointerDelta(
            dx: sample.location.x - current.lastLocation.x,
            dy: sample.location.y - current.lastLocation.y
        )
        let elapsed: TimeInterval
        if sample.timestamp >= current.lastTimestamp {
            elapsed = sample.timestamp - current.lastTimestamp
            current.lastTimestamp = sample.timestamp
        } else {
            elapsed = 0
        }
        if sample.timestamp < current.startedAt
            || sample.timestamp - current.startedAt > configuration.clickTimeLimit {
            current.isClickEligible = false
        }
        current.lastLocation = sample.location
        guard delta.isFinite else {
            candidate = current
            return []
        }
        let distance = hypot(delta.dx, delta.dy)
        guard distance > 0 else {
            candidate = current
            return []
        }
        let speed = elapsed > 0 ? distance / elapsed : 0
        let gain = configuration.pointer.gain(forSpeed: speed)
        let scaled = PointerDelta(dx: delta.dx * gain, dy: delta.dy * gain)
        if current.isMoving {
            candidate = current
            return [.pointerMoved(scaled)]
        }
        current.buffered = PointerDelta(
            dx: current.buffered.dx + scaled.dx,
            dy: current.buffered.dy + scaled.dy
        )
        let distanceFromOrigin = hypot(
            sample.location.x - current.origin.x,
            sample.location.y - current.origin.y
        )
        guard distanceFromOrigin > configuration.movementTolerance else {
            candidate = current
            return []
        }
        let initialMovement = current.buffered
        current.buffered = .zero
        current.isMoving = true
        current.isClickEligible = false
        candidate = current
        return [.pointerMoved(initialMovement)]
    }

    private func ended(_ sample: TouchSample) -> [TouchpadEffect] {
        guard activeTouches.remove(sample.identifier) != nil else {
            return []
        }
        defer { candidate = nil }
        guard let current = candidate, current.identifier == sample.identifier else {
            return []
        }
        let elapsed = max(0, sample.timestamp - current.startedAt)
        let distanceFromOrigin = hypot(
            sample.location.x - current.origin.x,
            sample.location.y - current.origin.y
        )
        guard sample.timestamp >= current.startedAt,
              current.isClickEligible,
              !current.isMoving,
              elapsed <= configuration.clickTimeLimit,
              distanceFromOrigin <= configuration.movementTolerance else {
            guard current.isMoving || distanceFromOrigin > configuration.movementTolerance else {
                return []
            }
            return finalMovement(sample, from: current)
        }
        lastCompletedClick = CompletedClick(timestamp: sample.timestamp, count: current.clickCount)
        return [.leftClick(current.clickCount)]
    }

    private func finalMovement(_ sample: TouchSample, from current: Candidate) -> [TouchpadEffect] {
        let delta = PointerDelta(
            dx: sample.location.x - current.lastLocation.x,
            dy: sample.location.y - current.lastLocation.y
        )
        guard delta.isFinite else {
            return []
        }
        let distance = hypot(delta.dx, delta.dy)
        guard distance > 0 else {
            return []
        }
        let elapsed: TimeInterval
        if sample.timestamp >= current.lastTimestamp {
            elapsed = sample.timestamp - current.lastTimestamp
        } else {
            elapsed = 0
        }
        let speed = elapsed > 0 ? distance / elapsed : 0
        let gain = configuration.pointer.gain(forSpeed: speed)
        let movement = PointerDelta(
            dx: current.buffered.dx + delta.dx * gain,
            dy: current.buffered.dy + delta.dy * gain
        )
        guard movement.isFinite, movement != .zero else {
            return []
        }
        return [.pointerMoved(movement)]
    }

    private func cancelled(_ identifier: TouchIdentifier) -> [TouchpadEffect] {
        guard activeTouches.remove(identifier) != nil else {
            return []
        }
        if candidate?.identifier == identifier {
            candidate = nil
        }
        lastCompletedClick = nil
        return []
    }
}
