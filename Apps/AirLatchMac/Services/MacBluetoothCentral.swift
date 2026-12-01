import AirLatchProtocol
import CoreBluetooth
import Foundation

/// Nearby BLE peripheral discovered during passive accessory scanning in Settings.
public struct NearbyBLEDevice: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Double
    public let lastSeenAt: Date
}

/// High-level Bluetooth adapter state exposed to UI and diagnostics.
public enum CompanionConnectionState: Equatable, Sendable {
    case bluetoothUnavailable(String)
    case unpaired
    case idle
    case scanning
    case connecting
    case authenticating
    case authenticated(peripheralID: UUID, name: String)
}

private enum BluetoothWorkerEvent: Sendable {
    case centralStateChanged(rawState: Int, authorizationRaw: Int)
    case companionStateChanged(CompanionConnectionState)
    case companionRSSI(peripheralID: UUID, rssi: Double, at: Date)
    case companionDisconnected(peripheralID: UUID, at: Date)
    case companionAuthFailed(reason: String)
    case receivedCommand(AirLatchCommand, at: Date)
    case passiveDeviceRSSI(deviceID: UUID, rssi: Double, at: Date)
    case discoveredNearbyDevice(id: UUID, name: String, rssi: Double, at: Date)
}

/// Confined exclusively to a single serial queue so non-Sendable CoreBluetooth objects
/// never cross actor boundaries. Emits only `Sendable` value types to `@MainActor`.
private final class CoreBluetoothWorker: NSObject, @unchecked Sendable, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let queue = DispatchQueue(label: "app.sthfun.airlatch.mac.bluetooth", qos: .userInitiated)
    private let onEvent: @Sendable (BluetoothWorkerEvent) -> Void

    private var companionCentral: CBCentralManager?
    private var passiveCentral: CBCentralManager?

    private var sharedSecret: Data?
    private var isMonitoringActive = false
    private var primaryPeripheralID: UUID?
    private var passiveDeviceIDs: Set<UUID> = []
    private var isNearbyScanEnabled = false

    private var activePeripheral: CBPeripheral?
    private var authCharacteristic: CBCharacteristic?
    private var commandCharacteristic: CBCharacteristic?
    private var statusCharacteristic: CBCharacteristic?

    private var authNotifyReady = false
    private var commandNotifyReady = false
    private var hasSentChallenge = false
    private var pendingChallenge: AuthChallenge?
    private var isAuthenticated = false
    private var consecutiveRSSIErrors = 0
    private var allowRetrieveConnected = true
    private var allowRetrieveKnown = true
    private var consecutiveFailureCount = 0
    private var rssiTimer: DispatchSourceTimer?
    private var handshakeTimer: DispatchSourceTimer?
    private var rescanTimer: DispatchSourceTimer?
    private var scanRefreshTimer: DispatchSourceTimer?
    private var nextRescanDelay: TimeInterval = 0.5

    private let primaryServiceCBUUID = CBUUID(nsuuid: BLEConstants.primaryServiceUUID)
    private let authChallengeCBUUID = CBUUID(nsuuid: BLEConstants.authChallengeCharacteristicUUID)
    private let encryptedCommandCBUUID = CBUUID(nsuuid: BLEConstants.encryptedCommandCharacteristicUUID)
    private let macStatusCBUUID = CBUUID(nsuuid: BLEConstants.macStatusCharacteristicUUID)

    init(onEvent: @escaping @Sendable (BluetoothWorkerEvent) -> Void) {
        self.onEvent = onEvent
        super.init()
    }

    func start() {
        queue.async { [self] in
            if companionCentral == nil {
                companionCentral = CBCentralManager(
                    delegate: self,
                    queue: queue,
                    options: [CBCentralManagerOptionShowPowerAlertKey: true]
                )
            }
            if passiveCentral == nil {
                passiveCentral = CBCentralManager(
                    delegate: self,
                    queue: queue,
                    options: [CBCentralManagerOptionShowPowerAlertKey: false]
                )
            }
        }
    }

    func updateConfiguration(
        sharedSecret: Data?,
        isMonitoringActive: Bool,
        primaryPeripheralID: UUID?,
        passiveDeviceIDs: Set<UUID>
    ) {
        queue.async { [self] in
            let secretChanged = self.sharedSecret != sharedSecret
            self.sharedSecret = sharedSecret
            self.isMonitoringActive = isMonitoringActive
            self.primaryPeripheralID = primaryPeripheralID
            self.passiveDeviceIDs = passiveDeviceIDs
            if secretChanged {
                allowRetrieveConnected = true
                allowRetrieveKnown = true
                consecutiveFailureCount = 0
                nextRescanDelay = 0.5
            }

            if secretChanged || !isMonitoringActive {
                let hadActive = activePeripheral != nil
                disconnectCompanionIfNeeded()
                if isMonitoringActive && sharedSecret != nil && hadActive {
                    scheduleCompanionRescan(after: 0.4)
                } else {
                    syncCompanionScanning()
                }
            } else {
                syncCompanionScanning()
            }

            syncPassiveScanning()
        }
    }

    func reconnectIfNeeded() {
        queue.async { [self] in
            guard isMonitoringActive, sharedSecret != nil, activePeripheral == nil else {
                return
            }
            allowRetrieveConnected = true
            allowRetrieveKnown = true
            syncCompanionScanning()
        }
    }

    func shutdown() {
        // Run synchronously on the BLE serial queue so CoreBluetooth receives disconnect/stopScan before termination.
        queue.sync { [self] in
            isMonitoringActive = false
            isNearbyScanEnabled = false
            disconnectCompanionIfNeeded()
            companionCentral?.stopScan()
            passiveCentral?.stopScan()
        }
    }

    func setNearbyScanEnabled(_ enabled: Bool) {
        queue.async { [self] in
            self.isNearbyScanEnabled = enabled
            syncPassiveScanning()
        }
    }

    func sendCommand(_ command: AirLatchCommand) {
        queue.async { [self] in
            guard isAuthenticated,
                  let peripheral = activePeripheral,
                  let characteristic = commandCharacteristic,
                  let sharedSecret
            else {
                return
            }
            guard let frame = try? CryptoEngine.encryptCodable(command, using: sharedSecret) else {
                return
            }
            peripheral.writeValue(frame, for: characteristic, type: .withResponse)
        }
    }

    func sendStatus(_ payload: MacStatusPayload) {
        queue.async { [self] in
            guard isAuthenticated,
                  let peripheral = activePeripheral,
                  let characteristic = statusCharacteristic,
                  let sharedSecret
            else {
                return
            }
            guard let frame = try? CryptoEngine.encryptCodable(payload, using: sharedSecret) else {
                return
            }
            let writeType: CBCharacteristicWriteType = characteristic.properties.contains(.write)
                ? .withResponse
                : .withoutResponse
            peripheral.writeValue(frame, for: characteristic, type: writeType)
        }
    }

    // MARK: - Internal Coordination (queue-confined)

    private func syncCompanionScanning() {
        stopRescanTimer()
        stopScanRefreshTimer()
        guard let companionCentral else { return }

        guard companionCentral.state == .poweredOn else {
            onEvent(.companionStateChanged(.bluetoothUnavailable(Self.describeManagerState(companionCentral.state))))
            return
        }

        guard sharedSecret != nil else {
            companionCentral.stopScan()
            onEvent(.companionStateChanged(.unpaired))
            return
        }

        guard isMonitoringActive else {
            companionCentral.stopScan()
            onEvent(.companionStateChanged(.idle))
            return
        }

        if activePeripheral == nil {
            companionCentral.stopScan()
            if allowRetrieveConnected {
                let connectedList = companionCentral.retrieveConnectedPeripherals(withServices: [primaryServiceCBUUID])
                let connected = primaryPeripheralID.flatMap { id in
                    connectedList.first { $0.identifier == id }
                } ?? connectedList.first
                if let connected {
                    activePeripheral = connected
                    onEvent(.companionStateChanged(.connecting))
                    startHandshakeWatchdog(for: connected, timeoutSeconds: 5)
                    companionCentral.connect(connected, options: nil)
                    return
                }
            }

            if allowRetrieveKnown,
               let knownID = primaryPeripheralID,
               let known = companionCentral.retrievePeripherals(withIdentifiers: [knownID]).first {
                allowRetrieveKnown = false
                activePeripheral = known
                onEvent(.companionStateChanged(.connecting))
                startHandshakeWatchdog(for: known, timeoutSeconds: 4)
                companionCentral.connect(known, options: nil)
                return
            }

            onEvent(.companionStateChanged(.scanning))
            // AllowDuplicatesKey: true prevents macOS from suppressing rediscovery after unpair/re-pair;
            // we stop scanning immediately in didDiscover before connecting.
            companionCentral.scanForPeripherals(
                withServices: [primaryServiceCBUUID],
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
            )
            startScanRefreshTimer()
        }
    }

    private func recordFailureBackoff() -> TimeInterval {
        allowRetrieveConnected = false
        allowRetrieveKnown = false
        consecutiveFailureCount = min(consecutiveFailureCount + 1, 3)
        return min(4.0, pow(2.0, Double(consecutiveFailureCount - 1)))
    }

    private func syncPassiveScanning() {
        guard let passiveCentral else { return }
        guard passiveCentral.state == .poweredOn else { return }

        let shouldScanPassive = isNearbyScanEnabled || (isMonitoringActive && !passiveDeviceIDs.isEmpty)
        if shouldScanPassive {
            passiveCentral.scanForPeripherals(
                withServices: nil,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
            )
        } else {
            passiveCentral.stopScan()
        }
    }

    private func disconnectCompanionIfNeeded() {
        stopRSSIPolling()
        stopHandshakeWatchdog()
        stopRescanTimer()
        stopScanRefreshTimer()
        isAuthenticated = false
        consecutiveRSSIErrors = 0
        pendingChallenge = nil
        authNotifyReady = false
        commandNotifyReady = false
        hasSentChallenge = false
        authCharacteristic = nil
        commandCharacteristic = nil
        statusCharacteristic = nil

        if let peripheral = activePeripheral {
            peripheral.delegate = nil
            activePeripheral = nil
            companionCentral?.cancelPeripheralConnection(peripheral)
        }
    }

    private func startHandshakeWatchdog(for peripheral: CBPeripheral, timeoutSeconds: Int = 6) {
        stopHandshakeWatchdog()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(timeoutSeconds))
        timer.setEventHandler { [weak self, weak peripheral] in
            guard let self,
                  let peripheral,
                  self.activePeripheral === peripheral,
                  !self.isAuthenticated
            else {
                return
            }
            let backoff = self.recordFailureBackoff()
            self.nextRescanDelay = backoff
            let peripheralID = peripheral.identifier
            self.disconnectCompanionIfNeeded()
            self.onEvent(.companionDisconnected(peripheralID: peripheralID, at: Date()))
            self.scheduleCompanionRescan(after: backoff)
        }
        handshakeTimer = timer
        timer.resume()
    }

    private func stopHandshakeWatchdog() {
        handshakeTimer?.cancel()
        handshakeTimer = nil
    }

    private func scheduleCompanionRescan(after delay: TimeInterval) {
        stopRescanTimer()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let millis = max(50, Int(delay * 1000))
        timer.schedule(deadline: .now() + .milliseconds(millis))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.rescanTimer = nil
            self.syncCompanionScanning()
        }
        rescanTimer = timer
        timer.resume()
    }

    private func stopRescanTimer() {
        rescanTimer?.cancel()
        rescanTimer = nil
    }

    private func startScanRefreshTimer() {
        stopScanRefreshTimer()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(8))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.scanRefreshTimer = nil
            guard self.activePeripheral == nil,
                  self.isMonitoringActive,
                  self.sharedSecret != nil,
                  self.companionCentral?.state == .poweredOn
            else {
                return
            }
            self.allowRetrieveConnected = true
            self.allowRetrieveKnown = true
            self.syncCompanionScanning()
        }
        scanRefreshTimer = timer
        timer.resume()
    }

    private func stopScanRefreshTimer() {
        scanRefreshTimer?.cancel()
        scanRefreshTimer = nil
    }

    private func startRSSIPolling() {
        stopRSSIPolling()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(400), repeating: .milliseconds(400))
        timer.setEventHandler { [weak self] in
            guard let self, self.isAuthenticated, let peripheral = self.activePeripheral else { return }
            peripheral.readRSSI()
        }
        rssiTimer = timer
        timer.resume()
    }

    private func stopRSSIPolling() {
        rssiTimer?.cancel()
        rssiTimer = nil
    }

    private func sendChallengeIfReady(for peripheral: CBPeripheral) {
        guard authNotifyReady, commandNotifyReady, !hasSentChallenge, let authCharacteristic else { return }
        hasSentChallenge = true
        onEvent(.companionStateChanged(.authenticating))

        do {
            let challenge = try CryptoEngine.makeAuthChallenge()
            pendingChallenge = challenge
            peripheral.writeValue(challenge.encodedBinary(), for: authCharacteristic, type: .withResponse)
        } catch {
            onEvent(.companionAuthFailed(reason: error.localizedDescription))
            companionCentral?.cancelPeripheralConnection(peripheral)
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

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central === companionCentral {
            onEvent(
                .centralStateChanged(
                    rawState: central.state.rawValue,
                    authorizationRaw: CBCentralManager.authorization.rawValue
                )
            )
            if central.state != .poweredOn {
                disconnectCompanionIfNeeded()
            }
            syncCompanionScanning()
        } else if central === passiveCentral {
            syncPassiveScanning()
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let now = Date()

        if central === passiveCentral {
            let rssiValue = RSSI.doubleValue
            let name = peripheral.name
                ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
                ?? "Unnamed Accessory"

            if isNearbyScanEnabled && RSSI.intValue != 127 {
                onEvent(.discoveredNearbyDevice(id: peripheral.identifier, name: name, rssi: rssiValue, at: now))
            }
            if isMonitoringActive && RSSI.intValue != 127 && passiveDeviceIDs.contains(peripheral.identifier) {
                onEvent(.passiveDeviceRSSI(deviceID: peripheral.identifier, rssi: rssiValue, at: now))
            }
            return
        }

        guard central === companionCentral,
              isMonitoringActive,
              sharedSecret != nil,
              activePeripheral == nil
        else {
            return
        }

        allowRetrieveConnected = true
        allowRetrieveKnown = true
        consecutiveFailureCount = 0
        nextRescanDelay = 0.6
        stopScanRefreshTimer()
        activePeripheral = peripheral
        companionCentral?.stopScan()
        onEvent(.companionStateChanged(.connecting))
        startHandshakeWatchdog(for: peripheral)
        companionCentral?.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === companionCentral, peripheral === activePeripheral else {
            return
        }
        peripheral.delegate = self
        onEvent(.companionStateChanged(.authenticating))
        peripheral.discoverServices([primaryServiceCBUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard central === companionCentral, peripheral === activePeripheral else { return }
        let peripheralID = peripheral.identifier
        let backoff = recordFailureBackoff()
        nextRescanDelay = backoff
        disconnectCompanionIfNeeded()
        onEvent(.companionDisconnected(peripheralID: peripheralID, at: Date()))
        scheduleCompanionRescan(after: backoff)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard central === companionCentral, peripheral === activePeripheral else { return }
        let peripheralID = peripheral.identifier
        let delay = nextRescanDelay
        disconnectCompanionIfNeeded()

        onEvent(.companionDisconnected(peripheralID: peripheralID, at: Date()))
        scheduleCompanionRescan(after: delay)
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard peripheral === activePeripheral else { return }
        let affectsPrimary = invalidatedServices.isEmpty
            || invalidatedServices.contains { $0.uuid == primaryServiceCBUUID }
        guard affectsPrimary else { return }

        let peripheralID = peripheral.identifier
        allowRetrieveConnected = true
        allowRetrieveKnown = true
        consecutiveFailureCount = 0
        nextRescanDelay = 0.4
        disconnectCompanionIfNeeded()
        onEvent(.companionDisconnected(peripheralID: peripheralID, at: Date()))
        scheduleCompanionRescan(after: 0.4)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === activePeripheral,
              error == nil,
              let service = peripheral.services?.first(where: { $0.uuid == primaryServiceCBUUID })
        else {
            if peripheral === activePeripheral {
                nextRescanDelay = recordFailureBackoff()
                companionCentral?.cancelPeripheralConnection(peripheral)
            }
            return
        }

        peripheral.discoverCharacteristics(
            [authChallengeCBUUID, encryptedCommandCBUUID, macStatusCBUUID],
            for: service
        )
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === activePeripheral, error == nil, let characteristics = service.characteristics else {
            if peripheral === activePeripheral {
                nextRescanDelay = recordFailureBackoff()
                companionCentral?.cancelPeripheralConnection(peripheral)
            }
            return
        }

        for characteristic in characteristics {
            if characteristic.uuid == authChallengeCBUUID {
                authCharacteristic = characteristic
                if characteristic.isNotifying {
                    authNotifyReady = true
                } else {
                    peripheral.setNotifyValue(true, for: characteristic)
                }
            } else if characteristic.uuid == encryptedCommandCBUUID {
                commandCharacteristic = characteristic
                if characteristic.isNotifying {
                    commandNotifyReady = true
                } else {
                    peripheral.setNotifyValue(true, for: characteristic)
                }
            } else if characteristic.uuid == macStatusCBUUID {
                statusCharacteristic = characteristic
            }
        }

        if authCharacteristic == nil || commandCharacteristic == nil {
            nextRescanDelay = recordFailureBackoff()
            companionCentral?.cancelPeripheralConnection(peripheral)
            return
        }

        sendChallengeIfReady(for: peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === activePeripheral else { return }
        guard error == nil else {
            nextRescanDelay = recordFailureBackoff()
            companionCentral?.cancelPeripheralConnection(peripheral)
            return
        }

        if characteristic.uuid == authChallengeCBUUID {
            authNotifyReady = characteristic.isNotifying
            sendChallengeIfReady(for: peripheral)
        } else if characteristic.uuid == encryptedCommandCBUUID {
            commandNotifyReady = characteristic.isNotifying
            sendChallengeIfReady(for: peripheral)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === activePeripheral, let error else { return }
        if characteristic.uuid == authChallengeCBUUID {
            pendingChallenge = nil
            nextRescanDelay = recordFailureBackoff()
            onEvent(.companionAuthFailed(reason: error.localizedDescription))
            companionCentral?.cancelPeripheralConnection(peripheral)
        } else if isAuthenticated,
                  characteristic.uuid == macStatusCBUUID || characteristic.uuid == encryptedCommandCBUUID {
            let peripheralID = peripheral.identifier
            allowRetrieveConnected = true
            allowRetrieveKnown = true
            consecutiveFailureCount = 0
            nextRescanDelay = 0.4
            disconnectCompanionIfNeeded()
            onEvent(.companionDisconnected(peripheralID: peripheralID, at: Date()))
            scheduleCompanionRescan(after: 0.4)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === activePeripheral, error == nil, let data = characteristic.value, let sharedSecret else {
            return
        }

        if characteristic.uuid == authChallengeCBUUID {
            guard let challenge = pendingChallenge else { return }
            do {
                let response = try AuthResponse(signature: data)
                try CryptoEngine.verify(response: response, for: challenge, sharedSecret: sharedSecret)
                pendingChallenge = nil
                isAuthenticated = true
                allowRetrieveConnected = true
                allowRetrieveKnown = true
                consecutiveFailureCount = 0
                nextRescanDelay = 0.6
                stopHandshakeWatchdog()
                let name = peripheral.name ?? "iPhone"
                onEvent(.companionStateChanged(.authenticated(peripheralID: peripheral.identifier, name: name)))
                startRSSIPolling()
                peripheral.readRSSI()
            } catch {
                pendingChallenge = nil
                nextRescanDelay = recordFailureBackoff()
                onEvent(.companionAuthFailed(reason: error.localizedDescription))
                companionCentral?.cancelPeripheralConnection(peripheral)
            }
        } else if characteristic.uuid == encryptedCommandCBUUID {
            guard isAuthenticated else { return }
            if let command = try? CryptoEngine.decryptCodable(
                AirLatchCommand.self,
                from: data,
                using: sharedSecret
            ) {
                onEvent(.receivedCommand(command, at: Date()))
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard peripheral === activePeripheral, isAuthenticated else { return }
        let rssiValue = RSSI.doubleValue
        if error != nil || RSSI.intValue == 127 || !rssiValue.isFinite {
            consecutiveRSSIErrors += 1
            if consecutiveRSSIErrors >= 5 {
                let peripheralID = peripheral.identifier
                nextRescanDelay = 0.5
                disconnectCompanionIfNeeded()
                onEvent(.companionDisconnected(peripheralID: peripheralID, at: Date()))
                scheduleCompanionRescan(after: 0.5)
            }
            return
        }
        consecutiveRSSIErrors = 0
        onEvent(.companionRSSI(peripheralID: peripheral.identifier, rssi: rssiValue, at: Date()))
    }
}

/// Main-actor facade around CoreBluetooth central scanning, HMAC authentication, and encrypted messaging.
@MainActor
@Observable
public final class MacBluetoothCentral {
    public private(set) var connectionState: CompanionConnectionState = .bluetoothUnavailable("Initializing Bluetooth")
    public private(set) var bluetoothPermission: SystemPermissionStatus = .notDetermined
    public private(set) var nearbyDevices: [NearbyBLEDevice] = []
    public private(set) var isScanningNearbyDevices = false
    public private(set) var lastAuthError: String?

    public var onCompanionAuthenticated: ((UUID, String) -> Void)?
    public var onRSSISample: ((UUID, Double, Date) -> Void)?
    public var onDeviceDisconnected: ((UUID, Date) -> Void)?
    public var onCommandReceived: ((AirLatchCommand, Date) -> Void)?

    private var worker: CoreBluetoothWorker?

    public init() {
        refreshPermissionStatus()
        let worker = CoreBluetoothWorker { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleWorkerEvent(event)
            }
        }
        self.worker = worker
        worker.start()
    }

    public func refreshPermissionStatus() {
        switch CBCentralManager.authorization {
        case .allowedAlways:
            bluetoothPermission = .authorized
        case .denied:
            bluetoothPermission = .denied
        case .restricted:
            bluetoothPermission = .restricted
        case .notDetermined:
            bluetoothPermission = .notDetermined
        @unknown default:
            bluetoothPermission = .notDetermined
        }
    }

    public func updateConfiguration(
        pairingPayload: PairingPayload?,
        isMonitoringActive: Bool,
        primaryPeripheralID: UUID?,
        passiveDeviceIDs: Set<UUID>
    ) {
        let secret = try? pairingPayload?.decodedSharedSecret()
        worker?.updateConfiguration(
            sharedSecret: secret,
            isMonitoringActive: isMonitoringActive,
            primaryPeripheralID: primaryPeripheralID,
            passiveDeviceIDs: passiveDeviceIDs
        )
    }

    public func reconnectIfNeeded() {
        worker?.reconnectIfNeeded()
    }

    public func shutdown() {
        isScanningNearbyDevices = false
        nearbyDevices.removeAll()
        worker?.shutdown()
    }

    public func setNearbyScanEnabled(_ enabled: Bool) {
        isScanningNearbyDevices = enabled
        if !enabled {
            nearbyDevices.removeAll()
        }
        worker?.setNearbyScanEnabled(enabled)
    }

    public func clearAuthError() {
        lastAuthError = nil
    }

    public func sendCommand(_ command: AirLatchCommand) {
        worker?.sendCommand(command)
    }

    public func sendStatus(_ payload: MacStatusPayload) {
        worker?.sendStatus(payload)
    }

    private func handleWorkerEvent(_ event: BluetoothWorkerEvent) {
        switch event {
        case .centralStateChanged(_, _):
            refreshPermissionStatus()

        case .companionStateChanged(let state):
            connectionState = state
            if case .authenticated(let peripheralID, let name) = state {
                lastAuthError = nil
                onCompanionAuthenticated?(peripheralID, name)
            }

        case .companionRSSI(let peripheralID, let rssi, let timestamp):
            onRSSISample?(peripheralID, rssi, timestamp)

        case .companionDisconnected(let peripheralID, let timestamp):
            onDeviceDisconnected?(peripheralID, timestamp)

        case .companionAuthFailed(let reason):
            lastAuthError = reason

        case .receivedCommand(let command, let timestamp):
            onCommandReceived?(command, timestamp)

        case .passiveDeviceRSSI(let deviceID, let rssi, let timestamp):
            onRSSISample?(deviceID, rssi, timestamp)

        case .discoveredNearbyDevice(let id, let name, let rssi, let timestamp):
            let entry = NearbyBLEDevice(id: id, name: name, rssi: rssi, lastSeenAt: timestamp)
            if let existingIndex = nearbyDevices.firstIndex(where: { $0.id == id }) {
                nearbyDevices[existingIndex] = entry
            } else {
                nearbyDevices.append(entry)
            }
            let cutoff = timestamp.addingTimeInterval(-15)
            nearbyDevices.removeAll { $0.lastSeenAt < cutoff }
            nearbyDevices.sort { $0.rssi > $1.rssi }
        }
    }
}
