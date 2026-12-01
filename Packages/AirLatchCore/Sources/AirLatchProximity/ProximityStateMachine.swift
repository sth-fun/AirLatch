import AirLatchProtocol
import Foundation

/// States of the deterministic macOS proximity lock/unlock state machine.
public enum ProximityState: Equatable, Sendable {
    case disabled
    case present
    case paused(until: Date?)
    case trustedNetwork(ssid: String)
    case awayPending(startedAt: Date, lockAt: Date)
    case awayLocked
    case manualLockedWaitDeparture
    case awaitingIPhoneConfirm(challengeID: UUID, requestedAt: Date, expiresAt: Date)

    /// Indicates whether the Mac is currently in one of the locked states.
    public var isLockedState: Bool {
        switch self {
        case .awayLocked, .manualLockedWaitDeparture, .awaitingIPhoneConfirm:
            return true
        case .disabled, .present, .paused, .trustedNetwork, .awayPending:
            return false
        }
    }
}

/// Inputs accepted by `ProximityStateMachine.handle(_:)`.
public enum ProximityEvent: Equatable, Sendable {
    case rssiSample(deviceID: UUID, rssi: Double, at: Date)
    case deviceDisconnected(deviceID: UUID, at: Date)
    case tick(at: Date)
    case wifiChanged(ssid: String?, at: Date)
    case userInputActivity(secondsSinceLastInput: TimeInterval, at: Date)
    case mediaCallActivityChanged(isActive: Bool, at: Date)
    case systemScreenLocked(at: Date)
    case systemScreenUnlocked(at: Date)
    case systemWillSleep(at: Date)
    case systemDidWake(at: Date)
    case displayDidWake
    case abortPendingUnlockAttempt(suppressCurrentApproach: Bool)
    case cancelPendingLock(at: Date)
    case pause(durationSeconds: TimeInterval?, at: Date)
    case resume(at: Date)
    case remoteCommand(AirLatchCommand, at: Date)
    case updateConfig(ProximityConfig, at: Date)
}

/// Side effects emitted by `ProximityStateMachine.handle(_:)` for the host app layer to execute.
public enum ProximityEffect: Equatable, Sendable {
    case showCountdownHUD(remainingSeconds: TimeInterval)
    case hideCountdownHUD
    case lockScreen(pauseMedia: Bool, muteAudio: Bool, notifyIPhone: Bool)
    case unlockScreen
    case sendUnlockRequest(challengeID: UUID, expiresAt: Date)
    case cancelUnlockRequest(challengeID: UUID)
    case notifyUnlockPasswordLikelyChanged(consecutiveFailures: Int)
    case syncMacStatus(event: MacStatusEvent)
}

/// Observable per-device runtime telemetry exposed for UI rendering and diagnostics.
public struct DeviceProximitySnapshot: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let role: DeviceRole
    public let isRequired: Bool
    public let isEnabled: Bool
    public let isConnected: Bool
    public let rawRSSI: Double?
    public let smoothedRSSI: Double?
    public let estimatedDistanceMeters: Double?
    public let zone: ProximityZone
    public let lastSampleAt: Date?
    public let consecutiveUnlockSamples: Int
    public let isPresent: Bool
    public let isInUnlockZone: Bool
}

private struct DeviceRuntimeState: Equatable, Sendable {
    var config: TrackedDeviceConfig
    var filter: KalmanRSSIFilter
    var isConnected: Bool = false
    var hasEstablishedSignal: Bool = false
    var rawRSSI: Double?
    var smoothedRSSI: Double?
    var lastSampleAt: Date?
    var consecutiveUnlockSamples: Int = 0
}

/// Pure, clock-injected proximity state machine implementing hysteresis, anti-bounce,
/// multi-device policies, Mode 3 confirmation, and unlock failure circuit breaking.
public struct ProximityStateMachine: Equatable, Sendable {
    public private(set) var config: ProximityConfig
    public private(set) var state: ProximityState
    public private(set) var isScreenLocked: Bool
    public private(set) var consecutiveUnlockFailures: Int = 0
    public private(set) var currentWiFiSSID: String?
    public private(set) var isMediaCallActive: Bool = false
    public private(set) var isSleeping: Bool = false

    private var deviceStates: [UUID: DeviceRuntimeState]
    private var lastAutoLockTriggeredAt: Date?
    private var lastUserInputAt: Date?
    private var wakeGraceUntil: Date?
    private var pendingUnlockVerificationDeadline: Date?

