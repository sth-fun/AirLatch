import AirLatchProtocol
import Foundation

/// Multi-device presence aggregation rules for iPhone + passive Apple Watch setups.
public enum MultiDevicePolicy: String, Codable, CaseIterable, Equatable, Sendable {
    case anyPresent
    case allRequired
    case primaryOnly
}

/// Role of a tracked BLE device in proximity evaluation.
public enum DeviceRole: String, Codable, CaseIterable, Equatable, Sendable {
    case primaryIPhone
    case passiveAuxiliary
}

/// Configuration for a single trusted BLE device tracked by Mac.
public struct TrackedDeviceConfig: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var role: DeviceRole
    public var isRequired: Bool
    public var isEnabled: Bool

    public init(
        id: UUID,
        name: String,
        role: DeviceRole,
        isRequired: Bool = true,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.isRequired = isRequired
        self.isEnabled = isEnabled
    }
}

/// Full configuration for `ProximityStateMachine`, enforcing safe hysteresis invariants.
public struct ProximityConfig: Codable, Equatable, Sendable {
    public static let minimumHysteresisGapRSSI: Double = 6.0

    public var isEnabled: Bool
    public var unlockMode: UnlockMode
    public var multiDevicePolicy: MultiDevicePolicy
    public var trackedDevices: [TrackedDeviceConfig]

    public var lockThresholdRSSI: Double
    public var unlockThresholdRSSI: Double
    public var referenceRSSIAtOneMeter: Double
    public var pathLossExponent: Double
    public var filterPreset: FilterSensitivityPreset

    public var gracePeriodSeconds: TimeInterval
    public var signalLostTimeoutSeconds: TimeInterval
    public var inputActivityCooldownSeconds: TimeInterval
    public var unlockDebounceSamples: Int
    public var autoLockNotificationWindowSeconds: TimeInterval
    public var wakeGracePeriodSeconds: TimeInterval
    public var unlockRequestTTLSeconds: TimeInterval
    public var unlockVerificationTimeoutSeconds: TimeInterval
    public var maxConsecutiveUnlockFailures: Int

    public var trustedWiFiSSIDs: Set<String>
    public var suppressLockDuringMediaCalls: Bool
    public var pauseMediaOnLock: Bool
    public var muteAudioOnLock: Bool
    public var notifyIPhoneOnLock: Bool

