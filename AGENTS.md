# AirLatch Engineering & Agent Guide

**AirLatch** is a zero-cloud, local-only Bluetooth Low Energy proximity lock and unlock suite for **macOS 14+** and **iOS 17+** built with **Swift 6 (`SWIFT_STRICT_CONCURRENCY = complete`)**, **SwiftUI / AppKit**, **CoreBluetooth**, and **LocalAuthentication**.

Keep every change aligned with its core goals: **local-only cryptographic verification, anti-jitter RSSI distance estimation, zero accidental screen locks/unlocks, clean modular UI, and privacy-first defaults.**

---

## 1. Repository Layout & Module Boundaries

### Shared Swift Package (`Packages/AirLatchCore/`)
- `Sources/AirLatchProtocol/` — Wire constants (`BLEConstants`), out-of-band QR/URL payloads (`PairingPayload`), AEAD/HMAC cryptography (`CryptoEngine`), encrypted commands/status frames (`CommandMessages`), and log-distance calibration math (`ProximityDistanceEstimator`).
- `Sources/AirLatchProximity/` — Signal filtering (`KalmanRSSIFilter`), normalized configuration & migration (`ProximityConfig`), and the deterministic finite-state machine (`ProximityStateMachine`).
- `Tests/AirLatchCoreTests/` — Pure unit & end-to-end protocol/state-machine tests (`swift test`).

### macOS Menu Bar App (`Apps/AirLatchMac/`)
- `AirLatchMacApp.swift` — Entry point (`@main`), `AirLatchAppDelegate` (lifecycle shutdown hook, Dock icon & `.regular`/`.accessory` activation-policy toggling around normal windows), `MenuBarExtra`, and `Settings` window scene.
- `Services/AirLatchMacController.swift` — `@MainActor` `@Observable` coordinator wiring `ProximityStateMachine`, `MacBluetoothCentral`, `MacKeychainStore`, `MacSystemBridge`, and UI views; manages two-point BLE calibration and heartbeat polling.
- `Services/MacBluetoothCentral.swift` — `CBCentralManager` scanner, authenticated GATT session management, exponential reconnect backoff, command notification gating, nearby auxiliary BLE discovery, and sentinel `127` RSSI filtering.
- `Services/MacSystemBridge.swift` — Immediate lock (`login.framework` / `CGSession`), display wake (`IOPMAssertionDeclareUserActivity`), lock-screen password entry (`AXIsProcessTrusted` + `CGEvent`), system sleep/lock observers, active media-call inspection (`CoreAudio` / `CoreMediaIO`), input idle probing, Location permission flow (`CLLocationManagerDelegate`), and Wi-Fi SSID inspection (`CoreWLAN`).
- `Services/MacKeychainStore.swift` — Data Protection Keychain persistence (`kSecUseDataProtectionKeychain = true`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, `kSecAttrSynchronizable = false`).
- `Views/MenuBarView.swift` & `Views/CountdownHUDPanel.swift` — Control-Center-style popover and dynamically sized non-activating floating HUD panel.
- `Views/Components/` — `MacDesignSystem.swift` (light/dark palette, pills, switches, clean slider, dropdown menu, input field, button styles, toggle row) and `ProximityDistanceBarView.swift`.
- `Views/Settings/` — Modular Settings container (`SettingsView.swift`) and tabs (`GeneralSettingsTab.swift`, `DevicesSettingsTab.swift`, `AutoLockSettingsTab.swift`, `SecuritySettingsTab.swift`, `AboutSettingsTab.swift`).

### iOS Companion App (`Apps/AirLatchiOS/`)
- `Services/CompanionController.swift` — `@MainActor` `@Observable` coordinator for pairing, status reception, Mode 3 confirmation, and remote lock/unlock.
- `Services/iOSPeripheralManager.swift` — `CBPeripheralManager` State Restoration, GATT server, session freshness checks, ATT Long Write offset reassembly (8192 B bound), and encrypted notifications.
- `Services/iOSKeychainStore.swift`, `LocalAuthService.swift`, `NotificationService.swift` — Device-local Keychain storage, Face ID / Touch ID (`LAContext`), and actionable unlock notifications.
- `Views/` — `CompanionHomeView.swift`, `QRScannerView.swift`, and `Views/Components/IOSDesignSystem.swift`.

