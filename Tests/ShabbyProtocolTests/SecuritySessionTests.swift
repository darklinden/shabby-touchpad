import ShabbyTouchpadDomain
import XCTest
@testable import ShabbyProtocol

final class SecuritySessionTests: XCTestCase {
    func testCorrectCredentialsCompleteMutualAuthenticationAndHeartbeatExchange() throws {
        let harness = try SessionHarness()

        harness.start()
        harness.settle(at: 0.05)

        guard case .connected(let clientInfo) = harness.client.state else {
            return XCTFail("Expected client to connect, got \(harness.client.state)")
        }
        guard case .connected(let serverInfo) = harness.server.state else {
            return XCTFail("Expected server to connect, got \(harness.server.state)")
        }
        XCTAssertEqual(clientInfo.keyID, TestCredentials.primaryID)
        XCTAssertEqual(serverInfo.keyID, TestCredentials.primaryID)
        XCTAssertEqual(clientInfo.protocolVersion, 1)
        XCTAssertEqual(serverInfo.protocolVersion, 1)
        XCTAssertEqual(clientInfo.tlsVersion, "TLSv1.3")
        XCTAssertEqual(serverInfo.tlsVersion, "TLSv1.3")
        XCTAssertEqual(clientInfo.cipherSuite, "TLS_AES_256_GCM_SHA384")
        XCTAssertEqual(serverInfo.cipherSuite, "TLS_AES_256_GCM_SHA384")
        XCTAssertEqual(clientInfo.serverNonce, TestCredentials.fixedServerNonce)
        XCTAssertTrue(harness.clientToServer.isEmpty)
        XCTAssertTrue(harness.serverToClient.isEmpty)
        XCTAssertTrue(harness.events.contains { direction, event in
            direction == .clientToServer && event == .heartbeatAcknowledged(0)
        })
    }

    func testMismatchedSharedKeyIsRejectedBeforeEitherSideConnects() throws {
        let harness = try SessionHarness(
            clientCredential: TestCredentials.mismatched,
            serverCredential: TestCredentials.primary
        )

        harness.start()
        harness.settle(at: 0.05)

        XCTAssertEqual(harness.client.state, .failed(.authenticationFailed))
        XCTAssertEqual(harness.server.state, .failed(.authenticationFailed))
        XCTAssertFalse(harness.client.isConnected)
        XCTAssertFalse(harness.server.isConnected)
        XCTAssertFalse(harness.client.canSendApplicationData)
        XCTAssertFalse(harness.server.canSendApplicationData)
        XCTAssertFalse(harness.events.contains { _, event in
            if case .heartbeatSent = event { return true }
            if case .heartbeatReceived = event { return true }
            if case .heartbeatAcknowledged = event { return true }
            return false
        })
    }

    func testUnauthenticatedApplicationDataCannotConnectEitherSide() throws {
        let harness = try SessionHarness()
        harness.start()

        let plainApplicationRecord = Data([0x17, 0x03, 0x03, 0x00, 0x10]) + Data(repeating: 0x41, count: 16)
        let serverOutput = harness.server.receive(plainApplicationRecord, at: 0.01)

        XCTAssertEqual(harness.server.state, .failed(.unauthenticatedApplicationData))
        XCTAssertFalse(harness.server.isConnected)
        XCTAssertFalse(harness.server.canSendApplicationData)
        XCTAssertFalse(serverOutput.events.contains { event in
            if case .stateChanged(.connected) = event { return true }
            return false
        })

        let retry = harness.server.receive(Data(repeating: 0x16, count: 32), at: 0.02)
        XCTAssertTrue(retry.events.isEmpty)
        XCTAssertEqual(harness.server.state, .failed(.unauthenticatedApplicationData))
        XCTAssertFalse(harness.client.isConnected)

        let fragmented = try SessionHarness()
        fragmented.start()
        let firstFragment = fragmented.server.receive(Data([0x17, 0x03]), at: 0.01)
        XCTAssertTrue(firstFragment.events.isEmpty)
        XCTAssertFalse(fragmented.server.isConnected)
        let rest = Data([0x03, 0x00, 0x10]) + Data(repeating: 0x41, count: 16)
        _ = fragmented.server.receive(rest, at: 0.02)
        XCTAssertEqual(fragmented.server.state, .failed(.unauthenticatedApplicationData))
        XCTAssertFalse(fragmented.server.canSendApplicationData)

        let prefixed = try SessionHarness()
        prefixed.start()
        _ = prefixed.server.receive(Data([0x16]), at: 0.01)
        let prefixedRest = Data([0x17, 0x03, 0x03, 0x00, 0x10]) + Data(repeating: 0x41, count: 16)
        _ = prefixed.server.receive(prefixedRest, at: 0.02)
        XCTAssertFalse(prefixed.server.isConnected)
        XCTAssertFalse(prefixed.server.canSendApplicationData)
        guard case .failed = prefixed.server.state else {
            return XCTFail("malformed prefixed record was not rejected: \(prefixed.server.state)")
        }
    }

