import ShabbyTouchpadDomain
import XCTest

final class PointerMotionAccumulatorTests: XCTestCase {
    func testSubpixelPositiveMotionNeverReversesAndKeepsItsTotal() {
        var accumulator = PointerMotionAccumulator()
        var emitted = PointerPixelDelta.zero

        for _ in 0..<10 {
            let pixel = accumulator.consume(PointerDelta(dx: 0.25, dy: 0))
            XCTAssertGreaterThanOrEqual(pixel.dx, 0)
            XCTAssertEqual(pixel.dy, 0)
            emitted = PointerPixelDelta(dx: emitted.dx + pixel.dx, dy: emitted.dy + pixel.dy)
        }

        XCTAssertEqual(emitted, PointerPixelDelta(dx: 3, dy: 0))
    }

    func testSubpixelNegativeMotionNeverReversesAndKeepsItsTotal() {
        var accumulator = PointerMotionAccumulator()
        var emitted = PointerPixelDelta.zero

        for _ in 0..<10 {
            let pixel = accumulator.consume(PointerDelta(dx: -0.25, dy: 0))
            XCTAssertLessThanOrEqual(pixel.dx, 0)
            XCTAssertEqual(pixel.dy, 0)
            emitted = PointerPixelDelta(dx: emitted.dx + pixel.dx, dy: emitted.dy + pixel.dy)
        }

        XCTAssertEqual(emitted, PointerPixelDelta(dx: -2, dy: 0))
    }

    func testZeroAxisDoesNotEmitStoredHalfPixelAsReverseMotion() {
        var accumulator = PointerMotionAccumulator()

        XCTAssertEqual(accumulator.consume(PointerDelta(dx: 0.5, dy: 0)), PointerPixelDelta(dx: 1, dy: 0))
        XCTAssertEqual(accumulator.consume(PointerDelta(dx: 0, dy: 0)), .zero)
        XCTAssertEqual(accumulator.consume(PointerDelta(dx: 0.25, dy: 0)), .zero)
    }

    func testAxesAccumulateIndependentlyAndResetDiscardsFractions() {
        var accumulator = PointerMotionAccumulator()

        XCTAssertEqual(accumulator.consume(PointerDelta(dx: 0.4, dy: -0.6)), PointerPixelDelta(dx: 0, dy: -1))
        XCTAssertEqual(accumulator.consume(PointerDelta(dx: 0.2, dy: -0.2)), PointerPixelDelta(dx: 1, dy: 0))
        accumulator.reset()
        XCTAssertEqual(accumulator.consume(PointerDelta(dx: 0.4, dy: -0.4)), .zero)
    }

    func testScrollAccumulatorPreservesTwoAxisFractionsWithoutReversingSignsOrCrossingAxes() {
        var accumulator = ScrollMotionAccumulator()
        var emittedX = 0
        var emittedY = 0
        let inputs = [
            ScrollDelta(dx: 0.25, dy: -0.25),
            ScrollDelta(dx: 0.25, dy: -0.75),
            ScrollDelta(dx: 0.25, dy: 0.25),
            ScrollDelta(dx: 0, dy: -1.25)
        ]
        for delta in inputs {
            let pixel = accumulator.consume(delta)
            XCTAssertGreaterThanOrEqual(pixel.dx, 0)
            XCTAssertLessThanOrEqual(pixel.dy, 0)
            emittedX += pixel.dx
            emittedY += pixel.dy
        }
        XCTAssertEqual(emittedX, 1)
        XCTAssertEqual(emittedY, -2)
        accumulator.reset()
        XCTAssertEqual(accumulator.consume(ScrollDelta(dx: .nan, dy: .infinity)), .zero)
        XCTAssertEqual(accumulator.consume(ScrollDelta(dx: 0.4, dy: -0.4)), .zero)
        XCTAssertEqual(accumulator.consume(ScrollDelta(dx: -0.5, dy: 0.5)), .zero)
        XCTAssertEqual(accumulator.consume(ScrollDelta(dx: -0.5, dy: 0.5)), ScrollPixelDelta(dx: -1, dy: 1))
    }
}
