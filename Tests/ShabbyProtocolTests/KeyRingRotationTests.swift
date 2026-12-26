import ShabbyTouchpadDomain
import XCTest
@testable import ShabbyProtocol

final class KeyRingRotationTests: XCTestCase {
    func testServerSelectsTheAuthenticatedEnabledCredentialByAdvertisedIdentity() throws {
        let pair = try makeSessionPair(
            clientCredentials: [TestCredentials.primary],
            serverCredentials: [TestCredentials.primary, TestCredentials.other],
            clientSelects: TestCredentials.other
        )

        XCTAssertEqual(pair.client.credentialKeyID, TestCredentials.otherID)
        XCTAssertEqual(pair.server.credentialKeyID, TestCredentials.otherID)
        guard case .connected(let clientInfo) = pair.client.state,
              case .connected(let serverInfo) = pair.server.state else {
            return XCTFail("both peers should authenticate the other key")
        }
        XCTAssertEqual(clientInfo.keyID, TestCredentials.otherID)
        XCTAssertEqual(serverInfo.keyID, TestCredentials.otherID)
        XCTAssertEqual(clientInfo.tlsVersion, "TLSv1.3")
        XCTAssertEqual(clientInfo.cipherSuite, "TLS_AES_256_GCM_SHA384")
    }

    func testForgedKnownIdentityNeverAuthenticatesUsingAnotherEnabledCredential() throws {
        let pair = try makeSessionPair(
            clientCredentials: [TestCredentials.primary],
            serverCredentials: [TestCredentials.mismatched, TestCredentials.other],
            clientSelects: TestCredentials.primary
        )

        XCTAssertEqual(pair.client.state, .failed(.authenticationFailed))
        XCTAssertEqual(pair.server.state, .failed(.authenticationFailed))
        XCTAssertFalse(pair.client.isConnected)
        XCTAssertFalse(pair.server.isConnected)
        XCTAssertFalse(pair.client.canSendApplicationData)
        XCTAssertFalse(pair.server.canSendApplicationData)
    }

    func testUnknownAdvertisedKeyFailsWithoutTryingPresetKeysOrTrustingFirstSeenKey() throws {
        let injector = RecordingPointerInjector()
        let serverCredentials = try credentialSet([TestCredentials.primary], active: TestCredentials.primaryID)
        let server = ReceiverServer(
            credentials: serverCredentials,
            serviceName: "Preset Rotation Receiver",
            pointerInjector: injector
        )
        defer { server.stop() }
        let receiverLogs = LockedStrings()
        server.onLog = { receiverLogs.append($0) }
        let advertisement = try startAndReadAdvertisement(server)
        let discovery = RotationDiscovery()
        let clientCredentials = try credentialSet([TestCredentials.other], active: TestCredentials.otherID)
        let client = TouchpadClient(credentials: clientCredentials, discovery: discovery)
        defer { client.stop() }
        let clientLogs = LockedStrings()
        client.onLog = { clientLogs.append($0) }
        client.start()
        XCTAssertTrue(waitUntil { discovery.startCount == 1 })
        discovery.emit([candidate(for: advertisement)])

        let rejected = ClientState.failed(.credentialMissing(keyID: TestCredentials.primaryID.rawValue))
        XCTAssertTrue(waitUntil { client.state == rejected })
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(client.state, rejected)
        XCTAssertEqual(server.status.phase, .waiting)
        XCTAssertNil(server.status.connectedClient)
        XCTAssertNil(server.status.lastClientError)
        XCTAssertTrue(injector.commands.isEmpty)
        assertNoSecretMaterial(in: receiverLogs.values + clientLogs.values)
        assertNoSecretMaterial(in: [
            String(describing: server.status),
            String(reflecting: server.status),
            String(describing: client.state),
            String(reflecting: client.state),
            String(decoding: BonjourTXTRecord.encode(keyID: advertisement.keyID), as: UTF8.self)
        ])
    }

    func testForgedKnownAdvertisementFailsRealAuthenticationWithoutTryingOtherPresetKey() throws {
        let injector = RecordingPointerInjector()
        let serverCredentials = try credentialSet([TestCredentials.other], active: TestCredentials.otherID)
        let server = ReceiverServer(
            credentials: serverCredentials,
            serviceName: "Forged Hint Receiver",
            pointerInjector: injector
        )
        defer { server.stop() }
        let advertisement = try startAndReadAdvertisement(server)
        let forged = DiscoveredReceiver(
            name: advertisement.serviceName,
            hostName: "127.0.0.1",
            port: advertisement.port,
            protocolVersion: advertisement.protocolVersion,
            keyID: TestCredentials.primaryID
        )
        let discovery = RotationDiscovery()
        let clientCredentials = try credentialSet(
            [TestCredentials.primary, TestCredentials.other],
            active: TestCredentials.primaryID
        )
        let client = TouchpadClient(credentials: clientCredentials, discovery: discovery)
        defer { client.stop() }
        let logs = LockedStrings()
        client.onLog = { logs.append($0) }
        server.onLog = { logs.append($0) }
        client.start()
        XCTAssertTrue(waitUntil { discovery.startCount == 1 })
        discovery.emit([forged])

        let rejected = ClientState.failed(.authenticationFailed(.authenticationFailed))
        XCTAssertTrue(waitUntil { client.state == rejected })
        XCTAssertTrue(waitUntil { server.status.lastClientError == .authenticationFailed })
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(client.state, rejected)
        XCTAssertNil(server.status.connectedClient)
        XCTAssertEqual(server.status.advertisement?.keyID, TestCredentials.otherID)
        XCTAssertTrue(injector.commands.isEmpty)
        assertNoSecretMaterial(in: logs.values)
        assertNoSecretMaterial(in: [
            String(describing: server.status),
            String(reflecting: server.status),
            String(describing: client.state),
            String(reflecting: client.state)
        ])
    }

