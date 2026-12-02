import AirLatchProtocol
import AirLatchProximity
import Foundation
import Observation

/// Sections available in the macOS settings window sidebar.
public enum MacSettingsTab: String, CaseIterable, Hashable, Identifiable, Sendable {
    case general
    case devices
    case thresholds
    case security
    case about

    public var id: Self { self }

    public var title: String {
        switch self {
        case .general:
            return String(localized: "General")
        case .devices:
            return String(localized: "Devices")
        case .thresholds:
            return String(localized: "Auto-Lock")
        case .security:
            return String(localized: "Security")
        case .about:
            return String(localized: "About")
        }
    }

    public var systemImage: String {
        switch self {
        case .general:
            return "gearshape"
        case .devices:
            return "iphone"
        case .thresholds:
            return "dot.radiowaves.left.and.right"
        case .security:
            return "lock.shield"
        case .about:
            return "info.circle"
        }
    }
}

/// Target reference point when sampling live BLE signal for distance calibration.
public enum DistanceCalibrationPoint: Equatable, Sendable {
    case oneMeter
    case threeMeters

    public var distanceMeters: Double {
        switch self {
        case .oneMeter: return 1.0
        case .threeMeters: return 3.0
        }
    }
}

/// Language override choices available in the macOS General settings tab.
public enum MacAppLanguage: String, CaseIterable, Hashable, Identifiable, Sendable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case japanese = "ja"

    public var id: Self { self }

    public var localeIdentifier: String? {
        switch self {
        case .system: return nil
        case .english, .simplifiedChinese, .traditionalChinese, .japanese:
            return rawValue
        }
    }

    public var displayName: String {
        switch self {
        case .system:
            return String(localized: "System Default")
        case .english:
            return Locale(identifier: rawValue).localizedString(forIdentifier: rawValue) ?? "English"
        case .simplifiedChinese:
            return Locale(identifier: rawValue).localizedString(forIdentifier: rawValue) ?? "Simplified Chinese"
        case .traditionalChinese:
            return Locale(identifier: rawValue).localizedString(forIdentifier: rawValue) ?? "Traditional Chinese"
        case .japanese:
            return Locale(identifier: rawValue).localizedString(forIdentifier: rawValue) ?? "Japanese"
        }
    }

    public static func from(appleLanguages: [String]?) -> MacAppLanguage {
        guard let first = appleLanguages?.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !first.isEmpty else {
            return .system
        }
        let lower = first.lowercased()
        if lower.hasPrefix("zh-hant")
            || lower.hasPrefix("zh-tw")
            || lower.hasPrefix("zh-hk")
            || lower.hasPrefix("zh-mo") {
            return .traditionalChinese
        }
        if lower.hasPrefix("zh") {
            return .simplifiedChinese
        }
        if lower.hasPrefix("ja") {
            return .japanese
        }
        if lower.hasPrefix("en") {
            return .english
        }
        return .system
    }
}

/// Progress and feedback state for multi-sample distance calibration in Settings.
public enum DistanceCalibrationStatus: Equatable, Sendable {
    case idle
    case sampling(point: DistanceCalibrationPoint, collectedCount: Int, targetCount: Int)
    case completed(String)
    case failed(String)
}

/// Central `@MainActor` coordinator binding `ProximityStateMachine`, CoreBluetooth,
/// Keychain storage, macOS system bridges, and SwiftUI/AppKit surfaces.
@MainActor
@Observable
public final class AirLatchMacController {
    private static let configDefaultsKey = "app.sthfun.airlatch.mac.proximityConfig"
    private static let distanceModelV2MigratedKey = "app.sthfun.airlatch.mac.didMigrateDistanceModelV2"
    private static let showDistanceInMenuBarDefaultsKey = "app.sthfun.airlatch.mac.showDistanceInMenuBar"
    private static let appleLanguagesDefaultsKey = "AppleLanguages"
    private static let calibrationTargetSamples = 6

    public let keychainStore: MacKeychainStore
    public let systemBridge: MacSystemBridge
    public let bluetooth: MacBluetoothCentral
    public let updater: MacAppUpdater

    private struct BluetoothSyncSnapshot: Equatable {
        let pairingPayload: PairingPayload?
        let isMonitoringActive: Bool
        let primaryPeripheralID: UUID?
        let passiveDeviceIDs: Set<UUID>
    }

