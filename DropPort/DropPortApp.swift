import SwiftData
import SwiftUI

@main
struct DropPortApp: App {
    @State private var controller = PortalController()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(controller: controller)
                .onOpenURL { url in
                    controller.handleIncomingURL(url)
                }
                .task {
                    await controller.importPendingShareHandoffs(autoStartPortalIfImported: false)
                }
        }
        .modelContainer(controller.historyStore.container)
        .onChange(of: scenePhase) { _, newPhase in
            controller.handleScenePhaseChange(newPhase)
        }
    }
}
