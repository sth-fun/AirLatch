import CryptoKit
import Foundation
import Security

/// Errors raised by AirLatch authentication and AEAD encryption primitives.
public enum CryptoEngineError: Error, Equatable, Sendable {
    case randomGenerationFailed(OSStatus)
    case invalidSharedSecretLength(expected: Int, actual: Int)
    case invalidChallengeLength(expected: Int, actual: Int)
    case invalidSignatureLength(expected: Int, actual: Int)
    case timestampOutOfWindow(skewSeconds: TimeInterval, maxAllowedSeconds: TimeInterval)
    case authenticationFailed
    case encryptionFailed
    case decryptionFailed
    case serializationFailed
}

/// Binary challenge written by Mac (`Auth Challenge` characteristic) and signed by iOS.
public struct AuthChallenge: Codable, Equatable, Sendable {
    public static let nonceByteCount = 16
    public static let binaryByteCount = 24

    public let nonce: Data
    public let timestamp: Int64

    public init(nonce: Data, timestamp: Int64) throws {
        guard nonce.count == Self.nonceByteCount else {
            throw CryptoEngineError.invalidChallengeLength(
                expected: Self.nonceByteCount,
                actual: nonce.count
            )
        }
        self.nonce = nonce
        self.timestamp = timestamp
    }

    /// Encodes the challenge as a fixed 24-byte wire frame (`16B nonce || 8B big-endian Int64`).
    public func encodedBinary() -> Data {
        var data = Data(capacity: Self.binaryByteCount)
        data.append(nonce)
        var bigEndianTimestamp = timestamp.bigEndian
        withUnsafeBytes(of: &bigEndianTimestamp) { buffer in
            data.append(contentsOf: buffer)
        }
        return data
    }

    /// Decodes a 24-byte wire frame back into an `AuthChallenge`.
    public static func decodeBinary(_ data: Data) throws -> AuthChallenge {
        guard data.count == Self.binaryByteCount else {
            throw CryptoEngineError.invalidChallengeLength(
                expected: Self.binaryByteCount,
                actual: data.count
            )
        }

        let splitIndex = data.index(data.startIndex, offsetBy: Self.nonceByteCount)
        let nonce = Data(data[..<splitIndex])

        var rawTimestamp: UInt64 = 0
        for byte in data[splitIndex...] {
            rawTimestamp = (rawTimestamp << 8) | UInt64(byte)
        }

        return try AuthChallenge(nonce: nonce, timestamp: Int64(bitPattern: rawTimestamp))
    }
}

/// 32-byte HMAC-SHA256 authentication tag returned by iOS over Notify.
public struct AuthResponse: Codable, Equatable, Sendable {
    public static let signatureByteCount = 32

    public let signature: Data

    public init(signature: Data) throws {
        guard signature.count == Self.signatureByteCount else {
            throw CryptoEngineError.invalidSignatureLength(
                expected: Self.signatureByteCount,
                actual: signature.count
            )
        }
        self.signature = signature
    }
}

/// Cryptographic primitives for BLE challenge-response authentication and AEAD command transport.
public enum CryptoEngine: Sendable {
    public static let sharedSecretByteCount = 32

    /// Generates a fresh 256-bit symmetric key for pairing.
    public static func generateSharedSecret() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    /// Creates a fresh 16-byte nonce challenge stamped at `now`.
    public static func makeAuthChallenge(now: Date = Date()) throws -> AuthChallenge {
        var bytes = [UInt8](repeating: 0, count: AuthChallenge.nonceByteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw CryptoEngineError.randomGenerationFailed(status)
        }
        return try AuthChallenge(nonce: Data(bytes), timestamp: Int64(now.timeIntervalSince1970))
    }

    /// Signs a challenge using `HMAC-SHA256(sharedSecret, nonce || timestamp)`.
    public static func sign(challenge: AuthChallenge, sharedSecret: Data) throws -> AuthResponse {
        let key = try symmetricKey(from: sharedSecret)
        let mac = HMAC<SHA256>.authenticationCode(for: challenge.encodedBinary(), using: key)
        return try AuthResponse(signature: Data(mac))
    }

