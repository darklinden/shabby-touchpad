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

    private func connectedInfo(_ session: SecureSession) -> SessionInfo? {
        if case .connected(let info) = session.state {
            return info
        }
        return nil
    }
}
