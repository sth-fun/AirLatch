import Foundation

/// Protocol-wide BLE UUIDs, timing defaults, and URL constants shared between macOS and iOS.
public enum BLEConstants: Sendable {
    public static let primaryServiceUUIDString = "A17A0001-7F3E-4C2A-9B1D-5E8F2C4A6D01"
    public static let authChallengeCharacteristicUUIDString = "A17A0002-7F3E-4C2A-9B1D-5E8F2C4A6D01"
    public static let encryptedCommandCharacteristicUUIDString = "A17A0003-7F3E-4C2A-9B1D-5E8F2C4A6D01"
    public static let macStatusCharacteristicUUIDString = "A17A0004-7F3E-4C2A-9B1D-5E8F2C4A6D01"

    public static let primaryServiceUUID = UUID(uuidString: primaryServiceUUIDString)!
    public static let authChallengeCharacteristicUUID = UUID(uuidString: authChallengeCharacteristicUUIDString)!
    public static let encryptedCommandCharacteristicUUID = UUID(uuidString: encryptedCommandCharacteristicUUIDString)!
    public static let macStatusCharacteristicUUID = UUID(uuidString: macStatusCharacteristicUUIDString)!

    public static let peripheralRestoreIdentifier = "app.sthfun.airlatch.ios.peripheral"
    public static let protocolVersion: UInt8 = 1

    public static let pairingURLScheme = "airlatch"
    public static let pairingURLHost = "pair"

    public static let authTimestampToleranceSeconds: TimeInterval = 60
    public static let defaultUnlockRequestTTLSeconds: TimeInterval = 30
}

/// Keychain service identifiers defined by the AirLatch security architecture.
public enum KeychainConstants: Sendable {
    public static let macUnlockService = "app.sthfun.airlatch.mac.unlock"
    public static let macPairingService = "app.sthfun.airlatch.mac.pairing"
    public static let iosPairingService = "app.sthfun.airlatch.ios.pairing"
}
