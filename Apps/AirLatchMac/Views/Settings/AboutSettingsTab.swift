import AirLatchProtocol
import AppKit
import SwiftUI

struct AboutSettingsTab: View {
    let controller: AirLatchMacController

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
                }

                Spacer()

                Button {
                    copyVersionSummary()
                } label: {
                    Label(
                        copiedVersion ? String(localized: "Copied") : String(localized: "Copy Version"),
                        systemImage: copiedVersion ? "checkmark" : "doc.on.doc"
                    )
                    .labelStyle(.titleAndIcon)
                }
                .buttonStyle(AirLatchMacButtonStyle(variant: .neutral, compact: true))
                .fixedSize()
            }
            .padding(16)
            .airLatchMacCard()

            VStack(alignment: .leading, spacing: 8) {
                settingsSectionLabel(String(localized: "Details"), palette: palette)

                VStack(spacing: 0) {
                    versionUpdateRow(palette: palette)
                    AirLatchHairline()
                    AirLatchMacToggleRow(
                        title: String(localized: "Check for updates automatically"),
                        subtitle: String(localized: "Checks a static release feed only — never sends device data"),
                        isOn: Binding(
                            get: { controller.updater.automaticallyChecksForUpdates },
                            set: { controller.updater.automaticallyChecksForUpdates = $0 }
                        )
                    )
                    AirLatchHairline()
                    detailRow(
                        label: String(localized: "Protocol"),
                        value: String(localized: "v\(BLEConstants.protocolVersion) · Local BLE Only"),
                        palette: palette
                    )
                    AirLatchHairline()
                    detailRow(label: String(localized: "Encryption"), value: "ChaCha20-Poly1305 + HMAC-SHA256", palette: palette)
                    AirLatchHairline()
                    detailRow(
                        label: String(localized: "Credential Storage"),
                        value: String(localized: "Local Keychain Only (Never Synced)"),
                        palette: palette
                    )
                }
                .airLatchMacCard()
            }
        }
        .onDisappear {
            copyResetTask?.cancel()
            controller.updater.clearTransientStatus()
        }
    }

    @ViewBuilder
    private func versionUpdateRow(palette: AirLatchMacPalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Version")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.text)

                    HStack(spacing: 8) {
                        Text("v\(appVersion) (build \(buildNumber))")
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(palette.muted)
                            .fixedSize()

                        updateStatusLabel(palette: palette)
                            .fixedSize()
                    }
                }

                Spacer(minLength: 12)

                updateActionControl
                    .fixedSize()
            }

            if case .downloading(_, let progress) = controller.updater.state, let progress {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(palette.controlBackground)
                        Capsule()
                            .fill(palette.emerald)
                            .frame(width: max(6, proxy.size.width * min(max(progress, 0), 1)))
                    }
                }
                .frame(height: 3)
            } else if case .error(let message) = controller.updater.state {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.rose)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    @ViewBuilder
    private func updateStatusLabel(palette: AirLatchMacPalette) -> some View {
        switch controller.updater.state {
        case .idle:
            EmptyView()
        case .checking:
            Text("Checking...")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.muted)
        case .upToDate:
            Text("Up to date")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(palette.sky)
        case .available(let version, _):
            Text("v\(version) available")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.emeraldText)
        case .downloading(_, let progress):
            if let progress {
                Text("Downloading \(Int((progress * 100).rounded()))%")
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(palette.sky)
            } else {
                Text("Downloading...")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.sky)
            }
        case .extracting:
            Text("Preparing update...")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(palette.sky)
        case .readyToInstall(let version):
            Text("v\(version) ready")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.emeraldText)
        case .installing:
            Text("Installing...")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(palette.sky)
        case .error:
            Text("Update failed")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.rose)
        }
    }

    @ViewBuilder
    private var updateActionControl: some View {
        switch controller.updater.state {
        case .idle, .upToDate, .error:
            Button {
                controller.updater.checkForUpdates()
            } label: {
                Label(String(localized: "Check for Updates"), systemImage: "arrow.clockwise")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(AirLatchMacButtonStyle(variant: .neutral, compact: true))
            .disabled(!controller.updater.canStartCheck)

        case .checking:
            ProgressView()
                .controlSize(.small)
                .padding(.horizontal, 4)

        case .available:
            Button(controller.updater.isInfoOnlyUpdate ? String(localized: "View Release") : String(localized: "Update")) {
                controller.updater.startDownload()
            }
            .buttonStyle(AirLatchMacButtonStyle(variant: .primary, compact: true))

        case .downloading:
            Button(String(localized: "Cancel")) {
                controller.updater.cancelCheckOrDownload()
            }
            .buttonStyle(AirLatchMacButtonStyle(variant: .neutral, compact: true))

        case .extracting, .installing:
            ProgressView()
                .controlSize(.small)
                .padding(.horizontal, 4)

        case .readyToInstall:
            Button(String(localized: "Restart to Update")) {
                controller.updater.installAndRelaunch()
            }
            .buttonStyle(AirLatchMacButtonStyle(variant: .primary, compact: true))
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
