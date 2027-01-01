import SwiftUI
import OpenDATACore

@main
struct OpenDATAApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    private var preferredScheme: ColorScheme? {
        switch model.settings.appearanceMode {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.machine)
                .environmentObject(model.scale)
                .environmentObject(model.grinder)
                .environmentObject(model.ai)
                .environmentObject(model.mcp)
                .environmentObject(model.closedLoop)
                .preferredColorScheme(preferredScheme)
                .onChange(of: scenePhase) { phase in
                    if phase == .active { model.handleAppDidBecomeActive() }
                }
        }
    }
}
