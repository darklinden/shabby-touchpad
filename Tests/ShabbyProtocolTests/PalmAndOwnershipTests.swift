import Foundation
import ShabbyTouchpadDomain
import XCTest

final class PalmAndOwnershipTests: XCTestCase {
    private let surface = try! TouchSurface(width: 844, height: 390)
    private let palm = try! PalmRejectionConfiguration(sideGuardWidth: 24, bottomGuardHeight: 20)
    private let finger = TouchIdentifier(rawValue: 1)

    func testIsolatedTouchLandingInEachPalmGuardBandNeverEmitsAnything() throws {
        let guardedOrigins = [
            TouchPoint(x: palm.sideGuardWidth / 2, y: surface.height / 2),
            TouchPoint(x: surface.width - palm.sideGuardWidth / 2, y: surface.height / 2),
            TouchPoint(x: surface.width / 2, y: surface.height - palm.bottomGuardHeight / 2)
        ]
        for origin in guardedOrigins {
            let engine = makeEngine()
            XCTAssertEqual(engine.handle(sample(.began, origin, at: 1)), [])
            XCTAssertEqual(
                engine.handle(sample(.moved, TouchPoint(x: origin.x + 60, y: origin.y - 45), at: 1.03)),
                []
            )
            XCTAssertEqual(
                engine.handle(sample(.moved, TouchPoint(x: origin.x + 120, y: origin.y - 80), at: 1.08)),
                []
            )
            XCTAssertEqual(
                engine.handle(sample(.ended, TouchPoint(x: origin.x + 120, y: origin.y - 80), at: 1.1)),
                []
            )
        }
    }

