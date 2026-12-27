import Foundation
import CoreFoundation

/// 可扩展的 JSON 值（审计事件 payload 用），保持旧 JSON 字段全部可选/可缺省。
enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
            return
        }
        if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
            return
        }
        if let int = try? container.decode(Int.self) {
            self = .int(int)
            return
        }
        if let double = try? container.decode(Double.self) {
            self = .double(double)
            return
        }
        if let string = try? container.decode(String.self) {
            self = .string(string)
            return
        }
        if let array = try? container.decode([JSONValue].self) {
            self = .array(array)
            return
        }
        if let object = try? container.decode([String: JSONValue].self) {
            self = .object(object)
            return
        }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "不支持的 JSON 值")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    init(any value: Any?) {
        guard let value, !(value is NSNull) else {
            self = .null
            return
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
                return
            }
            let doubleValue = number.doubleValue
            if doubleValue == doubleValue.rounded() && abs(doubleValue) <= 9_007_199_254_740_992 {
                self = .int(number.intValue)
            } else {
                self = .double(doubleValue)
            }
            return
        }
        if let bool = value as? Bool {
            self = .bool(bool)
        } else if let int = value as? Int {
            self = .int(int)
        } else if let double = value as? Double {
            self = .double(double)
        } else if let string = value as? String {
            self = .string(string)
        } else if let array = value as? [Any] {
            self = .array(array.map { JSONValue(any: $0) })
        } else if let dict = value as? [String: Any] {
            self = .object(dict.mapValues { JSONValue(any: $0) })
        } else {
            self = .string(String(describing: value))
        }
    }

    var stringValue: String? {
        switch self {
        case .string(let value): return value
        case .int(let value): return String(value)
        case .double(let value): return String(value)
        case .bool(let value): return value ? "true" : "false"
        default: return nil
        }
    }

    var intValue: Int? {
        switch self {
        case .int(let value): return value
        case .double(let value): return Int(value)
        case .string(let value): return Int(value)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .double(let value): return value
        case .int(let value): return Double(value)
        case .string(let value): return Double(value)
        default: return nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let value): return value
        case .int(let value): return value != 0
        case .string(let value):
            let lower = value.lowercased()
            if ["true", "1", "yes"].contains(lower) { return true }
            if ["false", "0", "no"].contains(lower) { return false }
            return nil
        default: return nil
        }
    }
}

/// 任务级审计事件（可扩展字段字典）：如 ASR partial/final、partial 快模型试探、iCTRL 就绪/停止、
/// 任务开始/停止/打断、支付确认闸门等。旧 `history.json` 不含该字段，解码后为 nil。
struct TaskAuditEvent: Codable, Equatable, Sendable {
    var timestamp: Date
    /// 事件类型（建议使用 `TaskAuditEventType` 常量或 "asr.partial" 这类点分命名）。
    var type: String
    /// 可选名称/说明。
    var name: String?
    /// 可扩展的键值字段（支持字符串/数字/布尔/数组/对象）。
    var payload: [String: JSONValue]?

    init(timestamp: Date = Date(),
         type: String,
         name: String? = nil,
         payload: [String: JSONValue]? = nil) {
        self.timestamp = timestamp
        self.type = type
        self.name = name
        self.payload = payload
    }

    /// 字符串字段便捷初始化。
    init(timestamp: Date = Date(),
         type: String,
         name: String? = nil,
         stringFields: [String: String]) {
        self.timestamp = timestamp
        self.type = type
        self.name = name
        self.payload = stringFields.mapValues { JSONValue.string($0) }
    }

    enum CodingKeys: String, CodingKey {
        case timestamp, type, name, payload
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        timestamp = try c.decodeIfPresent(Date.self, forKey: .timestamp) ?? Date(timeIntervalSince1970: 0)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name)
        payload = try c.decodeIfPresent([String: JSONValue].self, forKey: .payload)
    }
}

/// 审计事件类型常量（给 W3 打点命名用，避免拼写漂移）。
enum TaskAuditEventType {
    static let taskStart = "task.start"
    static let taskStop = "task.stop"
    static let taskBargeIn = "task.barge_in"
    static let asrPartial = "asr.partial"
    static let asrFinal = "asr.final"
    static let speculativePartial = "speculative.partial"
    static let ictrlReady = "ictrl.ready"
    static let ictrlStop = "ictrl.stop"
    static let paymentGuard = "payment.guard"
    static let reflect = "reflect.decision"
    static let modelCall = "model.call"
    static let ictrlLaunch = "ictrl.launch"
    static let ictrlLaunchFailed = "ictrl.launch_failed"
    static let ictrlWaitAction = "ictrl.wait_action"
    static let actionCancelled = "action.cancelled"
    static let paymentConfirm = "payment.confirm"
}