    func testSeveralReceiversEachAuthenticateAgainstTheMatchingPresetEntry() throws {
        let primaryInjector = RecordingPointerInjector()
        let otherInjector = RecordingPointerInjector()
        let primaryServer = ReceiverServer(
            credentials: try credentialSet([TestCredentials.primary], active: TestCredentials.primaryID),
            serviceName: "Primary Rotation Receiver",
            pointerInjector: primaryInjector
        )
        let otherServer = ReceiverServer(
            credentials: try credentialSet([TestCredentials.other], active: TestCredentials.otherID),
            serviceName: "Other Rotation Receiver",
            pointerInjector: otherInjector
        )
        defer {
            primaryServer.stop()
            otherServer.stop()
        }
        let primaryAdvertisement = try startAndReadAdvertisement(primaryServer)
        let otherAdvertisement = try startAndReadAdvertisement(otherServer)
        let presets = try credentialSet(
            [TestCredentials.primary, TestCredentials.other],
            active: TestCredentials.primaryID
        )

        let otherDiscovery = RotationDiscovery()
        let otherClient = TouchpadClient(credentials: presets, discovery: otherDiscovery)
        defer { otherClient.stop() }
        otherClient.start()
        XCTAssertTrue(waitUntil { otherDiscovery.startCount == 1 })
        otherDiscovery.emit([candidate(for: otherAdvertisement)])
        XCTAssertTrue(waitUntil { otherClient.state.isConnected })
        guard case .connected(let otherReceiver, let otherInfo) = otherClient.state else {
            return XCTFail("updated phone did not authenticate the other receiver: \(otherClient.state)")
        }
        XCTAssertEqual(otherReceiver.keyID, TestCredentials.otherID)
        XCTAssertEqual(otherInfo.keyID, TestCredentials.otherID)
        XCTAssertEqual(otherServer.status.connectedClient?.keyID, TestCredentials.otherID)
        XCTAssertNil(primaryServer.status.connectedClient)
        otherClient.stop()

        let primaryDiscovery = RotationDiscovery()
        let primaryClient = TouchpadClient(credentials: presets, discovery: primaryDiscovery)
        defer { primaryClient.stop() }
        primaryClient.start()
        XCTAssertTrue(waitUntil { primaryDiscovery.startCount == 1 })
        primaryDiscovery.emit([candidate(for: primaryAdvertisement)])
        XCTAssertTrue(waitUntil { primaryClient.state.isConnected })
        guard case .connected(let primaryReceiver, let primaryInfo) = primaryClient.state else {
            return XCTFail("preset phone did not authenticate the primary receiver: \(primaryClient.state)")
        }
        XCTAssertEqual(primaryReceiver.keyID, TestCredentials.primaryID)
        XCTAssertEqual(primaryInfo.keyID, TestCredentials.primaryID)
        XCTAssertEqual(primaryServer.status.connectedClient?.keyID, TestCredentials.primaryID)
        XCTAssertTrue(primaryInjector.commands.isEmpty)
        XCTAssertTrue(otherInjector.commands.isEmpty)
    }

