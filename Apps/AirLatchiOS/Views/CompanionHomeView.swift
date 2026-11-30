import AirLatchProtocol
import Pow
import SwiftUI
import UIKit

// MARK: - iOS Prototype Palette & Design Primitives

private struct AirLatchIOSPalette: Sendable {
    let colorScheme: ColorScheme

    var isDark: Bool {
        colorScheme == .dark
    }

    var iosBackground: Color {
        isDark
            ? Color(red: 7 / 255, green: 10 / 255, blue: 15 / 255)
            : Color(red: 241 / 255, green: 244 / 255, blue: 249 / 255)
    }

    var iosCard: Color {
        isDark
            ? Color(red: 19 / 255, green: 24 / 255, blue: 34 / 255)
            : Color.white
    }

    var controlBackground: Color {
        isDark
            ? Color.white.opacity(0.11)
            : Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255).opacity(0.075)
    }

    var hairline: Color {
        isDark
            ? Color.white.opacity(0.085)
            : Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255).opacity(0.09)
    }

    var text: Color {
        isDark
            ? Color(red: 245 / 255, green: 247 / 255, blue: 250 / 255)
            : Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255)
    }

    var muted: Color {
        isDark
            ? Color(red: 232 / 255, green: 238 / 255, blue: 248 / 255).opacity(0.65)
            : Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255).opacity(0.65)
    }

    var subtle: Color {
        isDark
            ? Color(red: 232 / 255, green: 238 / 255, blue: 248 / 255).opacity(0.42)
            : Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255).opacity(0.44)
    }

    var sky: Color {
        isDark
            ? Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)
            : Color(red: 2 / 255, green: 132 / 255, blue: 199 / 255)
    }

    var cardShadow: Color {
        isDark
            ? Color.clear
            : Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255).opacity(0.055)
    }

    var emerald: Color { Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255) }
    var emeraldText: Color { isDark ? emerald : Color(red: 4 / 255, green: 120 / 255, blue: 87 / 255) }
    var emeraldInk: Color { Color(red: 4 / 255, green: 47 / 255, blue: 46 / 255) }
    var amber: Color { Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255) }
    var amberText: Color { isDark ? amber : Color(red: 180 / 255, green: 83 / 255, blue: 9 / 255) }
    var amberInk: Color { Color(red: 28 / 255, green: 25 / 255, blue: 23 / 255) }
    var rose: Color { Color(red: 244 / 255, green: 63 / 255, blue: 94 / 255) }
    var switchOff: Color { Color(red: 148 / 255, green: 163 / 255, blue: 184 / 255).opacity(0.35) }
}

private enum AirLatchIOSPillTone {
    case green
    case amber
    case sky
    case rose
    case muted
}

private struct AirLatchIOSPill: View {
    let text: String
    let tone: AirLatchIOSPillTone

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = AirLatchIOSPalette(colorScheme: colorScheme)
        let (fg, bg) = colors(palette: palette)

        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(bg, in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
    }

    private func colors(palette: AirLatchIOSPalette) -> (Color, Color) {
        switch tone {
        case .green:
            return (palette.emeraldText, palette.emerald.opacity(0.18))
        case .amber:
            return (palette.amberText, palette.amber.opacity(0.20))
        case .sky:
            return (palette.sky, palette.sky.opacity(0.18))
        case .rose:
            return (palette.rose, palette.rose.opacity(0.18))
        case .muted:
            return (palette.muted, palette.controlBackground)
        }
    }
}

private struct AirLatchIOSSwitch: View {
    @Binding var isOn: Bool
    var accessibilityLabel: String = "Toggle"

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let palette = AirLatchIOSPalette(colorScheme: colorScheme)

        Button {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.80)) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? palette.emerald : palette.switchOff)
                    .frame(width: 40, height: 22)

                Circle()
                    .fill(Color.white)
                    .frame(width: 18, height: 18)
                    .shadow(color: Color.black.opacity(0.28), radius: 2, y: 1)
                    .padding(2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1.0 : 0.45)
        .sensoryFeedback(.selection, trigger: isOn)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

private enum AirLatchIOSButtonVariant {
    case neutral
    case primary
    case amber
}

