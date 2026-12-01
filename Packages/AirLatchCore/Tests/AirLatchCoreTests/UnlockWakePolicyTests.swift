import AirLatchProximity
import Foundation
import Testing

@Suite("UnlockWakePolicy Tests")
struct UnlockWakePolicyTests {
    @Test("Asleep display always waits the full display-asleep settle duration")
    func displayAsleepSettle() {
        #expect(
            UnlockWakePolicy.preTypeSettleMilliseconds(
                wasDisplayAsleep: true,
                wasScreenSaverActive: false,
                secondsSinceLastInput: 0
            ) == UnlockWakePolicy.displayAsleepSettleMilliseconds
        )
        #expect(
            UnlockWakePolicy.preTypeSettleMilliseconds(
                wasDisplayAsleep: true,
                wasScreenSaverActive: true,
                secondsSinceLastInput: 600
            ) == 1_200
        )
    }

    @Test("Active screensaver waits the idle/screensaver settle even when displays stay awake")
    func screenSaverActiveWithoutDisplaySleep() {
        #expect(
            UnlockWakePolicy.preTypeSettleMilliseconds(
                wasDisplayAsleep: false,
                wasScreenSaverActive: true,
                secondsSinceLastInput: 2
            ) == UnlockWakePolicy.idleOrScreenSaverSettleMilliseconds
        )
        #expect(
            UnlockWakePolicy.preTypeSettleMilliseconds(
                wasDisplayAsleep: false,
                wasScreenSaverActive: true,
                secondsSinceLastInput: 500
            ) == 1_000
        )
    }

    @Test("Extended user idle uses the idle settle threshold at 30 seconds and infinity")
    func extendedUserIdleSettle() {
        #expect(
            UnlockWakePolicy.preTypeSettleMilliseconds(
                wasDisplayAsleep: false,
                wasScreenSaverActive: false,
                secondsSinceLastInput: 30.0
            ) == UnlockWakePolicy.idleOrScreenSaverSettleMilliseconds
        )
        #expect(
            UnlockWakePolicy.preTypeSettleMilliseconds(
                wasDisplayAsleep: false,
                wasScreenSaverActive: false,
                secondsSinceLastInput: 600.0
            ) == 1_000
        )
        #expect(
            UnlockWakePolicy.preTypeSettleMilliseconds(
                wasDisplayAsleep: false,
                wasScreenSaverActive: false,
                secondsSinceLastInput: .infinity
            ) == 1_000
        )
    }

    @Test("Recently active lock screen keeps the short responsive settle window")
    func recentlyActiveLockScreen() {
        #expect(
            UnlockWakePolicy.preTypeSettleMilliseconds(
                wasDisplayAsleep: false,
                wasScreenSaverActive: false,
                secondsSinceLastInput: 0.0
            ) == UnlockWakePolicy.activeSettleMilliseconds
        )
        #expect(
            UnlockWakePolicy.preTypeSettleMilliseconds(
                wasDisplayAsleep: false,
                wasScreenSaverActive: false,
                secondsSinceLastInput: 5.0
            ) == 450
        )
        #expect(
            UnlockWakePolicy.preTypeSettleMilliseconds(
                wasDisplayAsleep: false,
                wasScreenSaverActive: false,
                secondsSinceLastInput: 29.9
            ) == 450
        )
    }
}
