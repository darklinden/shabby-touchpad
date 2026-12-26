import Foundation

public enum CredentialLoadError: Error, Equatable, Sendable {
    case missing
    case insecurePermissions
    case unreadable
    case malformed
    case invalidCredential
}

public struct CredentialDocument: Decodable, CustomStringConvertible, CustomDebugStringConvertible {
    public let formatVersion: Int
    public let activeKeyID: String
    public let keys: [String: String]

    public init(formatVersion: Int = 1, activeKeyID: String, keys: [String: String]) {
        self.formatVersion = formatVersion
        self.activeKeyID = activeKeyID
        self.keys = keys
    }

    public var description: String {
        "CredentialDocument(formatVersion: \(formatVersion), activeKeyID: \(activeKeyID), keys: <redacted>)"
    }

    public var debugDescription: String { description }

    public func credentialSet() throws -> CredentialSet {
        guard formatVersion == 1 else { throw CredentialLoadError.malformed }
        guard let active = try? KeyID(activeKeyID), keys[activeKeyID] != nil else {
            throw CredentialLoadError.invalidCredential
        }
        var entries: [Credential] = []
        for (identity, encodedKey) in keys {
            guard let keyID = try? KeyID(identity),
                  let key = try? PreSharedKey(base64Encoded: encodedKey) else {
                throw CredentialLoadError.invalidCredential
            }
            entries.append(Credential(keyID: keyID, key: key))
        }
        do {
            return try CredentialSet(entries: entries, activeKeyID: active)
        } catch {
            throw CredentialLoadError.invalidCredential
        }
    }
}

public struct ReceiverCredentialStore {
    public let url: URL

    public init(url: URL = ReceiverCredentialStore.defaultURL) {
        self.url = url
    }

    public static var defaultURL: URL {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ShabbyTouchpadMac/receiver.json")
        #else
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/ShabbyTouchpadMac/receiver.json")
        #endif
    }

    public func load() throws -> CredentialSet {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else {
            throw CredentialLoadError.missing
        }
        let directory = url.deletingLastPathComponent()
        guard let directoryAttributes = try? manager.attributesOfItem(atPath: directory.path),
              let directoryType = directoryAttributes[.type] as? FileAttributeType,
              directoryType == .typeDirectory,
              let directoryPermissions = directoryAttributes[.posixPermissions] as? NSNumber else {
            throw CredentialLoadError.unreadable
        }
        guard directoryPermissions.intValue & 0o077 == 0 else {
            throw CredentialLoadError.insecurePermissions
        }
        guard let attributes = try? manager.attributesOfItem(atPath: url.path),
              let fileType = attributes[.type] as? FileAttributeType,
              fileType == .typeRegular,
              let permissions = attributes[.posixPermissions] as? NSNumber else {
            throw CredentialLoadError.unreadable
        }
        guard permissions.intValue & 0o077 == 0 else {
            throw CredentialLoadError.insecurePermissions
        }
        guard let data = try? Data(contentsOf: url) else {
            throw CredentialLoadError.unreadable
        }
        guard let document = try? JSONDecoder().decode(CredentialDocument.self, from: data) else {
            throw CredentialLoadError.malformed
        }
        return try document.credentialSet()
    }
}

public enum PrivateDeploymentBundle {
    public static let resourceName = "PrivateDeployment"

    public static func load(from bundle: Bundle) throws -> CredentialSet {
        guard let url = bundle.url(forResource: resourceName, withExtension: "plist", subdirectory: "Generated")
                ?? bundle.url(forResource: resourceName, withExtension: "plist") else {
            throw CredentialLoadError.missing
        }
        guard let data = try? Data(contentsOf: url),
              let properties = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let version = properties["formatVersion"] as? Int,
              let active = properties["activeKeyID"] as? String,
              let keys = properties["keys"] as? [String: String] else {
            throw CredentialLoadError.malformed
        }
        return try CredentialDocument(formatVersion: version, activeKeyID: active, keys: keys).credentialSet()
    }
}
