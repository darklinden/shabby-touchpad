import ShabbyTouchpadDomain
import XCTest

final class GestureConfigurationTests: XCTestCase {
    func testPointerConfigurationRequiresPositiveFiniteGainsAndSpeeds() {
        XCTAssertThrowsError(try PointerConfiguration(sensitivity: 0)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .mustBePositive)
        }
        XCTAssertThrowsError(try PointerConfiguration(sensitivity: -0.5)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .mustBePositive)
        }
        XCTAssertThrowsError(try PointerConfiguration(baseGain: 0)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .mustBePositive)
        }
        XCTAssertThrowsError(try PointerConfiguration(accelerationStartSpeed: 0)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .mustBePositive)
        }
        XCTAssertThrowsError(try PointerConfiguration(sensitivity: .infinity)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .nonFinite)
        }
        XCTAssertThrowsError(try PointerConfiguration(accelerationStrength: .nan)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .nonFinite)
        }
    }

    func testAccelerationStrengthMustBeNonnegativeAndRangeMustIncrease() {
        XCTAssertThrowsError(try PointerConfiguration(accelerationStrength: -0.1)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .mustBeNonnegative)
        }
        XCTAssertThrowsError(
            try PointerConfiguration(accelerationStartSpeed: 1_000, accelerationFullSpeed: 1_000)
        ) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .invalidAccelerationRange)
        }
        XCTAssertThrowsError(
            try PointerConfiguration(accelerationStartSpeed: 1_000, accelerationFullSpeed: 800)
        ) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .invalidAccelerationRange)
        }
    }

    func testMovementToleranceMustBePositiveAndFinite() {
        XCTAssertThrowsError(try GestureConfiguration(movementTolerance: 0)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .mustBePositive)
        }
        XCTAssertThrowsError(try GestureConfiguration(movementTolerance: -1)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .mustBePositive)
        }
        XCTAssertThrowsError(try GestureConfiguration(movementTolerance: .infinity)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .nonFinite)
        }
    }

    func testClickTimingMustBePositiveAndFinite() {
        XCTAssertThrowsError(try GestureConfiguration(clickTimeLimit: 0)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .mustBePositive)
        }
        XCTAssertThrowsError(try GestureConfiguration(clickTimeLimit: .infinity)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .nonFinite)
        }
        XCTAssertThrowsError(try GestureConfiguration(doubleClickInterval: -0.1)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .mustBePositive)
        }
        XCTAssertThrowsError(try GestureConfiguration(doubleClickInterval: .nan)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .nonFinite)
        }
    }

    func testStandardConfigurationHasCenteredSensitivityAndPositiveTuning() {
        let configuration = GestureConfiguration.standard
        XCTAssertEqual(configuration.pointer.sensitivity, 1)
        XCTAssertGreaterThan(configuration.movementTolerance, 0)
        XCTAssertGreaterThan(configuration.clickTimeLimit, 0)
        XCTAssertGreaterThan(configuration.doubleClickInterval, 0)
        XCTAssertGreaterThan(configuration.pointer.baseGain, 0)
        XCTAssertGreaterThan(configuration.pointer.accelerationStrength, 0)
    }
}
