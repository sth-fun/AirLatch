import AirLatchProtocol
import AirLatchProximity
import SwiftUI

// MARK: - Prototype Color Palette

/// Color palette matching the AirLatch macOS redesign prototype across Dark and Light appearances.
struct AirLatchMacPalette: Sendable {
    let colorScheme: ColorScheme

    var isDark: Bool {
        colorScheme == .dark
    }

    var popoverBackground: Color {
        isDark
            ? Color(red: 27 / 255, green: 30 / 255, blue: 37 / 255)
            : Color(red: 251 / 255, green: 252 / 255, blue: 255 / 255)
    }

    var windowBackground: Color {
        isDark
            ? Color(red: 27 / 255, green: 30 / 255, blue: 37 / 255)
            : Color(red: 252 / 255, green: 253 / 255, blue: 255 / 255)
    }

    var sidebarBackground: Color {
        isDark
            ? Color(red: 19 / 255, green: 22 / 255, blue: 27 / 255)
            : Color(red: 241 / 255, green: 245 / 255, blue: 250 / 255)
    }

    var cardBackground: Color {
        isDark
            ? Color.white.opacity(0.055)
            : Color.white.opacity(0.88)
    }

    var controlBackground: Color {
        isDark
            ? Color.white.opacity(0.11)
            : Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255).opacity(0.075)
    }

    var controlHoverBackground: Color {
        isDark
            ? Color.white.opacity(0.16)
            : Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255).opacity(0.12)
    }

    var border: Color {
        isDark
            ? Color.white.opacity(0.13)
            : Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255).opacity(0.13)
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
            : Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255).opacity(0.045)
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

// MARK: - Status Pill

enum AirLatchMacPillTone {
    case green
    case amber
    case sky
    case rose
    case muted
}

/// Compact capsule badge with prototype tinting and typography.
struct AirLatchMacPill: View {
    let text: String
    let tone: AirLatchMacPillTone

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = AirLatchMacPalette(colorScheme: colorScheme)
        let (fg, bg) = colors(palette: palette)

        Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(bg, in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
    }

    private func colors(palette: AirLatchMacPalette) -> (Color, Color) {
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

// MARK: - Compact Pill Switch

/// Prototype 40x22 pt capsule toggle switch replacing oversized native macOS toggles.
struct AirLatchMacSwitch: View {
    @Binding var isOn: Bool
    var accessibilityLabel: String = String(localized: "Toggle")

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let palette = AirLatchMacPalette(colorScheme: colorScheme)

        Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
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
        .opacity(isEnabled ? 1.0 : 0.5)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(isOn ? String(localized: "On") : String(localized: "Off"))
        .accessibilityAddTraits(.isToggle)
    }
}

// MARK: - Clean Track Slider (Zero Ticks)

/// Smooth horizontal slider with emerald progress fill and circular white thumb without macOS tick marks.
struct AirLatchCleanSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0.5
    var onEditingEnded: ((Double) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let palette = AirLatchMacPalette(colorScheme: colorScheme)
        let span = max(0.001, range.upperBound - range.lowerBound)
        let fraction = min(max((value - range.lowerBound) / span, 0), 1)
        let thumbSize: CGFloat = 16

        GeometryReader { proxy in
            let usableWidth = max(1, proxy.size.width - thumbSize)
            let thumbX = fraction * usableWidth
            let fillWidth = thumbX + (thumbSize * 0.5)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(palette.controlBackground)
                    .frame(height: 6)

                Capsule()
                    .fill(palette.emerald)
                    .frame(width: max(6, fillWidth), height: 6)

                Circle()
                    .fill(Color.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.black.opacity(0.08), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.32), radius: 3, y: 1)
                    .offset(x: thumbX)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard isEnabled else { return }
                        let clamped = snappedValue(at: gesture.location.x, thumbSize: thumbSize, usableWidth: usableWidth, span: span)
                        if abs(clamped - value) > 0.001 {
                            value = clamped
                        }
                    }
                    .onEnded { gesture in
                        guard isEnabled else { return }
                        let finalValue = snappedValue(at: gesture.location.x, thumbSize: thumbSize, usableWidth: usableWidth, span: span)
                        if abs(finalValue - value) > 0.001 {
                            value = finalValue
                        }
                        onEditingEnded?(finalValue)
                    }
            )
        }
        .frame(height: 18)
        .opacity(isEnabled ? 1.0 : 0.5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lock Distance")
        .accessibilityValue(ProximityDistanceEstimator.formatMeters(value))
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            let delta = step > 0 ? step : 0.1
            let rawNext: Double = switch direction {
            case .increment: value + delta
            case .decrement: value - delta
            @unknown default: value
            }
            let updated = quantized(rawNext)
            value = updated
            onEditingEnded?(updated)
        }
    }

    private func snappedValue(at locationX: CGFloat, thumbSize: CGFloat, usableWidth: CGFloat, span: Double) -> Double {
        let rawX = min(max(locationX - (thumbSize * 0.5), 0), usableWidth)
        let pct = rawX / usableWidth
        return quantized(range.lowerBound + pct * span)
    }

    private func quantized(_ rawValue: Double) -> Double {
        let snapped = step > 0 ? (rawValue / step).rounded() * step : rawValue
        let rounded = (snapped * 1000).rounded() / 1000
        return min(max(rounded, range.lowerBound), range.upperBound)
    }
}