/// 单轮模型 / 动作 / 慢校验指标（全部可选，旧 JSON 无此数组；W1/W3 逐步填充）。
struct TaskTurnMetric: Codable, Equatable, Sendable {
    var turnId: String?
    var step: Int?
    var screenshotSequence: Int?
    var screenshotRpcMs: Double?
    var screenshotDecodeMs: Double?
    var model: String?
    var callMode: String?
    var requestStartAt: Date?
    var firstTokenAt: Date?
    var firstLineAt: Date?
    var streamEndAt: Date?
    var totalMs: Double?
    var payloadBytes: Int?
    var imageCount: Int?
    var messageCount: Int?
    var maxTokens: Int?
    var temperature: Double?
    var usagePromptTokens: Int?
    var usageCompletionTokens: Int?
    var usageTotalTokens: Int?
    var error: String?
    var actionRaw: String?
    var actionRpcStartAt: Date?
    var actionRpcEndAt: Date?
    var actionRpcMs: Double?
    var settleMs: Double?
    var settleChanged: Bool?
    var settleStable: Bool?
    var samePage: Bool?
    var reflectMs: Double?
    var reflectDecision: String?
    var reflectNextActionPlan: String?
    var reflectTrigger: String?
    var verifyScreenshotRef: String?
    var speculationAttempt: Int?
    var speculationOutcome: String?

    init() {}

    /// 用 LLM 调用指标填充本轮模型字段（W3 可在拿到 `LlmCallMetrics` 后直接构造）。
    init(step: Int? = nil,
         screenshotSequence: Int? = nil,
         metrics: LlmCallMetrics,
         turnId: String? = nil) {
        self.turnId = turnId
        self.step = step
        self.screenshotSequence = screenshotSequence
        self.model = metrics.model
        self.callMode = metrics.mode.rawValue
        self.requestStartAt = metrics.requestStartAt
        self.firstTokenAt = metrics.firstTokenAt
        self.firstLineAt = metrics.firstLineAt
        self.streamEndAt = metrics.streamEndAt
        self.totalMs = metrics.totalMs
        self.payloadBytes = metrics.payloadBytes
        self.imageCount = metrics.imageCount
        self.messageCount = metrics.messageCount
        self.maxTokens = metrics.maxTokens
        self.temperature = metrics.temperature
        self.usagePromptTokens = metrics.usagePromptTokens
        self.usageCompletionTokens = metrics.usageCompletionTokens
        self.usageTotalTokens = metrics.usageTotalTokens
        self.error = metrics.error
    }

    /// 合并一轮里后续阶段（动作/慢校验）的字段，返回新值。
    func merged(with other: TaskTurnMetric) -> TaskTurnMetric {
        var result = self
        if let value = other.turnId { result.turnId = value }
        if let value = other.step { result.step = value }
        if let value = other.screenshotSequence { result.screenshotSequence = value }
        if let value = other.screenshotRpcMs { result.screenshotRpcMs = value }
        if let value = other.screenshotDecodeMs { result.screenshotDecodeMs = value }
        if let value = other.model { result.model = value }
        if let value = other.callMode { result.callMode = value }
        if let value = other.requestStartAt { result.requestStartAt = value }
        if let value = other.firstTokenAt { result.firstTokenAt = value }
        if let value = other.firstLineAt { result.firstLineAt = value }
        if let value = other.streamEndAt { result.streamEndAt = value }
        if let value = other.totalMs { result.totalMs = value }
        if let value = other.payloadBytes { result.payloadBytes = value }
        if let value = other.imageCount { result.imageCount = value }
        if let value = other.messageCount { result.messageCount = value }
        if let value = other.maxTokens { result.maxTokens = value }
        if let value = other.temperature { result.temperature = value }
        if let value = other.usagePromptTokens { result.usagePromptTokens = value }
        if let value = other.usageCompletionTokens { result.usageCompletionTokens = value }
        if let value = other.usageTotalTokens { result.usageTotalTokens = value }
        if let value = other.error { result.error = value }
        if let value = other.actionRaw { result.actionRaw = value }
        if let value = other.actionRpcStartAt { result.actionRpcStartAt = value }
        if let value = other.actionRpcEndAt { result.actionRpcEndAt = value }
        if let value = other.actionRpcMs { result.actionRpcMs = value }
        if let value = other.settleMs { result.settleMs = value }
        if let value = other.settleChanged { result.settleChanged = value }
        if let value = other.settleStable { result.settleStable = value }
        if let value = other.samePage { result.samePage = value }
        if let value = other.reflectMs { result.reflectMs = value }
        if let value = other.reflectDecision { result.reflectDecision = value }
        if let value = other.reflectNextActionPlan { result.reflectNextActionPlan = value }
        if let value = other.reflectTrigger { result.reflectTrigger = value }
        if let value = other.verifyScreenshotRef { result.verifyScreenshotRef = value }
        if let value = other.speculationAttempt { result.speculationAttempt = value }
        if let value = other.speculationOutcome { result.speculationOutcome = value }
        return result
    }
}

