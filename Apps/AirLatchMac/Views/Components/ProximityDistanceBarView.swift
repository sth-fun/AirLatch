import AirLatchProtocol
import SwiftUI

/// Horizontal distance bar matching the prototype meter track with emerald progress and amber lock boundary marker.
struct ProximityDistanceBarView: View {
    let currentDistanceMeters: Double?
    let lockDistanceMeters: Double

    @Environment(\.colorScheme) private var colorScheme

    private var maxScaleMeters: Double {
        max(8.5, lockDistanceMeters + 1.5)
    }

    var body: some View {
        let palette = AirLatchMacPalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                if let currentDistanceMeters {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(ProximityDistanceEstimator.formatMeters(currentDistanceMeters))
                            .font(.system(size: 18, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.text)
                            .contentTransition(.numericText())
                        Text("live distance")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                    }
                } else {
                    Text("Offline")
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.muted)
                }

                Spacer()

                Text("Lock past \(ProximityDistanceEstimator.formatMeters(lockDistanceMeters))")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                    .monospacedDigit()
            }

            GeometryReader { proxy in
                let width = max(1, proxy.size.width)
                let lockFraction = min(max(lockDistanceMeters / maxScaleMeters, 0.08), 0.96)
                let boundaryX = min(max(lockFraction * width - 1.5, 1), width - 4)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(palette.controlBackground)
                        .frame(height: 10)

                    if let currentDistanceMeters {
                        let fillFraction = min(max(currentDistanceMeters / maxScaleMeters, 0.05), 1.0)
                        Capsule()
                            .fill(fillColor(for: currentDistanceMeters, palette: palette))
                            .frame(width: max(10, width * fillFraction), height: 10)
                    }

                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(palette.amber)
                        .frame(width: 3, height: 18)
                        .offset(x: boundaryX)
                }
                .frame(height: 18)
            }
            .frame(height: 18)
            .animation(.easeOut(duration: 0.25), value: currentDistanceMeters)
        }
    }

    private func fillColor(for meters: Double, palette: AirLatchMacPalette) -> Color {
        if meters < lockDistanceMeters * 0.75 {
            return palette.emerald
        }
        if meters < lockDistanceMeters {
            return palette.amber
        }
        return palette.rose
    }
}