    /// Verifies both clock-skew bounds (`<= maxClockSkewSeconds`) and the constant-time HMAC tag.
    public static func verify(
        response: AuthResponse,
        for challenge: AuthChallenge,
        sharedSecret: Data,
        now: Date = Date(),
        maxClockSkewSeconds: TimeInterval = BLEConstants.authTimestampToleranceSeconds
    ) throws {
        let key = try symmetricKey(from: sharedSecret)
        let skew = abs(now.timeIntervalSince1970 - TimeInterval(challenge.timestamp))
        guard skew <= maxClockSkewSeconds else {
            throw CryptoEngineError.timestampOutOfWindow(
                skewSeconds: skew,
                maxAllowedSeconds: maxClockSkewSeconds
            )
        }

        let isValid = HMAC<SHA256>.isValidAuthenticationCode(
            response.signature,
            authenticating: challenge.encodedBinary(),
            using: key
        )
        guard isValid else {
            throw CryptoEngineError.authenticationFailed
        }
    }

    /// Encrypts plaintext into a ChaCha20-Poly1305 combined frame (`nonce || ciphertext || tag`).
    public static func encrypt(
        _ plaintext: Data,
        using sharedSecret: Data,
        authenticating additionalData: Data? = nil
    ) throws -> Data {
        let key = try symmetricKey(from: sharedSecret)
        do {
            let box: ChaChaPoly.SealedBox
            if let additionalData {
                box = try ChaChaPoly.seal(plaintext, using: key, authenticating: additionalData)
            } else {
                box = try ChaChaPoly.seal(plaintext, using: key)
            }
            return box.combined
        } catch {
            throw CryptoEngineError.encryptionFailed
        }
    }

    /// Decrypts and authenticates a ChaCha20-Poly1305 combined frame.
    public static func decrypt(
        _ combinedData: Data,
        using sharedSecret: Data,
        authenticating additionalData: Data? = nil
    ) throws -> Data {
        let key = try symmetricKey(from: sharedSecret)
        do {
            let box = try ChaChaPoly.SealedBox(combined: combinedData)
            if let additionalData {
                return try ChaChaPoly.open(box, using: key, authenticating: additionalData)
            } else {
                return try ChaChaPoly.open(box, using: key)
            }
        } catch {
            throw CryptoEngineError.decryptionFailed
        }
    }

    /// Serializes a `Codable` message using compact epoch timestamps and encrypts it with ChaChaPoly.
    public static func encryptCodable<T: Encodable>(
        _ value: T,
        using sharedSecret: Data,
        authenticating additionalData: Data? = nil
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]

        let plaintext: Data
        do {
            plaintext = try encoder.encode(value)
        } catch {
            throw CryptoEngineError.serializationFailed
        }
        return try encrypt(plaintext, using: sharedSecret, authenticating: additionalData)
    }

    /// Decrypts a ChaChaPoly frame and decodes a `Codable` message.
    public static func decryptCodable<T: Decodable>(
        _ type: T.Type = T.self,
        from combinedData: Data,
        using sharedSecret: Data,
        authenticating additionalData: Data? = nil
    ) throws -> T {
        let plaintext = try decrypt(combinedData, using: sharedSecret, authenticating: additionalData)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        do {
            return try decoder.decode(type, from: plaintext)
        } catch {
            throw CryptoEngineError.serializationFailed
        }
    }

    private static func symmetricKey(from sharedSecret: Data) throws -> SymmetricKey {
        guard sharedSecret.count == sharedSecretByteCount else {
            throw CryptoEngineError.invalidSharedSecretLength(
                expected: sharedSecretByteCount,
                actual: sharedSecret.count
            )
        }
        return SymmetricKey(data: sharedSecret)
    }
}
