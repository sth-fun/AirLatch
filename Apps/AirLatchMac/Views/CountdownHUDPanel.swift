import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
private final class CountdownHUDModel {
    var remainingSeconds: TimeInterval = 0
    var onCancel: (() -> Void)?
    var onPause30Minutes: (() -> Void)?
}

private struct CountdownHUDContentView: View {
    let model: CountdownHUDModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = AirLatchMacPalette(colorScheme: colorScheme)

        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.amber.opacity(0.16))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(palette.amber.opacity(0.35), lineWidth: 1)
                    )
                Image(systemName: "timer")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(palette.amber)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text("Locking Mac in \(max(0, Int(ceil(model.remainingSeconds))))s")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(palette.text)
                    .contentTransition(.numericText())
                Text("Your iPhone moved away")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.muted)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Button("Cancel") {
                    model.onCancel?()
                }
                .buttonStyle(AirLatchMacButtonStyle(variant: .neutral))

                Button("Pause 30m") {
                    model.onPause30Minutes?()
                }
                .buttonStyle(AirLatchMacButtonStyle(variant: .amber))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 410)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .background(
            palette.popoverBackground.opacity(palette.isDark ? 0.90 : 0.88),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(palette.amber.opacity(0.45), lineWidth: 1)
        )
    }
}

/// Non-activating floating HUD panel shown during `awayPending` without stealing focus.
@MainActor
final class CountdownHUDPanelController {
    private let model = CountdownHUDModel()
    private var panel: NSPanel?

    func show(
        remainingSeconds: TimeInterval,
        onCancel: @escaping () -> Void,
        onPause30Minutes: @escaping () -> Void
    ) {
        model.remainingSeconds = remainingSeconds
        model.onCancel = onCancel
        model.onPause30Minutes = onPause30Minutes

        let panel = ensurePanel()
        if let contentView = panel.contentView {
            contentView.layoutSubtreeIfNeeded()
            let fitting = contentView.fittingSize
            let targetSize = NSSize(width: max(410, fitting.width), height: max(58, fitting.height))
            if abs(panel.frame.width - targetSize.width) > 1 || abs(panel.frame.height - targetSize.height) > 1 {
                panel.setContentSize(targetSize)
            }
        }
        positionTopCenter(panel)
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }

        let hostingView = NSHostingView(rootView: CountdownHUDContentView(model: model))
        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        let initialSize = NSSize(width: max(410, fitting.width), height: max(58, fitting.height))
        hostingView.frame = NSRect(origin: .zero, size: initialSize)

        let created = NSPanel(
            contentRect: hostingView.frame,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        created.isFloatingPanel = true
        created.level = .floating
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.hidesOnDeactivate = false
        created.contentView = hostingView
        panel = created
        return created
    }

    private func positionTopCenter(_ panel: NSPanel) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visibleFrame = screen.visibleFrame
        let size = panel.frame.size
        let originX = visibleFrame.midX - (size.width / 2)
        let originY = visibleFrame.maxY - size.height - 20
        panel.setFrameOrigin(NSPoint(x: originX, y: originY))
    }
}
