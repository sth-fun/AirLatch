import AirLatchProtocol
import SwiftUI

struct GeneralSettingsTab: View {
    let controller: AirLatchMacController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = AirLatchMacPalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 18) {
            VStack(spacing: 0) {
                AirLatchMacToggleRow(
                    title: "Enable AirLatch",
                    subtitle: "Automatically lock this Mac when your iPhone walks away",
                    isOn: Binding(
                        get: { controller.config.isEnabled },
                        set: { controller.setMonitoringEnabled($0) }
                    )
                )

                AirLatchHairline()

                AirLatchMacToggleRow(
                    title: "Start at login",
                    subtitle: "Launch silently in the Menu Bar whenever you sign in",
                    isOn: Binding(
                        get: { controller.isLaunchAtLoginEnabled },
                        set: { controller.setLaunchAtLogin($0) }
                    )
                )
            }
            .airLatchMacCard()

            VStack(alignment: .leading, spacing: 8) {
                settingsSectionLabel("When Returning", palette: palette)

                HStack(spacing: 10) {
                    ForEach([UnlockMode.lockOnly, .autoUnlock, .confirmOnIPhone], id: \.self) { mode in
                        modeCard(mode, palette: palette)
                    }
                }

                if controller.config.unlockMode != .lockOnly
                    && (!controller.hasStoredMacPassword || !controller.permissions.accessibility) {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.amberText)

                        Text("Requires your Mac login password and Accessibility permission.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.muted)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer()

                        Button("Set Up Unlock...") {
                            controller.selectedSettingsTab = .security
                        }
                        .buttonStyle(AirLatchMacButtonStyle(variant: .amber, compact: true))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(palette.amber.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(palette.amber.opacity(0.30), lineWidth: 1)
                    )
                    .padding(.top, 2)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                settingsSectionLabel("When Locking", palette: palette)

                VStack(spacing: 0) {
                    AirLatchMacToggleRow(
                        title: "Notify my iPhone",
                        subtitle: "Send a brief alert after your Mac auto-locks",
                        isOn: Binding(
                            get: { controller.config.notifyIPhoneOnLock },
                            set: { value in controller.updateConfig { $0.notifyIPhoneOnLock = value } }
                        )
                    )

                    AirLatchHairline()

                    AirLatchMacToggleRow(
                        title: "Pause music and video",
                        subtitle: "Pause playback cleanly before locking",
                        isOn: Binding(
                            get: { controller.config.pauseMediaOnLock },
                            set: { value in controller.updateConfig { $0.pauseMediaOnLock = value } }
                        )
                    )

                    AirLatchHairline()

                    AirLatchMacToggleRow(
                        title: "Mute Mac sound",
                        subtitle: "Silence speakers when leaving your desk",
                        isOn: Binding(
                            get: { controller.config.muteAudioOnLock },
                            set: { value in controller.updateConfig { $0.muteAudioOnLock = value } }
                        )
                    )
                }
                .airLatchMacCard()
            }
        }
    }

    private func modeCard(_ mode: UnlockMode, palette: AirLatchMacPalette) -> some View {
        let isSelected = controller.config.unlockMode == mode

        return Button {
            controller.setUnlockMode(mode)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(modeTitle(mode))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.text)

                Text(modeDescription(mode))
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(12)
            .background(
                isSelected ? palette.emerald.opacity(0.14) : palette.controlBackground,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? palette.emerald : palette.hairline,
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private func modeTitle(_ mode: UnlockMode) -> String {
        switch mode {
        case .lockOnly: return "Lock Only"
        case .autoUnlock: return "Auto Unlock"
        case .confirmOnIPhone: return "Confirm on iPhone"
        }
    }

    private func modeDescription(_ mode: UnlockMode) -> String {
        switch mode {
        case .lockOnly: return "Unlock manually with Touch ID or password."
        case .autoUnlock: return "Wakes & unlocks automatically at desk."
        case .confirmOnIPhone: return "Asks for quick tap on your iPhone."
        }
    }
}
