import AirLatchProtocol
import AirLatchProximity
import Foundation
import Testing

@Suite("End-to-End Protocol & StateMachine Integration Tests")
struct ProtocolIntegrationTests {
    private let macID = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
    private let iPhonePeripheralID = UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!
    private let t0 = Date(timeIntervalSince1970: 1_780_020_000)

    @Test("Full pairing, HMAC challenge auth, auto-lock, and Mode 3 encrypted approve flow")
    func endToEndPairingAuthAndMode3Unlock() throws {
        // 1. Mac creates out-of-band pairing payload and QR URL; iPhone parses and extracts key.
        let macPayload = try PairingPayload.generate(macDeviceID: macID, macName: "MacBook Pro")
        let pairingURL = try macPayload.toPairingURL()
        let iPhonePayload = try PairingPayload.from(pairingURLString: " \(pairingURL.absoluteString)\n ")
        let macSecret = try macPayload.decodedSharedSecret()
        let iPhoneSecret = try iPhonePayload.decodedSharedSecret()
        #expect(macSecret == iPhoneSecret)

        // 2. Mac issues 24-byte AuthChallenge over BLE; iPhone signs; Mac verifies within window.
        let challenge = try CryptoEngine.makeAuthChallenge(now: t0)
        let challengeWire = challenge.encodedBinary()
        let decodedChallenge = try AuthChallenge.decodeBinary(challengeWire)
        let iPhoneResponse = try CryptoEngine.sign(challenge: decodedChallenge, sharedSecret: iPhoneSecret)
        try CryptoEngine.verify(
            response: iPhoneResponse,
            for: challenge,
            sharedSecret: macSecret,
            now: t0.addingTimeInterval(2)
        )

        // 3. Mac enters confirmOnIPhone monitoring and tracks authenticated iPhone.
        let config = ProximityConfig(
            isEnabled: true,
            unlockMode: .confirmOnIPhone,
            multiDevicePolicy: .primaryOnly,
            trackedDevices: [
                TrackedDeviceConfig(
                    id: iPhonePeripheralID,
                    name: "iPhone",
                    role: .primaryIPhone,
                    isRequired: true,
                    isEnabled: true
                )
            ],
            filterPreset: .responsive,
            gracePeriodSeconds: 6,
            unlockDebounceSamples: 2
        )
        var macMachine = ProximityStateMachine(config: config)

        // Present near Mac.
        _ = macMachine.handle(.rssiSample(deviceID: iPhonePeripheralID, rssi: -58, at: t0.addingTimeInterval(3)))
        _ = macMachine.handle(.rssiSample(deviceID: iPhonePeripheralID, rssi: -59, at: t0.addingTimeInterval(4)))
        #expect(macMachine.state == .present)

        // User walks away -> disconnect triggers awayPending -> tick at lockAt locks Mac.
        _ = macMachine.handle(.deviceDisconnected(deviceID: iPhonePeripheralID, at: t0.addingTimeInterval(10)))
        guard case .awayPending(_, let lockAt) = macMachine.state else {
            Issue.record("Expected awayPending after iPhone disconnect")
            return
        }
        let lockEffects = macMachine.handle(.tick(at: lockAt))
        #expect(macMachine.state == .awayLocked)
        #expect(lockEffects.contains(.syncMacStatus(event: .autoLocked)))

        // Mac pushes encrypted MacStatusPayload to iOS and iPhone decrypts it.
        let statusPayload = macMachine.makeStatusPayload(
            macDeviceID: macPayload.macDeviceID,
            macName: macPayload.macName,
            event: .autoLocked,
            at: lockAt
        )
        let encryptedStatus = try CryptoEngine.encryptCodable(statusPayload, using: macSecret)
        let iPhoneReceivedStatus = try CryptoEngine.decryptCodable(
            MacStatusPayload.self,
            from: encryptedStatus,
            using: iPhoneSecret
        )
        #expect(iPhoneReceivedStatus.lockStatus == .locked)
        #expect(iPhoneReceivedStatus.event == .autoLocked)

        // 4. User returns -> iPhone reconnects and stabilizes in unlock zone -> Mode 3 unlockRequest.
        let returnAt = lockAt.addingTimeInterval(20)
        _ = macMachine.handle(.rssiSample(deviceID: iPhonePeripheralID, rssi: -55, at: returnAt))
        let secondReturn = macMachine.handle(
            .rssiSample(deviceID: iPhonePeripheralID, rssi: -56, at: returnAt.addingTimeInterval(1))
        )

        guard case .awaitingIPhoneConfirm(let challengeID, _, let expiresAt) = macMachine.state else {
            Issue.record("Expected awaitingIPhoneConfirm on return")
            return
        }
        #expect(secondReturn.contains(.sendUnlockRequest(challengeID: challengeID, expiresAt: expiresAt)))

        // Mac encrypts unlockRequest -> iPhone decrypts -> iPhone sends encrypted approveUnlock.
        let requestCommand = AirLatchCommand.unlockRequest(
            challengeID: challengeID,
            macName: macPayload.macName,
            expiresAt: expiresAt,
            sentAt: returnAt.addingTimeInterval(1)
        )
        let encryptedRequest = try CryptoEngine.encryptCodable(requestCommand, using: macSecret)
        let iPhoneDecryptedRequest = try CryptoEngine.decryptCodable(
            AirLatchCommand.self,
            from: encryptedRequest,
            using: iPhoneSecret
        )
        #expect(iPhoneDecryptedRequest.challengeID == challengeID)

        let approveTime = returnAt.addingTimeInterval(3)
        let approveCommand = AirLatchCommand.approveUnlock(challengeID: challengeID, sentAt: approveTime)
        let encryptedApprove = try CryptoEngine.encryptCodable(approveCommand, using: iPhoneSecret)
        let macDecryptedApprove = try CryptoEngine.decryptCodable(
            AirLatchCommand.self,
            from: encryptedApprove,
            using: macSecret
        )

        let approveEffects = macMachine.handle(.remoteCommand(macDecryptedApprove, at: approveTime))
        #expect(approveEffects.contains(.unlockScreen))

        let unlockConfirmEffects = macMachine.handle(
            .systemScreenUnlocked(at: approveTime.addingTimeInterval(0.4))
        )
        #expect(macMachine.state == .present)
        #expect(unlockConfirmEffects.contains(.syncMacStatus(event: .unlocked)))
    }

