import Foundation
import ShabbyTouchpadDomain
import XCTest
@testable import ShabbyProtocol

private final class LifecycleDiscovery: ReceiverDiscovering {
    private let lock = NSLock()
    private var snapshotObserver: ((DiscoverySnapshot) -> Void)?
    private var failureObserver: ((DiscoveryFailure) -> Void)?
    private var starts = 0
    private var stops = 0

    var onSnapshot: ((DiscoverySnapshot) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return snapshotObserver
        }
        set {
            lock.lock()
            snapshotObserver = newValue
            lock.unlock()
        }
    }

    var onFailure: ((DiscoveryFailure) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return failureObserver
        }
        set {
            lock.lock()
            failureObserver = newValue
            lock.unlock()
        }
    }

    var startCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return starts
    }

    var stopCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return stops
    }

    func start() {
        lock.lock()
        starts += 1
        lock.unlock()
    }

    func stop() {
        lock.lock()
        stops += 1
        lock.unlock()
    }

    func emit(_ candidate: DiscoveredReceiver) {
        emit([candidate])
    }

    func emit(_ candidates: [DiscoveredReceiver]) {
        var snapshot = DiscoverySnapshot()
        snapshot.candidates = candidates
        let observer = onSnapshot
        observer?(snapshot)
    }
}

private final class LifecycleNetworkMonitor: NetworkPathMonitoring {
    private let lock = NSLock()
    private var statusObserver: ((NetworkPathStatus) -> Void)?
    private var starts = 0
    private var stops = 0

    var onStatusChange: ((NetworkPathStatus) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return statusObserver
        }
        set {
            lock.lock()
            statusObserver = newValue
            lock.unlock()
        }
    }

    var startCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return starts
    }

    var stopCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return stops
    }

    func start() {
        lock.lock()
        starts += 1
        lock.unlock()
    }

    func stop() {
        lock.lock()
        stops += 1
        lock.unlock()
    }

    func emit(available: Bool, signature: String) {
        onStatusChange?(NetworkPathStatus(isAvailable: available, signature: signature))
    }
}

final class LifecycleFailSafeTests: XCTestCase {
    private struct Harness {
        let server: ReceiverServer
        let injector: RecordingPointerInjector
        let discovery: LifecycleDiscovery
        let monitor: LifecycleNetworkMonitor
        let client: TouchpadClient
        let session: TouchpadSession
        let advertisement: ReceiverAdvertisement
    }

    private let first = TouchIdentifier(rawValue: 1)
    private let second = TouchIdentifier(rawValue: 2)
    private let third = TouchIdentifier(rawValue: 3)
    private let origins = [
        TouchPoint(x: 300, y: 200),
        TouchPoint(x: 380, y: 200),
        TouchPoint(x: 460, y: 200)
    ]

    private let leftDown: RecordedPointerInjection = .leftButtonDown(.single)
    private let leftUp: RecordedPointerInjection = .leftButtonUp(.single)

