import Foundation
import LocalAuthentication

/// Wraps `LAContext` for Face ID / Touch ID / Passcode verification prior to unlock actions.
@MainActor
public final class LocalAuthService {
    public init() {}

    /// Human-readable name of the device's available authentication method.
    public var biometryDisplayName: String {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return String(localized: "Passcode")
        }
        switch context.biometryType {
        case .faceID:
            return String(localized: "Face ID")
        case .touchID:
            return String(localized: "Touch ID")
        case .opticID:
            return String(localized: "Optic ID")
        case .none:
            return String(localized: "Passcode")
        @unknown default:
            return String(localized: "Biometrics")
        }
    }

    /// SF Symbol representing the device's available biometric mechanism.
    public var biometrySystemImage: String {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return "lock.shield"
        }
        switch context.biometryType {
        case .faceID:
            return "faceid"
        case .touchID:
            return "touchid"
        case .opticID:
            return "opticid"
        case .none:
            return "lock.shield"
        @unknown default:
            return "lock.shield"
        }
    }

    /// Evaluates biometrics (falling back to device passcode when biometrics are unavailable).
    public func authenticate(reason: String) async throws {
        let context = LAContext()
        context.localizedFallbackTitle = String(localized: "Use Passcode")

        var authError: NSError?
        let policy: LAPolicy = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError)
            ? .deviceOwnerAuthenticationWithBiometrics
            : .deviceOwnerAuthentication

        _ = try await context.evaluatePolicy(policy, localizedReason: reason)
    }
}
