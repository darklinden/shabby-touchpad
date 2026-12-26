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
