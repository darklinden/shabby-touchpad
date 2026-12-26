import Foundation

public final class GestureEngine {
    public let configuration: GestureConfiguration

    private struct Candidate {
        let identifier: TouchIdentifier
        let origin: TouchPoint
        var lastLocation: TouchPoint
        var lastTimestamp: TimeInterval
        var buffered: PointerDelta = .zero
        var isMoving = false
    }

    private var activeTouches: Set<TouchIdentifier> = []
    private var candidate: Candidate?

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
        case .ended, .cancelled:
            return finished(sample.identifier)
        }
    }

    public func cancel() {
        activeTouches.removeAll()
        candidate = nil
    }

    private func began(_ sample: TouchSample) -> [TouchpadEffect] {
        let wasEmpty = activeTouches.isEmpty
        activeTouches.insert(sample.identifier)
        if wasEmpty {
            candidate = Candidate(
                identifier: sample.identifier,
                origin: sample.location,
                lastLocation: sample.location,
                lastTimestamp: sample.timestamp
            )
        } else {
            candidate = nil
        }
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
        candidate = current
        return [.pointerMoved(initialMovement)]
    }

    private func finished(_ identifier: TouchIdentifier) -> [TouchpadEffect] {
        guard activeTouches.remove(identifier) != nil else {
            return []
        }
        if candidate?.identifier == identifier {
            candidate = nil
        }
        return []
    }
}