    func testRotationDuringDragReleasesOnceResetsGestureAndNeedsFreshTouch() throws {
        let harness = try makeHarness(serviceName: "Rotation Release Receiver")
        defer { tearDown(harness) }

        let startEffects = feedDrag(in: harness.session)
        XCTAssertTrue(startEffects.contains(.dragStarted))
        XCTAssertTrue(waitUntil { commandCount(in: harness.injector) >= 2 })
        let heldCommands = harness.injector.commands
        XCTAssertEqual(heldCommands.first, leftDown)
        XCTAssertTrue(heldCommands.dropFirst().contains { command in
            if case .move = command { return true }
            return false
        })
        XCTAssertFalse(heldCommands.contains(leftUp))

        let rotationEffects = harness.session.handle(.rotation)
        XCTAssertEqual(rotationEffects.filter { $0 == .dragEnded }.count, 1)
        let expectedAfterRotation = heldCommands + [leftUp]
        XCTAssertTrue(waitUntil { harness.injector.commands == expectedAfterRotation })
        let attemptsAfterRelease = harness.injector.attemptedCommandList
        XCTAssertEqual(attemptsAfterRelease, expectedAfterRotation)
        XCTAssertTrue(harness.session.isConnected)

        XCTAssertEqual(harness.session.handle(.rotation), [])
        XCTAssertEqual(
            harness.session.handle([
                sample(.moved, TouchPoint(x: 476.75, y: 200), at: 1.2, identifier: third),
                sample(.ended, TouchPoint(x: 476.75, y: 200), at: 1.22, identifier: third),
                sample(.moved, TouchPoint(x: 481, y: 200), at: 1.24, identifier: first),
                sample(.ended, TouchPoint(x: 481, y: 200), at: 1.26, identifier: first),
                sample(.ended, origins[1], at: 1.28, identifier: second)
            ]),
            []
        )
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(harness.injector.commands, expectedAfterRotation)
        XCTAssertEqual(harness.injector.attemptedCommandList, attemptsAfterRelease)

        let fresh = TouchIdentifier(rawValue: 99)
        let freshEffects = harness.session.handle([
            sample(.began, TouchPoint(x: 600, y: 300), at: 10, identifier: fresh),
            sample(.ended, TouchPoint(x: 600, y: 300), at: 10.04, identifier: fresh)
        ])
        XCTAssertEqual(freshEffects, [.leftClick(.single)])
        let expectedAfterFreshTap = expectedAfterRotation + [leftDown, leftUp]
        XCTAssertTrue(waitUntil { harness.injector.commands == expectedAfterFreshTap })
        XCTAssertEqual(
            harness.injector.commands.filter { $0 == leftUp }.count,
            2
        )
        XCTAssertEqual(
            harness.injector.attemptedCommandList.filter { $0 == leftUp }.count,
            2
        )
    }

    func testOpeningSettingsReleasesDragPausesAllInputAndNeedsFreshTouchAfterClosing() throws {
        let harness = try makeHarness(serviceName: "Settings Release Receiver")
        defer { tearDown(harness) }

        XCTAssertTrue(feedDrag(in: harness.session).contains(.dragStarted))
        XCTAssertTrue(waitUntil { commandCount(in: harness.injector) >= 2 })
        let heldCommands = harness.injector.commands
        XCTAssertEqual(heldCommands.first, leftDown)
        XCTAssertFalse(heldCommands.contains(leftUp))

        XCTAssertEqual(harness.session.handle(.openSettings), [.dragEnded])
        let expectedAfterRelease = heldCommands + [leftUp]
        XCTAssertTrue(waitUntil { harness.injector.commands == expectedAfterRelease })
        let attemptsAfterRelease = harness.injector.attemptedCommandList
        XCTAssertEqual(attemptsAfterRelease, expectedAfterRelease)
        XCTAssertTrue(harness.session.isConnected)
        XCTAssertFalse(harness.session.isInteractive)

        XCTAssertEqual(harness.session.handle(.openSettings), [])
        let fresh = TouchIdentifier(rawValue: 99)
        XCTAssertEqual(
            harness.session.handle([
                sample(.moved, TouchPoint(x: 498, y: 200), at: 1.2, identifier: third),
                sample(.ended, TouchPoint(x: 498, y: 200), at: 1.22, identifier: third),
                sample(.began, TouchPoint(x: 600, y: 300), at: 1.3, identifier: fresh),
                sample(.moved, TouchPoint(x: 630, y: 300), at: 1.36, identifier: fresh),
                sample(.ended, TouchPoint(x: 630, y: 300), at: 1.42, identifier: fresh)
            ]),
            []
        )
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(harness.injector.commands, expectedAfterRelease)
        XCTAssertEqual(harness.injector.attemptedCommandList, attemptsAfterRelease)

        XCTAssertEqual(harness.session.handle(.closeSettings), [])
        XCTAssertTrue(harness.session.isInteractive)
        XCTAssertEqual(
            harness.session.handle([
                sample(.ended, TouchPoint(x: 498, y: 200), at: 1.5, identifier: third),
                sample(.ended, TouchPoint(x: 630, y: 300), at: 1.52, identifier: fresh)
            ]),
            []
        )
        let newTouch = TouchIdentifier(rawValue: 100)
        let reopened = harness.session.handle([
            sample(.began, TouchPoint(x: 600, y: 300), at: 10, identifier: newTouch),
            sample(.ended, TouchPoint(x: 600, y: 300), at: 10.04, identifier: newTouch)
        ])
        XCTAssertEqual(reopened, [.leftClick(.single)])
        let expectedAfterFreshTap = expectedAfterRelease + [leftDown, leftUp]
        XCTAssertTrue(waitUntil { harness.injector.commands == expectedAfterFreshTap })
        XCTAssertEqual(harness.injector.attemptedCommandList, expectedAfterFreshTap)
    }

