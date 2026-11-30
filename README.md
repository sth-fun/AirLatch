# AirLatch

**AirLatch** is an open-source, zero-cloud, fully local Bluetooth LE proximity lock and unlock utility for macOS and iOS (with passive Apple Watch BLE support).

When you walk away from your Mac carrying your iPhone or wearing your Apple Watch, AirLatch locks your screen gracefully. When you return, it keeps your Mac locked, unlocks automatically, or prompts your iPhone for confirmation depending on your security mode.

## Core Features

- **Zero-Cloud & Local-Only**: All proximity ranging, out-of-band pairing, challenge-response authentication (HMAC-SHA256), and control messages (ChaCha20-Poly1305 AEAD) run locally over Bluetooth LE and Apple Keychain with zero external servers.
- **Progressive Security Modes**:
  - `lockOnly` (default): Locks automatically when you leave; unlock with Touch ID or native Apple Watch unlock without storing your Mac password or enabling Accessibility.
  - `autoUnlock`: Wakes the display, switches to an ASCII input source, and unlocks automatically on return (password verified locally via `OpenDirectory` and stored in non-synchronizable Keychain).
  - `confirmOnIPhone`: Sends an encrypted `unlockRequest` to your iPhone on approach and unlocks after confirmation (supports silent background notification auth or forced `LAContext` Face ID verification).
- **Anti-Jitter & Anti-Bounce Protection**:
  - 3-point sliding median + 1D Kalman RSSI filter with tunable sensitivity presets (`steady`, `balanced`, `responsive`) and one-tap distance calibration.
  - Dual-threshold hysteresis (`>= 6 dBm` deadband), non-activating HUD countdown, keyboard/mouse activity suppression, active mic/camera call detection, trusted Wi-Fi pause, sleep/wake reconnect grace, and manual lock anti-bounce (`manualLockedWaitDeparture`).
- **Multi-Device Aggregation**: Supports active GATT-connected iPhone + passive Apple Watch BLE tracking (`anyPresent`, `allRequired`, `primaryOnly`).

## Repository Layout

- `Packages/AirLatchCore`: Pure Swift 6 (`Strict Concurrency`) package shared across macOS and iOS:
  - `AirLatchProtocol`: BLE GATT UUID constants, `airlatch://pair` URL encoding/decoding, `CryptoEngine` (HMAC-SHA256 + ChaCha20-Poly1305), and encrypted control/status payloads.
  - `AirLatchProximity`: `KalmanRSSIFilter`, `ProximityConfig`, and deterministic `ProximityStateMachine`.
- `Apps/AirLatchMac`: macOS 14.0+ menu bar app (`LSUIElement`), non-activating countdown HUD, 60-second RSSI sparkline, 4-tab Settings, Keychain two-tier store, CoreBluetooth central, and macOS system bridges.
- `Apps/AirLatchiOS`: iOS 17.0+ companion app with `CBPeripheralManager` State Restoration, `AVFoundation` QR scanner, clipboard/URL pairing, interactive Mode 3 notifications, and `LAContext` biometrics.
- `AirLatch.xcodeproj`: Native multi-platform Xcode project (`AirLatchMac` and `AirLatchiOS` schemes).
- `scripts/release-macos.sh` & `packaging/`: Developer ID export, notarization, and Homebrew Cask templates (see [RELEASING.md](RELEASING.md)).

## Building & Running Tests

Requires Swift 6.0+ / Xcode on macOS:

```bash
# Run core cryptography, filter, and state machine tests
cd Packages/AirLatchCore && swift test

# Build macOS app (unsigned CI-style check)
xcodebuild -project AirLatch.xcodeproj -scheme AirLatchMac -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO build

# Build iOS companion app (Simulator)
xcodebuild -project AirLatch.xcodeproj -scheme AirLatchiOS -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO build
```

For real-device code signing, notarization, Homebrew distribution, and hardware integration steps, see [RELEASING.md](RELEASING.md).

## Security Model

- All cryptographic primitives, wire framing, and state transitions live in the auditable `Packages/AirLatchCore` package.
- Pairing secrets use `AfterFirstUnlockThisDeviceOnly` and `kSecAttrSynchronizable = false`.
- Mac unlock credentials (only written in `autoUnlock` / `confirmOnIPhone` modes) use `kSecAttrSynchronizable = false`, prefer Data Protection Keychain (falling back to Legacy Login Keychain on unsigned local builds), and include an automatic failure circuit breaker that falls back to `lockOnly` after consecutive failed unlock attempts.

## License

Released under the [MIT License](LICENSE).
