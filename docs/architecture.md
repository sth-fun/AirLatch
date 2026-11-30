# AirLatch Architecture

AirLatch separates pure cryptographic, signal-processing, and state-machine logic from platform UI and CoreBluetooth frameworks so core behavior can be deterministically verified via `swift test`.

---

## 1. Module Graph

```text
Packages/AirLatchCore (Swift 6, zero platform UI imports)
├── AirLatchProtocol   — BLE UUIDs, PairingPayload URL codec, ChaCha20-Poly1305 & HMAC-SHA256, Distance estimator
└── AirLatchProximity  — KalmanRSSIFilter, ProximityConfig, ProximityStateMachine

Apps/AirLatchMac (macOS 14+)          Apps/AirLatchiOS (iOS 17+)
├── AirLatchProtocol                  └── AirLatchProtocol
├── AirLatchProximity
├── Luminare (pinned revision)
└── Pow (pinned revision)             └── Pow (pinned revision)
```

---

## 2. BLE GATT & Cryptographic Protocol

1. **Out-of-Band Pairing (`airlatch://pair?v=1&data=<base64url-json>`)**:
   - Encodes `macDeviceID`, `macName`, a CSPRNG 256-bit symmetric `sharedSecretBase64`, service UUID, and protocol version.
   - Stored in local Keychain on both devices with `kSecAttrSynchronizable = false`.
2. **Mutual Challenge-Response Auth**:
   - `MacBluetoothCentral` discovers the iOS peripheral service (`BLEConstants`), enables notifications on encrypted command/status characteristics, and verifies the peer via `AuthChallenge` (nonce + timestamp signed with HMAC-SHA256).
   - Sessions store per-connection authentication and monotonically validated `lastAcceptedStatusTimestamp` values on iOS State Restoration.
3. **Encrypted Transport (`ChaCha20-Poly1305 AEAD`)**:
   - Remote commands (`lock`, `unlock`, `unlockRequest`, `approveUnlock`, `denyUnlock`, `pause`) and Mac status snapshots (`MacStatusPayload`) are AEAD-sealed with explicit associated data (`AAD`).
   - `iOSPeripheralManager` reassembles ATT Long Write chunks by byte offset up to an 8192-byte cap and drops/clears pending buffers on disconnect or Bluetooth power-off.

---

## 3. Proximity Pipeline & State Machine

1. **Sentinel & Outlier Hygiene**:
   - Ignores invalid RSSI values (`127` CoreBluetooth sentinel, non-finite numbers, or readings outside `[-100, -20]`) before touching `lastSignalAt`.
2. **Three-Stage Filter (`KalmanRSSIFilter`)**:
   - **Median stage**: 3-sample sliding median rejects single-packet multipath spikes.
   - **Approach boost**: Sustained positive RSSI deltas scale process noise (`Q`) proportionally to `sensitivityPreset` while ignoring transient drops.
   - **Kalman estimate**: Produces a smooth `smoothedRSSI` converted to meters via the log-distance path-loss model:
     $$d = 10^{\frac{\text{ref}_{1\text{m}} - \text{RSSI}}{10n}}$$
3. **Hysteresis & State Transitions (`ProximityStateMachine`)**:
   - **Dual thresholds**: Enforces at least a `6 dBm` deadband between `lockThresholdRSSI` and `unlockThresholdRSSI`.
   - **Guards**: Evaluates media call state (`CoreAudio` + `CoreMediaIO`), recent local HID idle (`CGEventSource`), Trusted Wi-Fi SSID (`CoreWLAN`), and timed pauses before entering `awayPending`.
   - **Anti-bounce**: Tracks `manualLockedWaitDeparture` so explicit locks stay locked until departure is observed.
   - **Circuit breaker**: Tracks failed unlock attempts and downgrades to `lockOnly` automatically after consecutive failures.

---

## 4. macOS System & UI Architecture

- **Background Utility Agent**: Runs with `LSUIElement = true` while in the menu bar; `AirLatchAppDelegate` switches `NSApp.activationPolicy()` to `.regular` and binds the bundled `AppIcon` whenever opening Settings or requesting CoreLocation TCC access, restoring `.accessory` when all normal windows close.
- **Non-Activating HUD**: `CountdownHUDPanelController` hosts a SwiftUI view inside an `NSPanel(.nonactivatingPanel, .borderless)` dynamically sized from `fittingSize` so lock warnings never steal keyboard focus.
- **Clean Modular Views**: macOS UI primitives (`MacDesignSystem.swift`), live distance bar (`ProximityDistanceBarView.swift`), and Settings tabs (`Apps/AirLatchMac/Views/Settings/*.swift`) are separated cleanly from `AirLatchMacController`.