    func testEstablishedPointerMovementIgnoresLaterFingerUntilEveryContactLifts() throws {
        let engine = makeEngine()
        let first = finger
        let extra = TouchIdentifier(rawValue: 2)
        let next = TouchIdentifier(rawValue: 3)
        let origin = TouchPoint(x: surface.width / 2, y: surface.height / 2)

        XCTAssertEqual(engine.handle(sample(.began, origin, at: 1, identifier: first)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: origin.x + 30, y: origin.y), at: 1.02, identifier: first)),
            [.pointerMoved(PointerDelta(dx: 30, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(
                sample(.began, TouchPoint(x: origin.x + 180, y: origin.y), at: 1.04, identifier: extra)
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                sample(.moved, TouchPoint(x: origin.x + 100, y: origin.y), at: 1.05, identifier: extra)
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: origin.x + 42, y: origin.y), at: 1.06, identifier: first)),
            [.pointerMoved(PointerDelta(dx: 12, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(
                sample(.ended, TouchPoint(x: origin.x + 42, y: origin.y), at: 1.08, identifier: first)
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                sample(.moved, TouchPoint(x: origin.x + 140, y: origin.y - 20), at: 1.1, identifier: extra)
            ),
            []
        )
        XCTAssertEqual(
            engine.handle(
                sample(.ended, TouchPoint(x: origin.x + 140, y: origin.y - 20), at: 1.12, identifier: extra)
            ),
            []
        )
        XCTAssertEqual(engine.handle(sample(.began, origin, at: 1.3, identifier: next)), [])
        XCTAssertEqual(engine.handle(sample(.ended, origin, at: 1.36, identifier: next)), [.leftClick(.single)])
    }

    func testEstablishedScrollKeepsOriginalMembersAndIgnoresLaterFingerUntilAllLift() throws {
        let engine = makeEngine()
        let first = finger
        let second = TouchIdentifier(rawValue: 2)
        let extra = TouchIdentifier(rawValue: 3)
        let next = TouchIdentifier(rawValue: 4)
        let firstOrigin = TouchPoint(x: 300, y: 180)
        let secondOrigin = TouchPoint(x: 380, y: 180)

        XCTAssertEqual(engine.handle(sample(.began, firstOrigin, at: 1, identifier: first)), [])
        XCTAssertEqual(engine.handle(sample(.began, secondOrigin, at: 1.01, identifier: second)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 312, y: 180), at: 1.03, identifier: first)),
            [.scroll(ScrollDelta(dx: 6, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 392, y: 180), at: 1.04, identifier: second)),
            [.scroll(ScrollDelta(dx: 6, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(sample(.began, TouchPoint(x: 500, y: 250), at: 1.05, identifier: extra)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 620, y: 320), at: 1.06, identifier: extra)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 324, y: 180), at: 1.07, identifier: first)),
            [.scroll(ScrollDelta(dx: 6, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 404, y: 180), at: 1.08, identifier: second)),
            [.scroll(ScrollDelta(dx: 6, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 324, y: 180), at: 1.2, identifier: first)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 404, y: 180), at: 1.21, identifier: second)),
            []
        )
        XCTAssertFalse(engine.isInertiaActive)
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 650, y: 340), at: 1.22, identifier: extra)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 650, y: 340), at: 1.23, identifier: extra)),
            []
        )
        XCTAssertEqual(engine.handle(sample(.began, firstOrigin, at: 1.4, identifier: next)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: firstOrigin.x + 20, y: firstOrigin.y), at: 1.42, identifier: next)),
            [.pointerMoved(PointerDelta(dx: 20, dy: 0))]
        )
    }

    func testTwoFingerRightClickNearEveryGripBandRetainsGuardedMembers() throws {
        let pairs = [
            (TouchPoint(x: 8, y: 180), TouchPoint(x: 50, y: 190)),
            (TouchPoint(x: 836, y: 185), TouchPoint(x: 800, y: 190)),
            (TouchPoint(x: 420, y: 382), TouchPoint(x: 460, y: 365)),
            (TouchPoint(x: 420, y: 383), TouchPoint(x: 448, y: 382)),
            (TouchPoint(x: 836, y: 160), TouchPoint(x: 828, y: 190))
        ]
        for (firstOrigin, secondOrigin) in pairs {
            let engine = makeEngine()
            let second = TouchIdentifier(rawValue: 2)
            XCTAssertEqual(engine.handle(sample(.began, firstOrigin, at: 1, identifier: finger)), [])
            XCTAssertEqual(engine.handle(sample(.began, secondOrigin, at: 1.02, identifier: second)), [])
            XCTAssertEqual(
                engine.handle(
                    sample(.moved, TouchPoint(x: firstOrigin.x + 1, y: firstOrigin.y - 1), at: 1.04, identifier: finger)
                ),
                []
            )
            XCTAssertEqual(
                engine.handle(
                    sample(.moved, TouchPoint(x: secondOrigin.x - 1, y: secondOrigin.y + 1), at: 1.05, identifier: second)
                ),
                []
            )
            XCTAssertEqual(
                engine.handle(
                    sample(.ended, TouchPoint(x: firstOrigin.x + 1, y: firstOrigin.y - 1), at: 1.08, identifier: finger)
                ),
                []
            )
            XCTAssertEqual(
                engine.handle(
                    sample(.ended, TouchPoint(x: secondOrigin.x - 1, y: secondOrigin.y + 1), at: 1.1, identifier: second)
                ),
                [.rightClick]
            )
        }
    }

    func testSimultaneousTwoFingerTapWithIdenticalTimestampsProducesSingleRightClick() throws {
        let engine = makeEngine()
        let second = TouchIdentifier(rawValue: 2)
        let firstOrigin = TouchPoint(x: 8, y: 180)
        let secondOrigin = TouchPoint(x: 50, y: 190)

        XCTAssertEqual(engine.handle(sample(.began, firstOrigin, at: 1, identifier: finger)), [])
        XCTAssertEqual(engine.handle(sample(.began, secondOrigin, at: 1, identifier: second)), [])
        XCTAssertEqual(engine.handle(sample(.ended, firstOrigin, at: 1.05, identifier: finger)), [])
        XCTAssertEqual(engine.handle(sample(.ended, secondOrigin, at: 1.05, identifier: second)), [.rightClick])
    }

    func testTwoFingerScrollWithMembersInSideAndBottomBandsStaysScrollOnly() throws {
        let engine = makeEngine()
        let second = TouchIdentifier(rawValue: 2)
        let firstOrigin = TouchPoint(x: 10, y: 170)
        let secondOrigin = TouchPoint(x: 100, y: 382)

        XCTAssertEqual(engine.handle(sample(.began, firstOrigin, at: 1, identifier: finger)), [])
        XCTAssertEqual(engine.handle(sample(.began, secondOrigin, at: 1.01, identifier: second)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 30, y: 150), at: 1.04, identifier: finger)),
            [.scroll(ScrollDelta(dx: 10, dy: -10))]
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 120, y: 360), at: 1.04, identifier: second)),
            [.scroll(ScrollDelta(dx: 10, dy: -11))]
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 30, y: 150), at: 1.05, identifier: finger)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 140, y: 340), at: 1.06, identifier: second)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 140, y: 340), at: 1.2, identifier: second)),
            []
        )
        XCTAssertFalse(engine.isInertiaActive)
    }

    func testGuardedTouchMovingBeforeCompanionLandsStillJoinsScrollWithoutPriorOutput() throws {
        let engine = makeEngine()
        let second = TouchIdentifier(rawValue: 2)

        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 10, y: 180), at: 1)), [])
        XCTAssertEqual(engine.handle(sample(.moved, TouchPoint(x: 24, y: 160), at: 1.03)), [])
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 100, y: 170), at: 1.05, identifier: second)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 44, y: 140), at: 1.08)),
            [.scroll(ScrollDelta(dx: 10, dy: -10))]
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 120, y: 150), at: 1.09, identifier: second)),
            [.scroll(ScrollDelta(dx: 10, dy: -10))]
        )
        XCTAssertEqual(engine.handle(sample(.ended, TouchPoint(x: 44, y: 140), at: 1.15)), [])
        XCTAssertEqual(engine.handle(sample(.ended, TouchPoint(x: 120, y: 150), at: 1.2, identifier: second)), [])
        XCTAssertFalse(engine.isInertiaActive)
    }

    func testSubThresholdFirstFingerMotionIsBufferedUntilTwoFingerScrollOwnsBothTouches() throws {
        let engine = makeEngine()
        let second = TouchIdentifier(rawValue: 2)

        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 300, y: 180), at: 1)), [])
        XCTAssertEqual(engine.handle(sample(.moved, TouchPoint(x: 303, y: 181), at: 1.02)), [])
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 380, y: 180), at: 1.04, identifier: second)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 320, y: 180), at: 1.06)),
            [.scroll(ScrollDelta(dx: 8.5, dy: -0.5))]
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 390, y: 180), at: 1.07, identifier: second)),
            [.scroll(ScrollDelta(dx: 5, dy: 0))]
        )
        XCTAssertEqual(engine.handle(sample(.ended, TouchPoint(x: 320, y: 180), at: 1.3)), [])
        XCTAssertEqual(engine.handle(sample(.ended, TouchPoint(x: 390, y: 180), at: 1.31, identifier: second)), [])
        XCTAssertFalse(engine.isInertiaActive)
    }

    func testThirdFingerBeforeRecognitionJoinsPendingChordWithoutLeakingBufferedClick() throws {
        let engine = makeEngine()
        let first = finger
        let second = TouchIdentifier(rawValue: 2)
        let third = TouchIdentifier(rawValue: 3)
        let next = TouchIdentifier(rawValue: 4)

        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 300, y: 150), at: 1, identifier: first)), [])
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 380, y: 150), at: 1.02, identifier: second)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 303, y: 150), at: 1.04, identifier: first)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 382, y: 150), at: 1.05, identifier: second)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.began, TouchPoint(x: 410, y: 210), at: 1.06, identifier: third)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 530, y: 270), at: 1.07, identifier: third)),
            [.dragStarted, .pointerMoved(PointerDelta(dx: 40, dy: 20))]
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 333, y: 150), at: 1.09, identifier: first)),
            [.pointerMoved(PointerDelta(dx: 10, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 412, y: 150), at: 1.1, identifier: second)),
            [.pointerMoved(PointerDelta(dx: 10, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 530, y: 270), at: 1.12, identifier: third)),
            [.dragEnded]
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 450, y: 150), at: 1.13, identifier: first)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 450, y: 150), at: 1.14, identifier: first)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 520, y: 150), at: 1.15, identifier: second)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 520, y: 150), at: 1.16, identifier: second)),
            []
        )
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 200, y: 150), at: 1.3, identifier: next)), [])
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 200, y: 150), at: 1.35, identifier: next)),
            [.leftClick(.single)]
        )
    }

    func testCancelledPendingChordCleansUpWithoutHalfClickOrSeedingDoubleClick() throws {
        let engine = makeEngine()
        let first = finger
        let second = TouchIdentifier(rawValue: 2)
        let next = TouchIdentifier(rawValue: 3)

        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 300, y: 180), at: 1, identifier: first)), [])
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 380, y: 180), at: 1.02, identifier: second)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 303, y: 180), at: 1.04, identifier: first)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.cancelled, TouchPoint(x: 303, y: 180), at: 1.05, identifier: first)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 470, y: 180), at: 1.07, identifier: second)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 470, y: 180), at: 1.09, identifier: second)),
            []
        )
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 200, y: 150), at: 1.12, identifier: next)), [])
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 200, y: 150), at: 1.18, identifier: next)),
            [.leftClick(.single)]
        )
    }

    func testCancelledEstablishedScrollStopsAndRemainingContactIsInert() throws {
        let engine = makeEngine()
        let first = finger
        let second = TouchIdentifier(rawValue: 2)
        let next = TouchIdentifier(rawValue: 3)
        let firstOrigin = TouchPoint(x: 300, y: 180)
        let secondOrigin = TouchPoint(x: 380, y: 180)

        XCTAssertEqual(engine.handle(sample(.began, firstOrigin, at: 1, identifier: first)), [])
        XCTAssertEqual(engine.handle(sample(.began, secondOrigin, at: 1.01, identifier: second)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 312, y: 180), at: 1.03, identifier: first)),
            [.scroll(ScrollDelta(dx: 6, dy: 0))]
        )
        XCTAssertEqual(
            engine.handle(sample(.cancelled, TouchPoint(x: 312, y: 180), at: 1.04, identifier: first)),
            []
        )
        XCTAssertFalse(engine.isInertiaActive)
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 440, y: 180), at: 1.06, identifier: second)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 440, y: 180), at: 1.08, identifier: second)),
            []
        )
        XCTAssertEqual(engine.handle(sample(.began, firstOrigin, at: 1.2, identifier: next)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: firstOrigin.x + 20, y: firstOrigin.y), at: 1.22, identifier: next)),
            [.pointerMoved(PointerDelta(dx: 20, dy: 0))]
        )
    }

    func testCancellingOwnedMovingFingerStopsOutputAndSuppressesExtraUntilItLifts() throws {
        let engine = makeEngine()
        let first = finger
        let extra = TouchIdentifier(rawValue: 2)
        let next = TouchIdentifier(rawValue: 3)
        let origin = TouchPoint(x: 300, y: 180)

        XCTAssertEqual(engine.handle(sample(.began, origin, at: 1, identifier: first)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 330, y: 180), at: 1.02, identifier: first)),
            [.pointerMoved(PointerDelta(dx: 30, dy: 0))]
        )
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 500, y: 220), at: 1.03, identifier: extra)), [])
        XCTAssertEqual(
            engine.handle(sample(.cancelled, TouchPoint(x: 330, y: 180), at: 1.04, identifier: first)),
            []
        )
        XCTAssertFalse(engine.isInertiaActive)
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 600, y: 280), at: 1.05, identifier: extra)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 600, y: 280), at: 1.08, identifier: extra)),
            []
        )
        XCTAssertEqual(engine.handle(sample(.began, origin, at: 1.2, identifier: next)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: origin.x + 10, y: origin.y), at: 1.22, identifier: next)),
            [.pointerMoved(PointerDelta(dx: 10, dy: 0))]
        )
    }

    func testCancellingIgnoredExtraDoesNotAbortEstablishedPointerOrScroll() throws {
        let pointerEngine = makeEngine()
        let first = finger
        let extra = TouchIdentifier(rawValue: 2)
        let origin = TouchPoint(x: 300, y: 180)

        XCTAssertEqual(pointerEngine.handle(sample(.began, origin, at: 1, identifier: first)), [])
        XCTAssertEqual(
            pointerEngine.handle(sample(.moved, TouchPoint(x: 330, y: 180), at: 1.02, identifier: first)),
            [.pointerMoved(PointerDelta(dx: 30, dy: 0))]
        )
        XCTAssertEqual(pointerEngine.handle(sample(.began, TouchPoint(x: 500, y: 200), at: 1.03, identifier: extra)), [])
        XCTAssertEqual(
            pointerEngine.handle(sample(.cancelled, TouchPoint(x: 500, y: 200), at: 1.04, identifier: extra)),
            []
        )
        XCTAssertEqual(
            pointerEngine.handle(sample(.moved, TouchPoint(x: 340, y: 180), at: 1.05, identifier: first)),
            [.pointerMoved(PointerDelta(dx: 10, dy: 0))]
        )
        XCTAssertEqual(pointerEngine.handle(sample(.ended, TouchPoint(x: 340, y: 180), at: 1.07, identifier: first)), [])

        let scrollEngine = makeEngine()
        let second = TouchIdentifier(rawValue: 2)
        let later = TouchIdentifier(rawValue: 3)
        XCTAssertEqual(scrollEngine.handle(sample(.began, TouchPoint(x: 300, y: 180), at: 1, identifier: first)), [])
        XCTAssertEqual(scrollEngine.handle(sample(.began, TouchPoint(x: 380, y: 180), at: 1.01, identifier: second)), [])
        XCTAssertEqual(
            scrollEngine.handle(sample(.moved, TouchPoint(x: 312, y: 180), at: 1.03, identifier: first)),
            [.scroll(ScrollDelta(dx: 6, dy: 0))]
        )
        XCTAssertEqual(
            scrollEngine.handle(sample(.began, TouchPoint(x: 500, y: 250), at: 1.04, identifier: later)),
            []
        )
        XCTAssertEqual(
            scrollEngine.handle(sample(.cancelled, TouchPoint(x: 500, y: 250), at: 1.05, identifier: later)),
            []
        )
        XCTAssertEqual(
            scrollEngine.handle(sample(.moved, TouchPoint(x: 324, y: 180), at: 1.06, identifier: first)),
            [.scroll(ScrollDelta(dx: 6, dy: 0))]
        )
    }

    func testCancelledAndRepeatedPalmCandidatesNeverClickOrSeedDoubleClick() throws {
        let engine = makeEngine()
        let next = TouchIdentifier(rawValue: 2)

        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 5, y: 180), at: 1, identifier: finger)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 70, y: 160), at: 1.03, identifier: finger)),
            []
        )
        XCTAssertEqual(
            engine.handle(sample(.cancelled, TouchPoint(x: 70, y: 160), at: 1.04, identifier: finger)),
            []
        )
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 420, y: 385), at: 1.08, identifier: finger)), [])
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 420, y: 385), at: 1.12, identifier: finger)),
            []
        )
        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 200, y: 180), at: 1.15, identifier: next)), [])
        XCTAssertEqual(
            engine.handle(sample(.ended, TouchPoint(x: 200, y: 180), at: 1.2, identifier: next)),
            [.leftClick(.single)]
        )
    }

    func testZeroGuardDepthsDisableTheirOwnBands() throws {
        let disabled = try PalmRejectionConfiguration(sideGuardWidth: 0, bottomGuardHeight: 0)
        let engine = makeEngine(palmRejection: disabled)

        XCTAssertEqual(engine.handle(sample(.began, TouchPoint(x: 0, y: 0), at: 1)), [])
        XCTAssertEqual(
            engine.handle(sample(.moved, TouchPoint(x: 20, y: 0), at: 1.02)),
            [.pointerMoved(PointerDelta(dx: 20, dy: 0))]
        )
    }

    func testTouchpadInputAppliesUpdatedSurfaceGuardAndKeepsItAcrossResume() throws {
        let input = TouchpadInput()
        let leftEdge = TouchPoint(x: 5, y: 180)

        XCTAssertEqual(input.handle(sample(.began, leftEdge, at: 1)), [])
        let unguarded = input.handle(sample(.moved, TouchPoint(x: 35, y: 180), at: 1.02))
        guard case .pointerMoved? = unguarded.first else {
            XCTFail("Expected ordinary movement before the surface geometry is known, got \(unguarded)")
            return
        }
        input.cancelCurrentGesture()
        input.updateSurface(surface)

        XCTAssertEqual(input.handle(sample(.began, leftEdge, at: 2)), [])
        XCTAssertEqual(input.handle(sample(.moved, TouchPoint(x: 65, y: 180), at: 2.02)), [])
        XCTAssertEqual(input.handle(sample(.ended, TouchPoint(x: 65, y: 180), at: 2.04)), [])

        input.pause()
        input.resume()
        let bottomEdge = TouchPoint(x: surface.width / 2, y: surface.height - 4)
        XCTAssertEqual(input.handle(sample(.began, bottomEdge, at: 3, identifier: TouchIdentifier(rawValue: 2))), [])
        XCTAssertEqual(
            input.handle(
                sample(
                    .moved,
                    TouchPoint(x: bottomEdge.x, y: bottomEdge.y - 30),
                    at: 3.02,
                    identifier: TouchIdentifier(rawValue: 2)
                )
            ),
            []
        )
        XCTAssertEqual(
            input.handle(
                sample(
                    .ended,
                    TouchPoint(x: bottomEdge.x, y: bottomEdge.y - 30),
                    at: 3.04,
                    identifier: TouchIdentifier(rawValue: 2)
                )
            ),
            []
        )
        let interior = TouchPoint(x: surface.width / 2, y: surface.height / 2)
        XCTAssertEqual(input.handle(sample(.began, interior, at: 4)), [])
        let resumed = input.handle(sample(.moved, TouchPoint(x: interior.x + 30, y: interior.y), at: 4.02))
        guard case .pointerMoved? = resumed.first else {
            XCTFail("Expected interior movement after resume, got \(resumed)")
            return
        }
    }

    private func makeEngine(
        gain: Double = 1,
        naturalScrolling: Bool = true,
        palmRejection: PalmRejectionConfiguration? = nil
    ) -> GestureEngine {
        let configuration = try! GestureConfiguration(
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
                velocityWindow: 0.1,
                releaseDelay: 0.08,
                maximumSpeed: 6_000
            ),
            movementTolerance: 5,
            clickTimeLimit: 0.25,
            doubleClickInterval: 0.35,
            twoFingerTapSyncTolerance: 0.15,
            naturalScrolling: naturalScrolling,
            palmRejection: palmRejection ?? palm
        )
        return GestureEngine(configuration: configuration, surface: surface)
    }

    private func sample(
        _ phase: TouchPhase,
        _ location: TouchPoint,
        at timestamp: TimeInterval,
        identifier: TouchIdentifier? = nil
    ) -> TouchSample {
        TouchSample(
            identifier: identifier ?? finger,
            phase: phase,
            location: location,
            timestamp: timestamp
        )
    }
}
