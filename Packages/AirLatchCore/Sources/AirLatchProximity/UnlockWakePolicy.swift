import Foundation

/// Deterministic timing and idle settle policy for macOS lock-screen password injection.
public struct UnlockWakePolicy: Sendable {
    public static let idleSettleThresholdSeconds: TimeInterval = 30
    public static let activeSettleMilliseconds = 450
    public static let idleOrScreenSaverSettleMilliseconds = 1_000
    public static let displayAsleepSettleMilliseconds = 1_200
    public static let postScreenSaverDismissSettleMilliseconds = 500
    public static let screenSaverDismissPollTimeoutMilliseconds = 1_200
    public static let screenSaverDismissPollIntervalMilliseconds = 100
    public static let wakeGestureShiftHoldMilliseconds = 15
    public static let inputSourceSwitchSettleMilliseconds = 40
    public static let keyHoldMilliseconds = 10
    public static let clearSelectToDeleteMilliseconds = 30
    public static let postClearSettleMilliseconds = 60
    public static let characterHoldMilliseconds = 6
    public static let characterIntervalMilliseconds = 18
    public static let preSubmitSettleMilliseconds = 80
    public static let returnHoldMilliseconds = 15

    public static func preTypeSettleMilliseconds(
        wasDisplayAsleep: Bool,
        wasScreenSaverActive: Bool,
        secondsSinceLastInput: TimeInterval
    ) -> Int {
        if wasDisplayAsleep {
            return displayAsleepSettleMilliseconds
        }
        if wasScreenSaverActive
            || !secondsSinceLastInput.isFinite
            || secondsSinceLastInput >= idleSettleThresholdSeconds {
            return idleOrScreenSaverSettleMilliseconds
        }
        return activeSettleMilliseconds
    }
}
