#if os(macOS)
import ApplicationServices
import CoreGraphics
import Foundation
import ShabbyTouchpadDomain

public final class AccessibilityPointerInjector: PointerInjecting {
    public init() {}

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
        guard let event = CGEvent(
            mouseEventSource: CGEventSource(stateID: .hidSystemState),
            mouseType: .mouseMoved,
            mouseCursorPosition: target,
            mouseButton: .left
        ) else {
            throw PointerInjectionFailure.eventCreationFailed
        }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(delta.dx))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(delta.dy))
        event.setIntegerValueField(.mouseEventButtonNumber, value: 0)
        event.setIntegerValueField(.mouseEventClickState, value: 0)
        event.setDoubleValueField(.scrollWheelEventDeltaAxis1, value: 0)
        event.setDoubleValueField(.scrollWheelEventDeltaAxis2, value: 0)
        event.setDoubleValueField(.scrollWheelEventDeltaAxis3, value: 0)
        event.post(tap: .cghidEventTap)
        if Self.isInsideActiveDisplay(target),
           !Self.waitForCursorToMove(from: current, timeout: 0.05) {
            throw PointerInjectionFailure.systemRejected
        }
    }

    public func injectLeftButtonDown(_ count: PointerClickCount) throws {
        try injectLeftButton(.leftMouseDown, count: count)
    }

    public func injectLeftButtonUp(_ count: PointerClickCount) throws {
        try injectLeftButton(.leftMouseUp, count: count)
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
        if type == .leftMouseUp, !Self.waitForLeftButtonRelease(timeout: 0.05) {
            throw PointerInjectionFailure.systemRejected
        }
    }

    private static func waitForLeftButtonRelease(timeout: TimeInterval) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if !CGEventSource.buttonState(.combinedSessionState, button: .left) {
                return true
            }
            usleep(250)
        }
        return !CGEventSource.buttonState(.combinedSessionState, button: .left)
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

    private static func isInsideActiveDisplay(_ point: CGPoint) -> Bool {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return false
        }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else {
            return false
        }
        return displays.prefix(Int(count)).contains { display in
            let bounds = CGDisplayBounds(display)
            return point.x >= bounds.minX
                && point.x < bounds.maxX
                && point.y >= bounds.minY
                && point.y < bounds.maxY
        }
    }
}
#endif
