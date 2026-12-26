import XCTest
@testable import ShabbyProtocol

private final class FakeReceiverDiscovery: ReceiverDiscovering {
    var onSnapshot: ((DiscoverySnapshot) -> Void)?
    var onFailure: ((DiscoveryFailure) -> Void)?
    private(set) var startCount = 0
    private(set) var stopCount = 0

    func start() {
        startCount += 1
    }

    func stop() {
        stopCount += 1
    }

    func emit(candidates: [DiscoveredReceiver] = [], rejected: [RejectedAdvertisement] = []) {
        var snapshot = DiscoverySnapshot()
        snapshot.candidates = candidates
        snapshot.rejected = rejected
        DispatchQueue.main.async { [weak self] in
            self?.onSnapshot?(snapshot)
        }
    }
}

final class ClientConnectorTests: XCTestCase {
    func testMissingPresetCredentialsNeverStartsDiscoveryOrConnecting() throws {
        let discovery = FakeReceiverDiscovery()
        let credentials = try CredentialSet(entries: [], activeKeyID: nil)
        let client = TouchpadClient(credentials: credentials, discovery: discovery)
        let notConfigured = expectation(description: "client reports not configured")
        client.onStateChange = { state in
            if state == .notConfigured { notConfigured.fulfill() }
        }
        client.start()
        wait(for: [notConfigured], timeout: 2)
        XCTAssertEqual(client.state, .notConfigured)
        XCTAssertEqual(discovery.startCount, 0)
        client.stop()
    }

    func testInvalidPresetCredentialsRemainDistinctFromMissingConfiguration() throws {
        let discovery = FakeReceiverDiscovery()
        let client = TouchpadClient(
            credentials: .empty,
            configurationError: .invalidCredential,
            discovery: discovery
        )
        let invalid = expectation(description: "invalid preset credentials reported")
        client.onStateChange = { state in
            if state == .failed(.configuration(.invalidCredential)) { invalid.fulfill() }
        }
        client.start()
        wait(for: [invalid], timeout: 2)
        XCTAssertEqual(client.state, .failed(.configuration(.invalidCredential)))
        XCTAssertEqual(discovery.startCount, 0)
        client.stop()

        let missingDiscovery = FakeReceiverDiscovery()
        let missingClient = TouchpadClient(
            credentials: .empty,
            configurationError: .missing,
            discovery: missingDiscovery
        )
        let missing = expectation(description: "missing preset credentials reported")
        missingClient.onStateChange = { state in
            if state == .notConfigured { missing.fulfill() }
        }
        missingClient.start()
        wait(for: [missing], timeout: 2)
        XCTAssertEqual(missingClient.state, .notConfigured)
        XCTAssertEqual(missingDiscovery.startCount, 0)
        missingClient.stop()
    }

    func testDNSFailureClassificationMatchesPolicyAndAuthenticationCodes() {
        XCTAssertEqual(BonjourReceiverDiscovery.classifySearchFailure(code: -65570), .permissionDenied)
        XCTAssertEqual(BonjourReceiverDiscovery.classifySearchFailure(code: -65555), .permissionDenied)
        XCTAssertEqual(BonjourReceiverDiscovery.classifySearchFailure(code: -65556), .searchFailed(code: -65556))
        XCTAssertEqual(BonjourReceiverDiscovery.classifySearchFailure(code: -65563), .searchFailed(code: -65563))
    }

    func testAdvertisedUnknownKeyAndMalformedAdvertisementAreReportedSeparately() throws {
        let discovery = FakeReceiverDiscovery()
        let credentials = try CredentialSet(entries: [TestCredentials.primary], activeKeyID: TestCredentials.primaryID)
        let client = TouchpadClient(credentials: credentials, discovery: discovery)
        let searching = expectation(description: "searching")
        let unknownKey = expectation(description: "missing credential")
        client.onStateChange = { state in
            if state == .searching { searching.fulfill() }
            if state == .failed(.credentialMissing(keyID: TestCredentials.otherID.rawValue)) {
                unknownKey.fulfill()
            }
        }
        client.start()
        wait(for: [searching], timeout: 2)
        XCTAssertEqual(discovery.startCount, 1)
        let unknown = DiscoveredReceiver(
            name: "Other Touchpad",
            hostName: "127.0.0.1",
            port: 56_799,
            protocolVersion: 1,
            keyID: TestCredentials.otherID
        )
        discovery.emit(candidates: [unknown])
        wait(for: [unknownKey], timeout: 2)
        XCTAssertFalse(String(describing: client.state).contains(TestCredentials.primaryKeyBase64))
        client.stop()

        let malformedDiscovery = FakeReceiverDiscovery()
        let malformedClient = TouchpadClient(credentials: credentials, discovery: malformedDiscovery)
        let malformedSearch = expectation(description: "searching for compatible metadata")
        let mismatch = expectation(description: "protocol mismatch")
        malformedClient.onStateChange = { state in
            if state == .searching { malformedSearch.fulfill() }
            if state == .failed(.protocolMismatch) { mismatch.fulfill() }
        }
        malformedClient.start()
        wait(for: [malformedSearch], timeout: 2)
        malformedDiscovery.emit(rejected: [RejectedAdvertisement(name: "Broken", reason: "unsupported protocol version 9")])
        wait(for: [mismatch], timeout: 2)
        malformedClient.stop()
    }