    func testInterruptionBackgroundAndTerminationForgetGestureAndReconnectCleanly() throws {
        let events: [(String, TouchpadLifecycleEvent)] = [
            ("interruption", .interruption),
            ("background", .background),
            ("termination", .termination)
        ]
        for (label, event) in events {
            try assertSuspendAndReconnect(event, label: label)
        }
    }

    func testNetworkLossStopsSendingReleasesAndRestorationRebrowsesWithoutOldInput() throws {
        let harness = try makeHarness(serviceName: "Network Recovery Receiver")
        defer { tearDown(harness) }

        XCTAssertTrue(feedDrag(in: harness.session).contains(.dragStarted))
        XCTAssertTrue(waitUntil { commandCount(in: harness.injector) >= 2 })
        let heldCommands = harness.injector.commands
        XCTAssertEqual(heldCommands.first, leftDown)
        XCTAssertFalse(heldCommands.contains(leftUp))
        let stopsBeforeLoss = harness.discovery.stopCount
        let startsBeforeLoss = harness.discovery.startCount

        harness.monitor.emit(available: false, signature: "offline")
        let offline = ClientState.failed(.discoveryUnavailable(.networkUnavailable))
        XCTAssertTrue(waitUntil { harness.session.state == offline })
        XCTAssertFalse(harness.session.isConnected)
        XCTAssertFalse(harness.session.isInteractive)
        XCTAssertGreaterThan(harness.discovery.stopCount, stopsBeforeLoss)
        XCTAssertEqual(harness.discovery.startCount, startsBeforeLoss)
        let releasedCommands = heldCommands + [leftUp]
        XCTAssertTrue(waitUntil { harness.injector.commands == releasedCommands })
        XCTAssertTrue(waitUntil {
            harness.server.status.phase == .waiting
                && harness.server.status.lastClientError == .transportClosed
        })
        let attemptsAfterRelease = harness.injector.attemptedCommandList
        XCTAssertEqual(attemptsAfterRelease, releasedCommands)

        XCTAssertTrue(harness.session.handle([sample(.moved, TouchPoint(x: 498, y: 200), at: 1.2, identifier: third)]).isEmpty)
        let fresh = TouchIdentifier(rawValue: 99)
        XCTAssertTrue(harness.session.handle([
            sample(.began, TouchPoint(x: 600, y: 300), at: 2, identifier: fresh),
            sample(.ended, TouchPoint(x: 600, y: 300), at: 2.04, identifier: fresh)
        ]).isEmpty)
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(harness.injector.commands, releasedCommands)
        XCTAssertEqual(harness.injector.attemptedCommandList, attemptsAfterRelease)

        harness.monitor.emit(available: true, signature: "restored")
        XCTAssertTrue(waitUntil {
            harness.session.state == .searching
                && harness.discovery.startCount >= startsBeforeLoss + 1
        })
        XCTAssertFalse(harness.session.isConnected)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(harness.injector.commands, releasedCommands)
        XCTAssertEqual(harness.injector.attemptedCommandList, attemptsAfterRelease)

        harness.discovery.emit(candidate(for: harness.advertisement))
        XCTAssertTrue(waitUntil {
            harness.session.isConnected && harness.server.status.phase == .connected
        })
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(harness.injector.commands, releasedCommands)
        XCTAssertEqual(harness.injector.attemptedCommandList, attemptsAfterRelease)
        XCTAssertTrue(harness.session.handle([
            sample(.moved, TouchPoint(x: 498, y: 200), at: 1.3, identifier: third),
            sample(.ended, TouchPoint(x: 498, y: 200), at: 1.32, identifier: third)
        ]).isEmpty)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(harness.injector.commands, releasedCommands)

        let freshAfterReconnect = TouchIdentifier(rawValue: 101)
        let effects = harness.session.handle([
            sample(.began, TouchPoint(x: 600, y: 300), at: 10, identifier: freshAfterReconnect),
            sample(.ended, TouchPoint(x: 600, y: 300), at: 10.04, identifier: freshAfterReconnect)
        ])
        XCTAssertEqual(effects, [.leftClick(.single)])
        let expectedAfterFreshTap = releasedCommands + [leftDown, leftUp]
        XCTAssertTrue(waitUntil { harness.injector.commands == expectedAfterFreshTap })
        XCTAssertEqual(harness.injector.attemptedCommandList, expectedAfterFreshTap)
    }