    public private(set) var stateMachine: ProximityStateMachine
    public private(set) var pairingPayload: PairingPayload?
    public private(set) var permissions = PermissionDiagnostics()
    public private(set) var isLaunchAtLoginEnabled = false
    public private(set) var showDistanceInMenuBar: Bool
    public private(set) var selectedAppLanguage: MacAppLanguage
    public private(set) var hasStoredMacPassword = false
    public private(set) var currentWiFiSSID: String?
    public private(set) var lastErrorBanner: String?
    public private(set) var calibrationStatus: DistanceCalibrationStatus = .idle
    public private(set) var sampledOneMeterRSSI: Double?
    public private(set) var sampledThreeMeterRSSI: Double?
    public var selectedSettingsTab: MacSettingsTab = .general

    private let launchBundleLocalization: String
    private let hudController = CountdownHUDPanelController()
    private var heartbeatTask: Task<Void, Never>?
    private var updateCheckTask: Task<Void, Never>?
    private var calibrationTask: Task<Void, Never>?
    private var calibrationSampleBuffer: [Double] = []
    private var activeCalibrationPoint: DistanceCalibrationPoint?
    private var lastObservedMediaCallState = false
    private var lastObservedWiFiSSID: String?
    private var lastStatusSyncAt: Date = .distantPast
    private var lastSyncedBluetoothState: BluetoothSyncSnapshot?

