import Foundation

enum BrainPhase: Equatable, Sendable {
    case idle
    case working(detail: String)       // detail: 目标前 32 字符或当前步骤说明
    case reflecting(detail: String)    // "正在验证执行结果…"
    case completed(summary: String)
    case failed(message: String)
    case stopped
}

struct StepLogEntry: Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Equatable, Sendable { case info, model, action, result, warning, error, user }
    let id: UUID
    let step: Int
    let kind: Kind
    let text: String
    let timestamp: Date

    init(id: UUID = UUID(), step: Int, kind: Kind, text: String, timestamp: Date = Date()) {
        self.id = id
        self.step = step
        self.kind = kind
        self.text = text
        self.timestamp = timestamp
    }
}

enum BrainEvent: Equatable, Sendable {
    case phase(BrainPhase)
    case step(StepLogEntry)
    case caption(String)            // 字幕/助手回复（say / done / 错误提示 / 完成摘要）
    case screenshot(ScreenSnapshot) // 最新截图（原始截图，供预览；crosshair 仅用于发给模型的那份）
}
