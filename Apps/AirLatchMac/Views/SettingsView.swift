import AirLatchProtocol
import AirLatchProximity
import AppKit
import CoreImage.CIFilterBuiltins
import Luminare
import Pow
import SwiftUI

/// Translucent Luminare settings window styled to match the AirLatch macOS prototype.
struct SettingsView: View {
    let controller: AirLatchMacController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = AirLatchMacPalette(colorScheme: colorScheme)

        LuminareView {
            LuminareDividedStack(.horizontal) {
                sidebar(palette: palette)
                detailPane(palette: palette)
            }
        }
        .luminareTint(overridingWith: palette.emerald)
        .luminareBackground()
        .frame(minWidth: 740, minHeight: 540)
        .ignoresSafeArea()
        .task {
            await controller.refreshDiagnostics()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                await controller.refreshDiagnostics()
            }
        }
    }

    private func sidebar(palette: AirLatchMacPalette) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
                .frame(height: 36)

            HStack(spacing: 10) {
                Image("BrandMark")
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 7.5, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    Text("AirLatch")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.text)
                    Text(sidebarStatusText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .airLatchMacCard()

            VStack(spacing: 4) {
                ForEach(MacSettingsTab.allCases) { tab in
                    SidebarNavButton(
                        tab: tab,
                        isSelected: controller.selectedSettingsTab == tab,
                        palette: palette
                    ) {
                        controller.selectedSettingsTab = tab
                    }
                }
            }

            Spacer()
        }
        .padding(.horizontal, 14)
        .frame(width: 210)
        .frame(maxHeight: .infinity)
        .background(palette.sidebarBackground.opacity(palette.isDark ? 0.88 : 0.90))
    }

    private func detailPane(palette: AirLatchMacPalette) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(controller.selectedSettingsTab.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.text)
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 12)

            AirLatchHairline()
                .padding(.horizontal, 24)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch controller.selectedSettingsTab {
                    case .general:
                        GeneralSettingsTab(controller: controller)
                    case .devices:
                        DevicesSettingsTab(controller: controller)
                    case .thresholds:
                        DistanceRulesSettingsTab(controller: controller)
                    case .security:
                        SecurityPermissionsSettingsTab(controller: controller)
                    case .about:
                        AboutSettingsTab()
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.windowBackground.opacity(palette.isDark ? 0.90 : 0.94))
    }

    private var sidebarStatusText: String {
        guard controller.config.isEnabled else { return "Off" }
        guard controller.hasPairedIPhone else { return "Not Paired" }
        if controller.isCompanionAuthenticated,
           let meters = controller.representativeEstimatedDistanceMeters {
            return "Connected · \(ProximityDistanceEstimator.formatMeters(meters))"
        }
        return controller.isCompanionAuthenticated ? "Connected" : "Waiting for iPhone"
    }
}

private struct SidebarNavButton: View {
    let tab: MacSettingsTab
    let isSelected: Bool
    let palette: AirLatchMacPalette
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
                    .frame(width: 18)
                Text(tab.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                Spacer()
            }
            .foregroundStyle(isSelected ? palette.text : palette.muted)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                isSelected
                    ? palette.controlBackground
                    : (isHovering ? palette.controlBackground.opacity(0.45) : Color.clear),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

private func sectionLabel(_ title: String, palette: AirLatchMacPalette) -> some View {
    Text(title.uppercased())
        .font(.system(size: 11, weight: .semibold))
        .tracking(0.5)
        .foregroundStyle(palette.muted)
        .padding(.horizontal, 4)
}

// MARK: - General Tab

private struct GeneralSettingsTab: View {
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
                sectionLabel("When Returning", palette: palette)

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
                sectionLabel("When Locking", palette: palette)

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

// MARK: - Devices Tab

private struct DevicesSettingsTab: View {
    let controller: AirLatchMacController
    @Environment(\.colorScheme) private var colorScheme
    @State private var copiedLink = false
    @State private var copiedLinkResetTask: Task<Void, Never>?
    @State private var showUnpairAlert = false
    @State private var showQRCodeSheet = false
    @State private var showAddAccessory = false