    private var didSuppressConfirmForCurrentApproach: Bool = false
    private var didSuppressUnlockForCurrentApproach: Bool = false
    private var didSuppressLockForCurrentDeparture: Bool = false

    public init(config: ProximityConfig = ProximityConfig(), initialScreenLocked: Bool = false) {
        let normalized = config.normalized()
        self.config = normalized
        self.isScreenLocked = initialScreenLocked
        if !normalized.isEnabled {
            self.state = .disabled
        } else if initialScreenLocked {
            self.state = .awayLocked
        } else {
            self.state = .present
        }

        var initialDevices: [UUID: DeviceRuntimeState] = [:]
        for device in normalized.trackedDevices {
            initialDevices[device.id] = DeviceRuntimeState(
                config: device,
                filter: KalmanRSSIFilter(preset: normalized.filterPreset)
            )
        }
        self.deviceStates = initialDevices
    }

    /// Snapshot of all configured devices with their latest smoothed RSSI and presence flags.
    public var deviceSnapshots: [UUID: DeviceProximitySnapshot] {
        var result: [UUID: DeviceProximitySnapshot] = [:]
        for (id, runtime) in deviceStates {
            let zone = ProximityZone.classify(
                rssi: runtime.smoothedRSSI,
                lockThreshold: config.lockThresholdRSSI,
                unlockThreshold: config.unlockThresholdRSSI
            )
            let present = isDevicePresent(runtime)
            let inUnlockZone: Bool
            if let smoothed = runtime.smoothedRSSI {
                inUnlockZone = runtime.isConnected && smoothed >= config.unlockThresholdRSSI
            } else {
                inUnlockZone = false
            }
            result[id] = DeviceProximitySnapshot(
                id: runtime.config.id,
                name: runtime.config.name,
                role: runtime.config.role,
                isRequired: runtime.config.isRequired,
                isEnabled: runtime.config.isEnabled,
                isConnected: runtime.isConnected,
                rawRSSI: runtime.rawRSSI,
                smoothedRSSI: runtime.smoothedRSSI,
                estimatedDistanceMeters: config.distanceEstimator.estimatedMeters(forOptionalRSSI: runtime.smoothedRSSI),
                zone: zone,
                lastSampleAt: runtime.lastSampleAt,
                consecutiveUnlockSamples: runtime.consecutiveUnlockSamples,
                isPresent: present,
                isInUnlockZone: inUnlockZone
            )
        }
        return result
    }

    /// Builds an encrypted-channel `MacStatusPayload` summarizing the current machine state.
    public func makeStatusPayload(
        macDeviceID: UUID,
        macName: String,
        event: MacStatusEvent = .none,
        at now: Date
    ) -> MacStatusPayload {
        let bestRSSI = representativeSmoothedRSSI()
        let estimatedMeters = config.distanceEstimator.estimatedMeters(forOptionalRSSI: bestRSSI)
        let zone = ProximityZone.classify(
            rssi: bestRSSI,
            lockThreshold: config.lockThresholdRSSI,
            unlockThreshold: config.unlockThresholdRSSI
        )
        let isPaused: Bool
        let pausedUntil: Date?
        if case .paused(let until) = state {
            isPaused = true
            pausedUntil = until
        } else {
            isPaused = false
            pausedUntil = nil
        }

        let pendingChallengeID: UUID?
        if case .awaitingIPhoneConfirm(let challengeID, _, _) = state {
            pendingChallengeID = challengeID
        } else {
            pendingChallengeID = nil
        }

        return MacStatusPayload(
            macDeviceID: macDeviceID,
            macName: macName,
            lockStatus: isScreenLocked ? .locked : .unlocked,
            unlockMode: config.unlockMode,
            smoothedRSSI: bestRSSI,
            estimatedDistanceMeters: estimatedMeters,
            zone: zone,
            isPaused: isPaused,
            pausedUntil: pausedUntil,
            pendingChallengeID: pendingChallengeID,
            event: event,
            timestamp: now
        )
    }