// MARK: - Prototype Button Style

enum AirLatchMacButtonVariant {
    case neutral
    case primary
    case danger
    case amber
}

/// Custom flat rounded button matching the prototype `.a-btn` family (zero default accent green labels).
struct AirLatchMacButtonStyle: ButtonStyle {
    var variant: AirLatchMacButtonVariant = .neutral
    var compact: Bool = false
    var fullWidth: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        StyledButtonBody(
            configuration: configuration,
            variant: variant,
            compact: compact,
            fullWidth: fullWidth
        )
    }

    private struct StyledButtonBody: View {
        let configuration: Configuration
        let variant: AirLatchMacButtonVariant
        let compact: Bool
        let fullWidth: Bool

        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovering = false

        var body: some View {
            let palette = AirLatchMacPalette(colorScheme: colorScheme)
            let appearance = resolvedAppearance(palette: palette)

            configuration.label
                .font(.system(size: compact ? 11.5 : 12, weight: appearance.weight))
                .foregroundStyle(appearance.foreground)
                .padding(.horizontal, compact ? 10 : 12)
                .padding(.vertical, compact ? 5 : 6.5)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .background(appearance.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(appearance.border, lineWidth: appearance.borderWidth)
                )
                .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.78 : (isHovering ? 0.90 : 1.0)))
                .scaleEffect(configuration.isPressed && isEnabled ? 0.985 : 1.0)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .onHover { hovering in
                    isHovering = hovering
                }
        }

        private func resolvedAppearance(
            palette: AirLatchMacPalette
        ) -> (foreground: Color, background: Color, border: Color, borderWidth: CGFloat, weight: Font.Weight) {
            switch variant {
            case .neutral:
                return (
                    palette.text,
                    isHovering ? palette.controlHoverBackground : palette.controlBackground,
                    .clear,
                    0,
                    .medium
                )
            case .primary:
                return (
                    palette.emeraldInk,
                    palette.emerald,
                    .clear,
                    0,
                    .semibold
                )
            case .danger:
                return (
                    palette.rose,
                    palette.rose.opacity(isHovering ? 0.24 : 0.16),
                    palette.rose.opacity(0.30),
                    1,
                    .semibold
                )
            case .amber:
                return (
                    palette.amberInk,
                    palette.amber,
                    .clear,
                    0,
                    .semibold
                )
            }
        }
    }
}

// MARK: - Card, Hairline & Toggle Row Helpers

private struct AirLatchMacCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let palette = AirLatchMacPalette(colorScheme: colorScheme)
        content
            .background(
                palette.cardBackground,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: 1)
            )
            .shadow(color: palette.cardShadow, radius: 4, y: 1)
    }
}

extension View {
    /// Applies the subtle hairline card container matching `.luminare-card` in the prototype.
    func airLatchMacCard(cornerRadius: CGFloat = 12) -> some View {
        modifier(AirLatchMacCardModifier(cornerRadius: cornerRadius))
    }
}

/// Crisp 1 pt horizontal divider using the prototype hairline color.
struct AirLatchHairline: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(AirLatchMacPalette(colorScheme: colorScheme).hairline)
            .frame(height: 1)
    }
}

/// Hairline-friendly toggle row with optional subtitle and custom 40x22 pill switch.
struct AirLatchMacToggleRow: View {
    let title: String
    var subtitle: String?
    @Binding var isOn: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = AirLatchMacPalette(colorScheme: colorScheme)

        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.text)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            AirLatchMacSwitch(isOn: $isOn, accessibilityLabel: title)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

/// Unified flat dropdown selector matching the Menu Bar and Settings control aesthetic.
struct AirLatchMacDropdownMenu<Option: Hashable>: View {
    let options: [Option]
    let selection: Option
    let label: (Option) -> String
    var accessibilityLabel: String?
    let onSelect: (Option) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        let palette = AirLatchMacPalette(colorScheme: colorScheme)

        Menu {
            ForEach(options, id: \.self) { option in
                Button {
                    onSelect(option)
                } label: {
                    HStack {
                        Text(label(option))
                        if option == selection {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(label(selection))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.text)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(palette.muted)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(
                isHovering ? palette.controlHoverBackground : palette.controlBackground,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: 1)
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering in
            isHovering = hovering
        }
        .accessibilityLabel(accessibilityLabel ?? label(selection))
    }
}

/// Unified single-line text or secure input field with focus border feedback.
struct AirLatchMacInputField: View {
    let prompt: String
    @Binding var text: String
    var isSecure: Bool = false
    var onSubmit: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isFocused: Bool

    var body: some View {
        let palette = AirLatchMacPalette(colorScheme: colorScheme)

        Group {
            if isSecure {
                SecureField("", text: $text, prompt: Text(prompt))
            } else {
                TextField("", text: $text, prompt: Text(prompt))
            }
        }
        .labelsHidden()
        .textFieldStyle(.plain)
        .font(.system(size: 12))
        .foregroundStyle(palette.text)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            palette.controlBackground,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isFocused ? palette.emerald.opacity(0.65) : palette.hairline,
                    lineWidth: isFocused ? 1.25 : 1
                )
        )
        .focused($isFocused)
        .onSubmit {
            onSubmit?()
        }
    }
}
