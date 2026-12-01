import AirLatchProtocol
import AirLatchProximity
import Foundation
import Testing

@Suite("ProximityStateMachine Tests")
struct ProximityStateMachineTests {
    private let iPhoneID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let watchID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    private let t0 = Date(timeIntervalSince1970: 1_780_010_000)

    private func makeSingleDeviceConfig(
        unlockMode: UnlockMode = .lockOnly,
        policy: MultiDevicePolicy = .anyPresent,
        includeWatch: Bool = false,
        watchRequired: Bool = false
    ) -> ProximityConfig {
        var devices = [
            TrackedDeviceConfig(
                id: iPhoneID,
                name: "iPhone",
                role: .primaryIPhone,
                isRequired: true,
                isEnabled: true
            )
        ]
        if includeWatch {
            devices.append(
                TrackedDeviceConfig(
                    id: watchID,
                    name: "Apple Watch",
                    role: .passiveAuxiliary,
                    isRequired: watchRequired,
                    isEnabled: true
                )
            )
        }
        return ProximityConfig(
            isEnabled: true,
            unlockMode: unlockMode,
            multiDevicePolicy: policy,
            trackedDevices: devices,
            lockThresholdRSSI: -78,
            unlockThresholdRSSI: -62,
            filterPreset: .responsive,
            gracePeriodSeconds: 6,
            signalLostTimeoutSeconds: 8,
            inputActivityCooldownSeconds: 5,
            unlockDebounceSamples: 2
        )
    }

    private func feedSamples(
        into machine: inout ProximityStateMachine,
        deviceID: UUID,
        rssi: Double,
        count: Int,
        startAt: Date,
        interval: TimeInterval = 1
    ) -> [ProximityEffect] {
        var allEffects: [ProximityEffect] = []
        for index in 0..<count {
            let timestamp = startAt.addingTimeInterval(Double(index) * interval)
            allEffects.append(
                contentsOf: machine.handle(.rssiSample(deviceID: deviceID, rssi: rssi, at: timestamp))
            )
        }
        return allEffects
    }

    @Test("Config normalization enforces at least 6 dBm hysteresis deadband")
    func configNormalizationEnforcesHysteresis() {
        let config = ProximityConfig(
            lockThresholdRSSI: -65,
            unlockThresholdRSSI: -68,
            gracePeriodSeconds: 1,
            trustedWiFiSSIDs: ["  HomeWiFi  ", ""]
        )
        #expect(config.lockThresholdRSSI == -65)
        #expect(config.unlockThresholdRSSI == -59)
        #expect(config.unlockThresholdRSSI - config.lockThresholdRSSI >= 6)
        #expect(config.gracePeriodSeconds == 3)
        #expect(config.trustedWiFiSSIDs == ["HomeWiFi"])
    }

    @Test("Walking away triggers grace period countdown then auto-locks with anti-self-lock closed loop")
    func walkAwayAutoLockAndClosedLoop() {
        var config = makeSingleDeviceConfig(unlockMode: .lockOnly)
        config.pauseMediaOnLock = true
        config.muteAudioOnLock = true
        config.notifyIPhoneOnLock = true
        var machine = ProximityStateMachine(config: config)

        // Establish presence close to the Mac.
        _ = feedSamples(into: &machine, deviceID: iPhoneID, rssi: -58, count: 3, startAt: t0)
        #expect(machine.state == .present)

        // Move far below lock threshold until smoothed RSSI crosses <= -78 and enters awayPending.
        var awayEffects: [ProximityEffect] = []
        for offset in 3..<18 {
            let stepEffects = machine.handle(
                .rssiSample(deviceID: iPhoneID, rssi: -90, at: t0.addingTimeInterval(Double(offset)))
            )
            awayEffects.append(contentsOf: stepEffects)
            if case .awayPending = machine.state {
                break
            }
        }
        #expect(awayEffects.contains { if case .showCountdownHUD = $0 { return true }; return false })
        guard case .awayPending(_, let lockAt) = machine.state else {
            Issue.record("Expected awayPending state after walking away, got \(machine.state)")
            return
        }

        // Advance clock to lockAt to trigger lockScreen.
        let lockEffects = machine.handle(.tick(at: lockAt))
        #expect(machine.state == .awayLocked)
        #expect(machine.isScreenLocked)
        #expect(lockEffects.contains(.hideCountdownHUD))
        #expect(lockEffects.contains(.lockScreen(pauseMedia: true, muteAudio: true, notifyIPhone: true)))
        #expect(lockEffects.contains(.syncMacStatus(event: .autoLocked)))

        // OS screen lock notification within 3s must stay awayLocked (not manualLockedWaitDeparture).
        _ = machine.handle(.systemScreenLocked(at: lockAt.addingTimeInterval(1)))
        #expect(machine.state == .awayLocked)
    }

