import AirLatchProtocol
import Foundation
import OpenDirectory
import Security

/// Active macOS Keychain backend used for credential storage.
public enum KeychainBackend: String, Sendable {
    case dataProtection = "Data Protection Keychain"
    case legacyLogin = "Legacy Login Keychain"
}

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
            return "Password cannot be empty."
        case .passwordVerificationFailed:
            return "The entered password does not match your macOS login password."
        case .openDirectoryUnavailable(let detail):
            return "Unable to verify password against local macOS account: \(detail)"
        case .encodingFailed:
            return "Failed to encode credential payload."
        case .keychainFailure(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return "Keychain error: \(message)"
        }
    }
}

/// Two-tier macOS Keychain store:
/// 1) Prefers Data Protection Keychain (`kSecUseDataProtectionKeychain = true`) for zero-prompt upgrades.
/// 2) Automatically falls back to Legacy Login Keychain on `errSecMissingEntitlement (-34018)` for unsigned builds.
@MainActor
public final class MacKeychainStore {
    private static let pairingAccount = "pairing-payload"
    private static let unlockPasswordAccount = "mac-login-password"

    public private(set) var activeBackend: KeychainBackend

    public init() {
        self.activeBackend = .dataProtection
        self.activeBackend = probeBackend()
    }

    /// Checks whether the Data Protection Keychain entitlement is active in the current build.
    @discardableResult
    public func probeBackend() -> KeychainBackend {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: KeychainConstants.macPairingService,
            kSecAttrAccount as String: Self.pairingAccount,
            kSecUseDataProtectionKeychain as String: true,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        let backend: KeychainBackend = (status == errSecMissingEntitlement) ? .legacyLogin : .dataProtection
        activeBackend = backend
        return backend
    }

    // MARK: - Pairing Payload

    public func savePairingPayload(_ payload: PairingPayload) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else {
            throw MacKeychainError.encodingFailed
        }
        try saveData(data, service: KeychainConstants.macPairingService, account: Self.pairingAccount)
    }

    public func loadPairingPayload() throws -> PairingPayload? {
        guard let data = try readData(
            service: KeychainConstants.macPairingService,
            account: Self.pairingAccount
        ) else {
            return nil
        }
        return try JSONDecoder().decode(PairingPayload.self, from: data)
    }

    public func clearPairingPayload() throws {
        try deleteData(service: KeychainConstants.macPairingService, account: Self.pairingAccount)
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
        try saveData(data, service: KeychainConstants.macUnlockService, account: Self.unlockPasswordAccount)
    }

    public func loadUnlockPassword() throws -> String? {
        guard let data = try readData(
            service: KeychainConstants.macUnlockService,
            account: Self.unlockPasswordAccount
        ) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func hasUnlockPassword() -> Bool {
        (try? loadUnlockPassword()) != nil
    }

    public func clearUnlockPassword() throws {
        try deleteData(service: KeychainConstants.macUnlockService, account: Self.unlockPasswordAccount)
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

    // MARK: - Two-Tier Keychain Primitives

    private func saveData(_ data: Data, service: String, account: String) throws {
        do {
            try writeData(data, service: service, account: account, useDataProtection: true)
            activeBackend = .dataProtection
        } catch MacKeychainError.keychainFailure(errSecMissingEntitlement) {
            try writeData(data, service: service, account: account, useDataProtection: false)
            activeBackend = .legacyLogin
        }
    }

    private func writeData(
        _ data: Data,
        service: String,
        account: String,
        useDataProtection: Bool
    ) throws {
        var matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if useDataProtection {
            matchQuery[kSecUseDataProtectionKeychain as String] = true
        }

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
        do {
            let result = try queryData(service: service, account: account, useDataProtection: true)
            activeBackend = .dataProtection
            return result
        } catch MacKeychainError.keychainFailure(errSecMissingEntitlement) {
            let result = try queryData(service: service, account: account, useDataProtection: false)
            activeBackend = .legacyLogin
            return result
        }
    }

    private func queryData(
        service: String,
        account: String,
        useDataProtection: Bool
    ) throws -> Data? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if useDataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
        }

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
        for useDP in [true, false] {
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account
            ]
            if useDP {
                query[kSecUseDataProtectionKeychain as String] = true
            }
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound && status != errSecMissingEntitlement {
                throw MacKeychainError.keychainFailure(status)
            }
        }
    }
}
