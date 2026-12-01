import AirLatchProtocol
import AppKit
import SwiftUI

struct AboutSettingsTab: View {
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
                            text: String(localized: "Version \(appVersion) (Build \(buildNumber))"),
                            tone: .green
                        )
                        .monospacedDigit()

                        Button(copiedVersion ? String(localized: "Copied") : String(localized: "Copy Version")) {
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
                settingsSectionLabel(String(localized: "Details"), palette: palette)

                VStack(spacing: 0) {
                    detailRow(label: String(localized: "Version"), value: appVersion, palette: palette)
                    AirLatchHairline()
                    detailRow(label: String(localized: "Build"), value: buildNumber, palette: palette)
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