    @Test("Disabling notifyIPhoneOnLock suppresses autoLocked sync event")
    func disabledNotifyIPhoneSuppressesAutoLockedEvent() {
        var config = makeSingleDeviceConfig(unlockMode: .lockOnly)
        config.notifyIPhoneOnLock = false
        var machine = ProximityStateMachine(config: config)

        _ = feedSamples(into: &machine, deviceID: iPhoneID, rssi: -58, count: 3, startAt: t0)
        _ = feedSamples(into: &machine, deviceID: iPhoneID, rssi: -90, count: 6, startAt: t0.addingTimeInterval(3))
        let lockEffects = machine.handle(.tick(at: t0.addingTimeInterval(15)))

        #expect(machine.state == .awayLocked)
        #expect(lockEffects.contains(.syncMacStatus(event: .none)))
        #expect(!lockEffects.contains(.syncMacStatus(event: .autoLocked)))
    }

    @Test("Brief RSSI dip cancels awayPending back to present when signal recovers")
    func briefDipRecoversBeforeLock() {
        var machine = ProximityStateMachine(config: makeSingleDeviceConfig())
        _ = feedSamples(into: &machine, deviceID: iPhoneID, rssi: -60, count: 3, startAt: t0)
        _ = machine.handle(.deviceDisconnected(deviceID: iPhoneID, at: t0.addingTimeInterval(3)))
        guard case .awayPending = machine.state else {
            Issue.record("Expected awayPending after disconnect")
            return
        }

        let recoveryEffects = machine.handle(
            .rssiSample(deviceID: iPhoneID, rssi: -70, at: t0.addingTimeInterval(5))
        )
        #expect(machine.state == .present)
        #expect(recoveryEffects.contains(.hideCountdownHUD))
    }

    @Test("Manual lock anti-bounce requires actual departure before auto-unlock can fire")
    func manualLockAntiBounceRequiresDeparture() {
        var machine = ProximityStateMachine(config: makeSingleDeviceConfig(unlockMode: .autoUnlock))
        _ = feedSamples(into: &machine, deviceID: iPhoneID, rssi: -56, count: 3, startAt: t0)

        // User manually presses Ctrl+Cmd+Q while iPhone stays on desk at -56 dBm.
        let manualLockEffects = machine.handle(.systemScreenLocked(at: t0.addingTimeInterval(10)))
        #expect(machine.state == .manualLockedWaitDeparture)
        #expect(manualLockEffects.contains(.syncMacStatus(event: .manualLocked)))

        // Repeated strong RSSI samples on desk must NOT bounce-unlock.
        let deskEffects = feedSamples(
            into: &machine,
            deviceID: iPhoneID,
            rssi: -55,
            count: 5,
            startAt: t0.addingTimeInterval(11)
        )
        #expect(!deskEffects.contains(.unlockScreen))
        #expect(machine.state == .manualLockedWaitDeparture)

        // User takes iPhone away -> transitions to awayLocked.
        _ = machine.handle(.deviceDisconnected(deviceID: iPhoneID, at: t0.addingTimeInterval(20)))
        #expect(machine.state == .awayLocked)

        // User returns into unlock zone for 2 consecutive samples -> now autoUnlock triggers.
        let returnEffects = feedSamples(
            into: &machine,
            deviceID: iPhoneID,
            rssi: -56,
            count: 2,
            startAt: t0.addingTimeInterval(30)
        )
        #expect(returnEffects.contains(.unlockScreen))

        _ = machine.handle(.systemScreenUnlocked(at: t0.addingTimeInterval(32)))
        #expect(machine.state == .present)
    }

