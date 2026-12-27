import Foundation

/// 侧边栏分组：设置 / 记录（当前会话 + 历史任务）/ 关于。
enum SidebarTab: String, CaseIterable, Identifiable, Equatable, Sendable {
    case settings
    case records
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .settings: return "设置"
        case .records: return "记录"
        case .about: return "关于"
        }
    }

    var systemImage: String {
        switch self {
        case .settings: return "slider.horizontal.3"
        case .records: return "clock.arrow.circlepath"
        case .about: return "info.circle"
        }
    }
}

/// 主页侧边栏的打开/关闭与当前分组状态（纯值类型，便于单元测试与手势联动）。
struct SidebarState: Equatable, Sendable {
    /// 是否展开。
    var isOpen: Bool = false
    /// 当前分组。
    var selectedTab: SidebarTab = .settings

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
