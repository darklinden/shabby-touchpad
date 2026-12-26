#if os(macOS)
import CoreGraphics
import ShabbyTouchpadDomain
import XCTest
@testable import ShabbyProtocol

final class MacPointerInjectionSmokeTests: XCTestCase {
    func testLiveRelativePointerMoveWhenExplicitlyEnabled() throws {
        guard ProcessInfo.processInfo.environment["SHABBY_RUN_MAC_POINTER_SMOKE"] == "1" else {
            throw XCTSkip("Set SHABBY_RUN_MAC_POINTER_SMOKE=1 to exercise the real accessibility injector.")
        }
        let injector = AccessibilityPointerInjector()
        guard injector.availability == .available else {
            XCTFail("Live pointer smoke requires accessibility and event posting permission.")
            return
        }
        let before = try XCTUnwrap(CGEvent(source: nil)?.location)
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let dx = before.x >= bounds.midX ? -2 : 2
        let expected = CGPoint(x: before.x + CGFloat(dx), y: before.y)
        defer {
            try? injector.injectPointerMove(PointerPixelDelta(dx: -dx, dy: 0))
        }

        try injector.injectPointerMove(PointerPixelDelta(dx: dx, dy: 0))

        let after = try XCTUnwrap(CGEvent(source: nil)?.location)
        XCTAssertEqual(after.x, expected.x, accuracy: 0.001)
        XCTAssertEqual(after.y, expected.y, accuracy: 0.001)
    }

    func testLivePointerStopsAtDisplayBoundaryAndReturnsWhenExplicitlyEnabled() throws {
        guard ProcessInfo.processInfo.environment["SHABBY_RUN_MAC_POINTER_SMOKE"] == "1" else {
            throw XCTSkip("Set SHABBY_RUN_MAC_POINTER_SMOKE=1 to exercise the real accessibility injector.")
        }
        let injector = AccessibilityPointerInjector()
        guard injector.availability == .available else {
            XCTFail("Live pointer smoke requires accessibility and event posting permission.")
            return
        }
        let original = try XCTUnwrap(CGEvent(source: nil)?.location)
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let start = CGPoint(x: bounds.midX, y: bounds.maxY - 40)
        let dockAutohide = (CFPreferencesCopyAppValue(
            "autohide" as CFString,
            "com.apple.dock" as CFString
        ) as? NSNumber)?.boolValue ?? false
        defer {
            CGWarpMouseCursorPosition(original)
        }
        CGWarpMouseCursorPosition(CGPoint(x: bounds.midX, y: bounds.midY))
        if dockAutohide {
            XCTAssertTrue(waitForDockHidden(timeout: 2))
        }
        CGWarpMouseCursorPosition(start)
        usleep(30_000)
        let placed = try XCTUnwrap(CGEvent(source: nil)?.location)
        XCTAssertEqual(placed.y, start.y, accuracy: 0.01)
        if dockAutohide {
            XCTAssertTrue(waitForDockHidden(timeout: 0.5))
        }

        try injector.injectPointerMove(PointerPixelDelta(dx: 0, dy: 80))

        let atBottom = try XCTUnwrap(CGEvent(source: nil)?.location)
        XCTAssertGreaterThanOrEqual(atBottom.y, bounds.maxY - 1)
        XCTAssertLessThan(atBottom.y, bounds.maxY)
        if dockAutohide {
            XCTAssertTrue(waitForDockOnScreen(timeout: 1.5))
        }

        try injector.injectPointerMove(PointerPixelDelta(dx: 0, dy: 80))
        let stillAtBottom = try XCTUnwrap(CGEvent(source: nil)?.location)
        XCTAssertEqual(stillAtBottom.y, atBottom.y, accuracy: 0.01)
        if dockAutohide {
            XCTAssertTrue(isDockOnScreen())
        }

        try injector.injectPointerMove(PointerPixelDelta(dx: 0, dy: -12))
        let returned = try XCTUnwrap(CGEvent(source: nil)?.location)
        XCTAssertEqual(returned.y, atBottom.y - 12, accuracy: 0.01)
    }

    func testPointerTargetClampsOvershootToDisplayEdge() {
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)

