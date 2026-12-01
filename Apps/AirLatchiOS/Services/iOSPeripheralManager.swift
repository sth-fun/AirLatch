import AirLatchProtocol
import CoreBluetooth
import Foundation

/// Connection and advertising state of the iOS BLE peripheral beacon.
public enum PeripheralConnectionState: Equatable, Sendable {
    case bluetoothUnavailable(String)
    case unpaired
    case disabled
    case advertising
    case centralAuthenticated
}

private enum PeripheralWorkerEvent: Sendable {
    case bluetoothAuthorizationChanged(Bool)
    case stateChanged(PeripheralConnectionState)
    case centralAuthenticated(UUID)
    case centralDisconnected(UUID)
    case receivedCommand(AirLatchCommand, at: Date)
    case receivedMacStatus(MacStatusPayload, at: Date)
}

/// Queue-confined CoreBluetooth peripheral worker supporting State Restoration across background suspension.
private final class PeripheralBLEWorker: NSObject, @unchecked Sendable, CBPeripheralManagerDelegate {
    private let queue = DispatchQueue(label: "app.sthfun.airlatch.ios.ble", qos: .userInitiated)
    private let onEvent: @Sendable (PeripheralWorkerEvent) -> Void

    private var peripheralManager: CBPeripheralManager?
    private var sharedSecret: Data?
    private var isBeaconEnabled = true

    private var primaryService: CBMutableService?
    private var authChallengeCharacteristic: CBMutableCharacteristic?
    private var encryptedCommandCharacteristic: CBMutableCharacteristic?
    private var macStatusCharacteristic: CBMutableCharacteristic?
    private var hasRegisteredService = false

    private var authenticatedCentralIDs: Set<UUID> = []
    private var lastAcceptedStatusTimestamp: Date?
    private var pendingNotifications: [(data: Data, characteristicUUID: CBUUID)] = []

    private let primaryServiceCBUUID = CBUUID(nsuuid: BLEConstants.primaryServiceUUID)
    private let authChallengeCBUUID = CBUUID(nsuuid: BLEConstants.authChallengeCharacteristicUUID)
    private let encryptedCommandCBUUID = CBUUID(nsuuid: BLEConstants.encryptedCommandCharacteristicUUID)
    private let macStatusCBUUID = CBUUID(nsuuid: BLEConstants.macStatusCharacteristicUUID)

    init(onEvent: @escaping @Sendable (PeripheralWorkerEvent) -> Void) {
        self.onEvent = onEvent
        super.init()
    }

    func start() {
        queue.async { [self] in
            if peripheralManager == nil {
                peripheralManager = CBPeripheralManager(
                    delegate: self,
                    queue: queue,
                    options: [
                        CBPeripheralManagerOptionRestoreIdentifierKey: BLEConstants.peripheralRestoreIdentifier,
                        CBPeripheralManagerOptionShowPowerAlertKey: true
                    ]
                )
            }
            onEvent(.bluetoothAuthorizationChanged(CBPeripheralManager.authorization == .allowedAlways))
        }
    }

    func updateConfiguration(sharedSecret: Data?, isBeaconEnabled: Bool) {
        queue.async { [self] in
            let secretChanged = self.sharedSecret != sharedSecret
            self.sharedSecret = sharedSecret
            self.isBeaconEnabled = isBeaconEnabled

            if secretChanged || !isBeaconEnabled || sharedSecret == nil {
                authenticatedCentralIDs.removeAll()
                lastAcceptedStatusTimestamp = nil
                pendingNotifications.removeAll()
            }

            syncServiceAndAdvertising()
        }
    }

    func sendCommand(
        _ command: AirLatchCommand,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        queue.async { [self] in
            guard let peripheralManager,
                  peripheralManager.state == .poweredOn,
                  encryptedCommandCharacteristic != nil,
                  let sharedSecret,
                  !authenticatedCentralIDs.isEmpty,
                  let frame = try? CryptoEngine.encryptCodable(command, using: sharedSecret)
            else {
                completion(false)
                return
            }
            enqueueNotification(data: frame, characteristicUUID: encryptedCommandCBUUID)
            completion(true)
        }
    }

    // MARK: - Service Setup & Advertising