    private let qrContext = CIContext()

    var body: some View {
        let palette = AirLatchMacPalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                sectionLabel("iPhone Companion", palette: palette)

                if let iphone = controller.primaryIPhone {
                    VStack(spacing: 0) {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(palette.emerald.opacity(0.16))
                                Image(systemName: "iphone")
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundStyle(palette.emerald)
                            }
                            .frame(width: 40, height: 40)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(iphone.name)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.text)
                                Text(iphoneSubtitle)
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.muted)
                            }

                            Spacer()

                            Button("Unpair...", role: .destructive) {
                                showUnpairAlert = true
                            }
                            .buttonStyle(AirLatchMacButtonStyle(variant: .danger))
                        }
                        .padding(14)

                        AirLatchHairline()

                        HStack {
                            Text("Pair a different iPhone")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.muted)
                            Spacer()
                            Button("Show QR Code") {
                                showQRCodeSheet = true
                            }
                            .buttonStyle(AirLatchMacButtonStyle(variant: .neutral))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                    }
                    .airLatchMacCard()
                } else {
                    HStack(alignment: .center, spacing: 18) {
                        if let qrImage = makeQRCodeImage(from: controller.pairingURLString) {
                            Image(decorative: qrImage, scale: 1)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 126, height: 126)
                                .padding(8)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Pair Your iPhone")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.text)
                            Text("1. Open AirLatch on your iPhone\n2. Tap Scan Mac QR Code")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.muted)

                            Button(copiedLink ? "Copied Link" : "Copy Pairing Link") {
                                copyPairingLink()
                            }
                            .buttonStyle(AirLatchMacButtonStyle(variant: .neutral))

                            pairingStatusLine(palette: palette)
                        }

                        Spacer()
                    }
                    .padding(14)
                    .airLatchMacCard()
                }
            }

            if controller.config.trackedDevices.count > 1 {
                VStack(alignment: .leading, spacing: 8) {
                    sectionLabel("Multiple Devices Policy", palette: palette)

                    VStack(spacing: 0) {
                        policyRow(
                            title: "Stay unlocked if any device is near",
                            policy: .anyPresent,
                            palette: palette
                        )
                        AirLatchHairline()
                        policyRow(
                            title: "Lock if any required device leaves",
                            policy: .allRequired,
                            palette: palette
                        )
                        AirLatchHairline()
                        policyRow(
                            title: "Follow iPhone only",
                            policy: .primaryOnly,
                            palette: palette
                        )
                    }
                    .airLatchMacCard()
                }
            }

            VStack(spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showAddAccessory.toggle()
                    }
                } label: {
                    HStack {
                        Text("Extra Devices (Optional · Apple Watch / Accessory)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.text)
                        Spacer()
                        Text(showAddAccessory ? "Hide" : "Expand")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showAddAccessory {
                    AirLatchHairline()

                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(controller.auxiliaryDevices) { device in
                            HStack(spacing: 10) {
                                Image(systemName: "applewatch")
                                    .foregroundStyle(palette.muted)
                                Text(device.name)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(palette.text)
                                    .lineLimit(1)
                                Spacer()

                                if controller.config.multiDevicePolicy == .allRequired {
                                    Button(device.isRequired ? "Required" : "Optional") {
                                        controller.toggleTrackedDeviceRequired(id: device.id)
                                    }
                                    .buttonStyle(
                                        AirLatchMacButtonStyle(
                                            variant: device.isRequired ? .primary : .neutral,
                                            compact: true
                                        )
                                    )
                                }

                                AirLatchMacSwitch(
                                    isOn: Binding(
                                        get: { device.isEnabled },
                                        set: { _ in controller.toggleTrackedDeviceEnabled(id: device.id) }
                                    ),
                                    accessibilityLabel: device.name
                                )

                                Button {
                                    controller.removeTrackedDevice(id: device.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 12))
                                        .foregroundStyle(palette.rose)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Text("Keep your Mac unlocked when a trusted Apple Watch or Bluetooth accessory stays nearby.")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)

                        HStack(spacing: 8) {
                            Button(controller.bluetooth.isScanningNearbyDevices ? "Stop Scanning" : "Scan Nearby Devices") {
                                controller.setNearbyScanEnabled(!controller.bluetooth.isScanningNearbyDevices)
                            }
                            .buttonStyle(AirLatchMacButtonStyle(variant: .neutral))

                            if controller.bluetooth.isScanningNearbyDevices {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Spacer()
                        }

                        let estimator = controller.config.distanceEstimator
                        ForEach(controller.bluetooth.nearbyDevices.prefix(8)) { nearby in
                            let alreadyAdded = controller.config.trackedDevices.contains { $0.id == nearby.id }
                            let approxMeters = estimator.estimatedMeters(forRSSI: nearby.rssi)
                            HStack {
                                Text(nearby.name)
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.text)
                                    .lineLimit(1)
                                Spacer()
                                Text(ProximityDistanceEstimator.formatMeters(approxMeters))
                                    .font(.system(size: 11.5).monospacedDigit())
                                    .foregroundStyle(palette.muted)
                                Button(alreadyAdded ? "Added" : "Add") {
                                    controller.addPassiveDevice(nearby)
                                }
                                .disabled(alreadyAdded)
                                .buttonStyle(
                                    AirLatchMacButtonStyle(
                                        variant: alreadyAdded ? .neutral : .primary,
                                        compact: true
                                    )
                                )
                            }
                        }
                    }
                    .padding(14)
                }
            }
            .airLatchMacCard()
        }
        .onDisappear {
            controller.setNearbyScanEnabled(false)
            copiedLinkResetTask?.cancel()
        }
        .onChange(of: showAddAccessory) { _, expanded in
            if !expanded {
                controller.setNearbyScanEnabled(false)
            }
        }
        .alert("Unpair \(controller.primaryIPhone?.name ?? "iPhone")?", isPresented: $showUnpairAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Unpair", role: .destructive) {
                controller.unpairIPhone()
            }
        } message: {
            Text("Your Mac will disconnect and forget this iPhone. You can pair it again anytime using the QR code.")
        }
        .sheet(isPresented: $showQRCodeSheet) {
            VStack(spacing: 16) {
                Text("Pair Your iPhone")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.text)

                if let qrImage = makeQRCodeImage(from: controller.pairingURLString) {
                    Image(decorative: qrImage, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 156, height: 156)
                        .padding(10)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Text("1. Open AirLatch on your iPhone\n2. Tap Scan Mac QR Code")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                    .multilineTextAlignment(.center)

                HStack(spacing: 10) {
                    Button(copiedLink ? "Copied Link" : "Copy Pairing Link") {
                        copyPairingLink()
                    }
                    .buttonStyle(AirLatchMacButtonStyle(variant: .neutral))

                    Button("Done") {
                        showQRCodeSheet = false
                    }
                    .buttonStyle(AirLatchMacButtonStyle(variant: .primary))
                }
            }
            .padding(24)
            .frame(width: 300)
            .background(palette.windowBackground)
        }
    }

    private func policyRow(title: String, policy: MultiDevicePolicy, palette: AirLatchMacPalette) -> some View {
        let selected = controller.config.multiDevicePolicy == policy
        return Button {
            controller.updateConfig { $0.multiDevicePolicy = policy }
        } label: {
            HStack {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.text)
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(selected ? palette.emerald : palette.subtle)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func pairingStatusLine(palette: AirLatchMacPalette) -> some View {
        if case .bluetoothUnavailable(let detail) = controller.bluetooth.connectionState {
            Text(detail)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.rose)
        } else if controller.bluetooth.lastAuthError != nil {
            Text("Found an iPhone with an older pairing. Tap Unpair Mac on your iPhone, then scan this QR code.")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.amberText)
                .fixedSize(horizontal: false, vertical: true)
        } else if controller.bluetooth.connectionState == .connecting
            || controller.bluetooth.connectionState == .authenticating {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Connecting to iPhone...")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.muted)
            }
        } else if controller.bluetooth.connectionState == .scanning {
            Text("Looking for your iPhone over local Bluetooth LE...")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.muted)
        }
    }

    private var iphoneSubtitle: String {
        guard controller.isCompanionAuthenticated else {
            return "Offline · Open AirLatch on your iPhone"
        }
        if let meters = controller.representativeEstimatedDistanceMeters {
            return "Connected · \(ProximityDistanceEstimator.formatMeters(meters)) away"
        }
        return "Connected"
    }

    private func copyPairingLink() {
        copiedLinkResetTask?.cancel()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(controller.pairingURLString, forType: .string)
        copiedLink = true
        copiedLinkResetTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copiedLink = false
        }
    }

    private func makeQRCodeImage(from string: String) -> CGImage? {
        guard !string.isEmpty, let data = string.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return qrContext.createCGImage(scaled, from: scaled.extent)
    }
}

