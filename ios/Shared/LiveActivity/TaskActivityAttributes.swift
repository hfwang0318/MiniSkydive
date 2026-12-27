import ActivityKit
import Foundation

/// MiniSkydive 实时状态 Live Activity 的活动属性与内容状态。
///
/// 这个文件同时编译进主 App（`MiniSkydiveIOS`）与 Widget 扩展（`MiniSkydiveWidgets`）：
/// ActivityKit 要求两端使用**完全一致**的类型与字段，否则系统无法解码活动内容。
/// 注意：只能依赖 Foundation / ActivityKit，不要引用 UIKit 或 App 内其它类型。
struct TaskActivityAttributes: ActivityAttributes {

    /// 随状态更新而变化的内容。
    struct ContentState: Codable, Hashable {
        /// 阶段：决定图标、强调色与短标签。
        enum Phase: String, Codable, Hashable {
            case idle
            case listening
            case thinking
            case acting
            case completed
            case failed
            case stopped
        }

        /// 阶段。
        var phase: Phase
        /// 主状态文案（如「正在聆听…」「正在思考…」）。
        var headline: String
        /// 第二行说明（中间识别文本、动作原文、完成摘要、错误原因）。
        var detail: String
        /// 当前任务目标（无任务时为空）。
        var goal: String
        /// 当前步骤序号（从 1 开始；0 表示尚无步骤）。
        var step: Int
        /// 是否有可停止的任务在运行（为 true 时展开态显示「停止任务」按钮）。
        var canStop: Bool
        /// 最近一次状态变化的时间。
        var updatedAt: Date
        /// 聆听时的输入音量（0…1，App 侧按 4 档量化后低频推送）；其它阶段为 0。
        var audioLevel: Double = 0
    }

    /// 活动创建时间（整条活动期间不变）。
    var startedAt: Date
}

extension TaskActivityAttributes.ContentState {
    /// 展开态/锁屏的副文案：优先 detail，其次 goal；都没有时给一句占位。
    var secondaryLine: String {
        let trimmedDetail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDetail.isEmpty { return trimmedDetail }
        let trimmedGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedGoal.isEmpty { return trimmedGoal }
        return "MiniSkydive"
    }

    /// 底部目标行：有目标时显示目标，没有时显示应用名。
    var goalLine: String {
        let trimmedGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedGoal.isEmpty ? "MiniSkydive" : trimmedGoal
    }
}
