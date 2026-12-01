import AirLatchProtocol
import Foundation
import Observation

/// Pending Mode 3 unlock confirmation presented in-app or via notification.
public struct PendingUnlockRequest: Equatable, Sendable {
    public let challengeID: UUID
    public let macName: String
    public let expiresAt: Date
}

/// Central `@MainActor` coordinator for the iOS Companion app.
@MainActor
@Observable
public final class CompanionController {
    private static let beaconEnabledDefaultsKey = "app.sthfun.airlatch.ios.beaconEnabled"
    private static let requireFaceIDDefaultsKey = "app.sthfun.airlatch.ios.requireFaceID"
    private static let autoLockAlertDefaultsKey = "app.sthfun.airlatch.ios.autoLockAlert"

    public let keychainStore: iOSKeychainStore
    public let localAuth: LocalAuthService
    public let notifications: NotificationService
    public let peripheralManager: iOSPeripheralManager

    public private(set) var pairingPayload: PairingPayload?
    public private(set) var latestMacStatus: MacStatusPayload?
    public private(set) var pendingUnlockRequest: PendingUnlockRequest?
    public private(set) var pendingCountdownSeconds: Int = 0
    public private(set) var errorBanner: String?
    public private(set) var infoBanner: String?

    public var isBeaconEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isBeaconEnabled, forKey: Self.beaconEnabledDefaultsKey)
            syncPeripheralConfiguration()
        }
    }

    public var requireFaceIDForUnlock: Bool {
        didSet {
            UserDefaults.standard.set(requireFaceIDForUnlock, forKey: Self.requireFaceIDDefaultsKey)
        }
    }

    public var notifyOnMacAutoLock: Bool {
        didSet {
            UserDefaults.standard.set(notifyOnMacAutoLock, forKey: Self.autoLockAlertDefaultsKey)
        }
    }

    private var countdownTask: Task<Void, Never>?
    private var lastAutoLockNotifiedTimestamp: Date?

    public init() {
        let keychain = iOSKeychainStore()
        let auth = LocalAuthService()
        let notificationService = NotificationService()
        let peripheral = iOSPeripheralManager()

        let defaults = UserDefaults.standard
        let initialBeacon = defaults.object(forKey: Self.beaconEnabledDefaultsKey) as? Bool ?? true
        let initialRequireFaceID = defaults.object(forKey: Self.requireFaceIDDefaultsKey) as? Bool ?? false
        let initialAutoLockAlert = defaults.object(forKey: Self.autoLockAlertDefaultsKey) as? Bool ?? true

        self.keychainStore = keychain
        self.localAuth = auth
        self.notifications = notificationService
        self.peripheralManager = peripheral
        self.isBeaconEnabled = initialBeacon
        self.requireFaceIDForUnlock = initialRequireFaceID
        self.notifyOnMacAutoLock = initialAutoLockAlert
        self.pairingPayload = try? keychain.loadPairingPayload()

        wireCallbacks()
        notificationService.configureCategories { [weak self] action in
            await self?.handleNotificationAction(action)
        }
        syncPeripheralConfiguration()
    }

    // MARK: - Derived UI State

    public var isPaired: Bool {
        pairingPayload != nil
    }

    public var displayMacName: String {
        latestMacStatus?.macName ?? pairingPayload?.macName ?? String(localized: "Paired Mac")
    }

    public var isMacConnected: Bool {
        peripheralManager.connectionState == .centralAuthenticated
    }

    // MARK: - Pairing Lifecycle

    public func pair(fromURLString rawString: String) {
        do {
            let payload = try PairingPayload.from(pairingURLString: rawString)
            try applyPairedPayload(payload)
        } catch {
            errorBanner = String(localized: "Invalid pairing link or QR payload.")
        }
    }

    public func pair(fromURL url: URL) {
        do {
            let payload = try PairingPayload.from(pairingURL: url)
            try applyPairedPayload(payload)
        } catch {
            errorBanner = String(localized: "Invalid AirLatch pairing URL.")
        }
    }

    public func unpair() {
        do {
            try keychainStore.clearPairingPayload()
            pairingPayload = nil
            latestMacStatus = nil
            clearPendingRequest()
            errorBanner = nil
            infoBanner = nil
            syncPeripheralConfiguration()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    private func applyPairedPayload(_ payload: PairingPayload) throws {
        try keychainStore.savePairingPayload(payload)
        pairingPayload = payload
        latestMacStatus = nil
        clearPendingRequest()
        errorBanner = nil
        infoBanner = String(localized: "Paired with \(payload.macName).")
        syncPeripheralConfiguration()

        Task {
            _ = await notifications.requestAuthorization()
        }
    }

    // MARK: - Remote Actions & Mode 3 Confirmation

    public func sendRemoteLock() {
        Task {
            let sent = await peripheralManager.sendCommand(.lock())
            if !sent {
                errorBanner = String(localized: "Mac is not connected over Bluetooth.")
            }
        }
    }

    public func sendRemoteUnlock() {
        Task {
            do {
                if requireFaceIDForUnlock {
                    try await localAuth.authenticate(reason: String(localized: "Verify to unlock \(displayMacName)"))
                }
                let sent = await peripheralManager.sendCommand(.unlock())
                if !sent {
                    errorBanner = String(localized: "Mac is not connected over Bluetooth.")
                }
            } catch {
                errorBanner = String(localized: "Authentication cancelled.")
            }
        }
    }

    public func togglePause30Minutes() {
        Task {
            let isPaused = latestMacStatus?.isPaused == true
            let command: AirLatchCommand = isPaused
                ? .resume()
                : .pause(durationSeconds: 30 * 60)
            let sent = await peripheralManager.sendCommand(command)
            if !sent {
                errorBanner = String(localized: "Mac is not connected over Bluetooth.")
            }
        }
    }

    public func approvePendingUnlock(requireBiometryCheck: Bool = true) {
        guard let pending = pendingUnlockRequest else { return }
        guard Date() <= pending.expiresAt else {
            clearPendingRequest()
            errorBanner = String(localized: "Unlock request expired.")
            return
        }

        Task {
            do {
                if requireBiometryCheck && requireFaceIDForUnlock {
                    try await localAuth.authenticate(reason: String(localized: "Verify to unlock \(pending.macName)"))
                }
                let sent = await peripheralManager.sendCommand(
                    .approveUnlock(challengeID: pending.challengeID)
                )
                if sent {
                    clearPendingRequest()
                    errorBanner = nil
                } else {
                    errorBanner = String(localized: "Mac disconnected before approval could be sent.")
                }
            } catch {
                errorBanner = String(localized: "Authentication failed or cancelled.")
            }
        }
    }

    public func denyPendingUnlock() {
        guard let pending = pendingUnlockRequest else { return }
        let challengeID = pending.challengeID
        clearPendingRequest()
        Task {
            _ = await peripheralManager.sendCommand(.denyUnlock(challengeID: challengeID))
        }
    }

    public func requestNotificationPermission() {
        Task {
            _ = await notifications.requestAuthorization()
        }
    }

    // MARK: - Internal Wiring & Notification Handling

    private func wireCallbacks() {
        peripheralManager.onCommandReceived = { [weak self] command, timestamp in
            self?.handleIncomingMacCommand(command, at: timestamp)
        }

        peripheralManager.onMacStatusReceived = { [weak self] payload, _ in
            self?.handleIncomingMacStatus(payload)
        }
    }

    private func syncPeripheralConfiguration() {
        peripheralManager.updateConfiguration(
            pairingPayload: pairingPayload,
            isBeaconEnabled: isBeaconEnabled
        )
    }

    private func handleIncomingMacCommand(_ command: AirLatchCommand, at now: Date) {
        switch command.kind {
        case .unlockRequest:
            guard let challengeID = command.challengeID,
                  let expiresAt = command.expiresAt,
                  now < expiresAt
            else {
                return
            }
            let macName = command.macName ?? displayMacName
            let request = PendingUnlockRequest(
                challengeID: challengeID,
                macName: macName,
                expiresAt: expiresAt
            )
            setPendingRequest(request)
            notifications.postUnlockRequestNotification(
                challengeID: challengeID,
                macName: macName,
                expiresAt: expiresAt,
                forceBiometryConfirmation: requireFaceIDForUnlock
            )

        case .denyUnlock:
            if let challengeID = command.challengeID,
               pendingUnlockRequest?.challengeID == challengeID {
                clearPendingRequest()
            } else if let challengeID = command.challengeID {
                notifications.clearUnlockRequestNotification(challengeID: challengeID)
            }

        case .lock, .unlock, .pause, .resume, .approveUnlock:
            break
        }
    }

    private func handleIncomingMacStatus(_ payload: MacStatusPayload) {
        let previousLockStatus = latestMacStatus?.lockStatus
        latestMacStatus = payload

        if payload.pendingChallengeID == nil, pendingUnlockRequest != nil, payload.lockStatus == .unlocked {
            clearPendingRequest()
        }

        if notifyOnMacAutoLock,
           payload.event == .autoLocked,
           payload.lockStatus == .locked,
           previousLockStatus != .locked || lastAutoLockNotifiedTimestamp != payload.timestamp {
            lastAutoLockNotifiedTimestamp = payload.timestamp
            notifications.postMacAutoLockedNotification(macName: payload.macName)
        }
    }

    private func handleNotificationAction(_ action: NotificationActionEvent) async {
        switch action {
        case .approveBackground(let challengeID, let expiresAt):
            if let expiresAt, Date() > expiresAt {
                clearPendingRequest()
                notifications.clearUnlockRequestNotification(challengeID: challengeID)
                return
            }
            _ = await peripheralManager.sendCommand(.approveUnlock(challengeID: challengeID))
            clearPendingRequest()
            notifications.clearUnlockRequestNotification(challengeID: challengeID)

        case .approveForegroundWithBiometry(let challengeID, let expiresAt):
            if let expiresAt, Date() > expiresAt {
                clearPendingRequest()
                notifications.clearUnlockRequestNotification(challengeID: challengeID)
                errorBanner = String(localized: "Unlock request expired.")
                return
            }
            do {
                try await localAuth.authenticate(reason: String(localized: "Verify to unlock \(displayMacName)"))
                _ = await peripheralManager.sendCommand(.approveUnlock(challengeID: challengeID))
                clearPendingRequest()
                notifications.clearUnlockRequestNotification(challengeID: challengeID)
                errorBanner = nil
            } catch {
                errorBanner = String(localized: "Biometric verification cancelled.")
            }

        case .openConfirmationPrompt(let challengeID, let macName, let expiresAt):
            let resolvedExpiry = expiresAt ?? Date().addingTimeInterval(BLEConstants.defaultUnlockRequestTTLSeconds)
            guard Date() <= resolvedExpiry else {
                clearPendingRequest()
                notifications.clearUnlockRequestNotification(challengeID: challengeID)
                errorBanner = String(localized: "Unlock request expired.")
                return
            }
            if pendingUnlockRequest?.challengeID != challengeID {
                setPendingRequest(
                    PendingUnlockRequest(
                        challengeID: challengeID,
                        macName: macName ?? displayMacName,
                        expiresAt: resolvedExpiry
                    )
                )
            }

        case .deny(let challengeID):
            _ = await peripheralManager.sendCommand(.denyUnlock(challengeID: challengeID))
            if pendingUnlockRequest?.challengeID == challengeID {
                clearPendingRequest()
            }
            notifications.clearUnlockRequestNotification(challengeID: challengeID)
        }
    }

    private func setPendingRequest(_ request: PendingUnlockRequest) {
        pendingUnlockRequest = request
        pendingCountdownSeconds = max(0, Int(ceil(request.expiresAt.timeIntervalSinceNow)))
        countdownTask?.cancel()
        countdownTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, let active = self.pendingUnlockRequest else { return }
                let remaining = Int(ceil(active.expiresAt.timeIntervalSinceNow))
                if remaining <= 0 {
                    self.clearPendingRequest()
                    return
                }
                self.pendingCountdownSeconds = remaining
            }
        }
    }

    private func clearPendingRequest() {
        countdownTask?.cancel()
        countdownTask = nil
        if let pending = pendingUnlockRequest {
            notifications.clearUnlockRequestNotification(challengeID: pending.challengeID)
        }
        pendingUnlockRequest = nil
        pendingCountdownSeconds = 0
    }
}