// MARK: - Auto-Lock Tab

private struct DistanceRulesSettingsTab: View {
    let controller: AirLatchMacController
    @Environment(\.colorScheme) private var colorScheme
    @State private var newSSID = ""
    @State private var showAdvanced = false
    @State private var sliderPreviewMeters: Double?

    private var displayedLockDistanceMeters: Double {
        sliderPreviewMeters ?? controller.config.lockDistanceMeters
    }

    var body: some View {
        let palette = AirLatchMacPalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                ProximityDistanceBarView(
                    currentDistanceMeters: controller.representativeEstimatedDistanceMeters,
                    lockDistanceMeters: displayedLockDistanceMeters
                )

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

                HStack(spacing: 8) {
                    presetButton(title: "Close · 2 m", meters: 2.0)
                    presetButton(title: "Standard · 3.5 m", meters: 3.5)
                    presetButton(title: "Far · 6 m", meters: 6.0)
                    Spacer()
                    Button("Use Current Spot") {
                        controller.calibrateLockThresholdToCurrent()
                    }
                    .disabled(controller.representativeSmoothedRSSI == nil)
                    .buttonStyle(AirLatchMacButtonStyle(variant: .neutral, compact: true))
                }

                Text(distanceSummaryText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.muted)
            }
            .padding(14)
            .airLatchMacCard()