    func testRealTCPChannelsAuthenticateThroughConnectorAndRejectWrongSharedKey() throws {
        let serverCredentials = try CredentialSet(entries: [TestCredentials.primary], activeKeyID: TestCredentials.primaryID)
        let server = ReceiverServer(
            credentials: serverCredentials,
            serviceName: "Test Touchpad Receiver",
            pointerInjector: RecordingPointerInjector()
        )
        let ready = expectation(description: "receiver advertises actual port")
        var readyAdvertisement: ReceiverAdvertisement?
        var didFulfillReady = false
        var everConnectedServer = false
        let rejected = expectation(description: "server records failed client authentication")
        server.onStatusChange = { status in
            if status.phase == .waiting, let advertisement = status.advertisement, !didFulfillReady {
                didFulfillReady = true
                readyAdvertisement = advertisement
                ready.fulfill()
            }
            if status.connectedClient != nil {
                everConnectedServer = true
            }
            if status.phase == .waiting, status.lastClientError == .authenticationFailed,
               status.advertisement != nil {
                rejected.fulfill()
            }
        }
        server.start()
        wait(for: [ready], timeout: 5)
        let advertisement = try XCTUnwrap(readyAdvertisement)
        XCTAssertGreaterThan(advertisement.port, 0)
        XCTAssertEqual(advertisement.protocolVersion, 1)
        XCTAssertEqual(advertisement.keyID, TestCredentials.primaryID)
        let candidate = DiscoveredReceiver(
            name: advertisement.serviceName,
            hostName: "127.0.0.1",
            port: advertisement.port,
            protocolVersion: advertisement.protocolVersion,
            keyID: advertisement.keyID
        )

        let wrongCredentials = try CredentialSet(entries: [TestCredentials.mismatched], activeKeyID: TestCredentials.primaryID)
        let wrongDiscovery = FakeReceiverDiscovery()
        let wrongClient = TouchpadClient(credentials: wrongCredentials, discovery: wrongDiscovery)
        let wrongSearching = expectation(description: "wrong-key client searching")
        let wrongFailed = expectation(description: "wrong-key client rejected")
        var wrongConnected = false
        wrongClient.onStateChange = { state in
            if state == .searching { wrongSearching.fulfill() }
            if case .connected = state { wrongConnected = true }
            if case .failed(.authenticationFailed(.authenticationFailed)) = state {
                wrongFailed.fulfill()
            }
        }
        wrongClient.start()
        wait(for: [wrongSearching], timeout: 2)
        wrongDiscovery.emit(candidates: [candidate])
        wait(for: [wrongFailed, rejected], timeout: 8)
        XCTAssertFalse(wrongConnected)
        XCTAssertFalse(everConnectedServer)
        wrongClient.stop()

        let correctDiscovery = FakeReceiverDiscovery()
        let correctClient = TouchpadClient(credentials: serverCredentials, discovery: correctDiscovery)
        let correctSearching = expectation(description: "correct client searching")
        let connected = expectation(description: "correct client connected")
        var connectedInfo: SessionInfo?
        var connectedCandidate: DiscoveredReceiver?
        correctClient.onStateChange = { state in
            if state == .searching { correctSearching.fulfill() }
            if case .connected(let receiver, let info) = state {
                connectedCandidate = receiver
                connectedInfo = info
                connected.fulfill()
            }
        }
        correctClient.start()
        wait(for: [correctSearching], timeout: 2)
        correctDiscovery.emit(candidates: [candidate])
        wait(for: [connected], timeout: 8)
        let info = try XCTUnwrap(connectedInfo)
        XCTAssertEqual(connectedCandidate, candidate)
        XCTAssertEqual(info.keyID, TestCredentials.primaryID)
        XCTAssertEqual(info.protocolVersion, 1)
        XCTAssertEqual(info.tlsVersion, "TLSv1.3")
        XCTAssertEqual(info.cipherSuite, "TLS_AES_256_GCM_SHA384")
        XCTAssertEqual(server.status.phase, .connected)
        XCTAssertEqual(server.status.connectedClient?.keyID, TestCredentials.primaryID)
        XCTAssertTrue(server.status.advertisement?.port == advertisement.port)
        correctClient.stop()
        server.stop()
        XCTAssertEqual(server.status.phase, .stopped)
    }

