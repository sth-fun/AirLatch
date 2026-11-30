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
            return "Passcode"
        }
        switch context.biometryType {
        case .faceID:
            return "Face ID"
        case .touchID:
            return "Touch ID"
        case .opticID:
            return "Optic ID"
        case .none:
            return "Passcode"
        @unknown default:
            return "Biometrics"
        }
    }

    /// Evaluates biometrics (falling back to device passcode when biometrics are unavailable).
    public func authenticate(reason: String) async throws {
        let context = LAContext()
        context.localizedFallbackTitle = "Use Passcode"

        var authError: NSError?
        let policy: LAPolicy = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError)
            ? .deviceOwnerAuthenticationWithBiometrics
            : .deviceOwnerAuthentication

        _ = try await context.evaluatePolicy(policy, localizedReason: reason)
    }
}