            VStack(spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Countdown before locking: \(Int(controller.config.gracePeriodSeconds))s")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.text)
                            .monospacedDigit()
                        Text("Shows a quick cancel popup on screen before locking.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.muted)
                    }

                    Spacer()

                    HStack(spacing: 6) {
                        Button("-") {
                            let next = max(3, controller.config.gracePeriodSeconds - 1)
                            controller.updateConfig { $0.gracePeriodSeconds = next }
                        }
                        .buttonStyle(AirLatchMacButtonStyle(variant: .neutral, compact: true))

                        Button("+") {
                            let next = min(30, controller.config.gracePeriodSeconds + 1)
                            controller.updateConfig { $0.gracePeriodSeconds = next }
                        }
                        .buttonStyle(AirLatchMacButtonStyle(variant: .neutral, compact: true))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                AirLatchHairline()

                AirLatchMacToggleRow(
                    title: "Don't lock during calls or meetings",
                    subtitle: "Keeps screen awake while microphone or camera is active",
                    isOn: Binding(
                        get: { controller.config.suppressLockDuringMediaCalls },
                        set: { val in controller.updateConfig { $0.suppressLockDuringMediaCalls = val } }
                    )
                )

                AirLatchHairline()

                AirLatchMacToggleRow(
                    title: "Don't lock while typing or moving mouse",
                    subtitle: "Assumes you are actively using this Mac",
                    isOn: Binding(
                        get: { controller.config.inputActivityCooldownSeconds > 0 },
                        set: { enabled in
                            controller.updateConfig {
                                $0.inputActivityCooldownSeconds = enabled ? 5.0 : 0.0
                            }
                        }
                    )
                )
            }
            .airLatchMacCard()

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Safe Wi-Fi (Skip Auto-Lock)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.text)
                    Text("Pause auto-lock when connected to trusted networks like home Wi-Fi.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.muted)
                }

