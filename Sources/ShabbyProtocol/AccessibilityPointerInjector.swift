#if os(macOS)
import ApplicationServices
import CoreGraphics
import Foundation
import ShabbyTouchpadDomain

public final class AccessibilityPointerInjector: PointerInjecting {
    public init() {}

    private var isLeftButtonHeld = false

    public var availability: PointerInjectionAvailability {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
            return .unavailable(.permissionDenied)
        }
        return .available
    }

    @discardableResult
    public static func requestAuthorization(prompt: Bool = true) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    public func injectPointerMove(_ delta: PointerPixelDelta) throws {
        guard availability == .available else {
            throw PointerInjectionFailure.permissionDenied
        }
        guard !delta.isZero else {
            return
        }
        guard let current = CGEvent(source: nil)?.location else {
            throw PointerInjectionFailure.eventCreationFailed
        }
        let target = CGPoint(
            x: current.x + CGFloat(delta.dx),
            y: current.y + CGFloat(delta.dy)
        )
        guard let clampedTarget = Self.clampedPointerTarget(
            target,
            in: Self.activeDisplayBounds(),
            from: current
        ) else {
            throw PointerInjectionFailure.systemRejected
        }
        let applied = CGPoint(
            x: clampedTarget.x - current.x,
            y: clampedTarget.y - current.y
        )
        let eventType: CGEventType = isLeftButtonHeld ? .leftMouseDragged : .mouseMoved
        guard let event = CGEvent(
            mouseEventSource: CGEventSource(stateID: .hidSystemState),
            mouseType: eventType,
            mouseCursorPosition: clampedTarget,
            mouseButton: .left
        ) else {
            throw PointerInjectionFailure.eventCreationFailed
        }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(applied.x.rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(applied.y.rounded()))
        event.setIntegerValueField(.mouseEventButtonNumber, value: 0)
        event.setIntegerValueField(.mouseEventClickState, value: isLeftButtonHeld ? 1 : 0)
        event.setDoubleValueField(.scrollWheelEventDeltaAxis1, value: 0)
        event.setDoubleValueField(.scrollWheelEventDeltaAxis2, value: 0)
        event.setDoubleValueField(.scrollWheelEventDeltaAxis3, value: 0)
        event.post(tap: .cghidEventTap)
        if hypot(applied.x, applied.y) >= 0.01,
           !Self.waitForCursorToMove(from: current, timeout: 0.05) {
            throw PointerInjectionFailure.systemRejected
        }
    }

    public func injectLeftButtonDown(_ count: PointerClickCount) throws {
        try injectLeftButton(.leftMouseDown, count: count)
        isLeftButtonHeld = true
    }

    public func injectLeftButtonUp(_ count: PointerClickCount) throws {
        try injectLeftButton(.leftMouseUp, count: count)
        isLeftButtonHeld = false
    }

    public func injectRightButtonDown() throws {
        try injectRightButton(.rightMouseDown)
    }

    public func injectRightButtonUp() throws {
        try injectRightButton(.rightMouseUp)
    }

    public func injectScroll(_ delta: ScrollPixelDelta) throws {
        guard availability == .available else {
            throw PointerInjectionFailure.permissionDenied
        }
        guard !delta.isZero else {
            return
        }
        let vertical = Int32(clamping: delta.dy)
        let horizontal = Int32(clamping: delta.dx)
        guard let event = CGEvent(
            scrollWheelEvent2Source: CGEventSource(stateID: .hidSystemState),
            units: .pixel,
            wheelCount: 2,
            wheel1: vertical,
            wheel2: horizontal,
            wheel3: 0
        ) else {
            throw PointerInjectionFailure.eventCreationFailed
        }
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(vertical))
        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(horizontal))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(vertical))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(horizontal))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(vertical))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(horizontal))
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.post(tap: .cghidEventTap)
    }

    private func injectRightButton(_ type: CGEventType) throws {
        guard availability == .available else {
            throw PointerInjectionFailure.permissionDenied
        }
        guard let current = CGEvent(source: nil)?.location else {
            throw PointerInjectionFailure.eventCreationFailed
        }
        guard let event = CGEvent(
            mouseEventSource: CGEventSource(stateID: .hidSystemState),
            mouseType: type,
            mouseCursorPosition: current,
            mouseButton: .right
        ) else {
            throw PointerInjectionFailure.eventCreationFailed
        }
        event.setIntegerValueField(.mouseEventButtonNumber, value: 1)
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.post(tap: .cghidEventTap)
        if type == .rightMouseUp, !Self.waitForButtonRelease(.right, timeout: 0.05) {
            throw PointerInjectionFailure.systemRejected
        }
    }

    private func injectLeftButton(_ type: CGEventType, count: PointerClickCount) throws {
        guard availability == .available else {
            throw PointerInjectionFailure.permissionDenied
        }
        guard let current = CGEvent(source: nil)?.location else {
            throw PointerInjectionFailure.eventCreationFailed
        }
        guard let event = CGEvent(
            mouseEventSource: CGEventSource(stateID: .hidSystemState),
            mouseType: type,
            mouseCursorPosition: current,
            mouseButton: .left
        ) else {
            throw PointerInjectionFailure.eventCreationFailed
        }
        event.setIntegerValueField(.mouseEventButtonNumber, value: 0)
        event.setIntegerValueField(.mouseEventClickState, value: Int64(count.rawValue))
        event.post(tap: .cghidEventTap)
        if type == .leftMouseUp, !Self.waitForButtonRelease(.left, timeout: 0.05) {
            throw PointerInjectionFailure.systemRejected
        }
    }

    private static func waitForButtonRelease(_ button: CGMouseButton, timeout: TimeInterval) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if !CGEventSource.buttonState(.combinedSessionState, button: button) {
                return true
            }
            usleep(250)
        }
        return !CGEventSource.buttonState(.combinedSessionState, button: button)
    }

    private static func waitForCursorToMove(from origin: CGPoint, timeout: TimeInterval) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let location = CGEvent(source: nil)?.location, location != origin {
                return true
            }
            usleep(250)
        }
        if let location = CGEvent(source: nil)?.location, location != origin {
            return true
        }
        return false
    }

    static func clampedPointerTarget(
        _ proposed: CGPoint,
        in displays: [CGRect],
        from current: CGPoint? = nil
    ) -> CGPoint? {
        guard proposed.x.isFinite, proposed.y.isFinite else {
            return nil
        }
        let usableDisplays = displays.map(\.standardized).filter {
            $0.width >= 1 && $0.height >= 1
        }
        guard !usableDisplays.isEmpty else {
            return nil
        }
        for bounds in usableDisplays {
            let candidate = clamped(proposed, to: bounds)
            if candidate == proposed {
                return candidate
            }
        }
        if let current, current.x.isFinite, current.y.isFinite {
            if let reached = lastIntersectedDisplay(from: current, to: proposed, in: usableDisplays) {
                return clamped(proposed, to: reached)
            }
            if let nearest = nearestDisplay(to: current, in: usableDisplays) {
                return clamped(proposed, to: nearest)
            }
        }
        return nearestDisplay(to: proposed, in: usableDisplays).map {
            clamped(proposed, to: $0)
        }
    }

    private static func clamped(_ point: CGPoint, to bounds: CGRect) -> CGPoint {
        CGPoint(
            x: min(max(point.x, bounds.minX), bounds.maxX - 1),
            y: min(max(point.y, bounds.minY), bounds.maxY - 1)
        )
    }

    private static func lastIntersectedDisplay(
        from start: CGPoint,
        to end: CGPoint,
        in displays: [CGRect]
    ) -> CGRect? {
        var lastDisplay: CGRect?
        var latestExit = -CGFloat.infinity
        for bounds in displays {
            guard let interval = intersectionInterval(from: start, to: end, in: bounds) else {
                continue
            }
            if lastDisplay == nil || interval.exit > latestExit {
                lastDisplay = bounds
                latestExit = interval.exit
            }
        }
        return lastDisplay
    }

    private static func intersectionInterval(
        from start: CGPoint,
        to end: CGPoint,
        in bounds: CGRect
    ) -> (entry: CGFloat, exit: CGFloat)? {
        let visible = CGRect(
            x: bounds.minX,
            y: bounds.minY,
            width: bounds.width - 1,
            height: bounds.height - 1
        )
        let deltaX = end.x - start.x
        let deltaY = end.y - start.y
        var entry: CGFloat = 0
        var exit: CGFloat = 1
        let axes: [(origin: CGFloat, delta: CGFloat, minimum: CGFloat, maximum: CGFloat)] = [
            (start.x, deltaX, visible.minX, visible.maxX),
            (start.y, deltaY, visible.minY, visible.maxY)
        ]
        for axis in axes {
            if axis.delta == 0 {
                if axis.origin < axis.minimum || axis.origin > axis.maximum {
                    return nil
                }
                continue
            }
            let first = (axis.minimum - axis.origin) / axis.delta
            let second = (axis.maximum - axis.origin) / axis.delta
            entry = max(entry, min(first, second))
            exit = min(exit, max(first, second))
            if entry > exit {
                return nil
            }
        }
        return entry <= exit ? (entry, exit) : nil
    }

    private static func nearestDisplay(to point: CGPoint, in displays: [CGRect]) -> CGRect? {
        var nearest: CGRect?
        var nearestDistance = CGFloat.infinity
        for bounds in displays {
            let candidate = clamped(point, to: bounds)
            let distanceX = candidate.x - point.x
            let distanceY = candidate.y - point.y
            let distance = distanceX * distanceX + distanceY * distanceY
            if nearest == nil || distance < nearestDistance {
                nearest = bounds
                nearestDistance = distance
            }
        }
        return nearest
    }

    private static func activeDisplayBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else {
            return []
        }
        return displays.prefix(Int(count)).map(CGDisplayBounds)
    }
}
#endif
