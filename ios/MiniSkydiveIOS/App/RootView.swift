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
    @GestureState private var drawerDragOffset: CGFloat = 0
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
                    .offset(x: min(0, drawerDragOffset))
                    .transition(.move(edge: .leading))
                    .zIndex(2)
                    .simultaneousGesture(drawerDragGesture(width: drawerWidth))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .animation(reduceMotion ? nil : SkydiveTheme.Motion.standard, value: sidebar.isOpen)
            .animation(reduceMotion ? nil : SkydiveTheme.Motion.quick, value: drawerDragOffset)
            .simultaneousGesture(edgeOpenGesture)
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

    /// 侧边栏打开时向左拖动关闭（超过宽度 28% 或预测终点超过一半即关闭，否则回弹）。
    private func drawerDragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 16)
            .updating($drawerDragOffset) { value, state, _ in
                state = min(0, value.translation.width)
            }
            .onEnded { value in
                guard sidebar.isOpen else { return }
                if value.translation.width < -width * 0.28
                    || value.predictedEndTranslation.width < -width * 0.5 {
                    closeSidebar()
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
