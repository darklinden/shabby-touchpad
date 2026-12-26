import ShabbyTouchpadDomain
import XCTest
@testable import ShabbyProtocol

private final class InjectionTestDiscovery: ReceiverDiscovering {
    var onSnapshot: ((DiscoverySnapshot) -> Void)?
    var onFailure: ((DiscoveryFailure) -> Void)?

    func start() {}

    func stop() {}

    func emit(_ candidate: DiscoveredReceiver) {
        var snapshot = DiscoverySnapshot()
        snapshot.candidates = [candidate]
        DispatchQueue.main.async { [weak self] in
            self?.onSnapshot?(snapshot)
        }
    }
}

final class ReceiverInjectionTests: XCTestCase {
    func testAuthenticatedClientMovesReachInjectorOnceInOrderWithoutZeroOrFractionalExtras() throws {
        let injector = RecordingPointerInjector()
        let server = ReceiverServer(
            credentials: try primaryCredentials(),
            serviceName: "Injection Receiver",
            pointerInjector: injector
        )
        let ready = expectation(description: "receiver ready")
        let connected = expectation(description: "receiver injection ready")
        var advertisement: ReceiverAdvertisement?
        var announcedReady = false
        var announcedConnected = false
        server.onStatusChange = { status in
            if !announcedReady, status.phase == .waiting, let value = status.advertisement {
                announcedReady = true
                advertisement = value
                ready.fulfill()
            }
            if !announcedConnected, status.phase == .connected {
                announcedConnected = true
                connected.fulfill()
            }
        }
        server.start()
        wait(for: [ready], timeout: 5)
        let ad = try XCTUnwrap(advertisement)
        let (client, discovery) = makeClient(for: ad)
        defer {
            client.stop()
            server.stop()
        }
        connect(client, discovery: discovery, to: ad)
        wait(for: [connected], timeout: 5)
        XCTAssertTrue(injector.attempts.isEmpty)

        let delivered = expectation(description: "two relative moves delivered")
        delivered.expectedFulfillmentCount = 2
        injector.onInjection = { delivered.fulfill() }
        client.movePointer(by: PointerDelta(dx: 4, dy: 0))
        client.movePointer(by: PointerDelta(dx: -2, dy: 3))
        wait(for: [delivered], timeout: 3)

        XCTAssertEqual(
            injector.moves,
            [PointerPixelDelta(dx: 4, dy: 0), PointerPixelDelta(dx: -2, dy: 3)]
        )
        XCTAssertEqual(injector.attempts, injector.moves)

        client.movePointer(by: .zero)
        client.movePointer(by: PointerDelta(dx: 0.4, dy: 0.4))
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(injector.attempts.count, 2)

        injector.onInjection = nil
    }

    func testPermissionDeniedBlocksInjectionAndRevocationIsVisibleAfterAuthorizedMotion() throws {
        let denied = PointerInjectionAvailability.unavailable(.permissionDenied)
        let injector = RecordingPointerInjector(availability: denied)
        let server = ReceiverServer(
            credentials: try primaryCredentials(),
            serviceName: "Permission Receiver",
            pointerInjector: injector
        )
        let ready = expectation(description: "receiver ready without accessibility")
        let deniedAfterConnect = expectation(description: "denied status is visible after network connect")
        let authorized = expectation(description: "authorized recovery becomes connected")
        let revoked = expectation(description: "revocation becomes visible again")
        var advertisement: ReceiverAdvertisement?
        var announcedReady = false
        var wasConnected = false
        var deniedReported = false
        var revokedReported = false
        server.onStatusChange = { status in
            if !announcedReady, status.phase == .waiting, let value = status.advertisement {
                announcedReady = true
                advertisement = value
                ready.fulfill()
            }
            if status.phase == .connected {
                wasConnected = true
                authorized.fulfill()
            }
            if status.phase == .injectionUnavailable(.permissionDenied),
               status.connectedClient != nil,
               !deniedReported {
                deniedReported = true
                deniedAfterConnect.fulfill()
            }
            if status.phase == .injectionUnavailable(.permissionDenied),
               wasConnected,
               !revokedReported {
                revokedReported = true
                revoked.fulfill()
            }
        }
        server.start()
        wait(for: [ready], timeout: 5)
        XCTAssertEqual(server.status.injectionAvailability, denied)
        XCTAssertEqual(server.status.phase, .waiting)
        let ad = try XCTUnwrap(advertisement)
        let (client, discovery) = makeClient(for: ad)
        defer {
            client.stop()
            server.stop()
        }
        connect(client, discovery: discovery, to: ad)
        wait(for: [deniedAfterConnect], timeout: 5)
        XCTAssertNotEqual(server.status.phase, .connected)
        XCTAssertEqual(server.status.connectedClient?.keyID, TestCredentials.primaryID)

        client.movePointer(by: PointerDelta(dx: 5, dy: 5))
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertTrue(injector.attempts.isEmpty)

        injector.setAvailability(.available)
        wait(for: [authorized], timeout: 3)
        XCTAssertEqual(server.status.phase, .connected)
        let delivered = expectation(description: "motion delivered after authorization")
        injector.onInjection = { delivered.fulfill() }
        client.movePointer(by: PointerDelta(dx: 3, dy: 4))
        wait(for: [delivered], timeout: 3)
        XCTAssertEqual(injector.moves, [PointerPixelDelta(dx: 3, dy: 4)])
        injector.onInjection = nil

        injector.setAvailability(denied)
        wait(for: [revoked], timeout: 3)
        XCTAssertEqual(server.status.phase, .injectionUnavailable(.permissionDenied))
        client.movePointer(by: PointerDelta(dx: -8, dy: 2))
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(injector.attempts, [PointerPixelDelta(dx: 3, dy: 4)])
        XCTAssertEqual(injector.moves, [PointerPixelDelta(dx: 3, dy: 4)])
    }