                if controller.permissions.location != .authorized {
                    HStack(spacing: 12) {
                        Text("macOS requires Location permission just to read your Wi-Fi name (AirLatch never tracks your location).")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Allow Wi-Fi Detection") {
                            if controller.permissions.location == .notDetermined {
                                controller.systemBridge.requestLocationPermission()
                            } else {
                                controller.systemBridge.openSystemSettings(.location)
                            }
                        }
                        .buttonStyle(AirLatchMacButtonStyle(variant: .primary))
                    }
                    .padding(12)
                    .background(palette.controlBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    if let currentSSID = controller.currentWiFiSSID {
                        HStack {
                            Text("Current Wi-Fi: ")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.muted)
                            + Text(currentSSID)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.text)

                            Spacer()

                            Button("Add Current Wi-Fi") {
                                controller.addCurrentWiFiToTrusted()
                            }
                            .disabled(controller.config.trustedWiFiSSIDs.contains(currentSSID))
                            .buttonStyle(AirLatchMacButtonStyle(variant: .neutral, compact: true))
                        }
                    }

                    HStack(spacing: 8) {
                        TextField("", text: $newSSID, prompt: Text("Enter Wi-Fi network name"))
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
                                addEnteredSSID()
                            }

                        Button("Add") {
                            addEnteredSSID()
                        }
                        .disabled(newSSID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .buttonStyle(AirLatchMacButtonStyle(variant: .primary))
                    }
                }

                if !controller.config.trustedWiFiSSIDs.isEmpty {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 120, maximum: 220), spacing: 6)],
                        alignment: .leading,
                        spacing: 6
                    ) {
                        ForEach(Array(controller.config.trustedWiFiSSIDs).sorted(), id: \.self) { ssid in
                            HStack(spacing: 6) {
                                Image(systemName: "wifi")
                                    .font(.system(size: 10.5))
                                Text(ssid)
                                    .lineLimit(1)
                                Spacer(minLength: 2)
                                Button {
                                    controller.removeTrustedWiFi(ssid)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 10, weight: .bold))
                                }
                                .buttonStyle(.plain)
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.muted)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(palette.controlBackground, in: Capsule())
                        }
                    }
                }
            }
            .padding(14)
            .airLatchMacCard()

            VStack(spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showAdvanced.toggle()
                    }
                } label: {
                    HStack {
                        Text("Advanced Calibration & Fine-Tuning")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.text)
                        Spacer()
                        Text(showAdvanced ? "Hide" : "Expand")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showAdvanced {
                    AirLatchHairline()

                    VStack(alignment: .leading, spacing: 12) {
                        telemetryBar(palette: palette)

                        AirLatchHairline()

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("1. Calibrate at 1 Meter")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(palette.text)
                                Text("Hold iPhone 1 m away with clear line of sight.")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.muted)
                            }
                            Spacer()
                            Button(calibrationButtonTitle(for: .oneMeter, idleTitle: "Sample 1 m")) {
                                controller.startCalibration(for: .oneMeter)
                            }
                            .disabled(!controller.isCompanionAuthenticated || isCalibrating)
                            .buttonStyle(
                                AirLatchMacButtonStyle(
                                    variant: isSampling(.oneMeter) ? .primary : .neutral,
                                    compact: true
                                )
                            )
                        }

                        AirLatchHairline()

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("2. Calibrate at 3 Meters (Room Slope)")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(palette.text)
                                Text("Stand 3 m away with clear line of sight to tune signal drop.")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.muted)
                            }
                            Spacer()
                            Button(calibrationButtonTitle(for: .threeMeters, idleTitle: "Sample 3 m")) {
                                controller.startCalibration(for: .threeMeters)
                            }
                            .disabled(!controller.isCompanionAuthenticated || isCalibrating)
                            .buttonStyle(
                                AirLatchMacButtonStyle(
                                    variant: isSampling(.threeMeters) ? .primary : .neutral,
                                    compact: true
                                )
                            )
                        }

                        if let statusBanner = calibrationFeedback(palette: palette) {
                            Text(statusBanner.message)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(statusBanner.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        AirLatchHairline()

                        HStack {
                            Text("Signal Smoothing")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(palette.text)
                            Spacer()
                            HStack(spacing: 6) {
                                smoothingButton("Relaxed", preset: .steady)
                                smoothingButton("Balanced", preset: .balanced)
                                smoothingButton("Fast", preset: .responsive)
                            }
                        }

                        AirLatchHairline()

                        HStack {
                            Spacer()
                            Button("Reset Distance Settings") {
                                controller.resetDistanceCalibration()
                            }
                            .buttonStyle(AirLatchMacButtonStyle(variant: .neutral, compact: true))
                        }
                    }
                    .padding(14)
                }
            }
            .airLatchMacCard()
        }
    }

    private func telemetryBar(palette: AirLatchMacPalette) -> some View {
        let liveRSSIValue: String = if let rssi = controller.representativeSmoothedRSSI {
            "\(Int(rssi.rounded())) dBm"
        } else {
            "--"
        }
        let refValue = "\(Int(controller.config.referenceRSSIAtOneMeter.rounded())) dBm"
        let slopeValue = String(format: "%.2f", controller.config.pathLossExponent)

        return HStack(spacing: 12) {
            telemetryStat("Live RSSI", value: liveRSSIValue, palette: palette)
            Spacer()
            telemetryStat("1 m Ref", value: refValue, palette: palette)
            Spacer()
            telemetryStat("Slope n", value: slopeValue, palette: palette)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(palette.controlBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func telemetryStat(_ label: String, value: String, palette: AirLatchMacPalette) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(palette.subtle)
            Text(value)
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(palette.text)
        }
    }

    private var isCalibrating: Bool {
        if case .sampling = controller.calibrationStatus {
            return true
        }
        return false
    }

    private func isSampling(_ point: DistanceCalibrationPoint) -> Bool {
        if case .sampling(let activePoint, _, _) = controller.calibrationStatus {
            return activePoint == point
        }
        return false
    }

    private func calibrationButtonTitle(for point: DistanceCalibrationPoint, idleTitle: String) -> String {
        if case .sampling(let activePoint, let collected, let target) = controller.calibrationStatus,
           activePoint == point {
            return "Sampling \(collected)/\(target)..."
        }
        return idleTitle
    }

    private func calibrationFeedback(palette: AirLatchMacPalette) -> (message: String, color: Color)? {
        switch controller.calibrationStatus {
        case .idle:
            return nil
        case .sampling(let point, let collected, let target):
            return (
                "Hold still at \(Int(point.distanceMeters)) m while AirLatch samples BLE signal (\(collected)/\(target))...",
                palette.sky
            )
        case .completed(let message):
            return (message, palette.emeraldText)
        case .failed(let message):
            return (message, palette.rose)
        }
    }

    private func presetButton(title: String, meters: Double) -> some View {
        let isSelected = abs(displayedLockDistanceMeters - meters) < 0.06
        return Button(title) {
            sliderPreviewMeters = nil
            controller.setAwayLockDistanceMeters(meters)
        }
        .buttonStyle(AirLatchMacButtonStyle(variant: isSelected ? .primary : .neutral, compact: true))
    }

    private func smoothingButton(_ title: String, preset: FilterSensitivityPreset) -> some View {
        let isSelected = controller.config.filterPreset == preset
        return Button(title) {
            controller.updateConfig { $0.filterPreset = preset }
        }
        .buttonStyle(AirLatchMacButtonStyle(variant: isSelected ? .primary : .neutral, compact: true))
    }

    private var distanceSummaryText: String {
        let lockLabel = ProximityDistanceEstimator.formatMeters(displayedLockDistanceMeters)
        if controller.config.unlockMode == .lockOnly {
            return "Your Mac locks automatically once your iPhone stays farther than \(lockLabel)."
        }
        var previewConfig = controller.config
        if let sliderPreviewMeters {
            previewConfig.setAwayLockDistanceMeters(sliderPreviewMeters)
        }
        let unlockLabel = ProximityDistanceEstimator.formatMeters(previewConfig.unlockDistanceMeters)
        return "Locks past \(lockLabel), and unlocks again when you return within \(unlockLabel)."
    }

    private func addEnteredSSID() {
        let trimmed = newSSID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        controller.addTrustedWiFi(trimmed)
        newSSID = ""
    }
}