    /// Processes a single event and returns ordered side effects to execute.
    @discardableResult
    public mutating func handle(_ event: ProximityEvent) -> [ProximityEffect] {
        var effects: [ProximityEffect] = []

        switch event {
        case .rssiSample(let deviceID, let rssi, let now):
            handleRSSISample(deviceID: deviceID, rssi: rssi, at: now, effects: &effects)

        case .deviceDisconnected(let deviceID, let now):
            handleDeviceDisconnected(deviceID: deviceID, at: now, effects: &effects)

        case .tick(let now):
            handleTick(at: now, effects: &effects)

        case .wifiChanged(let ssid, let now):
            handleWiFiChanged(ssid: ssid, at: now, effects: &effects)

        case .userInputActivity(let idleSeconds, let now):
            handleUserInputActivity(secondsSinceLastInput: idleSeconds, at: now, effects: &effects)

        case .mediaCallActivityChanged(let isActive, let now):
            handleMediaCallChanged(isActive: isActive, at: now, effects: &effects)

        case .systemScreenLocked(let now):
            handleSystemScreenLocked(at: now, effects: &effects)

        case .systemScreenUnlocked(let now):
            handleSystemScreenUnlocked(at: now, effects: &effects)

        case .systemWillSleep:
            handleSystemWillSleep(effects: &effects)

        case .systemDidWake(let now):
            handleSystemDidWake(at: now, effects: &effects)

        case .displayDidWake:
            didSuppressUnlockForCurrentApproach = false
            didSuppressConfirmForCurrentApproach = false

        case .abortPendingUnlockAttempt(let suppressCurrentApproach):
            pendingUnlockVerificationDeadline = nil
            if suppressCurrentApproach {
                didSuppressUnlockForCurrentApproach = true
            }

        case .cancelPendingLock:
            handleCancelPendingLock(effects: &effects)

        case .pause(let durationSeconds, let now):
            handlePause(durationSeconds: durationSeconds, at: now, effects: &effects)

        case .resume(let now):
            handleResume(at: now, effects: &effects)

        case .remoteCommand(let command, let now):
            handleRemoteCommand(command, at: now, effects: &effects)

        case .updateConfig(let newConfig, let now):
            handleUpdateConfig(newConfig, at: now, effects: &effects)
        }

        return effects
    }

    // MARK: - Event Handlers

    private mutating func handleRSSISample(
        deviceID: UUID,
        rssi: Double,
        at now: Date,
        effects: inout [ProximityEffect]
    ) {
        expireTimeouts(at: now, effects: &effects)

        guard var runtime = deviceStates[deviceID], runtime.config.isEnabled else {
            return
        }

        guard rssi.isFinite, rssi != KalmanRSSIFilter.sentinelInvalidRSSI else {
            return
        }

        runtime.lastSampleAt = now
        runtime.isConnected = true
        runtime.hasEstablishedSignal = true

        runtime.rawRSSI = rssi
        let previousSmoothed = runtime.smoothedRSSI
        let smoothed = runtime.filter.update(rawRSSI: rssi) ?? previousSmoothed
        runtime.smoothedRSSI = smoothed

        if let smoothed, smoothed >= config.unlockThresholdRSSI {
            runtime.consecutiveUnlockSamples += 1
        } else {
            runtime.consecutiveUnlockSamples = 0
        }

        deviceStates[deviceID] = runtime

        evaluatePolicyTransitions(at: now, allowUnlockEvaluation: true, effects: &effects)
    }

    private mutating func handleDeviceDisconnected(
        deviceID: UUID,
        at now: Date,
        effects: inout [ProximityEffect]
    ) {
        expireTimeouts(at: now, effects: &effects)

        guard var runtime = deviceStates[deviceID], runtime.config.isEnabled else {
            return
        }

        markDeviceDeparted(&runtime)
        deviceStates[deviceID] = runtime

        evaluatePolicyTransitions(at: now, allowUnlockEvaluation: false, effects: &effects)
    }

    private mutating func handleTick(at now: Date, effects: inout [ProximityEffect]) {
        expireTimeouts(at: now, effects: &effects)

        if case .paused(let until) = state, let until, now >= until {
            resumeFromPause(at: now, effects: &effects)
        }

        // Expire stale devices whose signal updates stopped arriving beyond signalLostTimeoutSeconds.
        if !isSleeping && !isInWakeGrace(at: now) {
            for (id, var runtime) in deviceStates where runtime.config.isEnabled {
                if let lastSampleAt = runtime.lastSampleAt,
                   runtime.isConnected,
                   now.timeIntervalSince(lastSampleAt) >= config.signalLostTimeoutSeconds {
                    markDeviceDeparted(&runtime)
                    deviceStates[id] = runtime
                }
            }
        }

        evaluatePolicyTransitions(at: now, allowUnlockEvaluation: false, effects: &effects)
    }