    private func syncServiceAndAdvertising() {
        guard let peripheralManager else { return }

        guard peripheralManager.state == .poweredOn else {
            onEvent(.stateChanged(.bluetoothUnavailable(Self.describeManagerState(peripheralManager.state))))
            return
        }

        if !hasRegisteredService {
            let service = buildPrimaryService()
            primaryService = service
            peripheralManager.add(service)
            return
        }

        guard sharedSecret != nil else {
            if peripheralManager.isAdvertising {
                peripheralManager.stopAdvertising()
            }
            onEvent(.stateChanged(.unpaired))
            return
        }

        guard isBeaconEnabled else {
            if peripheralManager.isAdvertising {
                peripheralManager.stopAdvertising()
            }
            onEvent(.stateChanged(.disabled))
            return
        }

        if !peripheralManager.isAdvertising {
            peripheralManager.startAdvertising([
                CBAdvertisementDataServiceUUIDsKey: [primaryServiceCBUUID],
                CBAdvertisementDataLocalNameKey: "AirLatch"
            ])
        }

        if authenticatedCentralIDs.isEmpty {
            onEvent(.stateChanged(.advertising))
        } else {
            onEvent(.stateChanged(.centralAuthenticated))
        }
    }

    private func buildPrimaryService() -> CBMutableService {
        let authChar = CBMutableCharacteristic(
            type: authChallengeCBUUID,
            properties: [.write, .notify],
            value: nil,
            permissions: [.writeable]
        )
        let cmdChar = CBMutableCharacteristic(
            type: encryptedCommandCBUUID,
            properties: [.write, .notify, .read],
            value: nil,
            permissions: [.writeable, .readable]
        )
        let statusChar = CBMutableCharacteristic(
            type: macStatusCBUUID,
            properties: [.writeWithoutResponse, .write],
            value: nil,
            permissions: [.writeable]
        )

        authChallengeCharacteristic = authChar
        encryptedCommandCharacteristic = cmdChar
        macStatusCharacteristic = statusChar

        let service = CBMutableService(type: primaryServiceCBUUID, primary: true)
        service.characteristics = [authChar, cmdChar, statusChar]
        return service
    }

    private func enqueueNotification(data: Data, characteristicUUID: CBUUID) {
        pendingNotifications.append((data: data, characteristicUUID: characteristicUUID))
        flushPendingNotifications()
    }

    private func flushPendingNotifications() {
        guard let peripheralManager, peripheralManager.state == .poweredOn else { return }

        while !pendingNotifications.isEmpty {
            let next = pendingNotifications[0]
            let characteristic: CBMutableCharacteristic?
            if next.characteristicUUID == authChallengeCBUUID {
                characteristic = authChallengeCharacteristic
            } else if next.characteristicUUID == encryptedCommandCBUUID {
                characteristic = encryptedCommandCharacteristic
            } else {
                characteristic = nil
            }

            guard let target = characteristic else {
                pendingNotifications.removeFirst()
                continue
            }

            let sent = peripheralManager.updateValue(next.data, for: target, onSubscribedCentrals: nil)
            if sent {
                pendingNotifications.removeFirst()
            } else {
                // CoreBluetooth transmit queue is full; peripheralManagerIsReady(toUpdateSubscribers:) will resume.
                break
            }
        }
    }

