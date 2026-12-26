import Foundation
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

    func testStableIdentityKeepsEstablishedPointerMovementOwnedWhenCompetingTouchArrives() throws {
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
            [.pointerMoved(PointerDelta(dx: 32, dy: 0))]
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

    func testCompetingSecondTouchBecomesRightClickWithoutExtendingLeftDoubleClickSequence() throws {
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
            [.rightClick]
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

    func testSynchronizedTwoFingerTapEmitsOnlyOneRightClickAndDoesNotSeedDoubleClick() throws {
        let engine = GestureEngine(configuration: try clickConfiguration())
        let first = TouchIdentifier(rawValue: 1)
        let second = TouchIdentifier(rawValue: 2)
        let next = TouchIdentifier(rawValue: 3)
        let firstOrigin = TouchPoint(x: 120, y: 160)
        let secondOrigin = TouchPoint(x: 180, y: 170)

        XCTAssertEqual(
            engine.handle(TouchSample(identifier: first, phase: .began, location: firstOrigin, timestamp: 5)),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: second, phase: .began, location: secondOrigin, timestamp: 5.02)
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: first,
                    phase: .moved,
                    location: TouchPoint(x: firstOrigin.x + 2, y: firstOrigin.y - 1),
                    timestamp: 5.05
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .moved,
                    location: TouchPoint(x: secondOrigin.x - 1, y: secondOrigin.y + 2),
                    timestamp: 5.06
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: first,
                    phase: .ended,
                    location: TouchPoint(x: firstOrigin.x + 2, y: firstOrigin.y - 1),
                    timestamp: 5.1
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .ended,
                    location: TouchPoint(x: secondOrigin.x - 1, y: secondOrigin.y + 2),
                    timestamp: 5.12
                )
            ),
            [.rightClick]
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: next, phase: .began, location: firstOrigin, timestamp: 5.2)
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: next, phase: .ended, location: firstOrigin, timestamp: 5.25)
            ),
            [.leftClick(.single)]
        )
    }

    func testSecondFingerAfterEstablishedPointerMovementNeverBecomesRightClick() throws {
        let engine = GestureEngine(configuration: try clickConfiguration())
        let first = TouchIdentifier(rawValue: 1)
        let second = TouchIdentifier(rawValue: 2)
        let next = TouchIdentifier(rawValue: 3)
        let firstOrigin = TouchPoint(x: 100, y: 100)
        let secondOrigin = TouchPoint(x: 180, y: 100)

        _ = engine.handle(
            TouchSample(identifier: first, phase: .began, location: firstOrigin, timestamp: 1)
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: first,
                    phase: .moved,
                    location: TouchPoint(x: 125, y: 100),
                    timestamp: 1.03
                )
            ),
            [.pointerMoved(PointerDelta(dx: 25, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: first,
                    phase: .moved,
                    location: TouchPoint(x: 102, y: 100),
                    timestamp: 1.035
                )
            ),
            [.pointerMoved(PointerDelta(dx: -23, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: second, phase: .began, location: secondOrigin, timestamp: 1.04)
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: first, phase: .ended, location: TouchPoint(x: 102, y: 100), timestamp: 1.08)
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: second, phase: .ended, location: secondOrigin, timestamp: 1.1)
            ),
            []
        )
        XCTAssertFalse(engine.isInertiaActive)
        XCTAssertEqual(
            engine.handle(TouchSample(identifier: next, phase: .began, location: firstOrigin, timestamp: 1.2)),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: next, phase: .ended, location: firstOrigin, timestamp: 1.25)
            ),
            [.leftClick(.single)]
        )
    }

    func testScrollAndGestureConfigurationRejectNonFiniteAndOutOfRangeValues() {
        XCTAssertThrowsError(try ScrollConfiguration(gain: .nan)) {
            XCTAssertEqual($0 as? GestureConfigurationError, .nonFinite)
        }
        XCTAssertThrowsError(try ScrollConfiguration(minimumInertiaSpeed: -.infinity)) {
            XCTAssertEqual($0 as? GestureConfigurationError, .nonFinite)
        }
        XCTAssertThrowsError(try ScrollConfiguration(inertiaDecayRate: 0)) {
            XCTAssertEqual($0 as? GestureConfigurationError, .mustBePositive)
        }
        XCTAssertThrowsError(try ScrollConfiguration(releaseDelay: -0.1)) {
            XCTAssertEqual($0 as? GestureConfigurationError, .mustBePositive)
        }
        XCTAssertThrowsError(try ScrollConfiguration(minimumInertiaSpeed: 100, maximumSpeed: 99)) {
            XCTAssertEqual($0 as? GestureConfigurationError, .invalidInertiaRange)
        }
        XCTAssertThrowsError(try GestureConfiguration(twoFingerTapSyncTolerance: .nan)) {
            XCTAssertEqual($0 as? GestureConfigurationError, .nonFinite)
        }
        XCTAssertThrowsError(try GestureConfiguration(twoFingerTapSyncTolerance: 0)) {
            XCTAssertEqual($0 as? GestureConfigurationError, .mustBePositive)
        }
        XCTAssertNoThrow(try ScrollConfiguration(minimumInertiaSpeed: 100, maximumSpeed: 100))
    }

    func testInvalidStoredPreferencesFallBackWithoutPersistingOutOfRangeValues() throws {
        let suiteName = "ShabbyTouchpadTests.invalid.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = TouchpadPreferencesStore(defaults: defaults)
        defaults.set(Double.nan, forKey: "dev.shabby.touchpad.preferences.pointerSensitivity")
        defaults.set(false, forKey: "dev.shabby.touchpad.preferences.naturalScrolling")
        XCTAssertEqual(
            store.load(),
            TouchpadPreferences(pointerSensitivity: 1, naturalScrolling: false)
        )
        store.save(TouchpadPreferences(pointerSensitivity: 99, naturalScrolling: true))
        XCTAssertEqual(store.load(), .standard)
    }

    func testTwoFingerDiagonalMovementEmitsTwoAxisPixelScrollInsteadOfRightClick() throws {
        let engine = GestureEngine(configuration: try scrollTestConfiguration(gain: 1))
        let first = TouchIdentifier(rawValue: 1)
        let second = TouchIdentifier(rawValue: 2)
        let firstOrigin = TouchPoint(x: 100, y: 100)
        let secondOrigin = TouchPoint(x: 180, y: 120)

        _ = engine.handle(TouchSample(identifier: first, phase: .began, location: firstOrigin, timestamp: 1))
        _ = engine.handle(TouchSample(identifier: second, phase: .began, location: secondOrigin, timestamp: 1.01))
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: first,
                    phase: .moved,
                    location: TouchPoint(x: 90, y: 96),
                    timestamp: 1.04
                )
            ),
            [.scroll(ScrollDelta(dx: -5, dy: -2))]
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .moved,
                    location: TouchPoint(x: 170, y: 116),
                    timestamp: 1.04
                )
            ),
            [.scroll(ScrollDelta(dx: -5, dy: -2))]
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: first,
                    phase: .ended,
                    location: TouchPoint(x: 90, y: 96),
                    timestamp: 1.4
                )
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(
                    identifier: second,
                    phase: .ended,
                    location: TouchPoint(x: 170, y: 116),
                    timestamp: 1.41
                )
            ),
            []
        )
        XCTAssertEqual(engine.advance(to: 1.5), [])
    }

    func testNaturalScrollingSettingNegatesEveryLiveScrollSemanticDelta() throws {
        let natural = GestureEngine(
            configuration: try scrollTestConfiguration(gain: 1.5, naturalScrolling: true)
        )
        let reversed = GestureEngine(
            configuration: try scrollTestConfiguration(gain: 1.5, naturalScrolling: false)
        )
        let first = TouchIdentifier(rawValue: 1)
        let second = TouchIdentifier(rawValue: 2)
        let firstOrigin = TouchPoint(x: 100, y: 100)
        let secondOrigin = TouchPoint(x: 180, y: 120)
        let samples = [
            TouchSample(identifier: first, phase: .began, location: firstOrigin, timestamp: 2),
            TouchSample(identifier: second, phase: .began, location: secondOrigin, timestamp: 2.01),
            TouchSample(
                identifier: first,
                phase: .moved,
                location: TouchPoint(x: 118, y: 93),
                timestamp: 2.08
            ),
            TouchSample(
                identifier: second,
                phase: .moved,
                location: TouchPoint(x: 160, y: 113),
                timestamp: 2.08
            ),
            TouchSample(
                identifier: first,
                phase: .moved,
                location: TouchPoint(x: 124, y: 91),
                timestamp: 2.2
            )
        ]

        var naturalEffects: [TouchpadEffect] = []
        var reversedEffects: [TouchpadEffect] = []
        for sample in samples {
            naturalEffects += natural.handle(sample)
            reversedEffects += reversed.handle(sample)
        }

        XCTAssertGreaterThanOrEqual(naturalEffects.count, 2)
        XCTAssertEqual(naturalEffects.count, reversedEffects.count)
        for (naturalEffect, reversedEffect) in zip(naturalEffects, reversedEffects) {
            guard case .scroll(let expected) = naturalEffect,
                  case .scroll(let actual) = reversedEffect else {
                XCTFail("Expected only scroll effects, got \(naturalEffect) and \(reversedEffect)")
                return
            }
            XCTAssertEqual(expected, ScrollDelta(dx: expected.dx, dy: expected.dy))
            XCTAssertEqual(actual.dx, -expected.dx)
            XCTAssertEqual(actual.dy, -expected.dy)
            XCTAssertNotEqual(expected, .zero)
        }
        XCTAssertTrue(naturalEffects.contains { effect in
            guard case .scroll(let delta) = effect else { return false }
            return delta.dx > 0 && delta.dy < 0
        })
    }

    func testFastTwoFingerScrollReleaseCoastsWithDecayingTwoAxisInertiaAndNeverClicks() throws {
        let engine = GestureEngine(configuration: try scrollTestConfiguration(gain: 1))
        let first = TouchIdentifier(rawValue: 1)
        let second = TouchIdentifier(rawValue: 2)
        var effects: [TouchpadEffect] = []

        effects += engine.handle(
            TouchSample(identifier: first, phase: .began, location: TouchPoint(x: 100, y: 100), timestamp: 1)
        )
        effects += engine.handle(
            TouchSample(identifier: second, phase: .began, location: TouchPoint(x: 180, y: 120), timestamp: 1.01)
        )
        effects += engine.handle(
            TouchSample(identifier: first, phase: .moved, location: TouchPoint(x: 130, y: 110), timestamp: 1.03)
        )
        effects += engine.handle(
            TouchSample(identifier: second, phase: .moved, location: TouchPoint(x: 210, y: 130), timestamp: 1.03)
        )
        effects += engine.handle(
            TouchSample(identifier: first, phase: .moved, location: TouchPoint(x: 170, y: 130), timestamp: 1.06)
        )
        effects += engine.handle(
            TouchSample(identifier: second, phase: .moved, location: TouchPoint(x: 250, y: 150), timestamp: 1.06)
        )
        effects += engine.handle(
            TouchSample(identifier: first, phase: .ended, location: TouchPoint(x: 170, y: 130), timestamp: 1.08)
        )
        effects += engine.handle(
            TouchSample(identifier: second, phase: .ended, location: TouchPoint(x: 250, y: 150), timestamp: 1.085)
        )

        var inertia: [ScrollDelta] = []
        for step in 1...150 {
            let frame = engine.advance(to: 1.085 + Double(step) / 60)
            effects += frame
            for effect in frame {
                guard case .scroll(let delta) = effect else { continue }
                inertia.append(delta)
            }
        }
        XCTAssertEqual(engine.advance(to: 5), [])

        XCTAssertGreaterThan(inertia.count, 3)
        let firstInertia = try XCTUnwrap(inertia.first)
        XCTAssertGreaterThan(firstInertia.dx, 0)
        XCTAssertGreaterThan(firstInertia.dy, 0)
        let magnitudes = inertia.map { hypot($0.dx, $0.dy) }
        for (earlier, later) in zip(magnitudes, magnitudes.dropFirst()) {
            XCTAssertLessThanOrEqual(later, earlier + 0.000001)
        }
        let lastInertia = try XCTUnwrap(inertia.last)
        XCTAssertLessThan(lastInertia.dx, firstInertia.dx)
        XCTAssertLessThan(lastInertia.dy, firstInertia.dy)
        XCTAssertTrue(inertia.allSatisfy { $0.dx >= 0 && $0.dy >= 0 })
        XCTAssertTrue(effects.allSatisfy { effect in
            if case .scroll = effect { return true }
            return false
        })
    }

    func testInertiaTravelsTheSameDistanceToRestRegardlessOfFrameCadence() throws {
        let fine = try fastFlickBeforeRelease()
        var fineTotal = ScrollDelta.zero
        var timestamp = 1.085
        for _ in 0..<240 {
            for effect in fine.engine.advance(to: timestamp) {
                guard case .scroll(let delta) = effect else {
                    XCTFail("Inertia emitted a non-scroll effect")
                    return
                }
                fineTotal.dx += delta.dx
                fineTotal.dy += delta.dy
            }
            timestamp += 1.0 / 60
        }
        XCTAssertFalse(fine.engine.isInertiaActive)
        XCTAssertGreaterThan(fineTotal.dx, 0)
        XCTAssertGreaterThan(fineTotal.dy, 0)

        let coarse = try fastFlickBeforeRelease()
        let coarseEffects = coarse.engine.advance(to: 1.7)
        guard case .scroll(let coarseTotal)? = coarseEffects.first, coarseEffects.count == 1 else {
            XCTFail("Expected one final integrated inertia scroll, got \(coarseEffects)")
            return
        }
        XCTAssertFalse(coarse.engine.isInertiaActive)
        XCTAssertEqual(coarse.engine.advance(to: 2), [])
        XCTAssertEqual(fineTotal.dx, coarseTotal.dx, accuracy: 0.000001)
        XCTAssertEqual(fineTotal.dy, coarseTotal.dy, accuracy: 0.000001)
    }

    func testHoldingFingersStillBeforeReleaseDoesNotLaunchStaleInertia() throws {
        let engine = GestureEngine(
            configuration: try scrollTestConfiguration(gain: 1, velocityWindow: 0.1, releaseDelay: 0.2)
        )
        let touches = feedFastFlick(to: engine)
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: touches.first, phase: .ended, location: TouchPoint(x: 170, y: 130), timestamp: 1.08)
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                TouchSample(identifier: touches.second, phase: .ended, location: TouchPoint(x: 250, y: 150), timestamp: 1.18)
            ),
            []
        )
        XCTAssertFalse(engine.isInertiaActive)
        XCTAssertEqual(engine.advance(to: 1.2), [])
    }

    func testHoldingStillBeforeReleaseAttenuatesInertiaInsteadOfReusingOlderVelocity() throws {
        func firstInertiaFrame(releaseTime: TimeInterval) throws -> ScrollDelta {
            let engine = GestureEngine(configuration: try scrollTestConfiguration(gain: 1))
            let touches = feedFastFlick(to: engine)
            _ = engine.handle(
                TouchSample(identifier: touches.first, phase: .ended, location: TouchPoint(x: 170, y: 130), timestamp: 1.08)
            )
            _ = engine.handle(
                TouchSample(identifier: touches.second, phase: .ended, location: TouchPoint(x: 250, y: 150), timestamp: releaseTime)
            )
            XCTAssertTrue(engine.isInertiaActive)
            guard case .scroll(let delta)? = engine.advance(to: releaseTime + 1.0 / 60).first else {
                XCTFail("Expected attenuated inertia after a short dwell")
                return .zero
            }
            return delta
        }
        let immediate = try firstInertiaFrame(releaseTime: 1.085)
        let afterDwell = try firstInertiaFrame(releaseTime: 1.115)
        XCTAssertGreaterThan(afterDwell.dx, 0)
        XCTAssertGreaterThan(afterDwell.dy, 0)
        XCTAssertLessThan(afterDwell.dx, immediate.dx * 0.8)
        XCTAssertLessThan(afterDwell.dy, immediate.dy * 0.85)
    }

    func testPreferencesDefaultToCenteredSensitivityAndNaturalScrollingAndPersistAcrossStoreInstances() throws {
        let suiteName = "dev.shabby.touchpad.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let firstLaunch = TouchpadPreferencesStore(defaults: defaults)

        XCTAssertEqual(firstLaunch.load(), .standard)
        XCTAssertEqual(TouchpadPreferences.standard.pointerSensitivity, 1)
        XCTAssertEqual(
            TouchpadPreferences.sensitivityRange.lowerBound + TouchpadPreferences.sensitivityRange.upperBound,
            2
        )
        XCTAssertTrue(TouchpadPreferences.standard.naturalScrolling)

        let changed = TouchpadPreferences(pointerSensitivity: 1.4, naturalScrolling: false)
        firstLaunch.save(changed)
        let nextLaunch = TouchpadPreferencesStore(defaults: defaults)

        XCTAssertEqual(nextLaunch.load(), changed)
    }

    func testOpeningSettingsCancelsGestureAndResumeIgnoresStaleTouches() throws {
        let input = TouchpadInput()
        let first = TouchIdentifier(rawValue: 10)
        let next = TouchIdentifier(rawValue: 20)
        let origin = TouchPoint(x: 100, y: 250)

        XCTAssertEqual(
            input.handle(TouchSample(identifier: first, phase: .began, location: origin, timestamp: 1)),
            []
        )
        let initialMove = input.handle(
            TouchSample(
                identifier: first,
                phase: .moved,
                location: TouchPoint(x: 130, y: 250),
                timestamp: 1.1
            )
        )
        guard case .pointerMoved(let baseline)? = initialMove.first else {
            XCTFail("Expected an initial pointer move, got \(initialMove)")
            return
        }
        XCTAssertGreaterThan(baseline.dx, 0)

        input.pause()
        XCTAssertTrue(input.isPaused)
        XCTAssertEqual(
            input.handle(
                TouchSample(
                    identifier: first,
                    phase: .moved,
                    location: TouchPoint(x: 220, y: 250),
                    timestamp: 1.12
                )
            ),
            []
        )
        XCTAssertEqual(
            input.handle(
                TouchSample(
                    identifier: first,
                    phase: .ended,
                    location: TouchPoint(x: 220, y: 250),
                    timestamp: 1.13
                )
            ),
            []
        )

        input.resume(with: TouchpadPreferences(pointerSensitivity: 1.5, naturalScrolling: false))
        XCTAssertFalse(input.isPaused)
        XCTAssertEqual(
            input.handle(
                TouchSample(
                    identifier: first,
                    phase: .moved,
                    location: TouchPoint(x: 250, y: 250),
                    timestamp: 1.14
                )
            ),
            []
        )
        XCTAssertEqual(
            input.handle(
                TouchSample(
                    identifier: first,
                    phase: .ended,
                    location: TouchPoint(x: 250, y: 250),
                    timestamp: 1.15
                )
            ),
            []
        )
        XCTAssertEqual(
            input.handle(TouchSample(identifier: next, phase: .began, location: origin, timestamp: 2)),
            []
        )
        let resumedMove = input.handle(
            TouchSample(
                identifier: next,
                phase: .moved,
                location: TouchPoint(x: 130, y: 250),
                timestamp: 2.1
            )
        )
        guard case .pointerMoved(let scaled)? = resumedMove.first else {
            XCTFail("Expected a pointer move from the fresh touch, got \(resumedMove)")
            return
        }
        XCTAssertEqual(scaled.dx, baseline.dx * 1.5, accuracy: 0.000001)
        XCTAssertEqual(scaled.dy, baseline.dy * 1.5, accuracy: 0.000001)
    }

    func testResumedNaturalScrollingPreferenceChangesDirectionAndPauseStopsInertia() throws {
        let input = TouchpadInput()
        let first = TouchIdentifier(rawValue: 1)
        let second = TouchIdentifier(rawValue: 30)
        _ = input.handle(
            TouchSample(identifier: first, phase: .began, location: TouchPoint(x: 100, y: 100), timestamp: 1)
        )
        _ = input.handle(
            TouchSample(identifier: second, phase: .began, location: TouchPoint(x: 180, y: 120), timestamp: 1.01)
        )
        _ = input.handle(
            TouchSample(identifier: first, phase: .moved, location: TouchPoint(x: 130, y: 100), timestamp: 1.03)
        )
        let naturalEffects = input.handle(
            TouchSample(identifier: second, phase: .moved, location: TouchPoint(x: 210, y: 120), timestamp: 1.03)
        )
        guard case .scroll(let naturalDelta)? = naturalEffects.last else {
            XCTFail("Expected natural scroll, got \(naturalEffects)")
            return
        }
        XCTAssertGreaterThan(naturalDelta.dx, 0)
        _ = input.handle(
            TouchSample(identifier: first, phase: .ended, location: TouchPoint(x: 130, y: 100), timestamp: 1.04)
        )
        _ = input.handle(
            TouchSample(identifier: second, phase: .ended, location: TouchPoint(x: 210, y: 120), timestamp: 1.045)
        )
        XCTAssertTrue(input.isInertiaActive)
        input.pause()
        XCTAssertFalse(input.isInertiaActive)
        XCTAssertEqual(input.advance(to: 1.1), [])

        input.resume(with: TouchpadPreferences(pointerSensitivity: 1, naturalScrolling: false))
        let third = TouchIdentifier(rawValue: 31)
        let fourth = TouchIdentifier(rawValue: 32)
        _ = input.handle(
            TouchSample(identifier: third, phase: .began, location: TouchPoint(x: 100, y: 100), timestamp: 2)
        )
        _ = input.handle(
            TouchSample(identifier: fourth, phase: .began, location: TouchPoint(x: 180, y: 120), timestamp: 2.01)
        )
        _ = input.handle(
            TouchSample(identifier: third, phase: .moved, location: TouchPoint(x: 130, y: 100), timestamp: 2.03)
        )
        let reversedEffects = input.handle(
            TouchSample(identifier: fourth, phase: .moved, location: TouchPoint(x: 210, y: 120), timestamp: 2.03)
        )
        guard case .scroll(let reversedDelta)? = reversedEffects.last else {
            XCTFail("Expected reversed scroll, got \(reversedEffects)")
            return
        }
        XCTAssertEqual(reversedDelta.dx, -naturalDelta.dx)
        XCTAssertEqual(reversedDelta.dy, -naturalDelta.dy)
    }

    private func scrollTestConfiguration(
        gain: Double,
        naturalScrolling: Bool = true,
        velocityWindow: Double = 0.1,
        releaseDelay: Double = 0.08
    ) throws -> GestureConfiguration {
        try GestureConfiguration(
            pointer: PointerConfiguration(
                sensitivity: 1,
                baseGain: 1,
                accelerationStrength: 0,
                accelerationStartSpeed: 100,
                accelerationFullSpeed: 1_000
            ),
            scroll: ScrollConfiguration(
                gain: gain,
                inertiaDecayRate: 5,
                minimumInertiaSpeed: 80,
                velocityWindow: velocityWindow,
                releaseDelay: releaseDelay,
                maximumSpeed: 6_000
            ),
            movementTolerance: 5,
            clickTimeLimit: 0.25,
            doubleClickInterval: 0.35,
            twoFingerTapSyncTolerance: 0.15,
            naturalScrolling: naturalScrolling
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

    private func feedFastFlick(to engine: GestureEngine) -> (first: TouchIdentifier, second: TouchIdentifier) {
        let first = TouchIdentifier(rawValue: 1)
        let second = TouchIdentifier(rawValue: 2)
        let samples = [
            TouchSample(identifier: first, phase: .began, location: TouchPoint(x: 100, y: 100), timestamp: 1),
            TouchSample(identifier: second, phase: .began, location: TouchPoint(x: 180, y: 120), timestamp: 1.01),
            TouchSample(identifier: first, phase: .moved, location: TouchPoint(x: 130, y: 110), timestamp: 1.03),
            TouchSample(identifier: second, phase: .moved, location: TouchPoint(x: 210, y: 130), timestamp: 1.03),
            TouchSample(identifier: first, phase: .moved, location: TouchPoint(x: 170, y: 130), timestamp: 1.06),
            TouchSample(identifier: second, phase: .moved, location: TouchPoint(x: 250, y: 150), timestamp: 1.06)
        ]
        for sample in samples {
            _ = engine.handle(sample)
        }
        return (first, second)
    }

    private func fastFlickBeforeRelease() throws -> (engine: GestureEngine, first: TouchIdentifier, second: TouchIdentifier) {
        let engine = GestureEngine(configuration: try scrollTestConfiguration(gain: 1))
        let touches = feedFastFlick(to: engine)
        _ = engine.handle(
            TouchSample(identifier: touches.first, phase: .ended, location: TouchPoint(x: 170, y: 130), timestamp: 1.08)
        )
        _ = engine.handle(
            TouchSample(identifier: touches.second, phase: .ended, location: TouchPoint(x: 250, y: 150), timestamp: 1.085)
        )
        return (engine, touches.first, touches.second)
    }
}

final class ThreeFingerDragTests: XCTestCase {
    private let first = TouchIdentifier(rawValue: 1)
    private let second = TouchIdentifier(rawValue: 2)
    private let third = TouchIdentifier(rawValue: 3)
    private let origins = [
        TouchPoint(x: 300, y: 200),
        TouchPoint(x: 380, y: 200),
        TouchPoint(x: 460, y: 200)
    ]

    func testThreeFingersAtThresholdProduceNothingAndJustBeyondStartDragBeforeBufferedMovement() throws {
        let engine = makeEngine()
        beginThree(on: engine)
        XCTAssertEqual(engine.advance(to: 100), [])
        XCTAssertFalse(engine.isInertiaActive)

        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 475, y: 200), at: 1.1, identifier: third)),
            []
        )
        XCTAssertEqual(engine.advance(to: 101), [])

        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 475.75, y: 200), at: 1.12, identifier: third)),
            [.dragStarted, .pointerMoved(PointerDelta(dx: 5.25, dy: 0))]
        )
    }

    func testStationaryThreeFingerChordNeverClicksMovesDragsOrCoastsAndLiftsSilently() throws {
        let engine = makeEngine()
        beginThree(on: engine)
        XCTAssertEqual(engine.advance(to: 1.5), [])
        XCTAssertFalse(engine.isInertiaActive)
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 303, y: 200), at: 1.1, identifier: first)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, origins[0], at: 1.12, identifier: first)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 463, y: 202), at: 1.14, identifier: third)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, origins[2], at: 1.16, identifier: third)),
            []
        )
        XCTAssertEqual(engine.advance(to: 100), [])
        XCTAssertFalse(engine.isInertiaActive)
        XCTAssertEqual(engine.handle(sample(.ended, origins[1], at: 4, identifier: second)), [])
        XCTAssertEqual(engine.handle(sample(.ended, origins[0], at: 4.01, identifier: first)), [])
        XCTAssertEqual(engine.handle(sample(.ended, origins[2], at: 4.02, identifier: third)), [])
        XCTAssertEqual(engine.advance(to: 101), [])

        let fresh = TouchIdentifier(rawValue: 4)
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 600, y: 300), at: 5, identifier: fresh)), [])
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 600, y: 300), at: 5.04, identifier: fresh)),
            [.leftClick(.single)]
        )
    }

    func testAnyOriginalFingerEndsDragOnceAndRemainingContactsStayInertUntilAllLift() throws {
        let identifiers = [first, second, third]
        for liftedIndex in 0..<identifiers.count {
            let engine = makeEngine()
            beginThree(on: engine)
            var locations = origins
            XCTAssertEqual(
                engine.handle(sample(.moved, TouchPoint(x: 475.75, y: 200), at: 1.1, identifier: third)),
                [.dragStarted, .pointerMoved(PointerDelta(dx: 5.25, dy: 0))]
            )
            locations[2].x = 475.75
            for index in 0..<identifiers.count {
                locations[index].x += 3
                XCTAssertEqual(
                    engine.handle(
                        sample(.moved, locations[index], at: 1.12 + Double(index) * 0.01, identifier: identifiers[index])
                    ),
                    [.pointerMoved(PointerDelta(dx: 1, dy: 0))]
                )
            }

            XCTAssertEqual(
                engine.handle(
                    sample(.ended, locations[liftedIndex], at: 1.16, identifier: identifiers[liftedIndex])
                ),
                [.dragEnded]
            )
            for index in 0..<identifiers.count where index != liftedIndex {
                locations[index].x += 40
                locations[index].y += 20
                XCTAssertEqual(
                    engine.handle(
                        sample(.moved, locations[index], at: 1.18 + Double(index) * 0.01, identifier: identifiers[index])
                    ),
                    []
                )
            }

            let extra = TouchIdentifier(rawValue: 7)
            XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 650, y: 300), at: 1.21, identifier: extra)), [])
            XCTAssertEqual(
                engine.handle(sample(.moved, TouchPoint(x: 700, y: 320), at: 1.22, identifier: extra)),
                []
            )
            XCTAssertFalse(engine.isInertiaActive)
            XCTAssertEqual(engine.advance(to: 1.5), [])
            XCTAssertEqual(
                engine.handle(sample(.ended, TouchPoint(x: 700, y: 320), at: 1.23, identifier: extra)),
                []
            )
            for index in 0..<identifiers.count where index != liftedIndex {
                XCTAssertEqual(
                    engine.handle(
                        sample(.ended, locations[index], at: 1.25 + Double(index) * 0.01, identifier: identifiers[index])
                    ),
                    []
                )
            }
            XCTAssertEqual(engine.advance(to: 2), [])
            XCTAssertFalse(engine.isInertiaActive)

            let fresh = TouchIdentifier(rawValue: 9)
            XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 500, y: 300), at: 3, identifier: fresh)), [])
            XCTAssertEqual(
                engine.handle(sample(.ended, TouchPoint(x: 500, y: 300), at: 3.04, identifier: fresh)),
                [.leftClick(.single)]
            )
        }
    }

    func testFingersLandingAfterDragStartsNeverJoinMoveOrReleaseTheDrag() throws {
        let engine = makeEngine()
        beginThree(on: engine)
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 475.75, y: 200), at: 1.1, identifier: third)),
            [.dragStarted, .pointerMoved(PointerDelta(dx: 5.25, dy: 0))]
        )
        let extra = TouchIdentifier(rawValue: 4)
        let later = TouchIdentifier(rawValue: 5)
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 700, y: 300), at: 1.12, identifier: extra)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 900, y: 100), at: 1.13, identifier: extra)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 309, y: 200), at: 1.14, identifier: first)),
            [.pointerMoved(PointerDelta(dx: 3, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 900, y: 100), at: 1.15, identifier: extra)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 389, y: 200), at: 1.16, identifier: second)),
            [.pointerMoved(PointerDelta(dx: 3, dy: 0))]
        )
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 200, y: 200), at: 1.17, identifier: later)), [])
        XCTAssertEqual(engine.handle(sample(.cancelled, TouchPoint(x: 200, y: 200), at: 1.18, identifier: later)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 484.75, y: 200), at: 1.19, identifier: third)),
            [.pointerMoved(PointerDelta(dx: 3, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 309, y: 200), at: 1.2, identifier: first)),
            [.dragEnded]
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 524, y: 240), at: 1.21, identifier: third)),
            []
        )
        XCTAssertEqual(engine.handle(sample(.ended, TouchPoint(x: 389, y: 200), at: 1.22, identifier: second)), [])
        XCTAssertEqual(engine.handle(sample(.ended, TouchPoint(x: 524, y: 240), at: 1.23, identifier: third)), [])
    }

    func testCancellingOriginalParticipantReleasesDragOnceAndSuppressesRemainder() throws {
        let engine = makeEngine()
        beginThree(on: engine)
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 475.75, y: 200), at: 1.1, identifier: third)),
            [.dragStarted, .pointerMoved(PointerDelta(dx: 5.25, dy: 0))]
        )
        XCTAssertEqual(engine.handle(sample(.cancelled, origins[0], at: 1.12, identifier: first)), [.dragEnded])
        XCTAssertEqual(engine.handle(sample(.cancelled, origins[0], at: 1.13, identifier: first)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 480, y: 200), at: 1.14, identifier: second)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 600, y: 200), at: 1.15, identifier: third)),
            []
        )
        XCTAssertEqual(engine.handle(sample(.ended, TouchPoint(x: 480, y: 200), at: 1.16, identifier: second)), [])
        XCTAssertEqual(engine.handle(sample(.ended, TouchPoint(x: 600, y: 200), at: 1.17, identifier: third)), [])
        XCTAssertFalse(engine.isInertiaActive)
        XCTAssertEqual(engine.advance(to: 5), [])
    }

    func testGuardedMembersSurvivePendingTwoFingerBuffersAndDriveThreeFingerDrag() throws {
        let narrowSurface = try TouchSurface(width: 844, height: 390)
        let engine = makeEngine(surface: narrowSurface)
        let firstGuardOrigin = TouchPoint(x: 8, y: 180)
        let secondGuardOrigin = TouchPoint(x: 837, y: 183)
        let thirdGuardOrigin = TouchPoint(x: 420, y: 381)
        XCTAssertEqual(engine.handle(sample(.began, firstGuardOrigin, at: 1, identifier: first)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 9, y: 180), at: 1.015, identifier: first)),
            []
        )
        XCTAssertEqual(engine.handle(sample(.began, secondGuardOrigin, at: 1.02, identifier: second)), [])
        XCTAssertEqual(engine.handle(sample(.began, thirdGuardOrigin, at: 1.03, identifier: third)), [])
        XCTAssertEqual(engine.advance(to: 2), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 15, y: 180), at: 1.05, identifier: first)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 843, y: 183), at: 1.055, identifier: second)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 426, y: 381), at: 1.06, identifier: third)),
            [.dragStarted, .pointerMoved(PointerDelta(dx: 6, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 843, y: 183), at: 1.07, identifier: second)),
            [.dragEnded]
        )
    }

    func testPendingTwoFingerBufferIsNotReplayedOrLeakedWhenThirdFingerFormsDrag() throws {
        let engine = makeEngine()
        let secondOrigin = TouchPoint(x: 400, y: 200)
        XCTAssertEqual(engine.handle(sample(.began, origins[0], at: 1, identifier: first)), [])
        XCTAssertEqual(engine.handle(sample(.began, secondOrigin, at: 1.01, identifier: second)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 303, y: 200), at: 1.03, identifier: first)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 403, y: 200), at: 1.04, identifier: second)),
            []
        )
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 600, y: 300), at: 1.06, identifier: third)), [])
        XCTAssertEqual(engine.advance(to: 1.5), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 309, y: 200), at: 1.1, identifier: first)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 409, y: 200), at: 1.11, identifier: second)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 606, y: 300), at: 1.12, identifier: third)),
            [.dragStarted, .pointerMoved(PointerDelta(dx: 6, dy: 0))]
        )
    }

    func testThreeFingerDragCanReplaceCoastingScrollWithoutLosingMembersOrStayingInertial() throws {
        let engine = makeEngine()
        let scrollFirst = TouchIdentifier(rawValue: 20)
        let scrollSecond = TouchIdentifier(rawValue: 21)
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 100, y: 100), at: 1, identifier: scrollFirst)), [])
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 180, y: 120), at: 1.01, identifier: scrollSecond)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 130, y: 110), at: 1.03, identifier: scrollFirst)),
            [.scroll(ScrollDelta(dx: 30, dy: 10))]
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 210, y: 130), at: 1.03, identifier: scrollSecond)),
            [.scroll(ScrollDelta(dx: 30, dy: 10))]
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 170, y: 130), at: 1.06, identifier: scrollFirst)),
            [.scroll(ScrollDelta(dx: 40, dy: 20))]
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 250, y: 150), at: 1.06, identifier: scrollSecond)),
            [.scroll(ScrollDelta(dx: 40, dy: 20))]
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 170, y: 130), at: 1.08, identifier: scrollFirst)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 250, y: 150), at: 1.085, identifier: scrollSecond)),
            []
        )
        XCTAssertTrue(engine.isInertiaActive)

        let dragFirst = TouchIdentifier(rawValue: 30)
        let dragSecond = TouchIdentifier(rawValue: 31)
        let dragThird = TouchIdentifier(rawValue: 32)
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 300, y: 220), at: 1.09, identifier: dragFirst)), [])
        XCTAssertFalse(engine.isInertiaActive)
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 400, y: 220), at: 1.1, identifier: dragSecond)), [])
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 500, y: 220), at: 1.11, identifier: dragThird)), [])
        XCTAssertEqual(engine.advance(to: 1.5), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 518, y: 220), at: 1.2, identifier: dragThird)),
            [.dragStarted, .pointerMoved(PointerDelta(dx: 6, dy: 0))]
        )
        XCTAssertEqual(engine.advance(to: 2), [])
        XCTAssertFalse(engine.isInertiaActive)
    }

    func testThreeFingerDragUsesTheSameAccelerationAndSensitivityAsSingleFingerPointerMotion() throws {
        let configuration = try GestureConfiguration(
            pointer: PointerConfiguration(
                sensitivity: 1.25,
                baseGain: 1.4,
                accelerationStrength: 1.2,
                accelerationStartSpeed: 100,
                accelerationFullSpeed: 900
            ),
            movementTolerance: 5
        )
        let surface = try TouchSurface(width: 1000, height: 500)
        let dragEngine = GestureEngine(configuration: configuration, surface: surface)
        let pointerEngine = GestureEngine(configuration: configuration, surface: surface)
        let dragOriginals = [
            TouchPoint(x: 300, y: 200),
            TouchPoint(x: 380, y: 210),
            TouchPoint(x: 460, y: 250)
        ]
        let centroid = TouchPoint(x: 380, y: 220)
        for (index, identifier) in [first, second, third].enumerated() {
            XCTAssertEqual(
                dragEngine.handle(
                    sample(.began, dragOriginals[index], at: 1 + Double(index) * 0.01, identifier: identifier)
                ),
                []
            )
        }
        let pointerFinger = TouchIdentifier(rawValue: 99)
        XCTAssertEqual(pointerEngine.handle(sample(.began, centroid, at: 1.02, identifier: pointerFinger)), [])
        let moves: [(PointerDelta, TimeInterval)] = [
            (PointerDelta(dx: 3, dy: 0), 1.04),
            (PointerDelta(dx: 4, dy: 0), 1.06),
            (PointerDelta(dx: -5, dy: 2), 1.09),
            (PointerDelta(dx: 8, dy: -3), 1.13)
        ]
        var thirdLocation = dragOriginals[2]
        var pointerLocation = centroid
        var dragEffects: [TouchpadEffect] = []
        var pointerEffects: [TouchpadEffect] = []
        for (centroidDelta, timestamp) in moves {
            thirdLocation.x += centroidDelta.dx * 3
            thirdLocation.y += centroidDelta.dy * 3
            dragEffects += dragEngine.handle(sample(.moved, thirdLocation, at: timestamp, identifier: third))
            pointerLocation.x += centroidDelta.dx
            pointerLocation.y += centroidDelta.dy
            pointerEffects += pointerEngine.handle(sample(.moved, pointerLocation, at: timestamp, identifier: pointerFinger))
        }

        XCTAssertEqual(dragEffects.filter { $0 == .dragStarted }.count, 1)
        XCTAssertEqual(dragEffects.first, .dragStarted)
        XCTAssertEqual(pointerEffects.count, 3)
        XCTAssertTrue(pointerEffects.allSatisfy { effect in
            if case .pointerMoved = effect { return true }
            return false
        })
        let elapsedDragMovement = dragEffects.compactMap { effect -> PointerDelta? in
            guard case .pointerMoved(let delta) = effect else { return nil }
            return delta
        }
        let singleFingerMovement = pointerEffects.compactMap { effect -> PointerDelta? in
            guard case .pointerMoved(let delta) = effect else { return nil }
            return delta
        }
        XCTAssertEqual(elapsedDragMovement, singleFingerMovement)
    }

    func testSameTimestampThreeFingerFrameAppliesFullAccelerationOnceToCombinedCentroid() throws {
        let configuration = try GestureConfiguration(
            pointer: PointerConfiguration(
                sensitivity: 1,
                baseGain: 1,
                accelerationStrength: 1.2,
                accelerationStartSpeed: 100,
                accelerationFullSpeed: 900
            ),
            movementTolerance: 5
        )
        let surface = try TouchSurface(width: 1000, height: 500)
        let dragEngine = GestureEngine(configuration: configuration, surface: surface)
        for (index, identifier) in [first, second, third].enumerated() {
            XCTAssertEqual(
                dragEngine.handle(sample(.began, origins[index], at: 1 + Double(index) * 0.01, identifier: identifier)),
                []
            )
        }
        XCTAssertEqual(
            dragEngine.handle(sample(.moved, TouchPoint(x: 475.75, y: 200), at: 1.1, identifier: third)),
            [.dragStarted, .pointerMoved(PointerDelta(dx: 5.25, dy: 0))]
        )

        let sameTimestampLocations = [
            TouchPoint(x: 420, y: 200),
            TouchPoint(x: 500, y: 200),
            TouchPoint(x: 595.75, y: 200)
        ]
        var frameEffects: [TouchpadEffect] = []
        for (index, identifier) in [first, second, third].enumerated() {
            frameEffects += dragEngine.handle(
                sample(.moved, sameTimestampLocations[index], at: 1.2, identifier: identifier)
            )
        }

        let reference = GestureEngine(configuration: configuration, surface: surface)
        let referenceFinger = TouchIdentifier(rawValue: 90)
        XCTAssertEqual(
            reference.handle(sample(.began, TouchPoint(x: 385.25, y: 200), at: 1.1, identifier: referenceFinger)),
            []
        )
        let referenceEffects = reference.handle(
            sample(.moved, TouchPoint(x: 505.25, y: 200), at: 1.2, identifier: referenceFinger)
        )
        XCTAssertEqual(referenceEffects.count, 1)
        guard case .pointerMoved(let expectedMovement)? = referenceEffects.first else {
            XCTFail("Expected one accelerated reference movement, got \(referenceEffects)")
            return
        }
        XCTAssertEqual(expectedMovement.dx, 264, accuracy: 0.000001)
        XCTAssertEqual(expectedMovement.dy, 0, accuracy: 0.000001)
        var dragMovement = PointerDelta.zero
        for effect in frameEffects {
            guard case .pointerMoved(let delta) = effect else {
                XCTFail("Expected only pointer movement during the ongoing drag frame, got \(frameEffects)")
                return
            }
            dragMovement.dx += delta.dx
            dragMovement.dy += delta.dy
        }
        XCTAssertEqual(dragMovement.dx, expectedMovement.dx, accuracy: 0.000001)
        XCTAssertEqual(dragMovement.dy, expectedMovement.dy, accuracy: 0.000001)
    }

    func testFourthFingerBeforeDragStartsVetoesCandidateAndSuppressesAllUntilLift() throws {
        let engine = makeEngine()
        beginThree(on: engine)
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 475, y: 200), at: 1.07, identifier: third)),
            []
        )
        let fourth = TouchIdentifier(rawValue: 4)
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 650, y: 300), at: 1.08, identifier: fourth)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 620, y: 240), at: 1.1, identifier: third)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 340, y: 200), at: 1.11, identifier: first)),
            []
        )
        XCTAssertEqual(engine.advance(to: 2), [])
        XCTAssertFalse(engine.isInertiaActive)
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 620, y: 240), at: 1.12, identifier: third)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 380, y: 220), at: 1.13, identifier: second)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 380, y: 220), at: 1.14, identifier: second)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.cancelled, TouchPoint(x: 340, y: 200), at: 1.15, identifier: first)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 650, y: 300), at: 1.16, identifier: fourth)),
            []
        )
        XCTAssertEqual(engine.advance(to: 3), [])

        let fresh = TouchIdentifier(rawValue: 10)
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 300, y: 250), at: 4, identifier: fresh)), [])
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 300, y: 250), at: 4.04, identifier: fresh)),
            [.leftClick(.single)]
        )
    }

    func testPausingOrCancellingDuringDragReturnsReleaseOnceAndFreshGesturesStillWork() throws {
        let input = TouchpadInput()
        beginThree(on: input)
        let started = input.handle(sample(.moved, TouchPoint(x: 478.75, y: 200), at: 1.1, identifier: third))
        XCTAssertEqual(started.first, .dragStarted)
        XCTAssertEqual(started.count, 2)
        guard case .pointerMoved? = started.last else {
            XCTFail("Expected buffered movement with drag start, got \(started)")
            return
        }
        XCTAssertEqual(input.pause(), [.dragEnded])
        XCTAssertTrue(input.isPaused)
        XCTAssertEqual(input.pause(), [])
        XCTAssertEqual(
            input.handle(sample(.moved, TouchPoint(x: 520, y: 210), at: 1.12, identifier: third)),
            []
        )
        XCTAssertEqual(input.handle(sample(.ended, TouchPoint(x: 520, y: 210), at: 1.13, identifier: first)), [])
        input.resume()

        let fresh = TouchIdentifier(rawValue: 10)
        XCTAssertEqual(input.handle(sample(.began, TouchPoint(x: 300, y: 250), at: 2, identifier: fresh)), [])
        XCTAssertEqual(
            input.handle(sample(.ended, TouchPoint(x: 300, y: 250), at: 2.04, identifier: fresh)),
            [.leftClick(.single)]
        )

        let cancelled = TouchpadInput()
        beginThree(on: cancelled)
        let cancelledStart = cancelled.handle(
            sample(.moved, TouchPoint(x: 478.75, y: 200), at: 1.1, identifier: third)
        )
        XCTAssertEqual(cancelledStart.first, .dragStarted)
        XCTAssertEqual(cancelledStart.count, 2)
        XCTAssertEqual(cancelled.cancelCurrentGesture(), [.dragEnded])
        XCTAssertEqual(cancelled.cancelCurrentGesture(), [])
        XCTAssertEqual(
            cancelled.handle(sample(.ended, TouchPoint(x: 478.75, y: 200), at: 1.12, identifier: third)),
            []
        )
        XCTAssertEqual(cancelled.handle(sample(.began, TouchPoint(x: 300, y: 250), at: 3, identifier: fresh)), [])
        XCTAssertEqual(
            cancelled.handle(sample(.ended, TouchPoint(x: 300, y: 250), at: 3.04, identifier: fresh)),
            [.leftClick(.single)]
        )
    }

    private func beginThree(on engine: GestureEngine) {
        XCTAssertEqual(engine.handle(sample(.began, origins[0], at: 1, identifier: first)), [])
        XCTAssertEqual(engine.handle(sample(.began, origins[1], at: 1.01, identifier: second)), [])
        XCTAssertEqual(engine.handle(sample(.began, origins[2], at: 1.02, identifier: third)), [])
    }

    private func beginThree(on input: TouchpadInput) {
        XCTAssertEqual(input.handle(sample(.began, origins[0], at: 1, identifier: first)), [])
        XCTAssertEqual(input.handle(sample(.began, origins[1], at: 1.01, identifier: second)), [])
        XCTAssertEqual(input.handle(sample(.began, origins[2], at: 1.02, identifier: third)), [])
    }

    private func makeEngine(surface: TouchSurface? = nil) -> GestureEngine {
        let configuration = try! GestureConfiguration(
            pointer: PointerConfiguration(
                sensitivity: 1,
                baseGain: 1,
                accelerationStrength: 0,
                accelerationStartSpeed: 100,
                accelerationFullSpeed: 1_000
            ),
            movementTolerance: 5
        )
        return GestureEngine(
            configuration: configuration,
            surface: surface ?? (try! TouchSurface(width: 1000, height: 500))
        )
    }

    private func sample(
        _ phase: TouchPhase,
        _ location: TouchPoint,
        at timestamp: TimeInterval,
        identifier: TouchIdentifier
    ) -> TouchSample {
        TouchSample(identifier: identifier, phase: phase, location: location, timestamp: timestamp)
    }
}