    private mutating func handleWiFiChanged(
        ssid: String?,
        at now: Date,
        effects: inout [ProximityEffect]
    ) {
        let normalizedSSID = ssid?.trimmingCharacters(in: .whitespacesAndNewlines)
        currentWiFiSSID = (normalizedSSID?.isEmpty == false) ? normalizedSSID : nil

        guard config.isEnabled else { return }

        if isCurrentWiFiTrusted, let trustedSSID = currentWiFiSSID {
            switch state {
            case .present:
                state = .trustedNetwork(ssid: trustedSSID)
                effects.append(.syncMacStatus(event: .trustedNetworkEntered))
            case .awayPending:
                effects.append(.hideCountdownHUD)
                state = .trustedNetwork(ssid: trustedSSID)
                effects.append(.syncMacStatus(event: .trustedNetworkEntered))
            case .trustedNetwork:
                state = .trustedNetwork(ssid: trustedSSID)
            case .disabled, .paused, .awayLocked, .manualLockedWaitDeparture, .awaitingIPhoneConfirm:
                break
            }
        } else if case .trustedNetwork = state {
            state = .present
            effects.append(.syncMacStatus(event: .trustedNetworkExited))
            evaluatePolicyTransitions(at: now, allowUnlockEvaluation: false, effects: &effects)
        }
    }

    private mutating func handleUserInputActivity(
        secondsSinceLastInput: TimeInterval,
        at now: Date,
        effects: inout [ProximityEffect]
    ) {
        guard secondsSinceLastInput.isFinite else { return }
        let clampedIdle = max(0, secondsSinceLastInput)
        let inferredInputAt = now.addingTimeInterval(-clampedIdle)
        if let existing = lastUserInputAt {
            if inferredInputAt > existing {
                lastUserInputAt = inferredInputAt
            }
        } else {
            lastUserInputAt = inferredInputAt
        }

        if case .awayPending = state, isUserInputRecentlyActive(at: now) {
            state = .present
            effects.append(.hideCountdownHUD)
        }
    }

    private mutating func handleMediaCallChanged(
        isActive: Bool,
        at now: Date,
        effects: inout [ProximityEffect]
    ) {
        isMediaCallActive = isActive
        if isActive && config.suppressLockDuringMediaCalls, case .awayPending = state {
            state = .present
            effects.append(.hideCountdownHUD)
        } else if !isActive {
            evaluatePolicyTransitions(at: now, allowUnlockEvaluation: false, effects: &effects)
        }
    }

    private mutating func handleSystemScreenLocked(at now: Date, effects: inout [ProximityEffect]) {
        isScreenLocked = true
        didSuppressLockForCurrentDeparture = false
        pendingUnlockVerificationDeadline = nil

        if case .awayPending = state {
            effects.append(.hideCountdownHUD)
        } else if case .awaitingIPhoneConfirm(let challengeID, _, _) = state {
            effects.append(.cancelUnlockRequest(challengeID: challengeID))
        }

        // Closed-loop check: if this notification arrived within the auto-lock window, treat as our own lock.
        if let triggeredAt = lastAutoLockTriggeredAt,
           now.timeIntervalSince(triggeredAt) <= config.autoLockNotificationWindowSeconds,
           state == .awayLocked {
            lastAutoLockTriggeredAt = nil
            return
        }

        lastAutoLockTriggeredAt = nil

        guard state != .disabled else { return }
        if case .paused = state {
            return
        }

        // Manual lock (Ctrl+Cmd+Q, lid close, or remote lock): enforce anti-bounce if devices are still present.
        if isPolicyPresent() {
            state = .manualLockedWaitDeparture
        } else {
            state = .awayLocked
        }
        effects.append(.syncMacStatus(event: .manualLocked))
    }