    @Test("Mode 3 sends single unlockRequest per approach, rejects expired/wrong IDs, and unlocks on valid approval")
    func mode3SingleRequestConstraintAndApproval() {
        var machine = ProximityStateMachine(config: makeSingleDeviceConfig(unlockMode: .confirmOnIPhone))
        machine = ProximityStateMachine(
            config: makeSingleDeviceConfig(unlockMode: .confirmOnIPhone),
            initialScreenLocked: true
        )

        // Approach into unlock zone -> emits unlockRequest once.
        let approachEffects = feedSamples(into: &machine, deviceID: iPhoneID, rssi: -55, count: 2, startAt: t0)
        guard case .awaitingIPhoneConfirm(let challengeID, _, let expiresAt) = machine.state else {
            Issue.record("Expected awaitingIPhoneConfirm, got \(machine.state)")
            return
        }
        #expect(approachEffects.contains(.sendUnlockRequest(challengeID: challengeID, expiresAt: expiresAt)))

        // Wrong challengeID is ignored.
        let wrongApproval = machine.handle(
            .remoteCommand(.approveUnlock(challengeID: UUID()), at: t0.addingTimeInterval(2))
        )
        #expect(!wrongApproval.contains(.unlockScreen))
        #expect(machine.state == .awaitingIPhoneConfirm(challengeID: challengeID, requestedAt: t0.addingTimeInterval(1), expiresAt: expiresAt))

        // Deny suppresses re-prompting for the rest of this approach.
        _ = machine.handle(.remoteCommand(.denyUnlock(challengeID: challengeID), at: t0.addingTimeInterval(5)))
        #expect(machine.state == .awayLocked)

        let repeatEffects = feedSamples(
            into: &machine,
            deviceID: iPhoneID,
            rssi: -54,
            count: 4,
            startAt: t0.addingTimeInterval(6)
        )
        #expect(repeatEffects.isEmpty)
        #expect(machine.state == .awayLocked)

        // Leave once, then approach again -> new unlockRequest is allowed.
        _ = machine.handle(.deviceDisconnected(deviceID: iPhoneID, at: t0.addingTimeInterval(12)))
        let secondApproach = feedSamples(
            into: &machine,
            deviceID: iPhoneID,
            rssi: -56,
            count: 2,
            startAt: t0.addingTimeInterval(20)
        )
        guard case .awaitingIPhoneConfirm(let secondChallengeID, _, let secondExpiresAt) = machine.state else {
            Issue.record("Expected second awaitingIPhoneConfirm after leaving and returning")
            return
        }
        #expect(secondChallengeID != challengeID)
        #expect(secondApproach.contains(.sendUnlockRequest(challengeID: secondChallengeID, expiresAt: secondExpiresAt)))

        // Timeout at expiresAt cancels request and suppresses repeat until next departure.
        let timeoutEffects = machine.handle(.tick(at: secondExpiresAt))
        #expect(timeoutEffects.contains(.cancelUnlockRequest(challengeID: secondChallengeID)))
        #expect(machine.state == .awayLocked)

        // Leave and return a third time -> approveUnlock succeeds.
        _ = machine.handle(.deviceDisconnected(deviceID: iPhoneID, at: secondExpiresAt.addingTimeInterval(1)))
        _ = feedSamples(
            into: &machine,
            deviceID: iPhoneID,
            rssi: -55,
            count: 2,
            startAt: secondExpiresAt.addingTimeInterval(5)
        )
        guard case .awaitingIPhoneConfirm(let thirdChallengeID, _, _) = machine.state else {
            Issue.record("Expected third awaitingIPhoneConfirm")
            return
        }
        let approveEffects = machine.handle(
            .remoteCommand(
                .approveUnlock(challengeID: thirdChallengeID),
                at: secondExpiresAt.addingTimeInterval(8)
            )
        )
        #expect(approveEffects.contains(.unlockScreen))

        _ = machine.handle(.systemScreenUnlocked(at: secondExpiresAt.addingTimeInterval(9)))
        #expect(machine.state == .present)
    }