    public init(
        isEnabled: Bool = true,
        unlockMode: UnlockMode = .lockOnly,
        multiDevicePolicy: MultiDevicePolicy = .anyPresent,
        trackedDevices: [TrackedDeviceConfig] = [],
        lockThresholdRSSI: Double = -62.0,
        unlockThresholdRSSI: Double = -56.0,
        filterPreset: FilterSensitivityPreset = .balanced,
        gracePeriodSeconds: TimeInterval = 3.0,
        signalLostTimeoutSeconds: TimeInterval = 8.0,
        inputActivityCooldownSeconds: TimeInterval = 5.0,
        unlockDebounceSamples: Int = 3,
        autoLockNotificationWindowSeconds: TimeInterval = 3.0,
        wakeGracePeriodSeconds: TimeInterval = 4.0,
        unlockRequestTTLSeconds: TimeInterval = BLEConstants.defaultUnlockRequestTTLSeconds,
        unlockVerificationTimeoutSeconds: TimeInterval = 5.0,
        maxConsecutiveUnlockFailures: Int = 2,
        trustedWiFiSSIDs: Set<String> = [],
        suppressLockDuringMediaCalls: Bool = true,
        pauseMediaOnLock: Bool = false,
        muteAudioOnLock: Bool = false,
        notifyIPhoneOnLock: Bool = true,
        referenceRSSIAtOneMeter: Double = ProximityDistanceEstimator.defaultReferenceRSSIAtOneMeter,
        pathLossExponent: Double = ProximityDistanceEstimator.defaultPathLossExponent
    ) {
        self.isEnabled = isEnabled
        self.unlockMode = unlockMode
        self.multiDevicePolicy = multiDevicePolicy
        self.trackedDevices = trackedDevices
        self.lockThresholdRSSI = lockThresholdRSSI
        self.unlockThresholdRSSI = unlockThresholdRSSI
        self.referenceRSSIAtOneMeter = referenceRSSIAtOneMeter
        self.pathLossExponent = pathLossExponent
        self.filterPreset = filterPreset
        self.gracePeriodSeconds = gracePeriodSeconds
        self.signalLostTimeoutSeconds = signalLostTimeoutSeconds
        self.inputActivityCooldownSeconds = inputActivityCooldownSeconds
        self.unlockDebounceSamples = unlockDebounceSamples
        self.autoLockNotificationWindowSeconds = autoLockNotificationWindowSeconds
        self.wakeGracePeriodSeconds = wakeGracePeriodSeconds
        self.unlockRequestTTLSeconds = unlockRequestTTLSeconds
        self.unlockVerificationTimeoutSeconds = unlockVerificationTimeoutSeconds
        self.maxConsecutiveUnlockFailures = maxConsecutiveUnlockFailures
        self.trustedWiFiSSIDs = trustedWiFiSSIDs
        self.suppressLockDuringMediaCalls = suppressLockDuringMediaCalls
        self.pauseMediaOnLock = pauseMediaOnLock
        self.muteAudioOnLock = muteAudioOnLock
        self.notifyIPhoneOnLock = notifyIPhoneOnLock
        normalize()
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        unlockMode = try container.decodeIfPresent(UnlockMode.self, forKey: .unlockMode) ?? .lockOnly
        multiDevicePolicy = try container.decodeIfPresent(MultiDevicePolicy.self, forKey: .multiDevicePolicy) ?? .anyPresent
        trackedDevices = try container.decodeIfPresent([TrackedDeviceConfig].self, forKey: .trackedDevices) ?? []
        lockThresholdRSSI = try container.decodeIfPresent(Double.self, forKey: .lockThresholdRSSI) ?? -62.0
        unlockThresholdRSSI = try container.decodeIfPresent(Double.self, forKey: .unlockThresholdRSSI) ?? -56.0
        referenceRSSIAtOneMeter = try container.decodeIfPresent(Double.self, forKey: .referenceRSSIAtOneMeter)
            ?? ProximityDistanceEstimator.defaultReferenceRSSIAtOneMeter
        pathLossExponent = try container.decodeIfPresent(Double.self, forKey: .pathLossExponent)
            ?? ProximityDistanceEstimator.defaultPathLossExponent
        filterPreset = try container.decodeIfPresent(FilterSensitivityPreset.self, forKey: .filterPreset) ?? .balanced
        gracePeriodSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .gracePeriodSeconds) ?? 3.0
        signalLostTimeoutSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .signalLostTimeoutSeconds) ?? 8.0
        inputActivityCooldownSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .inputActivityCooldownSeconds) ?? 5.0
        unlockDebounceSamples = try container.decodeIfPresent(Int.self, forKey: .unlockDebounceSamples) ?? 3
        autoLockNotificationWindowSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .autoLockNotificationWindowSeconds) ?? 3.0
        wakeGracePeriodSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .wakeGracePeriodSeconds) ?? 4.0
        unlockRequestTTLSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .unlockRequestTTLSeconds)
            ?? BLEConstants.defaultUnlockRequestTTLSeconds
        unlockVerificationTimeoutSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .unlockVerificationTimeoutSeconds) ?? 5.0
        maxConsecutiveUnlockFailures = try container.decodeIfPresent(Int.self, forKey: .maxConsecutiveUnlockFailures) ?? 2
        trustedWiFiSSIDs = try container.decodeIfPresent(Set<String>.self, forKey: .trustedWiFiSSIDs) ?? []
        suppressLockDuringMediaCalls = try container.decodeIfPresent(Bool.self, forKey: .suppressLockDuringMediaCalls) ?? true
        pauseMediaOnLock = try container.decodeIfPresent(Bool.self, forKey: .pauseMediaOnLock) ?? false
        muteAudioOnLock = try container.decodeIfPresent(Bool.self, forKey: .muteAudioOnLock) ?? false
        notifyIPhoneOnLock = try container.decodeIfPresent(Bool.self, forKey: .notifyIPhoneOnLock) ?? true
        normalize()
    }

    /// Log-distance estimator reflecting the user's calibrated 1 m reference and indoor path-loss exponent.
    public var distanceEstimator: ProximityDistanceEstimator {
        ProximityDistanceEstimator(
            referenceRSSIAtOneMeter: referenceRSSIAtOneMeter,
            pathLossExponent: pathLossExponent
        )
    }

    /// Approximate lock distance in meters derived from `lockThresholdRSSI`.
    public var lockDistanceMeters: Double {
        distanceEstimator.estimatedMeters(forRSSI: lockThresholdRSSI)
    }

    /// Approximate unlock distance in meters derived from `unlockThresholdRSSI`.
    public var unlockDistanceMeters: Double {
        distanceEstimator.estimatedMeters(forRSSI: unlockThresholdRSSI)
    }

    /// Updates `lockThresholdRSSI` from a target meter distance while maintaining the 6 dBm deadband.
    public mutating func setLockDistanceMeters(_ meters: Double) {
        lockThresholdRSSI = distanceEstimator.rssi(forMeters: meters)
        normalize()
    }

    /// Updates `unlockThresholdRSSI` from a target meter distance while maintaining the 6 dBm deadband.
    public mutating func setUnlockDistanceMeters(_ meters: Double) {
        unlockThresholdRSSI = distanceEstimator.rssi(forMeters: meters)
        normalize()
    }

    /// Sets a single away lock distance (`1.0...8.0` m) and derives a balanced desk unlock distance.
    public mutating func setAwayLockDistanceMeters(_ meters: Double) {
        let clampedLock = Swift.min(Swift.max(meters.isFinite ? meters : 3.5, 1.0), 8.0)
        let derivedUnlock = Swift.min(Swift.max(clampedLock * 0.62, 0.5), 3.0)
        lockThresholdRSSI = distanceEstimator.rssi(forMeters: clampedLock)
        unlockThresholdRSSI = distanceEstimator.rssi(forMeters: derivedUnlock)
        normalize()
    }

    /// Applies a calibrated distance estimator while keeping the user's configured away-lock distance intact.
    public mutating func applyCalibratedEstimator(_ estimator: ProximityDistanceEstimator) {
        let preservedLockMeters = min(max(lockDistanceMeters, 1.0), 8.0)
        referenceRSSIAtOneMeter = estimator.referenceRSSIAtOneMeter
        pathLossExponent = estimator.pathLossExponent
        setAwayLockDistanceMeters(preservedLockMeters)
    }

    /// Returns a copy with all thresholds, durations, and hysteresis deadbands clamped to safe bounds.
    public func normalized() -> ProximityConfig {
        var copy = self
        copy.normalize()
        return copy
    }

    /// Clamps thresholds and durations in place, enforcing `unlockThresholdRSSI >= lockThresholdRSSI + 6`.
    public mutating func normalize() {
        let minLock = KalmanRSSIFilter.minimumValidRSSI
        let maxLock = KalmanRSSIFilter.maximumValidRSSI - Self.minimumHysteresisGapRSSI
        let safeLock = lockThresholdRSSI.isFinite ? lockThresholdRSSI : -62.0
        lockThresholdRSSI = min(max(safeLock, minLock), maxLock)

        let minUnlock = lockThresholdRSSI + Self.minimumHysteresisGapRSSI
        let maxUnlock = KalmanRSSIFilter.maximumValidRSSI
        let safeUnlock = unlockThresholdRSSI.isFinite ? unlockThresholdRSSI : -56.0
        unlockThresholdRSSI = min(max(safeUnlock, minUnlock), maxUnlock)

        referenceRSSIAtOneMeter = Self.clamp(
            referenceRSSIAtOneMeter,
            min: -75.0,
            max: -30.0,
            fallback: ProximityDistanceEstimator.defaultReferenceRSSIAtOneMeter
        )
        pathLossExponent = Self.clamp(
            pathLossExponent,
            min: 1.6,
            max: 4.5,
            fallback: ProximityDistanceEstimator.defaultPathLossExponent
        )

        gracePeriodSeconds = Self.clamp(gracePeriodSeconds, min: 3.0, max: 30.0, fallback: 3.0)
        signalLostTimeoutSeconds = Self.clamp(signalLostTimeoutSeconds, min: 2.0, max: 60.0, fallback: 8.0)
        inputActivityCooldownSeconds = Self.clamp(inputActivityCooldownSeconds, min: 0.0, max: 60.0, fallback: 5.0)
        unlockDebounceSamples = min(max(unlockDebounceSamples, 1), 10)
        autoLockNotificationWindowSeconds = Self.clamp(
            autoLockNotificationWindowSeconds,
            min: 1.0,
            max: 15.0,
            fallback: 3.0
        )
        wakeGracePeriodSeconds = Self.clamp(wakeGracePeriodSeconds, min: 0.0, max: 30.0, fallback: 4.0)
        unlockRequestTTLSeconds = Self.clamp(
            unlockRequestTTLSeconds,
            min: 5.0,
            max: 120.0,
            fallback: BLEConstants.defaultUnlockRequestTTLSeconds
        )
        unlockVerificationTimeoutSeconds = Self.clamp(
            unlockVerificationTimeoutSeconds,
            min: 0.5,
            max: 15.0,
            fallback: 5.0
        )
        maxConsecutiveUnlockFailures = min(max(maxConsecutiveUnlockFailures, 1), 5)

        trustedWiFiSSIDs = Set(
            trustedWiFiSSIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
    }

    private static func clamp(
        _ value: TimeInterval,
        min minimum: TimeInterval,
        max maximum: TimeInterval,
        fallback: TimeInterval
    ) -> TimeInterval {
        let candidate = value.isFinite ? value : fallback
        return Swift.min(Swift.max(candidate, minimum), maximum)
    }
}