    private mutating func handleSystemScreenUnlocked(at now: Date, effects: inout [ProximityEffect]) {
        isScreenLocked = false
        pendingUnlockVerificationDeadline = nil
        consecutiveUnlockFailures = 0
        lastAutoLockTriggeredAt = nil
        didSuppressConfirmForCurrentApproach = false
        didSuppressUnlockForCurrentApproach = false
        didSuppressLockForCurrentDeparture = false

        if case .awaitingIPhoneConfirm(let challengeID, _, _) = state {
            effects.append(.cancelUnlockRequest(challengeID: challengeID))
        } else if case .awayPending = state {
            effects.append(.hideCountdownHUD)
        }

        guard state != .disabled else { return }
        if case .paused = state {
            return
        }

        if isCurrentWiFiTrusted, let trustedSSID = currentWiFiSSID {
            state = .trustedNetwork(ssid: trustedSSID)
        } else {
            state = .present
        }
        effects.append(.syncMacStatus(event: .unlocked))
    }

    private mutating func handleSystemWillSleep(effects: inout [ProximityEffect]) {
        isSleeping = true
        pendingUnlockVerificationDeadline = nil
        if case .awayPending = state {
            state = .present
            effects.append(.hideCountdownHUD)
        } else if case .awaitingIPhoneConfirm(let challengeID, _, _) = state {
            state = .awayLocked
            effects.append(.cancelUnlockRequest(challengeID: challengeID))
        }
    }

    private mutating func handleSystemDidWake(at now: Date, effects: inout [ProximityEffect]) {
        isSleeping = false
        wakeGraceUntil = now.addingTimeInterval(config.wakeGracePeriodSeconds)
        didSuppressUnlockForCurrentApproach = false
        didSuppressConfirmForCurrentApproach = false

        // Reset pre-sleep sample timestamps so wake reconnect gets a full grace + timeout window.
        for (id, var runtime) in deviceStates where runtime.lastSampleAt != nil {
            if let last = runtime.lastSampleAt, last < now {
                runtime.lastSampleAt = now
                deviceStates[id] = runtime
            }
        }
    }

    private mutating func handleCancelPendingLock(effects: inout [ProximityEffect]) {
        guard case .awayPending = state else { return }
        didSuppressLockForCurrentDeparture = true
        state = .present
        effects.append(.hideCountdownHUD)
    }

    private mutating func handlePause(
        durationSeconds: TimeInterval?,
        at now: Date,
        effects: inout [ProximityEffect]
    ) {
        guard state != .disabled else { return }

        if case .awayPending = state {
            effects.append(.hideCountdownHUD)
        } else if case .awaitingIPhoneConfirm(let challengeID, _, _) = state {
            effects.append(.cancelUnlockRequest(challengeID: challengeID))
        }

        let until: Date?
        if let durationSeconds, durationSeconds.isFinite, durationSeconds > 0 {
            until = now.addingTimeInterval(durationSeconds)
        } else {
            until = nil
        }

        state = .paused(until: until)
        effects.append(.syncMacStatus(event: .paused))
    }

    private mutating func handleResume(at now: Date, effects: inout [ProximityEffect]) {
        guard case .paused = state else { return }
        resumeFromPause(at: now, effects: &effects)
        evaluatePolicyTransitions(at: now, allowUnlockEvaluation: false, effects: &effects)
    }

    private mutating func handleRemoteCommand(
        _ command: AirLatchCommand,
        at now: Date,
        effects: inout [ProximityEffect]
    ) {
        switch command.kind {
        case .lock:
            // Remote lock has highest priority regardless of unlock mode or pause/trusted-Wi-Fi state.
            guard state != .disabled else { return }
            if case .awayPending = state {
                effects.append(.hideCountdownHUD)
            } else if case .awaitingIPhoneConfirm(let challengeID, _, _) = state {
                effects.append(.cancelUnlockRequest(challengeID: challengeID))
            }

            isScreenLocked = true
            pendingUnlockVerificationDeadline = nil
            lastAutoLockTriggeredAt = nil
            didSuppressLockForCurrentDeparture = false

            if case .paused = state {
                // Keep paused monitoring state while still locking the Mac immediately.
            } else if isPolicyPresent() {
                state = .manualLockedWaitDeparture
            } else {
                state = .awayLocked
            }

            effects.append(
                .lockScreen(
                    pauseMedia: config.pauseMediaOnLock,
                    muteAudio: config.muteAudioOnLock,
                    notifyIPhone: config.notifyIPhoneOnLock
                )
            )
            effects.append(.syncMacStatus(event: .manualLocked))

        case .unlock:
            // Remote unlock has highest priority regardless of unlock mode.
            guard state != .disabled, isScreenLocked else { return }
            if case .awaitingIPhoneConfirm(let challengeID, _, _) = state {
                effects.append(.cancelUnlockRequest(challengeID: challengeID))
                state = .awayLocked
            }
            effects.append(.unlockScreen)

        case .pause:
            handlePause(durationSeconds: command.pauseDurationSeconds, at: now, effects: &effects)

        case .resume:
            handleResume(at: now, effects: &effects)

        case .approveUnlock:
            guard case .awaitingIPhoneConfirm(let activeChallengeID, _, let expiresAt) = state,
                  let commandChallengeID = command.challengeID,
                  commandChallengeID == activeChallengeID,
                  now <= expiresAt
            else {
                return
            }

            pendingUnlockVerificationDeadline = now.addingTimeInterval(
                config.unlockVerificationTimeoutSeconds
            )
            state = .awayLocked
            effects.append(.unlockScreen)

        case .denyUnlock:
            guard case .awaitingIPhoneConfirm(let activeChallengeID, _, _) = state,
                  let commandChallengeID = command.challengeID,
                  commandChallengeID == activeChallengeID
            else {
                return
            }

            didSuppressConfirmForCurrentApproach = true
            state = .awayLocked

        case .unlockRequest:
            // Outbound Mac -> iOS message; no-op if fed back into the Mac state machine.
            break
        }
    }

