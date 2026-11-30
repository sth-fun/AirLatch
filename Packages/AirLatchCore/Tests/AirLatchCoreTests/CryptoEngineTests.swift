import AirLatchProtocol
import Foundation
import Testing

@Suite("AirLatchProtocol & CryptoEngine Tests")
struct CryptoEngineTests {
    @Test("BLE UUID constants are valid 128-bit UUIDs")
    func validBLEUUIDConstants() {
        #expect(BLEConstants.primaryServiceUUID.uuidString == BLEConstants.primaryServiceUUIDString)
        #expect(
            BLEConstants.authChallengeCharacteristicUUID.uuidString
                == BLEConstants.authChallengeCharacteristicUUIDString
        )
        #expect(
            BLEConstants.encryptedCommandCharacteristicUUID.uuidString
                == BLEConstants.encryptedCommandCharacteristicUUIDString
        )
        #expect(
            BLEConstants.macStatusCharacteristicUUID.uuidString
                == BLEConstants.macStatusCharacteristicUUIDString
        )
        #expect(BLEConstants.protocolVersion == 1)
    }

    @Test("Pairing payload URL round-trip and whitespace trimming")
    func pairingPayloadRoundTrip() throws {
        let macID = UUID()
        let payload = try PairingPayload.generate(macDeviceID: macID, macName: "MacBook Pro")
        let url = try payload.toPairingURL()

        #expect(url.scheme == "airlatch")
        #expect(url.host == "pair")

        let decodedFromURL = try PairingPayload.from(pairingURL: url)
        #expect(decodedFromURL == payload)
        #expect(try decodedFromURL.decodedSharedSecret().count == 32)

        let paddedString = "  \n\(url.absoluteString)\t\n "
        let decodedFromString = try PairingPayload.from(pairingURLString: paddedString)
        #expect(decodedFromString == payload)
    }

    @Test("Pairing payload rejects invalid schemes, versions, secrets, and names")
    func pairingPayloadValidationRejectsMalformedInput() throws {
        let valid = try PairingPayload.generate(macName: "Studio Mac")
        let validURL = try valid.toPairingURL()

        #expect(throws: PairingPayloadError.emptyMacName) {
            try PairingPayload(
                macDeviceID: UUID(),
                macName: "   ",
                sharedSecretBase64: valid.sharedSecretBase64
            )
        }
        #expect(throws: PairingPayloadError.invalidSharedSecret) {
            try PairingPayload(
                macDeviceID: UUID(),
                macName: "Mac",
                sharedSecretBase64: Data([1, 2, 3]).base64EncodedString()
            )
        }
        #expect(throws: PairingPayloadError.unsupportedProtocolVersion(2)) {
            try PairingPayload(
                macDeviceID: UUID(),
                macName: "Mac",
                sharedSecretBase64: valid.sharedSecretBase64,
                protocolVersion: 2
            )
        }
        #expect(throws: PairingPayloadError.invalidURLScheme("https")) {
            try PairingPayload.from(pairingURLString: "https://pair?v=1&data=abc")
        }
        #expect(throws: PairingPayloadError.invalidURLHost("wrong")) {
            try PairingPayload.from(pairingURLString: "airlatch://wrong?v=1&data=abc")
        }
        #expect(throws: PairingPayloadError.missingDataParameter) {
            try PairingPayload.from(pairingURLString: "airlatch://pair?v=1")
        }
        #expect(throws: PairingPayloadError.invalidBase64URLData) {
            try PairingPayload.from(pairingURLString: "airlatch://pair?v=1&data=not+valid+base64!")
        }

        let tamperedString = validURL.absoluteString.replacingOccurrences(of: "v=1", with: "v=9")
        #expect(throws: PairingPayloadError.unsupportedProtocolVersion(9)) {
            try PairingPayload.from(pairingURLString: tamperedString)
        }
    }

    @Test("AuthChallenge 24-byte binary round-trip")
    func authChallengeBinaryRoundTrip() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_123)
        let challenge = try CryptoEngine.makeAuthChallenge(now: now)
        let encoded = challenge.encodedBinary()
        #expect(encoded.count == AuthChallenge.binaryByteCount)

        let decoded = try AuthChallenge.decodeBinary(encoded)
        #expect(decoded == challenge)
    }

    @Test("HMAC-SHA256 challenge verification succeeds and rejects tampering or expired timestamps")
    func hmacChallengeVerification() throws {
        let secret = CryptoEngine.generateSharedSecret()
        let wrongSecret = CryptoEngine.generateSharedSecret()
        let now = Date(timeIntervalSince1970: 1_780_000_500)

        let challenge = try CryptoEngine.makeAuthChallenge(now: now)
        let response = try CryptoEngine.sign(challenge: challenge, sharedSecret: secret)

        // Valid within +/- 60s skew window.
        try CryptoEngine.verify(
            response: response,
            for: challenge,
            sharedSecret: secret,
            now: now.addingTimeInterval(59)
        )

        // Wrong secret fails constant-time MAC check.
        #expect(throws: CryptoEngineError.authenticationFailed) {
            try CryptoEngine.verify(
                response: response,
                for: challenge,
                sharedSecret: wrongSecret,
                now: now
            )
        }

        // Tampered signature byte fails verification.
        var tamperedBytes = response.signature
        tamperedBytes[0] ^= 0xFF
        let tamperedResponse = try AuthResponse(signature: tamperedBytes)
        #expect(throws: CryptoEngineError.authenticationFailed) {
            try CryptoEngine.verify(
                response: tamperedResponse,
                for: challenge,
                sharedSecret: secret,
                now: now
            )
        }

        // Timestamp outside 60s tolerance fails before accepting signature.
        #expect {
            try CryptoEngine.verify(
                response: response,
                for: challenge,
                sharedSecret: secret,
                now: now.addingTimeInterval(61)
            )
        } throws: { error in
            if case CryptoEngineError.timestampOutOfWindow = error { return true }
            return false
        }
    }

    @Test("ChaCha20-Poly1305 AEAD encrypts Codable commands and rejects tampering or wrong AAD")
    func chaChaPolyCodableRoundTripAndTamperDetection() throws {
        let secret = CryptoEngine.generateSharedSecret()
        let challengeID = UUID()
        let now = Date(timeIntervalSince1970: 1_780_001_000)
        let command = AirLatchCommand.unlockRequest(
            challengeID: challengeID,
            macName: "Work Mac",
            expiresAt: now.addingTimeInterval(30),
            sentAt: now
        )
        let aad = Data("channel:command".utf8)

        var sealed = try CryptoEngine.encryptCodable(command, using: secret, authenticating: aad)
        let decrypted = try CryptoEngine.decryptCodable(
            AirLatchCommand.self,
            from: sealed,
            using: secret,
            authenticating: aad
        )
        #expect(decrypted == command)

        // Wrong AAD must fail authentication.
        #expect(throws: CryptoEngineError.decryptionFailed) {
            _ = try CryptoEngine.decryptCodable(
                AirLatchCommand.self,
                from: sealed,
                using: secret,
                authenticating: Data("channel:other".utf8)
            )
        }

        // Ciphertext modification must fail Poly1305 tag verification.
        sealed[sealed.count - 1] ^= 0x01
        #expect(throws: CryptoEngineError.decryptionFailed) {
            _ = try CryptoEngine.decryptCodable(
                AirLatchCommand.self,
                from: sealed,
                using: secret,
                authenticating: aad
            )
        }
    }
}
