import Foundation

public enum GestureConfigurationError: Error, Equatable, Sendable {
    case nonFinite
    case mustBePositive
    case mustBeNonnegative
    case invalidAccelerationRange
    case invalidInertiaRange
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

public struct ScrollConfiguration: Equatable, Sendable {
    public static let standard = try! ScrollConfiguration()

    public let gain: Double
    public let inertiaDecayRate: Double
    public let minimumInertiaSpeed: Double
    public let velocityWindow: Double
    public let releaseDelay: Double
    public let maximumSpeed: Double

    public init(
        gain: Double = 2,
        inertiaDecayRate: Double = 5,
        minimumInertiaSpeed: Double = 24,
        velocityWindow: Double = 0.1,
        releaseDelay: Double = 0.1,
        maximumSpeed: Double = 6_000
    ) throws {
        let values = [
            gain,
            inertiaDecayRate,
            minimumInertiaSpeed,
            velocityWindow,
            releaseDelay,
            maximumSpeed
        ]
        guard values.allSatisfy(\.isFinite) else {
            throw GestureConfigurationError.nonFinite
        }
        guard values.allSatisfy({ $0 > 0 }) else {
            throw GestureConfigurationError.mustBePositive
        }
        guard maximumSpeed >= minimumInertiaSpeed else {
            throw GestureConfigurationError.invalidInertiaRange
        }
        self.gain = gain
        self.inertiaDecayRate = inertiaDecayRate
        self.minimumInertiaSpeed = minimumInertiaSpeed
        self.velocityWindow = velocityWindow
        self.releaseDelay = releaseDelay
        self.maximumSpeed = maximumSpeed
    }
}

public struct TouchSurface: Equatable, Sendable {
    public let width: Double
    public let height: Double

    public init(width: Double, height: Double) throws {
        guard width.isFinite, height.isFinite else {
            throw GestureConfigurationError.nonFinite
        }
        guard width > 0, height > 0 else {
            throw GestureConfigurationError.mustBePositive
        }
        self.width = width
        self.height = height
    }
}

public struct PalmRejectionConfiguration: Equatable, Sendable {
    public static let standard = try! PalmRejectionConfiguration()

    public let sideGuardWidth: Double
    public let bottomGuardHeight: Double

    public init(sideGuardWidth: Double = 24, bottomGuardHeight: Double = 24) throws {
        guard sideGuardWidth.isFinite, bottomGuardHeight.isFinite else {
            throw GestureConfigurationError.nonFinite
        }
        guard sideGuardWidth >= 0, bottomGuardHeight >= 0 else {
            throw GestureConfigurationError.mustBeNonnegative
        }
        self.sideGuardWidth = sideGuardWidth
        self.bottomGuardHeight = bottomGuardHeight
    }

    func contains(_ point: TouchPoint, in surface: TouchSurface) -> Bool {
        (sideGuardWidth > 0 && (point.x <= sideGuardWidth || point.x >= surface.width - sideGuardWidth))
            || (bottomGuardHeight > 0 && point.y >= surface.height - bottomGuardHeight)
    }
}

public struct GestureConfiguration: Equatable, Sendable {
    public static let standard = try! GestureConfiguration()

    public let pointer: PointerConfiguration
    public let scroll: ScrollConfiguration
    public let movementTolerance: Double
    public let clickTimeLimit: Double
    public let doubleClickInterval: Double
    public let twoFingerTapSyncTolerance: Double
    public let naturalScrolling: Bool
    public let palmRejection: PalmRejectionConfiguration

    public init(
        pointer: PointerConfiguration = .standard,
        scroll: ScrollConfiguration = .standard,
        movementTolerance: Double = 6,
        clickTimeLimit: Double = 0.25,
        doubleClickInterval: Double = 0.35,
        twoFingerTapSyncTolerance: Double = 0.15,
        naturalScrolling: Bool = true,
        palmRejection: PalmRejectionConfiguration = .standard
    ) throws {
        let timing = [clickTimeLimit, doubleClickInterval, twoFingerTapSyncTolerance]
        guard movementTolerance.isFinite, timing.allSatisfy(\.isFinite) else {
            throw GestureConfigurationError.nonFinite
        }
        guard movementTolerance > 0, timing.allSatisfy({ $0 > 0 }) else {
            throw GestureConfigurationError.mustBePositive
        }
        self.pointer = pointer
        self.scroll = scroll
        self.movementTolerance = movementTolerance
        self.clickTimeLimit = clickTimeLimit
        self.doubleClickInterval = doubleClickInterval
        self.twoFingerTapSyncTolerance = twoFingerTapSyncTolerance
        self.naturalScrolling = naturalScrolling
        self.palmRejection = palmRejection
    }
}

public struct TouchpadPreferences: Equatable, Sendable {
    public static let sensitivityRange: ClosedRange<Double> = 0.5...1.5
    public static let standard = TouchpadPreferences(pointerSensitivity: 1, naturalScrolling: true)