### Automation & Packaging (`scripts/`, `packaging/`, `.github/`, `.agents/`)
- `scripts/release_meta.py`, `scripts/extract_changelog.py`, `scripts/test_release_scripts.py` — Version/tag consistency verification, `git rev-list --count HEAD` build numbering, and Keep-a-Changelog extraction.
- `scripts/release-macos.sh`, `scripts/generate-icons.swift`, `packaging/` — Developer ID archive/notarize/DMG helper, asset generator, and Homebrew Cask template.
- `.github/workflows/` — Automated CI (`ci.yml`) and tag-triggered macOS Release pipeline (`release.yml`).
- `.agents/skills/release/SKILL.md` — Autonomous release runbook.

### Architectural Rules
- Keep views thin and stateless wherever possible; place state transitions, hysteresis math, and cryptography inside `Packages/AirLatchCore` so they remain deterministic and testable without UI or CoreBluetooth mocks.
- Never place Settings UI into one monolithic file; add new macOS Settings tabs under `Apps/AirLatchMac/Views/Settings/` and shared primitives under `Components/`.
- Never store derived calibration or duplicated state when it can be computed cleanly from `ProximityConfig` / `ProximityDistanceEstimator`.

---

## 2. Critical Technical Invariants (Do Not Regress)

1. **Zero-Cloud & Keychain Isolation**:
   - All pairing secrets and Mac unlock credentials must keep `kSecAttrSynchronizable = false` and `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
   - Preserve the auto-unlock circuit breaker: failed unlock retries stop after the cooldown window and automatically downgrade `unlockMode` to `lockOnly` after repeated failures.
2. **BLE & GATT Reliability**:
   - Ignore CoreBluetooth sentinel `127` (and out-of-range RSSI values outside `[-100, -20]`) before updating `lastSignalAt` so disconnected reads never mask real signal loss timeouts.
   - Reset `MacBluetoothCentral` exponential reconnect backoff only on authentication success or scan rediscovery, wait for command characteristic notification readiness before sending the auth challenge, and prune `nearbyDevices` entries older than 15 seconds.
   - Enforce monotonic timestamp freshness on restored `iOSPeripheralManager` encrypted sessions and keep ATT Long Write reassembly bounded (8192 B max) and cleared on power-off / unsubscribe.
   - Deduplicate `syncBluetoothConfiguration()` calls with `BluetoothSyncSnapshot` so UI/threshold adjustments do not restart CoreBluetooth peripherals or centrals unnecessarily.
3. **Distance Estimation & Calibration Integrity**:
   - Keep `KalmanRSSIFilter` 3-point sliding median filtering ahead of Kalman updates and keep approach boost scaled by `FilterSensitivityPreset` (`unlockDebounceSamples = 3`).
   - Validate two-point calibration (1 m and 3 m) against raw un-clamped path-loss slopes (`1.2...5.0`), reject watch/auxiliary samples, cancel sampling if the primary iPhone disconnects, and enforce `<= 8.0 m` bounds and backward-compatible `ProximityConfig` decoding.
4. **macOS Agent UI, Location TCC & Dock Behavior**:
   - Because `AirLatchMac` sets `LSUIElement = true`, always invoke `AirLatchAppDelegate.shared?.prepareForSettingsWindow()` when opening normal windows or requesting Location authorization so macOS renders the real `AppIcon` in the Dock and allows `locationd` prompts (`requestAlwaysAuthorization()` + reduced-accuracy `startUpdatingLocation()`, `CLLocationManagerDelegate`, and System Settings fallback).
   - Restore `.accessory` activation policy when all normal main windows close (`MenuBarExtra` popovers and `CountdownHUDPanel` stay `.accessory`).
   - Wire `appDelegate.onWillTerminate` from `MenuBarExtra`'s `label:` view (instantiated at launch), not lazily inside the popover body.
   - Honor `notifyIPhoneOnLock` without emitting duplicate `autoLocked` events, preserve light-mode WCAG contrast tokens (`emeraldText`, `amberText`), VoiceOver labels + adjustable slider actions, `TimelineView` live countdown pills, and dynamic `CountdownHUDPanel` sizing.
5. **Versioning Discipline**:
   - Both `Apps/AirLatchMac/Info.plist` and `Apps/AirLatchiOS/Info.plist` must keep `CFBundleShortVersionString = $(MARKETING_VERSION)` and `CFBundleVersion = $(CURRENT_PROJECT_VERSION)`.
   - Both app targets run `Stamp Build Number from Git` before code signing to stamp `git rev-list --count HEAD` into `CFBundleVersion`.

---

## 3. Code & Documentation Standards

- **Swift 6 Strict Concurrency**: Keep `SWIFT_STRICT_CONCURRENCY = complete` warning-free across `AirLatchCore`, `AirLatchMac`, and `AirLatchiOS`. Isolate delegate callbacks cleanly (`nonisolated` -> `Task { @MainActor [weak self] in ... }` without capturing non-`Sendable` values).
- **Design System Consistency**: Every interactive control across `AirLatchMac` and `AirLatchiOS` views MUST use the shared primitives in `Apps/AirLatchMac/Views/Components/MacDesignSystem.swift` (`AirLatchMacSwitch`, `AirLatchMacToggleRow`, `AirLatchCleanSlider`, `AirLatchMacDropdownMenu`, `AirLatchMacInputField`, `AirLatchMacButtonStyle`, `AirLatchMacPill`, `.airLatchMacCard()`, `AirLatchHairline`) and `Apps/AirLatchiOS/Views/Components/IOSDesignSystem.swift` (`AirLatchIOSSwitch`, `AirLatchIOSButtonStyle`, `AirLatchIOSTilePressStyle`, `AirLatchIOSPill`, `.airLatchIOSCard()`). Do not drop raw SwiftUI `Picker`, `Toggle`, `Slider`, macOS `TextField`/`SecureField`, or unstyled action buttons directly into views; promote any new reusable control into `*DesignSystem.swift` first (enforced by `scripts/test_design_system.py`).
- **Avoid Crash Operators**: Do not introduce `try!` or unguarded force unwraps in app startup paths (`loadOrCreatePairingPayload`, Keychain, persistence).
- **English Repository Text**: Keep all tracked source files (`.swift`, `.py`), comments, commit messages, and documentation free of Han characters (`\p{Han}` == 0). Localized non-English UI and InfoPlist copy must live exclusively in Xcode String Catalogs (`*.xcstrings`).

---

## 4. Verification & Release Workflow

Run verification gates from the `AirLatch` repository root using `/opt/homebrew/bin/python3`:

```zsh
/opt/homebrew/bin/python3 -m unittest discover -s scripts -p "test_*.py" -v
/opt/homebrew/bin/python3 scripts/release_meta.py verify
cd Packages/AirLatchCore && swift test && cd ../..
xcodebuild -project AirLatch.xcodeproj -scheme AirLatchMac -configuration Debug -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO build
xcodebuild -project AirLatch.xcodeproj -scheme AirLatchiOS -configuration Debug -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO build
```

- Releases follow [CHANGELOG.md](CHANGELOG.md) and `.agents/skills/release/SKILL.md`: ensure concise user-facing notes exist under `## [X.Y.Z] - YYYY-MM-DD`, bump/verify via `scripts/release_meta.py`, and tag `vX.Y.Z` so `.github/workflows/release.yml` builds and publishes `AirLatch-vX.Y.Z-buildN-macos.dmg` with SHA-256 checksums.
- Keep `DESIGN.md` and `dist/` untracked and excluded from commits.
- Keep commits small, scoped, and clean; never commit personal filesystem paths, signing certificates, or Apple Developer Team/device identifiers.
