import AppKit
import SwiftUI

@MainActor
final class AirLatchAppDelegate: NSObject, NSApplicationDelegate {
    var onWillTerminate: (@MainActor () -> Void)?

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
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
            Image(controller.menuBarIconName)
                .renderingMode(.template)
                .accessibilityLabel("AirLatch")
                .onAppear {
                    appDelegate.onWillTerminate = { [controller] in
                        controller.shutdown()
                    }
                }
        }
        .menuBarExtraStyle(.window)

        Window("AirLatch Settings", id: "settings") {
            SettingsView(controller: controller)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 780, height: 580)
    }
}