    func testMultipleRejectedCandidatesAreAllBlockedWithoutAuthenticationLoop() throws {
        let credentials = try CredentialSet(entries: [TestCredentials.primary], activeKeyID: TestCredentials.primaryID)
        let first = ReceiverServer(
            credentials: credentials,
            serviceName: "Wrong Key Receiver A",
            pointerInjector: RecordingPointerInjector()
        )
        let second = ReceiverServer(
            credentials: credentials,
            serviceName: "Wrong Key Receiver B",
            pointerInjector: RecordingPointerInjector()
        )
        defer {
            first.stop()
            second.stop()
        }
        var firstAdvertisement: ReceiverAdvertisement?
        var secondAdvertisement: ReceiverAdvertisement?
        let firstReady = expectation(description: "first receiver ready")
        let secondReady = expectation(description: "second receiver ready")
        let firstRejected = expectation(description: "first receiver rejects wrong key")
        let secondRejected = expectation(description: "second receiver rejects wrong key")
        var firstRejections = 0
        var secondRejections = 0
        first.onStatusChange = { status in
            if status.phase == .waiting, let advertisement = status.advertisement, firstAdvertisement == nil {
                firstAdvertisement = advertisement
                firstReady.fulfill()
            }
            if status.phase == .waiting, status.lastClientError == .authenticationFailed {
                firstRejections += 1
                if firstRejections == 1 { firstRejected.fulfill() }
            }
        }
        second.onStatusChange = { status in
            if status.phase == .waiting, let advertisement = status.advertisement, secondAdvertisement == nil {
                secondAdvertisement = advertisement
                secondReady.fulfill()
            }
            if status.phase == .waiting, status.lastClientError == .authenticationFailed {
                secondRejections += 1
                if secondRejections == 1 { secondRejected.fulfill() }
            }
        }
        first.start()
        wait(for: [firstReady], timeout: 5)
        second.start()
        wait(for: [secondReady], timeout: 5)
        let firstAd = try XCTUnwrap(firstAdvertisement)
        let secondAd = try XCTUnwrap(secondAdvertisement)
        XCTAssertNotEqual(firstAd.port, secondAd.port)
        let candidates = [firstAd, secondAd].map {
            DiscoveredReceiver(
                name: $0.serviceName,
                hostName: "127.0.0.1",
                port: $0.port,
                protocolVersion: $0.protocolVersion,
                keyID: $0.keyID
            )
        }
        let wrongCredentials = try CredentialSet(entries: [TestCredentials.mismatched], activeKeyID: TestCredentials.primaryID)
        let discovery = FakeReceiverDiscovery()
        let client = TouchpadClient(credentials: wrongCredentials, discovery: discovery)
        var everConnected = false
        client.onStateChange = { state in
            if case .connected = state { everConnected = true }
        }
        client.start()
        Thread.sleep(forTimeInterval: 0.1)
        discovery.emit(candidates: candidates)
        wait(for: [firstRejected, secondRejected], timeout: 8)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(firstRejections, 1)
        XCTAssertEqual(secondRejections, 1)
        XCTAssertFalse(everConnected)
        XCTAssertEqual(client.state, .failed(.authenticationFailed(.authenticationFailed)))
        client.stop()
    }

    func testTransportFailureAfterBlockedCandidateSettlesIntoActiveRetryState() throws {
        let credentials = try CredentialSet(entries: [TestCredentials.primary], activeKeyID: TestCredentials.primaryID)
        let server = ReceiverServer(
            credentials: credentials,
            serviceName: "Transport Retry Receiver",
            pointerInjector: RecordingPointerInjector()
        )
        defer { server.stop() }
        var advertisement: ReceiverAdvertisement?
        let ready = expectation(description: "receiver advertises")
        let rejected = expectation(description: "wrong key rejected at receiver")
        server.onStatusChange = { status in
            if status.phase == .waiting, let value = status.advertisement, advertisement == nil {
                advertisement = value
                ready.fulfill()
            }
            if status.phase == .waiting, status.lastClientError == .authenticationFailed {
                rejected.fulfill()
            }
        }
        server.start()
        wait(for: [ready], timeout: 5)
        let ad = try XCTUnwrap(advertisement)
        let reachable = DiscoveredReceiver(
            name: ad.serviceName,
            hostName: "127.0.0.1",
            port: ad.port,
            protocolVersion: ad.protocolVersion,
            keyID: ad.keyID
        )
        let unavailable = DiscoveredReceiver(
            name: "Unavailable Receiver",
            hostName: "127.0.0.1",
            port: 1,
            protocolVersion: 1,
            keyID: TestCredentials.primaryID
        )
        let wrongCredentials = try CredentialSet(entries: [TestCredentials.mismatched], activeKeyID: TestCredentials.primaryID)
        let discovery = FakeReceiverDiscovery()
        let client = TouchpadClient(credentials: wrongCredentials, discovery: discovery)
        let settledSearching = expectation(description: "retry state is searching after transport failure")
        settledSearching.expectedFulfillmentCount = 2
        settledSearching.assertForOverFulfill = false
        var everConnected = false
        client.onStateChange = { state in
            if state == .searching { settledSearching.fulfill() }
            if case .connected = state { everConnected = true }
        }
        client.start()
        discovery.emit(candidates: [reachable, unavailable])
        wait(for: [rejected, settledSearching], timeout: 8)
        XCTAssertFalse(everConnected)
        XCTAssertEqual(client.state, .searching)
        client.stop()
    }
}