    @Test("Multi-device policies: anyPresent, allRequired, and primaryOnly")
    func multiDevicePolicies() {
        // 1) anyPresent: leaving iPhone on desk while Watch walks away stays unlocked.
        var anyMachine = ProximityStateMachine(
            config: makeSingleDeviceConfig(
                unlockMode: .autoUnlock,
                policy: .anyPresent,
                includeWatch: true,
                watchRequired: false
            )
        )
        _ = feedSamples(into: &anyMachine, deviceID: iPhoneID, rssi: -58, count: 2, startAt: t0)
        _ = feedSamples(into: &anyMachine, deviceID: watchID, rssi: -60, count: 2, startAt: t0)
        _ = anyMachine.handle(.deviceDisconnected(deviceID: watchID, at: t0.addingTimeInterval(5)))
        #expect(anyMachine.state == .present)

        // Only once iPhone also disconnects does awayPending begin.
        _ = anyMachine.handle(.deviceDisconnected(deviceID: iPhoneID, at: t0.addingTimeInterval(6)))
        guard case .awayPending = anyMachine.state else {
            Issue.record("Expected awayPending once all devices departed under anyPresent")
            return
        }

        // 2) allRequired: losing Watch alone initiates awayPending even if iPhone stays on desk.
        var allReqMachine = ProximityStateMachine(
            config: makeSingleDeviceConfig(
                unlockMode: .autoUnlock,
                policy: .allRequired,
                includeWatch: true,
                watchRequired: true
            )
        )
        _ = feedSamples(into: &allReqMachine, deviceID: iPhoneID, rssi: -58, count: 2, startAt: t0)
        _ = feedSamples(into: &allReqMachine, deviceID: watchID, rssi: -60, count: 2, startAt: t0)
        _ = allReqMachine.handle(.deviceDisconnected(deviceID: watchID, at: t0.addingTimeInterval(5)))
        guard case .awayPending(_, let lockAt) = allReqMachine.state else {
            Issue.record("Expected awayPending when required Watch leaves under allRequired")
            return
        }
        _ = allReqMachine.handle(.tick(at: lockAt))
        #expect(allReqMachine.state == .awayLocked)

        // Primary iPhone alone cannot unlock while required Watch is still away.
        let blockedUnlock = feedSamples(
            into: &allReqMachine,
            deviceID: iPhoneID,
            rssi: -55,
            count: 3,
            startAt: lockAt.addingTimeInterval(2)
        )
        #expect(!blockedUnlock.contains(.unlockScreen))

        // Watch returns into present range -> allRequired satisfied -> unlocks.
        let allowedUnlock = feedSamples(
            into: &allReqMachine,
            deviceID: watchID,
            rssi: -60,
            count: 2,
            startAt: lockAt.addingTimeInterval(6)
        )
        #expect(allowedUnlock.contains(.unlockScreen))

        // 3) primaryOnly: ignores passive Watch even if Watch stays near when primary disconnects.
        var primaryMachine = ProximityStateMachine(
            config: makeSingleDeviceConfig(
                unlockMode: .lockOnly,
                policy: .primaryOnly,
                includeWatch: true,
                watchRequired: false
            )
        )
        _ = feedSamples(into: &primaryMachine, deviceID: iPhoneID, rssi: -58, count: 2, startAt: t0)
        _ = feedSamples(into: &primaryMachine, deviceID: watchID, rssi: -55, count: 2, startAt: t0)
        _ = primaryMachine.handle(.deviceDisconnected(deviceID: iPhoneID, at: t0.addingTimeInterval(5)))
        guard case .awayPending = primaryMachine.state else {
            Issue.record("Expected awayPending when primary iPhone leaves under primaryOnly")
            return
        }
    }

    @Test("Signal loss timeout triggers awayPending after signalLostTimeoutSeconds")
    func signalLostTimeoutTriggersDeparture() {
        var machine = ProximityStateMachine(config: makeSingleDeviceConfig())
        _ = machine.handle(.rssiSample(deviceID: iPhoneID, rssi: -60, at: t0))
        _ = machine.handle(.tick(at: t0.addingTimeInterval(7.9)))
        #expect(machine.state == .present)

        _ = machine.handle(.tick(at: t0.addingTimeInterval(8.0)))
        guard case .awayPending = machine.state else {
            Issue.record("Expected awayPending at 8.0s signal timeout")
            return
        }
    }

