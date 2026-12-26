import ShabbyTouchpadDomain
import XCTest
@testable import ShabbyProtocol

final class PointerProtocolTests: XCTestCase {
    func testPointerMovementTravelsOnceThroughAuthenticatedSession() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        XCTAssertTrue(harness.client.isConnected)
        XCTAssertTrue(harness.server.isConnected)
        let baseline = harness.events.count
        let movement = PointerDelta(dx: 12.5, dy: -7.25)

        let sent = harness.client.sendPointerMove(movement)
        XCTAssertFalse(sent.ciphertext.isEmpty)
        XCTAssertEqual(sent.events, [])
        harness.accept(sent, from: .clientToServer)
        harness.settle(at: 0.1)

        let delivered = harness.events.dropFirst(baseline).compactMap { entry -> PointerDelta? in
            guard entry.0 == .serverToClient, case .pointerMoved(let delta) = entry.1 else {
                return nil
            }
            return delta
        }
        XCTAssertEqual(delivered, [movement])
        XCTAssertTrue(harness.client.isConnected)
        XCTAssertTrue(harness.server.isConnected)
    }

    func testPointerMovementIsOnlySentByConnectedClientRole() throws {
        let harness = try SessionHarness()
        let beforeConnect = harness.client.sendPointerMove(PointerDelta(dx: 3, dy: 4))
        XCTAssertTrue(beforeConnect.ciphertext.isEmpty)
        XCTAssertTrue(beforeConnect.events.isEmpty)
        XCTAssertEqual(harness.client.state, .handshakingTLS)

        harness.start()
        harness.settle(at: 0.05)
        let baseline = harness.events.count
        let fromServer = harness.server.sendPointerMove(PointerDelta(dx: 5, dy: 6))
        XCTAssertTrue(fromServer.ciphertext.isEmpty)
        XCTAssertTrue(fromServer.events.isEmpty)
        XCTAssertEqual(harness.server.state, .connected(try XCTUnwrap(connectedInfo(harness.server))))
        harness.settle(at: 0.1)
        XCTAssertEqual(harness.events.count, baseline)
        XCTAssertTrue(harness.server.isConnected)
        XCTAssertTrue(harness.client.isConnected)

        _ = harness.client.close()
        let afterClose = harness.client.sendPointerMove(PointerDelta(dx: 1, dy: 1))
        XCTAssertTrue(afterClose.ciphertext.isEmpty)
        XCTAssertTrue(afterClose.events.isEmpty)
    }

    func testInvalidPointerDeltasNeverReachTheWire() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        let baseline = harness.events.count
        let invalid = [
            PointerDelta(dx: .nan, dy: 0),
            PointerDelta(dx: 0, dy: .infinity),
            PointerDelta(dx: 1_000_001, dy: 0),
            PointerDelta(dx: 0, dy: -1_000_001)
        ]

        for delta in invalid {
            let output = harness.client.sendPointerMove(delta)
            XCTAssertTrue(output.ciphertext.isEmpty)
            XCTAssertTrue(output.events.isEmpty)
        }
        harness.settle(at: 0.1)

        XCTAssertEqual(harness.events.count, baseline)
        XCTAssertTrue(harness.client.isConnected)
        XCTAssertTrue(harness.server.isConnected)
    }

    func testLeftClicksTravelOnceThroughAuthenticatedSessionWithCountsInOrder() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        let baseline = harness.events.count

        let single = harness.client.sendLeftClick(.single)
        XCTAssertFalse(single.ciphertext.isEmpty)
        XCTAssertEqual(single.events, [])
        harness.accept(single, from: .clientToServer)
        harness.settle(at: 0.08)
        let double = harness.client.sendLeftClick(.double)
        XCTAssertFalse(double.ciphertext.isEmpty)
        XCTAssertEqual(double.events, [])
        harness.accept(double, from: .clientToServer)
        harness.settle(at: 0.11)

        let delivered = harness.events.dropFirst(baseline).compactMap { entry -> PointerClickCount? in
            guard entry.0 == .serverToClient, case .leftClick(let count) = entry.1 else {
                return nil
            }
            return count
        }
        XCTAssertEqual(delivered, [.single, .double])
        XCTAssertTrue(harness.client.isConnected)
        XCTAssertTrue(harness.server.isConnected)
    }

    func testLeftClicksAreOnlySentByConnectedClientRole() throws {
        let harness = try SessionHarness()
        let beforeConnect = harness.client.sendLeftClick(.single)
        XCTAssertTrue(beforeConnect.ciphertext.isEmpty)
        XCTAssertTrue(beforeConnect.events.isEmpty)
        XCTAssertEqual(harness.client.state, .handshakingTLS)

        harness.start()
        harness.settle(at: 0.05)
        let baseline = harness.events.count
        let fromServer = harness.server.sendLeftClick(.double)
        XCTAssertTrue(fromServer.ciphertext.isEmpty)
        XCTAssertTrue(fromServer.events.isEmpty)
        harness.settle(at: 0.1)
        XCTAssertEqual(harness.events.count, baseline)

        _ = harness.client.close()
        let afterClose = harness.client.sendLeftClick(.double)
        XCTAssertTrue(afterClose.ciphertext.isEmpty)
        XCTAssertTrue(afterClose.events.isEmpty)
    }

    func testPointerClickPayloadsAcceptOnlySingleOrDoubleCounts() throws {
        XCTAssertEqual(PointerClickPayload.encode(.single), Data([1]))
        XCTAssertEqual(PointerClickPayload.encode(.double), Data([2]))
        XCTAssertEqual(try PointerClickPayload.decode(Data([1])), .single)
        XCTAssertEqual(try PointerClickPayload.decode(Data([2])), .double)
        for invalid in [Data(), Data([0]), Data([3]), Data([1, 0])] {
            XCTAssertThrowsError(try PointerClickPayload.decode(invalid)) { error in
                XCTAssertEqual(error as? SessionError, .malformedFrame)
            }
        }
    }

    func testTamperedAndReplayedLeftClicksNeverProduceAnotherClick() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        let sent = harness.client.sendLeftClick(.double)
        var tampered = Data(sent.ciphertext.joined())
        tampered[tampered.count - 1] ^= 0x01
        let rejected = harness.server.receive(tampered, at: 0.1)
        XCTAssertEqual(harness.server.state, .failed(.integrityFailure))
        XCTAssertFalse(rejected.events.contains { event in
            if case .leftClick = event { return true }
            return false
        })

        let replayHarness = try SessionHarness()
        replayHarness.start()
        replayHarness.settle(at: 0.05)
        let original = replayHarness.client.sendLeftClick(.single)
        let wire = Data(original.ciphertext.joined())
        let first = replayHarness.server.receive(wire, at: 0.1)
        XCTAssertEqual(first.events.filter {
            if case .leftClick = $0 { return true }
            return false
        }, [.leftClick(.single)])
        let replay = replayHarness.server.receive(wire, at: 0.12)
        XCTAssertEqual(replayHarness.server.state, .failed(.integrityFailure))
        XCTAssertFalse(replay.events.contains { event in
            if case .leftClick = event { return true }
            return false
        })
    }

    func testMalformedPointerPayloadsAreRejected() throws {
        XCTAssertThrowsError(try PointerMovePayload.decode(Data())) { error in
            XCTAssertEqual(error as? SessionError, .malformedFrame)
        }
        XCTAssertThrowsError(try PointerMovePayload.decode(Data(repeating: 0, count: 15))) { error in
            XCTAssertEqual(error as? SessionError, .malformedFrame)
        }
        let nonFinite = try XCTUnwrap(PointerMovePayload.encode(PointerDelta(dx: 1, dy: 2)))
        var nanPayload = Data()
        nanPayload.appendBigEndian(Double.nan.bitPattern)
        nanPayload.append(nonFinite.suffix(8))
        XCTAssertThrowsError(try PointerMovePayload.decode(nanPayload)) { error in
            XCTAssertEqual(error as? SessionError, .malformedFrame)
        }
        var overflowPayload = Data()
        overflowPayload.appendBigEndian(Double(1_000_001).bitPattern)
        overflowPayload.append(nonFinite.suffix(8))
        XCTAssertThrowsError(try PointerMovePayload.decode(overflowPayload)) { error in
            XCTAssertEqual(error as? SessionError, .malformedFrame)
        }
    }

    func testTamperedPointerMovementIsRejectedWithoutProducingAnEffect() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        let sent = harness.client.sendPointerMove(PointerDelta(dx: 8, dy: -2))
        var record = Data(sent.ciphertext.joined())
        XCTAssertGreaterThan(record.count, 16)
        record[record.count - 1] ^= 0x01

        let received = harness.server.receive(record, at: 0.11)

        XCTAssertEqual(harness.server.state, .failed(.integrityFailure))
        XCTAssertFalse(received.events.contains { event in
            if case .pointerMoved = event { return true }
            return false
        })
    }

    func testReplayedPointerMovementTakesEffectAtMostOnce() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        let sent = harness.client.sendPointerMove(PointerDelta(dx: -6, dy: 9))
        let record = Data(sent.ciphertext.joined())
        XCTAssertFalse(record.isEmpty)

        let first = harness.server.receive(record, at: 0.11)
        let firstMovements = first.events.compactMap { event -> PointerDelta? in
            guard case .pointerMoved(let delta) = event else { return nil }
            return delta
        }
        XCTAssertEqual(firstMovements, [PointerDelta(dx: -6, dy: 9)])
        XCTAssertTrue(harness.server.isConnected)

        let replay = harness.server.receive(record, at: 0.12)

        XCTAssertEqual(harness.server.state, .failed(.integrityFailure))
        XCTAssertFalse(replay.events.contains { event in
            if case .pointerMoved = event { return true }
            return false
        })
    }

    func testRightClickAndTwoAxisScrollTravelThroughAuthenticatedSessionWithoutChangingSigns() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        let baseline = harness.events.count
        let scroll = ScrollDelta(dx: -12.5, dy: 7.25)

        let right = harness.client.sendRightClick()
        XCTAssertFalse(right.ciphertext.isEmpty)
        XCTAssertEqual(right.events, [])
        harness.accept(right, from: .clientToServer)
        harness.settle(at: 0.08)
        let sentScroll = harness.client.sendScroll(scroll)
        XCTAssertFalse(sentScroll.ciphertext.isEmpty)
        XCTAssertEqual(sentScroll.events, [])
        harness.accept(sentScroll, from: .clientToServer)
        harness.settle(at: 0.11)

        let delivered = harness.events.dropFirst(baseline).compactMap { entry -> SessionEvent? in
            guard entry.0 == .serverToClient else { return nil }
            switch entry.1 {
            case .rightClick, .scroll:
                return entry.1
            default:
                return nil
            }
        }
        XCTAssertEqual(delivered, [.rightClick, .scroll(scroll)])
        XCTAssertTrue(harness.client.isConnected)
        XCTAssertTrue(harness.server.isConnected)
    }

    func testRightClickAndScrollAreOnlySentByConnectedClientRole() throws {
        let harness = try SessionHarness()
        let beforeConnectRight = harness.client.sendRightClick()
        let beforeConnectScroll = harness.client.sendScroll(ScrollDelta(dx: 1, dy: -2))
        XCTAssertTrue(beforeConnectRight.ciphertext.isEmpty)
        XCTAssertTrue(beforeConnectScroll.ciphertext.isEmpty)
        XCTAssertTrue(beforeConnectRight.events.isEmpty)
        XCTAssertTrue(beforeConnectScroll.events.isEmpty)

        harness.start()
        harness.settle(at: 0.05)
        let baseline = harness.events.count
        let fromServer = harness.server.sendRightClick()
        let serverScroll = harness.server.sendScroll(ScrollDelta(dx: 3, dy: 4))
        XCTAssertTrue(fromServer.ciphertext.isEmpty)
        XCTAssertTrue(serverScroll.ciphertext.isEmpty)
        harness.settle(at: 0.1)
        XCTAssertEqual(harness.events.count, baseline)

        _ = harness.client.close()
        let afterClose = harness.client.sendRightClick()
        let scrollAfterClose = harness.client.sendScroll(ScrollDelta(dx: 5, dy: 6))
        XCTAssertTrue(afterClose.ciphertext.isEmpty)
        XCTAssertTrue(scrollAfterClose.ciphertext.isEmpty)
        XCTAssertTrue(afterClose.events.isEmpty)
        XCTAssertTrue(scrollAfterClose.events.isEmpty)
    }

    func testInvalidScrollDeltasNeverReachTheWire() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        let baseline = harness.events.count
        let invalid = [
            ScrollDelta(dx: .nan, dy: 0),
            ScrollDelta(dx: 0, dy: .infinity),
            ScrollDelta(dx: 1_000_001, dy: 0),
            ScrollDelta(dx: 0, dy: -1_000_001)
        ]
        for delta in invalid {
            let output = harness.client.sendScroll(delta)
            XCTAssertTrue(output.ciphertext.isEmpty)
            XCTAssertTrue(output.events.isEmpty)
        }
        harness.settle(at: 0.1)
        XCTAssertEqual(harness.events.count, baseline)
        XCTAssertTrue(harness.server.isConnected)
    }

    func testScrollPayloadsRequireFiniteBoundedTwoAxisValues() throws {
        let delta = ScrollDelta(dx: -18.75, dy: 42.5)
        let payload = try XCTUnwrap(ScrollPayload.encode(delta))
        XCTAssertEqual(try ScrollPayload.decode(payload), delta)
        for invalid in [Data(), payload.dropLast(), Data(repeating: 0, count: 24)] {
            XCTAssertThrowsError(try ScrollPayload.decode(Data(invalid))) { error in
                XCTAssertEqual(error as? SessionError, .malformedFrame)
            }
        }
        var nanPayload = Data()
        nanPayload.appendBigEndian(Double.nan.bitPattern)
        nanPayload.appendBigEndian(Double(1).bitPattern)
        XCTAssertThrowsError(try ScrollPayload.decode(nanPayload)) { error in
            XCTAssertEqual(error as? SessionError, .malformedFrame)
        }
        XCTAssertNil(ScrollPayload.encode(ScrollDelta(dx: .infinity, dy: 0)))
        XCTAssertNil(ScrollPayload.encode(ScrollDelta(dx: 0, dy: 1_000_001)))
    }

    func testDragBoundariesAndMovementTravelInOrderThroughAuthenticatedSession() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        let baseline = harness.events.count
        let movement = PointerDelta(dx: 12.5, dy: -7.25)

        let started = harness.client.sendDragStart()
        XCTAssertFalse(started.ciphertext.isEmpty)
        XCTAssertEqual(started.events, [])
        harness.accept(started, from: .clientToServer)
        harness.settle(at: 0.06)
        let moved = harness.client.sendPointerMove(movement)
        XCTAssertFalse(moved.ciphertext.isEmpty)
        harness.accept(moved, from: .clientToServer)
        harness.settle(at: 0.07)
        let ended = harness.client.sendDragEnd()
        XCTAssertFalse(ended.ciphertext.isEmpty)
        XCTAssertEqual(ended.events, [])
        harness.accept(ended, from: .clientToServer)
        harness.settle(at: 0.08)

        let delivered = harness.events.dropFirst(baseline).compactMap { entry -> SessionEvent? in
            guard entry.0 == .serverToClient else { return nil }
            switch entry.1 {
            case .dragStarted, .pointerMoved, .dragEnded:
                return entry.1
            default:
                return nil
            }
        }
        XCTAssertEqual(delivered, [.dragStarted, .pointerMoved(movement), .dragEnded])
        XCTAssertTrue(harness.client.isConnected)
        XCTAssertTrue(harness.server.isConnected)
    }

    func testDragBoundariesAreOnlySentByConnectedClientRole() throws {
        let harness = try SessionHarness()
        let beforeStart = harness.client.sendDragStart()
        let beforeEnd = harness.client.sendDragEnd()
        XCTAssertTrue(beforeStart.ciphertext.isEmpty)
        XCTAssertTrue(beforeEnd.ciphertext.isEmpty)
        XCTAssertTrue(beforeStart.events.isEmpty)
        XCTAssertTrue(beforeEnd.events.isEmpty)

        harness.start()
        harness.settle(at: 0.05)
        let baseline = harness.events.count
        let fromServerStart = harness.server.sendDragStart()
        let fromServerEnd = harness.server.sendDragEnd()
        XCTAssertTrue(fromServerStart.ciphertext.isEmpty)
        XCTAssertTrue(fromServerEnd.ciphertext.isEmpty)
        XCTAssertTrue(fromServerStart.events.isEmpty)
        XCTAssertTrue(fromServerEnd.events.isEmpty)
        harness.settle(at: 0.1)
        XCTAssertEqual(harness.events.count, baseline)

        _ = harness.client.close()
        let afterCloseStart = harness.client.sendDragStart()
        let afterCloseEnd = harness.client.sendDragEnd()
        XCTAssertTrue(afterCloseStart.ciphertext.isEmpty)
        XCTAssertTrue(afterCloseEnd.ciphertext.isEmpty)
        XCTAssertTrue(afterCloseStart.events.isEmpty)
        XCTAssertTrue(afterCloseEnd.events.isEmpty)
    }

    func testBackloggedPointerMovesCoalesceWithoutReplayingOrDoubleCountingInFlightMotion() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        let baseline = harness.events.count

        let first = harness.client.enqueuePointerMove(PointerDelta(dx: 3, dy: -1))
        XCTAssertTrue(first.ciphertext.isEmpty)
        let inFlight = harness.client.flushPendingInput()
        XCTAssertFalse(inFlight.ciphertext.isEmpty)

        let second = harness.client.enqueuePointerMove(PointerDelta(dx: 4, dy: 2))
        let third = harness.client.enqueuePointerMove(PointerDelta(dx: -1, dy: 5))
        XCTAssertTrue(second.ciphertext.isEmpty)
        XCTAssertTrue(third.ciphertext.isEmpty)
        let coalesced = harness.client.flushPendingInput()
        XCTAssertFalse(coalesced.ciphertext.isEmpty)

        harness.accept(inFlight, from: .clientToServer)
        harness.accept(coalesced, from: .clientToServer)
        harness.settle(at: 0.08)

        let delivered = harness.events.dropFirst(baseline).compactMap { entry -> PointerDelta? in
            guard entry.0 == .serverToClient, case .pointerMoved(let delta) = entry.1 else {
                return nil
            }
            return delta
        }
        XCTAssertEqual(
            delivered,
            [PointerDelta(dx: 3, dy: -1), PointerDelta(dx: 3, dy: 7)]
        )
        let final = delivered.reduce(PointerDelta.zero) {
            PointerDelta(dx: $0.dx + $1.dx, dy: $0.dy + $1.dy)
        }
        XCTAssertEqual(final, PointerDelta(dx: 6, dy: 6))
        XCTAssertTrue(harness.client.isConnected)
        XCTAssertTrue(harness.server.isConnected)
    }

    func testBackloggedScrollsCoalesceWhilePreservingEverySignedDelta() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        let baseline = harness.events.count

        let first = ScrollDelta(dx: 1.25, dy: -2.5)
        XCTAssertTrue(harness.client.enqueueScroll(first).ciphertext.isEmpty)
        let inFlight = harness.client.flushPendingInput()
        XCTAssertFalse(inFlight.ciphertext.isEmpty)

        let pending = [
            ScrollDelta(dx: 2.25, dy: 4.75),
            ScrollDelta(dx: -0.5, dy: -1.25),
            ScrollDelta(dx: 0.25, dy: 0.5)
        ]
        for delta in pending {
            XCTAssertTrue(harness.client.enqueueScroll(delta).ciphertext.isEmpty)
        }
        let coalesced = harness.client.flushPendingInput()
        XCTAssertFalse(coalesced.ciphertext.isEmpty)

        harness.accept(inFlight, from: .clientToServer)
        harness.accept(coalesced, from: .clientToServer)
        harness.settle(at: 0.08)

        let delivered = harness.events.dropFirst(baseline).compactMap { entry -> ScrollDelta? in
            guard entry.0 == .serverToClient, case .scroll(let delta) = entry.1 else {
                return nil
            }
            return delta
        }
        XCTAssertEqual(
            delivered,
            [first, ScrollDelta(dx: 2.0, dy: 4.0)]
        )
        let final = delivered.reduce(ScrollDelta.zero) {
            ScrollDelta(dx: $0.dx + $1.dx, dy: $0.dy + $1.dy)
        }
        XCTAssertEqual(final, ScrollDelta(dx: 3.25, dy: 1.5))
        XCTAssertTrue(harness.client.isConnected)
        XCTAssertTrue(harness.server.isConnected)
    }

    func testBackloggedBoundariesAndDragRemainOrderedAroundCoalescedMotion() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        let baseline = harness.events.count

        XCTAssertTrue(harness.client.enqueuePointerMove(PointerDelta(dx: 1, dy: 0)).ciphertext.isEmpty)
        let inFlight = harness.client.flushPendingInput()
        harness.accept(inFlight, from: .clientToServer)
        harness.pump(to: .clientToServer, at: 0.06)

        XCTAssertTrue(harness.client.enqueuePointerMove(PointerDelta(dx: 2, dy: 1)).ciphertext.isEmpty)
        XCTAssertTrue(harness.client.enqueuePointerMove(PointerDelta(dx: 1, dy: 0)).ciphertext.isEmpty)
        XCTAssertTrue(harness.client.enqueueLeftClick(.single).ciphertext.isEmpty)
        XCTAssertTrue(harness.client.enqueueRightClick().ciphertext.isEmpty)
        XCTAssertTrue(harness.client.enqueuePointerMove(PointerDelta(dx: 3, dy: -1)).ciphertext.isEmpty)
        XCTAssertTrue(harness.client.enqueueScroll(ScrollDelta(dx: 4, dy: 2)).ciphertext.isEmpty)
        XCTAssertTrue(harness.client.enqueueScroll(ScrollDelta(dx: 1, dy: -1)).ciphertext.isEmpty)
        XCTAssertTrue(harness.client.enqueuePointerMove(PointerDelta(dx: 5, dy: 2)).ciphertext.isEmpty)
        XCTAssertTrue(harness.client.enqueueLeftClick(.double).ciphertext.isEmpty)
        XCTAssertTrue(harness.client.enqueueDragStart().ciphertext.isEmpty)
        XCTAssertTrue(harness.client.enqueuePointerMove(PointerDelta(dx: 6, dy: 3)).ciphertext.isEmpty)
        XCTAssertTrue(harness.client.enqueuePointerMove(PointerDelta(dx: -1, dy: 1)).ciphertext.isEmpty)
        XCTAssertTrue(harness.client.enqueueDragEnd().ciphertext.isEmpty)
        XCTAssertTrue(harness.client.enqueuePointerMove(PointerDelta(dx: -2, dy: -2)).ciphertext.isEmpty)
        let backlog = harness.client.flushPendingInput()
        XCTAssertFalse(backlog.ciphertext.isEmpty)

        let encrypted = Data(backlog.ciphertext.joined())
        var offset = encrypted.startIndex
        let segmentSizes = [1, 2, 5, 3, 13, 8, 1, 21]
        var segmentIndex = 0
        var receivedEvents: [SessionEvent] = []
        while offset < encrypted.endIndex {
            let size = segmentSizes[segmentIndex % segmentSizes.count]
            let end = encrypted.index(offset, offsetBy: size, limitedBy: encrypted.endIndex) ?? encrypted.endIndex
            let output = harness.server.receive(Data(encrypted[offset..<end]), at: 0.07)
            receivedEvents.append(contentsOf: output.events)
            offset = end
            segmentIndex += 1
        }

        let expected: [SessionEvent] = [
            .pointerMoved(PointerDelta(dx: 3, dy: 1)),
            .leftClick(.single),
            .rightClick,
            .pointerMoved(PointerDelta(dx: 3, dy: -1)),
            .scroll(ScrollDelta(dx: 5, dy: 1)),
            .pointerMoved(PointerDelta(dx: 5, dy: 2)),
            .leftClick(.double),
            .dragStarted,
            .pointerMoved(PointerDelta(dx: 5, dy: 4)),
            .dragEnded,
            .pointerMoved(PointerDelta(dx: -2, dy: -2))
        ]
        XCTAssertEqual(receivedEvents, expected)
        let firstMove = harness.events.dropFirst(baseline).compactMap { entry -> SessionEvent? in
            guard entry.0 == .serverToClient else { return nil }
            if case .pointerMoved = entry.1 { return entry.1 }
            return nil
        }
        XCTAssertEqual(firstMove, [.pointerMoved(PointerDelta(dx: 1, dy: 0))])
        XCTAssertTrue(harness.client.isConnected)
        XCTAssertTrue(harness.server.isConnected)
    }

    func testOversizedCoalescedMotionAndScrollSplitWithoutLosingDisplacement() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        let baseline = harness.events.count
        let pointerStep = PointerDelta(dx: 600_000, dy: -450_000)
        let scrollStep = ScrollDelta(dx: -600_000, dy: 450_000)
        for _ in 0..<3 {
            XCTAssertTrue(harness.client.enqueuePointerMove(pointerStep).ciphertext.isEmpty)
        }
        for _ in 0..<3 {
            XCTAssertTrue(harness.client.enqueueScroll(scrollStep).ciphertext.isEmpty)
        }
        let output = harness.client.flushPendingInput()
        XCTAssertFalse(output.ciphertext.isEmpty)
        harness.accept(output, from: .clientToServer)
        harness.settle(at: 0.08)

        var deliveredPointer = PointerDelta.zero
        var deliveredScroll = ScrollDelta.zero
        var pointerFrames = 0
        var scrollFrames = 0
        for entry in harness.events.dropFirst(baseline) where entry.0 == .serverToClient {
            switch entry.1 {
            case .pointerMoved(let delta):
                deliveredPointer.dx += delta.dx
                deliveredPointer.dy += delta.dy
                pointerFrames += 1
            case .scroll(let delta):
                deliveredScroll.dx += delta.dx
                deliveredScroll.dy += delta.dy
                scrollFrames += 1
            default:
                break
            }
        }
        XCTAssertEqual(deliveredPointer, PointerDelta(dx: 1_800_000, dy: -1_350_000))
        XCTAssertEqual(deliveredScroll, ScrollDelta(dx: -1_800_000, dy: 1_350_000))
        XCTAssertGreaterThan(pointerFrames, 1)
        XCTAssertGreaterThan(scrollFrames, 1)
        XCTAssertTrue(harness.client.isConnected)
        XCTAssertTrue(harness.server.isConnected)
    }

    func testAlternatingPendingRunsAreBoundedAndOverflowFailsClosedWithoutPartialReplay() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        var failedOutput = SessionOutput()
        var enqueued = 0
        for index in 0..<2_000 {
            let delta = PointerDelta(dx: Double((index % 9) + 1), dy: 0)
            if index.isMultiple(of: 2) {
                failedOutput = harness.client.enqueuePointerMove(delta)
            } else {
                failedOutput = harness.client.enqueueScroll(ScrollDelta(dx: delta.dx, dy: 0))
            }
            enqueued += 1
            if failedOutput.events.contains(.stateChanged(.failed(.internalFailure))) {
                break
            }
        }
        XCTAssertLessThan(enqueued, 2_000)
        XCTAssertEqual(harness.client.state, .failed(.internalFailure))
        XCTAssertFalse(harness.client.isConnected)
        XCTAssertTrue(failedOutput.ciphertext.isEmpty)
        XCTAssertTrue(harness.client.flushPendingInput().ciphertext.isEmpty)
        XCTAssertTrue(harness.client.flushPendingInput().events.isEmpty)
        _ = harness.server.tick(at: 6.0)
        XCTAssertTrue(harness.events.allSatisfy { entry in
            if entry.0 == .serverToClient, case .pointerMoved = entry.1 { return false }
            if entry.0 == .serverToClient, case .scroll = entry.1 { return false }
            return true
        })
    }

    func testSameKindAccumulationIsBoundedByProjectedFramesAndOverflowFailsClosedWithoutPartialReplay() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        let limit = 256
        for _ in 0..<limit {
            let output = harness.client.enqueuePointerMove(PointerDelta(dx: 1_000_000, dy: 0))
            XCTAssertTrue(output.events.isEmpty)
            XCTAssertTrue(output.ciphertext.isEmpty)
        }
        XCTAssertTrue(harness.client.isConnected)
        let overflow = harness.client.enqueuePointerMove(PointerDelta(dx: 1_000_000, dy: -1_000_000))
        XCTAssertEqual(overflow.events, [.stateChanged(.failed(.internalFailure))])
        XCTAssertTrue(overflow.ciphertext.isEmpty)
        XCTAssertFalse(harness.client.isConnected)
        XCTAssertTrue(harness.client.flushPendingInput().events.isEmpty)
        XCTAssertTrue(harness.client.flushPendingInput().ciphertext.isEmpty)
        XCTAssertTrue(harness.events.allSatisfy { entry in
            if entry.0 == .serverToClient, case .pointerMoved = entry.1 { return false }
            return true
        })
    }

    func testDirectBoundaryFlushesEarlierQueuedMotionBeforeTakingEffect() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        let baseline = harness.events.count

        XCTAssertTrue(
            harness.client.enqueuePointerMove(PointerDelta(dx: 4, dy: -1)).ciphertext.isEmpty
        )
        let boundary = harness.client.sendLeftClick(.single)
        XCTAssertFalse(boundary.ciphertext.isEmpty)
        harness.accept(boundary, from: .clientToServer)
        harness.settle(at: 0.08)

        let delivered = harness.events.dropFirst(baseline).compactMap { entry -> SessionEvent? in
            guard entry.0 == .serverToClient else { return nil }
            switch entry.1 {
            case .pointerMoved, .leftClick:
                return entry.1
            default:
                return nil
            }
        }
        XCTAssertEqual(delivered, [.pointerMoved(PointerDelta(dx: 4, dy: -1)), .leftClick(.single)])
        XCTAssertTrue(harness.client.flushPendingInput().ciphertext.isEmpty)
    }

    func testSessionChannelHoldsBackEncryptionUntilInFlightSendCompletesThenDeliversCoalescedOrder() throws {
        let timing = SessionTiming(heartbeatInterval: 1, livenessTimeout: 5)
        let transport = ManualSessionTransport()
        let server = try SecureSession(
            role: .server,
            credential: TestCredentials.primary,
            randomBytes: { count in Data(repeating: 0x72, count: count) },
            heartbeatInterval: timing.heartbeatInterval,
            livenessTimeout: timing.livenessTimeout
        )
        _ = server.start(at: 0)
        let (channel, queue) = try connectManualChannel(
            transport: transport,
            server: server,
            timing: timing,
            clock: { 0 },
            maximumInFlightSends: 1
        )
        for _ in 0..<3 {
            queue.sync {}
        }
        XCTAssertTrue(transport.takeOutbound().isEmpty)
        transport.automaticallyCompletesSends = false
        var delivered: [SessionEvent] = []

        channel.sendPointerMove(PointerDelta(dx: 2, dy: 0))
        queue.sync {}
        let first = transport.takeOutbound()
        XCTAssertFalse(first.isEmpty)
        XCTAssertEqual(transport.queuedSendCompletionCount, 1)
        deliverManualEncrypted(first, to: server, at: 0.1, events: &delivered)
        XCTAssertEqual(delivered, [.pointerMoved(PointerDelta(dx: 2, dy: 0))])

        channel.sendPointerMove(PointerDelta(dx: 3, dy: 1))
        channel.sendPointerMove(PointerDelta(dx: -1, dy: 2))
        channel.sendPointerMove(PointerDelta(dx: 4, dy: -1))
        channel.sendScroll(ScrollDelta(dx: 1.5, dy: -2))
        channel.sendScroll(ScrollDelta(dx: 2.5, dy: 1))
        channel.sendLeftClick(.single)
        channel.sendPointerMove(PointerDelta(dx: 5, dy: 0))
        queue.sync {}

        XCTAssertTrue(transport.takeOutbound().isEmpty)
        XCTAssertEqual(transport.queuedSendCompletionCount, 1)
        XCTAssertEqual(delivered.count, 1)

        transport.enableAutomaticSendCompletion()
        for _ in 0..<8 {
            queue.sync {}
            let chunks = transport.takeOutbound()
            if !chunks.isEmpty {
                deliverManualEncrypted(chunks, to: server, at: 0.12, events: &delivered)
            }
            queue.sync {}
        }

        XCTAssertEqual(
            delivered.filter {
                switch $0 {
                case .pointerMoved, .scroll, .leftClick, .rightClick, .dragStarted, .dragEnded:
                    return true
                default:
                    return false
                }
            },
            [
                .pointerMoved(PointerDelta(dx: 2, dy: 0)),
                .pointerMoved(PointerDelta(dx: 6, dy: 2)),
                .scroll(ScrollDelta(dx: 4, dy: -1)),
                .leftClick(.single),
                .pointerMoved(PointerDelta(dx: 5, dy: 0))
            ]
        )
        let finalPosition = delivered.reduce(PointerDelta.zero) { total, event in
            guard case .pointerMoved(let delta) = event else { return total }
            return PointerDelta(dx: total.dx + delta.dx, dy: total.dy + delta.dy)
        }
        XCTAssertEqual(finalPosition, PointerDelta(dx: 13, dy: 2))
    }

    func testDefaultInFlightWindowCoalescesOverflowWhilePreservingCumulativePositionScrollAndClickOrder() throws {
        let timing = SessionTiming(heartbeatInterval: 1, livenessTimeout: 5)
        let transport = ManualSessionTransport()
        let server = try SecureSession(
            role: .server,
            credential: TestCredentials.primary,
            randomBytes: { count in Data(repeating: 0x72, count: count) },
            heartbeatInterval: timing.heartbeatInterval,
            livenessTimeout: timing.livenessTimeout
        )
        _ = server.start(at: 0)
        let (channel, queue) = try connectManualChannel(
            transport: transport,
            server: server,
            timing: timing,
            clock: { 0 }
        )
        for _ in 0..<3 {
            queue.sync {}
        }
        XCTAssertTrue(transport.takeOutbound().isEmpty)
        transport.automaticallyCompletesSends = false
        var delivered: [SessionEvent] = []
        let window = SessionChannel.defaultMaximumInFlightSends
        let firstMoves = (1...window).map { PointerDelta(dx: Double($0), dy: 0) }

        for move in firstMoves {
            channel.sendPointerMove(move)
        }
        channel.sendPointerMove(PointerDelta(dx: 2, dy: 1))
        channel.sendPointerMove(PointerDelta(dx: -1, dy: 2))
        channel.sendPointerMove(PointerDelta(dx: 4, dy: -1))
        channel.sendScroll(ScrollDelta(dx: 1.5, dy: -2))
        channel.sendScroll(ScrollDelta(dx: 2.5, dy: 1))
        channel.sendLeftClick(.double)
        channel.sendPointerMove(PointerDelta(dx: 5, dy: 0))
        channel.sendPointerMove(PointerDelta(dx: -2, dy: 3))
        queue.sync {}

        let encryptedWindow = transport.takeOutbound()
        XCTAssertEqual(encryptedWindow.count, window)
        XCTAssertEqual(transport.queuedSendCompletionCount, window)
        deliverManualEncrypted(encryptedWindow, to: server, at: 0.1, events: &delivered)
        XCTAssertEqual(delivered, firstMoves.map { .pointerMoved($0) })

        channel.sendPointerMove(PointerDelta(dx: 1, dy: -2))
        queue.sync {}
        XCTAssertTrue(transport.takeOutbound().isEmpty)
        XCTAssertEqual(delivered.count, window)

        transport.enableAutomaticSendCompletion()
        for _ in 0..<12 {
            queue.sync {}
            let chunks = transport.takeOutbound()
            if !chunks.isEmpty {
                deliverManualEncrypted(chunks, to: server, at: 0.12, events: &delivered)
            }
            queue.sync {}
        }

        let expectedTail: [SessionEvent] = [
            .pointerMoved(PointerDelta(dx: 5, dy: 2)),
            .scroll(ScrollDelta(dx: 4, dy: -1)),
            .leftClick(.double),
            .pointerMoved(PointerDelta(dx: 4, dy: 1))
        ]
        XCTAssertEqual(Array(delivered.dropFirst(window)), expectedTail)
        let finalPosition = delivered.reduce(PointerDelta.zero) { total, event in
            guard case .pointerMoved(let delta) = event else { return total }
            return PointerDelta(dx: total.dx + delta.dx, dy: total.dy + delta.dy)
        }
        let expectedPosition = (1...window).reduce(PointerDelta.zero) { total, value in
            PointerDelta(dx: total.dx + Double(value), dy: total.dy)
        }
        XCTAssertEqual(finalPosition, PointerDelta(dx: expectedPosition.dx + 9, dy: 3))
    }

    func testInboundHeartbeatKeepsBackpressuredChannelAliveAndQueuesPongUntilSendWindowRecovers() throws {
        let timing = SessionTiming(heartbeatInterval: 1, livenessTimeout: 5)
        let clockLock = NSLock()
        var fakeNow: TimeInterval = 0
        let clock: () -> TimeInterval = {
            clockLock.lock()
            defer { clockLock.unlock() }
            return fakeNow
        }
        let transport = ManualSessionTransport()
        let server = try SecureSession(
            role: .server,
            credential: TestCredentials.primary,
            randomBytes: { count in Data(repeating: 0x72, count: count) },
            heartbeatInterval: timing.heartbeatInterval,
            livenessTimeout: timing.livenessTimeout
        )
        _ = server.start(at: 0)
        let (channel, queue) = try connectManualChannel(
            transport: transport,
            server: server,
            timing: timing,
            clock: clock,
            maximumInFlightSends: 1
        )
        for _ in 0..<3 {
            queue.sync {}
        }
        XCTAssertTrue(transport.takeOutbound().isEmpty)
        var failures: [SessionError] = []
        channel.onSessionEvent = { event in
            if case .stateChanged(.failed(let error)) = event {
                failures.append(error)
            }
        }
        transport.automaticallyCompletesSends = false

        channel.sendPointerMove(PointerDelta(dx: 2, dy: 0))
        queue.sync {}
        let inFlight = transport.takeOutbound()
        XCTAssertEqual(inFlight.count, 1)
        XCTAssertEqual(transport.queuedSendCompletionCount, 1)
        var early: [SessionEvent] = []
        deliverManualEncrypted(inFlight, to: server, at: 0.1, events: &early)
        XCTAssertEqual(early, [.pointerMoved(PointerDelta(dx: 2, dy: 0))])

        let ping = server.tick(at: 2.0)
        clockLock.lock()
        fakeNow = 4.0
        clockLock.unlock()
        for chunk in ping.ciphertext {
            transport.deliverInbound(chunk)
        }
        queue.sync {}
        XCTAssertTrue(transport.takeOutbound().isEmpty)
        XCTAssertEqual(transport.queuedSendCompletionCount, 1)

        channel.tick(at: 6.5)
        queue.sync {}
        XCTAssertTrue(failures.isEmpty)
        XCTAssertTrue(transport.takeOutbound().isEmpty)
        XCTAssertEqual(transport.queuedSendCompletionCount, 1)

        transport.enableAutomaticSendCompletion()
        var replies: [SessionEvent] = []
        for _ in 0..<8 {
            queue.sync {}
            let chunks = transport.takeOutbound()
            if !chunks.isEmpty {
                deliverManualEncrypted(chunks, to: server, at: 4.1, events: &replies)
            }
            queue.sync {}
        }
        XCTAssertTrue(replies.contains(.heartbeatAcknowledged(0)), "\(replies)")
        XCTAssertTrue(replies.contains(.heartbeatReceived(1)), "\(replies)")

        channel.tick(at: 10.1)
        queue.sync {}
        XCTAssertEqual(failures, [.heartbeatTimeout])
    }

    func testTerminalAlertDrainSurvivesConnectionTimeoutAndCompletesWithoutTransportFailure() throws {
        let timing = SessionTiming(heartbeatInterval: 1, livenessTimeout: 10)
        let clockLock = NSLock()
        var fakeNow: TimeInterval = 0
        let clock: () -> TimeInterval = {
            clockLock.lock()
            defer { clockLock.unlock() }
            return fakeNow
        }
        let transport = ManualSessionTransport()
        let server = try SecureSession(
            role: .server,
            credential: TestCredentials.primary,
            randomBytes: { count in Data(repeating: 0x72, count: count) },
            heartbeatInterval: timing.heartbeatInterval,
            livenessTimeout: timing.livenessTimeout
        )
        _ = server.start(at: 0)
        let (channel, queue) = try connectManualChannel(
            transport: transport,
            server: server,
            timing: timing,
            clock: clock,
            maximumInFlightSends: 1
        )
        for _ in 0..<3 {
            queue.sync {}
        }
        XCTAssertTrue(transport.takeOutbound().isEmpty)
        var events: [SessionEvent] = []
        var transportFailures = 0
        var finished = 0
        channel.onSessionEvent = { event in
            events.append(event)
        }
        channel.onTransportFailure = {
            transportFailures += 1
        }
        channel.onFinished = {
            finished += 1
        }
        transport.automaticallyCompletesSends = false
        channel.sendPointerMove(PointerDelta(dx: 1, dy: 0))
        queue.sync {}
        XCTAssertEqual(transport.takeOutbound().count, 1)
        XCTAssertEqual(transport.queuedSendCompletionCount, 1)

        let ping = server.tick(at: 2.0)
        var tampered = Data(ping.ciphertext.joined())
        XCTAssertFalse(tampered.isEmpty)
        tampered[tampered.count - 1] ^= 0x01
        clockLock.lock()
        fakeNow = 6.0
        clockLock.unlock()
        transport.deliverInbound(tampered)
        queue.sync {}
        XCTAssertEqual(events, [.stateChanged(.failed(.integrityFailure))])
        XCTAssertEqual(finished, 0)
        XCTAssertEqual(transportFailures, 0)
        XCTAssertTrue(transport.takeOutbound().isEmpty)

        transport.completeNextSend()
        queue.sync {}
        XCTAssertEqual(transport.queuedSendCompletionCount, 1)
        XCTAssertFalse(transport.takeOutbound().isEmpty)
        Thread.sleep(forTimeInterval: 0.6)
        queue.sync {}
        XCTAssertEqual(finished, 0)
        XCTAssertEqual(transportFailures, 0)

        transport.enableAutomaticSendCompletion()
        for _ in 0..<4 {
            queue.sync {}
        }
        XCTAssertEqual(finished, 1)
        XCTAssertEqual(transportFailures, 0)
        XCTAssertEqual(transport.queuedSendCompletionCount, 0)
    }

    func testStalledTerminalAlertDrainHasBoundedDeadlineAndReleasesTransport() throws {
        let timing = SessionTiming(heartbeatInterval: 1, livenessTimeout: 10)
        let clockLock = NSLock()
        var fakeNow: TimeInterval = 0
        let clock: () -> TimeInterval = {
            clockLock.lock()
            defer { clockLock.unlock() }
            return fakeNow
        }
        let transport = ManualSessionTransport()
        let server = try SecureSession(
            role: .server,
            credential: TestCredentials.primary,
            randomBytes: { count in Data(repeating: 0x72, count: count) },
            heartbeatInterval: timing.heartbeatInterval,
            livenessTimeout: timing.livenessTimeout
        )
        _ = server.start(at: 0)
        let (channel, queue) = try connectManualChannel(
            transport: transport,
            server: server,
            timing: timing,
            clock: clock,
            maximumInFlightSends: 1
        )
        for _ in 0..<3 {
            queue.sync {}
        }
        XCTAssertTrue(transport.takeOutbound().isEmpty)
        var failures: [SessionError] = []
        var transportFailures = 0
        var finished = 0
        channel.onSessionEvent = { event in
            if case .stateChanged(.failed(let error)) = event {
                failures.append(error)
            }
        }
        channel.onTransportFailure = {
            transportFailures += 1
        }
        channel.onFinished = {
            finished += 1
        }
        transport.automaticallyCompletesSends = false
        channel.sendPointerMove(PointerDelta(dx: 1, dy: 0))
        queue.sync {}
        XCTAssertEqual(transport.takeOutbound().count, 1)

        let ping = server.tick(at: 2.0)
        var tampered = Data(ping.ciphertext.joined())
        tampered[tampered.count - 1] ^= 0x01
        clockLock.lock()
        fakeNow = 6.0
        clockLock.unlock()
        transport.deliverInbound(tampered)
        queue.sync {}
        XCTAssertEqual(failures, [.integrityFailure])
        XCTAssertEqual(finished, 0)

        clockLock.lock()
        fakeNow = 7.1
        clockLock.unlock()
        channel.tick(at: 7.1)
        queue.sync {}
        XCTAssertEqual(finished, 1)
        XCTAssertEqual(transportFailures, 0)
        XCTAssertEqual(transport.queuedSendCompletionCount, 0)
        XCTAssertTrue(transport.takeOutbound().isEmpty)
    }

    private func connectManualChannel(
        transport: ManualSessionTransport,
        server: SecureSession,
        timing: SessionTiming,
        clock: @escaping () -> TimeInterval,
        maximumInFlightSends: Int = SessionChannel.defaultMaximumInFlightSends
    ) throws -> (SessionChannel, DispatchQueue) {
        let queue = DispatchQueue(label: "dev.shabby.tests.manual-client")
        let client = try SecureSession(
            role: .client,
            credential: TestCredentials.primary,
            randomBytes: { count in Data(repeating: 0x31, count: count) },
            heartbeatInterval: timing.heartbeatInterval,
            livenessTimeout: timing.livenessTimeout
        )
        let channel = SessionChannel(
            transport: transport,
            session: client,
            queue: queue,
            timing: timing,
            clock: clock,
            maximumInFlightSends: maximumInFlightSends
        )
        let lock = NSLock()
        var connected = false
        channel.onSessionEvent = { event in
            if case .stateChanged(.connected) = event {
                lock.lock()
                connected = true
                lock.unlock()
            }
        }
        channel.start()
        for _ in 0..<200 {
            queue.sync {}
            let outgoing = transport.takeOutbound()
            if outgoing.isEmpty {
                queue.sync {}
                lock.lock()
                let ready = connected
                lock.unlock()
                if ready {
                    return (channel, queue)
                }
                continue
            }
            for chunk in outgoing {
                let output = server.receive(chunk, at: clock())
                for reply in output.ciphertext {
                    transport.deliverInbound(reply)
                }
            }
        }
        throw NSError(domain: "ManualSession", code: 1)
    }

    private func deliverManualEncrypted(
        _ chunks: [Data],
        to server: SecureSession,
        at time: TimeInterval,
        events: inout [SessionEvent]
    ) {
        for chunk in chunks {
            let output = server.receive(chunk, at: time)
            events.append(contentsOf: output.events)
        }
    }

    private func connectedInfo(_ session: SecureSession) -> SessionInfo? {
        if case .connected(let info) = session.state {
            return info
        }
        return nil
    }
}