    private static func describeManagerState(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return String(localized: "Powered On")
        case .poweredOff: return String(localized: "Bluetooth Powered Off")
        case .unauthorized: return String(localized: "Bluetooth Permission Denied")
        case .unsupported: return String(localized: "Bluetooth LE Unsupported")
        case .resetting: return String(localized: "Bluetooth Resetting")
        case .unknown: return String(localized: "Initializing Bluetooth")
        @unknown default: return String(localized: "Bluetooth Unavailable")
        }
    }

    // MARK: - CBPeripheralManagerDelegate

    func peripheralManager(_ peripheral: CBPeripheralManager, willRestoreState dict: [String: Any]) {
        if let restoredServices = dict[CBPeripheralManagerRestoredStateServicesKey] as? [CBMutableService],
           let restoredPrimary = restoredServices.first(where: { $0.uuid == primaryServiceCBUUID }) {
            primaryService = restoredPrimary
            hasRegisteredService = true
            for case let char as CBMutableCharacteristic in restoredPrimary.characteristics ?? [] {
                if char.uuid == authChallengeCBUUID {
                    authChallengeCharacteristic = char
                } else if char.uuid == encryptedCommandCBUUID {
                    encryptedCommandCharacteristic = char
                } else if char.uuid == macStatusCBUUID {
                    macStatusCharacteristic = char
                }
            }
        }
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        onEvent(.bluetoothAuthorizationChanged(CBPeripheralManager.authorization == .allowedAlways))
        if peripheral.state != .poweredOn {
            authenticatedCentralIDs.removeAll()
            lastAcceptedStatusTimestamp = nil
            pendingNotifications.removeAll()
        }
        syncServiceAndAdvertising()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard error == nil else { return }
        hasRegisteredService = true
        syncServiceAndAdvertising()
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if error == nil && authenticatedCentralIDs.isEmpty {
            onEvent(.stateChanged(.advertising))
        }
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager,
        central: CBCentral,
        didUnsubscribeFrom characteristic: CBCharacteristic
    ) {
        if authenticatedCentralIDs.remove(central.identifier) != nil {
            onEvent(.centralDisconnected(central.identifier))
            if authenticatedCentralIDs.isEmpty {
                lastAcceptedStatusTimestamp = nil
                pendingNotifications.removeAll()
                syncServiceAndAdvertising()
            }
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        if request.characteristic.uuid == encryptedCommandCBUUID {
            request.value = Data()
            peripheral.respond(to: request, withResult: .success)
        } else {
            peripheral.respond(to: request, withResult: .readNotPermitted)
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        guard let sharedSecret, isBeaconEnabled else {
            peripheral.respond(to: first, withResult: .writeNotPermitted)
            return
        }

        guard let writes = Self.reassembleWrites(from: requests) else {
            peripheral.respond(to: first, withResult: .invalidAttributeValueLength)
            return
        }

        let now = Date()

        for write in writes {
            if write.characteristicUUID == authChallengeCBUUID {
                guard let challenge = try? AuthChallenge.decodeBinary(write.data) else {
                    peripheral.respond(to: first, withResult: .invalidAttributeValueLength)
                    return
                }
                let skew = abs(now.timeIntervalSince1970 - TimeInterval(challenge.timestamp))
                guard skew <= BLEConstants.authTimestampToleranceSeconds,
                      let response = try? CryptoEngine.sign(challenge: challenge, sharedSecret: sharedSecret)
                else {
                    peripheral.respond(to: first, withResult: .insufficientAuthentication)
                    return
                }

                authenticatedCentralIDs.insert(write.central.identifier)
                lastAcceptedStatusTimestamp = nil
                peripheral.respond(to: first, withResult: .success)
                enqueueNotification(data: response.signature, characteristicUUID: authChallengeCBUUID)
                onEvent(.centralAuthenticated(write.central.identifier))
                onEvent(.stateChanged(.centralAuthenticated))
                return
            }

            let isAuthenticated = authenticatedCentralIDs.contains(write.central.identifier)
            let isSubscribedToCommands = encryptedCommandCharacteristic?.subscribedCentrals?.contains(
                where: { $0.identifier == write.central.identifier }
            ) == true

            guard isAuthenticated || isSubscribedToCommands else {
                peripheral.respond(to: first, withResult: .insufficientAuthentication)
                return
            }

            if write.characteristicUUID == encryptedCommandCBUUID {
                guard let command = try? CryptoEngine.decryptCodable(
                    AirLatchCommand.self,
                    from: write.data,
                    using: sharedSecret
                ) else {
                    peripheral.respond(to: first, withResult: .unlikelyError)
                    return
                }

                if !isAuthenticated {
                    guard abs(now.timeIntervalSince(command.sentAt)) <= BLEConstants.authTimestampToleranceSeconds else {
                        peripheral.respond(to: first, withResult: .insufficientAuthentication)
                        return
                    }
                    authenticatedCentralIDs.insert(write.central.identifier)
                    onEvent(.centralAuthenticated(write.central.identifier))
                    onEvent(.stateChanged(.centralAuthenticated))
                }

                onEvent(.receivedCommand(command, at: now))
            } else if write.characteristicUUID == macStatusCBUUID {
                guard let payload = try? CryptoEngine.decryptCodable(
                    MacStatusPayload.self,
                    from: write.data,
                    using: sharedSecret
                ) else {
                    peripheral.respond(to: first, withResult: .unlikelyError)
                    return
                }

                if !isAuthenticated {
                    let isFresh = abs(now.timeIntervalSince(payload.timestamp)) <= BLEConstants.authTimestampToleranceSeconds
                    let isMonotonic = lastAcceptedStatusTimestamp.map { payload.timestamp > $0 } ?? true
                    guard isFresh && isMonotonic else {
                        peripheral.respond(to: first, withResult: .insufficientAuthentication)
                        return
                    }
                    authenticatedCentralIDs.insert(write.central.identifier)
                    onEvent(.centralAuthenticated(write.central.identifier))
                    onEvent(.stateChanged(.centralAuthenticated))
                }

                if lastAcceptedStatusTimestamp.map({ payload.timestamp > $0 }) ?? true {
                    lastAcceptedStatusTimestamp = payload.timestamp
                }
                onEvent(.receivedMacStatus(payload, at: now))
            }
        }

        peripheral.respond(to: first, withResult: .success)
    }

    private static func reassembleWrites(
        from requests: [CBATTRequest]
    ) -> [(central: CBCentral, characteristicUUID: CBUUID, data: Data)]? {
        struct ChunkGroup {
            let central: CBCentral
            let characteristicUUID: CBUUID
            var chunks: [(offset: Int, data: Data)]
        }

        var groups: [ChunkGroup] = []
        var indexByKey: [String: Int] = [:]

        for request in requests {
            guard let value = request.value, request.offset >= 0 else {
                return nil
            }
            let key = "\(request.central.identifier.uuidString):\(request.characteristic.uuid.uuidString)"
            if let idx = indexByKey[key] {
                groups[idx].chunks.append((offset: request.offset, data: value))
            } else {
                indexByKey[key] = groups.count
                groups.append(
                    ChunkGroup(
                        central: request.central,
                        characteristicUUID: request.characteristic.uuid,
                        chunks: [(offset: request.offset, data: value)]
                    )
                )
            }
        }

        var results: [(central: CBCentral, characteristicUUID: CBUUID, data: Data)] = []
        for group in groups {
            let sorted = group.chunks.sorted { $0.offset < $1.offset }
            guard let firstChunk = sorted.first, firstChunk.offset == 0 else {
                return nil
            }
            var merged = Data()
            for chunk in sorted {
                guard chunk.offset == merged.count, merged.count + chunk.data.count <= 8192 else {
                    return nil
                }
                merged.append(chunk.data)
            }
            results.append(
                (central: group.central, characteristicUUID: group.characteristicUUID, data: merged)
            )
        }
        return results
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        flushPendingNotifications()
    }
}

/// Main-actor facade wrapping background BLE peripheral advertising, State Restoration,
/// challenge signing, and encrypted command transport.
@MainActor
@Observable
public final class iOSPeripheralManager {
    public private(set) var connectionState: PeripheralConnectionState = .bluetoothUnavailable("Initializing Bluetooth")
    public private(set) var isBluetoothAuthorized = false

    public var onCentralAuthenticated: ((UUID) -> Void)?
    public var onCentralDisconnected: ((UUID) -> Void)?
    public var onCommandReceived: ((AirLatchCommand, Date) -> Void)?
    public var onMacStatusReceived: ((MacStatusPayload, Date) -> Void)?

    private var worker: PeripheralBLEWorker?

    public init() {
        let worker = PeripheralBLEWorker { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleWorkerEvent(event)
            }
        }
        self.worker = worker
        worker.start()
    }

    public func updateConfiguration(pairingPayload: PairingPayload?, isBeaconEnabled: Bool) {
        let secret = try? pairingPayload?.decodedSharedSecret()
        worker?.updateConfiguration(sharedSecret: secret, isBeaconEnabled: isBeaconEnabled)
    }

    @discardableResult
    public func sendCommand(_ command: AirLatchCommand) async -> Bool {
        guard let worker else { return false }
        return await withCheckedContinuation { continuation in
            worker.sendCommand(command) { sent in
                continuation.resume(returning: sent)
            }
        }
    }

    private func handleWorkerEvent(_ event: PeripheralWorkerEvent) {
        switch event {
        case .bluetoothAuthorizationChanged(let authorized):
            isBluetoothAuthorized = authorized

        case .stateChanged(let state):
            connectionState = state

        case .centralAuthenticated(let centralID):
            onCentralAuthenticated?(centralID)

        case .centralDisconnected(let centralID):
            onCentralDisconnected?(centralID)

        case .receivedCommand(let command, let timestamp):
            onCommandReceived?(command, timestamp)

        case .receivedMacStatus(let payload, let timestamp):
            onMacStatusReceived?(payload, timestamp)
        }
    }
}
