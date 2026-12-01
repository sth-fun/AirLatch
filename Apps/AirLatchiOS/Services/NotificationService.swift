import Foundation
import UserNotifications

/// Action dispatched when the user interacts with a Mode 3 unlock request notification.
public enum NotificationActionEvent: Sendable {
    case approveBackground(challengeID: UUID, expiresAt: Date?)
    case approveForegroundWithBiometry(challengeID: UUID, expiresAt: Date?)
    case openConfirmationPrompt(challengeID: UUID, macName: String?, expiresAt: Date?)
    case deny(challengeID: UUID)
}

private final class NotificationCenterDelegateProxy: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let onAction: @MainActor @Sendable (NotificationActionEvent) async -> Void

    init(onAction: @escaping @MainActor @Sendable (NotificationActionEvent) async -> Void) {
        self.onAction = onAction
        super.init()
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let category = notification.request.content.categoryIdentifier
        // In foreground, Mode 3 uses the dedicated in-app confirmation card instead of a duplicate banner.
        if category == NotificationService.standardUnlockCategoryID
            || category == NotificationService.forcedFaceIDUnlockCategoryID {
            return []
        }
        return [.banner, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        guard let rawChallengeID = userInfo[NotificationService.challengeIDUserInfoKey] as? String,
              let challengeID = UUID(uuidString: rawChallengeID)
        else {
            return
        }

        let expiresAt: Date?
        if let timestamp = userInfo[NotificationService.expiresAtUserInfoKey] as? TimeInterval {
            expiresAt = Date(timeIntervalSince1970: timestamp)
        } else {
            expiresAt = nil
        }

        let macName = userInfo[NotificationService.macNameUserInfoKey] as? String

        let event: NotificationActionEvent?
        switch response.actionIdentifier {
        case NotificationService.approveStandardActionID:
            event = .approveBackground(challengeID: challengeID, expiresAt: expiresAt)
        case NotificationService.approveForcedFaceIDActionID:
            event = .approveForegroundWithBiometry(challengeID: challengeID, expiresAt: expiresAt)
        case UNNotificationDefaultActionIdentifier:
            event = .openConfirmationPrompt(challengeID: challengeID, macName: macName, expiresAt: expiresAt)
        case NotificationService.denyActionID, UNNotificationDismissActionIdentifier:
            event = .deny(challengeID: challengeID)
        default:
            event = nil
        }

        if let event {
            await onAction(event)
        }
    }
}

/// Manages interactive Mode 3 unlock notifications and auto-lock status alerts on iOS.
@MainActor
public final class NotificationService {
    nonisolated static let standardUnlockCategoryID = "AIRLATCH_UNLOCK_CONFIRM_STANDARD"
    nonisolated static let forcedFaceIDUnlockCategoryID = "AIRLATCH_UNLOCK_CONFIRM_FORCED_FACEID"

    nonisolated static let approveStandardActionID = "APPROVE_UNLOCK_STANDARD"
    nonisolated static let approveForcedFaceIDActionID = "APPROVE_UNLOCK_FORCED"
    nonisolated static let denyActionID = "DENY_UNLOCK"

    nonisolated static let challengeIDUserInfoKey = "challengeID"
    nonisolated static let macNameUserInfoKey = "macName"
    nonisolated static let expiresAtUserInfoKey = "expiresAt"

    public private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    private var delegateProxy: NotificationCenterDelegateProxy?

    public init() {}

    public func configureCategories(
        onAction: @escaping @MainActor @Sendable (NotificationActionEvent) async -> Void
    ) {
        let proxy = NotificationCenterDelegateProxy(onAction: onAction)
        delegateProxy = proxy

        let center = UNUserNotificationCenter.current()
        center.delegate = proxy

        // Default Mode 3 action: requires device authentication when locked, executes in background without opening the app.
        let standardApprove = UNNotificationAction(
            identifier: Self.approveStandardActionID,
            title: String(localized: "Unlock Mac"),
            options: [.authenticationRequired]
        )

        // High-security optional action: brings AirLatch to foreground so LAContext performs explicit Face ID verification.
        let forcedFaceIDApprove = UNNotificationAction(
            identifier: Self.approveForcedFaceIDActionID,
            title: String(localized: "Unlock Mac"),
            options: [.foreground, .authenticationRequired]
        )

        let denyAction = UNNotificationAction(
            identifier: Self.denyActionID,
            title: String(localized: "Ignore"),
            options: [.destructive]
        )

        let standardCategory = UNNotificationCategory(
            identifier: Self.standardUnlockCategoryID,
            actions: [standardApprove, denyAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )

        let forcedCategory = UNNotificationCategory(
            identifier: Self.forcedFaceIDUnlockCategoryID,
            actions: [forcedFaceIDApprove, denyAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )

        center.setNotificationCategories([standardCategory, forcedCategory])

        Task {
            await refreshAuthorizationStatus()
        }
    }

    private nonisolated static func fetchNotificationAuthorizationStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    public func refreshAuthorizationStatus() async {
        authorizationStatus = await Self.fetchNotificationAuthorizationStatus()
    }

    @discardableResult
    public func requestAuthorization() async -> Bool {
        do {
            let granted = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
            await refreshAuthorizationStatus()
            return granted
        } catch {
            await refreshAuthorizationStatus()
            return false
        }
    }

    public func postUnlockRequestNotification(
        challengeID: UUID,
        macName: String,
        expiresAt: Date,
        forceBiometryConfirmation: Bool
    ) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Unlock \(macName)?")
        content.body = String(localized: "Tap Unlock Mac to confirm proximity unlock.")
        content.sound = .default
        content.categoryIdentifier = forceBiometryConfirmation
            ? Self.forcedFaceIDUnlockCategoryID
            : Self.standardUnlockCategoryID
        content.interruptionLevel = .timeSensitive
        content.userInfo = [
            Self.challengeIDUserInfoKey: challengeID.uuidString,
            Self.macNameUserInfoKey: macName,
            Self.expiresAtUserInfoKey: expiresAt.timeIntervalSince1970
        ]

        let request = UNNotificationRequest(
            identifier: unlockNotificationIdentifier(for: challengeID),
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    public func clearUnlockRequestNotification(challengeID: UUID) {
        let identifier = unlockNotificationIdentifier(for: challengeID)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    public func postMacAutoLockedNotification(macName: String) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "\(macName) Locked")
        content.body = String(localized: "AirLatch locked your Mac automatically when you moved away.")
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "airlatch-locked-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    private func unlockNotificationIdentifier(for challengeID: UUID) -> String {
        "airlatch-unlock-\(challengeID.uuidString)"
    }
}
