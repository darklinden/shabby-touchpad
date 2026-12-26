import Foundation

public enum TouchpadProtocol {
    public static let version: UInt8 = 1
    public static let alpn = "shabby-touchpad/1"
    public static let bonjourServiceType = "_shabby-touchpad._tcp"
    public static let preferredPort: UInt16 = 56767
}

public enum WireMessageType: UInt8, Sendable {
    case clientHello = 1
    case serverHello = 2
    case ping = 3
    case pong = 4
    case pointerMove = 5
    case leftClick = 6
    case rightClick = 7
    case scroll = 8
    case dragStart = 9
    case dragEnd = 10
}

public struct WireEnvelope: Equatable, Sendable {
    public static let headerSize = 10
    public static let maximumFrameSize = 256
    public let version: UInt8
    public let type: UInt8
    public let sequence: UInt64
    public let payload: Data

    public init(version: UInt8 = TouchpadProtocol.version, type: WireMessageType, sequence: UInt64, payload: Data) {
        self.version = version
        self.type = type.rawValue
        self.sequence = sequence
        self.payload = payload
    }

    public init(version: UInt8, type: UInt8, sequence: UInt64, payload: Data) {
        self.version = version
        self.type = type
        self.sequence = sequence
        self.payload = payload
    }

    public func encoded() throws -> Data {
        let frameSize = Self.headerSize + payload.count
        guard frameSize <= Self.maximumFrameSize else {
            throw SessionError.malformedFrame
        }
        var bytes = Data()
        bytes.reserveCapacity(4 + frameSize)
        bytes.appendBigEndian(UInt32(frameSize))
        bytes.append(version)
        bytes.append(type)
        bytes.appendBigEndian(sequence)
        bytes.append(payload)
        return bytes
    }
}

public struct FrameDecoder {
    private var buffer: [UInt8] = []

    public init() {}

    public mutating func append(_ bytes: Data) throws {
        guard buffer.count + bytes.count <= WireEnvelope.maximumFrameSize * 64 else {
            throw SessionError.malformedFrame
        }
        buffer.append(contentsOf: bytes)
    }

    public mutating func next() throws -> WireEnvelope? {
        guard buffer.count >= 4 else { return nil }
        let frameSize = Int(buffer[0..<4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        guard frameSize >= WireEnvelope.headerSize, frameSize <= WireEnvelope.maximumFrameSize else {
            throw SessionError.malformedFrame
        }
        guard buffer.count >= 4 + frameSize else { return nil }
        let version = buffer[4]
        let type = buffer[5]
        let sequence = buffer[6..<14].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let payload = Data(buffer[14..<(4 + frameSize)])
        buffer.removeFirst(4 + frameSize)
        return WireEnvelope(version: version, type: type, sequence: sequence, payload: payload)
    }
}

extension Data {
    mutating func appendBigEndian(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value))
    }

    mutating func appendBigEndian(_ value: UInt32) {
        for shift in stride(from: 24, through: 0, by: -8) {
            append(UInt8(truncatingIfNeeded: value >> shift))
        }
    }

    mutating func appendBigEndian(_ value: UInt64) {
        for shift in stride(from: 56, through: 0, by: -8) {
            append(UInt8(truncatingIfNeeded: value >> shift))
        }
    }

    func readBigEndianUInt32(at offset: Int) -> UInt32 {
        let start = startIndex + offset
        return self[start..<(start + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    func readBigEndianUInt64(at offset: Int) -> UInt64 {
        let start = startIndex + offset
        return self[start..<(start + 8)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }
}