// MARK: - Security Tab

private struct SecurityPermissionsSettingsTab: View {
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
                                passwordFeedback = ("Saved password removed.", false)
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

                        Button(isVerifyingPassword ? "Saving..." : "Save") {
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
                }

                Text("Stored only in this Mac's Keychain — never synced to iCloud. After restarting with FileVault enabled, macOS still requires typing your password once manually.")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.subtle)
                    .padding(.top, 2)
            }
            .padding(14)
            .airLatchMacCard()

            VStack(spacing: 0) {
                permissionRow(
                    title: "Bluetooth",
                    detail: "Required to measure how close your iPhone is.",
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
                    title: "Accessibility",
                    detail: "Lets AirLatch enter your saved password on the lock screen.",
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
                    title: "Location",
                    detail: "Only for Safe Wi-Fi (pausing auto-lock at home). macOS requires it to read Wi-Fi names — never tracks location.",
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
                    title: "Notifications",
                    detail: "Alerts you if automatic unlock fails or needs attention.",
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
            return "Optional in Lock Only mode. Needed only for Auto Unlock, Confirm on iPhone, or Remote Unlock."
        case .autoUnlock, .confirmOnIPhone:
            return "Stored locally in this Mac's Keychain so AirLatch can enter your password on the lock screen."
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
        let badgeText = granted ? "Allowed" : (isOptional ? "Optional" : "Required")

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
                passwordFeedback = ("Password verified and saved locally.", false)
            } catch {
                passwordShakeCount += 1
                passwordFeedback = (error.localizedDescription, true)
            }
            isVerifyingPassword = false
        }
    }
}