    func testTamperedAuthenticatedRecordIsRejectedWithoutHeartbeatEffect() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        XCTAssertTrue(harness.server.isConnected)

        let sent = harness.client.tick(at: 1.1)
        XCTAssertTrue(sent.events.contains(.heartbeatSent(1)))
        var record = Data(sent.ciphertext.joined())
        XCTAssertGreaterThan(record.count, 16)
        record[record.count - 1] ^= 0x01

        let received = harness.server.receive(record, at: 1.11)

        XCTAssertEqual(harness.server.state, .failed(.integrityFailure))
        XCTAssertFalse(harness.server.isConnected)
        XCTAssertFalse(harness.server.canSendApplicationData)
        XCTAssertFalse(received.events.contains { event in
            if case .heartbeatReceived = event { return true }
            return false
        })
    }

    func testReplayedAuthenticatedRecordIsRejectedWithoutRepeatingHeartbeatEffect() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        XCTAssertTrue(harness.server.isConnected)

        let sent = harness.client.tick(at: 1.1)
        let record = Data(sent.ciphertext.joined())
        XCTAssertFalse(record.isEmpty)

        let firstDelivery = harness.server.receive(record, at: 1.11)
        XCTAssertTrue(firstDelivery.events.contains(.heartbeatReceived(1)))
        XCTAssertTrue(harness.server.isConnected)

        let replay = harness.server.receive(record, at: 1.12)

        XCTAssertEqual(harness.server.state, .failed(.integrityFailure))
        XCTAssertFalse(harness.server.isConnected)
        XCTAssertFalse(replay.events.contains { event in
            if case .heartbeatReceived = event { return true }
            return false
        })
    }

    func testHeartbeatTimeoutEndsTheSessionUsingInjectedClock() throws {
        let harness = try SessionHarness(heartbeatInterval: 1, livenessTimeout: 5)
        harness.start()
        harness.settle(at: 0.05)
        XCTAssertTrue(harness.client.isConnected)
        XCTAssertTrue(harness.server.isConnected)

        harness.settle(at: 1.1)
        XCTAssertTrue(harness.client.isConnected)
        XCTAssertTrue(harness.server.isConnected)

        let timedOut = harness.client.tick(at: 6.2)

        XCTAssertEqual(harness.client.state, .failed(.heartbeatTimeout))
        XCTAssertFalse(harness.client.isConnected)
        XCTAssertFalse(harness.client.canSendApplicationData)
        let sentAfterTimeout = harness.client.tick(at: 6.6)
        XCTAssertTrue(timedOut.events.allSatisfy { event in
            if case .heartbeatSent = event { return false }
            return true
        })
        XCTAssertTrue(sentAfterTimeout.ciphertext.isEmpty)
        XCTAssertTrue(sentAfterTimeout.events.isEmpty)
    }

    func testJitteredHeartbeatScheduleKeepsLiveSessionsConnectedBelowLivenessTimeout() throws {
        let harness = try SessionHarness(heartbeatInterval: 1, livenessTimeout: 3)
        harness.start()
        harness.settle(at: 0)
        XCTAssertTrue(harness.client.isConnected)
        XCTAssertTrue(harness.server.isConnected)

        for time in [1.8, 3.9, 6.0, 8.1] {
            harness.accept(harness.client.tick(at: time), from: .clientToServer)
            harness.accept(harness.server.tick(at: time), from: .serverToClient)
            harness.settle(at: time)
            XCTAssertTrue(harness.client.isConnected, "client disconnected at \(time)")
            XCTAssertTrue(harness.server.isConnected, "server disconnected at \(time)")
        }

        let timedOut = harness.client.tick(at: 11.2)
        XCTAssertEqual(harness.client.state, .failed(.heartbeatTimeout))
        XCTAssertFalse(timedOut.events.contains { event in
            if case .heartbeatSent = event { return true }
            return false
        })
    }

    func testBusinessMotionDoesNotReplaceHeartbeatLivenessOrDelayTimeoutUntilNextMove() throws {
        let harness = try SessionHarness(heartbeatInterval: 1, livenessTimeout: 2)
        harness.start()
        harness.settle(at: 0)
        XCTAssertTrue(harness.server.isConnected)

        let motion = harness.client.sendPointerMove(PointerDelta(dx: 7, dy: -3))
        harness.accept(motion, from: .clientToServer)
        let received = harness.server.receive(harness.clientToServer, at: 1.99)
        XCTAssertEqual(received.events, [.pointerMoved(PointerDelta(dx: 7, dy: -3))])
        XCTAssertTrue(harness.server.isConnected)

        let timedOut = harness.server.tick(at: 2.01)
        XCTAssertEqual(harness.server.state, .failed(.heartbeatTimeout))
        XCTAssertFalse(harness.server.isConnected)
        guard timedOut.events.contains(.stateChanged(.failed(.heartbeatTimeout))) else {
            return XCTFail("expected timeout state event, got \(timedOut.events)")
        }
    }

    func testReorderedOrReplayedScrollAndPointerRecordsNeverReachInputEventsAgain() throws {
        let harness = try SessionHarness()
        harness.start()
        harness.settle(at: 0.05)
        let older = harness.client.sendPointerMove(PointerDelta(dx: 3, dy: 1))
        let newer = harness.client.sendScroll(ScrollDelta(dx: 4, dy: -2))
        XCTAssertFalse(older.ciphertext.isEmpty)
        XCTAssertFalse(newer.ciphertext.isEmpty)

        let reordered = harness.server.receive(Data(newer.ciphertext.joined()), at: 0.1)
        XCTAssertEqual(harness.server.state, .failed(.integrityFailure))
        XCTAssertFalse(reordered.events.contains { event in
            if case .scroll = event { return true }
            return false
        })
        let lateOlder = harness.server.receive(Data(older.ciphertext.joined()), at: 0.11)
        XCTAssertTrue(lateOlder.events.isEmpty)

        let replayHarness = try SessionHarness()
        replayHarness.start()
        replayHarness.settle(at: 0.05)
        let scrollBytes = Data(replayHarness.client.sendScroll(ScrollDelta(dx: 5, dy: -4)).ciphertext.joined())
        let first = replayHarness.server.receive(scrollBytes, at: 0.1)
        XCTAssertEqual(first.events, [.scroll(ScrollDelta(dx: 5, dy: -4))])
        let replay = replayHarness.server.receive(scrollBytes, at: 0.11)
        XCTAssertFalse(replay.events.contains { event in
            if case .scroll = event { return true }
            return false
        })
        XCTAssertEqual(replayHarness.server.state, .failed(.integrityFailure))
    }

    func testInboundMotionOrHeartbeatArrivingAfterLivenessDeadlineCannotInjectOrReviveBeforeNextTick() throws {
        let motionHarness = try SessionHarness(heartbeatInterval: 1, livenessTimeout: 3)
        motionHarness.start()
        motionHarness.settle(at: 0)
        let motion = Data(motionHarness.client.sendPointerMove(PointerDelta(dx: 8, dy: -5)).ciphertext.joined())
        XCTAssertFalse(motion.isEmpty)
        let lateMotion = motionHarness.server.receive(motion, at: 3.1)
        XCTAssertEqual(motionHarness.server.state, .failed(.heartbeatTimeout))
        XCTAssertEqual(lateMotion.events, [.stateChanged(.failed(.heartbeatTimeout))])
        XCTAssertTrue(motionHarness.server.tick(at: 3.2).events.isEmpty)

        let heartbeatHarness = try SessionHarness(heartbeatInterval: 1, livenessTimeout: 3)
        heartbeatHarness.start()
        heartbeatHarness.settle(at: 0)
        let ping = heartbeatHarness.client.tick(at: 2.0)
        XCTAssertTrue(ping.events.contains(.heartbeatSent(1)))
        let latePing = heartbeatHarness.server.receive(Data(ping.ciphertext.joined()), at: 3.1)
        XCTAssertEqual(heartbeatHarness.server.state, .failed(.heartbeatTimeout))
        XCTAssertEqual(latePing.events, [.stateChanged(.failed(.heartbeatTimeout))])
        XCTAssertFalse(heartbeatHarness.server.isConnected)
    }

    func testSessionTimingRejectsSubMinimumHeartbeatOrInsufficientRoundTripWindow() throws {
        for timing in [
            SessionTiming(heartbeatInterval: 0.04, livenessTimeout: 0.2),
            SessionTiming(heartbeatInterval: 1, livenessTimeout: 1.5),
            SessionTiming(heartbeatInterval: 0, livenessTimeout: 5),
            SessionTiming(heartbeatInterval: .nan, livenessTimeout: 5),
            SessionTiming(heartbeatInterval: 1, livenessTimeout: .infinity)
        ] {
            XCTAssertThrowsError(
                try SecureSession(
                    role: .client,
                    credential: TestCredentials.primary,
                    randomBytes: { Data(repeating: 0x31, count: $0) },
                    heartbeatInterval: timing.heartbeatInterval,
                    livenessTimeout: timing.livenessTimeout
                )
            )
        }
        XCTAssertNoThrow(
            try SecureSession(
                role: .client,
                credential: TestCredentials.primary,
                randomBytes: { Data(repeating: 0x31, count: $0) },
                heartbeatInterval: 0.05,
                livenessTimeout: 0.1
            )
        )
    }

    func testForgedPlaintextEndpointIsRejectedAsProtocolMismatch() throws {
        let harness = try SessionHarness()
        harness.start()
        let forged = Data("GET /status HTTP/1.1\r\nHost: receiver\r\n\r\n".utf8)
        _ = harness.server.receive(forged, at: 0.1)
        XCTAssertEqual(
            harness.server.state,
            .failed(.protocolMismatch),
            "server diagnostic: \(harness.server.diagnostic)"
        )
        XCTAssertFalse(harness.server.isConnected)
        XCTAssertFalse(harness.server.canSendApplicationData)

        let clientHarness = try SessionHarness()
        clientHarness.start()
        _ = clientHarness.client.receive(Data(repeating: 0xA5, count: 48), at: 0.1)
        guard case .failed(let clientError) = clientHarness.client.state else {
            return XCTFail("client did not reject forged response: \(clientHarness.client.state)")
        }
        XCTAssertEqual(clientError, .protocolMismatch, "client diagnostic: \(clientHarness.client.diagnostic)")
        XCTAssertFalse(clientHarness.client.isConnected)
        XCTAssertFalse(clientHarness.client.canSendApplicationData)
        XCTAssertFalse(clientHarness.events.contains { entry in
            let event = entry.1
            if case .heartbeatSent = event { return true }
            if case .heartbeatReceived = event { return true }
            return false
        })
    }
}
