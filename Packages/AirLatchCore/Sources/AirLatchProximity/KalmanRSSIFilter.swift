import Foundation

/// Built-in smoothing presets for the 1D Kalman RSSI filter.
public enum FilterSensitivityPreset: String, Codable, CaseIterable, Equatable, Sendable {
    case steady
    case balanced
    case responsive

    public var processNoise: Double {
        switch self {
        case .steady:
            return 0.20
        case .balanced:
            return 0.55
        case .responsive:
            return 1.20
        }
    }

    public var measurementNoise: Double {
        switch self {
        case .steady:
            return 3.5
        case .balanced:
            return 2.5
        case .responsive:
            return 1.8
        }
    }
}

/// Three-stage RSSI pipeline:
/// 1) reject CoreBluetooth sentinel (`127`) / non-finite samples and clamp to `[-100, -20]` dBm,
/// 2) 3-point sliding median to reject single-packet multipath spikes,
/// 3) 1D Kalman filter (`Q`, `R`) for smooth proximity tracking.
public struct KalmanRSSIFilter: Codable, Equatable, Sendable {
    public static let minimumValidRSSI: Double = -100.0
    public static let maximumValidRSSI: Double = -20.0
    public static let sentinelInvalidRSSI: Double = 127.0

    public private(set) var processNoise: Double
    public private(set) var measurementNoise: Double
    public private(set) var estimate: Double?
    public private(set) var errorCovariance: Double

    private var medianWindow: [Double] = []

    public init(preset: FilterSensitivityPreset = .balanced) {
        self.processNoise = preset.processNoise
        self.measurementNoise = preset.measurementNoise
        self.estimate = nil
        self.errorCovariance = 1.0
    }

    public init(processNoise: Double = 0.55, measurementNoise: Double = 2.5) {
        self.processNoise = max(0.0001, processNoise)
        self.measurementNoise = max(0.0001, measurementNoise)
        self.estimate = nil
        self.errorCovariance = 1.0
    }

    /// Updates filter parameters while preserving the current signal estimate.
    public mutating func apply(preset: FilterSensitivityPreset) {
        processNoise = preset.processNoise
        measurementNoise = preset.measurementNoise
    }

    /// Clears prior estimate and median history (for example after disconnect).
    public mutating func reset() {
        estimate = nil
        errorCovariance = 1.0
        medianWindow.removeAll(keepingCapacity: true)
    }

    /// Feeds one raw RSSI reading and returns the latest smoothed dBm value.
    /// Invalid sentinel readings (`127`, `NaN`, `Inf`) are ignored without polluting state.
    @discardableResult
    public mutating func update(rawRSSI: Double) -> Double? {
        guard rawRSSI.isFinite, rawRSSI != Self.sentinelInvalidRSSI else {
            return estimate
        }

        let clamped = min(max(rawRSSI, Self.minimumValidRSSI), Self.maximumValidRSSI)
        medianWindow.append(clamped)
        if medianWindow.count > 3 {
            medianWindow.removeFirst(medianWindow.count - 3)
        }

        let medianValue = Self.median(of: medianWindow)

        guard let currentEstimate = estimate else {
            estimate = medianValue
            errorCovariance = 1.0
            return medianValue
        }

        let innovation = medianValue - currentEstimate
        // Boost process noise when sustained approach raises RSSI significantly so returning to desk snaps quickly.
        let effectiveProcessNoise = innovation >= 5.0 ? max(processNoise * 4.0, 2.5) : processNoise
        let priorCovariance = errorCovariance + effectiveProcessNoise
        let kalmanGain = priorCovariance / (priorCovariance + measurementNoise)
        let updatedEstimate = currentEstimate + kalmanGain * (medianValue - currentEstimate)
        errorCovariance = (1.0 - kalmanGain) * priorCovariance
        estimate = updatedEstimate
        return updatedEstimate
    }

    private static func median(of values: [Double]) -> Double {
        let sorted = values.sorted()
        switch sorted.count {
        case 0:
            return 0
        case 1:
            return sorted[0]
        case 2:
            return (sorted[0] + sorted[1]) / 2.0
        default:
            return sorted[1]
        }
    }
}
