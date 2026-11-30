import SwiftUI

/// iOS Companion app entry point hosting the single-page dashboard and URL pairing handler.
@main
struct AirLatchiOSApp: App {
    @State private var controller = CompanionController()

    var body: some Scene {
        WindowGroup {
            CompanionHomeView(controller: controller)
                .onOpenURL { url in
                    controller.pair(fromURL: url)
                }
        }
    }
}
