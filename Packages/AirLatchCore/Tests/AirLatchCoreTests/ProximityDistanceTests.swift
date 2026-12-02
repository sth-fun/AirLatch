import AirLatchProtocol
import AirLatchProximity
import Foundation
import Testing

@Suite("ProximityDistanceEstimator & Meter Configuration Tests")
struct ProximityDistanceTests {
    @Test("Default estimator aligns reference 1.0 m and standard thresholds monotonically")
    func defaultEstimatorMappingAndMonotonicity() {
        let estimator = ProximityDistanceEstimator()
        #expect(abs(estimator.estimatedMeters(forRSSI: -50) - 1.0) < 0.001)

        let unlockMeters = estimator.estimatedMeters(forRSSI: -56)
        let lockMeters = estimator.estimatedMeters(forRSSI: -62)
        #expect(unlockMeters > 1.8 && unlockMeters < 2.0)
        #expect(lockMeters > 3.4 && lockMeters < 3.6)
        #expect(lockMeters > unlockMeters)

        // Round-trip meters -> RSSI -> meters within typical range.
        for target in [0.5, 1.0, 2.5, 4.0, 7.5] {
            let rssi = estimator.rssi(forMeters: target)
            let recovered = estimator.estimatedMeters(forRSSI: rssi)
            #expect(abs(recovered - target) < 0.01)
        }
    }

    @Test("Estimator clamps extreme bounds and formats labels cleanly")
    func boundsClampingAndFormatting() {
        let estimator = ProximityDistanceEstimator()

        #expect(estimator.estimatedMeters(forRSSI: 10) == ProximityDistanceEstimator.minimumMeters)
        #expect(estimator.estimatedMeters(forRSSI: -120) == ProximityDistanceEstimator.maximumMeters)
        #expect(estimator.rssi(forMeters: 0.01) <= -20.0)
        #expect(estimator.rssi(forMeters: 100.0) >= -100.0)

        #expect(ProximityDistanceEstimator.formatMeters(nil) == "--")
        #expect(ProximityDistanceEstimator.formatMeters(.nan) == "--")
        #expect(ProximityDistanceEstimator.formatMeters(1.24) == "~1.2 m")
        #expect(ProximityDistanceEstimator.formatMeters(15.0) == ">15 m")

        #expect(ProximityDistanceEstimator.formatCompactMeters(nil) == nil)
        #expect(ProximityDistanceEstimator.formatCompactMeters(.nan) == nil)
        #expect(ProximityDistanceEstimator.formatCompactMeters(0.1) == "0.3m")
        #expect(ProximityDistanceEstimator.formatCompactMeters(1.24) == "1.2m")
        #expect(ProximityDistanceEstimator.formatCompactMeters(15.0) == ">15m")
    }

    @Test("Meter threshold setters preserve 6 dBm hysteresis deadband")
    func meterSettersPreserveHysteresisDeadband() {
        var config = ProximityConfig()
        config.setLockDistanceMeters(5.0)
        #expect(abs(config.lockDistanceMeters - 5.0) < 0.05)

        // Setting unlock distance farther than lock distance still preserves >= 6 dBm gap.
        config.setUnlockDistanceMeters(6.0)
        #expect(config.unlockThresholdRSSI - config.lockThresholdRSSI >= 6.0)

        // Setting lock distance very close automatically tightens unlock threshold if needed.
        config.setLockDistanceMeters(1.2)
        #expect(config.unlockThresholdRSSI - config.lockThresholdRSSI >= 6.0)
    }

    @Test("Single away distance automatically derives balanced desk unlock distance")
    func awayLockDistanceDerivesDeskUnlockDistance() {
        var config = ProximityConfig()
        for awayMeters in [1.0, 1.1, 1.5, 2.0, 3.5, 6.0, 8.0] {
            config.setAwayLockDistanceMeters(awayMeters)
            #expect(abs(config.lockDistanceMeters - awayMeters) < 0.05)
            #expect(config.unlockDistanceMeters >= 0.50 && config.unlockDistanceMeters <= 3.05)
            #expect(config.unlockDistanceMeters < awayMeters)
            #expect(config.unlockThresholdRSSI - config.lockThresholdRSSI >= 6.0)
        }
    }

