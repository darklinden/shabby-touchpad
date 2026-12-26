import ShabbyTouchpadDomain
import XCTest

final class GestureEngineTests: XCTestCase {
    func testSingleFingerBeyondToleranceEmitsScaledRelativePointerMovement() throws {
        let configuration = try GestureConfiguration(
            pointer: PointerConfiguration(
                sensitivity: 1.5,
                baseGain: 2,
                accelerationStrength: 0,
                accelerationStartSpeed: 100,
                accelerationFullSpeed: 1_000
            ),
            movementTolerance: 5
        )
        let engine = GestureEngine(configuration: configuration)
        let finger = TouchIdentifier(rawValue: 1)
        let start = TouchPoint(x: 120, y: 300)

        XCTAssertEqual(
            engine.handle(TouchSample(identifier: finger, phase: .began, location: start, timestamp: 10)),
            []
        )
        let moved = engine.handle(
            TouchSample(
                identifier: finger,
                phase: .moved,
                location: TouchPoint(x: 130, y: 296),
                timestamp: 10.5
            )
        )

        XCTAssertEqual(moved, [.pointerMoved(PointerDelta(dx: 30, dy: -12))])
    }

    func testJitterWithinToleranceAndLiftProduceNoMovementOrResidue() throws {
        let configuration = try GestureConfiguration(
            pointer: PointerConfiguration(
                sensitivity: 1,
                baseGain: 1,
                accelerationStrength: 0,
                accelerationStartSpeed: 100,
                accelerationFullSpeed: 1_000
            ),
            movementTolerance: 5
        )
        let engine = GestureEngine(configuration: configuration)
        let firstTap = TouchIdentifier(rawValue: 1)
        let start = TouchPoint(x: 200, y: 200)

        XCTAssertEqual(engine.handle(TouchSample(identifier: firstTap, phase: .began, location: start, timestamp: 1)), [])
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: firstTap,
                    phase: .moved,
                    location: TouchPoint(x: 204, y: 200),
                    timestamp: 1.02
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: firstTap,
                    phase: .moved,
                    location: TouchPoint(x: 197, y: 200),
                    timestamp: 1.04
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: firstTap,
                    phase: .ended,
                    location: TouchPoint(x: 197, y: 200),
                    timestamp: 1.06
                )
            ),
            []
        )

        let second = TouchIdentifier(rawValue: 2)
        let freshStart = TouchPoint(x: 300, y: 280)
        XCTAssertEqual(
            engine.handle(TouchSample(identifier: second, phase: .began, location: freshStart, timestamp: 2)),
            []
        )
        let drag = engine.handle(
            TouchSample(
                identifier: second,
                phase: .moved,
                location: TouchPoint(x: 310, y: 280),
                timestamp: 2.4
            )
        )

        XCTAssertEqual(drag, [.pointerMoved(PointerDelta(dx: 10, dy: 0))])
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .ended,
                    location: TouchPoint(x: 310, y: 280),
                    timestamp: 2.42
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .moved,
                    location: TouchPoint(x: 330, y: 280),
                    timestamp: 2.44
                )
            ),
            []
        )
    }

    func testToleranceBoundaryDoesNotEmitUntilExceededThenIncludesBufferedMovement() throws {
        let configuration = try GestureConfiguration(
            pointer: PointerConfiguration(
                sensitivity: 1,
                baseGain: 1,
                accelerationStrength: 0,
                accelerationStartSpeed: 100,
                accelerationFullSpeed: 1_000
            ),
            movementTolerance: 5
        )
        let engine = GestureEngine(configuration: configuration)
        let finger = TouchIdentifier(rawValue: 1)
        let start = TouchPoint(x: 50, y: 50)

        _ = engine.handle(TouchSample(identifier: finger, phase: .began, location: start, timestamp: 0))
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .moved,
                    location: TouchPoint(x: 55, y: 50),
                    timestamp: 0.1
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .moved,
                    location: TouchPoint(x: 56, y: 50),
                    timestamp: 0.2
                )
            ),
            [.pointerMoved(PointerDelta(dx: 6, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .moved,
                    location: TouchPoint(x: 60, y: 50),
                    timestamp: 0.3
                )
            ),
            [.pointerMoved(PointerDelta(dx: 4, dy: 0))]
        )
    }

    func testSameRelativeMotionFromDifferentStartsProducesIdenticalOutput() throws {
        let configuration = try GestureConfiguration(
            pointer: PointerConfiguration(
                sensitivity: 1.25,
                baseGain: 1.4,
                accelerationStrength: 0.8,
                accelerationStartSpeed: 100,
                accelerationFullSpeed: 1_500
            ),
            movementTolerance: 4
        )
        let offsets = [
            TouchPoint(x: 0, y: 0),
            TouchPoint(x: 18, y: 44),
            TouchPoint(x: -7, y: 90),
            TouchPoint(x: 40, y: -25)
        ]
        let movement = [
            (TouchPoint(x: 8, y: 0), 0.4),
            (TouchPoint(x: 24, y: 12), 0.42),
            (TouchPoint(x: 40, y: 36), 0.45),
            (TouchPoint(x: 55, y: 44), 0.49)
        ]

        let outputs = try offsets.map { origin in
            let engine = GestureEngine(configuration: configuration)
            let finger = TouchIdentifier(rawValue: 7)
            var result: [TouchpadEffect] = []
            result += engine.handle(
                TouchSample(identifier: finger, phase: .began, location: origin, timestamp: 5)
            )
            for (position, time) in movement {
                let location = TouchPoint(x: origin.x + position.x, y: origin.y + position.y)
                result += engine.handle(
                    TouchSample(identifier: finger, phase: .moved, location: location, timestamp: time)
                )
            }
            return result
        }

        XCTAssertFalse(try XCTUnwrap(outputs.first).isEmpty)
        for output in outputs.dropFirst() {
            XCTAssertEqual(output, outputs[0])
        }
    }

    func testPointerAccelerationIncreasesFastMotionAndSaturatesWithoutReversing() throws {
        let configuration = try GestureConfiguration(
            pointer: PointerConfiguration(
                sensitivity: 1,
                baseGain: 1,
                accelerationStrength: 1,
                accelerationStartSpeed: 100,
                accelerationFullSpeed: 1_000
            ),
            movementTolerance: 5
        )
        let finger = TouchIdentifier(rawValue: 1)

        func movement(forElapsed elapsed: Double) -> PointerDelta {
            let engine = GestureEngine(configuration: configuration)
            let start = TouchPoint(x: 100, y: 100)
            _ = engine.handle(TouchSample(identifier: finger, phase: .began, location: start, timestamp: 3))
            let effects = engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .moved,
                    location: TouchPoint(x: 120, y: 100),
                    timestamp: 3 + elapsed
                )
            )
            guard case .pointerMoved(let delta)? = effects.first else {
                XCTFail("Expected pointer movement, got \(effects)")
                return .zero
            }
            return delta
        }

        let slow = movement(forElapsed: 0.4)
        let fast = movement(forElapsed: 0.02)
        let beyondSaturation = movement(forElapsed: 0.01)

        XCTAssertEqual(slow, PointerDelta(dx: 20, dy: 0))
        XCTAssertEqual(fast, PointerDelta(dx: 40, dy: 0))
        XCTAssertEqual(beyondSaturation, fast)
        XCTAssertGreaterThan(fast.dx, slow.dx)
        XCTAssertEqual(slow.dy, 0)
        XCTAssertEqual(fast.dy, 0)
    }

    func testStableIdentityAndCompetingTouchesSuppressPointerMovement() throws {
        let configuration = try GestureConfiguration(
            pointer: PointerConfiguration(
                sensitivity: 1,
                baseGain: 1,
                accelerationStrength: 0,
                accelerationStartSpeed: 100,
                accelerationFullSpeed: 1_000
            ),
            movementTolerance: 3
        )
        let engine = GestureEngine(configuration: configuration)
        let first = TouchIdentifier(rawValue: 10)
        let second = TouchIdentifier(rawValue: 11)
        let third = TouchIdentifier(rawValue: 12)
        let origin = TouchPoint(x: 100, y: 100)

        _ = engine.handle(TouchSample(identifier: first, phase: .began, location: origin, timestamp: 0))
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .moved,
                    location: TouchPoint(x: 130, y: 100),
                    timestamp: 0.2
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: first,
                    phase: .moved,
                    location: TouchPoint(x: 108, y: 100),
                    timestamp: 0.4
                )
            ),
            [.pointerMoved(PointerDelta(dx: 8, dy: 0))]
        )

        _ = engine.handle(
            TouchSample(
                identifier: second,
                phase: .began,
                location: TouchPoint(x: 200, y: 100),
                timestamp: 0.41
            )
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: first,
                    phase: .moved,
                    location: TouchPoint(x: 140, y: 100),
                    timestamp: 0.6
                )
            ),
            []
        )
        _ = engine.handle(
            TouchSample(
                identifier: first,
                phase: .ended,
                location: TouchPoint(x: 140, y: 100),
                timestamp: 0.61
            )
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .moved,
                    location: TouchPoint(x: 230, y: 100),
                    timestamp: 0.8
                )
            ),
            []
        )
        _ = engine.handle(
            TouchSample(
                identifier: second,
                phase: .ended,
                location: TouchPoint(x: 230, y: 100),
                timestamp: 0.81
            )
        )

        _ = engine.handle(
            TouchSample(
                identifier: third,
                phase: .began,
                location: TouchPoint(x: 50, y: 50),
                timestamp: 1
            )
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: third,
                    phase: .moved,
                    location: TouchPoint(x: 60, y: 50),
                    timestamp: 1.4
                )
            ),
            [.pointerMoved(PointerDelta(dx: 10, dy: 0))]
        )
    }

    func testCancelStopsMovementAndDiscardsBufferedMotion() throws {
        let engine = GestureEngine(configuration: try GestureConfiguration(movementTolerance: 5))
        let finger = TouchIdentifier(rawValue: 1)
        let origin = TouchPoint(x: 20, y: 20)
        _ = engine.handle(TouchSample(identifier: finger, phase: .began, location: origin, timestamp: 0))
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .moved,
                    location: TouchPoint(x: 23, y: 20),
                    timestamp: 0.1
                )
            ),
            []
        )

        engine.cancel()

        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .moved,
                    location: TouchPoint(x: 80, y: 20),
                    timestamp: 0.2
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .cancelled,
                    location: TouchPoint(x: 80, y: 20),
                    timestamp: 0.21
                )
            ),
            []
        )
    }
}
