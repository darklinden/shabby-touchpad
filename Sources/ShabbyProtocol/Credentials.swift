import Foundation

public enum CredentialError: Error, Equatable, Sendable {
    case invalidKeyID
    case invalidKeyLength(Int)
    case duplicateKeyID(KeyID)
    case activeKeyMissing(KeyID)
}

public struct KeyID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(_ rawValue: String) throws {
        let bytes = Array(rawValue.utf8)
        let isLowercaseHex = bytes.allSatisfy { byte in
            (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102)
        }
        guard bytes.count == 32, isLowercaseHex else {
            throw CredentialError.invalidKeyID
        }
        self.rawValue = rawValue
    }

    public var description: String { rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        do {
            try self.init(value)
        } catch {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid public key identifier")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public struct PreSharedKey: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public static let byteCount = 32
    private var storage: [UInt8]

    public init(bytes: [UInt8]) throws {
        guard bytes.count == Self.byteCount else {
            throw CredentialError.invalidKeyLength(bytes.count)
        }
        storage = bytes
    }

    public init(base64Encoded string: String) throws {
        guard let data = Data(base64Encoded: string) else {
            throw CredentialError.invalidKeyLength(0)
        }
        try self.init(bytes: Array(data))
    }

    public var description: String { "<redacted pre-shared key>" }
    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: EmptyCollection<(label: String?, value: Any)>())
    }

    public func withUnsafeBytes<Result>(_ body: (UnsafeRawBufferPointer) throws -> Result) rethrows -> Result {
        try storage.withUnsafeBytes(body)
    }
}

public struct Credential: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let keyID: KeyID
    public let key: PreSharedKey

    public init(keyID: KeyID, key: PreSharedKey) {
        self.keyID = keyID
        self.key = key
    }

    public var description: String { "Credential(keyID: \(keyID), key: <redacted>)" }
    public var debugDescription: String { description }
}

public struct CredentialSet: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public static let empty: CredentialSet = {
        do {
            return try CredentialSet(entries: [], activeKeyID: nil)
        } catch {
            fatalError("an empty credential set is valid")
        }
    }()

    private var keys: [KeyID: PreSharedKey]
    public private(set) var activeKeyID: KeyID?

    public init(entries: [Credential], activeKeyID: KeyID? = nil) throws {
        var keys: [KeyID: PreSharedKey] = [:]
        for entry in entries {
            guard keys[entry.keyID] == nil else {
                throw CredentialError.duplicateKeyID(entry.keyID)
            }
            keys[entry.keyID] = entry.key
        }
        if let activeKeyID, keys[activeKeyID] == nil {
            throw CredentialError.activeKeyMissing(activeKeyID)
        }
        self.keys = keys
        self.activeKeyID = activeKeyID
    }

    public var isEmpty: Bool { keys.isEmpty }

    public var entries: [Credential] {
        keys.keys.sorted { $0.rawValue < $1.rawValue }.compactMap { keyID in
            keys[keyID].map { Credential(keyID: keyID, key: $0) }
        }
    }

    public var activeCredential: Credential? {
        guard let activeKeyID, let key = keys[activeKeyID] else { return nil }
        return Credential(keyID: activeKeyID, key: key)
    }

    public func matching(keyID: KeyID) -> Credential? {
        keys[keyID].map { Credential(keyID: keyID, key: $0) }
    }

    public var description: String {
        let enabled = entries.map(\.keyID.rawValue).joined(separator: ",")
        let active = activeKeyID?.rawValue ?? "none"
        return "CredentialSet(enabledKeyIDs: [\(enabled)], activeKeyID: \(active))"
    }

    public var debugDescription: String { description }
}
