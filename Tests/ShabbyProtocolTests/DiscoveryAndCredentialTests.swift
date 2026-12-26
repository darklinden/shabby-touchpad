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