    func testAuthenticationFailureStaysLockedAcrossDiscoveryAndNetworkChangesUntilExplicitRetry() throws {
        let injector = RecordingPointerInjector()
        let server = ReceiverServer(
            credentials: try primaryCredentials(),
            serviceName: "Auth Stop Receiver",
            pointerInjector: injector
        )
        let ready = expectation(description: "auth receiver ready")
        let lock = NSLock()
        var advertisement: ReceiverAdvertisement?
        var announcements = 0
        var announced = false
        var authFailures = 0
        server.onStatusChange = { status in
            lock.lock()
            defer { lock.unlock() }
            if !announced, status.phase == .waiting, let value = status.advertisement {
                announced = true
                advertisement = value
                ready.fulfill()
            }
            if status.lastClientError == .authenticationFailed {
                authFailures += 1
            }
            if status.phase == .waiting, status.lastClientError == nil {
                announcements += 1
            }
        }
        server.start()
        wait(for: [ready], timeout: 5)
        defer { server.stop() }
        lock.lock()
        let ad = try XCTUnwrap(advertisement)
        lock.unlock()
        let credentials = try CredentialSet(
            entries: [TestCredentials.mismatched, TestCredentials.other],
            activeKeyID: TestCredentials.otherID
        )
        let discovery = LifecycleDiscovery()
        let monitor = LifecycleNetworkMonitor()
        let client = TouchpadClient(
            credentials: credentials,
            discovery: discovery,
            networkMonitorFactory: { monitor }
        )
        defer { client.stop() }
        client.start()
        XCTAssertTrue(waitUntil { discovery.startCount == 1 })
        discovery.emit(candidate(for: ad))
        let rejected = ClientState.failed(.authenticationFailed(.authenticationFailed))
        XCTAssertTrue(waitUntil { client.state == rejected })
        func counts() -> (announcements: Int, failures: Int) {
            lock.lock()
            defer { lock.unlock() }
            return (announcements, authFailures)
        }
        let countsAfterRejection = counts()
        for _ in 0..<4 {
            discovery.emit(candidate(for: ad))
            Thread.sleep(forTimeInterval: 0.05)
            XCTAssertEqual(client.state, rejected)
        }
        Thread.sleep(forTimeInterval: 0.25)
        XCTAssertEqual(client.state, rejected)
        XCTAssertEqual(discovery.startCount, 1)
        XCTAssertEqual(discovery.stopCount, 0)
        XCTAssertEqual(monitor.startCount, 1)
        XCTAssertEqual(monitor.stopCount, 0)
        XCTAssertEqual(counts().announcements, countsAfterRejection.announcements)
        XCTAssertEqual(counts().failures, countsAfterRejection.failures)
        XCTAssertEqual(countsAfterRejection.failures, 1)
        XCTAssertEqual(server.status.lastClientError, .authenticationFailed)
        XCTAssertTrue(injector.commands.isEmpty)

        monitor.emit(available: true, signature: "wifi")
        Thread.sleep(forTimeInterval: 0.03)
        monitor.emit(available: false, signature: "offline")
        XCTAssertTrue(waitUntil { discovery.stopCount >= 1 })
        XCTAssertEqual(client.state, rejected)
        let countsAfterOffline = counts()
        XCTAssertEqual(countsAfterOffline.failures, 1)

        monitor.emit(available: true, signature: "restored")
        XCTAssertTrue(waitUntil { discovery.startCount >= 2 })
        XCTAssertEqual(client.state, rejected)
        for _ in 0..<4 {
            discovery.emit(candidate(for: ad))
            Thread.sleep(forTimeInterval: 0.04)
            XCTAssertEqual(client.state, rejected)
        }
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(counts().announcements, countsAfterOffline.announcements)
        XCTAssertEqual(counts().failures, 1)
        XCTAssertEqual(server.status.lastClientError, .authenticationFailed)
        XCTAssertTrue(injector.commands.isEmpty)

        let startsBeforeRetry = discovery.startCount
        client.retry()
        XCTAssertTrue(waitUntil { counts().failures == 2 })
        XCTAssertEqual(client.state, rejected)
        for _ in 0..<3 {
            discovery.emit(candidate(for: ad))
            Thread.sleep(forTimeInterval: 0.04)
        }
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(counts().failures, 2)
        XCTAssertEqual(discovery.startCount, startsBeforeRetry)
        XCTAssertEqual(server.status.lastClientError, .authenticationFailed)
        XCTAssertTrue(injector.commands.isEmpty)
    }