    public init() {
        let keychain = MacKeychainStore()
        let bridge = MacSystemBridge()
        let bt = MacBluetoothCentral()
        let updater = MacAppUpdater()

        var loadedConfig = Self.loadPersistedConfig() ?? ProximityConfig()
        if !UserDefaults.standard.bool(forKey: Self.distanceModelV2MigratedKey) {
            if abs(loadedConfig.referenceRSSIAtOneMeter - (-60.0)) < 0.01
                && abs(loadedConfig.pathLossExponent - 3.0) < 0.01 {
                loadedConfig.applyCalibratedEstimator(ProximityDistanceEstimator())
                Self.persistConfig(loadedConfig)
            }
            UserDefaults.standard.set(true, forKey: Self.distanceModelV2MigratedKey)
        }
        let loadedPairing = Self.loadOrCreatePairingPayload(using: keychain)
        let appLanguageOverride = Bundle.main.bundleIdentifier.flatMap {
            UserDefaults.standard.persistentDomain(forName: $0)?[Self.appleLanguagesDefaultsKey] as? [String]
        }

        self.keychainStore = keychain
        self.systemBridge = bridge
        self.bluetooth = bt
        self.updater = updater
        self.stateMachine = ProximityStateMachine(
            config: loadedConfig,
            initialScreenLocked: bridge.isScreenCurrentlyLocked
        )
        self.pairingPayload = loadedPairing.payload
        self.lastErrorBanner = loadedPairing.startupError
        self.hasStoredMacPassword = keychain.hasUnlockPassword()
        self.isLaunchAtLoginEnabled = bridge.isLaunchAtLoginEnabled
        self.showDistanceInMenuBar = UserDefaults.standard.bool(forKey: Self.showDistanceInMenuBarDefaultsKey)
        self.selectedAppLanguage = MacAppLanguage.from(appleLanguages: appLanguageOverride)
        self.launchBundleLocalization = Bundle.main.preferredLocalizations.first ?? "en"
        self.currentWiFiSSID = bridge.currentWiFiSSID()
        self.lastObservedWiFiSSID = self.currentWiFiSSID

        wireCallbacks()
        syncBluetoothConfiguration()
        if let initialSSID = currentWiFiSSID {
            let effects = stateMachine.handle(.wifiChanged(ssid: initialSSID, at: Date()))
            execute(effects)
        }
        startHeartbeat()

        Task {
            await refreshDiagnostics()
        }

        updateCheckTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.updater.checkInBackgroundIfEnabled()
        }
    }

    // MARK: - Derived Properties for UI

    public var config: ProximityConfig {
        stateMachine.config
    }

    public var state: ProximityState {
        stateMachine.state
    }

    public var deviceSnapshots: [DeviceProximitySnapshot] {
        config.trackedDevices.compactMap { stateMachine.deviceSnapshots[$0.id] }
    }

    public var primaryIPhone: TrackedDeviceConfig? {
        config.trackedDevices.first { $0.role == .primaryIPhone }
    }

    public var hasPairedIPhone: Bool {
        primaryIPhone != nil
    }

    public var auxiliaryDevices: [TrackedDeviceConfig] {
        config.trackedDevices.filter { $0.role == .passiveAuxiliary }
    }

    public var representativeSmoothedRSSI: Double? {
        if let primary = deviceSnapshots.first(where: { $0.role == .primaryIPhone && $0.isEnabled }),
           let rssi = primary.smoothedRSSI {
            return rssi
        }
        return deviceSnapshots.filter(\.isEnabled).compactMap(\.smoothedRSSI).max()
    }

    public var representativeEstimatedDistanceMeters: Double? {
        config.distanceEstimator.estimatedMeters(forOptionalRSSI: representativeSmoothedRSSI)
    }

    public var pairingURLString: String {
        (try? pairingPayload?.toPairingURL().absoluteString) ?? ""
    }

    public var menuBarIconName: String {
        switch stateMachine.state {
        case .disabled:
            return "MenuBarOff"
        case .paused:
            return "MenuBarPaused"
        case .awayPending:
            return "MenuBarCountdown"
        case .awayLocked, .manualLockedWaitDeparture, .awaitingIPhoneConfirm:
            return "MenuBarLocked"
        case .trustedNetwork, .present:
            return isCompanionAuthenticated ? "MenuBarConnected" : "MenuBarOff"
        }
    }

    public var menuBarDistanceText: String? {
        guard showDistanceInMenuBar, stateMachine.state != .disabled else {
            return nil
        }
        return ProximityDistanceEstimator.formatCompactMeters(representativeEstimatedDistanceMeters)
    }

    public var menuBarAccessibilityLabel: String {
        if let distanceText = menuBarDistanceText {
            return "AirLatch, \(distanceText)"
        }
        return "AirLatch"
    }

    public var isCompanionAuthenticated: Bool {
        if case .authenticated = bluetooth.connectionState {
            return true
        }
        return false
    }

    // MARK: - User Actions & Configuration Mutations

    public func updateConfig(_ mutate: (inout ProximityConfig) -> Void) {
        var updated = stateMachine.config
        mutate(&updated)
        updated.normalize()
        Self.persistConfig(updated)
        let effects = stateMachine.handle(.updateConfig(updated, at: Date()))
        execute(effects)
        syncBluetoothConfiguration()
    }

    public func setMonitoringEnabled(_ enabled: Bool) {
        updateConfig { $0.isEnabled = enabled }
        if enabled, case .paused = state {
            resumeMonitoring()
        }
    }

    public func setUnlockMode(_ mode: UnlockMode) {
        updateConfig { $0.unlockMode = mode }
    }

    public func lockNow() {
        if config.pauseMediaOnLock {
            systemBridge.pauseMediaIfPlaying()
        }
        if config.muteAudioOnLock {
            systemBridge.muteSystemAudio()
        }
        systemBridge.lockScreenImmediate()
    }

    public func pause(minutes: Int?) {
        let duration = minutes.map { TimeInterval($0 * 60) }
        let effects = stateMachine.handle(.pause(durationSeconds: duration, at: Date()))
        execute(effects)
    }

    public func resumeMonitoring() {
        let effects = stateMachine.handle(.resume(at: Date()))
        execute(effects)
    }

    public func cancelPendingLock() {
        let effects = stateMachine.handle(.cancelPendingLock(at: Date()))
        execute(effects)
    }

    public func calibrateLockThresholdToCurrent() {
        guard let currentMeters = representativeEstimatedDistanceMeters else { return }
        setAwayLockDistanceMeters(currentMeters)
    }

    public func setAwayLockDistanceMeters(_ meters: Double) {
        updateConfig { cfg in
            cfg.setAwayLockDistanceMeters(meters)
        }
    }

    /// Collects live BLE RSSI samples over ~3-4s and applies single- or two-point distance calibration.
    public func startCalibration(for point: DistanceCalibrationPoint) {
        calibrationTask?.cancel()
        activeCalibrationPoint = nil
        calibrationSampleBuffer.removeAll()

        guard isCompanionAuthenticated, representativeSmoothedRSSI != nil else {
            calibrationStatus = .failed(String(localized: "Connect your iPhone first."))
            return
        }

        let targetCount = Self.calibrationTargetSamples
        activeCalibrationPoint = point
        calibrationStatus = .sampling(point: point, collectedCount: 0, targetCount: targetCount)

        calibrationTask = Task { [weak self] in
            guard let self else { return }
            let maxAttempts = 18 // Up to 4.5 s while yielding early once 6 samples arrive.
            for _ in 0..<maxAttempts {
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return }
                if self.calibrationSampleBuffer.count >= targetCount {
                    break
                }
            }
            if Task.isCancelled { return }
            self.finishCalibration(for: point)
        }
    }

    /// Resets distance calibration, lock thresholds, and safeguards back to default iPhone LOS values.
    public func resetDistanceCalibration() {
        resetCalibrationState()
        updateConfig { cfg in
            cfg.referenceRSSIAtOneMeter = ProximityDistanceEstimator.defaultReferenceRSSIAtOneMeter
            cfg.pathLossExponent = ProximityDistanceEstimator.defaultPathLossExponent
            cfg.setAwayLockDistanceMeters(3.5)
            cfg.filterPreset = .balanced
            cfg.gracePeriodSeconds = 3
            cfg.signalLostTimeoutSeconds = 8
            cfg.inputActivityCooldownSeconds = 5
            cfg.wakeGracePeriodSeconds = 4
        }
    }

    private func finishCalibration(for point: DistanceCalibrationPoint) {
        let validSamples = calibrationSampleBuffer.filter {
            $0.isFinite && $0 >= KalmanRSSIFilter.minimumValidRSSI && $0 <= KalmanRSSIFilter.maximumValidRSSI
        }
        activeCalibrationPoint = nil
        calibrationTask = nil
        calibrationSampleBuffer.removeAll()

        guard validSamples.count >= 3,
              let median = ProximityDistanceEstimator.medianRSSI(of: validSamples) else {
            calibrationStatus = .failed(String(localized: "Not enough primary iPhone RSSI samples (\(validSamples.count)/3 needed)."))
            return
        }

        switch point {
        case .oneMeter:
            sampledOneMeterRSSI = median
            if let threeMetersRSSI = sampledThreeMeterRSSI,
               let twoPoint = ProximityDistanceEstimator.calibrated(
                   nearMeters: 1.0,
                   nearRSSI: median,
                   farMeters: 3.0,
                   farRSSI: threeMetersRSSI
               ) {
                updateConfig { $0.applyCalibratedEstimator(twoPoint) }
                calibrationStatus = .completed(formatTwoPointMessage(twoPoint))
            } else {
                let singlePoint = ProximityDistanceEstimator(
                    referenceRSSIAtOneMeter: median.rounded(),
                    pathLossExponent: config.pathLossExponent
                )
                updateConfig { $0.applyCalibratedEstimator(singlePoint) }
                calibrationStatus = .completed(
                    String(localized: "1 m reference saved (\(Int(median.rounded())) dBm). Optionally sample 3 m to tune room slope.")
                )
            }

        case .threeMeters:
            let anchorOneM = sampledOneMeterRSSI ?? config.referenceRSSIAtOneMeter
            guard let solved = ProximityDistanceEstimator.calibrated(
                nearMeters: 1.0,
                nearRSSI: anchorOneM,
                farMeters: 3.0,
                farRSSI: median
            ) else {
                sampledThreeMeterRSSI = nil
                calibrationStatus = .failed(
                    String(localized: "3 m signal (\(Int(median.rounded())) dBm) did not drop reliably vs 1 m (\(Int(anchorOneM.rounded())) dBm). Re-sample 1 m and 3 m in clear line of sight.")
                )
                return
            }
            sampledThreeMeterRSSI = median
            updateConfig { $0.applyCalibratedEstimator(solved) }
            calibrationStatus = .completed(formatTwoPointMessage(solved))
        }
    }

    private func formatTwoPointMessage(_ estimator: ProximityDistanceEstimator) -> String {
        let refText = Int(estimator.referenceRSSIAtOneMeter.rounded())
        let slopeText = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), estimator.pathLossExponent)
        return String(localized: "Calibrated 1 m & 3 m (Ref \(refText) dBm, n = \(slopeText))")
    }

    private func resetCalibrationState() {
        calibrationTask?.cancel()
        calibrationTask = nil
        activeCalibrationPoint = nil
        calibrationSampleBuffer.removeAll()
        sampledOneMeterRSSI = nil
        sampledThreeMeterRSSI = nil
        calibrationStatus = .idle
    }

    public func dismissErrorBanner() {
        lastErrorBanner = nil
    }

    /// Disconnects and forgets the paired iPhone, rotating credentials so the old phone cannot reconnect.
    public func unpairIPhone() {
        hudController.hide()
        resetCalibrationState()
        do {
            let macName = Host.current().localizedName ?? "Mac"
            let fresh = try PairingPayload.generate(macName: macName)
            try keychainStore.savePairingPayload(fresh)
            pairingPayload = fresh
            lastErrorBanner = nil
            bluetooth.clearAuthError()
            updateConfig { cfg in
                cfg.trackedDevices.removeAll { $0.role == .primaryIPhone }
            }
        } catch {
            lastErrorBanner = error.localizedDescription
        }
    }

    public func setNearbyScanEnabled(_ enabled: Bool) {
        bluetooth.setNearbyScanEnabled(enabled)
    }

    public func addPassiveDevice(_ device: NearbyBLEDevice) {
        updateConfig { cfg in
            guard !cfg.trackedDevices.contains(where: { $0.id == device.id }) else { return }
            cfg.trackedDevices.append(
                TrackedDeviceConfig(
                    id: device.id,
                    name: device.name,
                    role: .passiveAuxiliary,
                    isRequired: false,
                    isEnabled: true
                )
            )
        }
    }

    public func removeTrackedDevice(id: UUID) {
        updateConfig { cfg in
            cfg.trackedDevices.removeAll { $0.id == id }
        }
    }

    public func toggleTrackedDeviceEnabled(id: UUID) {
        updateConfig { cfg in
            guard let index = cfg.trackedDevices.firstIndex(where: { $0.id == id }) else { return }
            cfg.trackedDevices[index].isEnabled.toggle()
        }
    }

    public func toggleTrackedDeviceRequired(id: UUID) {
        updateConfig { cfg in
            guard let index = cfg.trackedDevices.firstIndex(where: { $0.id == id }) else { return }
            cfg.trackedDevices[index].isRequired.toggle()
        }
    }

    public func addTrustedWiFi(_ ssid: String) {
        let trimmed = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateConfig { cfg in
            cfg.trustedWiFiSSIDs.insert(trimmed)
        }
    }

    public func removeTrustedWiFi(_ ssid: String) {
        updateConfig { cfg in
            cfg.trustedWiFiSSIDs.remove(ssid)
        }
    }

    public func addCurrentWiFiToTrusted() {
        let ssid = systemBridge.currentWiFiSSID()
        currentWiFiSSID = ssid
        if let ssid {
            addTrustedWiFi(ssid)
        }
    }

    public func verifyAndSaveMacPassword(_ password: String) async throws {
        try await keychainStore.verifyAndSaveUnlockPassword(password)
        hasStoredMacPassword = true
        lastErrorBanner = nil
    }

    public func clearMacPassword() {
        do {
            try keychainStore.clearUnlockPassword()
            hasStoredMacPassword = false
            lastErrorBanner = nil
        } catch {
            lastErrorBanner = error.localizedDescription
        }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try systemBridge.setLaunchAtLogin(enabled)
            isLaunchAtLoginEnabled = systemBridge.isLaunchAtLoginEnabled
            lastErrorBanner = nil
        } catch {
            lastErrorBanner = error.localizedDescription
            isLaunchAtLoginEnabled = systemBridge.isLaunchAtLoginEnabled
        }
    }

    public func setShowDistanceInMenuBar(_ enabled: Bool) {
        showDistanceInMenuBar = enabled
        UserDefaults.standard.set(enabled, forKey: Self.showDistanceInMenuBarDefaultsKey)
    }

    public var requiresRelaunchForLanguageChange: Bool {
        let targetLocalization: String
        if let explicitIdentifier = selectedAppLanguage.localeIdentifier {
            targetLocalization = explicitIdentifier
        } else {
            let globalLanguages = (UserDefaults.standard.persistentDomain(
                forName: UserDefaults.globalDomain
            )?[Self.appleLanguagesDefaultsKey] as? [String]) ?? []
            targetLocalization = Bundle.preferredLocalizations(
                from: Bundle.main.localizations,
                forPreferences: globalLanguages
            ).first ?? "en"
        }
        return targetLocalization != launchBundleLocalization
    }

    public func setAppLanguage(_ language: MacAppLanguage) {
        selectedAppLanguage = language
        if let identifier = language.localeIdentifier {
            UserDefaults.standard.set([identifier], forKey: Self.appleLanguagesDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.appleLanguagesDefaultsKey)
        }
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
    }

    public func relaunchApp() {
        systemBridge.relaunchApplication { [weak self] errorMessage in
            self?.lastErrorBanner = String(localized: "Could not restart AirLatch automatically: \(errorMessage)")
        }
    }

    public func refreshDiagnostics() async {
        bluetooth.refreshPermissionStatus()
        permissions = await systemBridge.fetchPermissionDiagnostics(
            bluetoothStatus: bluetooth.bluetoothPermission
        )
        isLaunchAtLoginEnabled = systemBridge.isLaunchAtLoginEnabled
        hasStoredMacPassword = keychainStore.hasUnlockPassword()
        currentWiFiSSID = systemBridge.currentWiFiSSID()
    }

    public func shutdown() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        updateCheckTask?.cancel()
        updateCheckTask = nil
        calibrationTask?.cancel()
        calibrationTask = nil
        activeCalibrationPoint = nil
        hudController.hide()
        bluetooth.shutdown()
        systemBridge.onLocationAuthorizationChanged = nil
        systemBridge.stopLocationRequests()
        systemBridge.stopObservingSystemEvents()
    }

    // MARK: - Internal Wiring & Heartbeat

    private func wireCallbacks() {
        bluetooth.onCompanionAuthenticated = { [weak self] peripheralID, name in
            guard let self else { return }
            self.registerOrUpdatePrimaryIPhone(id: peripheralID, name: name)
            self.pushStatusPayload(event: .none, at: Date())
        }

        bluetooth.onRSSISample = { [weak self] deviceID, rssi, timestamp in
            guard let self else { return }
            if deviceID == self.primaryIPhone?.id,
               rssi.isFinite,
               rssi >= KalmanRSSIFilter.minimumValidRSSI,
               rssi <= KalmanRSSIFilter.maximumValidRSSI,
               let activePoint = self.activeCalibrationPoint {
                self.calibrationSampleBuffer.append(rssi)
                self.calibrationStatus = .sampling(
                    point: activePoint,
                    collectedCount: min(self.calibrationSampleBuffer.count, Self.calibrationTargetSamples),
                    targetCount: Self.calibrationTargetSamples
                )
            }
            let effects = self.stateMachine.handle(.rssiSample(deviceID: deviceID, rssi: rssi, at: timestamp))
            self.execute(effects)
        }

        bluetooth.onDeviceDisconnected = { [weak self] deviceID, timestamp in
            guard let self else { return }
            if deviceID == self.primaryIPhone?.id,
               self.activeCalibrationPoint != nil {
                self.calibrationTask?.cancel()
                self.calibrationTask = nil
                self.activeCalibrationPoint = nil
                self.calibrationSampleBuffer.removeAll()
                self.calibrationStatus = .failed(String(localized: "iPhone disconnected during calibration."))
            }
            let effects = self.stateMachine.handle(.deviceDisconnected(deviceID: deviceID, at: timestamp))
            self.execute(effects)
        }

        bluetooth.onCommandReceived = { [weak self] command, timestamp in
            guard let self else { return }
            if command.kind == .unlock,
               self.systemBridge.isScreenCurrentlyLocked,
               !self.stateMachine.isScreenLocked {
                let lockEffects = self.stateMachine.handle(.systemScreenLocked(at: timestamp))
                self.execute(lockEffects)
            }
            let effects = self.stateMachine.handle(.remoteCommand(command, at: timestamp))
            self.execute(effects)
        }

        systemBridge.startObservingSystemEvents(
            onScreenLocked: { [weak self] in
                guard let self else { return }
                let effects = self.stateMachine.handle(.systemScreenLocked(at: Date()))
                self.execute(effects)
            },
            onScreenUnlocked: { [weak self] in
                guard let self else { return }
                let effects = self.stateMachine.handle(.systemScreenUnlocked(at: Date()))
                self.execute(effects)
            },
            onWillSleep: { [weak self] in
                guard let self else { return }
                let effects = self.stateMachine.handle(.systemWillSleep(at: Date()))
                self.execute(effects)
            },
            onDidWake: { [weak self] in
                guard let self else { return }
                let effects = self.stateMachine.handle(.systemDidWake(at: Date()))
                self.execute(effects)
                self.bluetooth.reconnectIfNeeded()
            },
            onScreensDidWake: { [weak self] in
                guard let self else { return }
                _ = self.stateMachine.handle(.displayDidWake)
                self.bluetooth.reconnectIfNeeded()
            }
        )

        systemBridge.onLocationAuthorizationChanged = { [weak self] in
            guard let self else { return }
            Task {
                await self.refreshDiagnostics()
                let ssid = self.systemBridge.currentWiFiSSID()
                self.currentWiFiSSID = ssid
                if ssid != self.lastObservedWiFiSSID {
                    self.lastObservedWiFiSSID = ssid
                    let effects = self.stateMachine.handle(.wifiChanged(ssid: ssid, at: Date()))
                    self.execute(effects)
                }
            }
        }
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                await self.performHeartbeatTick()
            }
        }
    }

    private func performHeartbeatTick() async {
        let now = Date()

        let idleSeconds = systemBridge.secondsSinceLastUserInput()
        if idleSeconds < config.inputActivityCooldownSeconds {
            let inputEffects = stateMachine.handle(
                .userInputActivity(secondsSinceLastInput: idleSeconds, at: now)
            )
            execute(inputEffects)
        }

        let mediaActive = systemBridge.isMediaCallActive()
        if mediaActive != lastObservedMediaCallState {
            lastObservedMediaCallState = mediaActive
            let callEffects = stateMachine.handle(
                .mediaCallActivityChanged(isActive: mediaActive, at: now)
            )
            execute(callEffects)
        }

        let ssid = systemBridge.currentWiFiSSID()
        currentWiFiSSID = ssid
        if ssid != lastObservedWiFiSSID {
            lastObservedWiFiSSID = ssid
            let wifiEffects = stateMachine.handle(.wifiChanged(ssid: ssid, at: now))
            execute(wifiEffects)
        }

        let tickEffects = stateMachine.handle(.tick(at: now))
        execute(tickEffects)

        if isCompanionAuthenticated && now.timeIntervalSince(lastStatusSyncAt) >= 1.5 {
            pushStatusPayload(event: .none, at: now)
        }
    }

    private func registerOrUpdatePrimaryIPhone(id: UUID, name: String) {
        updateConfig { cfg in
            if let existingIndex = cfg.trackedDevices.firstIndex(where: { $0.role == .primaryIPhone }) {
                let existing = cfg.trackedDevices[existingIndex]
                if existing.id != id || existing.name != name {
                    cfg.trackedDevices[existingIndex] = TrackedDeviceConfig(
                        id: id,
                        name: name,
                        role: .primaryIPhone,
                        isRequired: existing.isRequired,
                        isEnabled: existing.isEnabled
                    )
                }
            } else {
                cfg.trackedDevices.insert(
                    TrackedDeviceConfig(
                        id: id,
                        name: name,
                        role: .primaryIPhone,
                        isRequired: true,
                        isEnabled: true
                    ),
                    at: 0
                )
            }
        }
    }

    private func syncBluetoothConfiguration() {
        let passiveIDs = Set(
            config.trackedDevices
                .filter { $0.role == .passiveAuxiliary && $0.isEnabled }
                .map(\.id)
        )
        let primaryID = primaryIPhone?.id
        let snapshot = BluetoothSyncSnapshot(
            pairingPayload: pairingPayload,
            isMonitoringActive: config.isEnabled,
            primaryPeripheralID: primaryID,
            passiveDeviceIDs: passiveIDs
        )
        guard snapshot != lastSyncedBluetoothState else { return }
        lastSyncedBluetoothState = snapshot
        bluetooth.updateConfiguration(
            pairingPayload: pairingPayload,
            isMonitoringActive: config.isEnabled,
            primaryPeripheralID: primaryID,
            passiveDeviceIDs: passiveIDs
        )
    }

    private func execute(_ effects: [ProximityEffect]) {
        let now = Date()
        for effect in effects {
            switch effect {
            case .showCountdownHUD(let remainingSeconds):
                hudController.show(
                    remainingSeconds: remainingSeconds,
                    onCancel: { [weak self] in self?.cancelPendingLock() },
                    onPause30Minutes: { [weak self] in self?.pause(minutes: 30) }
                )

            case .hideCountdownHUD:
                hudController.hide()

            case .lockScreen(let pauseMedia, let muteAudio, _):
                if pauseMedia {
                    systemBridge.pauseMediaIfPlaying()
                }
                if muteAudio {
                    systemBridge.muteSystemAudio()
                }
                systemBridge.lockScreenImmediate()

            case .unlockScreen:
                guard let password = try? keychainStore.loadUnlockPassword(), !password.isEmpty else {
                    _ = stateMachine.handle(.abortPendingUnlockAttempt(suppressCurrentApproach: true))
                    lastErrorBanner = String(localized: "Mac login password is not saved in Keychain.")
                    continue
                }
                Task { [weak self] in
                    guard let self else { return }
                    switch await self.systemBridge.performAutoUnlock(password: password) {
                    case .submitted, .alreadyInProgress:
                        break
                    case .alreadyUnlocked:
                        _ = self.stateMachine.handle(.abortPendingUnlockAttempt(suppressCurrentApproach: false))
                    case .displayAsleep:
                        _ = self.stateMachine.handle(.abortPendingUnlockAttempt(suppressCurrentApproach: true))
                    case .missingAccessibility:
                        _ = self.stateMachine.handle(.abortPendingUnlockAttempt(suppressCurrentApproach: true))
                        self.lastErrorBanner = String(localized: "Accessibility permission is required for automatic unlock.")
                    case .emptyPassword:
                        _ = self.stateMachine.handle(.abortPendingUnlockAttempt(suppressCurrentApproach: true))
                        self.lastErrorBanner = String(localized: "Mac login password is not saved in Keychain.")
                    }
                }

            case .sendUnlockRequest(let challengeID, let expiresAt):
                let command = AirLatchCommand.unlockRequest(
                    challengeID: challengeID,
                    macName: pairingPayload?.macName ?? (Host.current().localizedName ?? "Mac"),
                    expiresAt: expiresAt,
                    sentAt: now
                )
                bluetooth.sendCommand(command)

            case .cancelUnlockRequest(let challengeID):
                bluetooth.sendCommand(.denyUnlock(challengeID: challengeID, sentAt: now))

            case .notifyUnlockPasswordLikelyChanged(let failures):
                lastErrorBanner = String(localized: "Auto-unlock failed \(failures) times and switched to Lock Only.")
                systemBridge.sendLocalNotification(
                    title: String(localized: "AirLatch Auto-Unlock Paused"),
                    body: String(localized: "Unlock failed \(failures) times. Switched to Lock Only mode—please update your Mac password in Settings.")
                )

            case .syncMacStatus(let event):
                pushStatusPayload(event: event, at: now)
            }
        }
    }

    private func pushStatusPayload(event: MacStatusEvent, at now: Date) {
        guard let pairingPayload else { return }
        let payload = stateMachine.makeStatusPayload(
            macDeviceID: pairingPayload.macDeviceID,
            macName: pairingPayload.macName,
            event: event,
            at: now
        )
        lastStatusSyncAt = now
        bluetooth.sendStatus(payload)
    }

    // MARK: - Persistence Helpers

    private static func loadPersistedConfig() -> ProximityConfig? {
        guard let data = UserDefaults.standard.data(forKey: configDefaultsKey) else {
            return nil
        }
        return try? JSONDecoder().decode(ProximityConfig.self, from: data).normalized()
    }

    private static func persistConfig(_ config: ProximityConfig) {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: configDefaultsKey)
        }
    }

    private static func loadOrCreatePairingPayload(
        using keychain: MacKeychainStore
    ) -> (payload: PairingPayload?, startupError: String?) {
        if let existing = try? keychain.loadPairingPayload() {
            return (existing, nil)
        }
        let rawName = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let macName = (rawName?.isEmpty == false) ? rawName! : "Mac"
        do {
            let created = try PairingPayload.generate(macName: macName)
            do {
                try keychain.savePairingPayload(created)
                return (created, nil)
            } catch {
                return (created, String(localized: "Pairing credentials could not be saved to Keychain: \(error.localizedDescription)"))
            }
        } catch {
            return (nil, String(localized: "Could not initialize AirLatch pairing credentials: \(error.localizedDescription)"))
        }
    }
}