/// 任务开始时的配置快照（模型名、温度、max_tokens、图片数配置、ASR 配置等），用于 A/B 与审计复核。
struct TaskConfigSnapshot: Codable, Equatable, Sendable {
    var model: String?
    var maxSteps: Int?
    var fastTemperature: Double?
    var fastMaxTokens: Int?
    var slowTemperature: Double?
    var slowReflectMaxTokens: Int?
    var keepRecentImages: Int?
    var maxScreenshotsPerTask: Int?
    var maxVerificationScreenshots: Int?
    var maxOriginalsPerTask: Int?
    var asrProvider: String?
    var asrRequiresOnDeviceRecognition: Bool?
    var asrExtraContextualStringsCount: Int?
    var systemPromptByteCount: Int?
    var systemPromptHash: String?

    init() {}

    init(model: String? = nil,
         maxSteps: Int? = nil,
         fastTemperature: Double? = nil,
         fastMaxTokens: Int? = nil,
         slowTemperature: Double? = nil,
         slowReflectMaxTokens: Int? = nil,
         keepRecentImages: Int? = nil,
         maxScreenshotsPerTask: Int? = nil,
         maxVerificationScreenshots: Int? = nil,
         maxOriginalsPerTask: Int? = nil,
         asrProvider: String? = nil,
         asrRequiresOnDeviceRecognition: Bool? = nil,
         asrExtraContextualStringsCount: Int? = nil,
         systemPromptByteCount: Int? = nil,
         systemPromptHash: String? = nil) {
        self.model = model
        self.maxSteps = maxSteps
        self.fastTemperature = fastTemperature
        self.fastMaxTokens = fastMaxTokens
        self.slowTemperature = slowTemperature
        self.slowReflectMaxTokens = slowReflectMaxTokens
        self.keepRecentImages = keepRecentImages
        self.maxScreenshotsPerTask = maxScreenshotsPerTask
        self.maxVerificationScreenshots = maxVerificationScreenshots
        self.maxOriginalsPerTask = maxOriginalsPerTask
        self.asrProvider = asrProvider
        self.asrRequiresOnDeviceRecognition = asrRequiresOnDeviceRecognition
        self.asrExtraContextualStringsCount = asrExtraContextualStringsCount
        self.systemPromptByteCount = systemPromptByteCount
        self.systemPromptHash = systemPromptHash
    }

    /// 从 App 设置生成配置快照（W3 在 `startTask` 时调用并写入历史记录）。
    init(settings: AppSettings,
         keepRecentImages: Int = ConversationMemory.defaultKeepRecentImages,
         maxScreenshotsPerTask: Int = TaskHistoryRecord.maxScreenshotsPerTask,
         maxVerificationScreenshots: Int = TaskHistoryRetentionPolicy.default.maxVerificationScreenshots,
         maxOriginalsPerTask: Int = TaskHistoryRetentionPolicy.default.maxOriginalsPerTask,
         promptText: String = MobilePrompts.systemPrompt) {
        self.init(
            model: settings.llm.model.trimmingCharacters(in: .whitespacesAndNewlines),
            maxSteps: settings.llm.maxSteps,
            fastTemperature: LlmRequestDefaults.fastTemperature,
            fastMaxTokens: LlmRequestDefaults.fastActionMaxTokens,
            slowTemperature: LlmRequestDefaults.slowTemperature,
            slowReflectMaxTokens: LlmRequestDefaults.slowReflectMaxTokens,
            keepRecentImages: keepRecentImages,
            maxScreenshotsPerTask: maxScreenshotsPerTask,
            maxVerificationScreenshots: maxVerificationScreenshots,
            maxOriginalsPerTask: maxOriginalsPerTask,
            asrProvider: settings.asr.provider.rawValue,
            asrRequiresOnDeviceRecognition: nil,
            asrExtraContextualStringsCount: settings.asr.extraContextualStrings.count,
            systemPromptByteCount: promptText.utf8.count,
            systemPromptHash: Self.stableHash(promptText)
        )
    }

    /// FNV-1a 64 位稳定哈希（十六进制），用于确认提示词版本是否变化（非安全用途）。
    static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}
