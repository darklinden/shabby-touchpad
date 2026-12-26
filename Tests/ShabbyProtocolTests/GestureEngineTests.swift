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

    func testJitterWithinToleranceProducesClickWithoutMovementOrResidue() throws {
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
            [.leftClick(.single)]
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

    func testTapAtTimeAndDistanceLimitsSuppressesJitterAndEmitsOneLeftClick() throws {
        let engine = GestureEngine(configuration: try clickConfiguration())
        let finger = TouchIdentifier(rawValue: 1)
        let origin = TouchPoint(x: 100, y: 100)

        XCTAssertEqual(
            engine.handle(TouchSample(identifier: finger, phase: .began, location: origin, timestamp: 10)),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .moved,
                    location: TouchPoint(x: 103, y: 98),
                    timestamp: 10.05
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .moved,
                    location: TouchPoint(x: 98, y: 101),
                    timestamp: 10.1
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .ended,
                    location: TouchPoint(x: 105, y: 100),
                    timestamp: 10.25
                )
            ),
            [.leftClick(.single)]
        )
    }

    func testTapJustBeyondClickTimeLimitDoesNotClick() throws {
        let engine = GestureEngine(configuration: try clickConfiguration())
        let finger = TouchIdentifier(rawValue: 1)
        let origin = TouchPoint(x: 40, y: 80)

        _ = engine.handle(TouchSample(identifier: finger, phase: .began, location: origin, timestamp: 3))
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .ended,
                    location: TouchPoint(x: 43, y: 83),
                    timestamp: 3.250001
                )
            ),
            []
        )
    }

    func testStationaryLongPressEmitsNothingAndLiftDoesNotClick() throws {
        let engine = GestureEngine(configuration: try clickConfiguration())
        let finger = TouchIdentifier(rawValue: 1)
        let origin = TouchPoint(x: 60, y: 60)

        XCTAssertEqual(
            engine.handle(TouchSample(identifier: finger, phase: .began, location: origin, timestamp: 0)),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: finger, phase: .ended, location: origin, timestamp: 0.250001)
            ),
            []
        )
    }

    func testMovementJustBeyondToleranceMovesAndLiftNeverClicksEvenAfterReturn() throws {
        let engine = GestureEngine(configuration: try clickConfiguration())
        let finger = TouchIdentifier(rawValue: 1)
        let origin = TouchPoint(x: 50, y: 70)

        _ = engine.handle(TouchSample(identifier: finger, phase: .began, location: origin, timestamp: 2))
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .moved,
                    location: TouchPoint(x: 55, y: 70),
                    timestamp: 2.02
                )
            ),
            []
        )
        let crossed = engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .moved,
                    location: TouchPoint(x: 55.25, y: 70),
                    timestamp: 2.04
                )
            )
        guard case .pointerMoved(let initial)? = crossed.first else {
            XCTFail("Expected pointer movement, got \(crossed)")
            return
        }
        XCTAssertEqual(crossed.count, 1)
        XCTAssertEqual(initial, PointerDelta(dx: 5.25, dy: 0))
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .moved,
                    location: origin,
                    timestamp: 2.06
                )
            ),
            [.pointerMoved(PointerDelta(dx: -5.25, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: finger, phase: .ended, location: origin, timestamp: 2.07)
            ),
            []
        )
    }

    func testHeldFingerLaterMovesAsOrdinaryPointerAndLiftDoesNotClick() throws {
        let engine = GestureEngine(configuration: try clickConfiguration())
        let finger = TouchIdentifier(rawValue: 1)
        let origin = TouchPoint(x: 20, y: 30)

        _ = engine.handle(TouchSample(identifier: finger, phase: .began, location: origin, timestamp: 20))
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .moved,
                    location: TouchPoint(x: 23, y: 30),
                    timestamp: 20.3
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .moved,
                    location: TouchPoint(x: 28, y: 30),
                    timestamp: 20.32
                )
            ),
            [.pointerMoved(PointerDelta(dx: 8, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .moved,
                    location: TouchPoint(x: 31, y: 30),
                    timestamp: 20.34
                )
            ),
            [.pointerMoved(PointerDelta(dx: 3, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: finger,
                    phase: .ended,
                    location: TouchPoint(x: 31, y: 30),
                    timestamp: 20.36
                )
            ),
            []
        )
    }

    func testEndedSampleBeyondToleranceEmitsBufferedMovementWithoutClick() throws {
        let engine = GestureEngine(configuration: try clickConfiguration())
        let first = TouchIdentifier(rawValue: 1)
        let second = TouchIdentifier(rawValue: 2)
        let origin = TouchPoint(x: 10, y: 10)

        _ = engine.handle(TouchSample(identifier: first, phase: .began, location: origin, timestamp: 1))
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: first,
                    phase: .moved,
                    location: TouchPoint(x: 13, y: 10),
                    timestamp: 1.05
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: first,
                    phase: .ended,
                    location: TouchPoint(x: 18, y: 10),
                    timestamp: 1.1
                )
            ),
            [.pointerMoved(PointerDelta(dx: 8, dy: 0))]
        )

        _ = engine.handle(TouchSample(identifier: second, phase: .began, location: origin, timestamp: 2))
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .moved,
                    location: TouchPoint(x: 16, y: 10),
                    timestamp: 2.05
                )
            ),
            [.pointerMoved(PointerDelta(dx: 6, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .ended,
                    location: TouchPoint(x: 19, y: 10),
                    timestamp: 2.1
                )
            ),
            [.pointerMoved(PointerDelta(dx: 3, dy: 0))]
        )
    }

    func testReversedTouchTimestampsDoNotClickOrSeedDoubleClick() throws {
        let engine = GestureEngine(configuration: try clickConfiguration())
        let first = TouchIdentifier(rawValue: 1)
        let second = TouchIdentifier(rawValue: 2)
        let third = TouchIdentifier(rawValue: 3)
        let origin = TouchPoint(x: 30, y: 30)

        _ = engine.handle(TouchSample(identifier: first, phase: .began, location: origin, timestamp: 10))
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: first, phase: .ended, location: origin, timestamp: 9)
            ),
            []
        )
        _ = engine.handle(TouchSample(identifier: second, phase: .began, location: origin, timestamp: 9.1))
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: second, phase: .ended, location: origin, timestamp: 9.2)
            ),
            [.leftClick(.single)]
        )
        _ = engine.handle(TouchSample(identifier: third, phase: .began, location: origin, timestamp: 10))
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: third,
                    phase: .moved,
                    location: TouchPoint(x: 32, y: 30),
                    timestamp: 9.9
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: third, phase: .ended, location: origin, timestamp: 10.05)
            ),
            []
        )
    }

    func testRapidSecondTapAtDoubleClickWindowBoundaryProducesClickCountTwo() throws {
        let engine = GestureEngine(configuration: try clickConfiguration())
        let first = TouchIdentifier(rawValue: 1)
        let second = TouchIdentifier(rawValue: 2)
        let origin = TouchPoint(x: 120, y: 140)

        _ = engine.handle(TouchSample(identifier: first, phase: .began, location: origin, timestamp: 1))
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: first,
                    phase: .ended,
                    location: TouchPoint(x: 122, y: 139),
                    timestamp: 1.08
                )
            ),
            [.leftClick(.single)]
        )
        XCTAssertEqual(
            engine.handle(TouchSample(identifier: second, phase: .began, location: origin, timestamp: 1.38)),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .moved,
                    location: TouchPoint(x: 118, y: 142),
                    timestamp: 1.41
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .ended,
                    location: TouchPoint(x: 118, y: 142),
                    timestamp: 1.43
                )
            ),
            [.leftClick(.double)]
        )
    }

    func testSecondTapBeyondDoubleClickWindowIsASingleClick() throws {
        let engine = GestureEngine(configuration: try clickConfiguration())
        let first = TouchIdentifier(rawValue: 1)
        let second = TouchIdentifier(rawValue: 2)
        let origin = TouchPoint(x: 90, y: 90)

        _ = engine.handle(TouchSample(identifier: first, phase: .began, location: origin, timestamp: 4))
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: first, phase: .ended, location: origin, timestamp: 4.08)
            ),
            [.leftClick(.single)]
        )
        XCTAssertEqual(
            engine.handle(TouchSample(identifier: second, phase: .began, location: origin, timestamp: 4.380001)),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: second, phase: .ended, location: origin, timestamp: 4.45)
            ),
            [.leftClick(.single)]
        )
    }

    func testHeldSecondTapNeverClicksOrDragsAndLaterMotionStillMoves() throws {
        let engine = GestureEngine(configuration: try clickConfiguration())
        let first = TouchIdentifier(rawValue: 1)
        let second = TouchIdentifier(rawValue: 2)
        let origin = TouchPoint(x: 200, y: 220)

        _ = engine.handle(TouchSample(identifier: first, phase: .began, location: origin, timestamp: 7))
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: first, phase: .ended, location: origin, timestamp: 7.06)
            ),
            [.leftClick(.single)]
        )
        XCTAssertEqual(
            engine.handle(TouchSample(identifier: second, phase: .began, location: origin, timestamp: 7.2)),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .moved,
                    location: TouchPoint(x: 202, y: 220),
                    timestamp: 7.46
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .moved,
                    location: TouchPoint(x: 207, y: 220),
                    timestamp: 7.48
                )
            ),
            [.pointerMoved(PointerDelta(dx: 7, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .ended,
                    location: TouchPoint(x: 207, y: 220),
                    timestamp: 7.5
                )
            ),
            []
        )
    }

    func testSecondTapBeyondToleranceOnlyMovesAndClearsDoubleClickSequence() throws {
        let engine = GestureEngine(configuration: try clickConfiguration())
        let first = TouchIdentifier(rawValue: 1)
        let second = TouchIdentifier(rawValue: 2)
        let third = TouchIdentifier(rawValue: 3)
        let origin = TouchPoint(x: 75, y: 85)

        _ = engine.handle(TouchSample(identifier: first, phase: .began, location: origin, timestamp: 9))
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: first, phase: .ended, location: origin, timestamp: 9.05)
            ),
            [.leftClick(.single)]
        )
        XCTAssertEqual(
            engine.handle(TouchSample(identifier: second, phase: .began, location: origin, timestamp: 9.12)),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .moved,
                    location: TouchPoint(x: 78, y: 85),
                    timestamp: 9.14
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .moved,
                    location: TouchPoint(x: 81, y: 85),
                    timestamp: 9.16
                )
            ),
            [.pointerMoved(PointerDelta(dx: 6, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .moved,
                    location: TouchPoint(x: 85, y: 85),
                    timestamp: 9.18
                )
            ),
            [.pointerMoved(PointerDelta(dx: 4, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: second, phase: .ended, location: TouchPoint(x: 85, y: 85), timestamp: 9.2)
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(TouchSample(identifier: third, phase: .began, location: origin, timestamp: 9.25)),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: third, phase: .ended, location: origin, timestamp: 9.3)
            ),
            [.leftClick(.single)]
        )
    }

    func testCancelledTapAndCompetingTouchNeverClickOrExtendDoubleClickSequence() throws {
        let engine = GestureEngine(configuration: try clickConfiguration())
        let first = TouchIdentifier(rawValue: 1)
        let second = TouchIdentifier(rawValue: 2)
        let third = TouchIdentifier(rawValue: 3)
        let fourth = TouchIdentifier(rawValue: 4)
        let origin = TouchPoint(x: 30, y: 40)

        _ = engine.handle(TouchSample(identifier: first, phase: .began, location: origin, timestamp: 0))
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: first, phase: .ended, location: origin, timestamp: 0.05)
            ),
            [.leftClick(.single)]
        )
        XCTAssertEqual(
            engine.handle(TouchSample(identifier: second, phase: .began, location: origin, timestamp: 0.1)),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: third,
                    phase: .began,
                    location: TouchPoint(x: 180, y: 200),
                    timestamp: 0.12
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: second, phase: .ended, location: origin, timestamp: 0.14)
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: third,
                    phase: .ended,
                    location: TouchPoint(x: 180, y: 200),
                    timestamp: 0.16
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(TouchSample(identifier: fourth, phase: .began, location: origin, timestamp: 0.2)),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: fourth, phase: .ended, location: origin, timestamp: 0.25)
            ),
            [.leftClick(.single)]
        )
        XCTAssertEqual(
            engine.handle(TouchSample(identifier: fourth, phase: .began, location: origin, timestamp: 0.3)),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: fourth, phase: .cancelled, location: origin, timestamp: 0.35)
            ),
            []
        )
    }

    func testExplicitCancelClearsPendingDoubleClickSequence() throws {
        let engine = GestureEngine(configuration: try clickConfiguration())
        let first = TouchIdentifier(rawValue: 1)
        let second = TouchIdentifier(rawValue: 2)
        let origin = TouchPoint(x: 10, y: 10)

        _ = engine.handle(TouchSample(identifier: first, phase: .began, location: origin, timestamp: 5))
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: first, phase: .ended, location: origin, timestamp: 5.05)
            ),
            [.leftClick(.single)]
        )
        engine.cancel()
        _ = engine.handle(TouchSample(identifier: second, phase: .began, location: origin, timestamp: 5.1))
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: second, phase: .ended, location: origin, timestamp: 5.15)
            ),
            [.leftClick(.single)]
        )
    }

    private func clickConfiguration(
        movementTolerance: Double = 5,
        clickTimeLimit: Double = 0.25,
        doubleClickInterval: Double = 0.3
    ) throws -> GestureConfiguration {
        try GestureConfiguration(
            pointer: PointerConfiguration(
                sensitivity: 1,
                baseGain: 1,
                accelerationStrength: 0,
                accelerationStartSpeed: 100,
                accelerationFullSpeed: 1_000
            ),
            movementTolerance: movementTolerance,
            clickTimeLimit: clickTimeLimit,
            doubleClickInterval: doubleClickInterval
        )
    }
}
