import Foundation
import ShabbyTouchpadDomain

enum PointerMovePayload {
    static let byteCount = 16
    static let maximumComponentMagnitude = 1_000_000.0

    static func encode(_ delta: PointerDelta) -> Data? {
        guard delta.isFinite,
              abs(delta.dx) <= maximumComponentMagnitude,
              abs(delta.dy) <= maximumComponentMagnitude else {
            return nil
        }
        var payload = Data()
        payload.reserveCapacity(byteCount)
        payload.appendBigEndian(delta.dx.bitPattern)
        payload.appendBigEndian(delta.dy.bitPattern)
        return payload
    }

    static func decode(_ payload: Data) throws -> PointerDelta {
        guard payload.count == byteCount else {
            throw SessionError.malformedFrame
        }
        let dx = Double(bitPattern: payload.readBigEndianUInt64(at: payload.startIndex))
        let dy = Double(bitPattern: payload.readBigEndianUInt64(at: payload.startIndex + 8))
        let delta = PointerDelta(dx: dx, dy: dy)
        guard delta.isFinite,
              abs(dx) <= maximumComponentMagnitude,
              abs(dy) <= maximumComponentMagnitude else {
            throw SessionError.malformedFrame
        }
        return delta
    }
}

enum PointerClickPayload {
    static let byteCount = 1

    static func encode(_ count: PointerClickCount) -> Data {
        Data([count.rawValue])
    }

    static func decode(_ payload: Data) throws -> PointerClickCount {
        guard payload.count == byteCount,
              let count = PointerClickCount(rawValue: payload[payload.startIndex]) else {
            throw SessionError.malformedFrame
        }
        return count
    }
}

enum ScrollPayload {
    static let byteCount = 16
    static let maximumComponentMagnitude = 1_000_000.0

    static func encode(_ delta: ScrollDelta) -> Data? {
        guard delta.isFinite,
              abs(delta.dx) <= maximumComponentMagnitude,
              abs(delta.dy) <= maximumComponentMagnitude else {
            return nil
        }
        var payload = Data()
        payload.reserveCapacity(byteCount)
        payload.appendBigEndian(delta.dx.bitPattern)
        payload.appendBigEndian(delta.dy.bitPattern)
        return payload
    }

    static func decode(_ payload: Data) throws -> ScrollDelta {
        guard payload.count == byteCount else {
            throw SessionError.malformedFrame
        }
        let dx = Double(bitPattern: payload.readBigEndianUInt64(at: payload.startIndex))
        let dy = Double(bitPattern: payload.readBigEndianUInt64(at: payload.startIndex + 8))
        let delta = ScrollDelta(dx: dx, dy: dy)
        guard delta.isFinite,
              abs(dx) <= maximumComponentMagnitude,
              abs(dy) <= maximumComponentMagnitude else {
            throw SessionError.malformedFrame
        }
        return delta
    }
}
