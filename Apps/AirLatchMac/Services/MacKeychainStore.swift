import AirLatchProtocol
import Foundation
import OpenDirectory
import Security

/// Errors thrown by macOS Keychain operations and local account password verification.
public enum MacKeychainError: Error, LocalizedError, Sendable {
    case emptyPassword
    case passwordVerificationFailed
    case openDirectoryUnavailable(String)
    case encodingFailed
    case keychainFailure(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .emptyPassword:
            return String(localized: "Password cannot be empty.")
        case .passwordVerificationFailed:
            return String(localized: "The entered password does not match your macOS login password.")
        case .openDirectoryUnavailable(let detail):
            return String(localized: "Unable to verify password against local macOS account: \(detail)")
        case .encodingFailed:
            return String(localized: "Failed to encode credential payload.")
        case .keychainFailure(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return String(localized: "Keychain error: \(message)")
        }
    }
}

/// Device-local Data Protection Keychain store (`kSecUseDataProtectionKeychain = true`,
/// `kSecAttrSynchronizable = false`) for Mac pairing secrets and unlock credentials.
@MainActor
public final class MacKeychainStore {
    private static let pairingAccount = "pairing-payload"
    private static let unlockPasswordAccount = "mac-login-password"

    private let pairingService: String
    private let unlockService: String

    public init(
        pairingService: String = KeychainConstants.macPairingService,
        unlockService: String = KeychainConstants.macUnlockService
    ) {
        self.pairingService = pairingService
        self.unlockService = unlockService
    }

    // MARK: - Pairing Payload

    public func savePairingPayload(_ payload: PairingPayload) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else {
            throw MacKeychainError.encodingFailed
        }
        try saveData(data, service: pairingService, account: Self.pairingAccount)
    }

    public func loadPairingPayload() throws -> PairingPayload? {
        guard let data = try readData(
            service: pairingService,
            account: Self.pairingAccount
        ) else {
            return nil
        }
        return try JSONDecoder().decode(PairingPayload.self, from: data)
    }

    public func clearPairingPayload() throws {
        try deleteData(service: pairingService, account: Self.pairingAccount)
    }

    // MARK: - Mac Unlock Password

    /// Verifies `password` against the local OpenDirectory user record before storing in Keychain.
    public func verifyAndSaveUnlockPassword(_ password: String) async throws {
        guard !password.isEmpty else {
            throw MacKeychainError.emptyPassword
        }
        try await Task.detached(priority: .userInitiated) {
            try Self.verifyCurrentUserPassword(password)
        }.value
        guard let data = password.data(using: .utf8) else {
            throw MacKeychainError.encodingFailed
        }
        try saveData(data, service: unlockService, account: Self.unlockPasswordAccount)
    }

    public func loadUnlockPassword() throws -> String? {
        guard let data = try readData(
            service: unlockService,
            account: Self.unlockPasswordAccount
        ) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func hasUnlockPassword() -> Bool {
        itemExists(service: unlockService, account: Self.unlockPasswordAccount)
    }

    public func clearUnlockPassword() throws {
        try deleteData(service: unlockService, account: Self.unlockPasswordAccount)
    }

    /// Validates a candidate password against the current macOS account via OpenDirectory.
    public nonisolated static func verifyCurrentUserPassword(_ password: String) throws {
        guard !password.isEmpty else {
            throw MacKeychainError.emptyPassword
        }
        do {
            let session = ODSession.default()
            let node = try ODNode(session: session, type: ODNodeType(kODNodeTypeLocalNodes))
            let record = try node.record(
                withRecordType: kODRecordTypeUsers,
                name: NSUserName(),
                attributes: nil
            )
            try record.verifyPassword(password)
        } catch let error as MacKeychainError {
            throw error
        } catch {
            let nsError = error as NSError
            if nsError.domain == ODFrameworkErrorDomain,
               nsError.code == Int(kODErrorCredentialsInvalid.rawValue) {
                throw MacKeychainError.passwordVerificationFailed
            }
            throw MacKeychainError.openDirectoryUnavailable(nsError.localizedDescription)
        }
    }

    // MARK: - Data Protection Keychain Primitives

    private func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true
        ]
    }

    private func itemExists(service: String, account: String) -> Bool {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    private func saveData(_ data: Data, service: String, account: String) throws {
        let matchQuery = baseQuery(service: service, account: account)

        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(matchQuery as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw MacKeychainError.keychainFailure(updateStatus)
        }

        var addQuery = matchQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        addQuery[kSecAttrSynchronizable as String] = kCFBooleanFalse

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw MacKeychainError.keychainFailure(addStatus)
        }
    }

    private func readData(service: String, account: String) throws -> Data? {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            return result as? Data
        case errSecItemNotFound:
            return nil
        default:
            throw MacKeychainError.keychainFailure(status)
        }
    }

    private func deleteData(service: String, account: String) throws {
        let query = baseQuery(service: service, account: account)
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw MacKeychainError.keychainFailure(status)
        }
    }
}
