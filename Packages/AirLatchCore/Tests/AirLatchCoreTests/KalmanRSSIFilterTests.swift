import AirLatchProximity
import Foundation
import Testing

@Suite("KalmanRSSIFilter Tests")
struct KalmanRSSIFilterTests {
    @Test("Ignores CoreBluetooth sentinel 127 and non-finite readings without polluting state")
    func ignoresInvalidSentinelReadings() {
        var filter = KalmanRSSIFilter(preset: .balanced)

        #expect(filter.update(rawRSSI: 127) == nil)
        #expect(filter.update(rawRSSI: .nan) == nil)
        #expect(filter.update(rawRSSI: .infinity) == nil)
        #expect(filter.estimate == nil)

        let baseline = filter.update(rawRSSI: -64)
        #expect(baseline == -64)
        #expect(filter.update(rawRSSI: 127) == baseline)
        #expect(filter.update(rawRSSI: -.infinity) == baseline)
        #expect(filter.estimate == baseline)
    }

    @Test("Clamps out-of-range RSSI readings to [-100, -20] dBm")
    func clampsPhysicalBounds() {
        var lowFilter = KalmanRSSIFilter(preset: .balanced)
        #expect(lowFilter.update(rawRSSI: -140) == -100)

        var highFilter = KalmanRSSIFilter(preset: .balanced)
        #expect(highFilter.update(rawRSSI: -5) == -20)
    }

    @Test("Three-point median stage suppresses single-packet multipath spikes")
    func medianSuppressesSingleSpike() {
        var filter = KalmanRSSIFilter(preset: .balanced)
        _ = filter.update(rawRSSI: -60)
        _ = filter.update(rawRSSI: -60)
        let afterSpike = filter.update(rawRSSI: -98)!
        // Median of [-60, -60, -98] is -60, so estimate stays anchored at -60.
        #expect(afterSpike == -60)
    }

    @Test("Converges on step transition and reflects sensitivity preset responsiveness")
    func stepConvergenceAndPresets() {
        var steady = KalmanRSSIFilter(preset: .steady)
        var responsive = KalmanRSSIFilter(preset: .responsive)

        for _ in 0..<5 {
            _ = steady.update(rawRSSI: -58)
            _ = responsive.update(rawRSSI: -58)
        }

        for _ in 0..<4 {
            _ = steady.update(rawRSSI: -86)
            _ = responsive.update(rawRSSI: -86)
        }

        let steadyValue = steady.estimate!
        let responsiveValue = responsive.estimate!
        #expect(steadyValue < -58)
        #expect(responsiveValue < steadyValue)

        for _ in 0..<30 {
            _ = responsive.update(rawRSSI: -86)
        }
        #expect(abs(responsive.estimate! - (-86)) < 0.2)
    }

    @Test("Reset clears estimate and median window history")
    func resetClearsState() {
        var filter = KalmanRSSIFilter(preset: .balanced)
        _ = filter.update(rawRSSI: -62)
        _ = filter.update(rawRSSI: -63)
        #expect(filter.estimate != nil)

        filter.reset()
        #expect(filter.estimate == nil)
        #expect(filter.update(rawRSSI: -80) == -80)
    }

    @Test("Approach boost converges rapidly on sustained walk-back while median still blocks single spikes")
    func approachBoostConvergesQuicklyAfterMedian() {
        var balanced = KalmanRSSIFilter(preset: .balanced)
        var steady = KalmanRSSIFilter(preset: .steady)
        for _ in 0..<3 {
            _ = balanced.update(rawRSSI: -78)
            _ = steady.update(rawRSSI: -78)
        }
        #expect(balanced.estimate == -78)

        // Single strong multipath spike must be completely rejected by the 3-point median stage.
        let afterSpike = balanced.update(rawRSSI: -45)
        #expect(afterSpike == -78)
        _ = steady.update(rawRSSI: -45)

        // Sustained approach converges rapidly (>75% of +30 dBm step in 3 samples) while steady stays calmer.
        _ = balanced.update(rawRSSI: -48)
        _ = steady.update(rawRSSI: -48)
        let afterApproach = balanced.update(rawRSSI: -48)!
        let steadyApproach = steady.update(rawRSSI: -48)!
        #expect(afterApproach > -56.0)
        #expect(steadyApproach < afterApproach)
    }
}
