import SwiftUI

@main
struct DropPortApp: App {
    @State private var controller = PortalController()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(controller: controller)
        }
        .onChange(of: scenePhase) { _, newPhase in
            controller.handleScenePhaseChange(newPhase)
        }
    }
}
