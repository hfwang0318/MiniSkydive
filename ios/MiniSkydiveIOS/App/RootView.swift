import SwiftUI
import UIKit

/// 根视图：全局背景 + 极简语音球主页 + 左侧滑出的液态玻璃侧边栏 + 全屏任务详情页。
///
/// - 设置、当前会话、历史任务与关于全部收拢在侧边栏（点按左上角菜单按钮或从左边缘右滑打开）；
/// - 点击历史任务时通过 `fullScreenCover` 打开详情页，返回回到侧边栏（与主页）；
/// - 启动时只探测 iCTRL 连接状态（不自动拉起、不自动开启语音监听；主页初始为静止待命的语音球）。
struct RootView: View {
    let model: AppModel

    @State private var sidebar = SidebarState()
    @State private var detailRoute: HistoryDetailRoute?
    @State private var drawerDragTracker = SidebarDrawerDragTracker()
    @State private var drawerDragOffset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let drawerWidth = min(380, proxy.size.width * 0.90)
            ZStack(alignment: .leading) {
                SkydiveBackdrop()

                HomeScreen(model: model) {
                    openSidebar()
                }
                .accessibilityHidden(sidebar.isOpen)

                if sidebar.isOpen {
                    scrim
                        .transition(.opacity)
                        .zIndex(1)
                }

                if sidebar.isOpen {
                    SidebarView(
                        model: model,
                        sidebar: $sidebar,
                        onClose: { closeSidebar() },
                        onOpenRecord: { recordID in
                            detailRoute = HistoryDetailRoute(id: recordID)
                        }
                    )
                    .frame(width: drawerWidth)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .offset(x: drawerDragOffset)
                    .transition(.move(edge: .leading))
                    .zIndex(2)
                    .simultaneousGesture(drawerDragGesture(width: drawerWidth))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .animation(reduceMotion ? nil : SkydiveTheme.Motion.standard, value: sidebar.isOpen)
            .simultaneousGesture(edgeOpenGesture)
            .onChange(of: sidebar.isOpen) { _, _ in
                drawerDragTracker.reset()
                drawerDragOffset = 0
            }
        }
        .task {
            await model.refreshStatus()
        }
        // 点按灵动岛 / 锁屏实时状态（miniskydive://status）回到 App 时刷新连接状态。
        .onOpenURL { _ in
            Task { await model.refreshStatus() }
        }
        .fullScreenCover(item: $detailRoute) { route in
            TaskHistoryDetailScreen(model: model, recordID: route.id) {
                detailRoute = nil
            }
            .preferredColorScheme(nil)
        }
    }

    // MARK: - 遮罩

    private var scrim: some View {
        Color.black.opacity(0.34)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { closeSidebar() }
            .accessibilityLabel("关闭侧边栏")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { closeSidebar() }
    }

    // MARK: - 手势

    /// 从左边缘向右滑动打开侧边栏。
    private var edgeOpenGesture: some Gesture {
        DragGesture(minimumDistance: 24)
            .onEnded { value in
                guard !sidebar.isOpen else { return }
                guard value.startLocation.x < 32,
                      value.translation.width > 72,
                      abs(value.translation.height) < 90 else { return }
                openSidebar()
            }
    }

    /// 侧边栏打开时向左水平拖动关闭（必须水平向左为主才跟手；超过宽度 28% 或水平预测终点超过一半即关闭，
    /// 否则回弹）。垂直上下滚动列表不会触发，避免下滑误触收起侧边栏。
    private func drawerDragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard sidebar.isOpen else { return }
                drawerDragTracker.update(translation: value.translation)
                drawerDragOffset = drawerDragTracker.offset(translation: value.translation, drawerWidth: width)
            }
            .onEnded { value in
                guard sidebar.isOpen else {
                    drawerDragTracker.reset()
                    drawerDragOffset = 0
                    return
                }
                drawerDragTracker.update(translation: value.translation)
                let shouldClose = drawerDragTracker.shouldClose(
                    translation: value.translation,
                    predictedEndTranslation: value.predictedEndTranslation,
                    drawerWidth: width
                )
                drawerDragTracker.reset()
                if shouldClose {
                    drawerDragOffset = 0
                    closeSidebar()
                } else {
                    withAnimation(reduceMotion ? nil : SkydiveTheme.Motion.quick) {
                        drawerDragOffset = 0
                    }
                }
            }
    }

    // MARK: - 动作

    private func openSidebar() {
        dismissKeyboard()
        withAnimation(reduceMotion ? nil : SkydiveTheme.Motion.standard) {
            sidebar.open()
        }
    }

    private func closeSidebar() {
        dismissKeyboard()
        withAnimation(reduceMotion ? nil : SkydiveTheme.Motion.standard) {
            sidebar.close()
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }
}