private struct AirLatchIOSButtonStyle: ButtonStyle {
    var variant: AirLatchIOSButtonVariant = .neutral
    var compact: Bool = false
    var fullWidth: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        StyledBody(
            configuration: configuration,
            variant: variant,
            compact: compact,
            fullWidth: fullWidth
        )
    }

    private struct StyledBody: View {
        let configuration: Configuration
        let variant: AirLatchIOSButtonVariant
        let compact: Bool
        let fullWidth: Bool

        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let palette = AirLatchIOSPalette(colorScheme: colorScheme)
            let appearance = resolvedAppearance(palette: palette)

            configuration.label
                .font(.system(size: compact ? 12.5 : 14, weight: appearance.weight))
                .foregroundStyle(appearance.foreground)
                .padding(.horizontal, compact ? 12 : 16)
                .padding(.vertical, compact ? 7 : 12)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .background(
                    appearance.background,
                    in: RoundedRectangle(cornerRadius: compact ? 9 : 12, style: .continuous)
                )
                .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.84 : 1.0))
                .scaleEffect(configuration.isPressed && isEnabled ? 0.98 : 1.0)
                .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
        }

        private func resolvedAppearance(
            palette: AirLatchIOSPalette
        ) -> (foreground: Color, background: Color, weight: Font.Weight) {
            switch variant {
            case .neutral:
                return (palette.text, palette.controlBackground, .semibold)
            case .primary:
                return (palette.emeraldInk, palette.emerald, .semibold)
            case .amber:
                return (palette.amberInk, palette.amber, .semibold)
            }
        }
    }
}

private struct AirLatchIOSTilePressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && isEnabled ? 0.97 : 1.0)
            .opacity(configuration.isPressed && isEnabled ? 0.92 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

private struct AirLatchIOSCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    var borderColor: Color?
    var borderWidth: CGFloat = 1
    var backgroundOverlay: AnyShapeStyle?
    var shadowColor: Color?
    var shadowRadius: CGFloat = 10

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let palette = AirLatchIOSPalette(colorScheme: colorScheme)

        content
            .background {
                ZStack {
                    palette.iosCard
                    if let backgroundOverlay {
                        Rectangle()
                            .fill(backgroundOverlay)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderColor ?? palette.hairline, lineWidth: borderWidth)
            )
            .shadow(
                color: shadowColor ?? palette.cardShadow,
                radius: shadowColor != nil ? shadowRadius : 10,
                y: shadowColor != nil ? 4 : 3
            )
    }
}

private extension View {
    func airLatchIOSCard(
        cornerRadius: CGFloat = 20,
        borderColor: Color? = nil,
        borderWidth: CGFloat = 1,
        backgroundOverlay: AnyShapeStyle? = nil,
        shadowColor: Color? = nil,
        shadowRadius: CGFloat = 10
    ) -> some View {
        modifier(
            AirLatchIOSCardModifier(
                cornerRadius: cornerRadius,
                borderColor: borderColor,
                borderWidth: borderWidth,
                backgroundOverlay: backgroundOverlay,
                shadowColor: shadowColor,
                shadowRadius: shadowRadius
            )
        )
    }
}

// MARK: - Companion Home View

/// Pixel-faithful iOS companion console matching the Apple hardware proximity aura prototype
/// without iOS NavigationStack Liquid Glass toolbar distortion.
struct CompanionHomeView: View {
    @Bindable var controller: CompanionController

    @Environment(\.colorScheme) private var colorScheme
    @State private var isShowingScanner = false
    @State private var manualLinkInput = ""
    @State private var showUnpairConfirmation = false
    @State private var isBeaconAnimating = false
    @State private var lockTapPulse = 0
    @State private var unlockTapPulse = 0

