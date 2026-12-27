import CoreGraphics
import Foundation

/// 侧边栏分组：历史（当前会话 + 历史任务）/ 设置 / 关于（历史固定在第一个 tab）。
enum SidebarTab: String, CaseIterable, Identifiable, Equatable, Sendable {
    case records
    case settings
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .records: return "历史"
        case .settings: return "设置"
        case .about: return "关于"
        }
    }

    var systemImage: String {
        switch self {
        case .records: return "clock.arrow.circlepath"
        case .settings: return "slider.horizontal.3"
        case .about: return "info.circle"
        }
    }
}

/// 主页侧边栏的打开/关闭与当前分组状态（纯值类型，便于单元测试与手势联动）。
struct SidebarState: Equatable, Sendable {
    /// 是否展开。
    var isOpen: Bool = false
    /// 当前分组（默认打开排在第一位的「历史」）。
    var selectedTab: SidebarTab = .records

    /// 打开侧边栏（可同时指定分组）。
    mutating func open(tab: SidebarTab? = nil) {
        if let tab { selectedTab = tab }
        isOpen = true
    }

    /// 关闭侧边栏。
    mutating func close() {
        isOpen = false
    }

    /// 切换打开/关闭。
    mutating func toggle() {
        isOpen.toggle()
    }

    /// 切换分组（自动保持展开）。
    mutating func select(_ tab: SidebarTab) {
        selectedTab = tab
        isOpen = true
    }
}

/// 侧边栏「向左拖动关闭」手势的方向判定（纯值类型，便于单元测试）：
/// 只认水平向左为主的拖动；在设置 / 历史列表里上下滚动时（哪怕带一点向左偏移）直接拒绝，
/// 避免下滑误触把侧边栏收起。
struct SidebarDrawerDragTracker: Equatable, Sendable {
    /// 是否已判定为「向左拖动关闭侧边栏」。
    private(set) var isEngaged = false
    /// 是否已判定为「忽略本次手势」（垂直滚动 / 向右 / 斜向拖动）。
    private(set) var isRejected = false

    /// 判定方向前需要移动的最小距离（pt）。
    static let engageDistance: CGFloat = 18
    /// 水平位移至少要是垂直位移的多少倍才判定为水平拖动。
    static let horizontalRatio: CGFloat = 1.8

    /// 根据累计位移更新方向判定；一旦判定为水平拖动或拒绝，本次手势不再改变结论。
    mutating func update(translation: CGSize) {
        guard !isEngaged, !isRejected else { return }
        let dx = -translation.width
        let dy = abs(translation.height)
        guard abs(translation.width) >= Self.engageDistance || dy >= Self.engageDistance else { return }
        if dx >= Self.engageDistance, dy <= dx / Self.horizontalRatio {
            isEngaged = true
        } else {
            isRejected = true
        }
    }

    /// 重置为下一次手势的初始状态。
    mutating func reset() {
        isEngaged = false
        isRejected = false
    }

    /// 侧边栏跟手偏移量（≤ 0）；未判定为水平拖动时为 0。
    func offset(translation: CGSize, drawerWidth: CGFloat) -> CGFloat {
        guard isEngaged else { return 0 }
        return max(-max(drawerWidth, 0), min(0, translation.width))
    }

    /// 松手时是否关闭侧边栏：必须已判定为水平拖动，且结束/预测终点仍以水平向左为主。
    func shouldClose(translation: CGSize, predictedEndTranslation: CGSize, drawerWidth: CGFloat) -> Bool {
        guard isEngaged, drawerWidth > 0 else { return false }
        let dx = -translation.width
        let dy = abs(translation.height)
        guard dx >= Self.engageDistance, dx >= dy * 1.2 else { return false }
        if dx >= drawerWidth * 0.28 {
            return true
        }
        let predictedDX = -predictedEndTranslation.width
        let predictedDY = abs(predictedEndTranslation.height)
        return predictedDX >= drawerWidth * 0.5
            && predictedDX >= predictedDY * Self.horizontalRatio
    }
}