    func testAuthenticationFailureDoesNotFallThroughToAnotherPresetCredential() throws {
        let primaryInjector = RecordingPointerInjector()
        let primaryServer = ReceiverServer(
            credentials: try primaryCredentials(),
            serviceName: "Rejected Primary Receiver",
            pointerInjector: primaryInjector
        )
        let otherCredentials = try CredentialSet(
            entries: [TestCredentials.other],
            activeKeyID: TestCredentials.otherID
        )
        let otherInjector = RecordingPointerInjector()
        let otherServer = ReceiverServer(
            credentials: otherCredentials,
            serviceName: "Untried Other Receiver",
            pointerInjector: otherInjector
        )
        let ready = expectation(description: "both receiver advertisements ready")
        ready.expectedFulfillmentCount = 2
        let lock = NSLock()
        var advertisements: [String: ReceiverAdvertisement] = [:]
        let observe: (ReceiverStatus) -> Void = { status in
            guard status.phase == .waiting, let advertisement = status.advertisement else { return }
            lock.lock()
            defer { lock.unlock() }
            if advertisements[advertisement.serviceName] == nil {
                advertisements[advertisement.serviceName] = advertisement
                ready.fulfill()
            }
        }
        primaryServer.onStatusChange = observe
        otherServer.onStatusChange = observe
        primaryServer.start()
        otherServer.start()
        wait(for: [ready], timeout: 5)
        defer {
            primaryServer.stop()
            otherServer.stop()
        }
        lock.lock()
        let primaryAdvertisement = try XCTUnwrap(advertisements["Rejected Primary Receiver"])
        let otherAdvertisement = try XCTUnwrap(advertisements["Untried Other Receiver"])
        lock.unlock()

        let credentials = try CredentialSet(
            entries: [TestCredentials.mismatched, TestCredentials.other],
            activeKeyID: TestCredentials.otherID
        )
        let discovery = LifecycleDiscovery()
        let monitor = LifecycleNetworkMonitor()
        let client = TouchpadClient(
            credentials: credentials,
            discovery: discovery,
            networkMonitorFactory: { monitor }
        )
        defer { client.stop() }
        client.start()
        discovery.emit([
            candidate(for: primaryAdvertisement),
            candidate(for: otherAdvertisement)
        ])
        let rejected = ClientState.failed(.authenticationFailed(.authenticationFailed))
        XCTAssertTrue(waitUntil { client.state == rejected })
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(client.state, rejected)
        XCTAssertEqual(primaryServer.status.lastClientError, .authenticationFailed)
        XCTAssertNil(otherServer.status.connectedClient)
        XCTAssertNil(otherServer.status.lastClientError)
        XCTAssertTrue(otherInjector.commands.isEmpty)
        XCTAssertTrue(primaryInjector.commands.isEmpty)
    }

