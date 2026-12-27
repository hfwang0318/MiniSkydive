import Foundation

/// LLM 调用模式（与 `OpenAICompatibleClient.RequestMode` 一一对应）。
enum LlmCallMode: String, Codable, Equatable, Sendable {
    case fastAction
    case slowReflect
    case reflectRescue
}

/// 模型返回的 token 用量（OpenAI 兼容 `usage` 字段；代理不返回时整体为 nil）。
struct LlmUsage: Codable, Equatable, Sendable {
    var promptTokens: Int?
    var completionTokens: Int?
    var totalTokens: Int?

    init(promptTokens: Int? = nil, completionTokens: Int? = nil, totalTokens: Int? = nil) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
    }
}

/// 单次 LLM 请求的可观测指标（记录到 `TaskHistoryRecord.turns` / 诊断日志）。
///
/// 时间口径：
/// - `requestStartAt`：准备发出发起请求前的时刻（本地时钟）；
/// - `firstTokenAt`：流式首个非空 `delta.content` chunk 到达（TTFT 基准）；非流式为响应体到达后解析出内容时；
/// - `firstLineAt`：累计内容里首次出现换行（即首条完整输出行结束）的时刻；流结束仍无换行或非流式响应时等于 `streamEndAt`；
/// - `streamEndAt`：流正常结束 / 非流式解析完成 / 失败或取消收尾的时刻；
/// - 毫秒值（`totalMs`、`timeToFirstTokenMs`、`timeToFirstLineMs`）由时间戳派生，不单独持久化。
struct LlmCallMetrics: Codable, Equatable, Sendable {
    var mode: LlmCallMode
    var model: String
    var requestStartAt: Date
    var firstTokenAt: Date?
    var firstLineAt: Date?
    var streamEndAt: Date?
    var payloadBytes: Int
    var imageCount: Int
    var messageCount: Int
    var maxTokens: Int
    var temperature: Double
    var usagePromptTokens: Int?
    var usageCompletionTokens: Int?
    var usageTotalTokens: Int?
    /// `reflect` 发生“思考耗尽 → 关闭思考补救请求”时为 true，`requestCount` 为 2。
    var rescueUsed: Bool?
    /// 实际发出的 HTTP 请求次数（fast 恒为 1；reflect 补救时为 2）。
    var requestCount: Int?
    /// 错误说明（成功时为 nil）。
    var error: String?

    init(mode: LlmCallMode,
         model: String,
         requestStartAt: Date,
         firstTokenAt: Date? = nil,
         firstLineAt: Date? = nil,
         streamEndAt: Date? = nil,
         payloadBytes: Int = 0,
         imageCount: Int = 0,
         messageCount: Int = 0,
         maxTokens: Int = 0,
         temperature: Double = 0,
         usagePromptTokens: Int? = nil,
         usageCompletionTokens: Int? = nil,
         usageTotalTokens: Int? = nil,
         rescueUsed: Bool? = nil,
         requestCount: Int? = nil,
         error: String? = nil) {
        self.mode = mode
        self.model = model
        self.requestStartAt = requestStartAt
        self.firstTokenAt = firstTokenAt
        self.firstLineAt = firstLineAt
        self.streamEndAt = streamEndAt
        self.payloadBytes = payloadBytes
        self.imageCount = imageCount
        self.messageCount = messageCount
        self.maxTokens = maxTokens
        self.temperature = temperature
        self.usagePromptTokens = usagePromptTokens
        self.usageCompletionTokens = usageCompletionTokens
        self.usageTotalTokens = usageTotalTokens
        self.rescueUsed = rescueUsed
        self.requestCount = requestCount
        self.error = error
    }

    /// 端到端耗时（毫秒）；未结束时为 nil。
    var totalMs: Double? {
        guard let streamEndAt else { return nil }
        return max(0, streamEndAt.timeIntervalSince(requestStartAt) * 1000)
    }

    /// 首 token 延迟 TTFT（毫秒）。
    var timeToFirstTokenMs: Double? {
        guard let firstTokenAt else { return nil }
        return max(0, firstTokenAt.timeIntervalSince(requestStartAt) * 1000)
    }

    /// 首个换行 / 首条完整指令行延迟（毫秒）。
    var timeToFirstLineMs: Double? {
        guard let firstLineAt else { return nil }
        return max(0, firstLineAt.timeIntervalSince(requestStartAt) * 1000)
    }

    /// 从首 token 到流结束的生成阶段耗时（毫秒）。
    var generationMs: Double? {
        guard let firstTokenAt, let streamEndAt else { return nil }
        return max(0, streamEndAt.timeIntervalSince(firstTokenAt) * 1000)
    }

    /// 把解析到的 `LlmUsage` 写入指标。
    mutating func applyUsage(_ usage: LlmUsage?) {
        guard let usage else { return }
        usagePromptTokens = usage.promptTokens
        usageCompletionTokens = usage.completionTokens
        usageTotalTokens = usage.totalTokens
    }
}

/// 带指标的流式快决策事件：文本 chunk 与结束时的完成指标。
enum LlmStreamEvent: Equatable, Sendable {
    case chunk(String)
    /// 成功结束时发出一条（错误路径不会发出，错误通过抛出 `LlmError` + `lastCallMetrics`/`onMetrics` 获取）。
    case completed(LlmCallMetrics)
}
