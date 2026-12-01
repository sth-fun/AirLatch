# AirLatch User Guide

Welcome to **AirLatch** — a local-only Bluetooth Low Energy utility that locks your Mac when you walk away and unlocks (or prompts for confirmation) when you return to your desk.

---

## 1. Pairing Your Mac and iPhone

1. Launch **AirLatchMac**; look for the AirLatch icon in your macOS menu bar and open **Settings → Devices**.
2. Install and launch [**AirLatch** on the App Store](https://apps.apple.com/app/airlatch/id6840903618) (`iOS 17+`), then tap **Scan Mac QR Code** (or **Paste Pairing Link** if using Handoff/Universal Clipboard).
3. Keep both devices near each other. Once HMAC-SHA256 authentication completes, both apps display **Connected** along with your live estimated distance.

> All keys stay strictly inside each device's local Keychain and never sync via iCloud or touch external servers.

---

## 2. Unlock Modes (**Settings → General**)

| Mode | Behavior on Departure | Behavior on Return | Requirements |
| :--- | :--- | :--- | :--- |
| **Lock Only** (default) | Shows non-activating countdown HUD, then locks screen | Stays locked (unlock with Touch ID or Apple Watch) | Bluetooth |
| **Auto Unlock** | Locks screen cleanly | Wakes screen, switches to ASCII input, enters saved password | Bluetooth, Accessibility permission, Mac Login Password saved in **Security** |
| **Confirm on iPhone** | Locks screen cleanly | Sends encrypted prompt / notification to your iPhone to approve unlock | Bluetooth, Accessibility, Mac Login Password, iPhone Notifications |

> **FileVault note**: After a full Mac reboot with FileVault enabled, macOS always requires entering your password once manually before any software unlock can operate.

---

## 3. Auto-Lock Distance & Anti-Jitter (**Settings → Auto-Lock**)

- **Lock Distance Slider (`1.0 m – 8.0 m`, `0.1 m` increments)**: Adjusts when the departure countdown starts. Quick presets (`Close · 2 m`, `Standard · 3.5 m`, `Far · 6 m`) and **Use Current Spot** let you dial it in without guessing.
- **Countdown Grace Period (`3s – 30s`)**: Gives you a brief translucent HUD banner with **Cancel** and **Pause 30m** actions without stealing keyboard focus from active apps.
- **Activity & Call Guards**:
  - **Don't lock during calls or meetings**: Pauses auto-lock while any microphone or camera device is active.
  - **Don't lock while typing or moving mouse**: Resets departure countdown when local input was recently detected.
- **Safe Wi-Fi**: Add trusted SSIDs (such as home or office Wi-Fi) so AirLatch stays unlocked there regardless of Bluetooth distance.
  - *Why macOS asks for Location*: Apple restricts `CoreWLAN` Wi-Fi SSID names to apps with Location permission. AirLatch only uses this to check the active SSID name and never tracks or stores coordinates.
- **Advanced Two-Point Calibration**:
  1. Expand **Advanced Calibration & Fine-Tuning**.
  2. Hold your iPhone at **1.0 m** with clear line of sight and click **Sample 1 m**.
  3. Stand **3.0 m** away and click **Sample 3 m** to fit your room's BLE signal attenuation slope.
  4. Tune **Signal Smoothing** (`Relaxed`, `Balanced`, `Fast`) to trade noise immunity vs. walk-back speed.

---

## 4. Multi-Device Tracking (iPhone + Apple Watch / Accessory)

Under **Settings → Devices → Extra Devices**, scan for a paired **Apple Watch** or nearby BLE wearable to keep your Mac unlocked even if you leave your iPhone charging on your desk:
- **Stay unlocked if any device is near** (`anyPresent`)
- **Lock if any required device leaves** (`allRequired`)
- **Follow iPhone only** (`primaryOnly`)

---

## 5. Manual Lock Anti-Bounce

If you explicitly lock your Mac (`Ctrl+Cmd+Q` or **Lock Now** from iOS) while still sitting at your desk, AirLatch enters **Waiting for Departure** and will not auto-unlock immediately until you actually leave past the departure boundary and return.

---

## 6. Permissions & Diagnostics (**Settings → Security** & **About**)

- Check live status (`Allowed`, `Optional`, `Required`) for **Bluetooth**, **Accessibility**, **Location**, and **Notifications**.
- Open **Settings → About** and click **Copy Version** whenever filing a bug report so you have the exact `Version` and `Build` number ready.