// MARK: - About Tab

private struct AboutSettingsTab: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var copiedVersion = false
    @State private var copyResetTask: Task<Void, Never>?

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    private var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    var body: some View {
        let palette = AirLatchMacPalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image("BrandMark")
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    Text("AirLatch")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(palette.text)

                    Text("Local Bluetooth proximity lock & unlock for Mac and iPhone.")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)

                    HStack(spacing: 8) {
                        AirLatchMacPill(
                            text: "Version \(appVersion) (Build \(buildNumber))",
                            tone: .green
                        )
                        .monospacedDigit()

                        Button(copiedVersion ? "Copied" : "Copy Version") {
                            copyVersionSummary()
                        }
                        .buttonStyle(AirLatchMacButtonStyle(variant: .neutral, compact: true))
                    }
                    .padding(.top, 2)
                }

                Spacer()
            }
            .padding(16)
            .airLatchMacCard()

            VStack(alignment: .leading, spacing: 8) {
                sectionLabel("Details", palette: palette)

                VStack(spacing: 0) {
                    detailRow(label: "Version", value: appVersion, palette: palette)
                    AirLatchHairline()
                    detailRow(label: "Build", value: buildNumber, palette: palette)
                    AirLatchHairline()
                    detailRow(label: "Protocol", value: "v\(BLEConstants.protocolVersion) · Local BLE Only", palette: palette)
                    AirLatchHairline()
                    detailRow(label: "Encryption", value: "ChaCha20-Poly1305 + HMAC-SHA256", palette: palette)
                    AirLatchHairline()
                    detailRow(label: "Credential Storage", value: "Local Keychain Only (Never Synced)", palette: palette)
                }
                .airLatchMacCard()
            }
        }
        .onDisappear {
            copyResetTask?.cancel()
        }
    }

    private func detailRow(label: String, value: String, palette: AirLatchMacPalette) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(palette.text)
            Spacer()
            Text(value)
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(palette.muted)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func copyVersionSummary() {
        copyResetTask?.cancel()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("AirLatch \(appVersion) (Build \(buildNumber))", forType: .string)
        copiedVersion = true
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copiedVersion = false
        }
    }
}
