import AirLatchProximity
import AppKit
import ApplicationServices
import Carbon
import CoreAudio
import CoreLocation
import CoreMediaIO
import CoreWLAN
import Darwin
import Foundation
import IOKit.pwr_mgt
import ServiceManagement
import UserNotifications

/// Authorization states reported in the Security & Permissions diagnostics panel.
public enum SystemPermissionStatus: String, Sendable {
    case authorized = "Granted"
    case denied = "Denied"
    case restricted = "Restricted"
    case notDetermined = "Not Requested"
}

/// Snapshot of all macOS permissions used by AirLatch.
public struct PermissionDiagnostics: Equatable, Sendable {
    public var bluetooth: SystemPermissionStatus
    public var accessibility: Bool
    public var location: SystemPermissionStatus
    public var notifications: SystemPermissionStatus

    public init(
        bluetooth: SystemPermissionStatus = .notDetermined,
        accessibility: Bool = false,
        location: SystemPermissionStatus = .notDetermined,
        notifications: SystemPermissionStatus = .notDetermined
    ) {
        self.bluetooth = bluetooth
        self.accessibility = accessibility
        self.location = location
        self.notifications = notifications
    }
}

/// Outcome of an automated lock-screen password entry attempt.
public enum AutoUnlockAttemptResult: Equatable, Sendable {
    case submitted
    case emptyPassword
    case missingAccessibility
    case displayAsleep
    case alreadyUnlocked
    case alreadyInProgress
}

/// Destinations inside macOS System Settings.
public enum SystemSettingsPane: Sendable {
    case bluetooth
    case accessibility
    case location
    case notifications

    var url: URL? {
        switch self {
        case .bluetooth:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")
        case .accessibility:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        case .location:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
        case .notifications:
            return URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
        }
    }
}

/// Bridges macOS private lock API, IOKit wake, Carbon/CGEvent unlock, CoreAudio/CoreMediaIO
/// conference detection, Wi-Fi SSID inspection, permissions, and system lifecycle observers.
@MainActor
public final class MacSystemBridge: NSObject, CLLocationManagerDelegate {
    private typealias SACLockScreenImmediateFn = @convention(c) () -> Void

    private var distributedObservers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private let locationManager = CLLocationManager()
    private var activeWakeAssertionID: IOPMAssertionID?
    private var isUnlockInProgress = false
    private var locationPromptTimeoutTask: Task<Void, Never>?
    private var locationUpdateSafetyStopTask: Task<Void, Never>?

    public var onLocationAuthorizationChanged: (@MainActor () -> Void)?

    public override init() {
        super.init()
        locationManager.delegate = self
    }

    // MARK: - Lock, Wake, and Auto-Unlock

