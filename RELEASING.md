# Releasing & Real-Device Testing Guide

This document covers code signing, macOS notarization, Sparkle update integration, Homebrew Cask publishing, and real-device integration verification.

## 1. Signing & Capabilities Checklist

### macOS (`AirLatchMac` — `app.sthfun.airlatch.mac`)
- Distributed outside the Mac App Store (uses `login.framework` immediate lock, global `CGEvent` input, and `CoreWLAN`).
- Enable **Hardened Runtime** (`ENABLE_HARDENED_RUNTIME = YES`) and **Keychain Sharing** (`keychain-access-groups` in [AirLatchMac.entitlements](Apps/AirLatchMac/AirLatchMac.entitlements)).
- Export with a **Developer ID Application** certificate and embedded provisioning profile so macOS Data Protection Keychain (`kSecUseDataProtectionKeychain = true`) avoids ACL prompts across updates.
- Unsigned local builds automatically fall back to Legacy Login Keychain on `errSecMissingEntitlement (-34018)`.

### iOS (`AirLatchiOS` — `app.sthfun.airlatch.ios`)
- Uses public APIs only (`bluetooth-peripheral` background mode, `LocalAuthentication`, `UserNotifications`, `AVFoundation`).
- Select your Apple Developer Team under Signing & Capabilities to run on a physical iPhone or distribute via TestFlight / App Store.

## 2. Notarized macOS Release Workflow

1. Store your App Store Connect API credentials once in Keychain:
   ```bash
   xcrun notarytool store-credentials "AirLatchNotary" \
     --apple-id "you@example.com" \
     --team-id "YOUR_TEAM_ID" \
     --password "app-specific-password"
   ```
2. Validate the release pipeline first with `--dry-run`:
   ```bash
   ./scripts/release-macos.sh --dry-run --version 0.1.0 --team-id YOUR_TEAM_ID
   ```
3. Build, sign, notarize, staple, and generate `.zip` / `.dmg` artifacts:
   ```bash
   ./scripts/release-macos.sh --version 0.1.0 --team-id YOUR_TEAM_ID --notary-profile AirLatchNotary
   ```
4. Upload `AirLatchMac-<version>.dmg` and `AirLatchMac-<version>.zip` to GitHub Releases and update `version` + `sha256` in [packaging/homebrew/airlatch.rb](packaging/homebrew/airlatch.rb).

## 3. Optional Sparkle 2 Auto-Update Setup (Release Builds)

When ready to distribute signed auto-updates:
1. Add `https://github.com/sparkle-project/Sparkle` as a package dependency to `AirLatchMac`.
2. Add `SUFeedURL` and `SUPublicEDKey` (from `generate_keys`) to [Apps/AirLatchMac/Info.plist](Apps/AirLatchMac/Info.plist).
3. Wire `SPUStandardUpdaterController` in `AirLatchMacApp` and add a **Check for Updates...** menu item in `MenuBarView`.
4. Generate `appcast.xml` with Sparkle's `generate_appcast` over the notarized `.zip` before publishing to GitHub Releases.

## 4. Real-Device Integration Testing Checklist

Run through these scenarios with a physical Mac + iPhone (and optional Apple Watch):

1. **Out-of-Band Pairing & Auth**:
   - Scan the QR code in `AirLatchMac` -> **Settings -> Devices** from `AirLatchiOS` (and test pasting `airlatch://pair?...`).
   - Confirm Mac connects automatically, passes HMAC-SHA256 verification, and starts plotting live 60-second RSSI samples.
2. **Calibration & Anti-Jitter (`lockOnly` mode)**:
   - Walk away with iPhone until smoothed RSSI crosses `lockThresholdRSSI`; confirm non-activating HUD countdown appears without stealing focus and locks Mac when timer reaches `0`.
   - Test brief RSSI dip recovery, keyboard/mouse activity suppression, active mic/camera call suppression, Trusted Wi-Fi pause (after granting Location permission), and HUD **Cancel** / **Pause 30m**.
3. **Manual Lock Anti-Bounce**:
   - Press `Ctrl+Cmd+Q` while iPhone stays on the desk; verify Mac enters `Waiting for Departure` and does **not** bounce-unlock until iPhone actually leaves and returns.
4. **Mode 2 (`autoUnlock`) & Failure Circuit Breaker**:
   - Save Mac password via `OpenDirectory` verification in **Settings -> Security & Permissions** and grant Accessibility.
   - Verify screen wakes, switches non-ASCII input source to ASCII, and unlocks on return.
   - Verify reboot FileVault behavior (first login after reboot requires manual entry).
5. **Mode 3 (`confirmOnIPhone`) & Background State Restoration**:
   - Lock iPhone and background `AirLatchiOS` (do not swipe-kill in App Switcher).
   - Approach Mac -> verify interactive notification arrives on iPhone (and mirrors to Apple Watch).
   - Verify **Unlock Mac** with default lock-screen authentication completes without foregrounding, **Ignore** suppresses repeat prompts for that approach, and **Require Face ID Every Time** triggers `LAContext` in foreground.
6. **Passive Apple Watch Multi-Device Policy**:
   - Add Apple Watch in **Settings -> Devices -> Scan Nearby Devices** under `anyPresent` (same Apple ID for stable IRK resolution).
   - Leave iPhone charging on desk while walking away wearing Watch (stays unlocked), then take Watch away alone after leaving iPhone elsewhere (verifies expected `anyPresent` vs `allRequired` behavior).
