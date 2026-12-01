import AirLatchProtocol
import AirLatchProximity
import SwiftUI

struct AutoLockSettingsTab: View {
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
                    presetButton(title: String(localized: "Close · 2 m"), meters: 2.0)
                    presetButton(title: String(localized: "Standard · 3.5 m"), meters: 3.5)
                    presetButton(title: String(localized: "Far · 6 m"), meters: 6.0)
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
                    title: String(localized: "Don't lock during calls or meetings"),
                    subtitle: String(localized: "Keeps screen awake while microphone or camera is active"),
                    isOn: Binding(
                        get: { controller.config.suppressLockDuringMediaCalls },
                        set: { val in controller.updateConfig { $0.suppressLockDuringMediaCalls = val } }
                    )
                )

                AirLatchHairline()

                AirLatchMacToggleRow(
                    title: String(localized: "Don't lock while typing or moving mouse"),
                    subtitle: String(localized: "Assumes you are actively using this Mac"),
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
                        Text(showAdvanced ? String(localized: "Hide") : String(localized: "Expand"))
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
                            Button(calibrationButtonTitle(for: .oneMeter, idleTitle: String(localized: "Sample 1 m"))) {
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
                            Button(calibrationButtonTitle(for: .threeMeters, idleTitle: String(localized: "Sample 3 m"))) {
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
                                smoothingButton(String(localized: "Relaxed"), preset: .steady)
                                smoothingButton(String(localized: "Balanced"), preset: .balanced)
                                smoothingButton(String(localized: "Fast"), preset: .responsive)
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
            telemetryStat(String(localized: "Live RSSI"), value: liveRSSIValue, palette: palette)
            Spacer()
            telemetryStat(String(localized: "1 m Ref"), value: refValue, palette: palette)
            Spacer()
            telemetryStat(String(localized: "Slope n"), value: slopeValue, palette: palette)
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
            return String(localized: "Sampling \(collected)/\(target)...")
        }
        return idleTitle
    }

    private func calibrationFeedback(palette: AirLatchMacPalette) -> (message: String, color: Color)? {
        switch controller.calibrationStatus {
        case .idle:
            return nil
        case .sampling(let point, let collected, let target):
            return (
                String(localized: "Hold still at \(Int(point.distanceMeters)) m while AirLatch samples BLE signal (\(collected)/\(target))..."),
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
            return String(localized: "Your Mac locks automatically once your iPhone stays farther than \(lockLabel).")
        }
        var previewConfig = controller.config
        if let sliderPreviewMeters {
            previewConfig.setAwayLockDistanceMeters(sliderPreviewMeters)
        }
        let unlockLabel = ProximityDistanceEstimator.formatMeters(previewConfig.unlockDistanceMeters)
        return String(localized: "Locks past \(lockLabel), and unlocks again when you return within \(unlockLabel).")
    }

    private func addEnteredSSID() {
        let trimmed = newSSID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        controller.addTrustedWiFi(trimmed)
        newSSID = ""
    }
}
