import AirLatchProtocol
import Pow
import SwiftUI
import UIKit

// MARK: - Companion Home View

/// Pixel-faithful iOS companion console matching the Apple hardware proximity aura prototype
/// without iOS NavigationStack Liquid Glass toolbar distortion.
struct CompanionHomeView: View {
    private static let macDownloadURLString = "https://airlatch.sthfun.app"
    private static let macDownloadDisplayHost = "airlatch.sthfun.app"

    @Bindable var controller: CompanionController

    @Environment(\.colorScheme) private var colorScheme
    @State private var isShowingScanner = false
    @State private var manualLinkInput = ""
    @State private var showUnpairConfirmation = false
    @State private var isBeaconAnimating = false
    @State private var lockTapPulse = 0
    @State private var unlockTapPulse = 0
    @State private var didCopyMacLink = false
    @State private var copyFeedbackTask: Task<Void, Never>?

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

                macCompanionGuideCard(palette: palette)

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

                versionFooter(palette: palette)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .onDisappear {
            copyFeedbackTask?.cancel()
            copyFeedbackTask = nil
            didCopyMacLink = false
        }
    }

    private func macCompanionGuideCard(palette: AirLatchIOSPalette) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(palette.controlBackground)
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.text)
                }
                .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Need the Mac App?")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.text)

                    Text("Free & open source · macOS 14+")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.muted)
                }
            }

            Text("Open this link on your Mac to install AirLatch, then go to Settings → Devices to scan the pairing QR code.")
                .font(.system(size: 12.5))
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Image(systemName: "globe")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.emeraldText)

                Text(Self.macDownloadDisplayHost)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.text)
                    .textSelection(.enabled)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                palette.controlBackground,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: 1)
            )

            HStack(spacing: 8) {
                Button {
                    copyMacDownloadLink()
                } label: {
                    Label(
                        didCopyMacLink ? String(localized: "Copied") : String(localized: "Copy Link"),
                        systemImage: didCopyMacLink ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(AirLatchIOSButtonStyle(variant: .neutral, compact: true))
                .sensoryFeedback(.success, trigger: didCopyMacLink)

                if let macDownloadURL = URL(string: Self.macDownloadURLString) {
                    ShareLink(
                        item: macDownloadURL,
                        subject: Text("AirLatch for macOS"),
                        message: Text("Install AirLatch on your Mac to pair with your iPhone.")
                    ) {
                        Label("Send to Mac", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(AirLatchIOSButtonStyle(variant: .neutral, compact: true))
                }
            }
        }
        .padding(16)
        .airLatchIOSCard()
    }

    private func copyMacDownloadLink() {
        UIPasteboard.general.string = Self.macDownloadURLString
        didCopyMacLink = true
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            didCopyMacLink = false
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

                    versionFooter(palette: palette)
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
                    text: status.lockStatus == .locked
                        ? String(localized: "Locked")
                        : String(localized: "Unlocked"),
                    tone: status.lockStatus == .locked ? .amber : .green
                )
            } else if controller.peripheralManager.connectionState == .advertising {
                AirLatchIOSPill(text: String(localized: "Ready"), tone: .sky)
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
                Text(
                    isPaused
                        ? String(localized: "Resume Auto-Lock")
                        : String(localized: "Pause Auto-Lock for 30 Minutes")
                )
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isPaused ? palette.emeraldText : palette.text)

                Spacer()

                Text(isPaused ? String(localized: "Active") : String(localized: "Snooze"))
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
            toggleRow(
                title: String(localized: "Keep Active in Background"),
                isOn: $controller.isBeaconEnabled,
                palette: palette
            )
            hairlineDivider(palette: palette)
            toggleRow(
                title: String(localized: "Require \(controller.localAuth.biometryDisplayName) Every Time"),
                isOn: $controller.requireFaceIDForUnlock,
                palette: palette
            )
            hairlineDivider(palette: palette)
            toggleRow(
                title: String(localized: "Notify When Mac Auto-Locks"),
                isOn: $controller.notifyOnMacAutoLock,
                palette: palette
            )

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
            ? String(localized: "You're back near your desk. Tap Unlock to authenticate with \(controller.localAuth.biometryDisplayName).")
            : String(localized: "You're back near your desk. Tap Unlock to unlock your Mac.")
        let unlockIcon = requiresBiometry ? controller.localAuth.biometrySystemImage : "lock.open.fill"

        return VStack(spacing: 16) {
            HStack {
                Text("UNLOCK REQUEST")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(palette.amberText)

                Spacer()

                AirLatchIOSPill(text: String(localized: "\(controller.pendingCountdownSeconds)s"), tone: .amber)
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
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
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
            return (String(localized: "Not Paired"), .muted)
        case .disabled:
            return (String(localized: "Paused"), .muted)
        case .advertising:
            return (String(localized: "Waiting for Mac"), .sky)
        case .centralAuthenticated:
            return (String(localized: "Connected"), .green)
        }
    }

    private var connectionSubtitle: String {
        switch controller.peripheralManager.connectionState {
        case .bluetoothUnavailable(let detail):
            return detail
        case .advertising:
            return String(localized: "Ready nearby · Waiting for Mac")
        case .disabled:
            return String(localized: "Background beacon paused")
        default:
            return String(localized: "Not connected")
        }
    }

    private func modeLabel(_ mode: UnlockMode) -> String {
        switch mode {
        case .lockOnly: return String(localized: "Lock Only")
        case .autoUnlock: return String(localized: "Auto Unlock")
        case .confirmOnIPhone: return String(localized: "Confirm")
        }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    private var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    private func versionFooter(palette: AirLatchIOSPalette) -> some View {
        Text("AirLatch \(appVersion) (Build \(buildNumber))")
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(palette.subtle)
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
    }
}
