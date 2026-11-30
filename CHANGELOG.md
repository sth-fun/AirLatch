# Changelog

All notable changes to **AirLatch** are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0] - 2026-11-30

### Added
- Native **AirLatchMac** (macOS 14+) menu bar app (`LSUIElement`), non-activating floating countdown HUD, modular 5-tab Settings (`General`, `Devices`, `Auto-Lock`, `Security`, `About`), and `AirLatchiOS` (iOS 17+) companion app backed by shared Swift 6 **`AirLatchCore`**.
- Zero-cloud cryptographic pairing (`airlatch://pair?v=1&data=...`), HMAC-SHA256 mutual challenge-response authentication, and ChaCha20-Poly1305 AEAD encrypted remote commands and status notifications.
- Three progressive security modes: **Lock Only**, **Auto Unlock** (display wake + ASCII input switch + OpenDirectory-verified password entry), and **Confirm on iPhone** (interactive notification & configurable Face ID / Touch ID confirmation).
- Two-point distance calibration (1 m reference + 3 m path-loss slope) with live 1.0–8.0 m (`0.1 m` step) slider, sensitivity presets (`Relaxed`, `Balanced`, `Fast`), Safe Wi-Fi suppression, active mic/camera call suppression, user-input cooldown, and passive Apple Watch / accessory multi-device policies (`anyPresent`, `allRequired`, `primaryOnly`).
- Automated `1.0.0` versioning and dynamic git-commit-count build stamping across Xcode targets (`CFBundleVersion`), About settings tab with one-click version copy, GitHub Actions CI & macOS Release workflows, release metadata/changelog verification scripts, documentation suite (`docs/`), Issue templates, and project release skill.

### Fixed
- Restored `CBPeripheralManager` session validation on iOS, bounded ATT Long Write offset reassembly (8192 B), and clean notification queue / power-off resets.
- Added `CompanionConnectionState.idle` on Mac, exponential BLE reconnect backoff reset only on auth success or scan discovery, command-characteristic notify gating before handshake challenges, and 15-second stale nearby-device pruning.
- Ignored CoreBluetooth sentinel `127` RSSI reads before extending signal timeouts, respected the `notifyIPhoneOnLock` toggle without duplicate `autoLocked` sync events, scaled Kalman approach boost proportionally, and hardened two-point calibration validation and `ProximityConfig` backward-compatible decoding.
- Fixed macOS Location permission `Allow` triggering (`NSApp` `.regular` activation, `requestAlwaysAuthorization()`, reduced-accuracy location kick, `CLLocationManagerDelegate`, and System Settings fallback) and bound `AppIcon` / activation-policy lifecycle so opening Settings shows the real Dock icon.
- Improved light-mode WCAG AA badge/link contrast (`emeraldText`, `amberText`), VoiceOver labels and adjustable slider accessibility, slider drag-end commit debouncing, live `TimelineView` countdown pills, dynamic HUD sizing, termination callback wiring on `MenuBarExtra` label, password verification reentrancy guard, and non-crashing pairing payload startup.

### Security
- Enforced `kSecAttrSynchronizable = false` and `AfterFirstUnlockThisDeviceOnly` across iOS and Mac Keychain storage with Data Protection Keychain support on signed builds, plus automatic `lockOnly` circuit-breaker downgrade after repeated auto-unlock failures.
- Pinned third-party Swift Package dependencies (`Luminare` and `Pow`) to immutable commit revisions and removed unused `AirLatchProximity` linkage from `AirLatchiOS`.