    func testStoppingWithFailedReleaseRetainsHeldButtonAndRetriesUntilSuccessfulOnce() throws {
        let harness = try makeHarness(serviceName: "Stop Retry Receiver")
        defer { tearDown(harness) }

        XCTAssertTrue(feedDrag(in: harness.session).contains(.dragStarted))
        XCTAssertTrue(waitUntil { commandCount(in: harness.injector) >= 2 })
        let heldCommands = harness.injector.commands
        XCTAssertEqual(heldCommands.first, leftDown)
        XCTAssertFalse(heldCommands.contains(leftUp))

        harness.injector.failLeftButtonUp(.eventCreationFailed)
        XCTAssertFalse(harness.server.stop())
        let failedStatus = harness.server.status
        XCTAssertEqual(failedStatus.phase, .stopped)
        XCTAssertNil(failedStatus.advertisement)
        XCTAssertNil(failedStatus.connectedClient)
        XCTAssertEqual(failedStatus.injectionAvailability, .unavailable(.eventCreationFailed))
        XCTAssertEqual(harness.injector.commands, heldCommands)
        XCTAssertEqual(harness.injector.attemptedCommandList.filter { $0 == leftUp }.count, 1)

        XCTAssertFalse(harness.server.stop())
        XCTAssertEqual(harness.server.status, failedStatus)
        XCTAssertEqual(harness.injector.commands, heldCommands)
        XCTAssertEqual(harness.injector.attemptedCommandList.filter { $0 == leftUp }.count, 2)

        harness.injector.failLeftButtonUp(nil)
        XCTAssertTrue(harness.server.stop())
        let releasedCommands = heldCommands + [leftUp]
        XCTAssertEqual(harness.injector.commands, releasedCommands)
        XCTAssertEqual(harness.injector.attemptedCommandList.filter { $0 == leftUp }.count, 3)
        let recoveredStatus = harness.server.status
        XCTAssertEqual(recoveredStatus.phase, .stopped)
        XCTAssertEqual(recoveredStatus.injectionAvailability, .available)
        XCTAssertNil(recoveredStatus.advertisement)
        XCTAssertNil(recoveredStatus.connectedClient)
        XCTAssertNil(recoveredStatus.lastClientError)

        let attemptsAfterRelease = harness.injector.attemptedCommandList
        XCTAssertTrue(harness.server.stop())
        XCTAssertEqual(harness.injector.commands, releasedCommands)
        XCTAssertEqual(harness.injector.attemptedCommandList, attemptsAfterRelease)
    }

    func testTransientTransportFailureRebrowsesThenRetriesWithoutReplayingOldInput() throws {
        let harness = try makeHarness(
            serviceName: "Transport Recovery Receiver",
            retryDelay: 0.08
        )
        defer { tearDown(harness) }

        XCTAssertTrue(feedDrag(in: harness.session).contains(.dragStarted))
        XCTAssertTrue(waitUntil { commandCount(in: harness.injector) >= 2 })
        let heldCommands = harness.injector.commands
        XCTAssertEqual(heldCommands.first, leftDown)
        XCTAssertFalse(heldCommands.contains(leftUp))
        let startsBeforeFailure = harness.discovery.startCount
        let stopsBeforeFailure = harness.discovery.stopCount

        XCTAssertTrue(harness.server.stop())
        let releasedCommands = heldCommands + [leftUp]
        XCTAssertTrue(waitUntil { harness.injector.commands == releasedCommands })
        let attemptsAfterRelease = harness.injector.attemptedCommandList
        XCTAssertEqual(attemptsAfterRelease, releasedCommands)
        XCTAssertTrue(waitUntil {
            harness.session.state == .searching
                && harness.discovery.startCount > startsBeforeFailure
                && harness.discovery.stopCount > stopsBeforeFailure
        })
        XCTAssertFalse(harness.session.isConnected)
        XCTAssertTrue(harness.session.handle([
            sample(.moved, TouchPoint(x: 498, y: 200), at: 1.2, identifier: third),
            sample(.ended, TouchPoint(x: 498, y: 200), at: 1.22, identifier: third)
        ]).isEmpty)
        XCTAssertEqual(harness.injector.attemptedCommandList, attemptsAfterRelease)

        harness.server.start()
        XCTAssertTrue(waitUntil {
            harness.server.status.phase == .waiting
                && harness.server.status.advertisement != nil
        })
        let refreshed = try XCTUnwrap(harness.server.status.advertisement)
        harness.discovery.emit(candidate(for: refreshed))
        XCTAssertTrue(waitUntil(timeout: 5) {
            harness.session.isConnected && harness.server.status.phase == .connected
        })
        XCTAssertGreaterThanOrEqual(harness.discovery.startCount, startsBeforeFailure + 1)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(harness.injector.commands, releasedCommands)
        XCTAssertEqual(harness.injector.attemptedCommandList, attemptsAfterRelease)
        XCTAssertTrue(harness.session.handle([
            sample(.moved, TouchPoint(x: 499, y: 200), at: 1.3, identifier: third),
            sample(.ended, TouchPoint(x: 499, y: 200), at: 1.32, identifier: third)
        ]).isEmpty)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(harness.injector.commands, releasedCommands)
        XCTAssertEqual(harness.injector.attemptedCommandList, attemptsAfterRelease)

        let fresh = TouchIdentifier(rawValue: 120)
        let effects = harness.session.handle([
            sample(.began, TouchPoint(x: 600, y: 300), at: 10, identifier: fresh),
            sample(.ended, TouchPoint(x: 600, y: 300), at: 10.04, identifier: fresh)
        ])
        XCTAssertEqual(effects, [.leftClick(.single)])
        let expectedAfterFreshTap = releasedCommands + [leftDown, leftUp]
        XCTAssertTrue(waitUntil { harness.injector.commands == expectedAfterFreshTap })
        XCTAssertEqual(harness.injector.attemptedCommandList, expectedAfterFreshTap)
    }

