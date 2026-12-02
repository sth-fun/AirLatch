import AppKit
import SwiftUI

@MainActor
final class AirLatchAppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AirLatchAppDelegate?

    var onWillTerminate: (@MainActor () -> Void)?
    private var windowCloseObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        applyAppIcon()

        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                self?.restoreAccessoryPolicyIfNoMainWindowRemains()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let windowCloseObserver {
            NotificationCenter.default.removeObserver(windowCloseObserver)
            self.windowCloseObserver = nil
        }
        onWillTerminate?()
    }

    /// Ensures the real bundled app icon is bound to `NSApp` and refreshed in the Dock tile.
    func applyAppIcon() {
        guard let icon = Bundle.main.image(forResource: "AppIcon")
            ?? NSImage(named: "AppIcon")
            ?? NSImage(named: "BrandMark") else {
            return
        }
        NSApp.applicationIconImage = icon
        NSApp.dockTile.display()
    }

    /// Switches to a regular foreground activation policy with the app icon before showing Settings.
    func prepareForSettingsWindow() {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        applyAppIcon()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func restoreAccessoryPolicyIfNoMainWindowRemains() {
        let hasVisibleMainWindow = NSApp.windows.contains { window in
            window.isVisible && window.canBecomeMain && window.level == .normal
        }
        if !hasVisibleMainWindow && NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

/// Menu bar utility entry point (`LSUIElement = true`) hosting the popover and settings window.
@main
struct AirLatchMacApp: App {
    @NSApplicationDelegateAdaptor(AirLatchAppDelegate.self) private var appDelegate
    @State private var controller = AirLatchMacController()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(controller: controller)
        } label: {
            HStack(spacing: 4) {
                Image(controller.menuBarIconName)
                    .renderingMode(.template)
                if let distanceText = controller.menuBarDistanceText {
                    Text(distanceText)
                        .monospacedDigit()
                }
            }
            .accessibilityLabel(controller.menuBarAccessibilityLabel)
            .onAppear {
                appDelegate.onWillTerminate = { [controller] in
                    controller.shutdown()
                }
            }
        }
        .menuBarExtraStyle(.window)

        Window("AirLatch Settings", id: "settings") {
            SettingsView(controller: controller)
                .onAppear {
                    appDelegate.prepareForSettingsWindow()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 780, height: 580)
    }
}
