import Foundation

/// Errors thrown while constructing, validating, or parsing an out-of-band pairing payload.
public enum PairingPayloadError: Error, Equatable, Sendable {
    case emptyMacName
    case invalidSharedSecret
    case invalidServiceUUID(String)
    case unsupportedProtocolVersion(UInt8)
    case invalidURL
    case invalidURLScheme(String?)
    case invalidURLHost(String?)
    case missingVersionParameter
    case missingDataParameter
    case invalidBase64URLData
    case malformedPayload
}

/// Out-of-band pairing payload exchanged from Mac to iPhone via QR code or pairing link.
public struct PairingPayload: Codable, Equatable, Sendable {
    public let macDeviceID: UUID
    public let macName: String
    public let sharedSecretBase64: String
    public let serviceUUID: String
    public let protocolVersion: UInt8

    public init(
        macDeviceID: UUID,
        macName: String,
        sharedSecretBase64: String,
        serviceUUID: String = BLEConstants.primaryServiceUUIDString,
        protocolVersion: UInt8 = BLEConstants.protocolVersion
    ) throws {
        let trimmedName = macName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw PairingPayloadError.emptyMacName
        }
        guard let parsedServiceUUID = UUID(uuidString: serviceUUID) else {
            throw PairingPayloadError.invalidServiceUUID(serviceUUID)
        }
        guard protocolVersion == BLEConstants.protocolVersion else {
            throw PairingPayloadError.unsupportedProtocolVersion(protocolVersion)
        }
        guard let secretData = Data(base64Encoded: sharedSecretBase64),
              secretData.count == CryptoEngine.sharedSecretByteCount
        else {
            throw PairingPayloadError.invalidSharedSecret
        }

        self.macDeviceID = macDeviceID
        self.macName = trimmedName
        self.sharedSecretBase64 = secretData.base64EncodedString()
        self.serviceUUID = parsedServiceUUID.uuidString
        self.protocolVersion = protocolVersion
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let macDeviceID = try container.decode(UUID.self, forKey: .macDeviceID)
        let macName = try container.decode(String.self, forKey: .macName)
        let sharedSecretBase64 = try container.decode(String.self, forKey: .sharedSecretBase64)
        let serviceUUID = try container.decode(String.self, forKey: .serviceUUID)
        let protocolVersion = try container.decode(UInt8.self, forKey: .protocolVersion)
        try self.init(
            macDeviceID: macDeviceID,
            macName: macName,
            sharedSecretBase64: sharedSecretBase64,
            serviceUUID: serviceUUID,
            protocolVersion: protocolVersion
        )
    }

    /// Creates a fresh pairing payload with a newly generated 256-bit symmetric key.
    public static func generate(
        macDeviceID: UUID = UUID(),
        macName: String
    ) throws -> PairingPayload {
        let secret = CryptoEngine.generateSharedSecret()
        return try PairingPayload(
            macDeviceID: macDeviceID,
            macName: macName,
            sharedSecretBase64: secret.base64EncodedString(),
            serviceUUID: BLEConstants.primaryServiceUUIDString,
            protocolVersion: BLEConstants.protocolVersion
        )
    }

    /// Decodes and validates the 256-bit shared secret.
    public func decodedSharedSecret() throws -> Data {
        guard let data = Data(base64Encoded: sharedSecretBase64),
              data.count == CryptoEngine.sharedSecretByteCount
        else {
            throw PairingPayloadError.invalidSharedSecret
        }
        return data
    }

    /// Encodes the payload into `airlatch://pair?v=1&data=<base64url-encoded JSON>`.
    public func toPairingURL() throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let jsonData = try encoder.encode(self)
        let encoded = Self.encodeBase64URL(jsonData)

        var components = URLComponents()
        components.scheme = BLEConstants.pairingURLScheme
        components.host = BLEConstants.pairingURLHost
        components.queryItems = [
            URLQueryItem(name: "v", value: String(protocolVersion)),
            URLQueryItem(name: "data", value: encoded)
        ]

        guard let url = components.url else {
            throw PairingPayloadError.invalidURL
        }
        return url
    }

    /// Parses and validates an `airlatch://pair?...` URL string, trimming surrounding whitespace.
    public static func from(pairingURLString: String) throws -> PairingPayload {
        let trimmed = pairingURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
            throw PairingPayloadError.invalidURL
        }
        return try from(pairingURL: url)
    }

    /// Parses and validates an `airlatch://pair?...` URL.
    public static func from(pairingURL: URL) throws -> PairingPayload {
        guard let components = URLComponents(url: pairingURL, resolvingAgainstBaseURL: false) else {
            throw PairingPayloadError.invalidURL
        }
        guard components.scheme?.lowercased() == BLEConstants.pairingURLScheme else {
            throw PairingPayloadError.invalidURLScheme(components.scheme)
        }
        guard components.host?.lowercased() == BLEConstants.pairingURLHost else {
            throw PairingPayloadError.invalidURLHost(components.host)
        }

        let queryItems = components.queryItems ?? []
        guard let versionString = queryItems.first(where: { $0.name == "v" })?.value,
              !versionString.isEmpty
        else {
            throw PairingPayloadError.missingVersionParameter
        }
        guard let version = UInt8(versionString) else {
            throw PairingPayloadError.unsupportedProtocolVersion(0)
        }
        guard version == BLEConstants.protocolVersion else {
            throw PairingPayloadError.unsupportedProtocolVersion(version)
        }

        guard let rawData = queryItems.first(where: { $0.name == "data" })?.value,
              !rawData.isEmpty
        else {
            throw PairingPayloadError.missingDataParameter
        }

        guard let jsonData = decodeBase64URL(rawData) else {
            throw PairingPayloadError.invalidBase64URLData
        }

        do {
            return try JSONDecoder().decode(PairingPayload.self, from: jsonData)
        } catch let error as PairingPayloadError {
            throw error
        } catch {
            throw PairingPayloadError.malformedPayload
        }
    }

    private static func encodeBase64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func decodeBase64URL(_ string: String) -> Data? {
        guard !string.isEmpty else { return nil }
        // Reject unescaped standard Base64 or malformed padding characters in URL-safe input.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard string.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return nil
        }

        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 {
            return nil
        }
        if remainder > 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: base64)
    }
}
