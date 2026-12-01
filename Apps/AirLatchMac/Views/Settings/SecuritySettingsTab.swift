import AirLatchProtocol
import Pow
import SwiftUI

struct SecuritySettingsTab: View {
    let controller: AirLatchMacController
    @Environment(\.colorScheme) private var colorScheme
    @State private var passwordInput = ""
    @State private var isEditingPassword = false
    @State private var isVerifyingPassword = false
    @State private var passwordShakeCount = 0
    @State private var passwordFeedback: (message: String, isError: Bool)?

    var body: some View {
        let palette = AirLatchMacPalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Mac Login Password")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.text)

                Text(passwordContextCaption)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)

                if controller.hasStoredMacPassword && !isEditingPassword {
                    HStack {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(palette.emeraldText)
                            Text("Password saved privately on this Mac")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.emeraldText)
                        }

                        Spacer()

                        HStack(spacing: 8) {
                            Button("Change") {
                                isEditingPassword = true
                                passwordFeedback = nil
                            }
                            .buttonStyle(AirLatchMacButtonStyle(variant: .neutral))

                            Button("Remove", role: .destructive) {
                                controller.clearMacPassword()
                                isEditingPassword = false
                                passwordFeedback = (String(localized: "Saved password removed."), false)
                            }
                            .buttonStyle(AirLatchMacButtonStyle(variant: .danger))
                        }
                    }
                    .padding(.top, 2)
                } else {
                    HStack(spacing: 8) {
                        SecureField("", text: $passwordInput, prompt: Text("Enter Mac login password"))
                            .labelsHidden()
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.text)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(palette.controlBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: 1)
                            )
                            .onSubmit {
                                savePassword()
                            }

                        Button(isVerifyingPassword ? String(localized: "Saving...") : String(localized: "Save")) {
                            savePassword()
                        }
                        .disabled(passwordInput.isEmpty || isVerifyingPassword)
                        .buttonStyle(AirLatchMacButtonStyle(variant: .primary))

                        if controller.hasStoredMacPassword {
                            Button("Cancel") {
                                passwordInput = ""
                                isEditingPassword = false
                                passwordFeedback = nil
                            }
                            .buttonStyle(AirLatchMacButtonStyle(variant: .neutral))
                        }
                    }
                    .changeEffect(.shake(rate: .fast), value: passwordShakeCount)
                }

                if let passwordFeedback {
                    Text(passwordFeedback.message)
                        .font(.system(size: 11.5))
                        .foregroundStyle(passwordFeedback.isError ? palette.rose : palette.emeraldText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("Stored only in this Mac's Keychain — never synced to iCloud. After restarting with FileVault enabled, macOS still requires typing your password once manually.")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.subtle)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            .padding(14)
            .airLatchMacCard()

            VStack(spacing: 0) {
                permissionRow(
                    title: String(localized: "Bluetooth"),
                    detail: String(localized: "Required to measure how close your iPhone is."),
                    granted: controller.permissions.bluetooth == .authorized,
                    isOptional: false,
                    palette: palette
                ) {
                    Button("Open Settings") {
                        controller.systemBridge.openSystemSettings(.bluetooth)
                    }
                    .buttonStyle(AirLatchMacButtonStyle(variant: .neutral, compact: true))
                }

                AirLatchHairline()

                permissionRow(
                    title: String(localized: "Accessibility"),
                    detail: String(localized: "Lets AirLatch enter your saved password on the lock screen."),
                    granted: controller.permissions.accessibility,
                    isOptional: controller.config.unlockMode == .lockOnly,
                    palette: palette
                ) {
                    if !controller.permissions.accessibility {
                        Button("Allow") {
                            controller.systemBridge.promptForAccessibilityPermission()
                        }
                        .buttonStyle(AirLatchMacButtonStyle(variant: .primary, compact: true))
                    } else {
                        Button("Open Settings") {
                            controller.systemBridge.openSystemSettings(.accessibility)
                        }
                        .buttonStyle(AirLatchMacButtonStyle(variant: .neutral, compact: true))
                    }
                }

                AirLatchHairline()

                permissionRow(
                    title: String(localized: "Location"),
                    detail: String(localized: "Only for Safe Wi-Fi (pausing auto-lock at home). macOS requires it to read Wi-Fi names — never tracks location."),
                    granted: controller.permissions.location == .authorized,
                    isOptional: controller.config.trustedWiFiSSIDs.isEmpty,
                    palette: palette
                ) {
                    if controller.permissions.location == .notDetermined {
                        Button("Allow") {
                            controller.systemBridge.requestLocationPermission()
                        }
                        .buttonStyle(AirLatchMacButtonStyle(variant: .primary, compact: true))
                    } else {
                        Button("Open Settings") {
                            controller.systemBridge.openSystemSettings(.location)
                        }
                        .buttonStyle(AirLatchMacButtonStyle(variant: .neutral, compact: true))
                    }
                }

                AirLatchHairline()

                permissionRow(
                    title: String(localized: "Notifications"),
                    detail: String(localized: "Alerts you if automatic unlock fails or needs attention."),
                    granted: controller.permissions.notifications == .authorized,
                    isOptional: true,
                    palette: palette
                ) {
                    if controller.permissions.notifications == .notDetermined {
                        Button("Allow") {
                            Task {
                                _ = await controller.systemBridge.requestNotificationPermission()
                                await controller.refreshDiagnostics()
                            }
                        }
                        .buttonStyle(AirLatchMacButtonStyle(variant: .neutral, compact: true))
                    } else {
                        Button("Open Settings") {
                            controller.systemBridge.openSystemSettings(.notifications)
                        }
                        .buttonStyle(AirLatchMacButtonStyle(variant: .neutral, compact: true))
                    }
                }
            }
            .airLatchMacCard()
        }
    }

    private var passwordContextCaption: String {
        switch controller.config.unlockMode {
        case .lockOnly:
            return String(localized: "Optional in Lock Only mode. Needed only for Auto Unlock, Confirm on iPhone, or Remote Unlock.")
        case .autoUnlock, .confirmOnIPhone:
            return String(localized: "Stored locally in this Mac's Keychain so AirLatch can enter your password on the lock screen.")
        }
    }

    private func permissionRow<Action: View>(
        title: String,
        detail: String,
        granted: Bool,
        isOptional: Bool,
        palette: AirLatchMacPalette,
        @ViewBuilder action: () -> Action
    ) -> some View {
        let tone: AirLatchMacPillTone = granted ? .green : (isOptional ? .muted : .amber)
        let badgeText = granted
            ? String(localized: "Allowed")
            : (isOptional ? String(localized: "Optional") : String(localized: "Required"))

        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.text)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                AirLatchMacPill(text: badgeText, tone: tone)
                action()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func savePassword() {
        let candidate = passwordInput
        guard !isVerifyingPassword, !candidate.isEmpty else { return }
        isVerifyingPassword = true
        passwordFeedback = nil
        Task {
            do {
                try await controller.verifyAndSaveMacPassword(candidate)
                passwordInput = ""
                isEditingPassword = false
                passwordFeedback = (String(localized: "Password verified and saved locally."), false)
            } catch {
                passwordShakeCount += 1
                passwordFeedback = (error.localizedDescription, true)
            }
            isVerifyingPassword = false
        }
    }
}
