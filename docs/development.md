# Development & Releasing Guide

This guide covers prerequisites, local builds, automated tests, real-device verification, signing/notarization, and publishing releases for **AirLatch**.

---

## 1. Prerequisites

- **macOS 14+** with **Xcode 16+ / Swift 6** (matching SDK 14.0+ / iOS 17.0+)
- **Python 3** (`/opt/homebrew/bin/python3` recommended on Apple Silicon) for release metadata and changelog scripts
- Physical **Mac + iPhone** for Bluetooth LE and Keychain integration testing (the iOS Simulator does not support BLE Peripheral mode)

---

## 2. Local Build & Test Commands

Run from the `AirLatch` repository root:

```zsh
# 1. Core cryptography, Kalman filter, distance calibration & state-machine tests
cd Packages/AirLatchCore && swift test && cd ../..

# 2. Release script unit tests & manifest version check
/opt/homebrew/bin/python3 -m unittest discover -s scripts -p "test_*.py" -v
/opt/homebrew/bin/python3 scripts/release_meta.py verify

# 3. Unsigned macOS build (matches CI)
xcodebuild -project AirLatch.xcodeproj -scheme AirLatchMac -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO build

# 4. Unsigned iOS Simulator build (matches CI)
xcodebuild -project AirLatch.xcodeproj -scheme AirLatchiOS -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO build
```

For signed local device runs in Xcode, select your own Apple Developer Team (`DEVELOPMENT_TEAM`) under **Signing & Capabilities**. Never commit personal Team IDs, signing certificates, or device UDIDs into the repository.

---

## 3. Signing & Distribution Checklist

### macOS (`AirLatchMac` — `app.sthfun.airlatch.mac`)
- Distributed outside the Mac App Store (uses `login.framework` immediate lock, global `CGEvent` input, `AXIsProcessTrusted`, and `CoreWLAN`).
- Enable **Hardened Runtime** (`ENABLE_HARDENED_RUNTIME = YES`) and **Keychain Sharing** (`keychain-access-groups` in [AirLatchMac.entitlements](../Apps/AirLatchMac/AirLatchMac.entitlements)).
- Export with a **Developer ID Application** certificate so Gatekeeper trusts the binary and macOS Data Protection Keychain (`kSecUseDataProtectionKeychain = true`, when embedded with a matching Mac provisioning profile) persists items cleanly across app updates without repeated ACL prompts. Ad-hoc or profileless Developer ID builds automatically fall back to Login Keychain on `errSecMissingEntitlement (-34018)`.
- Automated Developer ID signing and notarization in [release.yml](../.github/workflows/release.yml) uses `APPLE_TEAM_ID`, `APPLE_DEVELOPER_ID_CERT_P12`, and `APPLE_DEVELOPER_ID_CERT_PASSWORD`, authenticating `xcrun notarytool` with the shared App Store Connect API Key (`ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY_BASE64`) or optional `APPLE_NOTARY_APPLE_ID` / `APPLE_NOTARY_PASSWORD` fallback (and optional `MAC_DEVELOPER_ID_PROFILE_BASE64` when Data Protection Keychain embedding is desired).

### iOS (`AirLatchiOS` — `app.sthfun.airlatch.ios`)
- Uses public APIs only (`bluetooth-peripheral` background mode, `LocalAuthentication`, `UserNotifications`, `AVFoundation`).
- Targets iPhone (`TARGETED_DEVICE_FAMILY = 1`), includes [Apps/AirLatchiOS/PrivacyInfo.xcprivacy](../Apps/AirLatchiOS/PrivacyInfo.xcprivacy) for `UserDefaults`, sets `ITSAppUsesNonExemptEncryption = false`, and exports alpha-free 1024 px `AppIcon` PNGs for App Store Connect validation.
- Distributed via Xcode on physical devices or Apple TestFlight / App Store Connect. Automated TestFlight uploads run in [release.yml](../.github/workflows/release.yml) when these repository secrets are configured:
  - **Manual Distribution Signing + API Upload (recommended)**: `ASC_ISSUER_ID`, `ASC_KEY_ID`, `ASC_PRIVATE_KEY_BASE64`, `IOS_DISTRIBUTION_P12_BASE64`, `IOS_DISTRIBUTION_P12_PASSWORD`, and `IOS_APPSTORE_PROFILE_BASE64`
  - **Cloud Signing Fallback (optional)**: `ASC_ISSUER_ID`, `ASC_KEY_ID`, `ASC_PRIVATE_KEY_BASE64`, and `APPLE_TEAM_ID` (requires an App Manager / Admin API key)

---

## 4. Notarized macOS Release Script

To build, sign, notarize, staple, and create `.zip` + `.dmg` artifacts locally:

1. Store App Store Connect notarization credentials once:
   ```zsh
   xcrun notarytool store-credentials "AirLatchNotary" \
     --apple-id "you@example.com" \
     --team-id "YOUR_TEAM_ID" \
     --password "app-specific-password"
   ```
2. Validate arguments with `--dry-run`:
   ```zsh
   ./scripts/release-macos.sh --dry-run --version 1.0.0 --team-id YOUR_TEAM_ID
   ```
3. Build, notarize, staple, and verify Gatekeeper acceptance:
   ```zsh
   ./scripts/release-macos.sh --version 1.0.0 --team-id YOUR_TEAM_ID --notary-profile AirLatchNotary
   ```
4. Update `version` (`"X.Y.Z,N"`) and `sha256` in [packaging/homebrew/airlatch.rb](../packaging/homebrew/airlatch.rb) after publishing assets (`AirLatch-vX.Y.Z-buildN-macos.dmg` and `.zip`).

Automated CI releases trigger on pushing `v*` tags (or manually via `workflow_dispatch`) via [release.yml](../.github/workflows/release.yml) and use [release_meta.py](../scripts/release_meta.py) + [extract_changelog.py](../scripts/extract_changelog.py) to stamp `build = git rev-list --count HEAD`, build macOS Release artifacts (Developer ID signed and notarized via App Store Connect API Key or Apple ID credentials when configured, ad-hoc fallback otherwise), optionally archive and upload `AirLatchiOS` to TestFlight when App Store Connect secrets are set, attach SHA-256 checksums, and publish the GitHub release.

---

## 5. Real-Device Integration Checklist

1. **Out-of-Band Pairing & Auth**: Scan QR / paste `airlatch://pair?...`; confirm HMAC-SHA256 verification succeeds and both devices show live estimated distance.
2. **Calibration & Anti-Jitter (`Lock Only`)**: Walk beyond threshold; confirm non-activating HUD appears without stealing focus and locks Mac cleanly. Test 1 m / 3 m two-point calibration, call/input guards, Safe Wi-Fi (after granting Location), and HUD **Cancel** / **Pause 30m**.
3. **Manual Lock Anti-Bounce**: Press `Ctrl+Cmd+Q` at your desk; verify AirLatch stays locked until your iPhone leaves and returns.
4. **Auto Unlock & Circuit Breaker**: Verify Accessibility prompt, display wake, ASCII input switch, password entry, FileVault post-reboot rule, and `lockOnly` downgrade after consecutive failures.
5. **Confirm on iPhone & Background Restoration**: Background `AirLatchiOS` and lock screen; approach Mac, verify notification arrives, and verify both silent notification unlock and `Require Face ID / Touch ID Every Time` gating.
6. **Multi-Device Policy**: Pair an Apple Watch under **Extra Devices** and validate `anyPresent` vs `allRequired` departure transitions.
