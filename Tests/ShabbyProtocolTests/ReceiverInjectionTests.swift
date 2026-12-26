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
        client.leftClick(.single)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertTrue(injector.attempts.isEmpty)
        XCTAssertTrue(injector.attemptedCommandList.isEmpty)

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
        client.leftClick(.double)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(injector.attempts, [PointerPixelDelta(dx: 3, dy: 4)])
        XCTAssertEqual(injector.moves, [PointerPixelDelta(dx: 3, dy: 4)])
        XCTAssertEqual(
            injector.commands,
            [.move(PointerPixelDelta(dx: 3, dy: 4))]
        )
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

    func testAuthenticatedClicksReachInjectorAsPairedButtonsInterleavedWithMoves() throws {
        let injector = RecordingPointerInjector()
        let server = ReceiverServer(
            credentials: try primaryCredentials(),
            serviceName: "Click Injection Receiver",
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
        XCTAssertTrue(injector.commands.isEmpty)

        let delivered = expectation(description: "clicks and moves delivered in order")
        delivered.expectedFulfillmentCount = 7
        injector.onInjection = { delivered.fulfill() }
        client.movePointer(by: PointerDelta(dx: 4, dy: 0))
        client.leftClick(.single)
        client.movePointer(by: PointerDelta(dx: -2, dy: 1))
        client.leftClick(.double)
        client.movePointer(by: PointerDelta(dx: 3, dy: -1))
        wait(for: [delivered], timeout: 3)

        XCTAssertEqual(
            injector.commands,
            [
                .move(PointerPixelDelta(dx: 4, dy: 0)),
                .leftButtonDown(.single),
                .leftButtonUp(.single),
                .move(PointerPixelDelta(dx: -2, dy: 1)),
                .leftButtonDown(.double),
                .leftButtonUp(.double),
                .move(PointerPixelDelta(dx: 3, dy: -1))
            ]
        )
        XCTAssertEqual(injector.attemptedCommandList, injector.commands)
        injector.onInjection = nil
    }

    func testTransientLeftButtonUpFailureRetriesReleaseWithoutRejectingConnection() throws {
        let injector = RecordingPointerInjector()
        let server = ReceiverServer(
            credentials: try primaryCredentials(),
            serviceName: "Retry Release Receiver",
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

        injector.failInjections(after: 1, count: 1, with: .eventCreationFailed)
        let retried = expectation(description: "click retries its release once")
        retried.expectedFulfillmentCount = 3
        injector.onInjection = { retried.fulfill() }
        client.leftClick(.single)
        wait(for: [retried], timeout: 3)

        XCTAssertEqual(
            injector.attemptedCommandList,
            [.leftButtonDown(.single), .leftButtonUp(.single), .leftButtonUp(.single)]
        )
        XCTAssertEqual(
            injector.commands,
            [.leftButtonDown(.single), .leftButtonUp(.single)]
        )
        XCTAssertEqual(server.status.phase, .connected)

        let moved = expectation(description: "motion continues after recovered release")
        injector.onInjection = { moved.fulfill() }
        client.movePointer(by: PointerDelta(dx: 2, dy: 0))
        wait(for: [moved], timeout: 3)
        XCTAssertEqual(
            injector.commands,
            [
                .leftButtonDown(.single),
                .leftButtonUp(.single),
                .move(PointerPixelDelta(dx: 2, dy: 0))
            ]
        )
        injector.onInjection = nil
    }

    func testHeldLeftButtonBlocksInputUntilAvailabilityRecoveryReleasesIt() throws {
        let injector = RecordingPointerInjector()
        let server = ReceiverServer(
            credentials: try primaryCredentials(),
            serviceName: "Held Release Receiver",
            pointerInjector: injector
        )
        let ready = expectation(description: "receiver ready")
        let connected = expectation(description: "receiver injection ready")
        let failedRelease = expectation(description: "failed release is visible")
        let deniedAfterFailure = expectation(description: "availability loss is visible")
        let recovered = expectation(description: "held button released after recovery")
        var advertisement: ReceiverAdvertisement?
        var announcedReady = false
        var announcedConnected = false
        var announcedFailedRelease = false
        var announcedDenied = false
        var announcedRecovered = false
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
            if !announcedFailedRelease,
               status.phase == .injectionUnavailable(.eventCreationFailed),
               status.connectedClient != nil {
                announcedFailedRelease = true
                failedRelease.fulfill()
            }
            if !announcedDenied,
               status.phase == .injectionUnavailable(.permissionDenied) {
                announcedDenied = true
                deniedAfterFailure.fulfill()
            }
            if announcedFailedRelease,
               !announcedRecovered,
               status.phase == .connected {
                announcedRecovered = true
                recovered.fulfill()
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

        injector.failLeftButtonUp(.eventCreationFailed)
        client.leftClick(.single)
        wait(for: [failedRelease], timeout: 3)
        let failedAttempts = injector.attemptedCommandList
        XCTAssertEqual(
            Array(failedAttempts.prefix(3)),
            [.leftButtonDown(.single), .leftButtonUp(.single), .leftButtonUp(.single)]
        )
        XCTAssertTrue(failedAttempts.dropFirst(3).allSatisfy { $0 == .leftButtonUp(.single) })
        XCTAssertEqual(injector.commands, [.leftButtonDown(.single)])

        let blockedReleaseAttempt = expectation(description: "move cannot pass held button")
        blockedReleaseAttempt.assertForOverFulfill = false
        injector.onInjection = { blockedReleaseAttempt.fulfill() }
        client.movePointer(by: PointerDelta(dx: 5, dy: 0))
        wait(for: [blockedReleaseAttempt], timeout: 3)
        injector.onInjection = nil
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertGreaterThanOrEqual(injector.attemptedCommandList.count, 4)
        XCTAssertFalse(injector.attemptedCommandList.contains { command in
            if case .move = command { return true }
            return false
        })
        XCTAssertEqual(injector.commands, [.leftButtonDown(.single)])

        injector.setAvailability(.unavailable(.permissionDenied))
        wait(for: [deniedAfterFailure], timeout: 3)
        let attemptsWhileDenied = injector.attemptedCommandList.count
        client.movePointer(by: PointerDelta(dx: 6, dy: 0))
        client.leftClick(.double)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(injector.attemptedCommandList.count, attemptsWhileDenied)
        XCTAssertEqual(injector.commands, [.leftButtonDown(.single)])

        injector.failLeftButtonUp(nil)
        injector.setAvailability(.available)
        wait(for: [recovered], timeout: 3)
        XCTAssertEqual(
            injector.commands,
            [.leftButtonDown(.single), .leftButtonUp(.single)]
        )

        let movedAfterRecovery = expectation(description: "motion resumes after release")
        injector.onInjection = { movedAfterRecovery.fulfill() }
        client.movePointer(by: PointerDelta(dx: 7, dy: 0))
        wait(for: [movedAfterRecovery], timeout: 3)
        XCTAssertEqual(
            injector.commands,
            [
                .leftButtonDown(.single),
                .leftButtonUp(.single),
                .move(PointerPixelDelta(dx: 7, dy: 0))
            ]
        )
        injector.onInjection = nil
    }

    func testStoppingReceiverAttemptsPendingLeftButtonRelease() throws {
        let injector = RecordingPointerInjector()
        let server = ReceiverServer(
            credentials: try primaryCredentials(),
            serviceName: "Stop Release Receiver",
            pointerInjector: injector
        )
        let ready = expectation(description: "receiver ready")
        let connected = expectation(description: "receiver injection ready")
        let failedRelease = expectation(description: "failed release is visible")
        var advertisement: ReceiverAdvertisement?
        var announcedReady = false
        var announcedConnected = false
        var announcedFailedRelease = false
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
            if !announcedFailedRelease,
               status.phase == .injectionUnavailable(.eventCreationFailed),
               status.connectedClient != nil {
                announcedFailedRelease = true
                failedRelease.fulfill()
            }
        }
        server.start()
        wait(for: [ready], timeout: 5)
        let ad = try XCTUnwrap(advertisement)
        let (client, discovery) = makeClient(for: ad)
        defer { client.stop() }
        connect(client, discovery: discovery, to: ad)
        wait(for: [connected], timeout: 5)

        injector.failLeftButtonUp(.eventCreationFailed)
        client.leftClick(.single)
        wait(for: [failedRelease], timeout: 3)
        XCTAssertEqual(injector.commands, [.leftButtonDown(.single)])

        injector.failLeftButtonUp(nil)
        server.stop()
        XCTAssertEqual(
            injector.commands,
            [.leftButtonDown(.single), .leftButtonUp(.single)]
        )
        XCTAssertEqual(server.status.phase, .stopped)
    }

    func testAuthenticatedRightClickScrollAndPointerCommandsReachInjectorInExactOrder() throws {
        let (server, client, injector) = try connectedHarness(serviceName: "Gesture Injection Receiver")
        defer {
            client.stop()
            server.stop()
        }
        let delivered = expectation(description: "move, scroll, right click, scroll and move delivered")
        delivered.expectedFulfillmentCount = 6
        injector.onInjection = { delivered.fulfill() }

        client.movePointer(by: PointerDelta(dx: 4, dy: 0))
        client.scroll(by: ScrollDelta(dx: -3, dy: 7))
        client.rightClick()
        client.scroll(by: ScrollDelta(dx: 2, dy: -5))
        client.movePointer(by: PointerDelta(dx: -2, dy: 1))
        wait(for: [delivered], timeout: 3)

        XCTAssertEqual(
            injector.commands,
            [
                .move(PointerPixelDelta(dx: 4, dy: 0)),
                .scroll(ScrollPixelDelta(dx: -3, dy: 7)),
                .rightButtonDown,
                .rightButtonUp,
                .scroll(ScrollPixelDelta(dx: 2, dy: -5)),
                .move(PointerPixelDelta(dx: -2, dy: 1))
            ]
        )
        XCTAssertEqual(injector.attemptedCommandList, injector.commands)
        injector.onInjection = nil
    }

    func testTransientRightButtonUpFailureRetriesReleaseWithoutLeavingRightButtonHeld() throws {
        let (server, client, injector) = try connectedHarness(serviceName: "Right Release Receiver")
        defer {
            client.stop()
            server.stop()
        }
        injector.failInjections(after: 1, count: 1, with: .eventCreationFailed)
        let retried = expectation(description: "right click retries release once")
        retried.expectedFulfillmentCount = 3
        injector.onInjection = { retried.fulfill() }
        client.rightClick()
        wait(for: [retried], timeout: 3)

        XCTAssertEqual(
            injector.attemptedCommandList,
            [.rightButtonDown, .rightButtonUp, .rightButtonUp]
        )
        XCTAssertEqual(injector.commands, [.rightButtonDown, .rightButtonUp])
        XCTAssertEqual(server.status.phase, .connected)

        let scrolled = expectation(description: "scroll still works after recovered right release")
        injector.onInjection = { scrolled.fulfill() }
        client.scroll(by: ScrollDelta(dx: -1, dy: 2))
        wait(for: [scrolled], timeout: 3)
        XCTAssertEqual(
            injector.commands,
            [.rightButtonDown, .rightButtonUp, .scroll(ScrollPixelDelta(dx: -1, dy: 2))]
        )
        injector.onInjection = nil
    }

    func testNaturalScrollDirectionIsReversedOnlyOnceBeforeReachingInjector() throws {
        func semanticScrolls(naturalScrolling: Bool) throws -> [ScrollDelta] {
            let configuration = try GestureConfiguration(
                pointer: PointerConfiguration(
                    sensitivity: 1,
                    baseGain: 1,
                    accelerationStrength: 0,
                    accelerationStartSpeed: 100,
                    accelerationFullSpeed: 1_000
                ),
                scroll: ScrollConfiguration(
                    gain: 1,
                    inertiaDecayRate: 5,
                    minimumInertiaSpeed: 80,
                    velocityWindow: 0.1,
                    releaseDelay: 0.08,
                    maximumSpeed: 6_000
                ),
                movementTolerance: 5,
                naturalScrolling: naturalScrolling
            )
            let engine = GestureEngine(configuration: configuration)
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
                TouchSample(identifier: first, phase: .moved, location: TouchPoint(x: 110, y: 104), timestamp: 1.04)
            )
            effects += engine.handle(
                TouchSample(identifier: second, phase: .moved, location: TouchPoint(x: 190, y: 124), timestamp: 1.04)
            )
            return effects.compactMap { effect in
                guard case .scroll(let delta) = effect else { return nil }
                return delta
            }
        }
        let natural = try semanticScrolls(naturalScrolling: true)
        let reversed = try semanticScrolls(naturalScrolling: false)
        XCTAssertEqual(natural, [ScrollDelta(dx: 5, dy: 2), ScrollDelta(dx: 5, dy: 2)])
        XCTAssertEqual(reversed, natural.map { ScrollDelta(dx: -$0.dx, dy: -$0.dy) })

        let (server, client, injector) = try connectedHarness(serviceName: "Natural Direction Receiver")
        defer {
            client.stop()
            server.stop()
        }
        let delivered = expectation(description: "all semantic scrolls delivered without another flip")
        delivered.expectedFulfillmentCount = natural.count + reversed.count
        injector.onInjection = { delivered.fulfill() }
        for delta in natural + reversed {
            client.scroll(by: delta)
        }
        wait(for: [delivered], timeout: 3)

        XCTAssertEqual(
            injector.commands,
            [
                .scroll(ScrollPixelDelta(dx: 5, dy: 2)),
                .scroll(ScrollPixelDelta(dx: 5, dy: 2)),
                .scroll(ScrollPixelDelta(dx: -5, dy: -2)),
                .scroll(ScrollPixelDelta(dx: -5, dy: -2))
            ]
        )
        injector.onInjection = nil
    }

    func testAuthenticatedDragKeepsLeftButtonHeldAcrossRelativeMovesAndReleasesExactlyOnce() throws {
        let (server, client, injector) = try connectedHarness(serviceName: "Drag Injection Receiver")
        defer {
            client.stop()
            server.stop()
        }
        let heldAndMoving = expectation(description: "drag button and first relative moves injected")
        heldAndMoving.expectedFulfillmentCount = 3
        injector.onInjection = { heldAndMoving.fulfill() }

        client.beginDrag()
        client.movePointer(by: PointerDelta(dx: 4, dy: -3))
        client.movePointer(by: PointerDelta(dx: -2, dy: 5))
        wait(for: [heldAndMoving], timeout: 3)
        injector.onInjection = nil

        let heldCommands: [RecordedPointerInjection] = [
            .leftButtonDown(.single),
            .move(PointerPixelDelta(dx: 4, dy: -3)),
            .move(PointerPixelDelta(dx: -2, dy: 5))
        ]
        XCTAssertEqual(injector.commands, heldCommands)
        Thread.sleep(forTimeInterval: 0.35)
        XCTAssertEqual(injector.commands, heldCommands)
        XCTAssertEqual(server.status.phase, .connected)

        client.scroll(by: ScrollDelta(dx: 20, dy: 30))
        client.leftClick(.single)
        client.rightClick()
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(injector.attemptedCommandList, heldCommands)

        let movedAndReleased = expectation(description: "last relative move and single release injected")
        movedAndReleased.expectedFulfillmentCount = 2
        injector.onInjection = { movedAndReleased.fulfill() }
        client.movePointer(by: PointerDelta(dx: 3, dy: 1))
        client.endDrag()
        wait(for: [movedAndReleased], timeout: 3)

        let expectedCommands: [RecordedPointerInjection] = heldCommands + [
            .move(PointerPixelDelta(dx: 3, dy: 1)),
            .leftButtonUp(.single)
        ]
        XCTAssertEqual(injector.commands, expectedCommands)
        XCTAssertEqual(injector.attemptedCommandList, expectedCommands)
        XCTAssertEqual(injector.commands.filter { $0 == .leftButtonUp(.single) }.count, 1)
        Thread.sleep(forTimeInterval: 0.35)
        XCTAssertEqual(injector.commands, expectedCommands)
        injector.onInjection = nil
    }

    func testDragMotionInjectionFailureImmediatelyReleasesHeldLeftButton() throws {
        let injector = RecordingPointerInjector()
        let (server, client, _) = try connectedHarness(
            serviceName: "Drag Injection Failure Receiver",
            injector: injector
        )
        defer {
            client.stop()
            server.stop()
        }
        let pressedAndMoved = expectation(description: "drag press and first move injected")
        pressedAndMoved.expectedFulfillmentCount = 2
        injector.onInjection = { pressedAndMoved.fulfill() }
        client.beginDrag()
        client.movePointer(by: PointerDelta(dx: 4, dy: -2))
        wait(for: [pressedAndMoved], timeout: 3)
        injector.onInjection = nil

        let down: RecordedPointerInjection = .leftButtonDown(.single)
        let firstMove: RecordedPointerInjection = .move(PointerPixelDelta(dx: 4, dy: -2))
        let rejectedMove: RecordedPointerInjection = .move(PointerPixelDelta(dx: 7, dy: 3))
        let up: RecordedPointerInjection = .leftButtonUp(.single)
        let releasedAfterFailure = expectation(description: "failed drag motion releases the held left button")
        injector.onInjection = {
            if injector.attemptedCommandList.contains(up) {
                releasedAfterFailure.fulfill()
            }
        }
        injector.failInjections(after: 0, count: 1, with: .systemRejected)
        client.movePointer(by: PointerDelta(dx: 7, dy: 3))
        wait(for: [releasedAfterFailure], timeout: 3)
        injector.onInjection = nil

        XCTAssertEqual(injector.attemptedCommandList, [down, firstMove, rejectedMove, up])
        XCTAssertEqual(injector.commands, [down, firstMove, up])
        XCTAssertEqual(server.status.phase, .injectionUnavailable(.systemRejected))
        XCTAssertTrue(server.status.connectedClient != nil)

        client.movePointer(by: PointerDelta(dx: 8, dy: 8))
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(injector.attemptedCommandList, [down, firstMove, rejectedMove, up])

        let restored = expectation(description: "ended drag restores availability without another release")
        server.onStatusChange = { status in
            if status.phase == .connected {
                restored.fulfill()
            }
        }
        client.endDrag()
        wait(for: [restored], timeout: 3)
        XCTAssertEqual(injector.attemptedCommandList, [down, firstMove, rejectedMove, up])
        XCTAssertEqual(injector.commands, [down, firstMove, up])

        let nextMove = expectation(description: "ordinary motion resumes after the failed drag ends")
        injector.onInjection = { nextMove.fulfill() }
        client.movePointer(by: PointerDelta(dx: 2, dy: 1))
        wait(for: [nextMove], timeout: 3)
        injector.onInjection = nil
        XCTAssertEqual(
            injector.commands,
            [down, firstMove, up, .move(PointerPixelDelta(dx: 2, dy: 1))]
        )
    }

    func testDragMotionFailureAlsoFailsReleaseAndRetriesUntilSuccessfulOnce() throws {
        let injector = RecordingPointerInjector()
        let (server, client, _) = try connectedHarness(
            serviceName: "Drag Double Failure Receiver",
            injector: injector
        )
        defer {
            client.stop()
            server.stop()
        }
        let pressedAndMoved = expectation(description: "drag press and first move injected")
        pressedAndMoved.expectedFulfillmentCount = 2
        injector.onInjection = { pressedAndMoved.fulfill() }
        client.beginDrag()
        client.movePointer(by: PointerDelta(dx: 3, dy: -1))
        wait(for: [pressedAndMoved], timeout: 3)
        injector.onInjection = nil

        let down: RecordedPointerInjection = .leftButtonDown(.single)
        let firstMove: RecordedPointerInjection = .move(PointerPixelDelta(dx: 3, dy: -1))
        let rejectedMove: RecordedPointerInjection = .move(PointerPixelDelta(dx: 5, dy: 2))
        let up: RecordedPointerInjection = .leftButtonUp(.single)
        injector.failInjections(after: 0, count: 3, with: .eventCreationFailed)
        let releaseFailed = expectation(description: "failed motion and failed release become visible")
        injector.onInjection = {
            let attempts = injector.attemptedCommandList
            if attempts.contains(rejectedMove), attempts.contains(up),
               server.status.injectionAvailability == .unavailable(.eventCreationFailed) {
                releaseFailed.fulfill()
            }
        }
        client.movePointer(by: PointerDelta(dx: 5, dy: 2))
        wait(for: [releaseFailed], timeout: 3)
        injector.onInjection = nil
        XCTAssertEqual(injector.commands, [down, firstMove])
        XCTAssertEqual(server.status.phase, .injectionUnavailable(.eventCreationFailed))

        let retriedRelease = expectation(description: "pending release retried to one successful up")
        injector.onInjection = {
            if injector.commands == [down, firstMove, up] {
                retriedRelease.fulfill()
            }
        }
        wait(for: [retriedRelease], timeout: 3)
        injector.onInjection = nil
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(injector.commands, [down, firstMove, up])
        XCTAssertEqual(injector.attemptedCommandList.filter { $0 == up }.count, 3)
        XCTAssertEqual(server.status.phase, .connected)

        client.endDrag()
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(injector.commands, [down, firstMove, up])
        XCTAssertEqual(injector.attemptedCommandList.filter { $0 == up }.count, 3)
    }

    func testTransientDragReleaseFailureRetriesToASingleSuccessfulUpAndRestoresOrdinaryMotion() throws {
        let (server, client, injector) = try connectedHarness(serviceName: "Drag Release Retry Receiver")
        defer {
            client.stop()
            server.stop()
        }
        let pressedAndMoved = expectation(description: "drag button and move injected")
        pressedAndMoved.expectedFulfillmentCount = 2
        injector.onInjection = { pressedAndMoved.fulfill() }
        client.beginDrag()
        client.movePointer(by: PointerDelta(dx: 5, dy: -2))
        wait(for: [pressedAndMoved], timeout: 3)
        injector.onInjection = nil

        injector.failInjections(after: 0, count: 1, with: .systemRejected)
        let releaseAttemptedAndRetried = expectation(description: "failed release and immediate retry delivered")
        releaseAttemptedAndRetried.expectedFulfillmentCount = 2
        injector.onInjection = { releaseAttemptedAndRetried.fulfill() }
        client.endDrag()
        wait(for: [releaseAttemptedAndRetried], timeout: 3)

        let down: RecordedPointerInjection = .leftButtonDown(.single)
        let up: RecordedPointerInjection = .leftButtonUp(.single)
        let move: RecordedPointerInjection = .move(PointerPixelDelta(dx: 5, dy: -2))
        XCTAssertEqual(injector.attemptedCommandList, [down, move, up, up])
        XCTAssertEqual(injector.commands, [down, move, up])
        XCTAssertEqual(server.status.phase, .connected)

        let ordinaryMove = expectation(description: "ordinary movement resumes after drag release")
        injector.onInjection = { ordinaryMove.fulfill() }
        client.movePointer(by: PointerDelta(dx: 2, dy: 0))
        wait(for: [ordinaryMove], timeout: 3)
        XCTAssertEqual(injector.commands, [down, move, up, .move(PointerPixelDelta(dx: 2, dy: 0))])
        XCTAssertEqual(injector.attemptedCommandList, [down, move, up, up, .move(PointerPixelDelta(dx: 2, dy: 0))])
        injector.onInjection = nil
    }

    func testPermissionRevocationDuringDragBlocksMotionAndRecoveryReleasesTheHeldButton() throws {
        let injector = RecordingPointerInjector()
        let (server, client, _) = try connectedHarness(
            serviceName: "Drag Revocation Receiver",
            injector: injector
        )
        defer {
            client.stop()
            server.stop()
        }
        let pressedAndMoved = expectation(description: "drag button and move injected")
        pressedAndMoved.expectedFulfillmentCount = 2
        injector.onInjection = { pressedAndMoved.fulfill() }
        client.beginDrag()
        client.movePointer(by: PointerDelta(dx: 4, dy: 3))
        wait(for: [pressedAndMoved], timeout: 3)
        injector.onInjection = nil

        let denied = expectation(description: "permission revocation visible during drag")
        server.onStatusChange = { status in
            if status.phase == .injectionUnavailable(.permissionDenied) {
                denied.fulfill()
            }
        }
        injector.setAvailability(.unavailable(.permissionDenied))
        wait(for: [denied], timeout: 3)
        let beforeDeniedMotion = injector.attemptedCommandList
        client.movePointer(by: PointerDelta(dx: 9, dy: -9))
        Thread.sleep(forTimeInterval: 0.35)
        XCTAssertEqual(injector.attemptedCommandList, beforeDeniedMotion)

        let recoveredRelease = expectation(description: "recovery releases the button held during drag")
        injector.onInjection = { recoveredRelease.fulfill() }
        injector.setAvailability(.available)
        wait(for: [recoveredRelease], timeout: 3)
        injector.onInjection = nil
        let expected: [RecordedPointerInjection] = [
            .leftButtonDown(.single),
            .move(PointerPixelDelta(dx: 4, dy: 3)),
            .leftButtonUp(.single)
        ]
        XCTAssertEqual(injector.commands, expected)
        XCTAssertEqual(injector.attemptedCommandList, expected)
        client.movePointer(by: PointerDelta(dx: 9, dy: -9))
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(injector.attemptedCommandList, expected)
        client.endDrag()
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(injector.attemptedCommandList, expected)
        let ordinaryMotion = expectation(description: "ordinary movement works after the interrupted drag ends")
        injector.onInjection = { ordinaryMotion.fulfill() }
        client.movePointer(by: PointerDelta(dx: 2, dy: -1))
        wait(for: [ordinaryMotion], timeout: 3)
        XCTAssertEqual(injector.commands, expected + [.move(PointerPixelDelta(dx: 2, dy: -1))])
        XCTAssertEqual(injector.attemptedCommandList, expected + [.move(PointerPixelDelta(dx: 2, dy: -1))])
        XCTAssertEqual(server.status.phase, .connected)
        injector.onInjection = nil
    }

    func testRecoveryReleaseFailureRetriesWhileDragMotionStaysIgnoredUntilEnd() throws {
        let injector = RecordingPointerInjector()
        let (server, client, _) = try connectedHarness(
            serviceName: "Drag Recovery Retry Receiver",
            injector: injector
        )
        defer {
            client.stop()
            server.stop()
        }
        let pressedAndMoved = expectation(description: "drag button and move injected")
        pressedAndMoved.expectedFulfillmentCount = 2
        injector.onInjection = { pressedAndMoved.fulfill() }
        client.beginDrag()
        client.movePointer(by: PointerDelta(dx: 6, dy: -4))
        wait(for: [pressedAndMoved], timeout: 3)
        injector.onInjection = nil

        let denied = expectation(description: "revocation visible before recovery")
        server.onStatusChange = { status in
            if status.phase == .injectionUnavailable(.permissionDenied) {
                denied.fulfill()
            }
        }
        injector.setAvailability(.unavailable(.permissionDenied))
        wait(for: [denied], timeout: 3)

        injector.failLeftButtonUp(.systemRejected)
        injector.setAvailability(.available)
        var failedReleaseAttempts = 0
        let deadline = Date().addingTimeInterval(3)
        while failedReleaseAttempts < 2, Date() < deadline {
            failedReleaseAttempts = injector.attemptedCommandList.filter { $0 == .leftButtonUp(.single) }.count
            if failedReleaseAttempts < 2 {
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        XCTAssertGreaterThanOrEqual(failedReleaseAttempts, 2)
        XCTAssertEqual(server.status.phase, .injectionUnavailable(.systemRejected))
        let pressedMove: [RecordedPointerInjection] = [
            .leftButtonDown(.single),
            .move(PointerPixelDelta(dx: 6, dy: -4))
        ]
        XCTAssertEqual(injector.commands, pressedMove)

        let recoveredRelease = expectation(description: "polling retries until the interrupted drag is released")
        injector.onInjection = {
            if injector.commands.contains(.leftButtonUp(.single)) {
                recoveredRelease.fulfill()
            }
        }
        injector.failLeftButtonUp(nil)
        wait(for: [recoveredRelease], timeout: 3)
        injector.onInjection = nil
        let expected = pressedMove + [.leftButtonUp(.single)]
        XCTAssertEqual(injector.commands, expected)
        let releaseAttemptsAfterSuccess = injector.attemptedCommandList.filter { $0 == .leftButtonUp(.single) }.count
        XCTAssertGreaterThan(releaseAttemptsAfterSuccess, failedReleaseAttempts)

        client.movePointer(by: PointerDelta(dx: 8, dy: 8))
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(injector.attemptedCommandList.filter { $0 != .leftButtonUp(.single) }, pressedMove)
        client.endDrag()
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(injector.commands, expected)
        XCTAssertEqual(injector.attemptedCommandList.filter { $0 == .leftButtonUp(.single) }.count, releaseAttemptsAfterSuccess)

        let ordinaryMotion = expectation(description: "ordinary movement resumes after the interrupted drag ends")
        injector.onInjection = { ordinaryMotion.fulfill() }
        client.movePointer(by: PointerDelta(dx: 2, dy: -3))
        wait(for: [ordinaryMotion], timeout: 3)
        XCTAssertEqual(injector.commands, expected + [.move(PointerPixelDelta(dx: 2, dy: -3))])
        XCTAssertEqual(server.status.phase, .connected)
        injector.onInjection = nil
    }

    func testDragEndArrivingBeforeInterruptedReleaseSucceedsStillUnblocksLaterOrdinaryInput() throws {
        let injector = RecordingPointerInjector()
        let (server, client, _) = try connectedHarness(
            serviceName: "Drag End During Recovery Receiver",
            injector: injector
        )
        defer {
            client.stop()
            server.stop()
        }
        let pressed = expectation(description: "drag button pressed")
        injector.onInjection = { pressed.fulfill() }
        client.beginDrag()
        wait(for: [pressed], timeout: 3)
        injector.onInjection = nil

        let denied = expectation(description: "revocation visible before recovery")
        server.onStatusChange = { status in
            if status.phase == .injectionUnavailable(.permissionDenied) {
                denied.fulfill()
            }
        }
        injector.setAvailability(.unavailable(.permissionDenied))
        wait(for: [denied], timeout: 3)

        injector.failLeftButtonUp(.systemRejected)
        injector.setAvailability(.available)
        var attemptsBeforeEnd = 0
        let recoveryDeadline = Date().addingTimeInterval(3)
        while attemptsBeforeEnd < 1, Date() < recoveryDeadline {
            attemptsBeforeEnd = injector.attemptedCommandList.filter { $0 == .leftButtonUp(.single) }.count
            if attemptsBeforeEnd < 1 {
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        XCTAssertGreaterThanOrEqual(attemptsBeforeEnd, 1)

        client.endDrag()
        var attemptsAfterEnd = attemptsBeforeEnd
        let endDeadline = Date().addingTimeInterval(3)
        while attemptsAfterEnd < attemptsBeforeEnd + 2, Date() < endDeadline {
            attemptsAfterEnd = injector.attemptedCommandList.filter { $0 == .leftButtonUp(.single) }.count
            if attemptsAfterEnd < attemptsBeforeEnd + 2 {
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        XCTAssertGreaterThanOrEqual(attemptsAfterEnd, attemptsBeforeEnd + 2)
        XCTAssertEqual(injector.commands, [.leftButtonDown(.single)])

        let released = expectation(description: "polling finally confirms the pending release")
        injector.onInjection = {
            if injector.commands.contains(.leftButtonUp(.single)) {
                released.fulfill()
            }
        }
        injector.failLeftButtonUp(nil)
        wait(for: [released], timeout: 3)
        injector.onInjection = nil
        XCTAssertEqual(injector.commands, [.leftButtonDown(.single), .leftButtonUp(.single)])

        let ordinaryMotion = expectation(description: "ordinary movement works after late physical release")
        injector.onInjection = { ordinaryMotion.fulfill() }
        client.movePointer(by: PointerDelta(dx: 3, dy: -2))
        wait(for: [ordinaryMotion], timeout: 3)
        XCTAssertEqual(
            injector.commands,
            [.leftButtonDown(.single), .leftButtonUp(.single), .move(PointerPixelDelta(dx: 3, dy: -2))]
        )
        XCTAssertEqual(server.status.phase, .connected)
        injector.onInjection = nil
    }

    func testActiveDragHeartbeatTimeoutReleasesLeftButtonOnceAndDropsLateMotion() throws {
        let timing = SessionTiming(heartbeatInterval: 1, livenessTimeout: 3)
        let clockLock = NSLock()
        var fakeNow: TimeInterval = 0
        let clock: () -> TimeInterval = {
            clockLock.lock()
            defer { clockLock.unlock() }
            return fakeNow
        }
        let injector = RecordingPointerInjector()
        let server = ReceiverServer(
            credentials: try primaryCredentials(),
            serviceName: "Heartbeat Release Receiver",
            pointerInjector: injector,
            sessionTiming: timing,
            clock: clock
        )
        let ready = expectation(description: "receiver ready for manual transport")
        var announcedReady = false
        server.onStatusChange = { status in
            if !announcedReady, status.phase == .waiting, status.advertisement != nil {
                announcedReady = true
                ready.fulfill()
            }
        }
        server.start()
        wait(for: [ready], timeout: 5)

        let clientTransport = ManualSessionTransport()
        let serverTransport = ManualSessionTransport()
        let clientQueue = DispatchQueue(label: "dev.shabby.tests.heartbeat-release-client")
        let clientSession = try SecureSession(
            role: .client,
            credential: TestCredentials.primary,
            heartbeatInterval: timing.heartbeatInterval,
            livenessTimeout: timing.livenessTimeout
        )
        let channel = SessionChannel(
            transport: clientTransport,
            session: clientSession,
            queue: clientQueue,
            timing: timing,
            clock: clock
        )
        defer {
            channel.cancel()
            clientQueue.sync {}
            server.stop()
        }
        server.acceptTransport(serverTransport)
        channel.start()

        func pumpClientBytesToReceiver() {
            clientQueue.sync {}
            for chunk in clientTransport.takeOutbound() {
                serverTransport.deliverInbound(chunk)
            }
        }

        func waitUntil(_ condition: () -> Bool) -> Bool {
            for _ in 0..<1_000 {
                if condition() {
                    return true
                }
                Thread.sleep(forTimeInterval: 0.002)
            }
            return condition()
        }

        func exchangeHeartbeats() {
            for _ in 0..<20 {
                for chunk in serverTransport.takeOutbound() {
                    clientTransport.deliverInbound(chunk)
                }
                for chunk in clientTransport.takeOutbound() {
                    serverTransport.deliverInbound(chunk)
                }
                clientQueue.sync {}
                Thread.sleep(forTimeInterval: 0.01)
            }
            clientQueue.sync {}
        }

        var connected = false
        for _ in 0..<1_000 {
            pumpClientBytesToReceiver()
            for chunk in serverTransport.takeOutbound() {
                clientTransport.deliverInbound(chunk)
            }
            clientQueue.sync {}
            if server.status.phase == .connected {
                connected = true
                break
            }
            Thread.sleep(forTimeInterval: 0.002)
        }
        XCTAssertTrue(connected)
        pumpClientBytesToReceiver()

        channel.sendDragStart()
        channel.sendPointerMove(PointerDelta(dx: 4, dy: -3))
        channel.sendPointerMove(PointerDelta(dx: -2, dy: 5))
        pumpClientBytesToReceiver()
        let heldMotion: [RecordedPointerInjection] = [
            .leftButtonDown(.single),
            .move(PointerPixelDelta(dx: 4, dy: -3)),
            .move(PointerPixelDelta(dx: -2, dy: 5))
        ]
        XCTAssertTrue(waitUntil { injector.commands == heldMotion })

        channel.sendPointerMove(PointerDelta(dx: 3, dy: 1))
        clientQueue.sync {}
        let inFlightMotion = Data(clientTransport.takeOutbound().joined())
        XCTAssertFalse(inFlightMotion.isEmpty)
        let liveMotion = heldMotion + [.move(PointerPixelDelta(dx: 3, dy: 1))]

        clockLock.lock()
        fakeNow = 2.2
        clockLock.unlock()
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(server.status.phase, .connected)
        XCTAssertEqual(injector.commands, heldMotion)
        XCTAssertTrue(injector.attemptedCommandList == heldMotion)
        serverTransport.deliverInbound(inFlightMotion)
        XCTAssertTrue(waitUntil { injector.commands == liveMotion })
        exchangeHeartbeats()
        XCTAssertEqual(server.status.phase, .connected)
        XCTAssertEqual(injector.commands, liveMotion)

        clockLock.lock()
        fakeNow = 4.2
        clockLock.unlock()
        Thread.sleep(forTimeInterval: 0.6)
        exchangeHeartbeats()
        XCTAssertEqual(server.status.phase, .connected)
        XCTAssertEqual(injector.commands, liveMotion)
        XCTAssertTrue(injector.attemptedCommandList == liveMotion)

        channel.sendPointerMove(PointerDelta(dx: 9, dy: -9))
        clientQueue.sync {}
        let lateMotion = Data(clientTransport.takeOutbound().joined())
        XCTAssertFalse(lateMotion.isEmpty)

        let released = expectation(description: "held drag button released after liveness timeout")
        injector.onInjection = {
            if injector.commands == liveMotion + [.leftButtonUp(.single)] {
                released.fulfill()
            }
        }
        clockLock.lock()
        fakeNow = 7.5
        clockLock.unlock()
        wait(for: [released], timeout: 2)
        injector.onInjection = nil

        XCTAssertTrue(waitUntil { server.status.phase == .waiting })
        let expected = liveMotion + [.leftButtonUp(.single)]
        XCTAssertEqual(injector.commands, expected)
        XCTAssertEqual(injector.attemptedCommandList, expected)
        XCTAssertEqual(injector.commands.filter { $0 == .leftButtonUp(.single) }.count, 1)
        XCTAssertNil(server.status.connectedClient)

        serverTransport.deliverInbound(lateMotion)
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(injector.commands, expected)
        XCTAssertEqual(injector.attemptedCommandList, expected)
        XCTAssertEqual(server.status.phase, .waiting)
    }

    func testFailedTimeoutDragReleaseIsRetainedAndRetriedUntilSuccessfulOnce() throws {
        let timing = SessionTiming(heartbeatInterval: 1, livenessTimeout: 3)
        let clockLock = NSLock()
        var fakeNow: TimeInterval = 0
        let clock: () -> TimeInterval = {
            clockLock.lock()
            defer { clockLock.unlock() }
            return fakeNow
        }
        let injector = RecordingPointerInjector()
        let server = ReceiverServer(
            credentials: try primaryCredentials(),
            serviceName: "Retry Release Receiver",
            pointerInjector: injector,
            sessionTiming: timing,
            clock: clock
        )
        let ready = expectation(description: "retry receiver ready")
        var announcedReady = false
        server.onStatusChange = { status in
            if !announcedReady, status.phase == .waiting, status.advertisement != nil {
                announcedReady = true
                ready.fulfill()
            }
        }
        server.start()
        wait(for: [ready], timeout: 5)

        let clientTransport = ManualSessionTransport()
        let serverTransport = ManualSessionTransport()
        let clientQueue = DispatchQueue(label: "dev.shabby.tests.retry-release-client")
        let clientSession = try SecureSession(
            role: .client,
            credential: TestCredentials.primary,
            heartbeatInterval: timing.heartbeatInterval,
            livenessTimeout: timing.livenessTimeout
        )
        let channel = SessionChannel(
            transport: clientTransport,
            session: clientSession,
            queue: clientQueue,
            timing: timing,
            clock: clock
        )
        defer {
            channel.cancel()
            clientQueue.sync {}
            server.stop()
        }
        server.acceptTransport(serverTransport)
        channel.start()

        func pumpClientBytesToReceiver() {
            clientQueue.sync {}
            for chunk in clientTransport.takeOutbound() {
                serverTransport.deliverInbound(chunk)
            }
        }

        func waitUntil(_ condition: () -> Bool) -> Bool {
            for _ in 0..<1_000 {
                if condition() {
                    return true
                }
                Thread.sleep(forTimeInterval: 0.002)
            }
            return condition()
        }

        var connected = false
        for _ in 0..<1_000 {
            pumpClientBytesToReceiver()
            for chunk in serverTransport.takeOutbound() {
                clientTransport.deliverInbound(chunk)
            }
            clientQueue.sync {}
            if server.status.phase == .connected {
                connected = true
                break
            }
            Thread.sleep(forTimeInterval: 0.002)
        }
        XCTAssertTrue(connected)
        pumpClientBytesToReceiver()

        channel.sendDragStart()
        channel.sendPointerMove(PointerDelta(dx: 6, dy: -2))
        pumpClientBytesToReceiver()
        let heldMotion: [RecordedPointerInjection] = [
            .leftButtonDown(.single),
            .move(PointerPixelDelta(dx: 6, dy: -2))
        ]
        XCTAssertTrue(waitUntil { injector.commands == heldMotion })
        injector.failInjections(after: 0, count: 1, with: .systemRejected)
        let retriedRelease = expectation(description: "successful release retry observed")
        injector.onInjection = {
            if injector.commands == heldMotion + [.leftButtonUp(.single)] {
                retriedRelease.fulfill()
            }
        }

        clockLock.lock()
        fakeNow = 4.0
        clockLock.unlock()
        wait(for: [retriedRelease], timeout: 2)
        injector.onInjection = nil

        let expected = heldMotion + [.leftButtonUp(.single)]
        XCTAssertTrue(waitUntil {
            server.status.phase == .waiting
                && server.status.injectionAvailability == .available
        })
        XCTAssertEqual(injector.commands, expected)
        XCTAssertEqual(injector.attemptedCommandList, expected + [.leftButtonUp(.single)])
        XCTAssertNil(server.status.connectedClient)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(injector.commands, expected)
        XCTAssertEqual(injector.attemptedCommandList, expected + [.leftButtonUp(.single)])
    }

    private func connectedHarness(
        serviceName: String,
        injector: RecordingPointerInjector = RecordingPointerInjector()
    ) throws -> (ReceiverServer, TouchpadClient, RecordingPointerInjector) {
        let server = ReceiverServer(
            credentials: try primaryCredentials(),
            serviceName: serviceName,
            pointerInjector: injector
        )
        let ready = expectation(description: "\(serviceName) ready")
        let connected = expectation(description: "\(serviceName) injection ready")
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
        connect(client, discovery: discovery, to: ad)
        wait(for: [connected], timeout: 5)
        XCTAssertTrue(injector.commands.isEmpty)
        return (server, client, injector)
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
