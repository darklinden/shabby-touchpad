import Foundation

public struct ReceiverAdvertisement: Equatable, Sendable {
    public let serviceName: String
    public let port: UInt16
    public let protocolVersion: Int
    public let keyID: KeyID

    public init(serviceName: String, port: UInt16, protocolVersion: Int = Int(TouchpadProtocol.version), keyID: KeyID) {
        self.serviceName = serviceName
        self.port = port
        self.protocolVersion = protocolVersion
        self.keyID = keyID
    }
}

public struct DiscoveredReceiver: Equatable, Sendable {
    public let name: String
    public let hostName: String
    public let port: UInt16
    public let protocolVersion: Int
    public let keyID: KeyID

    public init(name: String, hostName: String, port: UInt16, protocolVersion: Int, keyID: KeyID) {
        self.name = name
        self.hostName = hostName
        self.port = port
        self.protocolVersion = protocolVersion
        self.keyID = keyID
    }
}

public struct RejectedAdvertisement: Equatable, Sendable {
    public let name: String
    public let reason: String
}

public struct DiscoverySnapshot: Equatable, Sendable {
    public var candidates: [DiscoveredReceiver] = []
    public var rejected: [RejectedAdvertisement] = []

    public init() {}
}

public enum BonjourTXTRecord {
    public static func encode(version: UInt8 = TouchpadProtocol.version, keyID: KeyID) -> Data {
        let entries = ["kid=\(keyID.rawValue)", "v=\(version)"]
        var data = Data()
        for entry in entries {
            let bytes = Array(entry.utf8)
            data.append(UInt8(bytes.count))
            data.append(contentsOf: bytes)
        }
        return data
    }

    public static func decode(_ data: Data) throws -> (version: UInt8, keyID: KeyID) {
        var fields: [String: String] = [:]
        let bytes = Array(data)
        var index = 0
        while index < bytes.count {
            let length = Int(bytes[index])
            index += 1
            guard index + length <= bytes.count else {
                throw SessionError.malformedFrame
            }
            let entry = Data(bytes[index..<(index + length)])
            index += length
            guard let text = String(data: entry, encoding: .utf8),
                  let separator = text.firstIndex(of: "=") else {
                throw SessionError.malformedFrame
            }
            let key = String(text[..<separator]).lowercased()
            let value = String(text[text.index(after: separator)...])
            guard fields[key] == nil else {
                throw SessionError.malformedFrame
            }
            fields[key] = value
        }
        guard let versionString = fields["v"],
              let version = UInt8(versionString),
              let identity = fields["kid"],
              let keyID = try? KeyID(identity) else {
            throw SessionError.malformedFrame
        }
        return (version, keyID)
    }
}

extension KeyID {
    public var redactedPrefix: String {
        String(rawValue.prefix(8))
    }
}