    public var isScreenCurrentlyLocked: Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return false
        }
        return (dict["CGSSessionScreenIsLocked"] as? Bool) == true
    }

    /// Locks the Mac immediately via `login.framework`'s `SACLockScreenImmediate`,
    /// falling back gracefully to `CGSession -suspend` if the symbol cannot be resolved.
    public func lockScreenImmediate() {
        let frameworkPath = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
        if let handle = dlopen(frameworkPath, RTLD_LAZY) {
            defer { dlclose(handle) }
            if let symbol = dlsym(handle, "SACLockScreenImmediate") {
                let lockFn = unsafeBitCast(symbol, to: SACLockScreenImmediateFn.self)
                lockFn()
                return
            }
        }

        let process = Process()
        process.executableURL = URL(
            fileURLWithPath: "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession"
        )
        process.arguments = ["-suspend"]
        try? process.run()
    }

    /// Declares user activity to wake the display prior to password entry.
    public func wakeDisplay() {
        releaseWakeAssertion()

        var assertionID: IOPMAssertionID = 0
        let status = IOPMAssertionDeclareUserActivity(
            "AirLatch Wake" as CFString,
            kIOPMUserActiveLocal,
            &assertionID
        )
        if status == kIOReturnSuccess {
            activeWakeAssertionID = assertionID
        }
    }

    private func releaseWakeAssertion() {
        if let existing = activeWakeAssertionID {
            IOPMAssertionRelease(existing)
            activeWakeAssertionID = nil
        }
    }

    private func isAnyActiveDisplayAsleep() -> Bool {
        var activeDisplays = [CGDirectDisplayID](repeating: 0, count: 16)
        var displayCount: UInt32 = 0
        let result = CGGetActiveDisplayList(UInt32(activeDisplays.count), &activeDisplays, &displayCount)
        if result == .success, displayCount > 0 {
            return activeDisplays.prefix(Int(displayCount)).contains { CGDisplayIsAsleep($0) != 0 }
        }
        return CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }

    private func isScreenSaverActive() -> Bool {
        if NSWorkspace.shared.runningApplications.contains(where: {
            $0.bundleIdentifier == "com.apple.ScreenSaver.Engine" && !$0.isTerminated
        }) {
            return true
        }

        guard let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let ownerKey = kCGWindowOwnerName as String
        return windowList.contains { info in
            guard let owner = info[ownerKey] as? String else { return false }
            return owner == "ScreenSaverEngine" || owner == "legacyScreenSaver"
        }
    }

    private func postWakeAndFocusGesture(source: CGEventSource?) async {
        // Nudge across 24 pt on the main display so multi-display setups and screensavers focus loginwindow.
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        let focusPoint = CGPoint(x: mainBounds.midX, y: mainBounds.midY)
        let nudgePoint = CGPoint(x: focusPoint.x + 24, y: focusPoint.y)
        if let moveOut = CGEvent(
            mouseEventSource: source,
            mouseType: .mouseMoved,
            mouseCursorPosition: nudgePoint,
            mouseButton: .left
        ),
           let moveBack = CGEvent(
               mouseEventSource: source,
               mouseType: .mouseMoved,
               mouseCursorPosition: focusPoint,
               mouseButton: .left
           ) {
            moveOut.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(20))
            moveBack.post(tap: .cghidEventTap)
        }

        // Send a harmless Shift modifier pulse to dismiss screensavers cleanly without typing or sleeping.
        if let shiftDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Shift), keyDown: true) {
            shiftDown.type = .flagsChanged
            shiftDown.flags = .maskShift
            shiftDown.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(for: .milliseconds(UnlockWakePolicy.wakeGestureShiftHoldMilliseconds))
        if let shiftUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Shift), keyDown: false) {
            shiftUp.type = .flagsChanged
            shiftUp.flags = []
            shiftUp.post(tap: .cghidEventTap)
        }
    }

    /// Wakes the display if needed, dismisses any active screensaver, waits for the lock screen
    /// password field to focus, switches to an ASCII-capable keyboard source, types the stored
    /// password, and presses Return.
    public func performAutoUnlock(password: String) async -> AutoUnlockAttemptResult {
        guard !password.isEmpty else {
            return .emptyPassword
        }
        guard AXIsProcessTrusted() else {
            return .missingAccessibility
        }
        guard !isUnlockInProgress else {
            return .alreadyInProgress
        }
        guard isScreenCurrentlyLocked else {
            return .alreadyUnlocked
        }

        isUnlockInProgress = true
        defer { isUnlockInProgress = false }

        let wasDisplayAsleep = isAnyActiveDisplayAsleep()
        let wasScreenSaverActive = isScreenSaverActive()
        let idleSecondsBeforeWake = secondsSinceLastUserInput()

        wakeDisplay()
        defer { releaseWakeAssertion() }

        if wasDisplayAsleep {
            for _ in 0..<15 where CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard CGDisplayIsAsleep(CGMainDisplayID()) == 0 else {
                return .displayAsleep
            }
        }

        let source = CGEventSource(stateID: .hidSystemState)
        await postWakeAndFocusGesture(source: source)

        if wasScreenSaverActive {
            var elapsedMilliseconds = 0
            let stepMilliseconds = UnlockWakePolicy.screenSaverDismissPollIntervalMilliseconds
            while elapsedMilliseconds < UnlockWakePolicy.screenSaverDismissPollTimeoutMilliseconds,
                  isScreenSaverActive() {
                try? await Task.sleep(for: .milliseconds(stepMilliseconds))
                elapsedMilliseconds += stepMilliseconds
            }
            let postDismissWait = max(
                UnlockWakePolicy.postScreenSaverDismissSettleMilliseconds,
                wasDisplayAsleep ? max(0, UnlockWakePolicy.displayAsleepSettleMilliseconds - elapsedMilliseconds) : 0
            )
            if postDismissWait > 0 {
                try? await Task.sleep(for: .milliseconds(postDismissWait))
            }
        } else {
            let settleMilliseconds = UnlockWakePolicy.preTypeSettleMilliseconds(
                wasDisplayAsleep: wasDisplayAsleep,
                wasScreenSaverActive: wasScreenSaverActive,
                secondsSinceLastInput: idleSecondsBeforeWake
            )
            try? await Task.sleep(for: .milliseconds(settleMilliseconds))
        }

        guard isScreenCurrentlyLocked else {
            return .alreadyUnlocked
        }

        await typePasswordAndSubmit(password, source: source)
        return .submitted
    }

    private func switchToASCIICapableInputSource() {
        if let asciiSource = TISCopyCurrentASCIICapableKeyboardInputSource()?.takeRetainedValue() {
            TISSelectInputSource(asciiSource)
        }
    }

    private func typePasswordAndSubmit(_ password: String, source: CGEventSource?) async {
        switchToASCIICapableInputSource()
        try? await Task.sleep(for: .milliseconds(UnlockWakePolicy.inputSourceSwitchSettleMilliseconds))

        await postKeyTap(
            CGKeyCode(kVK_ANSI_A),
            flags: .maskCommand,
            holdMilliseconds: UnlockWakePolicy.keyHoldMilliseconds,
            source: source
        )
        try? await Task.sleep(for: .milliseconds(UnlockWakePolicy.clearSelectToDeleteMilliseconds))
        await postKeyTap(
            CGKeyCode(kVK_Delete),
            flags: [],
            holdMilliseconds: UnlockWakePolicy.keyHoldMilliseconds,
            source: source
        )
        try? await Task.sleep(for: .milliseconds(UnlockWakePolicy.postClearSettleMilliseconds))

        for character in password {
            let utf16 = Array(String(character).utf16)
            if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true) {
                keyDown.flags = []
                keyDown.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
                keyDown.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(for: .milliseconds(UnlockWakePolicy.characterHoldMilliseconds))
            if let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                keyUp.flags = []
                keyUp.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(for: .milliseconds(UnlockWakePolicy.characterIntervalMilliseconds))
        }

        try? await Task.sleep(for: .milliseconds(UnlockWakePolicy.preSubmitSettleMilliseconds))
        await postKeyTap(
            CGKeyCode(kVK_Return),
            flags: [],
            holdMilliseconds: UnlockWakePolicy.returnHoldMilliseconds,
            source: source
        )
    }

    private func postKeyTap(
        _ keyCode: CGKeyCode,
        flags: CGEventFlags = [],
        holdMilliseconds: Int = UnlockWakePolicy.keyHoldMilliseconds,
        source: CGEventSource?
    ) async {
        if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true) {
            keyDown.flags = flags
            keyDown.post(tap: .cghidEventTap)
        }
        if holdMilliseconds > 0 {
            try? await Task.sleep(for: .milliseconds(holdMilliseconds))
        }
        if let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
            keyUp.flags = flags
            keyUp.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Lock Side Actions (Mute & Pause Media)

    /// Mutes the default system audio output device.
    public func muteSystemAudio() {
        guard let outputDevice = defaultAudioDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice) else {
            return
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(outputDevice, &address) else { return }

        var muted: UInt32 = 1
        let size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectSetPropertyData(outputDevice, &address, 0, nil, size, &muted)
    }

    /// Sends a media Play/Pause hardware key event only if the default output audio device is running.
    public func pauseMediaIfPlaying() {
        guard let outputDevice = defaultAudioDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice),
              isAudioDeviceRunningSomewhere(outputDevice)
        else {
            return
        }
        sendMediaKey(keyType: 16) // NX_KEYTYPE_PLAY
    }

    private func sendMediaKey(keyType: Int32) {
        for isDown in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: isDown ? 0x0A00 : 0x0B00)
            let data1 = Int((keyType << 16) | (isDown ? 0x0A00 : 0x0B00))
            let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Sensors (User Input Idle, Media Calls, Wi-Fi SSID)

    /// Returns seconds elapsed since the most recent keyboard, mouse, or scroll activity.
    public func secondsSinceLastUserInput() -> TimeInterval {
        let eventTypes: [CGEventType] = [
            .mouseMoved,
            .leftMouseDown,
            .rightMouseDown,
            .otherMouseDown,
            .keyDown,
            .scrollWheel,
            .flagsChanged
        ]
        let minimumIdle = eventTypes
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
            .filter(\.isFinite)
            .min()
        return minimumIdle ?? .greatestFiniteMagnitude
    }

    /// Checks hardware running flags for any microphone input or camera without triggering capture access.
    public func isMediaCallActive() -> Bool {
        hasActiveAudioInputDevice() || hasActiveCameraDevice()
    }

    /// Reads the current Wi-Fi SSID (requires Location authorization on macOS 14+).
    public func currentWiFiSSID() -> String? {
        CWWiFiClient.shared().interface()?.ssid()
    }

    // MARK: - Permissions, Notifications & Launch at Login

    private nonisolated static func fetchNotificationAuthorizationStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    public func fetchPermissionDiagnostics(
        bluetoothStatus: SystemPermissionStatus
    ) async -> PermissionDiagnostics {
        let accessibility = AXIsProcessTrusted()
        let location = mapLocationAuthorization(locationManager.authorizationStatus)
        let authorizationStatus = await Self.fetchNotificationAuthorizationStatus()
        let notifications: SystemPermissionStatus
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            notifications = .authorized
        case .denied:
            notifications = .denied
        case .notDetermined:
            notifications = .notDetermined
        @unknown default:
            notifications = .notDetermined
        }
        return PermissionDiagnostics(
            bluetooth: bluetoothStatus,
            accessibility: accessibility,
            location: location,
            notifications: notifications
        )
    }

    public func promptForAccessibilityPermission() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    public func requestLocationPermission() {
        stopLocationRequests()

        guard CLLocationManager.locationServicesEnabled(),
              locationManager.authorizationStatus == .notDetermined else {
            openSystemSettings(.location)
            onLocationAuthorizationChanged?()
            return
        }

        if let delegate = AirLatchAppDelegate.shared {
            delegate.prepareForSettingsWindow()
        } else {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }

        locationManager.desiredAccuracy = kCLLocationAccuracyReduced
        locationManager.requestAlwaysAuthorization()
        locationManager.startUpdatingLocation()

        locationPromptTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1400))
            guard !Task.isCancelled, let self else { return }
            self.locationManager.stopUpdatingLocation()
            if self.locationManager.authorizationStatus == .notDetermined && NSApp.isActive {
                self.openSystemSettings(.location)
            }
        }

        locationUpdateSafetyStopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self else { return }
            self.locationManager.stopUpdatingLocation()
        }
    }

    public func stopLocationRequests() {
        locationPromptTimeoutTask?.cancel()
        locationPromptTimeoutTask = nil
        locationUpdateSafetyStopTask?.cancel()
        locationUpdateSafetyStopTask = nil
        locationManager.stopUpdatingLocation()
    }

    @discardableResult
    public func requestNotificationPermission() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        } catch {
            return false
        }
    }

    public func sendLocalNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "airlatch-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    public func openSystemSettings(_ pane: SystemSettingsPane) {
        guard let url = pane.url else { return }
        NSWorkspace.shared.open(url)
    }

    /// Launches a fresh instance of AirLatch to pick up updated localization defaults, then terminates cleanly.
    public func relaunchApplication(
        onFailure: @escaping @MainActor @Sendable (String) -> Void
    ) {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(
            at: Bundle.main.bundleURL,
            configuration: config
        ) { _, error in
            let errorMessage = error?.localizedDescription
            Task { @MainActor in
                if let errorMessage {
                    onFailure(errorMessage)
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    public var isLaunchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    public func setLaunchAtLogin(_ enabled: Bool) throws {
        if enabled {
            if SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            }
        } else {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        }
    }

    // MARK: - System Screen Lock & Sleep Observers

    public func startObservingSystemEvents(
        onScreenLocked: @escaping @MainActor @Sendable () -> Void,
        onScreenUnlocked: @escaping @MainActor @Sendable () -> Void,
        onWillSleep: @escaping @MainActor @Sendable () -> Void,
        onDidWake: @escaping @MainActor @Sendable () -> Void,
        onScreensDidWake: (@MainActor @Sendable () -> Void)? = nil
    ) {
        stopObservingSystemEvents()

        let distCenter = DistributedNotificationCenter.default()
        distributedObservers.append(
            distCenter.addObserver(
                forName: Notification.Name("com.apple.screenIsLocked"),
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in onScreenLocked() }
            }
        )
        distributedObservers.append(
            distCenter.addObserver(
                forName: Notification.Name("com.apple.screenIsUnlocked"),
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in onScreenUnlocked() }
            }
        )

        let wsCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            wsCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in onWillSleep() }
            }
        )
        workspaceObservers.append(
            wsCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in onDidWake() }
            }
        )
        workspaceObservers.append(
            wsCenter.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in onScreensDidWake?() }
            }
        )
    }

    public func stopObservingSystemEvents() {
        let distCenter = DistributedNotificationCenter.default()
        for token in distributedObservers {
            distCenter.removeObserver(token)
        }
        distributedObservers.removeAll()

        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            wsCenter.removeObserver(token)
        }
        workspaceObservers.removeAll()
    }

    // MARK: - CoreAudio & CoreMediaIO Hardware Queries

    private func defaultAudioDeviceID(selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    private func allAudioDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }
        return deviceIDs
    }

    private func audioDeviceHasInputStreams(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize)
        return status == noErr && dataSize > 0
    }

    private func isAudioDeviceRunningSomewhere(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var isRunning: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &isRunning) == noErr else {
            return false
        }
        return isRunning != 0
    }

    private func hasActiveAudioInputDevice() -> Bool {
        allAudioDeviceIDs().contains { deviceID in
            audioDeviceHasInputStreams(deviceID) && isAudioDeviceRunningSomewhere(deviceID)
        }
    }

    private func hasActiveCameraDevice() -> Bool {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var dataSize: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(
            CMIOObjectID(kCMIOObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return false
        }

        let count = Int(dataSize) / MemoryLayout<CMIODeviceID>.size
        var devices = [CMIODeviceID](repeating: 0, count: count)
        var dataUsed: UInt32 = 0
        guard CMIOObjectGetPropertyData(
            CMIOObjectID(kCMIOObjectSystemObject),
            &address,
            0,
            nil,
            dataSize,
            &dataUsed,
            &devices
        ) == noErr else {
            return false
        }

        var runningAddress = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )

        for deviceID in devices {
            guard CMIOObjectHasProperty(deviceID, &runningAddress) else { continue }
            var isRunning: UInt32 = 0
            var propUsed: UInt32 = 0
            let status = CMIOObjectGetPropertyData(
                deviceID,
                &runningAddress,
                0,
                nil,
                UInt32(MemoryLayout<UInt32>.size),
                &propUsed,
                &isRunning
            )
            if status == noErr && isRunning != 0 {
                return true
            }
        }
        return false
    }

    // MARK: - CLLocationManagerDelegate

    nonisolated public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            self?.handleLocationAuthorizationUpdate()
        }
    }

    nonisolated public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor [weak self] in
            self?.locationManager.stopUpdatingLocation()
        }
    }

    nonisolated public func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor [weak self] in
            self?.locationManager.stopUpdatingLocation()
        }
    }

    private func handleLocationAuthorizationUpdate() {
        let status = locationManager.authorizationStatus
        if status != .notDetermined {
            locationPromptTimeoutTask?.cancel()
            locationPromptTimeoutTask = nil
            locationUpdateSafetyStopTask?.cancel()
            locationUpdateSafetyStopTask = nil
            locationManager.stopUpdatingLocation()
        }
        onLocationAuthorizationChanged?()
    }

    private func mapLocationAuthorization(_ status: CLAuthorizationStatus) -> SystemPermissionStatus {
        switch status {
        case .authorizedAlways, .authorized:
            return .authorized
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }
}
