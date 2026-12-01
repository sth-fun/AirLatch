import AirLatchProtocol
import AirLatchProximity
import AppKit
import Luminare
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
                        showsBadge: tab == .about && controller.updater.hasUpdateBadge,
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
                        AutoLockSettingsTab(controller: controller)
                    case .security:
                        SecuritySettingsTab(controller: controller)
                    case .about:
                        AboutSettingsTab(controller: controller)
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
        guard controller.config.isEnabled else { return String(localized: "Off") }
        guard controller.hasPairedIPhone else { return String(localized: "Not Paired") }
        if controller.isCompanionAuthenticated,
           let meters = controller.representativeEstimatedDistanceMeters {
            return String(localized: "Connected · \(ProximityDistanceEstimator.formatMeters(meters))")
        }
        return controller.isCompanionAuthenticated
            ? String(localized: "Connected")
            : String(localized: "Waiting for iPhone")
    }
}

private struct SidebarNavButton: View {
    let tab: MacSettingsTab
    let isSelected: Bool
    var showsBadge: Bool = false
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
                if showsBadge {
                    Circle()
                        .fill(palette.rose)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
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

func settingsSectionLabel(_ title: String, palette: AirLatchMacPalette) -> some View {
    Text(title.uppercased())
        .font(.system(size: 11, weight: .semibold))
        .tracking(0.5)
        .foregroundStyle(palette.muted)
        .padding(.horizontal, 4)
}