    private mutating func handleUpdateConfig(
        _ newConfig: ProximityConfig,
        at now: Date,
        effects: inout [ProximityEffect]
    ) {
        let normalized = newConfig.normalized()
        var updatedDevices: [UUID: DeviceRuntimeState] = [:]

        for device in normalized.trackedDevices {
            if var existing = deviceStates[device.id] {
                existing.config = device
                existing.filter.apply(preset: normalized.filterPreset)
                if !device.isEnabled {
                    existing.consecutiveUnlockSamples = 0
                }
                updatedDevices[device.id] = existing
            } else {
                updatedDevices[device.id] = DeviceRuntimeState(
                    config: device,
                    filter: KalmanRSSIFilter(preset: normalized.filterPreset)
                )
            }
        }

        deviceStates = updatedDevices
        config = normalized

        if !normalized.isEnabled {
            if case .awayPending = state {
                effects.append(.hideCountdownHUD)
            } else if case .awaitingIPhoneConfirm(let challengeID, _, _) = state {
                effects.append(.cancelUnlockRequest(challengeID: challengeID))
            }
            pendingUnlockVerificationDeadline = nil
            state = .disabled
            return
        }

        if state == .disabled {
            if isScreenLocked {
                state = .awayLocked
            } else if isCurrentWiFiTrusted, let trustedSSID = currentWiFiSSID {
                state = .trustedNetwork(ssid: trustedSSID)
            } else {
                state = .present
            }
            return
        }

        if case .trustedNetwork(let activeSSID) = state, !normalized.trustedWiFiSSIDs.contains(activeSSID) {
            state = .present
            effects.append(.syncMacStatus(event: .trustedNetworkExited))
        } else if (state == .present || isAwayPending), isCurrentWiFiTrusted, let trustedSSID = currentWiFiSSID {
            if isAwayPending {
                effects.append(.hideCountdownHUD)
            }
            state = .trustedNetwork(ssid: trustedSSID)
            effects.append(.syncMacStatus(event: .trustedNetworkEntered))
            return
        }

        evaluatePolicyTransitions(at: now, allowUnlockEvaluation: false, effects: &effects)
    }

    // MARK: - Core Policy Evaluation & Timeout Handling

    private mutating func expireTimeouts(at now: Date, effects: inout [ProximityEffect]) {
        // 1. Check Mode 3 challenge TTL expiration.
        if case .awaitingIPhoneConfirm(let challengeID, _, let expiresAt) = state, now >= expiresAt {
            didSuppressConfirmForCurrentApproach = true
            state = .awayLocked
            effects.append(.cancelUnlockRequest(challengeID: challengeID))
        }

        // 2. Check automatic unlock verification timeout (circuit breaker for changed Mac password).
        if let deadline = pendingUnlockVerificationDeadline, now >= deadline {
            pendingUnlockVerificationDeadline = nil
            consecutiveUnlockFailures += 1
            didSuppressUnlockForCurrentApproach = true

            if consecutiveUnlockFailures >= config.maxConsecutiveUnlockFailures {
                config.unlockMode = .lockOnly
                effects.append(
                    .notifyUnlockPasswordLikelyChanged(
                        consecutiveFailures: consecutiveUnlockFailures
                    )
                )
                effects.append(.syncMacStatus(event: .none))
            }
        }
    }