    public var pointerSensitivity: Double
    public var naturalScrolling: Bool

    public init(pointerSensitivity: Double = 1, naturalScrolling: Bool = true) {
        self.pointerSensitivity = pointerSensitivity
        self.naturalScrolling = naturalScrolling
    }

    public var gestureConfiguration: GestureConfiguration {
        let valid = normalized
        guard let pointer = try? PointerConfiguration(sensitivity: valid.pointerSensitivity),
              let configuration = try? GestureConfiguration(
                  pointer: pointer,
                  naturalScrolling: valid.naturalScrolling
              ) else {
            return .standard
        }
        return configuration
    }

    var normalized: TouchpadPreferences {
        let validSensitivity = pointerSensitivity.isFinite
            && Self.sensitivityRange.contains(pointerSensitivity)
        return TouchpadPreferences(
            pointerSensitivity: validSensitivity ? pointerSensitivity : Self.standard.pointerSensitivity,
            naturalScrolling: naturalScrolling
        )
    }
}

public final class TouchpadPreferencesStore {
    private enum Key {
        static let pointerSensitivity = "dev.shabby.touchpad.preferences.pointerSensitivity"
        static let naturalScrolling = "dev.shabby.touchpad.preferences.naturalScrolling"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> TouchpadPreferences {
        let sensitivity: Double
        if let number = defaults.object(forKey: Key.pointerSensitivity) as? NSNumber {
            let stored = number.doubleValue
            sensitivity = stored.isFinite && TouchpadPreferences.sensitivityRange.contains(stored)
                ? stored
                : TouchpadPreferences.standard.pointerSensitivity
        } else {
            sensitivity = TouchpadPreferences.standard.pointerSensitivity
        }
        let naturalScrolling: Bool
        if let number = defaults.object(forKey: Key.naturalScrolling) as? NSNumber {
            naturalScrolling = number.boolValue
        } else {
            naturalScrolling = TouchpadPreferences.standard.naturalScrolling
        }
        return TouchpadPreferences(
            pointerSensitivity: sensitivity,
            naturalScrolling: naturalScrolling
        )
    }

    public func save(_ preferences: TouchpadPreferences) {
        let valid = preferences.normalized
        defaults.set(valid.pointerSensitivity, forKey: Key.pointerSensitivity)
        defaults.set(valid.naturalScrolling, forKey: Key.naturalScrolling)
    }
}

public final class TouchpadInput {
    public private(set) var preferences: TouchpadPreferences
    public private(set) var isPaused = false
    private var engine: GestureEngine
    private var surface: TouchSurface?

    public init(preferences: TouchpadPreferences = .standard, surface: TouchSurface? = nil) {
        let valid = preferences.normalized
        self.preferences = valid
        self.surface = surface
        engine = GestureEngine(configuration: valid.gestureConfiguration, surface: surface)
    }

    public var isInertiaActive: Bool {
        !isPaused && engine.isInertiaActive
    }

    @discardableResult
    public func handle(_ sample: TouchSample) -> [TouchpadEffect] {
        guard !isPaused else {
            return []
        }
        return engine.handle(sample)
    }

    public func advance(to timestamp: TimeInterval) -> [TouchpadEffect] {
        guard !isPaused else {
            return []
        }
        return engine.advance(to: timestamp)
    }

    @discardableResult
    public func pause() -> [TouchpadEffect] {
        isPaused = true
        return engine.cancel()
    }

    public func resume(with preferences: TouchpadPreferences? = nil) {
        if let preferences {
            self.preferences = preferences.normalized
        }
        engine = GestureEngine(configuration: self.preferences.gestureConfiguration, surface: surface)
        isPaused = false
    }

    @discardableResult
    public func cancelCurrentGesture() -> [TouchpadEffect] {
        return engine.cancel()
    }

    public func updateSurface(_ surface: TouchSurface?) {
        self.surface = surface
        engine.updateSurface(surface)
    }
}
