import Foundation

/// 灵动岛 / 锁屏实时状态（Live Activity）要展示的内容快照。
///
/// Domain 层不依赖 ActivityKit：由 `AppModel` 根据当前状态组装，Infrastructure 层映射为活动内容。
struct LiveActivityStatus: Equatable, Sendable {
    /// 状态阶段：与灵动岛上的图标/文案一一对应。
    enum Phase: String, Equatable, Sendable {
        /// 后台待命（未在监听、没有任务在跑）。
        case idle
        /// 正在聆听 / 录音 / 启动麦克风。
        case listening
        /// 模型思考、识别语音、验证结果。
        case thinking
        /// 正在执行一个屏幕动作。
        case acting
        case completed
        case failed
        case stopped
    }

    var phase: Phase
    /// 主状态文案（如「正在聆听…」「思考中…」「执行动作」）。
    var headline: String
    /// 第二行说明（中间识别文本、动作原文、完成摘要、错误原因）。
    var detail: String
    /// 当前任务目标（无任务时为空）。
    var goal: String
    /// 当前步骤序号（从 1 开始；0 表示尚无步骤）。
    var step: Int
    /// 是否有可停止的任务在运行（灵动岛展开态据此显示「停止任务」按钮）。
    var canStop: Bool = false
    /// 聆听时的输入音量（0…1，量化分档）：灵动岛/锁屏用它驱动语音波形反馈；其它阶段为 0。
    var audioLevel: Double = 0
}

/// 灵动岛 / 锁屏实时状态控制器抽象。
///
/// 生命周期由 `AppModel` 按前后台切换控制：离开前台时 `start`，后台状态变化时 `update`，
/// 回到前台时 `end`。具体实现（`TaskLiveActivityController`）使用 ActivityKit；
/// 测试与模拟器不启动真实活动时注入假实现。
@MainActor
protocol LiveActivityControlling: AnyObject {
    /// 当前是否有正在展示的实时活动。
    var isActive: Bool { get }
    /// 开始展示（已有活动则原地更新）；不可用（用户关闭实时活动/系统不允许）时静默忽略。
    func start(status: LiveActivityStatus)
    /// 更新内容；当前没有活动时忽略（不会在后台擅自开始新的活动）。
    func update(status: LiveActivityStatus)
    /// 结束并立即移除实时活动。
    func end()
}
