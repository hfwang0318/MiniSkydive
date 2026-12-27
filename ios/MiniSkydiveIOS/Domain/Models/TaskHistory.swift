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
///
/// 兼容说明：
/// - `pixelWidth`/`pixelHeight` 保持旧语义：模型输入/原图像素尺寸；
/// - 新增字段全部可选并用 `decodeIfPresent` 解码，旧 `history.json` 可直接读取；
/// - `storedPixelWidth`/`storedPixelHeight` 为实际存档缩略图尺寸（修复“缩略图 900px 但元数据写原图尺寸”）；
/// - `role == "verification"` 的慢校验/反思帧不受决策帧 6 张上限淘汰；
/// - `originalReference` 指向原分辨率证据文件（`originals/<taskID>/...`）。
struct TaskHistoryScreenshot: Codable, Equatable, Sendable, Identifiable {
    /// 任务内截图序号（`ScreenSnapshot.sequence`）。
    let sequence: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let capturedAt: Date
    /// 截图文件引用（相对历史存储根目录，由 `TaskHistoryStoring` 写入与解析）。
    let reference: String
    /// 原图像素尺寸（新字段；旧记录为 nil，可用 `resolvedOriginalPixelWidth` 回退到 `pixelWidth`）。
    var originalPixelWidth: Int?
    var originalPixelHeight: Int?
    /// 实际存档（缩放后）缩略图像素尺寸。
    var storedPixelWidth: Int?
    var storedPixelHeight: Int?
    /// 截图角色："decision" / "verification"（旧记录为 nil，按决策帧处理）。
    var role: String?
    /// 原分辨率证据文件引用。
    var originalReference: String?

    enum CodingKeys: String, CodingKey {
        case sequence, pixelWidth, pixelHeight, capturedAt, reference
        case originalPixelWidth, originalPixelHeight
        case storedPixelWidth, storedPixelHeight
        case role, originalReference
    }

    init(sequence: Int,
         pixelWidth: Int,
         pixelHeight: Int,
         capturedAt: Date,
         reference: String,
         originalPixelWidth: Int? = nil,
         originalPixelHeight: Int? = nil,
         storedPixelWidth: Int? = nil,
         storedPixelHeight: Int? = nil,
         role: String? = nil,
         originalReference: String? = nil) {
        self.sequence = sequence
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.capturedAt = capturedAt
        self.reference = reference
        self.originalPixelWidth = originalPixelWidth
        self.originalPixelHeight = originalPixelHeight
        self.storedPixelWidth = storedPixelWidth
        self.storedPixelHeight = storedPixelHeight
        self.role = role
        self.originalReference = originalReference
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sequence = try c.decodeIfPresent(Int.self, forKey: .sequence) ?? 0
        pixelWidth = try c.decodeIfPresent(Int.self, forKey: .pixelWidth) ?? 0
        pixelHeight = try c.decodeIfPresent(Int.self, forKey: .pixelHeight) ?? 0
        capturedAt = try c.decodeIfPresent(Date.self, forKey: .capturedAt) ?? Date(timeIntervalSince1970: 0)
        reference = try c.decodeIfPresent(String.self, forKey: .reference) ?? ""
        originalPixelWidth = try c.decodeIfPresent(Int.self, forKey: .originalPixelWidth)
        originalPixelHeight = try c.decodeIfPresent(Int.self, forKey: .originalPixelHeight)
        storedPixelWidth = try c.decodeIfPresent(Int.self, forKey: .storedPixelWidth)
        storedPixelHeight = try c.decodeIfPresent(Int.self, forKey: .storedPixelHeight)
        role = try c.decodeIfPresent(String.self, forKey: .role)
        originalReference = try c.decodeIfPresent(String.self, forKey: .originalReference)
    }

    var id: String { reference }

    /// 是否为慢校验/反思帧（独立保留，不受 6 张决策帧上限淘汰）。
    var isVerification: Bool {
        role == TaskScreenshotRole.verification.rawValue
    }