    @Test("Mode 3 encrypted denyUnlock suppresses re-prompt and remote lock/unlock obey anti-bounce")
    func encryptedDenySuppressionAndRemoteLockUnlock() throws {
        let payload = try PairingPayload.generate(macDeviceID: macID, macName: "Studio")
        let secret = try payload.decodedSharedSecret()

        let config = ProximityConfig(
            isEnabled: true,
            unlockMode: .confirmOnIPhone,
            trackedDevices: [
                TrackedDeviceConfig(
                    id: iPhonePeripheralID,
                    name: "iPhone",
                    role: .primaryIPhone,
                    isRequired: true,
                    isEnabled: true
                )
            ],
            unlockDebounceSamples: 2
        )
        var macMachine = ProximityStateMachine(config: config, initialScreenLocked: true)

        _ = macMachine.handle(.rssiSample(deviceID: iPhonePeripheralID, rssi: -55, at: t0))
        _ = macMachine.handle(.rssiSample(deviceID: iPhonePeripheralID, rssi: -55, at: t0.addingTimeInterval(1)))
        guard case .awaitingIPhoneConfirm(let challengeID, _, _) = macMachine.state else {
            Issue.record("Expected awaitingIPhoneConfirm")
            return
        }

        // iPhone sends encrypted denyUnlock -> Mac suppresses repeat prompt while still near.
        let denyWire = try CryptoEngine.encryptCodable(
            AirLatchCommand.denyUnlock(challengeID: challengeID, sentAt: t0.addingTimeInterval(2)),
            using: secret
        )
        let macDeny = try CryptoEngine.decryptCodable(AirLatchCommand.self, from: denyWire, using: secret)
        _ = macMachine.handle(.remoteCommand(macDeny, at: t0.addingTimeInterval(2)))
        #expect(macMachine.state == .awayLocked)

        let repeatedApproach = macMachine.handle(
            .rssiSample(deviceID: iPhonePeripheralID, rssi: -54, at: t0.addingTimeInterval(3))
        )
        #expect(repeatedApproach.isEmpty)

        // Remote unlock overrides suppression & unlocks -> then remote lock with phone present enters anti-bounce.
        let unlockWire = try CryptoEngine.encryptCodable(
            AirLatchCommand.unlock(sentAt: t0.addingTimeInterval(4)),
            using: secret
        )
        let macUnlock = try CryptoEngine.decryptCodable(AirLatchCommand.self, from: unlockWire, using: secret)
        let unlockEffects = macMachine.handle(.remoteCommand(macUnlock, at: t0.addingTimeInterval(4)))
        #expect(unlockEffects.contains(.unlockScreen))
        _ = macMachine.handle(.systemScreenUnlocked(at: t0.addingTimeInterval(5)))
        #expect(macMachine.state == .present)

        let lockWire = try CryptoEngine.encryptCodable(
            AirLatchCommand.lock(sentAt: t0.addingTimeInterval(6)),
            using: secret
        )
        let macLock = try CryptoEngine.decryptCodable(AirLatchCommand.self, from: lockWire, using: secret)
        _ = macMachine.handle(.remoteCommand(macLock, at: t0.addingTimeInterval(6)))
        #expect(macMachine.state == .manualLockedWaitDeparture)
    }
}