    @Test("Sentinel 127 RSSI samples do not extend signalLostTimeoutSeconds")
    func sentinel127DoesNotRefreshSignalTimeout() {
        var machine = ProximityStateMachine(config: makeSingleDeviceConfig())
        _ = machine.handle(.rssiSample(deviceID: iPhoneID, rssi: -60, at: t0))
        _ = machine.handle(.rssiSample(deviceID: iPhoneID, rssi: 127, at: t0.addingTimeInterval(2)))
        _ = machine.handle(.rssiSample(deviceID: iPhoneID, rssi: 127, at: t0.addingTimeInterval(4)))
        _ = machine.handle(.rssiSample(deviceID: iPhoneID, rssi: 127, at: t0.addingTimeInterval(6)))
        _ = machine.handle(.tick(at: t0.addingTimeInterval(8.0)))
        guard case .awayPending = machine.state else {
            Issue.record("Expected awayPending at 8.0s despite sentinel 127 samples")
            return
        }
    }

    @Test("User input, active media calls, trusted Wi-Fi, HUD cancel, and timed pause protect against lock")
    func antiDisturbanceGuardsAndPause() {
        var config = makeSingleDeviceConfig()
        config.trustedWiFiSSIDs = ["Home-5G"]
        var machine = ProximityStateMachine(config: config)
        _ = feedSamples(into: &machine, deviceID: iPhoneID, rssi: -58, count: 2, startAt: t0)

        // Trusted Wi-Fi pauses lock monitoring until leaving Wi-Fi.
        let wifiEffects = machine.handle(.wifiChanged(ssid: "Home-5G", at: t0.addingTimeInterval(2)))
        #expect(machine.state == .trustedNetwork(ssid: "Home-5G"))
        #expect(wifiEffects.contains(.syncMacStatus(event: .trustedNetworkEntered)))
        _ = machine.handle(.deviceDisconnected(deviceID: iPhoneID, at: t0.addingTimeInterval(3)))
        #expect(machine.state == .trustedNetwork(ssid: "Home-5G"))

        _ = machine.handle(.wifiChanged(ssid: "Office-WiFi", at: t0.addingTimeInterval(4)))
        guard case .awayPending = machine.state else {
            Issue.record("Expected awayPending after leaving trusted Wi-Fi while disconnected")
            return
        }

        // User input activity cancels awayPending and holds off for cooldown (5s).
        let inputCancel = machine.handle(
            .userInputActivity(secondsSinceLastInput: 0.2, at: t0.addingTimeInterval(5))
        )
        #expect(machine.state == .present)
        #expect(inputCancel.contains(.hideCountdownHUD))
        _ = machine.handle(.tick(at: t0.addingTimeInterval(8)))
        #expect(machine.state == .present)

        // Once cooldown expires, awayPending engages again; media call cancels it.
        _ = machine.handle(.tick(at: t0.addingTimeInterval(10.5)))
        guard case .awayPending = machine.state else {
            Issue.record("Expected awayPending after input cooldown elapsed")
            return
        }
        let callCancel = machine.handle(
            .mediaCallActivityChanged(isActive: true, at: t0.addingTimeInterval(11))
        )
        #expect(machine.state == .present)
        #expect(callCancel.contains(.hideCountdownHUD))

        // Call ends -> awayPending resumes; HUD "Cancel This Lock" suppresses until device returns.
        _ = machine.handle(.mediaCallActivityChanged(isActive: false, at: t0.addingTimeInterval(12)))
        guard case .awayPending = machine.state else {
            Issue.record("Expected awayPending after media call ended")
            return
        }
        let hudCancel = machine.handle(.cancelPendingLock(at: t0.addingTimeInterval(13)))
        #expect(machine.state == .present)
        #expect(hudCancel.contains(.hideCountdownHUD))
        _ = machine.handle(.tick(at: t0.addingTimeInterval(30)))
        #expect(machine.state == .present)

        // Device returns then disconnects -> timed pause holds for 30s and auto-resumes.
        _ = feedSamples(into: &machine, deviceID: iPhoneID, rssi: -58, count: 2, startAt: t0.addingTimeInterval(31))
        _ = machine.handle(.pause(durationSeconds: 30, at: t0.addingTimeInterval(35)))
        #expect(machine.state == .paused(until: t0.addingTimeInterval(65)))

        _ = machine.handle(.deviceDisconnected(deviceID: iPhoneID, at: t0.addingTimeInterval(40)))
        #expect(machine.state == .paused(until: t0.addingTimeInterval(65)))

        let resumeEffects = machine.handle(.tick(at: t0.addingTimeInterval(65)))
        #expect(resumeEffects.contains(.syncMacStatus(event: .resumed)))
        guard case .awayPending = machine.state else {
            Issue.record("Expected awayPending once timed pause expired while device disconnected")
            return
        }
    }

