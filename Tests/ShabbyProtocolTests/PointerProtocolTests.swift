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

    private func connectedInfo(_ session: SecureSession) -> SessionInfo? {
        if case .connected(let info) = session.state {
            return info
        }
        return nil
    }
}
