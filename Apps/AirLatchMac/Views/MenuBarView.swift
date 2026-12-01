import AirLatchProtocol
import AirLatchProximity
import AppKit
import Pow
import SwiftUI

/// Menu bar Control-Center-style popover matching the AirLatch translucent prototype.
struct MenuBarView: View {
    let controller: AirLatchMacController
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @State private var sliderPreviewMeters: Double?

    private var displayedLockDistanceMeters: Double {
        sliderPreviewMeters ?? controller.config.lockDistanceMeters
    }

    var body: some View {
        let palette = AirLatchMacPalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 12) {
            headerSection(palette: palette)

            if !controller.config.isEnabled {
                disabledCard(palette: palette)
            } else if !controller.hasPairedIPhone {
                unpairedCard(palette: palette)
            } else {
                pairedHeroCard(palette: palette)
                extraDevicesSection(palette: palette)
                quickActionsSection(palette: palette)
                unlockModeRow(palette: palette)
            }

            if let errorBanner = controller.lastErrorBanner {
                errorBannerView(errorBanner, palette: palette)
            }

            AirLatchHairline()
                .padding(.top, 2)
            footerSection(palette: palette)
        }
        .padding(16)
        .frame(width: 336)
        .background(palette.popoverBackground.opacity(palette.isDark ? 0.94 : 0.92))
    }

    // MARK: - Header

    private func headerSection(palette: AirLatchMacPalette) -> some View {
        HStack(spacing: 9) {
            Image("BrandMark")
                .resizable()
                .interpolation(.high)
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))

            Text("AirLatch")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.text)

            Spacer()

            AirLatchMacSwitch(
                isOn: Binding(
                    get: { controller.config.isEnabled },
                    set: { controller.setMonitoringEnabled($0) }
                ),
                accessibilityLabel: String(localized: "Enable AirLatch")
            )
        }
    }

    // MARK: - Empty / Disabled States

    private func disabledCard(palette: AirLatchMacPalette) -> some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(palette.controlBackground)
                Image(systemName: "lock.slash")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(palette.muted)
            }
            .frame(width: 36, height: 36)

            Text("Auto-lock is off")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.text)

            Text("Turn on the switch above to lock this Mac when you walk away.")
                .font(.system(size: 12))
                .foregroundStyle(palette.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .padding(.horizontal, 14)
        .airLatchMacCard()
    }

    private func unpairedCard(palette: AirLatchMacPalette) -> some View {
        VStack(spacing: 10) {
            Image("BrandMark")
                .resizable()
                .interpolation(.high)
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            Text("No iPhone paired")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.text)

            Text("Scan the QR code in Devices to link your iPhone locally over Bluetooth.")
                .font(.system(size: 12))
                .foregroundStyle(palette.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if case .bluetoothUnavailable(let detail) = controller.bluetooth.connectionState {
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.rose)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else if controller.bluetooth.connectionState == .connecting
                || controller.bluetooth.connectionState == .authenticating {
                Text("Connecting to your iPhone...")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.muted)
            }

            Button("Pair iPhone...") {
                openSettings(tab: .devices)
            }
            .buttonStyle(AirLatchMacButtonStyle(variant: .primary))
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .padding(.horizontal, 14)
        .airLatchMacCard()
    }

    // MARK: - Paired Hero Card

    private func pairedHeroCard(palette: AirLatchMacPalette) -> some View {
        let dotColor = statusDotColor(palette: palette)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)

                Text(controller.primaryIPhone?.name ?? "iPhone")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)

                Spacer()

                statusPill
            }

            HStack(alignment: .firstTextBaseline) {
                if let meters = controller.representativeEstimatedDistanceMeters {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(ProximityDistanceEstimator.formatMeters(meters))
                            .font(.system(size: 22, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.text)
                            .contentTransition(.numericText())

                        Text("away")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                    }
                } else {
                    Text("Waiting for signal")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                }

                Spacer()

                Text("Lock past \(ProximityDistanceEstimator.formatMeters(displayedLockDistanceMeters))")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                    .monospacedDigit()
            }

            AirLatchHairline()

            VStack(alignment: .leading, spacing: 10) {
                AirLatchCleanSlider(
                    value: Binding(
                        get: { min(max(displayedLockDistanceMeters, 1.0), 8.0) },
                        set: { sliderPreviewMeters = $0 }
                    ),
                    range: 1.0...8.0,
                    step: 0.1,
                    onEditingEnded: { finalMeters in
                        sliderPreviewMeters = nil
                        controller.setAwayLockDistanceMeters(finalMeters)
                    }
                )

                HStack(spacing: 6) {
                    lockPresetButton(String(localized: "Close"), meters: 2.0)
                    lockPresetButton(String(localized: "Standard"), meters: 3.5)
                    lockPresetButton(String(localized: "Far"), meters: 6.0)
                }
            }
        }
        .padding(14)
        .airLatchMacCard()
        .changeEffect(.shine, value: controller.isCompanionAuthenticated, isEnabled: controller.isCompanionAuthenticated)
    }

    private func lockPresetButton(_ title: String, meters: Double) -> some View {
        let isSelected = abs(displayedLockDistanceMeters - meters) < 0.06
        return Button {
            sliderPreviewMeters = nil
            controller.setAwayLockDistanceMeters(meters)
        } label: {
            Text(title)
        }
        .buttonStyle(AirLatchMacButtonStyle(variant: isSelected ? .primary : .neutral, fullWidth: true))
    }

    @ViewBuilder
    private func extraDevicesSection(palette: AirLatchMacPalette) -> some View {
        let auxSnapshots = controller.deviceSnapshots.filter { $0.role == .passiveAuxiliary }
        if !auxSnapshots.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("EXTRA DEVICES")
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(palette.muted)
                    .padding(.horizontal, 2)

                ForEach(auxSnapshots) { snapshot in
                    HStack(spacing: 8) {
                        Image(systemName: "applewatch")
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.muted)
                        Text(snapshot.name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                        Spacer()
                        if let meters = snapshot.estimatedDistanceMeters {
                            Text(ProximityDistanceEstimator.formatMeters(meters))
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(palette.muted)
                        } else {
                            Text(snapshot.isEnabled ? String(localized: "Offline") : String(localized: "Off"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.subtle)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .airLatchMacCard(cornerRadius: 10)
                }
            }
        }
    }

    // MARK: - Quick Actions & Return Mode

    private func quickActionsSection(palette: AirLatchMacPalette) -> some View {
        HStack(spacing: 8) {
            Button {
                controller.lockNow()
            } label: {
                Label("Lock Now", systemImage: "lock")
            }
            .buttonStyle(AirLatchMacButtonStyle(variant: .neutral, fullWidth: true))

            if case .paused = controller.state {
                Button {
                    controller.resumeMonitoring()
                } label: {
                    Label("Resume", systemImage: "play.fill")
                }
                .buttonStyle(AirLatchMacButtonStyle(variant: .primary, fullWidth: true))
            } else {
                Menu {
                    Button("For 30 Minutes") {
                        controller.pause(minutes: 30)
                    }
                    Button("For 1 Hour") {
                        controller.pause(minutes: 60)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "pause")
                        Text("Pause")
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(palette.muted)
                    }
                }
                .menuStyle(.button)
                .buttonStyle(AirLatchMacButtonStyle(variant: .neutral, fullWidth: true))
                .menuIndicator(.hidden)
            }
        }
    }

    @ViewBuilder
    private func unlockModeRow(palette: AirLatchMacPalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("When Returning")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)

                Spacer()

                Menu {
                    ForEach([UnlockMode.lockOnly, .autoUnlock, .confirmOnIPhone], id: \.self) { mode in
                        Button {
                            controller.setUnlockMode(mode)
                            if mode != .lockOnly && (!controller.hasStoredMacPassword || !controller.permissions.accessibility) {
                                openSettings(tab: .security)
                            }
                        } label: {
                            HStack {
                                Text(modeTitle(mode))
                                if controller.config.unlockMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(modeTitle(controller.config.unlockMode))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.text)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(palette.muted)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(palette.controlBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .airLatchMacCard()

            if controller.config.unlockMode != .lockOnly
                && (!controller.hasStoredMacPassword || !controller.permissions.accessibility) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.amberText)

                    Text("Finish unlock setup")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.muted)

                    Spacer()

                    Button("Set Up") {
                        openSettings(tab: .security)
                    }
                    .buttonStyle(AirLatchMacButtonStyle(variant: .amber, compact: true))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(palette.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.amber.opacity(0.30), lineWidth: 1)
                )
            }
        }
    }

    private func errorBannerView(_ errorBanner: String, palette: AirLatchMacPalette) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(errorBanner)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.rose)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Button("Open Security") {
                    openSettings(tab: .security)
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.emeraldText)
                .buttonStyle(.plain)
            }
            Spacer(minLength: 4)
            Button {
                controller.dismissErrorBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.muted)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.rose.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.rose.opacity(0.28), lineWidth: 1)
        )
    }

    private func footerSection(palette: AirLatchMacPalette) -> some View {
        HStack {
            Button {
                openSettings(tab: controller.selectedSettingsTab)
            } label: {
                HStack(spacing: 6) {
                    Text("Settings...")
                    if controller.updater.hasUpdateBadge {
                        Circle()
                            .fill(palette.rose)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                    }
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(palette.emeraldText)

            Spacer()

            Button("Quit") {
                controller.shutdown()
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.muted)
        }
    }

    // MARK: - Status Helpers

    @ViewBuilder
    private var statusPill: some View {
        switch controller.state {
        case .paused(let until) where until != nil:
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let info = statusPillPresentation(at: context.date)
                AirLatchMacPill(text: info.text, tone: info.tone)
            }
        case .awayPending:
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let info = statusPillPresentation(at: context.date)
                AirLatchMacPill(text: info.text, tone: info.tone)
            }
        default:
            let info = statusPillPresentation(at: .now)
            AirLatchMacPill(text: info.text, tone: info.tone)
        }
    }

    private func statusPillPresentation(at now: Date) -> (text: String, tone: AirLatchMacPillTone) {
        switch controller.state {
        case .disabled:
            return (String(localized: "Off"), .muted)
        case .paused(let until):
            if let until {
                let remainingMinutes = max(1, Int(ceil(until.timeIntervalSince(now) / 60)))
                return (String(localized: "Paused · \(remainingMinutes)m"), .sky)
            }
            return (String(localized: "Paused"), .sky)
        case .trustedNetwork:
            return (String(localized: "Safe Wi-Fi"), .sky)
        case .awayPending(_, let lockAt):
            let remaining = max(0, Int(ceil(lockAt.timeIntervalSince(now))))
            return (String(localized: "Locking in \(remaining)s"), .amber)
        case .awayLocked, .manualLockedWaitDeparture:
            return (String(localized: "Locked"), .amber)
        case .awaitingIPhoneConfirm:
            return (String(localized: "Confirm on iPhone"), .amber)
        case .present:
            return controller.isCompanionAuthenticated
                ? (String(localized: "Connected"), .green)
                : (String(localized: "Offline"), .muted)
        }
    }

    private func statusDotColor(palette: AirLatchMacPalette) -> Color {
        switch controller.state {
        case .awayPending, .awayLocked, .manualLockedWaitDeparture, .awaitingIPhoneConfirm:
            return palette.amber
        case .disabled:
            return palette.subtle
        default:
            return controller.isCompanionAuthenticated ? palette.emerald : palette.subtle
        }
    }

    private func modeTitle(_ mode: UnlockMode) -> String {
        switch mode {
        case .lockOnly: return String(localized: "Lock Only")
        case .autoUnlock: return String(localized: "Auto Unlock")
        case .confirmOnIPhone: return String(localized: "Confirm on iPhone")
        }
    }

    private func openSettings(tab: MacSettingsTab) {
        controller.selectedSettingsTab = tab
        AirLatchAppDelegate.shared?.prepareForSettingsWindow()
        openWindow(id: "settings")
    }
}