    @Test("Sleep and wake grace period prevents instant false lock on lid open")
    func sleepAndWakeGracePeriod() {
        var machine = ProximityStateMachine(config: makeSingleDeviceConfig())
        _ = feedSamples(into: &machine, deviceID: iPhoneID, rssi: -58, count: 2, startAt: t0)

        _ = machine.handle(.systemWillSleep(at: t0.addingTimeInterval(5)))
        _ = machine.handle(.deviceDisconnected(deviceID: iPhoneID, at: t0.addingTimeInterval(10)))
        let wakeAt = t0.addingTimeInterval(300)
        _ = machine.handle(.systemDidWake(at: wakeAt))

        // Inside 4s wake grace window, disconnected device does not trigger awayPending.
        _ = machine.handle(.tick(at: wakeAt.addingTimeInterval(3.5)))
        #expect(machine.state == .present)

        // Reconnect inside grace window keeps Mac unlocked.
        _ = machine.handle(.rssiSample(deviceID: iPhoneID, rssi: -58, at: wakeAt.addingTimeInterval(3.8)))
        _ = machine.handle(.tick(at: wakeAt.addingTimeInterval(4.5)))
        #expect(machine.state == .present)
    }

    @Test("Remote lock and unlock commands override lockOnly mode and enforce anti-bounce")
    func remoteCommandsPriority() {
        var machine = ProximityStateMachine(config: makeSingleDeviceConfig(unlockMode: .lockOnly))
        _ = feedSamples(into: &machine, deviceID: iPhoneID, rssi: -56, count: 2, startAt: t0)

        // Remote lock while iPhone is on desk -> locks and enters manualLockedWaitDeparture.
        let lockEffects = machine.handle(.remoteCommand(.lock(), at: t0.addingTimeInterval(5)))
        #expect(lockEffects.contains(.lockScreen(pauseMedia: false, muteAudio: false, notifyIPhone: true)))
        #expect(machine.state == .manualLockedWaitDeparture)

        // Remote unlock succeeds even in lockOnly mode.
        let unlockEffects = machine.handle(.remoteCommand(.unlock(), at: t0.addingTimeInterval(8)))
        #expect(unlockEffects.contains(.unlockScreen))
        _ = machine.handle(.systemScreenUnlocked(at: t0.addingTimeInterval(9)))
        #expect(machine.state == .present)
    }

    @Test("Auto-unlock failure circuit breaker stops retries after 5s and downgrades to lockOnly after 2 failures")
    func unlockFailureCircuitBreaker() {
        var machine = ProximityStateMachine(
            config: makeSingleDeviceConfig(unlockMode: .autoUnlock),
            initialScreenLocked: true
        )

        // Attempt 1: device enters unlock zone -> emits unlockScreen.
        let attempt1 = feedSamples(into: &machine, deviceID: iPhoneID, rssi: -55, count: 2, startAt: t0)
        #expect(attempt1.contains(.unlockScreen))

        // No systemScreenUnlocked after 5s -> failure #1, suppressed for this approach.
        let fail1Tick = machine.handle(.tick(at: t0.addingTimeInterval(6.2)))
        #expect(machine.consecutiveUnlockFailures == 1)
        #expect(machine.config.unlockMode == .autoUnlock)
        #expect(!fail1Tick.contains(.notifyUnlockPasswordLikelyChanged(consecutiveFailures: 1)))

        // Continuing to stay close must not spam unlockScreen.
        let spamEffects = feedSamples(
            into: &machine,
            deviceID: iPhoneID,
            rssi: -54,
            count: 4,
            startAt: t0.addingTimeInterval(6.5)
        )
        #expect(!spamEffects.contains(.unlockScreen))

        // User leaves and comes back -> Attempt 2.
        _ = machine.handle(.deviceDisconnected(deviceID: iPhoneID, at: t0.addingTimeInterval(12)))
        let attempt2 = feedSamples(
            into: &machine,
            deviceID: iPhoneID,
            rssi: -55,
            count: 2,
            startAt: t0.addingTimeInterval(15)
        )
        #expect(attempt2.contains(.unlockScreen))

        // Failure #2 after 5s -> downgrades to lockOnly and notifies user.
        let fail2Tick = machine.handle(.tick(at: t0.addingTimeInterval(21.2)))
        #expect(machine.consecutiveUnlockFailures == 2)
        #expect(machine.config.unlockMode == .lockOnly)
        #expect(fail2Tick.contains(.notifyUnlockPasswordLikelyChanged(consecutiveFailures: 2)))
    }

