import Foundation

public final class GestureEngine {
    public let configuration: GestureConfiguration

    private struct Candidate {
        let identifier: TouchIdentifier
        let origin: TouchPoint
        let startedAt: TimeInterval
        let clickCount: PointerClickCount
        let landedInPalmGuard: Bool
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

    private struct ChordTouch {
        let identifier: TouchIdentifier
        let origin: TouchPoint
        let startedAt: TimeInterval
        var location: TouchPoint
        var isLifted = false
    }

    private struct CentroidSample {
        let timestamp: TimeInterval
        let point: TouchPoint
    }

    private struct PointerMotionFrame {
        let timestamp: TimeInterval
        let elapsed: TimeInterval
        var rawDelta: PointerDelta = .zero
        var emitted: PointerDelta = .zero
    }

    private struct Chord {
        var touches: [ChordTouch]
        var originCentroid: TouchPoint
        var emittedCentroid: TouchPoint
        var isClickEligible: Bool
        var isScrolling = false
        var isDragging = false
        var bufferedPointer: PointerDelta = .zero
        var pointerFrame: PointerMotionFrame?
        var hasLifted = false
        var lastTimestamp: TimeInterval
        var lastScrollTimestamp: TimeInterval?
        var samples: [CentroidSample]
    }

    private struct Inertia {
        var velocityX: Double
        var velocityY: Double
        var lastTimestamp: TimeInterval
    }

    private var activeTouches: Set<TouchIdentifier> = []
    private var candidate: Candidate?
    private var lastCompletedClick: CompletedClick?
    private var chord: Chord?
    private var isSuppressed = false
    private var inertia: Inertia?
    private var surface: TouchSurface?

    public init(configuration: GestureConfiguration = .standard, surface: TouchSurface? = nil) {
        self.configuration = configuration
        self.surface = surface
    }

