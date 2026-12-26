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
}
#endif
