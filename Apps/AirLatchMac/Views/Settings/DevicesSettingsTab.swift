import AirLatchProtocol
import AirLatchProximity
import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

struct DevicesSettingsTab: View {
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
                settingsSectionLabel(String(localized: "iPhone Companion"), palette: palette)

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

                            Button(copiedLink ? String(localized: "Copied Link") : String(localized: "Copy Pairing Link")) {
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
                    settingsSectionLabel(String(localized: "Multiple Devices Policy"), palette: palette)

                    VStack(spacing: 0) {
                        policyRow(
                            title: String(localized: "Stay unlocked if any device is near"),
                            policy: .anyPresent,
                            palette: palette
                        )
                        AirLatchHairline()
                        policyRow(
                            title: String(localized: "Lock if any required device leaves"),
                            policy: .allRequired,
                            palette: palette
                        )
                        AirLatchHairline()
                        policyRow(
                            title: String(localized: "Follow iPhone only"),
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
                        Text(showAddAccessory ? String(localized: "Hide") : String(localized: "Expand"))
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
                                    Button(device.isRequired ? String(localized: "Required") : String(localized: "Optional")) {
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
                            Button(
                                controller.bluetooth.isScanningNearbyDevices
                                    ? String(localized: "Stop Scanning")
                                    : String(localized: "Scan Nearby Devices")
                            ) {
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
                                Button(alreadyAdded ? String(localized: "Added") : String(localized: "Add")) {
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
                    Button(copiedLink ? String(localized: "Copied Link") : String(localized: "Copy Pairing Link")) {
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
            return String(localized: "Offline · Open AirLatch on your iPhone")
        }
        if let meters = controller.representativeEstimatedDistanceMeters {
            return String(localized: "Connected · \(ProximityDistanceEstimator.formatMeters(meters)) away")
        }
        return String(localized: "Connected")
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