    @Test("Sleep suppresses auto-unlock and clears pending deadline without circuit-breaker penalty")
    func sleepSuppressesAutoUnlockAndClearsPendingDeadline() {
        var machine = ProximityStateMachine(
            config: makeSingleDeviceConfig(unlockMode: .autoUnlock),
            initialScreenLocked: true
        )

        _ = machine.handle(.systemWillSleep(at: t0))
        let sleepEffects = feedSamples(into: &machine, deviceID: iPhoneID, rssi: -55, count: 3, startAt: t0.addingTimeInterval(1))
        #expect(!sleepEffects.contains(.unlockScreen))

        let wakeAt = t0.addingTimeInterval(10)
        _ = machine.handle(.systemDidWake(at: wakeAt))
        let wakeEffects = feedSamples(into: &machine, deviceID: iPhoneID, rssi: -55, count: 2, startAt: wakeAt.addingTimeInterval(1))
        #expect(wakeEffects.contains(.unlockScreen))

        // Entering sleep cancels the pending unlock deadline before verification expires.
        _ = machine.handle(.systemWillSleep(at: wakeAt.addingTimeInterval(2)))
        let afterDeadlineTick = machine.handle(.tick(at: wakeAt.addingTimeInterval(12)))
        #expect(machine.consecutiveUnlockFailures == 0)
        #expect(machine.config.unlockMode == .autoUnlock)
        #expect(!afterDeadlineTick.contains(.notifyUnlockPasswordLikelyChanged(consecutiveFailures: 1)))

        let secondWake = wakeAt.addingTimeInterval(20)
        _ = machine.handle(.systemDidWake(at: secondWake))
        let secondWakeEffects = feedSamples(into: &machine, deviceID: iPhoneID, rssi: -55, count: 2, startAt: secondWake.addingTimeInterval(1))
        #expect(secondWakeEffects.contains(.unlockScreen))
    }

    @Test("Aborting pending unlock skips circuit-breaker penalty until display wakes")
    func abortPendingUnlockAndDisplayWakeRecovery() {
        var machine = ProximityStateMachine(
            config: makeSingleDeviceConfig(unlockMode: .autoUnlock),
            initialScreenLocked: true
        )

        let firstAttempt = feedSamples(into: &machine, deviceID: iPhoneID, rssi: -55, count: 2, startAt: t0)
        #expect(firstAttempt.contains(.unlockScreen))

        _ = machine.handle(.abortPendingUnlockAttempt(suppressCurrentApproach: true))
        let pastDeadlineTick = machine.handle(.tick(at: t0.addingTimeInterval(8)))
        #expect(machine.consecutiveUnlockFailures == 0)
        #expect(machine.config.unlockMode == .autoUnlock)
        #expect(!pastDeadlineTick.contains(.notifyUnlockPasswordLikelyChanged(consecutiveFailures: 1)))

        let suppressedEffects = feedSamples(
            into: &machine,
            deviceID: iPhoneID,
            rssi: -54,
            count: 3,
            startAt: t0.addingTimeInterval(9)
        )
        #expect(!suppressedEffects.contains(.unlockScreen))

        _ = machine.handle(.displayDidWake)
        let recoveryEffects = feedSamples(
            into: &machine,
            deviceID: iPhoneID,
            rssi: -55,
            count: 2,
            startAt: t0.addingTimeInterval(13)
        )
        #expect(recoveryEffects.contains(.unlockScreen))
    }
}
