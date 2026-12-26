import Foundation

public enum GestureConfigurationError: Error, Equatable, Sendable {
    case nonFinite
    case mustBePositive
    case mustBeNonnegative
    case invalidAccelerationRange
}

public struct PointerConfiguration: Equatable, Sendable {
    public static let standard = try! PointerConfiguration()

    public let sensitivity: Double
    public let baseGain: Double
    public let accelerationStrength: Double
    public let accelerationStartSpeed: Double
    public let accelerationFullSpeed: Double

    public init(
        sensitivity: Double = 1,
        baseGain: Double = 1.35,
        accelerationStrength: Double = 1.8,
        accelerationStartSpeed: Double = 300,
        accelerationFullSpeed: Double = 2_800
    ) throws {
        let values = [
            sensitivity,
            baseGain,
            accelerationStrength,
            accelerationStartSpeed,
            accelerationFullSpeed
        ]
        guard values.allSatisfy(\.isFinite) else {
            throw GestureConfigurationError.nonFinite
        }
        guard sensitivity > 0, baseGain > 0, accelerationStartSpeed > 0 else {
            throw GestureConfigurationError.mustBePositive
        }
        guard accelerationStrength >= 0 else {
            throw GestureConfigurationError.mustBeNonnegative
        }
        guard accelerationFullSpeed > accelerationStartSpeed else {
            throw GestureConfigurationError.invalidAccelerationRange
        }
        self.sensitivity = sensitivity
        self.baseGain = baseGain
        self.accelerationStrength = accelerationStrength
        self.accelerationStartSpeed = accelerationStartSpeed
        self.accelerationFullSpeed = accelerationFullSpeed
    }

    func gain(forSpeed speed: Double) -> Double {
        guard accelerationStrength > 0, speed > accelerationStartSpeed else {
            return baseGain * sensitivity
        }
        let progress = min(
            (speed - accelerationStartSpeed) / (accelerationFullSpeed - accelerationStartSpeed),
            1
        )
        let smoothProgress = progress * progress * (3 - 2 * progress)
        return baseGain * sensitivity * (1 + accelerationStrength * smoothProgress)
    }
}

public struct GestureConfiguration: Equatable, Sendable {
    public static let standard = try! GestureConfiguration()

    public let pointer: PointerConfiguration
    public let movementTolerance: Double
    public let clickTimeLimit: Double
    public let doubleClickInterval: Double

    public init(
        pointer: PointerConfiguration = .standard,
        movementTolerance: Double = 6,
        clickTimeLimit: Double = 0.25,
        doubleClickInterval: Double = 0.35
    ) throws {
        let timing = [clickTimeLimit, doubleClickInterval]
        guard movementTolerance.isFinite, timing.allSatisfy(\.isFinite) else {
            throw GestureConfigurationError.nonFinite
        }
        guard movementTolerance > 0, timing.allSatisfy({ $0 > 0 }) else {
            throw GestureConfigurationError.mustBePositive
        }
        self.pointer = pointer
        self.movementTolerance = movementTolerance
        self.clickTimeLimit = clickTimeLimit
        self.doubleClickInterval = doubleClickInterval
    }
}