    var body: some View {
        let palette = AirLatchIOSPalette(colorScheme: colorScheme)

        ZStack {
            palette.iosBackground
                .ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar(palette: palette)

                if controller.isPaired {
                    pairedDashboardView(palette: palette)
                } else {
                    unpairedOnboardingView(palette: palette)
                }
            }
        }
        .sheet(isPresented: $isShowingScanner) {
            NavigationStack {
                QRScannerView(
                    onScanned: { code in
                        isShowingScanner = false
                        controller.pair(fromURLString: code)
                    },
                    onCancel: {
                        isShowingScanner = false
                    }
                )
            }
        }
        .alert("Unpair Mac?", isPresented: $showUnpairConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Unpair", role: .destructive) {
                controller.unpair()
            }
        } message: {
            Text("This removes the shared key from your iPhone Keychain. Scan the Mac QR code again to reconnect.")
        }
    }

    // MARK: - Inline Prototype Header (Avoids Liquid Glass Toolbar Clipping)

    private func headerBar(palette: AirLatchIOSPalette) -> some View {
        HStack(spacing: 10) {
            Image("BrandMark")
                .resizable()
                .interpolation(.high)
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            Text("AirLatch")
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(palette.text)

            Spacer()

            AirLatchIOSPill(text: connectionBadge.label, tone: connectionBadge.tone)
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    // MARK: - Unpaired Onboarding

    private func unpairedOnboardingView(palette: AirLatchIOSPalette) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(spacing: 18) {
                    ZStack {
                        Circle()
                            .fill(palette.emerald.opacity(0.24))
                            .frame(width: 96, height: 96)
                            .scaleEffect(isBeaconAnimating ? 1.28 : 0.92)
                            .opacity(isBeaconAnimating ? 0.0 : 0.72)
                            .animation(
                                .easeOut(duration: 2.2).repeatForever(autoreverses: false),
                                value: isBeaconAnimating
                            )

                        Image("BrandMark")
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .shadow(color: palette.emerald.opacity(0.24), radius: 14, y: 6)
                    }
                    .padding(.top, 4)
                    .onAppear {
                        isBeaconAnimating = true
                    }
                    .onDisappear {
                        isBeaconAnimating = false
                    }

                    VStack(spacing: 6) {
                        Text("Pair with Your Mac")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(palette.text)

                        Text("Local encrypted Bluetooth proximity — zero cloud servers, instant lock & unlock.")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.muted)
                            .multilineTextAlignment(.center)
                    }

                    VStack(spacing: 10) {
                        Button {
                            isShowingScanner = true
                        } label: {
                            Label("Scan Mac QR Code", systemImage: "qrcode.viewfinder")
                        }
                        .buttonStyle(AirLatchIOSButtonStyle(variant: .primary))

                        Button {
                            if let clipboard = UIPasteboard.general.string {
                                controller.pair(fromURLString: clipboard)
                            }
                        } label: {
                            Label("Paste Pairing Link", systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(AirLatchIOSButtonStyle(variant: .neutral))
                    }
                }
                .padding(24)
                .airLatchIOSCard()

                VStack(alignment: .leading, spacing: 10) {
                    Text("MANUAL PAIRING LINK")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.5)
                        .foregroundStyle(palette.muted)

                    HStack(spacing: 8) {
                        TextField("airlatch://pair?v=1&data=...", text: $manualLinkInput)
                            .font(.system(size: 13))
                            .foregroundStyle(palette.text)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                palette.controlBackground,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: 1)
                            )

                        Button("Pair") {
                            controller.pair(fromURLString: manualLinkInput)
                        }
                        .buttonStyle(AirLatchIOSButtonStyle(variant: .primary, compact: true, fullWidth: false))
                        .disabled(manualLinkInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(16)
                .airLatchIOSCard()

                if let errorBanner = controller.errorBanner {
                    bannerView(text: errorBanner, color: palette.rose)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
    }

    // MARK: - Paired Dashboard

    private func pairedDashboardView(palette: AirLatchIOSPalette) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                if let pending = controller.pendingUnlockRequest {
                    mode3ConfirmationCard(pending, palette: palette)
                }

                macHeroAuraCard(palette: palette)
                remoteControlTiles(palette: palette)
                pauseControlTile(palette: palette)
                preferencesCard(palette: palette)

                if let errorBanner = controller.errorBanner {
                    bannerView(text: errorBanner, color: palette.rose)
                } else if let infoBanner = controller.infoBanner {
                    bannerView(text: infoBanner, color: palette.sky)
                }

                VStack(spacing: 8) {
                    Button {
                        showUnpairConfirmation = true
                    } label: {
                        Text("Unpair Mac")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.rose)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)

                    Text("Keep AirLatch open in the background (don't swipe it away) so your Mac detects you automatically.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.subtle)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
    }

    private func macHeroAuraCard(palette: AirLatchIOSPalette) -> some View {
        let isLocked = controller.latestMacStatus?.lockStatus == .locked
        let auraColor: Color = !controller.isMacConnected
            ? palette.sky
            : (isLocked ? palette.amber : palette.emerald)
        let auraOpacity = controller.isMacConnected ? 0.24 : 0.16

        let gradient = AnyShapeStyle(
            RadialGradient(
                colors: [auraColor.opacity(auraOpacity), .clear],
                center: .top,
                startRadius: 2,
                endRadius: 210
            )
        )

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(palette.controlBackground)
                Image(systemName: "laptopcomputer")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(palette.text)
            }
            .frame(width: 46, height: 46)

            VStack(alignment: .leading, spacing: 3) {
                Text(controller.displayMacName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    if let status = controller.latestMacStatus,
                       let meters = status.estimatedDistanceMeters {
                        Text(ProximityDistanceEstimator.formatMeters(meters))
                            .font(.system(size: 12.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(palette.muted)
                            .contentTransition(.numericText())
                        Text("· \(modeLabel(status.unlockMode))")
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.muted)
                    } else {
                        Text(connectionSubtitle)
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.muted)
                    }
                }
            }

            Spacer(minLength: 6)

            if let status = controller.latestMacStatus {
                AirLatchIOSPill(
                    text: status.lockStatus == .locked ? "Locked" : "Unlocked",
                    tone: status.lockStatus == .locked ? .amber : .green
                )
            } else if controller.peripheralManager.connectionState == .advertising {
                AirLatchIOSPill(text: "Ready", tone: .sky)
            }
        }
        .padding(16)
        .airLatchIOSCard(cornerRadius: 20, backgroundOverlay: gradient)
        .changeEffect(.shine, value: controller.latestMacStatus?.lockStatus)
    }

    private func remoteControlTiles(palette: AirLatchIOSPalette) -> some View {
        let connected = controller.isMacConnected

        return HStack(spacing: 12) {
            Button {
                lockTapPulse += 1
                controller.sendRemoteLock()
            } label: {
                VStack(alignment: .leading, spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(palette.amber.opacity(0.18))
                        Image(systemName: "lock.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.amber)
                    }
                    .frame(width: 34, height: 34)

                    Text("Lock Now")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.text)
                }
                .opacity(connected ? 1.0 : 0.48)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(15)
                .airLatchIOSCard(cornerRadius: 18)
            }
            .buttonStyle(AirLatchIOSTilePressStyle())
            .disabled(!connected)
            .changeEffect(
                .pulse(shape: RoundedRectangle(cornerRadius: 18, style: .continuous), style: palette.amber, drawingMode: .stroke),
                value: lockTapPulse
            )
            .sensoryFeedback(.impact(weight: .medium), trigger: lockTapPulse)

            Button {
                unlockTapPulse += 1
                controller.sendRemoteUnlock()
            } label: {
                VStack(alignment: .leading, spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(palette.emerald.opacity(0.18))
                        Image(systemName: "lock.open.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.emerald)
                    }
                    .frame(width: 34, height: 34)

                    Text("Unlock Mac")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.text)
                }
                .opacity(connected ? 1.0 : 0.48)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(15)
                .airLatchIOSCard(cornerRadius: 18)
            }
            .buttonStyle(AirLatchIOSTilePressStyle())
            .disabled(!connected)
            .changeEffect(
                .pulse(shape: RoundedRectangle(cornerRadius: 18, style: .continuous), style: palette.emerald, drawingMode: .stroke),
                value: unlockTapPulse
            )
            .sensoryFeedback(.impact(weight: .light), trigger: unlockTapPulse)
        }
    }

    private func pauseControlTile(palette: AirLatchIOSPalette) -> some View {
        let connected = controller.isMacConnected
        let isPaused = controller.latestMacStatus?.isPaused == true

        return Button {
            controller.togglePause30Minutes()
        } label: {
            HStack {
                Text(isPaused ? "Resume Auto-Lock" : "Pause Auto-Lock for 30 Minutes")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isPaused ? palette.emeraldText : palette.text)

                Spacer()

                Text(isPaused ? "Active" : "Snooze")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.muted)
            }
            .opacity(connected ? 1.0 : 0.48)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .airLatchIOSCard(cornerRadius: 18)
        }
        .buttonStyle(AirLatchIOSTilePressStyle())
        .disabled(!connected)
    }

    private func preferencesCard(palette: AirLatchIOSPalette) -> some View {
        VStack(spacing: 0) {
            toggleRow(title: "Keep Active in Background", isOn: $controller.isBeaconEnabled, palette: palette)
            hairlineDivider(palette: palette)
            toggleRow(
                title: "Require \(controller.localAuth.biometryDisplayName) Every Time",
                isOn: $controller.requireFaceIDForUnlock,
                palette: palette
            )
            hairlineDivider(palette: palette)
            toggleRow(title: "Notify When Mac Auto-Locks", isOn: $controller.notifyOnMacAutoLock, palette: palette)

            if controller.notifications.authorizationStatus != .authorized {
                hairlineDivider(palette: palette)
                HStack {
                    Text("Unlock Prompt Notifications")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.text)

                    Spacer()

                    Button("Allow") {
                        controller.requestNotificationPermission()
                    }
                    .buttonStyle(AirLatchIOSButtonStyle(variant: .neutral, compact: true, fullWidth: false))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .airLatchIOSCard(cornerRadius: 20)
    }

    private func toggleRow(title: String, isOn: Binding<Bool>, palette: AirLatchIOSPalette) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.text)
            Spacer()
            AirLatchIOSSwitch(isOn: isOn, accessibilityLabel: title)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private func hairlineDivider(palette: AirLatchIOSPalette) -> some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: 1)
    }

    private func mode3ConfirmationCard(_ request: PendingUnlockRequest, palette: AirLatchIOSPalette) -> some View {
        let requiresBiometry = controller.requireFaceIDForUnlock
        let promptText = requiresBiometry
            ? "You're back near your desk. Tap Unlock to authenticate with \(controller.localAuth.biometryDisplayName)."
            : "You're back near your desk. Tap Unlock to unlock your Mac."
        let unlockIcon = requiresBiometry ? controller.localAuth.biometrySystemImage : "lock.open.fill"

        return VStack(spacing: 16) {
            HStack {
                Text("UNLOCK REQUEST")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(palette.amberText)

                Spacer()

                AirLatchIOSPill(text: "\(controller.pendingCountdownSeconds)s", tone: .amber)
            }

            VStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(palette.amber.opacity(0.16))
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 25, weight: .medium))
                        .foregroundStyle(palette.amber)
                }
                .frame(width: 56, height: 56)

                Text(request.macName)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(palette.text)

                Text(promptText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.muted)
                    .multilineTextAlignment(.center)
            }
            .padding(.vertical, 4)

            HStack(spacing: 10) {
                Button("Ignore") {
                    controller.denyPendingUnlock()
                }
                .buttonStyle(AirLatchIOSButtonStyle(variant: .neutral))

                Button {
                    controller.approvePendingUnlock(requireBiometryCheck: requiresBiometry)
                } label: {
                    Label("Unlock Mac", systemImage: unlockIcon)
                }
                .buttonStyle(AirLatchIOSButtonStyle(variant: .primary))
            }
        }
        .padding(20)
        .airLatchIOSCard(
            cornerRadius: 22,
            borderColor: palette.amber.opacity(0.45),
            borderWidth: 1.5,
            shadowColor: palette.amber.opacity(0.18),
            shadowRadius: 22
        )
    }

    private func bannerView(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(color.opacity(0.28), lineWidth: 1)
            )
    }

    private var connectionBadge: (label: String, tone: AirLatchIOSPillTone) {
        switch controller.peripheralManager.connectionState {
        case .bluetoothUnavailable(let detail):
            return (detail, .rose)
        case .unpaired:
            return ("Not Paired", .muted)
        case .disabled:
            return ("Paused", .muted)
        case .advertising:
            return ("Waiting for Mac", .sky)
        case .centralAuthenticated:
            return ("Connected", .green)
        }
    }

    private var connectionSubtitle: String {
        switch controller.peripheralManager.connectionState {
        case .bluetoothUnavailable(let detail):
            return detail
        case .advertising:
            return "Ready nearby · Waiting for Mac"
        case .disabled:
            return "Background beacon paused"
        default:
            return "Not connected"
        }
    }

    private func modeLabel(_ mode: UnlockMode) -> String {
        switch mode {
        case .lockOnly: return "Lock Only"
        case .autoUnlock: return "Auto Unlock"
        case .confirmOnIPhone: return "Confirm"
        }
    }
}