    func testLiveRotationRequiresNewPhoneAfterRetiringOldKeyAndReleasesHeldButtonOnce() throws {
        let injector = RecordingPointerInjector()
        let server = ReceiverServer(
            credentials: try credentialSet([TestCredentials.primary], active: TestCredentials.primaryID),
            serviceName: "Live Rotation Receiver",
            pointerInjector: injector
        )
        defer { server.stop() }
        let logs = LockedStrings()
        server.onLog = { logs.append($0) }
        let initialAdvertisement = try startAndReadAdvertisement(server)
        let oldCredentials = try credentialSet([TestCredentials.primary], active: TestCredentials.primaryID)
        let oldDiscovery = RotationDiscovery()
        let oldClient = TouchpadClient(credentials: oldCredentials, discovery: oldDiscovery)
        defer { oldClient.stop() }
        oldClient.onLog = { logs.append($0) }
        oldClient.start()
        XCTAssertTrue(waitUntil { oldDiscovery.startCount == 1 })
        oldDiscovery.emit([candidate(for: initialAdvertisement)])
        XCTAssertTrue(waitUntil { server.status.connectedClient?.keyID == TestCredentials.primaryID })
        oldClient.beginDrag()
        XCTAssertTrue(waitUntil { injector.commands == [.leftButtonDown(.single)] })

        let rotatedCredentials = try credentialSet(
            [TestCredentials.primary, TestCredentials.other],
            active: TestCredentials.otherID
        )
        XCTAssertTrue(server.updateCredentials(rotatedCredentials))
        XCTAssertTrue(waitUntil { server.status.advertisement?.keyID == TestCredentials.otherID })
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(server.status.connectedClient?.keyID, TestCredentials.primaryID)
        XCTAssertEqual(oldClient.state.isConnected, true)
        XCTAssertEqual(injector.commands, [.leftButtonDown(.single)])
        let rotatedAdvertisement = try XCTUnwrap(server.status.advertisement)
        XCTAssertEqual(rotatedAdvertisement.port, initialAdvertisement.port)
        XCTAssertEqual(rotatedAdvertisement.protocolVersion, 1)

        XCTAssertTrue(server.deactivateCredential(TestCredentials.primaryID))
        let releasedCommands: [RecordedPointerInjection] = [.leftButtonDown(.single), .leftButtonUp(.single)]
        XCTAssertTrue(waitUntil { injector.commands == releasedCommands })
        XCTAssertTrue(waitUntil { server.status.connectedClient == nil })
        XCTAssertEqual(server.status.lastClientError, .authenticationFailed)
        XCTAssertEqual(server.status.advertisement?.keyID, TestCredentials.otherID)
        XCTAssertFalse(server.deactivateCredential(TestCredentials.primaryID))
        let retiredSession = ClientState.failed(.authenticationFailed(.authenticationFailed))
        XCTAssertTrue(waitUntil { oldClient.state == retiredSession })
        XCTAssertFalse(oldClient.state.isConnected)
        oldDiscovery.emit([candidate(for: rotatedAdvertisement)])
        let retiredFailure = ClientState.failed(.credentialMissing(keyID: TestCredentials.otherID.rawValue))
        XCTAssertTrue(waitUntil { oldClient.state == retiredFailure })
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(oldClient.state, retiredFailure)
        XCTAssertNil(server.status.connectedClient)
        XCTAssertEqual(injector.commands, releasedCommands)

        let staleDiscovery = RotationDiscovery()
        let staleInstaller = TouchpadClient(credentials: oldCredentials, discovery: staleDiscovery)
        defer { staleInstaller.stop() }
        staleInstaller.onLog = { logs.append($0) }
        staleInstaller.start()
        XCTAssertTrue(waitUntil { staleDiscovery.startCount == 1 })
        staleDiscovery.emit([candidate(for: initialAdvertisement)])
        let staleRejected = ClientState.failed(.authenticationFailed(.authenticationFailed))
        XCTAssertTrue(waitUntil { staleInstaller.state == staleRejected })
        XCTAssertNil(server.status.connectedClient)
        XCTAssertEqual(server.status.lastClientError, .authenticationFailed)
        XCTAssertEqual(injector.commands, releasedCommands)

        let updatedDiscovery = RotationDiscovery()
        let updatedClient = TouchpadClient(credentials: rotatedCredentials, discovery: updatedDiscovery)
        defer { updatedClient.stop() }
        updatedClient.onLog = { logs.append($0) }
        updatedClient.start()
        XCTAssertTrue(waitUntil { updatedDiscovery.startCount == 1 })
        updatedDiscovery.emit([candidate(for: rotatedAdvertisement)])
        XCTAssertTrue(waitUntil { updatedClient.state.isConnected })
        guard case .connected(let receiver, let info) = updatedClient.state else {
            return XCTFail("updated phone did not connect automatically: \(updatedClient.state)")
        }
        XCTAssertEqual(receiver.keyID, TestCredentials.otherID)
        XCTAssertEqual(info.keyID, TestCredentials.otherID)
        XCTAssertEqual(server.status.connectedClient?.keyID, TestCredentials.otherID)
        XCTAssertEqual(server.status.advertisement?.keyID, TestCredentials.otherID)
        let commandsBeforeClick = injector.commands
        updatedClient.leftClick(.single)
        XCTAssertTrue(waitUntil {
            injector.commands == commandsBeforeClick + [.leftButtonDown(.single), .leftButtonUp(.single)]
        })
        XCTAssertEqual(injector.commands.filter { $0 == .leftButtonUp(.single) }.count, 2)
        assertNoSecretMaterial(in: logs.values)
        assertNoSecretMaterial(in: [
            String(describing: server.status),
            String(reflecting: server.status),
            String(describing: oldClient.state),
            String(reflecting: oldClient.state),
            String(describing: updatedClient.state),
            String(reflecting: updatedClient.state),
            String(decoding: BonjourTXTRecord.encode(keyID: rotatedAdvertisement.keyID), as: UTF8.self)
        ])
    }

