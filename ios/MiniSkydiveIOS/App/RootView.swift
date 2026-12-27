import SwiftUI

/// 根视图：全局背景 + 主界面，右上角齿轮以 sheet 打开设置。
struct RootView: View {
    let model: AppModel
    @State private var showSettings = false

    var body: some View {
        ZStack {
            SkydiveBackdrop()
            MainScreen(model: model) {
                showSettings = true
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsScreen(model: model, initialSettings: model.settings)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationBackground(.clear)
                .presentationCornerRadius(28)
        }
        .task {
            await model.refreshStatus()
            model.ensureAutoLiveListening()
        }
        // 点按灵动岛 / 锁屏实时状态（miniskydive://status）回到 App 时刷新连接状态。
        .onOpenURL { _ in
            Task { await model.refreshStatus() }
        }
    }
}
