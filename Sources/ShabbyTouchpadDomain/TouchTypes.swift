import Foundation

public struct TouchPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct PointerDelta: Equatable, Sendable {
    public static let zero = PointerDelta(dx: 0, dy: 0)

    public var dx: Double
    public var dy: Double

    public init(dx: Double, dy: Double) {
        self.dx = dx
        self.dy = dy
    }

    public var isFinite: Bool {
        dx.isFinite && dy.isFinite
    }
}

public struct TouchIdentifier: Hashable, Sendable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }
}

public enum TouchPhase: Equatable, Sendable {
    case began
    case moved
    case ended
    case cancelled
}

public struct TouchSample: Equatable, Sendable {
    public let identifier: TouchIdentifier
    public let phase: TouchPhase
    public let location: TouchPoint
    public let timestamp: TimeInterval

    public init(identifier: TouchIdentifier, phase: TouchPhase, location: TouchPoint, timestamp: TimeInterval) {
        self.identifier = identifier
        self.phase = phase
        self.location = location
        self.timestamp = timestamp
    }
}

public enum PointerClickCount: UInt8, Equatable, Sendable {
    case single = 1
    case double = 2
}

public enum TouchpadEffect: Equatable, Sendable {
    case dragStarted
    case pointerMoved(PointerDelta)
    case leftClick(PointerClickCount)
    case rightClick
    case scroll(ScrollDelta)
    case dragEnded
}

public struct ScrollDelta: Equatable, Sendable {
    public static let zero = ScrollDelta(dx: 0, dy: 0)

    public var dx: Double
    public var dy: Double

    public init(dx: Double, dy: Double) {
        self.dx = dx
        self.dy = dy
    }

    public var isFinite: Bool {
        dx.isFinite && dy.isFinite
    }
}

public struct PointerPixelDelta: Equatable, Sendable {
    public static let zero = PointerPixelDelta(dx: 0, dy: 0)

    public let dx: Int
    public let dy: Int

    public init(dx: Int, dy: Int) {
        self.dx = dx
        self.dy = dy
    }

    public var isZero: Bool {
        dx == 0 && dy == 0
    }
}

public struct ScrollPixelDelta: Equatable, Sendable {
    public static let zero = ScrollPixelDelta(dx: 0, dy: 0)

    public let dx: Int
    public let dy: Int

    public init(dx: Int, dy: Int) {
        self.dx = dx
        self.dy = dy
    }

    public var isZero: Bool {
        dx == 0 && dy == 0
    }
}
