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
        XCTAssertGreaterThan(configuration.palmRejection.sideGuardWidth, 0)
        XCTAssertGreaterThan(configuration.palmRejection.bottomGuardHeight, 0)
        XCTAssertTrue(configuration.palmRejection.sideGuardWidth.isFinite)
        XCTAssertTrue(configuration.palmRejection.bottomGuardHeight.isFinite)
    }

    func testTouchSurfaceRequiresPositiveFiniteDimensions() {
        XCTAssertThrowsError(try TouchSurface(width: 0, height: 390)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .mustBePositive)
        }
        XCTAssertThrowsError(try TouchSurface(width: 844, height: -1)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .mustBePositive)
        }
        XCTAssertThrowsError(try TouchSurface(width: .infinity, height: 390)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .nonFinite)
        }
        XCTAssertThrowsError(try TouchSurface(width: 844, height: .nan)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .nonFinite)
        }
        XCTAssertNoThrow(try TouchSurface(width: 844, height: 390))
    }

    func testPalmGuardDepthsAllowDisabledBandsButRejectNegativeAndNonFiniteValues() {
        XCTAssertNoThrow(try PalmRejectionConfiguration(sideGuardWidth: 0, bottomGuardHeight: 0))
        XCTAssertThrowsError(try PalmRejectionConfiguration(sideGuardWidth: -1)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .mustBeNonnegative)
        }
        XCTAssertThrowsError(try PalmRejectionConfiguration(bottomGuardHeight: -0.5)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .mustBeNonnegative)
        }
        XCTAssertThrowsError(try PalmRejectionConfiguration(sideGuardWidth: .nan)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .nonFinite)
        }
        XCTAssertThrowsError(try PalmRejectionConfiguration(bottomGuardHeight: .infinity)) { error in
            XCTAssertEqual(error as? GestureConfigurationError, .nonFinite)
        }
    }
}