    @Test("Median RSSI filters invalid values and resolves odd or even sample counts")
    func medianRSSIHandlesOutliersAndEmptyInputs() {
        #expect(ProximityDistanceEstimator.medianRSSI(of: []) == nil)
        #expect(ProximityDistanceEstimator.medianRSSI(of: [127, .nan, -110]) == nil)
        #expect(ProximityDistanceEstimator.medianRSSI(of: [-51, -92, -49, -50, -48]) == -50.0)
        #expect(ProximityDistanceEstimator.medianRSSI(of: [-52, -48, -50, -54]) == -51.0)
    }

    @Test("Two-point calibration solves 1 m reference and path-loss slope and rejects invalid pairs")
    func twoPointCalibrationSolvesModelAndValidatesInputs() {
        let calibrated = ProximityDistanceEstimator.calibrated(
            nearMeters: 1.0,
            nearRSSI: -48.0,
            farMeters: 3.0,
            farRSSI: -58.0
        )
        #expect(calibrated != nil)
        if let calibrated {
            #expect(abs(calibrated.referenceRSSIAtOneMeter - (-48.0)) < 0.01)
            #expect(abs(calibrated.pathLossExponent - 2.096) < 0.02)
            #expect(abs(calibrated.estimatedMeters(forRSSI: -58.0) - 3.0) < 0.05)
        }

        // Far signal stronger, nearly flat/unphysical slope, or close distance pair is rejected.
        #expect(
            ProximityDistanceEstimator.calibrated(
                nearMeters: 1.0,
                nearRSSI: -55.0,
                farMeters: 3.0,
                farRSSI: -52.0
            ) == nil
        )
        #expect(
            ProximityDistanceEstimator.calibrated(
                nearMeters: 1.0,
                nearRSSI: -50.0,
                farMeters: 3.0,
                farRSSI: -52.0
            ) == nil
        )
        #expect(
            ProximityDistanceEstimator.calibrated(
                nearMeters: 1.0,
                nearRSSI: -50.0,
                farMeters: 1.1,
                farRSSI: -55.0
            ) == nil
        )
    }

    @Test("Applying calibrated estimator preserves lock distance meters and hysteresis gap")
    func applyingCalibratedEstimatorPreservesLockDistance() {
        var config = ProximityConfig()
        config.setAwayLockDistanceMeters(3.5)

        let customEstimator = ProximityDistanceEstimator(
            referenceRSSIAtOneMeter: -47.0,
            pathLossExponent: 2.0
        )
        config.applyCalibratedEstimator(customEstimator)

        #expect(abs(config.referenceRSSIAtOneMeter - (-47.0)) < 0.01)
        #expect(abs(config.pathLossExponent - 2.0) < 0.01)
        #expect(abs(config.lockDistanceMeters - 3.5) < 0.05)
        #expect(config.unlockThresholdRSSI - config.lockThresholdRSSI >= 6.0)
    }

    @Test("Legacy partial JSON decodes with V2 estimator defaults and caps away lock at 8 meters")
    func backwardCompatibleConfigDecodingAndUpperBoundClamp() throws {
        let legacyJSON = #"{"isEnabled":true,"unlockMode":"autoUnlock","lockThresholdRSSI":-78,"unlockThresholdRSSI":-70}"#
        let decoded = try JSONDecoder().decode(ProximityConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.unlockMode == .autoUnlock)
        #expect(decoded.referenceRSSIAtOneMeter == ProximityDistanceEstimator.defaultReferenceRSSIAtOneMeter)
        #expect(decoded.pathLossExponent == ProximityDistanceEstimator.defaultPathLossExponent)
        #expect(decoded.unlockDebounceSamples == 3)

        var bounded = ProximityConfig()
        bounded.setAwayLockDistanceMeters(10.0)
        #expect(abs(bounded.lockDistanceMeters - 8.0) < 0.05)
    }
}
