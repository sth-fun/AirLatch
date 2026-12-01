import AirLatchProtocol
import Foundation
import Security

/// Errors raised by iOS Keychain persistence for the pairing payload.
public enum iOSKeychainError: Error, LocalizedError, Sendable {
    case encodingFailed
    case keychainFailure(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .encodingFailed:
            return String(localized: "Failed to encode pairing payload.")
        case .keychainFailure(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return String(localized: "Keychain error: \(message)")
        }
    }
}

/// Persists the Mac pairing secret in the iOS Keychain using `AfterFirstUnlockThisDeviceOnly`
/// so background BLE State Restoration can answer HMAC challenges while the iPhone is locked.
@MainActor
public final class iOSKeychainStore {
    private static let pairingAccount = "paired-mac-payload"

    public init() {}

    public func savePairingPayload(_ payload: PairingPayload) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else {
            throw iOSKeychainError.encodingFailed
        }

        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KeychainConstants.iosPairingService,
            kSecAttrAccount as String: Self.pairingAccount
        ]

        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(matchQuery as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw iOSKeychainError.keychainFailure(updateStatus)
        }

        var addQuery = matchQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        addQuery[kSecAttrSynchronizable as String] = kCFBooleanFalse

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw iOSKeychainError.keychainFailure(addStatus)
        }
    }

    public func loadPairingPayload() throws -> PairingPayload? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KeychainConstants.iosPairingService,
            kSecAttrAccount as String: Self.pairingAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return nil }
            return try JSONDecoder().decode(PairingPayload.self, from: data)
        case errSecItemNotFound:
            return nil
        default:
            throw iOSKeychainError.keychainFailure(status)
        }
    }

    public func clearPairingPayload() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KeychainConstants.iosPairingService,
            kSecAttrAccount as String: Self.pairingAccount
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw iOSKeychainError.keychainFailure(status)
        }
    }
}