    func testDeactivatingUnusedEnabledKeyDoesNotInterruptTheOtherKeysSession() throws {
        let injector = RecordingPointerInjector()
        let enabled = try credentialSet(
            [TestCredentials.primary, TestCredentials.other],
            active: TestCredentials.otherID
        )
        let server = ReceiverServer(
            credentials: enabled,
            serviceName: "Coexisting Key Receiver",
            pointerInjector: injector
        )
        defer { server.stop() }
        let advertisement = try startAndReadAdvertisement(server)
        let discovery = RotationDiscovery()
        let client = TouchpadClient(credentials: enabled, discovery: discovery)
        defer { client.stop() }
        client.start()
        XCTAssertTrue(waitUntil { discovery.startCount == 1 })
        discovery.emit([candidate(for: advertisement)])
        XCTAssertTrue(waitUntil { client.state.isConnected })
        guard case .connected(_, let initialInfo) = client.state else {
            return XCTFail("client did not authenticate using the other enabled key")
        }
        XCTAssertEqual(initialInfo.keyID, TestCredentials.otherID)
        XCTAssertEqual(server.status.connectedClient?.keyID, TestCredentials.otherID)

        XCTAssertTrue(server.deactivateCredential(TestCredentials.primaryID))
        Thread.sleep(forTimeInterval: 0.15)
        guard case .connected(_, let continuedInfo) = client.state else {
            return XCTFail("deactivating another key interrupted the live session")
        }
        XCTAssertEqual(continuedInfo.keyID, TestCredentials.otherID)
        XCTAssertEqual(server.status.connectedClient?.keyID, TestCredentials.otherID)
        XCTAssertEqual(server.status.advertisement?.keyID, TestCredentials.otherID)
        XCTAssertNil(server.status.lastClientError)
        XCTAssertFalse(server.deactivateCredential(TestCredentials.otherID))
        client.leftClick(.single)
        XCTAssertTrue(waitUntil {
            injector.commands == [.leftButtonDown(.single), .leftButtonUp(.single)]
        })
        XCTAssertFalse(server.status.connectedClient == nil)
    }

    func testSeveralExplicitPresetsFollowTheServiceSwitchAfterEarlierAdvertisementFails() throws {
        let injector = RecordingPointerInjector()
        let server = ReceiverServer(
            credentials: try credentialSet(
                [TestCredentials.mismatched, TestCredentials.other],
                active: TestCredentials.primaryID
            ),
            serviceName: "Switching Advertisement Receiver",
            pointerInjector: injector
        )
        defer { server.stop() }
        let firstAdvertisement = try startAndReadAdvertisement(server)
        let discovery = RotationDiscovery()
        let presets = try credentialSet(
            [TestCredentials.primary, TestCredentials.other],
            active: TestCredentials.primaryID
        )
        let client = TouchpadClient(credentials: presets, discovery: discovery)
        defer { client.stop() }
        client.start()
        XCTAssertTrue(waitUntil { discovery.startCount == 1 })
        discovery.emit([candidate(for: firstAdvertisement)])
        let rejected = ClientState.failed(.authenticationFailed(.authenticationFailed))
        XCTAssertTrue(waitUntil { client.state == rejected })
        XCTAssertTrue(waitUntil { server.status.lastClientError == .authenticationFailed })

        let switched = try credentialSet([TestCredentials.other], active: TestCredentials.otherID)
        XCTAssertTrue(server.updateCredentials(switched))
        let switchedAdvertisement = try XCTUnwrap(server.status.advertisement)
        XCTAssertEqual(switchedAdvertisement.keyID, TestCredentials.otherID)
        discovery.emit([candidate(for: switchedAdvertisement)])
        XCTAssertTrue(waitUntil { client.state.isConnected })
        guard case .connected(let receiver, let info) = client.state else {
            return XCTFail("client did not follow the switched advertised preset")
        }
        XCTAssertEqual(receiver.keyID, TestCredentials.otherID)
        XCTAssertEqual(info.keyID, TestCredentials.otherID)
        XCTAssertEqual(server.status.connectedClient?.keyID, TestCredentials.otherID)
        XCTAssertNil(server.status.lastClientError)
        XCTAssertTrue(injector.commands.isEmpty)
    }

    func testPresetMatchingUsesLatestAdvertisedSwitchWhileEarlierAuthenticationIsStillInFlight() throws {
        let injector = RecordingPointerInjector()
        let server = ReceiverServer(
            credentials: try credentialSet(
                [TestCredentials.mismatched, TestCredentials.other],
                active: TestCredentials.primaryID
            ),
            serviceName: "In-Flight Switch Receiver",
            pointerInjector: injector
        )
        defer { server.stop() }
        let firstAdvertisement = try startAndReadAdvertisement(server)
        let switched = try credentialSet(
            [TestCredentials.mismatched, TestCredentials.other],
            active: TestCredentials.otherID
        )
        XCTAssertTrue(server.updateCredentials(switched))
        let switchedAdvertisement = try XCTUnwrap(server.status.advertisement)
        XCTAssertEqual(switchedAdvertisement.keyID, TestCredentials.otherID)

        let discovery = RotationDiscovery()
        let presets = try credentialSet(
            [TestCredentials.primary, TestCredentials.other],
            active: TestCredentials.primaryID
        )
        let client = TouchpadClient(credentials: presets, discovery: discovery)
        defer { client.stop() }
        client.start()
        XCTAssertTrue(waitUntil { discovery.startCount == 1 })
        discovery.emit([candidate(for: firstAdvertisement)])
        discovery.emit([candidate(for: switchedAdvertisement)])
        XCTAssertTrue(waitUntil { client.state.isConnected })
        guard case .connected(let receiver, let info) = client.state else {
            return XCTFail("client did not follow the latest advertised preset")
        }
        XCTAssertEqual(receiver.keyID, TestCredentials.otherID)
        XCTAssertEqual(info.keyID, TestCredentials.otherID)
        XCTAssertEqual(server.status.connectedClient?.keyID, TestCredentials.otherID)
        XCTAssertNil(server.status.lastClientError)
        XCTAssertTrue(injector.commands.isEmpty)
    }

