# Changelog

All notable changes to **AirLatch** are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.1] - 2026-12-01

### Added
- Full localization in English, Simplified Chinese, Traditional Chinese, and Japanese, with an in-app language picker on macOS.
- Built-in automatic and manual update checks in macOS About settings.
- Mac app setup guide on the iOS pairing screen for first-time users.

### Changed
- Renamed the macOS application bundle to **AirLatch.app**.
- Unified dropdown menus, input fields, and About settings layout across macOS.

### Fixed
- Prevented accidental auto-unlock attempts while your Mac is sleeping.
- Fixed status banner text wrapping on narrow macOS windows.
- Fixed various bugs and improved stability.

## [1.0.0] - 2026-11-30

### Added
- Automatic Mac screen lock when you walk away with your iPhone (or Apple Watch), with a floating countdown banner to cancel or pause for 30 minutes.
- Three security modes: **Lock Only**, **Auto Unlock**, and **Confirm on iPhone** with Face ID / Touch ID approval.
- Local Bluetooth LE pairing via QR code or pairing link — completely offline with end-to-end encryption and no accounts or cloud servers.
- Precision 1.0–8.0 m distance control with 1 m + 3 m room calibration, Safe Wi-Fi rules, active call & typing protection, and Apple Watch support.
- Native iOS companion app with live distance status, remote Lock / Unlock, 30-minute snooze, and background Bluetooth support.

### Fixed
- Fixed various bugs and improved stability.