    public func updateSurface(_ surface: TouchSurface?) {
        self.surface = surface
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

    public func advance(to timestamp: TimeInterval) -> [TouchpadEffect] {
        guard var motion = inertia, timestamp > motion.lastTimestamp else {
            return []
        }
        let elapsed = timestamp - motion.lastTimestamp
        let rate = configuration.scroll.inertiaDecayRate
        let minimumSpeed = configuration.scroll.minimumInertiaSpeed
        let pixelSpeed = hypot(motion.velocityX, motion.velocityY) * configuration.scroll.gain
        guard pixelSpeed >= minimumSpeed else {
            inertia = nil
            return []
        }
        let timeToMinimum = (log(pixelSpeed) - log(minimumSpeed)) / rate
        let stopsDuringInterval = elapsed >= timeToMinimum
        let effectiveElapsed = stopsDuringInterval ? max(0, timeToMinimum) : elapsed
        let decay = stopsDuringInterval
            ? minimumSpeed / pixelSpeed
            : exp(-rate * effectiveElapsed)
        let integral = (1 - decay) / rate
        let rawDX = motion.velocityX * integral
        let rawDY = motion.velocityY * integral
        motion.velocityX *= decay
        motion.velocityY *= decay
        motion.lastTimestamp = timestamp
        inertia = stopsDuringInterval ? nil : motion
        return scrollEffect(rawDX: rawDX, rawDY: rawDY).map { [$0] } ?? []
    }

    public var isInertiaActive: Bool {
        inertia != nil
    }

    @discardableResult
    public func cancel() -> [TouchpadEffect] {
        let wasDragging = chord?.isDragging == true
        activeTouches.removeAll()
        candidate = nil
        lastCompletedClick = nil
        chord = nil
        isSuppressed = false
        inertia = nil
        return wasDragging ? [.dragEnded] : []
    }

    private func began(_ sample: TouchSample) -> [TouchpadEffect] {
        let wasEmpty = activeTouches.isEmpty
        activeTouches.insert(sample.identifier)
        if wasEmpty {
            isSuppressed = false
            chord = nil
            inertia = nil
        } else {
            lastCompletedClick = nil
            if var currentChord = chord {
                if currentChord.isScrolling {
                    return []
                }
                if currentChord.touches.count >= 3 {
                    if !currentChord.isDragging {
                        chord = nil
                        candidate = nil
                        inertia = nil
                        isSuppressed = true
                    }
                    return []
                }
                guard currentChord.touches.count == 2,
                      !currentChord.hasLifted,
                      currentChord.touches.allSatisfy({ !$0.isLifted }) else {
                    return []
                }
                currentChord.touches.append(
                    ChordTouch(
                        identifier: sample.identifier,
                        origin: sample.location,
                        startedAt: sample.timestamp,
                        location: sample.location
                    )
                )
                let originCentroid = centroid(currentChord.touches.map(\.location))
                currentChord.originCentroid = originCentroid
                currentChord.emittedCentroid = originCentroid
                currentChord.isClickEligible = false
                currentChord.samples = []
                currentChord.lastScrollTimestamp = nil
                currentChord.lastTimestamp = max(currentChord.lastTimestamp, sample.timestamp)
                chord = currentChord
                return []
            }
            if let first = candidate {
                if first.isMoving {
                    return []
                }
                guard activeTouches.count == 2 else {
                    candidate = nil
                    isSuppressed = true
                    return []
                }
                candidate = nil
                let synchronized = sample.timestamp >= first.startedAt
                    && sample.timestamp - first.startedAt <= configuration.twoFingerTapSyncTolerance
                let originCentroid = centroid([
                    first.lastLocation,
                    sample.location
                ])
                chord = Chord(
                    touches: [
                        ChordTouch(
                            identifier: first.identifier,
                            origin: first.origin,
                            startedAt: first.startedAt,
                            location: first.lastLocation
                        ),
                        ChordTouch(
                            identifier: sample.identifier,
                            origin: sample.location,
                            startedAt: sample.timestamp,
                            location: sample.location
                        )
                    ],
                    originCentroid: originCentroid,
                    emittedCentroid: originCentroid,
                    isClickEligible: synchronized && !first.isMoving && first.isClickEligible,
                    lastTimestamp: max(first.startedAt, sample.timestamp),
                    samples: [CentroidSample(timestamp: sample.timestamp, point: originCentroid)]
                )
                return []
            }
            chord = nil
            isSuppressed = true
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
            landedInPalmGuard: surface.map { configuration.palmRejection.contains(sample.location, in: $0) } ?? false,
            lastLocation: sample.location,
            lastTimestamp: sample.timestamp
        )
        return []
    }

    private func moved(_ sample: TouchSample) -> [TouchpadEffect] {
        if var currentChord = chord {
            guard let index = currentChord.touches.firstIndex(where: { $0.identifier == sample.identifier }) else {
                return []
            }
            if currentChord.touches.count == 3 {
                let effects = updateThreeFingerChord(&currentChord, index: index, sample: sample)
                chord = currentChord
                return effects
            }
            let effects = updateChord(&currentChord, index: index, sample: sample)
            chord = currentChord
            return effects
        }
        guard !isSuppressed,
              var current = candidate,
              current.identifier == sample.identifier else {
            return []
        }
        guard activeTouches.count == 1 || current.isMoving else {
            return []
        }
        if current.landedInPalmGuard {
            current.lastLocation = sample.location
            if sample.timestamp >= current.lastTimestamp {
                current.lastTimestamp = sample.timestamp
            }
            if exceedsClickTolerance(
                startedAt: current.startedAt,
                origin: current.origin,
                location: sample.location,
                timestamp: sample.timestamp
            ) {
                current.isClickEligible = false
            }
            candidate = current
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
        let scaled = pointerMovement(for: delta, elapsed: elapsed)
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
        if var currentChord = chord {
            guard let index = currentChord.touches.firstIndex(where: { $0.identifier == sample.identifier }) else {
                return []
            }
            if currentChord.touches.count == 3 {
                let wasDragging = currentChord.isDragging
                currentChord.isDragging = false
                currentChord.bufferedPointer = .zero
                currentChord.isClickEligible = false
                currentChord.touches[index].isLifted = true
                currentChord.hasLifted = true
                if currentChord.touches.allSatisfy({ $0.isLifted }) {
                    chord = nil
                    candidate = nil
                    inertia = nil
                    isSuppressed = !activeTouches.isEmpty
                } else {
                    chord = currentChord
                }
                return wasDragging ? [.dragEnded] : []
            }
            let effects = updateChord(&currentChord, index: index, sample: sample)
            currentChord.touches[index].isLifted = true
            currentChord.hasLifted = true
            if currentChord.touches.allSatisfy({ $0.isLifted }) {
                chord = nil
                candidate = nil
                isSuppressed = !activeTouches.isEmpty
                if currentChord.isScrolling {
                    inertia = inertiaAfterRelease(of: currentChord, at: sample.timestamp)
                    return effects
                }
                inertia = nil
                return currentChord.isClickEligible ? [.rightClick] : []
            }
            chord = currentChord
            return effects
        }
        if isSuppressed {
            if activeTouches.isEmpty {
                isSuppressed = false
            }
            return []
        }
        guard let current = candidate, current.identifier == sample.identifier else {
            return []
        }
        candidate = nil
        isSuppressed = !activeTouches.isEmpty
        let elapsed = max(0, sample.timestamp - current.startedAt)
        let distanceFromOrigin = hypot(
            sample.location.x - current.origin.x,
            sample.location.y - current.origin.y
        )
        guard !current.landedInPalmGuard else {
            return []
        }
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

    private func updateChord(
        _ currentChord: inout Chord,
        index: Int,
        sample: TouchSample
    ) -> [TouchpadEffect] {
        let touch = currentChord.touches[index]
        guard sample.timestamp >= touch.startedAt,
              sample.timestamp >= currentChord.lastTimestamp else {
            currentChord.isClickEligible = false
            return []
        }
        if exceedsClickTolerance(
            startedAt: touch.startedAt,
            origin: touch.origin,
            location: sample.location,
            timestamp: sample.timestamp
        ) {
            currentChord.isClickEligible = false
        }
        currentChord.lastTimestamp = sample.timestamp
        guard !touch.isLifted, !currentChord.hasLifted else {
            return []
        }
        currentChord.touches[index].location = sample.location
        let newCentroid = centroid(currentChord.touches.map(\.location))
        guard newCentroid.x.isFinite, newCentroid.y.isFinite else {
            return []
        }
        if !currentChord.isScrolling {
            let fromOrigin = ScrollDelta(
                dx: newCentroid.x - currentChord.originCentroid.x,
                dy: newCentroid.y - currentChord.originCentroid.y
            )
            guard hypot(fromOrigin.dx, fromOrigin.dy) > configuration.movementTolerance else {
                if newCentroid != currentChord.emittedCentroid {
                    recordCentroid(
                        CentroidSample(timestamp: sample.timestamp, point: newCentroid),
                        in: &currentChord
                    )
                    currentChord.emittedCentroid = newCentroid
                }
                return []
            }
            currentChord.isScrolling = true
            currentChord.isClickEligible = false
            currentChord.emittedCentroid = newCentroid
            currentChord.lastScrollTimestamp = sample.timestamp
            recordCentroid(
                CentroidSample(timestamp: sample.timestamp, point: newCentroid),
                in: &currentChord
            )
            return scrollEffect(rawDX: fromOrigin.dx, rawDY: fromOrigin.dy).map { [$0] } ?? []
        }
        let delta = ScrollDelta(
            dx: newCentroid.x - currentChord.emittedCentroid.x,
            dy: newCentroid.y - currentChord.emittedCentroid.y
        )
        currentChord.emittedCentroid = newCentroid
        guard delta != .zero else {
            return []
        }
        currentChord.lastScrollTimestamp = sample.timestamp
        recordCentroid(
            CentroidSample(timestamp: sample.timestamp, point: newCentroid),
            in: &currentChord
        )
        return scrollEffect(rawDX: delta.dx, rawDY: delta.dy).map { [$0] } ?? []
    }

    private func updateThreeFingerChord(
        _ currentChord: inout Chord,
        index: Int,
        sample: TouchSample
    ) -> [TouchpadEffect] {
        let touch = currentChord.touches[index]
        guard sample.timestamp >= touch.startedAt,
              sample.timestamp >= currentChord.lastTimestamp,
              !touch.isLifted,
              !currentChord.hasLifted else {
            return []
        }
        let previousCentroid = currentChord.emittedCentroid
        currentChord.touches[index].location = sample.location
        let newCentroid = centroid(currentChord.touches.map(\.location))
        guard newCentroid.x.isFinite, newCentroid.y.isFinite else {
            return []
        }
        let previousTimestamp = currentChord.lastTimestamp
        currentChord.lastTimestamp = sample.timestamp
        currentChord.emittedCentroid = newCentroid
        let rawDelta = PointerDelta(
            dx: newCentroid.x - previousCentroid.x,
            dy: newCentroid.y - previousCentroid.y
        )
        guard rawDelta.isFinite else {
            return []
        }
        var frame: PointerMotionFrame
        if let existing = currentChord.pointerFrame, existing.timestamp == sample.timestamp {
            frame = existing
        } else {
            frame = PointerMotionFrame(
                timestamp: sample.timestamp,
                elapsed: sample.timestamp - previousTimestamp
            )
        }
        frame.rawDelta = PointerDelta(
            dx: frame.rawDelta.dx + rawDelta.dx,
            dy: frame.rawDelta.dy + rawDelta.dy
        )
        let desiredFrameMovement = pointerMovement(for: frame.rawDelta, elapsed: frame.elapsed)
        guard desiredFrameMovement.isFinite else {
            currentChord.pointerFrame = nil
            return []
        }
        let scaled = PointerDelta(
            dx: desiredFrameMovement.dx - frame.emitted.dx,
            dy: desiredFrameMovement.dy - frame.emitted.dy
        )
        frame.emitted = desiredFrameMovement
        currentChord.pointerFrame = frame
        guard scaled.isFinite else {
            return []
        }
        if currentChord.isDragging {
            guard scaled != .zero else {
                return []
            }
            return [.pointerMoved(scaled)]
        }
        currentChord.bufferedPointer = PointerDelta(
            dx: currentChord.bufferedPointer.dx + scaled.dx,
            dy: currentChord.bufferedPointer.dy + scaled.dy
        )
        let distanceFromOrigin = hypot(
            newCentroid.x - currentChord.originCentroid.x,
            newCentroid.y - currentChord.originCentroid.y
        )
        guard distanceFromOrigin > configuration.movementTolerance else {
            return []
        }
        let initialMovement = currentChord.bufferedPointer
        currentChord.bufferedPointer = .zero
        currentChord.isDragging = true
        currentChord.isClickEligible = false
        var effects: [TouchpadEffect] = [.dragStarted]
        if initialMovement.isFinite, initialMovement != .zero {
            effects.append(.pointerMoved(initialMovement))
        }
        return effects
    }

    private func recordCentroid(_ sample: CentroidSample, in chord: inout Chord) {
        if let last = chord.samples.last, last.timestamp == sample.timestamp {
            if chord.samples.count >= 2,
               chord.samples[chord.samples.count - 2].timestamp == sample.timestamp {
                chord.samples[chord.samples.count - 1] = sample
            } else {
                chord.samples.append(sample)
            }
        } else {
            chord.samples.append(sample)
        }
        let cutoff = sample.timestamp - configuration.scroll.velocityWindow
        if let firstRetained = chord.samples.firstIndex(where: { $0.timestamp >= cutoff }),
           firstRetained > 0 {
            chord.samples.removeFirst(firstRetained)
        }
    }

    private func exceedsClickTolerance(
        startedAt: TimeInterval,
        origin: TouchPoint,
        location: TouchPoint,
        timestamp: TimeInterval
    ) -> Bool {
        timestamp < startedAt
            || timestamp - startedAt > configuration.clickTimeLimit
            || hypot(location.x - origin.x, location.y - origin.y) > configuration.movementTolerance
    }

    private func centroid(_ points: [TouchPoint]) -> TouchPoint {
        let count = Double(points.count)
        return TouchPoint(
            x: points.reduce(0) { $0 + $1.x } / count,
            y: points.reduce(0) { $0 + $1.y } / count
        )
    }

    private func pointerMovement(for delta: PointerDelta, elapsed: TimeInterval) -> PointerDelta {
        let distance = hypot(delta.dx, delta.dy)
        let speed = elapsed > 0 ? distance / elapsed : 0
        let gain = configuration.pointer.gain(forSpeed: speed)
        return PointerDelta(dx: delta.dx * gain, dy: delta.dy * gain)
    }

    private func scrollEffect(rawDX: Double, rawDY: Double) -> TouchpadEffect? {
        let direction = configuration.naturalScrolling ? 1.0 : -1.0
        let delta = ScrollDelta(
            dx: rawDX * configuration.scroll.gain * direction,
            dy: rawDY * configuration.scroll.gain * direction
        )
        guard delta.isFinite, delta != .zero else {
            return nil
        }
        return .scroll(delta)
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
        let scaled = pointerMovement(for: delta, elapsed: elapsed)
        let movement = PointerDelta(
            dx: current.buffered.dx + scaled.dx,
            dy: current.buffered.dy + scaled.dy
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
        if let currentChord = chord, currentChord.touches.contains(where: { $0.identifier == identifier }) {
            let wasDragging = currentChord.isDragging
            chord = nil
            candidate = nil
            isSuppressed = !activeTouches.isEmpty
            lastCompletedClick = nil
            inertia = nil
            return wasDragging ? [.dragEnded] : []
        }
        if chord != nil {
            return []
        }
        if let current = candidate, current.identifier == identifier {
            candidate = nil
            isSuppressed = !activeTouches.isEmpty
            lastCompletedClick = nil
            return []
        }
        if activeTouches.isEmpty {
            isSuppressed = false
        }
        return []
    }

    private func inertiaAfterRelease(of chord: Chord, at releaseTime: TimeInterval) -> Inertia? {
        guard let lastScrollTimestamp = chord.lastScrollTimestamp,
              releaseTime >= lastScrollTimestamp,
              releaseTime - lastScrollTimestamp <= configuration.scroll.releaseDelay else {
            return nil
        }
        let cutoff = releaseTime - configuration.scroll.velocityWindow
        guard let oldest = chord.samples.first(where: { $0.timestamp >= cutoff && $0.timestamp < releaseTime }) else {
            return nil
        }
        let duration = releaseTime - oldest.timestamp
        guard duration > 0 else {
            return nil
        }
        var velocityX = (chord.emittedCentroid.x - oldest.point.x) / duration
        var velocityY = (chord.emittedCentroid.y - oldest.point.y) / duration
        guard velocityX.isFinite, velocityY.isFinite else {
            return nil
        }
        let rawSpeed = hypot(velocityX, velocityY)
        let pixelSpeed = rawSpeed * configuration.scroll.gain
        guard pixelSpeed >= configuration.scroll.minimumInertiaSpeed else {
            return nil
        }
        if pixelSpeed > configuration.scroll.maximumSpeed {
            let scale = configuration.scroll.maximumSpeed / pixelSpeed
            velocityX *= scale
            velocityY *= scale
        }
        return Inertia(velocityX: velocityX, velocityY: velocityY, lastTimestamp: releaseTime)
    }
}
