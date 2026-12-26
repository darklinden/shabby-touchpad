import XCTest
@testable import ShabbyProtocol

final class DiscoveryAndCredentialTests: XCTestCase {
    func testBonjourTXTRecordRoundTripsPublicAdvertisementMetadata() throws {
        let encoded = BonjourTXTRecord.encode(keyID: TestCredentials.primaryID)
        let decoded = try BonjourTXTRecord.decode(encoded)
        XCTAssertEqual(decoded.version, 1)
        XCTAssertEqual(decoded.keyID, TestCredentials.primaryID)
        XCTAssertEqual(String(decoding: encoded, as: UTF8.self).contains("v=1"), true)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains(TestCredentials.primaryKeyBase64))
    }

    func testMalformedTXTRecordIsRejected() {
        XCTAssertThrowsError(try BonjourTXTRecord.decode(Data([10, 118])))
        XCTAssertThrowsError(try BonjourTXTRecord.decode(Data([3, 118, 61, 49])))
        XCTAssertThrowsError(try BonjourTXTRecord.decode(Data("v=1".utf8)))
    }

    func testCredentialValidationRejectsInvalidIdentitiesAndKeyLengths() throws {
        XCTAssertThrowsError(try KeyID("ABCDEF"))
        XCTAssertThrowsError(try KeyID(String(repeating: "g", count: 32)))
        XCTAssertThrowsError(try KeyID(String(repeating: "a", count: 31)))
        XCTAssertThrowsError(try PreSharedKey(bytes: Array(repeating: 0, count: 16)))
        XCTAssertThrowsError(try PreSharedKey(bytes: Array(repeating: 0, count: 33)))
        XCTAssertThrowsError(try PreSharedKey(base64Encoded: "not base64"))
        XCTAssertThrowsError(try CredentialSet(entries: [], activeKeyID: TestCredentials.primaryID))
        let duplicate = Credential(keyID: TestCredentials.primaryID, key: TestCredentials.primaryKey)
        XCTAssertThrowsError(try CredentialSet(entries: [duplicate, duplicate]))
    }

    func testCredentialDescriptionsNeverExposeSecretMaterial() throws {
        let credential = Credential(keyID: TestCredentials.primaryID, key: TestCredentials.primaryKey)
        let otherCredential = Credential(keyID: TestCredentials.otherID, key: TestCredentials.otherKey)
        let set = try CredentialSet(
            entries: [credential, otherCredential],
            activeKeyID: TestCredentials.primaryID
        )
        let document = CredentialDocument(
            activeKeyID: TestCredentials.primaryID.rawValue,
            keys: [
                TestCredentials.primaryID.rawValue: TestCredentials.primaryKeyBase64,
                TestCredentials.otherID.rawValue: TestCredentials.otherKeyBase64
            ]
        )
        let rendered = [
            String(describing: TestCredentials.primaryKey),
            String(reflecting: TestCredentials.primaryKey),
            String(describing: credential),
            String(reflecting: credential),
            String(describing: set),
            String(reflecting: set),
            String(describing: document),
            String(reflecting: document)
        ]
        let secretBytes = String(describing: Array(0..<32))
        for text in rendered {
            XCTAssertFalse(text.contains(TestCredentials.primaryKeyBase64))
            XCTAssertFalse(text.contains(TestCredentials.otherKeyBase64))
            XCTAssertFalse(text.contains(secretBytes))
            XCTAssertFalse(text.contains("AAECAwQFBgc"))
        }
        XCTAssertTrue(Mirror(reflecting: TestCredentials.primaryKey).children.isEmpty)
        XCTAssertEqual(String(describing: TestCredentials.primaryKey), "<redacted pre-shared key>")
        XCTAssertTrue(String(describing: credential).contains("redacted"))
        XCTAssertTrue(String(describing: document).contains("<redacted>"))
        XCTAssertTrue(String(describing: document).contains(TestCredentials.primaryID.rawValue))
        XCTAssertTrue(String(describing: set).contains(TestCredentials.primaryID.rawValue))
        XCTAssertTrue(String(describing: set).contains(TestCredentials.otherID.rawValue))
    }

    func testRestrictedCredentialFileLoadsAndRejectsBroadPermissions() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("tmp/tests/credentials-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: root.path)
        let payload: [String: Any] = [
            "formatVersion": 1,
            "activeKeyID": TestCredentials.primaryID.rawValue,
            "keys": [TestCredentials.primaryID.rawValue: TestCredentials.primaryKeyBase64]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let privateFile = root.appendingPathComponent("receiver.json")
        try data.write(to: privateFile)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: privateFile.path)
        let loaded = try ReceiverCredentialStore(url: privateFile).load()
        XCTAssertEqual(loaded.activeKeyID, TestCredentials.primaryID)
        XCTAssertEqual(loaded.entries.count, 1)

        let exposedFile = root.appendingPathComponent("receiver-exposed.json")
        try data.write(to: exposedFile)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: exposedFile.path)
        XCTAssertThrowsError(try ReceiverCredentialStore(url: exposedFile).load()) {
            XCTAssertEqual($0 as? CredentialLoadError, .insecurePermissions)
        }
        XCTAssertThrowsError(try ReceiverCredentialStore(url: root.appendingPathComponent("missing.json")).load()) {
            XCTAssertEqual($0 as? CredentialLoadError, .missing)
        }
        let exposedDirectory = root.appendingPathComponent("exposed-directory")
        try FileManager.default.createDirectory(at: exposedDirectory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: exposedDirectory.path)
        let fileInExposedDirectory = exposedDirectory.appendingPathComponent("receiver.json")
        try data.write(to: fileInExposedDirectory)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: fileInExposedDirectory.path)
        XCTAssertThrowsError(try ReceiverCredentialStore(url: fileInExposedDirectory).load()) {
            XCTAssertEqual($0 as? CredentialLoadError, .insecurePermissions)
        }
    }

    func testCredentialDocumentRejectsInvalidKeyAndActiveIdentity() {
        let wrongLength = CredentialDocument(
            activeKeyID: TestCredentials.primaryID.rawValue,
            keys: [TestCredentials.primaryID.rawValue: "AAAA"]
        )
        XCTAssertThrowsError(try wrongLength.credentialSet())
        let missingActive = CredentialDocument(
            activeKeyID: TestCredentials.primaryID.rawValue,
            keys: [TestCredentials.otherID.rawValue: TestCredentials.otherKeyBase64]
        )
        XCTAssertThrowsError(try missingActive.credentialSet())
        let wrongVersion = CredentialDocument(
            formatVersion: 2,
            activeKeyID: TestCredentials.primaryID.rawValue,
            keys: [TestCredentials.primaryID.rawValue: TestCredentials.primaryKeyBase64]
        )
        XCTAssertThrowsError(try wrongVersion.credentialSet())
    }
}

