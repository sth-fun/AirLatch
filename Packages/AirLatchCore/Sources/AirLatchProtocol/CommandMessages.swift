import Foundation

/// User-selectable unlock behavior when returning to the Mac.
public enum UnlockMode: String, Codable, CaseIterable, Equatable, Sendable {
    case lockOnly
    case autoUnlock
    case confirmOnIPhone
}

/// Coarse proximity band derived from smoothed RSSI relative to the configured hysteresis thresholds.
public enum ProximityZone: String, Codable, CaseIterable, Equatable, Sendable {
    case immediate
    case near
    case far
    case unknown

    public static func classify(
        rssi: Double?,
        lockThreshold: Double,
        unlockThreshold: Double
    ) -> ProximityZone {
        guard let rssi, rssi.isFinite else {
            return .unknown
        }
        if rssi >= unlockThreshold {
            return .immediate
        }
        if rssi > lockThreshold {
            return .near
        }
        return .far
    }
}

/// Encrypted control channel command types exchanged over `Encrypted Command`.
public enum AirLatchCommandKind: String, Codable, CaseIterable, Equatable, Sendable {
    case lock
    case unlock
    case pause
    case resume
    case unlockRequest
    case approveUnlock
    case denyUnlock
}

/// Control command payload transferred over the ChaChaPoly-encrypted GATT channel.
public struct AirLatchCommand: Codable, Equatable, Sendable {
    public let id: UUID
    public let kind: AirLatchCommandKind
    public let sentAt: Date
    public let challengeID: UUID?
    public let macName: String?
    public let expiresAt: Date?
    public let pauseDurationSeconds: TimeInterval?

    public init(
        id: UUID = UUID(),
        kind: AirLatchCommandKind,
        sentAt: Date = Date(),
        challengeID: UUID? = nil,
        macName: String? = nil,
        expiresAt: Date? = nil,
        pauseDurationSeconds: TimeInterval? = nil
    ) {
        self.id = id
        self.kind = kind
        self.sentAt = sentAt
        self.challengeID = challengeID
        self.macName = macName
        self.expiresAt = expiresAt
        self.pauseDurationSeconds = pauseDurationSeconds
    }

    public static func lock(id: UUID = UUID(), sentAt: Date = Date()) -> AirLatchCommand {
        AirLatchCommand(id: id, kind: .lock, sentAt: sentAt)
    }

    public static func unlock(id: UUID = UUID(), sentAt: Date = Date()) -> AirLatchCommand {
        AirLatchCommand(id: id, kind: .unlock, sentAt: sentAt)
    }

    public static func pause(
        durationSeconds: TimeInterval? = nil,
        id: UUID = UUID(),
        sentAt: Date = Date()
    ) -> AirLatchCommand {
        AirLatchCommand(
            id: id,
            kind: .pause,
            sentAt: sentAt,
            pauseDurationSeconds: durationSeconds
        )
    }

    public static func resume(id: UUID = UUID(), sentAt: Date = Date()) -> AirLatchCommand {
        AirLatchCommand(id: id, kind: .resume, sentAt: sentAt)
    }

    public static func unlockRequest(
        challengeID: UUID = UUID(),
        macName: String,
        expiresAt: Date,
        id: UUID = UUID(),
        sentAt: Date = Date()
    ) -> AirLatchCommand {
        AirLatchCommand(
            id: id,
            kind: .unlockRequest,
            sentAt: sentAt,
            challengeID: challengeID,
            macName: macName,
            expiresAt: expiresAt
        )
    }

    public static func approveUnlock(
        challengeID: UUID,
        id: UUID = UUID(),
        sentAt: Date = Date()
    ) -> AirLatchCommand {
        AirLatchCommand(
            id: id,
            kind: .approveUnlock,
            sentAt: sentAt,
            challengeID: challengeID
        )
    }

    public static func denyUnlock(
        challengeID: UUID,
        id: UUID = UUID(),
        sentAt: Date = Date()
    ) -> AirLatchCommand {
        AirLatchCommand(
            id: id,
            kind: .denyUnlock,
            sentAt: sentAt,
            challengeID: challengeID
        )
    }
}

/// Lock status reported by Mac to iOS Companion.
public enum MacLockStatus: String, Codable, Equatable, Sendable {
    case unlocked
    case locked
}

/// Notable state transition tags pushed alongside `MacStatusPayload`.
public enum MacStatusEvent: String, Codable, Equatable, Sendable {
    case none
    case autoLocked
    case manualLocked
    case unlocked
    case paused
    case resumed
    case trustedNetworkEntered
    case trustedNetworkExited
}

/// Encrypted telemetry and status snapshot pushed from Mac to iOS over `Mac Status`.
public struct MacStatusPayload: Codable, Equatable, Sendable {
    public let macDeviceID: UUID
    public let macName: String
    public let lockStatus: MacLockStatus
    public let unlockMode: UnlockMode
    public let smoothedRSSI: Double?
    public let estimatedDistanceMeters: Double?
    public let zone: ProximityZone
    public let isPaused: Bool
    public let pausedUntil: Date?
    public let pendingChallengeID: UUID?
    public let event: MacStatusEvent
    public let timestamp: Date

    public init(
        macDeviceID: UUID,
        macName: String,
        lockStatus: MacLockStatus,
        unlockMode: UnlockMode,
        smoothedRSSI: Double?,
        estimatedDistanceMeters: Double? = nil,
        zone: ProximityZone,
        isPaused: Bool,
        pausedUntil: Date? = nil,
        pendingChallengeID: UUID? = nil,
        event: MacStatusEvent = .none,
        timestamp: Date = Date()
    ) {
        self.macDeviceID = macDeviceID
        self.macName = macName
        self.lockStatus = lockStatus
        self.unlockMode = unlockMode
        self.smoothedRSSI = smoothedRSSI
        self.estimatedDistanceMeters = estimatedDistanceMeters
        self.zone = zone
        self.isPaused = isPaused
        self.pausedUntil = pausedUntil
        self.pendingChallengeID = pendingChallengeID
        self.event = event
        self.timestamp = timestamp
    }
}