        XCTAssertEqual(
            AccessibilityPointerInjector.clampedPointerTarget(CGPoint(x: 1960, y: 1140), in: [display]),
            CGPoint(x: 1919, y: 1079)
        )
        XCTAssertEqual(
            AccessibilityPointerInjector.clampedPointerTarget(CGPoint(x: -20, y: -30), in: [display]),
            CGPoint(x: 0, y: 0)
        )
        XCTAssertEqual(
            AccessibilityPointerInjector.clampedPointerTarget(CGPoint(x: 500.25, y: 300.75), in: [display]),
            CGPoint(x: 500.25, y: 300.75)
        )
    }

    func testPointerTargetCrossesAdjacentDisplaysAndClampsAtReachedEdge() {
        let left = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let right = CGRect(x: 1920, y: 0, width: 1920, height: 1080)

        XCTAssertEqual(
            AccessibilityPointerInjector.clampedPointerTarget(
                CGPoint(x: 1930, y: 500),
                in: [left, right],
                from: CGPoint(x: 1918, y: 500)
            ),
            CGPoint(x: 1930, y: 500)
        )
        XCTAssertEqual(
            AccessibilityPointerInjector.clampedPointerTarget(
                CGPoint(x: 3900, y: 500),
                in: [left, right],
                from: CGPoint(x: 3838, y: 500)
            ),
            CGPoint(x: 3839, y: 500)
        )
        XCTAssertEqual(
            AccessibilityPointerInjector.clampedPointerTarget(
                CGPoint(x: 3918, y: 500),
                in: [left, right],
                from: CGPoint(x: 1918, y: 500)
            ),
            CGPoint(x: 3839, y: 500)
        )
        XCTAssertEqual(
            AccessibilityPointerInjector.clampedPointerTarget(
                CGPoint(x: -98, y: 500),
                in: [left, right],
                from: CGPoint(x: 2000, y: 500)
            ),
            CGPoint(x: 0, y: 500)
        )
    }

    func testPointerTargetStaysOnCurrentDisplayWhenOvershootLeavesAllDisplays() {
        let main = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let shorterAdjacent = CGRect(x: 1920, y: 0, width: 1440, height: 900)

        XCTAssertEqual(
            AccessibilityPointerInjector.clampedPointerTarget(
                CGPoint(x: 1930, y: 905),
                in: [main, shorterAdjacent],
                from: CGPoint(x: 1918, y: 905)
            ),
            CGPoint(x: 1919, y: 905)
        )
        XCTAssertEqual(
            AccessibilityPointerInjector.clampedPointerTarget(
                CGPoint(x: 2010, y: 950),
                in: [main, shorterAdjacent],
                from: CGPoint(x: 2000, y: 895)
            ),
            CGPoint(x: 2010, y: 899)
        )
    }

    func testPointerTargetClampsToNearestOffsetDisplay() {
        let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let secondary = CGRect(x: -1920, y: 100, width: 1920, height: 1080)

        XCTAssertEqual(
            AccessibilityPointerInjector.clampedPointerTarget(CGPoint(x: -2500, y: 500), in: [main, secondary]),
            CGPoint(x: -1920, y: 500)
        )
        XCTAssertEqual(
            AccessibilityPointerInjector.clampedPointerTarget(CGPoint(x: 1600, y: 1100), in: [main, secondary]),
            CGPoint(x: 1439, y: 899)
        )
    }

    func testPointerTargetRequiresFiniteCoordinatesAndUsableDisplay() {
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)

        XCTAssertNil(AccessibilityPointerInjector.clampedPointerTarget(CGPoint(x: 10, y: 10), in: []))
        XCTAssertNil(AccessibilityPointerInjector.clampedPointerTarget(CGPoint(x: CGFloat.nan, y: 10), in: [display]))
        XCTAssertNil(
            AccessibilityPointerInjector.clampedPointerTarget(
                CGPoint(x: 10, y: 10),
                in: [CGRect(x: 0, y: 0, width: 0, height: 1080)]
            )
        )
    }

    private func isDockOnScreen() -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        return windows.contains { window in
            window[kCGWindowOwnerName as String] as? String == "Dock"
                && window[kCGWindowIsOnscreen as String] as? Bool == true
        }
    }

    private func waitForDockOnScreen(timeout: TimeInterval) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if isDockOnScreen() {
                return true
            }
            usleep(25_000)
        }
        return isDockOnScreen()
    }

    private func waitForDockHidden(timeout: TimeInterval) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if !isDockOnScreen() {
                return true
            }
            usleep(25_000)
        }
        return !isDockOnScreen()
    }
}
#endif