    private func assertSuspendAndReconnect(_ event: TouchpadLifecycleEvent, label: String) throws {
        let harness = try makeHarness(serviceName: "Lifecycle \(label) Receiver")
        defer { tearDown(harness) }

        XCTAssertTrue(feedDrag(in: harness.session).contains(.dragStarted), label)
        XCTAssertTrue(waitUntil { commandCount(in: harness.injector) >= 2 }, label)
        let heldCommands = harness.injector.commands
        XCTAssertEqual(heldCommands.first, leftDown, label)
        XCTAssertFalse(heldCommands.contains(leftUp), label)
        let startsBeforeSuspend = harness.discovery.startCount
        let invalidated = expectation(description: "input invalidated for \(label)")
        let onlyOnce = NSLock()
        var fulfilled = false
        harness.session.onInputInvalidated = {
            onlyOnce.lock()
            defer { onlyOnce.unlock() }
            if !fulfilled {
                fulfilled = true
                invalidated.fulfill()
            }
        }

        XCTAssertEqual(harness.session.handle(event), [], label)
        let releasedCommands = heldCommands + [leftUp]
        XCTAssertTrue(waitUntil { harness.injector.commands == releasedCommands }, label)
        wait(for: [invalidated], timeout: 0.5)
        XCTAssertTrue(waitUntil {
            harness.server.status.phase == .waiting
                && harness.server.status.lastClientError == .transportClosed
        }, label)
        XCTAssertFalse(harness.session.isConnected, label)
        XCTAssertFalse(harness.session.isInteractive, label)
        XCTAssertEqual(harness.session.state, .stopped, label)
        let attemptsAfterRelease = harness.injector.attemptedCommandList
        XCTAssertEqual(attemptsAfterRelease, releasedCommands, label)

        XCTAssertEqual(harness.session.handle(event), [], label)
        let oldFinger = TouchIdentifier(rawValue: 70)
        XCTAssertTrue(harness.session.handle([
            sample(.moved, TouchPoint(x: 498, y: 200), at: 1.2, identifier: third),
            sample(.ended, TouchPoint(x: 498, y: 200), at: 1.22, identifier: third),
            sample(.began, TouchPoint(x: 600, y: 300), at: 1.3, identifier: oldFinger),
            sample(.ended, TouchPoint(x: 600, y: 300), at: 1.34, identifier: oldFinger)
        ]).isEmpty, label)
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(harness.injector.commands, releasedCommands, label)
        XCTAssertEqual(harness.injector.attemptedCommandList, attemptsAfterRelease, label)

        XCTAssertEqual(harness.session.handle(.foreground), [], label)
        XCTAssertTrue(waitUntil {
            harness.session.state == .searching
                && harness.discovery.startCount >= startsBeforeSuspend + 1
        }, label)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(harness.injector.commands, releasedCommands, label)
        XCTAssertEqual(harness.injector.attemptedCommandList, attemptsAfterRelease, label)

        harness.discovery.emit(candidate(for: harness.advertisement))
        XCTAssertTrue(waitUntil {
            harness.session.isConnected && harness.server.status.phase == .connected
        }, label)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(harness.session.handle([
            sample(.moved, TouchPoint(x: 499, y: 200), at: 1.4, identifier: third),
            sample(.ended, TouchPoint(x: 600, y: 300), at: 1.44, identifier: oldFinger)
        ]), [], label)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(harness.injector.commands, releasedCommands, label)
        XCTAssertEqual(harness.injector.attemptedCommandList, attemptsAfterRelease, label)

        let fresh = TouchIdentifier(rawValue: 71)
        XCTAssertEqual(
            harness.session.handle([
                sample(.began, TouchPoint(x: 600, y: 300), at: 10, identifier: fresh),
                sample(.ended, TouchPoint(x: 600, y: 300), at: 10.04, identifier: fresh)
            ]),
            [.leftClick(.single)],
            label
        )
        let expectedAfterFreshTap = releasedCommands + [leftDown, leftUp]
        XCTAssertTrue(waitUntil { harness.injector.commands == expectedAfterFreshTap }, label)
        XCTAssertEqual(harness.injector.attemptedCommandList, expectedAfterFreshTap, label)
    }