    private mutating func evaluatePolicyTransitions(
        at now: Date,
        allowUnlockEvaluation: Bool,
        effects: inout [ProximityEffect]
    ) {
        guard config.isEnabled else { return }

        let departed = hasPolicyDeparted()
        let present = isPolicyPresent()

        if present {
            didSuppressLockForCurrentDeparture = false
        }

        if departed {
            didSuppressConfirmForCurrentApproach = false
            didSuppressUnlockForCurrentApproach = false
        }

        switch state {
        case .disabled, .paused, .trustedNetwork, .awaitingIPhoneConfirm:
            break

        case .present:
            guard departed,
                  !didSuppressLockForCurrentDeparture,
                  !isSleeping,
                  !isInWakeGrace(at: now),
                  !(config.suppressLockDuringMediaCalls && isMediaCallActive),
                  !isUserInputRecentlyActive(at: now)
            else {
                return
            }

            let lockAt = now.addingTimeInterval(config.gracePeriodSeconds)
            state = .awayPending(startedAt: now, lockAt: lockAt)
            effects.append(.showCountdownHUD(remainingSeconds: config.gracePeriodSeconds))

        case .awayPending(_, let lockAt):
            if present || isUserInputRecentlyActive(at: now) || (config.suppressLockDuringMediaCalls && isMediaCallActive) {
                state = .present
                effects.append(.hideCountdownHUD)
                return
            }

            if now >= lockAt {
                state = .awayLocked
                isScreenLocked = true
                lastAutoLockTriggeredAt = now
                effects.append(.hideCountdownHUD)
                effects.append(.syncMacStatus(event: config.notifyIPhoneOnLock ? .autoLocked : .none))
                effects.append(
                    .lockScreen(
                        pauseMedia: config.pauseMediaOnLock,
                        muteAudio: config.muteAudioOnLock,
                        notifyIPhone: config.notifyIPhoneOnLock
                    )
                )
            } else {
                let remaining = max(0, lockAt.timeIntervalSince(now))
                effects.append(.showCountdownHUD(remainingSeconds: remaining))
            }

        case .manualLockedWaitDeparture:
            if departed {
                state = .awayLocked
            }

        case .awayLocked:
            guard allowUnlockEvaluation,
                  !isSleeping,
                  !didSuppressConfirmForCurrentApproach,
                  !didSuppressUnlockForCurrentApproach,
                  pendingUnlockVerificationDeadline == nil
            else {
                return
            }

            switch config.unlockMode {
            case .lockOnly:
                break

            case .autoUnlock:
                guard isAutoUnlockTriggered() else { return }
                pendingUnlockVerificationDeadline = now.addingTimeInterval(
                    config.unlockVerificationTimeoutSeconds
                )
                effects.append(.unlockScreen)

            case .confirmOnIPhone:
                guard isConfirmUnlockTriggered() else { return }
                let challengeID = UUID()
                let expiresAt = now.addingTimeInterval(config.unlockRequestTTLSeconds)
                state = .awaitingIPhoneConfirm(
                    challengeID: challengeID,
                    requestedAt: now,
                    expiresAt: expiresAt
                )
                effects.append(.sendUnlockRequest(challengeID: challengeID, expiresAt: expiresAt))
            }
        }
    }

    private mutating func resumeFromPause(at now: Date, effects: inout [ProximityEffect]) {
        if isScreenLocked {
            state = isPolicyPresent() ? .manualLockedWaitDeparture : .awayLocked
        } else if isCurrentWiFiTrusted, let trustedSSID = currentWiFiSSID {
            state = .trustedNetwork(ssid: trustedSSID)
        } else {
            state = .present
        }
        effects.append(.syncMacStatus(event: .resumed))
    }

    // MARK: - Device & Policy Helpers

    private var isCurrentWiFiTrusted: Bool {
        guard let currentWiFiSSID else { return false }
        return config.trustedWiFiSSIDs.contains(currentWiFiSSID)
    }

    private var isAwayPending: Bool {
        if case .awayPending = state { return true }
        return false
    }

    private func isInWakeGrace(at now: Date) -> Bool {
        guard let wakeGraceUntil else { return false }
        return now < wakeGraceUntil
    }