    func testAuthenticationLockIgnoresNewSameKeyEndpointAfterTransientEmptySnapshotUntilExplicitRetry() throws {
        let firstInjector = RecordingPointerInjector()
        let first = ReceiverServer(
            credentials: try credentialSet([TestCredentials.primary], active: TestCredentials.primaryID),
            serviceName: "Locked First Receiver",
            pointerInjector: firstInjector
        )
        let secondInjector = RecordingPointerInjector()
        let second = ReceiverServer(
            credentials: try credentialSet([TestCredentials.primary], active: TestCredentials.primaryID),
            serviceName: "Locked Second Receiver",
            pointerInjector: secondInjector
        )
        defer {
            first.stop()
            second.stop()
        }
        let firstAdvertisement = try startAndReadAdvertisement(first)
        let secondAdvertisement = try startAndReadAdvertisement(second)
        let wrongCredentials = try credentialSet([TestCredentials.mismatched], active: TestCredentials.primaryID)
        let discovery = RotationDiscovery()
        let client = TouchpadClient(credentials: wrongCredentials, discovery: discovery)
        defer { client.stop() }
        client.start()
        XCTAssertTrue(waitUntil { discovery.startCount == 1 })
        discovery.emit([candidate(for: firstAdvertisement)])
        XCTAssertTrue(waitUntil { first.status.lastClientError == .authenticationFailed })
        let rejected = ClientState.failed(.authenticationFailed(.authenticationFailed))
        XCTAssertTrue(waitUntil { client.state == rejected })

        discovery.emit([])
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(client.state, rejected)
        discovery.emit([candidate(for: secondAdvertisement)])
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(client.state, rejected)
        XCTAssertNil(second.status.lastClientError)
        XCTAssertNil(second.status.connectedClient)
        XCTAssertTrue(firstInjector.commands.isEmpty)
        XCTAssertTrue(secondInjector.commands.isEmpty)

        client.retry()
        XCTAssertTrue(waitUntil { second.status.lastClientError == .authenticationFailed })
        XCTAssertEqual(client.state, rejected)
        XCTAssertNil(second.status.connectedClient)
        XCTAssertTrue(secondInjector.commands.isEmpty)
    }

    func testDeactivatingUnusedKeyDoesNotInterruptAnotherEnabledKeysHandshake() throws {
        let injector = RecordingPointerInjector()
        let server = ReceiverServer(
            credentials: try credentialSet(
                [TestCredentials.mismatched, TestCredentials.other],
                active: TestCredentials.primaryID
            ),
            serviceName: "Coexisting Handshake Receiver",
            pointerInjector: injector
        )
        _ = try startAndReadAdvertisement(server)
        let clientTransport = ManualSessionTransport()
        let serverTransport = ManualSessionTransport()
        let clientQueue = DispatchQueue(label: "dev.shabby.tests.rotation-coexist-client")
        let clientSession = try SecureSession(role: .client, credential: TestCredentials.other)
        let channel = SessionChannel(transport: clientTransport, session: clientSession, queue: clientQueue)
        defer {
            channel.cancel()
            server.stop()
        }
        server.acceptTransport(serverTransport)
        channel.start()
        XCTAssertTrue(server.deactivateCredential(TestCredentials.primaryID))

        var connected = false
        for _ in 0..<1_000 {
            for chunk in clientTransport.takeOutbound() {
                serverTransport.deliverInbound(chunk)
            }
            Thread.sleep(forTimeInterval: 0.001)
            for chunk in serverTransport.takeOutbound() {
                clientTransport.deliverInbound(chunk)
            }
            clientQueue.sync {}
            if server.status.connectedClient?.keyID == TestCredentials.otherID,
               clientSession.isConnected {
                connected = true
                break
            }
        }
        XCTAssertTrue(connected)
        XCTAssertEqual(server.status.connectedClient?.keyID, TestCredentials.otherID)
        XCTAssertEqual(server.status.advertisement?.keyID, TestCredentials.otherID)
        XCTAssertNil(server.status.lastClientError)
        XCTAssertTrue(injector.commands.isEmpty)

        channel.sendPointerMove(PointerDelta(dx: 2, dy: -1))
        for _ in 0..<200 where injector.commands.isEmpty {
            clientQueue.sync {}
            for chunk in clientTransport.takeOutbound() {
                serverTransport.deliverInbound(chunk)
            }
            Thread.sleep(forTimeInterval: 0.001)
            for chunk in serverTransport.takeOutbound() {
                clientTransport.deliverInbound(chunk)
            }
            Thread.sleep(forTimeInterval: 0.001)
        }
        XCTAssertEqual(injector.commands, [.move(PointerPixelDelta(dx: 2, dy: -1))])
    }

