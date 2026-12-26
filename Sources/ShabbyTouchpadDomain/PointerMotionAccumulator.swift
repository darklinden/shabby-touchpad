import Foundation

public struct PointerMotionAccumulator: Equatable, Sendable {
    private var residualX = 0.0
    private var residualY = 0.0

    public init() {}

    public mutating func consume(_ delta: PointerDelta) -> PointerPixelDelta {
        guard delta.isFinite else {
            return .zero
        }
        let accumulatedX = residualX + delta.dx
        let accumulatedY = residualY + delta.dy
        let roundedX = floor(accumulatedX + 0.5)
        let roundedY = floor(accumulatedY + 0.5)
        guard let pixelsX = Int(exactly: roundedX),
              let pixelsY = Int(exactly: roundedY) else {
            reset()
            return .zero
        }
        residualX = accumulatedX - Double(pixelsX)
        residualY = accumulatedY - Double(pixelsY)
        return PointerPixelDelta(dx: pixelsX, dy: pixelsY)
    }

    public mutating func reset() {
        residualX = 0
        residualY = 0
    }
}

public struct ScrollMotionAccumulator: Equatable, Sendable {
    private var residualX = 0.0
    private var residualY = 0.0

    public init() {}

    public mutating func consume(_ delta: ScrollDelta) -> ScrollPixelDelta {
        guard delta.isFinite else {
            return .zero
        }
        let accumulatedX = residualX + delta.dx
        let accumulatedY = residualY + delta.dy
        let roundedX = floor(accumulatedX + 0.5)
        let roundedY = floor(accumulatedY + 0.5)
        guard let pixelsX = Int(exactly: roundedX),
              let pixelsY = Int(exactly: roundedY) else {
            reset()
            return .zero
        }
        residualX = accumulatedX - Double(pixelsX)
        residualY = accumulatedY - Double(pixelsY)
        return ScrollPixelDelta(dx: pixelsX, dy: pixelsY)
    }

    public mutating func reset() {
        residualX = 0
        residualY = 0
    }
}
