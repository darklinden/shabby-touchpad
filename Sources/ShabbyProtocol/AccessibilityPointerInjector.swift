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
        let eventType: CGEventType = isLeftButtonHeld ? .leftMouseDragged : .mouseMoved
        guard let event = CGEvent(
            mouseEventSource: CGEventSource(stateID: .hidSystemState),
            mouseType: eventType,
            mouseCursorPosition: target,
            mouseButton: .left
        ) else {
            throw PointerInjectionFailure.eventCreationFailed
        }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(delta.dx))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(delta.dy))
        event.setIntegerValueField(.mouseEventButtonNumber, value: 0)
        event.setIntegerValueField(.mouseEventClickState, value: isLeftButtonHeld ? 1 : 0)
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