    func testDeactivationRejectsAnInProgressHandshakeAuthenticatedAsTheRemovedKey() throws {
        let injector = RecordingPointerInjector()
        let server = ReceiverServer(
            credentials: try credentialSet(
                [TestCredentials.mismatched, TestCredentials.other],
                active: TestCredentials.primaryID
            ),
            serviceName: "Revoked Handshake Receiver",
            pointerInjector: injector
        )
        _ = try startAndReadAdvertisement(server)
        let clientTransport = ManualSessionTransport()
        let serverTransport = ManualSessionTransport()
        let clientQueue = DispatchQueue(label: "dev.shabby.tests.rotation-revoked-handshake-client")
        let clientSession = try SecureSession(role: .client, credential: TestCredentials.mismatched)
        let channel = SessionChannel(transport: clientTransport, session: clientSession, queue: clientQueue)
        defer {
            channel.cancel()
            server.stop()
        }
        server.acceptTransport(serverTransport)
        channel.start()
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.002)
            for chunk in clientTransport.takeOutbound() {
                serverTransport.deliverInbound(chunk)
            }
        }
        XCTAssertTrue(server.deactivateCredential(TestCredentials.primaryID))

        var rejected = false
        for _ in 0..<1_000 {
            for chunk in clientTransport.takeOutbound() {
                serverTransport.deliverInbound(chunk)
            }
            Thread.sleep(forTimeInterval: 0.001)
            for chunk in serverTransport.takeOutbound() {
                clientTransport.deliverInbound(chunk)
            }
            clientQueue.sync {}
            if server.status.lastClientError == .authenticationFailed {
                rejected = true
                break
            }
        }
        XCTAssertTrue(rejected)
        XCTAssertNil(server.status.connectedClient)
        XCTAssertEqual(server.status.advertisement?.keyID, TestCredentials.otherID)
        XCTAssertEqual(server.status.phase, .waiting)
        XCTAssertTrue(injector.commands.isEmpty)

        channel.sendPointerMove(PointerDelta(dx: 3, dy: 2))
        for _ in 0..<100 {
            clientQueue.sync {}
            for chunk in clientTransport.takeOutbound() {
                serverTransport.deliverInbound(chunk)
            }
            Thread.sleep(forTimeInterval: 0.001)
            for chunk in serverTransport.takeOutbound() {
                clientTransport.deliverInbound(chunk)
            }
        }
        XCTAssertTrue(injector.commands.isEmpty)
        XCTAssertNil(server.status.connectedClient)
    }

    func testDefaultProvisioningStillCreatesOneExplicitEntryPerTarget() throws {
        let paths = try provisioningPaths()
        let first = try runProvisioning([
            "--mac-config", paths.mac.path,
            "--ios-plist", paths.ios.path
        ])
        XCTAssertEqual(first.status, 0, first.output)
        let mac = try document(at: paths.mac, kind: "mac")
        let ios = try document(at: paths.ios, kind: "ios")
        let macActive = try XCTUnwrap(mac["activeKeyID"] as? String)
        let iosActive = try XCTUnwrap(ios["activeKeyID"] as? String)
        let macKeys = try XCTUnwrap(mac["keys"] as? [String: String])
        let iosKeys = try XCTUnwrap(ios["keys"] as? [String: String])
        XCTAssertEqual(macActive, iosActive)
        XCTAssertEqual(Array(macKeys.keys), [macActive])
        XCTAssertEqual(Array(iosKeys.keys), [iosActive])
        let secret = try XCTUnwrap(macKeys[macActive])
        XCTAssertFalse(secret.isEmpty)
        XCTAssertEqual(iosKeys[iosActive], secret)
        XCTAssertFalse(first.output.contains(secret))
        XCTAssertEqual(try permissions(of: paths.mac), 0o600)
        XCTAssertEqual(try permissions(of: paths.mac.deletingLastPathComponent()), 0o700)
        XCTAssertEqual(try permissions(of: paths.ios), 0o600)
        let loaded = try ReceiverCredentialStore(url: paths.mac).load()
        XCTAssertEqual(loaded.entries.count, 1)
        XCTAssertEqual(loaded.activeKeyID?.rawValue, macActive)

        let before = try Data(contentsOf: paths.mac)
        let repeated = try runProvisioning([
            "--mac-config", paths.mac.path,
            "--ios-plist", paths.ios.path
        ])
        XCTAssertNotEqual(repeated.status, 0)
        XCTAssertEqual(try Data(contentsOf: paths.mac), before)
        XCTAssertFalse(repeated.output.contains(secret))
    }

    func testRotateRetainsExplicitEntriesAndDeactivateRetiresOnlyNamedKey() throws {
        let paths = try provisioningPaths()
        let initial = try runProvisioning([
            "--mac-config", paths.mac.path,
            "--ios-plist", paths.ios.path
        ])
        XCTAssertEqual(initial.status, 0, initial.output)
        let originalMac = try document(at: paths.mac, kind: "mac")
        let oldID = try XCTUnwrap(originalMac["activeKeyID"] as? String)
        let originalKeys = try XCTUnwrap(originalMac["keys"] as? [String: String])
        let oldSecret = try XCTUnwrap(originalKeys[oldID])

        let rotated = try runProvisioning([
            "--mac-config", paths.mac.path,
            "--ios-plist", paths.ios.path,
            "--rotate"
        ])
        XCTAssertEqual(rotated.status, 0, rotated.output)
        let rotatedMac = try document(at: paths.mac, kind: "mac")
        let rotatedIOS = try document(at: paths.ios, kind: "ios")
        let newID = try XCTUnwrap(rotatedMac["activeKeyID"] as? String)
        let rotatedKeys = try XCTUnwrap(rotatedMac["keys"] as? [String: String])
        let rotatedIOSKeys = try XCTUnwrap(rotatedIOS["keys"] as? [String: String])
        let newSecret = try XCTUnwrap(rotatedKeys[newID])
        XCTAssertNotEqual(newID, oldID)
        XCTAssertNotEqual(newSecret, oldSecret)
        XCTAssertEqual(rotatedMac["activeKeyID"] as? String, newID)
        XCTAssertEqual(rotatedIOS["activeKeyID"] as? String, newID)
        XCTAssertEqual(Set(rotatedKeys.keys), [oldID, newID])
        XCTAssertEqual(Set(rotatedIOSKeys.keys), [oldID, newID])
        XCTAssertEqual(rotatedKeys[oldID], oldSecret)
        XCTAssertEqual(rotatedIOSKeys[newID], newSecret)
        XCTAssertFalse(rotated.output.contains(oldSecret))
        XCTAssertFalse(rotated.output.contains(newSecret))
        XCTAssertEqual(try permissions(of: paths.mac), 0o600)
        XCTAssertEqual(try permissions(of: paths.ios), 0o600)
        let enabledDuringGrace = try ReceiverCredentialStore(url: paths.mac).load()
        XCTAssertEqual(enabledDuringGrace.entries.count, 2)
        XCTAssertEqual(enabledDuringGrace.activeKeyID?.rawValue, newID)
        XCTAssertNotNil(enabledDuringGrace.matching(keyID: try KeyID(oldID)))
        XCTAssertNotNil(enabledDuringGrace.matching(keyID: try KeyID(newID)))

        let missingID = String(repeating: "0", count: 32)
        let macBeforeMissing = try Data(contentsOf: paths.mac)
        let missing = try runProvisioning([
            "--mac-config", paths.mac.path,
            "--ios-plist", paths.ios.path,
            "--deactivate", missingID
        ])
        XCTAssertNotEqual(missing.status, 0)
        XCTAssertEqual(try Data(contentsOf: paths.mac), macBeforeMissing)
        XCTAssertEqual(
            try document(at: paths.mac, kind: "mac")["keys"] as? [String: String],
            rotatedKeys
        )

        let retired = try runProvisioning([
            "--mac-config", paths.mac.path,
            "--ios-plist", paths.ios.path,
            "--deactivate", oldID
        ])
        XCTAssertEqual(retired.status, 0, retired.output)
        let retiredMac = try document(at: paths.mac, kind: "mac")
        let retiredIOS = try document(at: paths.ios, kind: "ios")
        let retiredKeys = try XCTUnwrap(retiredMac["keys"] as? [String: String])
        let retiredIOSKeys = try XCTUnwrap(retiredIOS["keys"] as? [String: String])
        XCTAssertEqual(retiredMac["activeKeyID"] as? String, newID)
        XCTAssertEqual(retiredIOS["activeKeyID"] as? String, newID)
        XCTAssertEqual(Array(retiredKeys.keys), [newID])
        XCTAssertEqual(Array(retiredIOSKeys.keys), [newID])
        XCTAssertEqual(retiredKeys[newID], newSecret)
        XCTAssertEqual(retiredIOSKeys[newID], newSecret)
        XCTAssertFalse(retired.output.contains(oldSecret))
        XCTAssertFalse(retired.output.contains(newSecret))
        let finalSet = try ReceiverCredentialStore(url: paths.mac).load()
        XCTAssertEqual(finalSet.entries.count, 1)
        XCTAssertNil(finalSet.matching(keyID: try KeyID(oldID)))

        let lastDeactivation = try runProvisioning([
            "--mac-config", paths.mac.path,
            "--ios-plist", paths.ios.path,
            "--deactivate", newID
        ])
        XCTAssertNotEqual(lastDeactivation.status, 0)
        XCTAssertEqual(
            try document(at: paths.mac, kind: "mac")["keys"] as? [String: String],
            retiredKeys
        )
    }

    func testRotateRefusesMissingTargetsWithoutCreatingPartialDeployment() throws {
        let paths = try provisioningPaths()
        let rotated = try runProvisioning([
            "--mac-config", paths.mac.path,
            "--ios-plist", paths.ios.path,
            "--rotate"
        ])
        XCTAssertNotEqual(rotated.status, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.mac.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.ios.path))
        let emptyDeactivation = try runProvisioning([
            "--mac-config", paths.mac.path,
            "--ios-plist", paths.ios.path,
            "--deactivate="
        ])
        XCTAssertNotEqual(emptyDeactivation.status, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.mac.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.ios.path))
    }

    func testProvisioningRejectsMalformedExistingCredentialsWithoutPartialUpdate() throws {
        let paths = try provisioningPaths()
        let malformedValue = "not-a-real-key-material"
        let original = try JSONSerialization.data(withJSONObject: [
            "formatVersion": 1,
            "activeKeyID": TestCredentials.primaryID.rawValue,
            "keys": [TestCredentials.primaryID.rawValue: malformedValue]
        ])
        try original.write(to: paths.mac)
        for arguments in [
            ["--mac-config", paths.mac.path, "--ios-plist", paths.ios.path, "--rotate"],
            ["--mac-config", paths.mac.path, "--ios-plist", paths.ios.path,
             "--deactivate", TestCredentials.primaryID.rawValue]
        ] {
            let result = try runProvisioning(arguments)
            XCTAssertNotEqual(result.status, 0)
            XCTAssertEqual(try Data(contentsOf: paths.mac), original)
            XCTAssertFalse(FileManager.default.fileExists(atPath: paths.ios.path))
            XCTAssertFalse(result.output.contains(malformedValue))
        }
    }

    private struct SessionPair {
        let client: SecureSession
        let server: SecureSession
    }

    private func makeSessionPair(
        clientCredentials: [Credential],
        serverCredentials: [Credential],
        clientSelects selected: Credential
    ) throws -> SessionPair {
        let client = try SecureSession(
            role: .client,
            credential: selected,
            randomBytes: { Data(repeating: 0x31, count: $0) }
        )
        let server = try SecureSession(
            role: .server,
            credentials: serverCredentials,
            randomBytes: { Data(repeating: 0x72, count: $0) }
        )
        var clientToServer = Data()
        var serverToClient = Data()
        func append(_ output: SessionOutput, to buffer: inout Data) {
            for chunk in output.ciphertext {
                buffer.append(chunk)
            }
        }
        append(client.start(at: 0), to: &clientToServer)
        append(server.start(at: 0), to: &serverToClient)
        for _ in 0..<32 {
            var progressed = false
            if !clientToServer.isEmpty {
                let bytes = clientToServer
                clientToServer = Data()
                append(server.receive(bytes, at: 0.05), to: &serverToClient)
                progressed = true
            }
            if !serverToClient.isEmpty {
                let bytes = serverToClient
                serverToClient = Data()
                append(client.receive(bytes, at: 0.05), to: &clientToServer)
                progressed = true
            }
            if !progressed { break }
        }
        return SessionPair(client: client, server: server)
    }

    private func credentialSet(_ entries: [Credential], active: KeyID) throws -> CredentialSet {
        try CredentialSet(entries: entries, activeKeyID: active)
    }

    private func startAndReadAdvertisement(_ server: ReceiverServer) throws -> ReceiverAdvertisement {
        let ready = expectation(description: "receiver advertises a real port")
        let lock = NSLock()
        var delivered = false
        server.onStatusChange = { status in
            lock.lock()
            defer { lock.unlock() }
            if !delivered, status.phase == .waiting, status.advertisement != nil {
                delivered = true
                ready.fulfill()
            }
        }
        server.start()
        wait(for: [ready], timeout: 5)
        return try XCTUnwrap(server.status.advertisement)
    }

    private func waitUntil(
        timeout: TimeInterval = 5,
        _ condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        return condition()
    }

    private func assertNoSecretMaterial(
        in values: [String],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let secrets = [
            TestCredentials.primaryKeyBase64,
            TestCredentials.otherKeyBase64,
            "AAECAwQFBgc",
            "Hx4dHBsaGRgX"
        ]
        for value in values {
            for secret in secrets {
                XCTAssertFalse(value.contains(secret), "public output exposed key material", file: file, line: line)
            }
        }
    }

    private struct ProvisioningPaths {
        let mac: URL
        let ios: URL
    }

    private func provisioningPaths() throws -> ProvisioningPaths {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("tmp/tests/key-ring-\(UUID().uuidString)")
        let macDirectory = root.appendingPathComponent("Mac")
        try FileManager.default.createDirectory(at: macDirectory, withIntermediateDirectories: true)
        return ProvisioningPaths(
            mac: macDirectory.appendingPathComponent("receiver.json"),
            ios: root.appendingPathComponent("iOS/PrivateDeployment.plist")
        )
    }

    private func runProvisioning(_ arguments: [String]) throws -> (status: Int32, output: String) {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [root.appendingPathComponent("scripts/provision.sh").path] + arguments
        process.currentDirectoryURL = root
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(
            decoding: pipe.fileHandleForReading.readDataToEndOfFile(),
            as: UTF8.self
        )
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }

    private func document(at url: URL, kind: String) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        if kind == "mac" {
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        return try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
    }

    private func permissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
    }
}

private final class LockedStrings {
    private let lock = NSLock()
    private var storage: [String] = []

    func append(_ value: String) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private final class RotationDiscovery: ReceiverDiscovering {
    var onSnapshot: ((DiscoverySnapshot) -> Void)?
    var onFailure: ((DiscoveryFailure) -> Void)?
    private let lock = NSLock()
    private var starts = 0

    var startCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return starts
    }

    func start() {
        lock.lock()
        starts += 1
        lock.unlock()
    }

    func stop() {}

    func emit(_ candidates: [DiscoveredReceiver]) {
        var snapshot = DiscoverySnapshot()
        snapshot.candidates = candidates
        onSnapshot?(snapshot)
    }
}

private extension ClientState {
    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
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
