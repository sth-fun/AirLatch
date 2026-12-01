import SwiftUI

// MARK: - iOS Prototype Palette & Design Primitives

struct AirLatchIOSPalette: Sendable {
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

enum AirLatchIOSPillTone {
    case green
    case amber
    case sky
    case rose
    case muted
}

struct AirLatchIOSPill: View {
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

struct AirLatchIOSSwitch: View {
    @Binding var isOn: Bool
    var accessibilityLabel: String = String(localized: "Toggle")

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
        .accessibilityValue(isOn ? String(localized: "On") : String(localized: "Off"))
        .accessibilityAddTraits(.isToggle)
    }
}

enum AirLatchIOSButtonVariant {
    case neutral
    case primary
    case amber
}

struct AirLatchIOSButtonStyle: ButtonStyle {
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

struct AirLatchIOSTilePressStyle: ButtonStyle {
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

extension View {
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