    var resolvedOriginalPixelWidth: Int { originalPixelWidth ?? pixelWidth }
    var resolvedOriginalPixelHeight: Int { originalPixelHeight ?? pixelHeight }

    /// 存档缩略图尺寸；旧记录未记录时返回 nil。
    var storedWidth: Int? { storedPixelWidth }
    var storedHeight: Int? { storedPixelHeight }
}

/// 一次任务的完整历史记录：指令、起止时间、终态、步骤明细与截图引用。
///
/// 兼容说明：新增的 `turns` / `auditEvents` / `configSnapshot` 全部可选，并手写 `init(from:)`
/// 全部用 `decodeIfPresent`，保证旧版 `history.json`（无这些字段）可解码并重新编码。
struct TaskHistoryRecord: Codable, Equatable, Sendable, Identifiable {
    /// 每个任务最多保留的决策帧截图数量（超出时丢弃最早的引用与文件；校验帧按保留策略单独计算）。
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
    /// 每轮模型 / 动作 / 慢校验指标（可选）。
    var turns: [TaskTurnMetric]?
    /// 任务级审计事件（可选）。
    var auditEvents: [TaskAuditEvent]?
    /// 任务开始时的配置快照（可选）。
    var configSnapshot: TaskConfigSnapshot?

    enum CodingKeys: String, CodingKey {
        case id, goal, startedAt, endedAt, outcome, finalMessage, steps, screenshots
        case turns, auditEvents, configSnapshot
    }

    init(id: UUID = UUID(),
         goal: String,
         startedAt: Date = Date(),
         endedAt: Date? = nil,
         outcome: TaskOutcome = .running,
         finalMessage: String = "",
         steps: [TaskHistoryStep] = [],
         screenshots: [TaskHistoryScreenshot] = [],
         turns: [TaskTurnMetric]? = nil,
         auditEvents: [TaskAuditEvent]? = nil,
         configSnapshot: TaskConfigSnapshot? = nil) {
        self.id = id
        self.goal = goal
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.outcome = outcome
        self.finalMessage = finalMessage
        self.steps = steps
        self.screenshots = screenshots
        self.turns = turns
        self.auditEvents = auditEvents
        self.configSnapshot = configSnapshot
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        goal = try c.decodeIfPresent(String.self, forKey: .goal) ?? ""
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt) ?? Date(timeIntervalSince1970: 0)
        endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
        outcome = try c.decodeIfPresent(TaskOutcome.self, forKey: .outcome) ?? .running
        finalMessage = try c.decodeIfPresent(String.self, forKey: .finalMessage) ?? ""
        steps = try c.decodeIfPresent([TaskHistoryStep].self, forKey: .steps) ?? []
        screenshots = try c.decodeIfPresent([TaskHistoryScreenshot].self, forKey: .screenshots) ?? []
        turns = try c.decodeIfPresent([TaskTurnMetric].self, forKey: .turns)
        auditEvents = try c.decodeIfPresent([TaskAuditEvent].self, forKey: .auditEvents)
        configSnapshot = try c.decodeIfPresent(TaskConfigSnapshot.self, forKey: .configSnapshot)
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

    /// 追加或合并一条轮次指标（同 step 且同 turnId/screenshotSequence 时合并字段）。
    mutating func appendTurnMetric(_ metric: TaskTurnMetric) {
        var list = turns ?? []
        if let index = list.firstIndex(where: { existing in
            guard let step = metric.step, existing.step == step else { return false }
            if let turnId = metric.turnId, existing.turnId == turnId { return true }
            if metric.turnId == nil && existing.turnId == nil {
                if let seq = metric.screenshotSequence, existing.screenshotSequence == seq { return true }
                if metric.screenshotSequence == nil && existing.screenshotSequence == nil { return true }
            }
            return false
        }) {
            list[index] = list[index].merged(with: metric)
        } else {
            list.append(metric)
        }
        turns = list
    }

    /// 追加一条审计事件。
    mutating func appendAuditEvent(_ event: TaskAuditEvent) {
        var list = auditEvents ?? []
        list.append(event)
        auditEvents = list
    }
}