    func testInjectionFailureIsVisibleAndStopsFurtherInjectionAttempts() throws {
        let injector = RecordingPointerInjector(injectionFailure: .systemRejected)
        let server = ReceiverServer(
            credentials: try primaryCredentials(),
            serviceName: "Rejected Injection Receiver",
            pointerInjector: injector
        )
        let ready = expectation(description: "receiver ready")
        let connected = expectation(description: "network session connected")
        let failed = expectation(description: "injection failure visible")
        var advertisement: ReceiverAdvertisement?
        var announcedReady = false
        var announcedConnected = false
        var announcedFailure = false
        server.onStatusChange = { status in
            if !announcedReady, status.phase == .waiting, let value = status.advertisement {
                announcedReady = true
                advertisement = value
                ready.fulfill()
            }
            if !announcedConnected, status.phase == .connected {
                announcedConnected = true
                connected.fulfill()
            }
            if !announcedFailure, status.phase == .injectionUnavailable(.systemRejected) {
                announcedFailure = true
                failed.fulfill()
            }
        }
        server.start()
        wait(for: [ready], timeout: 5)
        let ad = try XCTUnwrap(advertisement)
        let (client, discovery) = makeClient(for: ad)
        defer {
            client.stop()
            server.stop()
        }
        connect(client, discovery: discovery, to: ad)
        wait(for: [connected], timeout: 5)
        let attempted = expectation(description: "first move attempts injection")
        injector.onInjection = { attempted.fulfill() }

        client.movePointer(by: PointerDelta(dx: 7, dy: -2))
        wait(for: [attempted, failed], timeout: 3)
        XCTAssertEqual(server.status.phase, .injectionUnavailable(.systemRejected))
        XCTAssertEqual(server.status.injectionAvailability, .unavailable(.systemRejected))

        client.movePointer(by: PointerDelta(dx: 9, dy: 9))
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(injector.attempts, [PointerPixelDelta(dx: 7, dy: -2)])
        XCTAssertTrue(injector.moves.isEmpty)
        injector.onInjection = nil
    }

    private func primaryCredentials() throws -> CredentialSet {
        try CredentialSet(entries: [TestCredentials.primary], activeKeyID: TestCredentials.primaryID)
    }

    private func makeClient(for advertisement: ReceiverAdvertisement) -> (TouchpadClient, InjectionTestDiscovery) {
        let credentials: CredentialSet
        do {
            credentials = try primaryCredentials()
        } catch {
            fatalError("invalid fixed test credentials")
        }
        let discovery = InjectionTestDiscovery()
        return (TouchpadClient(credentials: credentials, discovery: discovery), discovery)
    }

    private func connect(
        _ client: TouchpadClient,
        discovery: InjectionTestDiscovery,
        to advertisement: ReceiverAdvertisement
    ) {
        let searching = expectation(description: "client searching")
        let connected = expectation(description: "client connected")
        var sawSearching = false
        var sawConnected = false
        client.onStateChange = { state in
            if state == .searching, !sawSearching {
                sawSearching = true
                searching.fulfill()
            }
            if case .connected = state, !sawConnected {
                sawConnected = true
                connected.fulfill()
            }
        }
        client.start()
        wait(for: [searching], timeout: 2)
        discovery.emit(
            DiscoveredReceiver(
                name: advertisement.serviceName,
                hostName: "127.0.0.1",
                port: advertisement.port,
                protocolVersion: advertisement.protocolVersion,
                keyID: advertisement.keyID
            )
        )
        wait(for: [connected], timeout: 5)
    }
}
