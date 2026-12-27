import Foundation

/// 一次任务运行的终态 / 运行状态（持久化到本地历史）。
enum TaskOutcome: Codable, Equatable, Sendable {
    /// 正在运行（App 意外退出后，下次启动会被恢复为 `.interrupted`）。
    case running
    case completed(summary: String)
    case failed(message: String)
    case stopped
    /// 上次运行中 App 被退出 / 被系统终止，任务未正常收尾。
    case interrupted

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    var isTerminal: Bool { !isRunning }

    /// 状态短标签。
    var statusTitle: String {
        switch self {
        case .running: return "运行中"
        case .completed: return "已完成"
        case .failed: return "失败"
        case .stopped: return "已停止"
        case .interrupted: return "已中断"
        }
    }

    /// 失败 / 中断等错误说明（正常结束返回 nil）。
    var errorMessage: String? {
        switch self {
        case .failed(let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .interrupted:
            return "任务未正常结束"
        case .running, .completed, .stopped:
            return nil
        }
    }
}

/// 持久化的单条任务步骤（对应界面上的 `StepLogEntry`）。
struct TaskHistoryStep: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let step: Int
    let kind: StepLogEntry.Kind
    let text: String
    let timestamp: Date

    init(id: UUID = UUID(),
         step: Int,
         kind: StepLogEntry.Kind,
         text: String,
         timestamp: Date = Date()) {
        self.id = id
        self.step = step
        self.kind = kind
        self.text = text
        self.timestamp = timestamp
    }

    init(_ entry: StepLogEntry) {
        self.id = entry.id
        self.step = entry.step
        self.kind = entry.kind
        self.text = entry.text
        self.timestamp = entry.timestamp
    }

    /// 还原为界面步骤行数据，便于详情页复用 `StepRow`。
    var logEntry: StepLogEntry {
        StepLogEntry(id: id, step: step, kind: kind, text: text, timestamp: timestamp)
    }
}

/// 持久化的任务截图引用：JSON 里只存元数据与文件引用，图片本体存于历史目录的截图子目录。
struct TaskHistoryScreenshot: Codable, Equatable, Sendable, Identifiable {
    /// 任务内截图序号（`ScreenSnapshot.sequence`）。
    let sequence: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let capturedAt: Date
    /// 截图文件引用（相对历史存储根目录，由 `TaskHistoryStoring` 写入与解析）。
    let reference: String

    var id: String { reference }
}

/// 一次任务的完整历史记录：指令、起止时间、终态、步骤明细与截图引用。
struct TaskHistoryRecord: Codable, Equatable, Sendable, Identifiable {
    /// 每个任务最多保留的截图数量（超出时丢弃最早的引用与文件）。
    static let maxScreenshotsPerTask = 6

    let id: UUID
    /// 任务指令 / 标题。
    var goal: String
    let startedAt: Date
    var endedAt: Date?
    var outcome: TaskOutcome
    /// 终态主文案（完成摘要 / 失败原因 / 已停止 / 中断说明）。
    var finalMessage: String
    var steps: [TaskHistoryStep]
    var screenshots: [TaskHistoryScreenshot]

    init(id: UUID = UUID(),
         goal: String,
         startedAt: Date = Date(),
         endedAt: Date? = nil,
         outcome: TaskOutcome = .running,
         finalMessage: String = "",
         steps: [TaskHistoryStep] = [],
         screenshots: [TaskHistoryScreenshot] = []) {
        self.id = id
        self.goal = goal
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.outcome = outcome
        self.finalMessage = finalMessage
        self.steps = steps
        self.screenshots = screenshots
    }

    var isRunning: Bool { outcome.isRunning }

    /// 任务耗时（未结束时为 nil）。
    var duration: TimeInterval? {
        guard let endedAt else { return nil }
        return max(0, endedAt.timeIntervalSince(startedAt))
    }

    /// 状态短标签（运行中 / 已完成 / 失败 / 已停止 / 已中断）。
    var statusTitle: String { outcome.statusTitle }

    var latestScreenshot: TaskHistoryScreenshot? { screenshots.last }

    /// 错误 / 中断说明（用于详情页醒目标注）。
    var errorMessage: String? {
        if case .failed(let message) = outcome {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if outcome == .interrupted {
            return finalMessage.isEmpty ? "任务未正常结束（App 已退出或被系统终止）" : finalMessage
        }
        return nil
    }
}