    private func makeHarness(
        serviceName: String,
        credentials: CredentialSet? = nil,
        retryDelay: TimeInterval = 2
    ) throws -> Harness {
        let injector = RecordingPointerInjector()
        let server = ReceiverServer(
            credentials: try credentials ?? primaryCredentials(),
            serviceName: serviceName,
            pointerInjector: injector
        )
        let ready = expectation(description: "lifecycle receiver ready")
        let lock = NSLock()
        var advertisement: ReceiverAdvertisement?
        var announced = false
        server.onStatusChange = { status in
            lock.lock()
            defer { lock.unlock() }
            if !announced, status.phase == .waiting, let value = status.advertisement {
                announced = true
                advertisement = value
                ready.fulfill()
            }
        }
        server.start()
        wait(for: [ready], timeout: 5)
        lock.lock()
        let ad = try XCTUnwrap(advertisement)
        lock.unlock()
        let discovery = LifecycleDiscovery()
        let monitor = LifecycleNetworkMonitor()
        let client = TouchpadClient(
            credentials: try credentials ?? primaryCredentials(),
            discovery: discovery,
            retryDelay: retryDelay,
            networkMonitorFactory: { monitor }
        )
        let surface = try TouchSurface(width: 1_000, height: 500)
        let session = TouchpadSession(client: client, preferences: .standard, surface: surface)
        session.handle(.foreground)
        XCTAssertTrue(waitUntil { discovery.startCount >= 1 })
        discovery.emit(candidate(for: ad))
        XCTAssertTrue(waitUntil { session.isConnected && server.status.phase == .connected })
        return Harness(
            server: server,
            injector: injector,
            discovery: discovery,
            monitor: monitor,
            client: client,
            session: session,
            advertisement: ad
        )
    }

    private func tearDown(_ harness: Harness) {
        harness.session.handle(.termination)
        harness.server.stop()
    }

    private func feedDrag(in session: TouchpadSession, startingAt time: TimeInterval = 1) -> [TouchpadEffect] {
        var effects: [TouchpadEffect] = []
        for (index, identifier) in [first, second, third].enumerated() {
            effects += session.handle([
                sample(.began, origins[index], at: time + Double(index) * 0.01, identifier: identifier)
            ])
        }
        effects += session.handle([
            sample(.moved, TouchPoint(x: 490, y: 200), at: time + 0.1, identifier: third)
        ])
        return effects
    }

    private func sample(
        _ phase: TouchPhase,
        _ location: TouchPoint,
        at timestamp: TimeInterval,
        identifier: TouchIdentifier
    ) -> TouchSample {
        TouchSample(
            identifier: identifier,
            phase: phase,
            location: location,
            timestamp: timestamp
        )
    }

    private func candidate(for advertisement: ReceiverAdvertisement) -> DiscoveredReceiver {
        DiscoveredReceiver(
            name: advertisement.serviceName,
            hostName: "127.0.0.1",
            port: advertisement.port,
            protocolVersion: advertisement.protocolVersion,
            keyID: advertisement.keyID
        )
    }

    private func primaryCredentials() throws -> CredentialSet {
        try CredentialSet(entries: [TestCredentials.primary], activeKeyID: TestCredentials.primaryID)
    }

    private func commandCount(in injector: RecordingPointerInjector) -> Int {
        injector.commands.count
    }

    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            Thread.sleep(forTimeInterval: 0.002)
        }
        return condition()
    }
}
