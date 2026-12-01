<div align="center">

<img src="Apps/AirLatchMac/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" alt="AirLatch Logo" width="84" height="84" />

# AirLatch

**A zero-cloud, native Bluetooth LE proximity lock & unlock utility for macOS and iOS.**

Built with **Swift 6**, **SwiftUI**, **CoreBluetooth**, and **ChaCha20-Poly1305** — keeping every key, distance signal, and lock/unlock action completely local.

[![CI](https://github.com/sth-fun/AirLatch/actions/workflows/ci.yml/badge.svg)](https://github.com/sth-fun/AirLatch/actions/workflows/ci.yml)
[![Release](https://github.com/sth-fun/AirLatch/actions/workflows/release.yml/badge.svg)](https://github.com/sth-fun/AirLatch/releases)
[![App Store](https://img.shields.io/badge/App_Store-iOS_17%2B-0D96F6.svg)](https://apps.apple.com/app/airlatch/id6840903618)
[![License: MIT](https://img.shields.io/badge/License-MIT-10B981.svg)](LICENSE)
[![Platform: macOS 14+ & iOS 17+](https://img.shields.io/badge/Platform-macOS_14%2B_%7C_iOS_17%2B-0F172A.svg)](https://github.com/sth-fun/AirLatch/releases)
[![Stack: Swift 6 · SwiftUI · CoreBluetooth](https://img.shields.io/badge/Stack-Swift_6_%C2%B7_SwiftUI_%C2%B7_BLE-0284C7.svg)](docs/architecture.md)

[Overview](#overview) · [Highlights](#highlights) · [Installation](#installation) · [Documentation](#documentation) · [Security](#security) · [Roadmap](#roadmap) · [Contributing](#contributing)

<br />

<img src="docs/assets/hero-showcase.png" alt="AirLatch macOS menu bar popover, countdown HUD, and iOS companion showcase" width="880" />

</div>

---

## Overview

**AirLatch** automatically locks your Mac when you step away with your iPhone (or Apple Watch) and unlocks—or prompts for confirmation on your iPhone—when you walk back to your desk.

- **100% Local & Zero-Cloud**: Out-of-band QR/`airlatch://pair` pairing, HMAC-SHA256 handshake authentication, and ChaCha20-Poly1305 encrypted GATT messages run strictly over local Bluetooth LE and device Keychains.
- **Anti-Jitter Distance Engine**: Combines a 3-point sliding median stage, a Kalman RSSI filter with walk-back approach boost, dual-threshold hysteresis (`>= 6 dBm`), and guided 1 m + 3 m room-slope calibration.
- **Calm macOS & iOS Design**: Translucent menu bar control popover, non-activating floating countdown HUD, modular 5-tab Settings (`General`, `Devices`, `Auto-Lock`, `Security`, `About`), and iOS background BLE State Restoration.

<p align="center">
  <img src="docs/assets/macos-overview.png" alt="AirLatch macOS menu bar, 5-tab Settings, and floating countdown HUD" width="880" />
</p>

---

## Highlights

- **Three Progressive Security Modes**:
  - `Lock Only` (default): Locks automatically when you walk away; unlock via Touch ID or password without storing credentials.
  - `Auto Unlock`: Wakes display, switches to an ASCII keyboard source, and enters your OpenDirectory-verified Mac password stored privately in Keychain.
  - `Confirm on iPhone`: Pushes an encrypted `unlockRequest` notification to your iPhone with optional per-unlock Face ID / Touch ID gating.
- **Smart Anti-False-Lock Guards**: Skips locking during active microphone/camera calls, active keyboard/mouse input, Safe Wi-Fi networks, sleep/wake transitions, and manual-lock cooldowns (`Waiting for Departure`).
- **Fine Distance Control**: Precision `1.0 m – 8.0 m` slider (`0.1 m` step), instant `Close` / `Standard` / `Far` presets, and two-point calibration (`1 m` reference + `3 m` path-loss exponent).
- **Multi-Device Support**: Track your primary iPhone alongside a passive Apple Watch or trusted BLE accessory using `anyPresent`, `allRequired`, or `primaryOnly` policies.

---

## Installation

### macOS (`AirLatchMac`, macOS 14.0+)

Download the latest notarized disk image from [**GitHub Releases**](https://github.com/sth-fun/AirLatch/releases):

| Artifact | Format | Notes |
| :--- | :--- | :--- |
| `AirLatch-v<version>-build<N>-macos.dmg` | Disk Image | Drag **AirLatchMac.app** to **Applications** |

Verify the download checksum in Terminal:

```zsh
shasum -a 256 AirLatch-v*-macos.dmg
```

### iOS Companion (`AirLatchiOS`, iOS 17.0+)

[**Download AirLatch on the App Store**](https://apps.apple.com/app/airlatch/id6840903618) on your iPhone, then install `AirLatchMac` above on your Mac to pair via QR code.

### Building from Source

Requires **Xcode 16+ / Swift 6** on macOS:

```zsh
# Run core cryptography, filter, and state-machine tests
cd Packages/AirLatchCore && swift test && cd ../..

# Build macOS app
xcodebuild -project AirLatch.xcodeproj -scheme AirLatchMac -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO build

# Build & install iOS companion via Xcode by selecting your Apple Developer Team on AirLatchiOS
xcodebuild -project AirLatch.xcodeproj -scheme AirLatchiOS -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO build
```

---

## Documentation

| Guide | Contents |
| :--- | :--- |
| [**User Guide**](docs/user-guide.md) | Pairing, unlock modes, 1 m + 3 m calibration, Safe Wi-Fi, multi-device policies, and troubleshooting |
| [**Architecture**](docs/architecture.md) | Shared `AirLatchCore` layout, BLE/GATT protocol, crypto framing, filter & state machine |
| [**Development & Releasing**](docs/development.md) | Prerequisites, test suite, real-device checklist, signing/notarization, and automated releases |
| [**Agent Guide**](AGENTS.md) | Module boundaries, critical technical invariants, and verification standards |
| [**Changelog**](CHANGELOG.md) | Version history and notable changes |

---

## Security

- Auditable cryptography and protocol primitives isolated in [Packages/AirLatchCore](Packages/AirLatchCore).
- Device pairing secrets use `AfterFirstUnlockThisDeviceOnly` and `kSecAttrSynchronizable = false`.
- Mac unlock credentials prefer macOS Data Protection Keychain (`kSecUseDataProtectionKeychain`) on signed builds and include an automatic failure circuit breaker downgrading to `Lock Only` after consecutive failures.

---

## Roadmap

- **Multiple Paired Macs**: Pair and control multiple Macs (such as home and office machines) from a single AirLatch iOS app with isolated per-Mac keys and quick switching.
- **Native watchOS Companion & Widgets**: Standalone Apple Watch companion app plus iOS Lock Screen and Control Center widgets for one-tap remote lock, unlock approval, and live distance status.
- **Lock & Unlock Automations**: Optional media pause, audio mute, and Apple Shortcuts triggers when stepping away or returning to your desk.
- **Localization & In-App Updates**: Multi-language UI localization across macOS and iOS alongside signed in-app update notifications on macOS.

---

## Contributing

Bug reports, feature requests, and pull requests are welcome:

- **Issues**: [Open an issue](https://github.com/sth-fun/AirLatch/issues/new) and include exact version details via **Settings → About → Copy Version**.
- **Pull Requests**: Follow the testing, architecture invariants, and changelog conventions in [docs/development.md](docs/development.md) and [AGENTS.md](AGENTS.md).

---

## License

Licensed under the [MIT License](LICENSE). Copyright © 2026 AirLatch Contributors.
