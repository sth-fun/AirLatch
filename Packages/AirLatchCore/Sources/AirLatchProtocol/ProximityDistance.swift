import Foundation

/// Converts smoothed BLE RSSI readings (dBm) to and from approximate physical distance (meters)
/// using a calibrated log-distance indoor path-loss model:
/// `RSSI(d) = RSSI_1m - 10 * n * log10(d)`.
public struct ProximityDistanceEstimator: Codable, Equatable, Sendable {
    public static let defaultReferenceRSSIAtOneMeter: Double = -50.0
    public static let defaultPathLossExponent: Double = 2.2
    public static let minimumMeters: Double = 0.3
    public static let maximumMeters: Double = 15.0

    public var referenceRSSIAtOneMeter: Double
    public var pathLossExponent: Double

    public init(
        referenceRSSIAtOneMeter: Double = Self.defaultReferenceRSSIAtOneMeter,
        pathLossExponent: Double = Self.defaultPathLossExponent
    ) {
        let safeRef = referenceRSSIAtOneMeter.isFinite
            ? min(max(referenceRSSIAtOneMeter, -75.0), -30.0)
            : Self.defaultReferenceRSSIAtOneMeter
        let safeExponent = pathLossExponent.isFinite
            ? min(max(pathLossExponent, 1.6), 4.5)
            : Self.defaultPathLossExponent
        self.referenceRSSIAtOneMeter = safeRef
        self.pathLossExponent = safeExponent
    }

    /// Estimates approximate distance in meters for a smoothed RSSI value, clamped to `[0.3, 15.0]`.
    public func estimatedMeters(forRSSI rssi: Double) -> Double {
        guard rssi.isFinite else { return Self.maximumMeters }
        let clampedRSSI = min(max(rssi, -100.0), -20.0)
        let exponent = (referenceRSSIAtOneMeter - clampedRSSI) / (10.0 * pathLossExponent)
        let rawMeters = pow(10.0, exponent)
        return min(max(rawMeters, Self.minimumMeters), Self.maximumMeters)
    }

    /// Optional convenience overload returning `nil` when RSSI is `nil` or non-finite.
    public func estimatedMeters(forOptionalRSSI rssi: Double?) -> Double? {
        guard let rssi, rssi.isFinite else { return nil }
        return estimatedMeters(forRSSI: rssi)
    }

    /// Maps a target distance in meters back to the corresponding RSSI threshold in `[-100, -20] dBm`.
    public func rssi(forMeters meters: Double) -> Double {
        let safeMeters = meters.isFinite ? meters : 1.0
        let clampedMeters = min(max(safeMeters, Self.minimumMeters), Self.maximumMeters)
        let rawRSSI = referenceRSSIAtOneMeter - (10.0 * pathLossExponent * log10(clampedMeters))
        return min(max(rawRSSI, -100.0), -20.0)
    }

    /// Formats an optional distance estimate into a concise human-readable label (e.g., `~1.2 m`, `>15 m`, `--`).
    public static func formatMeters(_ meters: Double?) -> String {
        guard let meters, meters.isFinite else { return "--" }
        if meters >= maximumMeters {
            return ">\(Int(maximumMeters)) m"
        }
        let clamped = min(max(meters, minimumMeters), maximumMeters)
        return String(format: "~%.1f m", locale: Locale(identifier: "en_US_POSIX"), clamped)
    }

    /// Formats an optional distance estimate into a compact Menu Bar label (e.g., `1.2m`, `>15m`),
    /// returning `nil` when no finite estimate is available.
    public static func formatCompactMeters(_ meters: Double?) -> String? {
        guard let meters, meters.isFinite else { return nil }
        if meters >= maximumMeters {
            return ">\(Int(maximumMeters))m"
        }
        let clamped = min(max(meters, minimumMeters), maximumMeters)
        return String(format: "%.1fm", locale: Locale(identifier: "en_US_POSIX"), clamped)
    }

    /// Computes the median RSSI from valid finite samples in `[-100, -20] dBm`.
    public static func medianRSSI(of samples: [Double]) -> Double? {
        let valid = samples
            .filter { $0.isFinite && $0 >= -100.0 && $0 <= -20.0 }
            .sorted()
        guard !valid.isEmpty else { return nil }
        let mid = valid.count / 2
        if valid.count.isMultiple(of: 2) {
            return (valid[mid - 1] + valid[mid]) * 0.5
        }
        return valid[mid]
    }

    /// Fits a two-point log-distance estimator (`RSSI_1m`, `n`) from near and far reference measurements.
    public static func calibrated(
        nearMeters: Double,
        nearRSSI: Double,
        farMeters: Double,
        farRSSI: Double
    ) -> ProximityDistanceEstimator? {
        guard nearMeters.isFinite, nearRSSI.isFinite, farMeters.isFinite, farRSSI.isFinite,
              nearMeters > 0, farMeters > nearMeters * 1.15,
              nearRSSI > farRSSI + 1.0
        else {
            return nil
        }

        let rawExponent = (nearRSSI - farRSSI) / (10.0 * log10(farMeters / nearMeters))
        guard rawExponent >= 1.2 && rawExponent <= 5.0 else {
            return nil
        }
        let clampedExponent = min(max(rawExponent, 1.6), 4.5)
        let rssiAtOneMeter = nearRSSI + (10.0 * clampedExponent * log10(nearMeters))
        return ProximityDistanceEstimator(
            referenceRSSIAtOneMeter: rssiAtOneMeter,
            pathLossExponent: clampedExponent
        )
    }
}
