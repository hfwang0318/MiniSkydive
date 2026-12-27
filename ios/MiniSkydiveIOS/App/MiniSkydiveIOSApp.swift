import SwiftUI

@main
struct MiniSkydiveIOSApp: App {
    @State private var model = AppModel(container: .live())
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                // 跟随系统浅色 / 深色模式
                .preferredColorScheme(nil)
                .onChange(of: scenePhase) { _, newPhase in
                    model.onScenePhaseChange(newPhase)
                }
        }
    }
}