    private func isUserInputRecentlyActive(at now: Date) -> Bool {
        guard let lastUserInputAt, config.inputActivityCooldownSeconds > 0 else {
            return false
        }
        return now.timeIntervalSince(lastUserInputAt) < config.inputActivityCooldownSeconds
    }

    private mutating func markDeviceDeparted(_ runtime: inout DeviceRuntimeState) {
        runtime.isConnected = false
        runtime.hasEstablishedSignal = true
        runtime.rawRSSI = nil
        runtime.smoothedRSSI = nil
        runtime.consecutiveUnlockSamples = 0
        runtime.filter.reset()
    }

    private func policyRelevantDevices() -> [DeviceRuntimeState] {
        let enabled = config.trackedDevices.compactMap { device -> DeviceRuntimeState? in
            guard device.isEnabled else { return nil }
            return deviceStates[device.id]
        }

        switch config.multiDevicePolicy {
        case .anyPresent:
            return enabled
        case .allRequired:
            let required = enabled.filter(\.config.isRequired)
            return required.isEmpty ? enabled : required
        case .primaryOnly:
            return enabled.filter { $0.config.role == .primaryIPhone }
        }
    }

    private func isDevicePresent(_ runtime: DeviceRuntimeState) -> Bool {
        guard runtime.config.isEnabled,
              runtime.isConnected,
              let smoothed = runtime.smoothedRSSI
        else {
            return false
        }
        return smoothed > config.lockThresholdRSSI
    }

    private func isDeviceInUnlockZone(_ runtime: DeviceRuntimeState) -> Bool {
        guard runtime.config.isEnabled,
              runtime.isConnected,
              let smoothed = runtime.smoothedRSSI
        else {
            return false
        }
        return smoothed >= config.unlockThresholdRSSI
            && runtime.consecutiveUnlockSamples >= config.unlockDebounceSamples
    }

    private func isPolicyPresent() -> Bool {
        let relevant = policyRelevantDevices()
        guard !relevant.isEmpty else { return false }

        switch config.multiDevicePolicy {
        case .anyPresent, .primaryOnly:
            return relevant.contains(where: isDevicePresent)
        case .allRequired:
            return relevant.allSatisfy(isDevicePresent)
        }
    }

    private func hasPolicyDeparted() -> Bool {
        let relevant = policyRelevantDevices()
        guard !relevant.isEmpty else { return false }

        switch config.multiDevicePolicy {
        case .anyPresent, .primaryOnly:
            // Avoid locking before any relevant device has ever reported a signal or disconnect.
            let anyEstablished = relevant.contains(where: \.hasEstablishedSignal)
            guard anyEstablished else { return false }
            return !relevant.contains(where: isDevicePresent)

        case .allRequired:
            return relevant.contains { runtime in
                runtime.hasEstablishedSignal && !isDevicePresent(runtime)
            }
        }
    }

    private func isAutoUnlockTriggered() -> Bool {
        let relevant = policyRelevantDevices()
        guard !relevant.isEmpty else { return false }

        switch config.multiDevicePolicy {
        case .anyPresent, .primaryOnly:
            return relevant.contains(where: isDeviceInUnlockZone)
        case .allRequired:
            guard relevant.allSatisfy(isDevicePresent) else { return false }
            if let primary = relevant.first(where: { $0.config.role == .primaryIPhone }) {
                return isDeviceInUnlockZone(primary)
            }
            return relevant.contains(where: isDeviceInUnlockZone)
        }
    }

    private func isConfirmUnlockTriggered() -> Bool {
        let enabled = config.trackedDevices.compactMap { device -> DeviceRuntimeState? in
            guard device.isEnabled else { return nil }
            return deviceStates[device.id]
        }
        guard let primary = enabled.first(where: { $0.config.role == .primaryIPhone }),
              isDeviceInUnlockZone(primary)
        else {
            return false
        }

        if config.multiDevicePolicy == .allRequired {
            return isPolicyPresent()
        }
        return true
    }

    private func representativeSmoothedRSSI() -> Double? {
        let enabled = config.trackedDevices.compactMap { device -> DeviceRuntimeState? in
            guard device.isEnabled else { return nil }
            return deviceStates[device.id]
        }
        if let primary = enabled.first(where: { $0.config.role == .primaryIPhone }),
           let primaryRSSI = primary.smoothedRSSI {
            return primaryRSSI
        }
        return enabled.compactMap(\.smoothedRSSI).max()
    }
}