final class ReleaseHygieneTests: XCTestCase {
    func testReleaseCheckAcceptsCleanSourceAndMacApp() throws {
        let fixture = try makeReleaseFixture()

        let result = try runReleaseCheck(root: fixture.root, macApp: fixture.macApp)

        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(result.output.contains("PASS source credential hygiene"))
        XCTAssertTrue(result.output.contains("PASS receiver artifact hygiene"))
    }

    func testReleaseCheckRejectsTrackedPrivateDeploymentWithoutDisclosingSecret() throws {
        let fixture = try makeReleaseFixture()
        let plist = fixture.root.appendingPathComponent("apps/iOS/ShabbyTouchpad/Generated/PrivateDeployment.plist")
        try track(plist, data: Data(TestCredentials.primaryKeyBase64.utf8), in: fixture)
        let backup = fixture.root.appendingPathComponent("backups/receiver-backup.json")
        try track(backup, data: Data(TestCredentials.primaryKeyBase64.utf8), in: fixture)

        let result = try runReleaseCheck(root: fixture.root, macApp: fixture.macApp)

        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("PrivateDeployment.plist: credential material must not be tracked"))
        XCTAssertTrue(result.output.contains("backups/receiver-backup.json: deployment output must not be tracked"))
        XCTAssertFalse(result.output.contains(TestCredentials.primaryKeyBase64))
    }

    func testReleaseCheckRejectsEveryFixtureAndArbitraryBase64KeyInProductionSource() throws {
        let fixture = try makeReleaseFixture()
        let leakedFixture = fixture.root.appendingPathComponent("Sources/ShabbyProtocol/LeakedFixture.swift")
        let leakedOtherFixture = fixture.root.appendingPathComponent("Sources/ShabbyProtocol/LeakedOtherFixture.swift")
        let leakedRawFixture = fixture.root.appendingPathComponent("Sources/ShabbyProtocol/LeakedRawFixture.swift")
        let leakedDifferentRawFixture = fixture.root.appendingPathComponent("Sources/ShabbyProtocol/LeakedDifferentRawFixture.swift")
        let leakedProductionKey = fixture.root.appendingPathComponent("Sources/ShabbyProtocol/LeakedRandom.swift")
        let arbitraryKey = Data((128..<160).map { UInt8($0) }).base64EncodedString()
        let otherRawKey = try XCTUnwrap(Data(base64Encoded: TestCredentials.otherKeyBase64))
        let differentRawKey = TestCredentials.differentKey.withUnsafeBytes { Data($0) }
        try track(leakedFixture, data: Data("let key = \"\(TestCredentials.primaryKeyBase64)\"\n".utf8), in: fixture)
        try track(leakedOtherFixture, data: Data("let key = \"\(TestCredentials.otherKeyBase64)\"\n".utf8), in: fixture)
        try track(leakedRawFixture, data: Data("let key = ".utf8) + otherRawKey, in: fixture)
        try track(leakedDifferentRawFixture, data: Data("let key = ".utf8) + differentRawKey, in: fixture)
        try track(leakedProductionKey, data: Data("let key = \"\(arbitraryKey)\"\n".utf8), in: fixture)

        let result = try runReleaseCheck(root: fixture.root, macApp: fixture.macApp)

        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("LeakedFixture.swift: contains a fixture PSK"))
        XCTAssertTrue(result.output.contains("LeakedOtherFixture.swift: contains a fixture PSK"))
        XCTAssertTrue(result.output.contains("LeakedRawFixture.swift: contains a fixture PSK"))
        XCTAssertTrue(result.output.contains("LeakedDifferentRawFixture.swift: contains a fixture PSK"))
        XCTAssertTrue(result.output.contains("LeakedRandom.swift: contains a base64 256-bit key"))
        XCTAssertFalse(result.output.contains(TestCredentials.primaryKeyBase64))
        XCTAssertFalse(result.output.contains(TestCredentials.otherKeyBase64))
        XCTAssertFalse(result.output.contains(arbitraryKey))
    }

    func testReleaseCheckAllowsCommittedFixtureKeysOnlyUnderTests() throws {
        let fixture = try makeReleaseFixture()
        let testFixture = fixture.root.appendingPathComponent("Tests/ShabbyProtocolTests/Fixture.swift")
        try track(testFixture, data: Data("let key = \"\(TestCredentials.primaryKeyBase64)\"\n".utf8), in: fixture)

        let result = try runReleaseCheck(root: fixture.root, macApp: fixture.macApp)

        XCTAssertEqual(result.status, 0, result.output)
    }

    func testReleaseCheckScansIndexedBlobRatherThanLaterWorkingTreeEdits() throws {
        let fixture = try makeReleaseFixture()
        let staged = fixture.root.appendingPathComponent("Sources/ShabbyProtocol/StagedLeak.swift")
        try track(staged, data: Data("let key = \"\(TestCredentials.primaryKeyBase64)\"\n".utf8), in: fixture)
        try Data("let key = \"cleaned only in working tree\"\n".utf8).write(to: staged)

        let result = try runReleaseCheck(root: fixture.root, macApp: fixture.macApp)

        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("StagedLeak.swift: contains a fixture PSK"))
        XCTAssertFalse(result.output.contains(TestCredentials.primaryKeyBase64))
    }

    func testReleaseCheckReadsFixtureDefinitionsFromIndexRatherThanWorkingTree() throws {
        let fixture = try makeReleaseFixture()
        let support = fixture.root.appendingPathComponent("Tests/ShabbyProtocolTests/TestSupport.swift")
        let staged = fixture.root.appendingPathComponent("Sources/ShabbyProtocol/StagedFixtureLeak.swift")
        try Data("enum TestCredentials {}\n".utf8).write(to: support)
        try track(staged, data: Data("let key = \"\(TestCredentials.primaryKeyBase64)\"\n".utf8), in: fixture)

        let result = try runReleaseCheck(root: fixture.root, macApp: fixture.macApp)

        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("StagedFixtureLeak.swift: contains a fixture PSK"))
        XCTAssertFalse(result.output.contains(TestCredentials.primaryKeyBase64))
    }

    func testReleaseCheckRejectsFixtureBytesOutsideTests() throws {
        let fixture = try makeReleaseFixture()
        let documentation = fixture.root.appendingPathComponent("docs/example.txt")
        let script = fixture.root.appendingPathComponent("scripts/example.swift")
        let differentRawKey = TestCredentials.differentKey.withUnsafeBytes { Data($0) }
        try track(documentation, data: Data("key: \(TestCredentials.otherKeyBase64)\n".utf8), in: fixture)
        try track(script, data: Data("let key = ".utf8) + differentRawKey, in: fixture)

        let result = try runReleaseCheck(root: fixture.root, macApp: fixture.macApp)

        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("docs/example.txt: contains a fixture PSK"))
        XCTAssertTrue(result.output.contains("scripts/example.swift: contains a fixture PSK"))
        XCTAssertFalse(result.output.contains(TestCredentials.primaryKeyBase64))
        XCTAssertFalse(result.output.contains(TestCredentials.otherKeyBase64))
    }

    func testReleaseCheckRejectsEmbeddedCredentialResourcesAndTestKeyInMacApp() throws {
        let fixture = try makeReleaseFixture()
        let resources = fixture.macApp.appendingPathComponent("Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data("public placeholder".utf8).write(to: resources.appendingPathComponent("receiver.json"))
        let executable = fixture.macApp.appendingPathComponent("Contents/MacOS/ShabbyTouchpadMac")
        let rawFixtureKey = try XCTUnwrap(Data(base64Encoded: TestCredentials.primaryKeyBase64))
        var executableData = try Data(contentsOf: executable)
        executableData.append(rawFixtureKey)
        executableData.append(Data(TestCredentials.primaryKeyBase64.utf8))
        try executableData.write(to: executable)

        let result = try runReleaseCheck(root: fixture.root, macApp: fixture.macApp)

        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("receiver.json: embedded credential resource is forbidden"))
        XCTAssertTrue(result.output.contains("ShabbyTouchpadMac: contains a fixture PSK"))
        XCTAssertFalse(result.output.contains(TestCredentials.primaryKeyBase64))
    }

    func testReleaseCheckIgnoresRawFixtureBytesInMachOBinaryAndSignatureHashes() throws {
        let fixture = try makeReleaseFixture()
        let executable = fixture.macApp.appendingPathComponent("Contents/MacOS/ShabbyTouchpadMac")
        let signatureDirectory = fixture.macApp.appendingPathComponent("Contents/_CodeSignature")
        try FileManager.default.createDirectory(at: signatureDirectory, withIntermediateDirectories: true)
        let arbitraryHash = Data((128..<160).map { UInt8($0) }).base64EncodedString()
        try Data("<hash>\(arbitraryHash)</hash>".utf8).write(to: signatureDirectory.appendingPathComponent("CodeResources"))
        var executableData = try Data(contentsOf: executable)
        executableData.append(try XCTUnwrap(Data(base64Encoded: TestCredentials.primaryKeyBase64)))
        try executableData.write(to: executable)

        let result = try runReleaseCheck(root: fixture.root, macApp: fixture.macApp)

        XCTAssertEqual(result.status, 0, result.output)
    }

    private struct ReleaseFixture {
        let root: URL
        let macApp: URL
    }

    private var fixtureRoots: [URL] = []

    override func tearDownWithError() throws {
        for root in fixtureRoots where FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.trashItem(at: root, resultingItemURL: nil)
        }
        fixtureRoots.removeAll()
        try super.tearDownWithError()
    }

    private func makeReleaseFixture() throws -> ReleaseFixture {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("tmp/tests/release-hygiene-\(UUID().uuidString)")
        fixtureRoots.append(root)
        let sources = root.appendingPathComponent("Sources/ShabbyProtocol")
        let macApp = root.appendingPathComponent("Artifacts/ShabbyTouchpadMac.app")
        let executableDirectory = macApp.appendingPathComponent("Contents/MacOS")
        let fixtureSources = root.appendingPathComponent("Tests/ShabbyProtocolTests")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fixtureSources, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: executableDirectory, withIntermediateDirectories: true)
        try Data("public enum Placeholder {}\n".utf8).write(to: sources.appendingPathComponent("Placeholder.swift"))
        try Data("not a credential".utf8).write(to: executableDirectory.appendingPathComponent("ShabbyTouchpadMac"))
        let support = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Tests/ShabbyProtocolTests/TestSupport.swift")
        try FileManager.default.copyItem(at: support, to: fixtureSources.appendingPathComponent("TestSupport.swift"))
        try runGit(["init", "--quiet"], in: root)
        try runGit(["add", "Sources/ShabbyProtocol/Placeholder.swift", "Tests/ShabbyProtocolTests/TestSupport.swift"], in: root)
        return ReleaseFixture(root: root, macApp: macApp)
    }

    private func track(_ file: URL, data: Data, in fixture: ReleaseFixture) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: file)
        try runGit(["add", "--", file.path.replacingOccurrences(of: fixture.root.path + "/", with: "")], in: fixture.root)
    }

    private func runGit(_ arguments: [String], in directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    private func runReleaseCheck(root: URL, macApp: URL) throws -> (status: Int32, output: String) {
        let script = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("scripts/verify-release.sh")
        let process = Process()
        let output = Pipe()
        process.executableURL = script
        process.arguments = ["--root", root.path, "--mac-app", macApp.path]
        process.standardOutput = output
        process.standardError = output
        try process.run()
        process.waitUntilExit()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (process.terminationStatus, text)
    }
}
