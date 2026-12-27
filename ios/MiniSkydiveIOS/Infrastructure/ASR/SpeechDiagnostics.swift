import Foundation

/// 语音识别日志文本脱敏策略：语音内容属于用户隐私，默认只记录前 24 字摘要 + 总字数。
enum SpeechTextLogPrivacy: Equatable, Sendable {
    /// 完整记录文本（仅调试/本地排查时使用）。
    case full
    /// 记录前 N 个字符（超出加省略号）。
    case prefix(Int)
    /// 只记录字符数，不记录任何文本内容。
    case characterCountOnly

    /// 生产默认：前 24 字摘要，兼顾可观测性与隐私。
    static let `default` = SpeechTextLogPrivacy.prefix(24)
}

/// 句级置信度聚合（来自 `SFTranscriptionSegment.confidence`；系统不提供分段时为 nil）。
struct SpeechConfidence: Codable, Equatable, Sendable {
    let min: Double
    let average: Double
    let segmentCount: Int
}

/// 单条语音诊断事件（partial / final / 静音断句 / 宽限收尾 / 错误等）。
/// 既写入 `os.Logger`（`ai.miniskydive.ios` / `asr`），也通过可注入钩子交给测试或上层审计。
struct SpeechDiagnosticEvent: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case sessionStarted
        case partial
        case final
        case silenceTimeout
        case finalizeGrace
        case maxDuration
        case recognitionError
        case failed
        case ended
    }

    let kind: Kind
    let timestamp: Date
    let isFinal: Bool
    /// 按 `SpeechTextLogPrivacy` 处理后的文本摘要（不是完整原句）。
    let textSummary: String
    let textCharacterCount: Int
    /// 当前句从开始到本事件的耗时（毫秒）。
    let utteranceMs: Double?
    /// 距上一事件的间隔（毫秒），用于观察 partial 到达节奏。
    let sincePreviousEventMs: Double?
    let confidence: SpeechConfidence?
    /// 识别来源："system-on-device" / "system-server"。
    let source: String
    let requiresOnDeviceRecognition: Bool
    let silenceTimeoutMs: Double
    let finalizeGraceMs: Double
    /// 触发原因（如 systemFinal / silenceTimeout / finalizeGrace / maxDuration / finish / noSpeech）。
    let trigger: String?
    let generation: Int

    init(kind: Kind,
         timestamp: Date,
         isFinal: Bool,
         textSummary: String,
         textCharacterCount: Int,
         utteranceMs: Double? = nil,
         sincePreviousEventMs: Double? = nil,
         confidence: SpeechConfidence? = nil,
         source: String,
         requiresOnDeviceRecognition: Bool,
         silenceTimeoutMs: Double,
         finalizeGraceMs: Double,
         trigger: String? = nil,
         generation: Int = 0) {
        self.kind = kind
        self.timestamp = timestamp
        self.isFinal = isFinal
        self.textSummary = textSummary
        self.textCharacterCount = textCharacterCount
        self.utteranceMs = utteranceMs
        self.sincePreviousEventMs = sincePreviousEventMs
        self.confidence = confidence
        self.source = source
        self.requiresOnDeviceRecognition = requiresOnDeviceRecognition
        self.silenceTimeoutMs = silenceTimeoutMs
        self.finalizeGraceMs = finalizeGraceMs
        self.trigger = trigger
        self.generation = generation
    }

    /// 不含文本内容的元数据日志（可公开写入 os.Logger）。
    var logMetadata: String {
        let utt = utteranceMs.map { String(format: "%.0fms", $0) } ?? "-"
        let gap = sincePreviousEventMs.map { String(format: "%.0fms", $0) } ?? "-"
        let conf: String
        if let confidence {
            conf = String(format: "avg=%.2f min=%.2f n=%d", confidence.average, confidence.min, confidence.segmentCount)
        } else {
            conf = "nil"
        }
        let triggerPart = trigger.map { " trigger=\($0)" } ?? ""
        return "asr kind=\(kind.rawValue) final=\(isFinal) chars=\(textCharacterCount) " +
            "utt=\(utt) gap=\(gap) conf=[\(conf)] source=\(source) " +
            "onDevice=\(requiresOnDeviceRecognition) silence=\(Int(silenceTimeoutMs))ms " +
            "grace=\(Int(finalizeGraceMs))ms gen=\(generation)\(triggerPart)"
    }

    /// 完整单行摘要（含脱敏后的文本摘要；落盘前请按隐私策略处理 textSummary）。
    var logMessage: String {
        logMetadata + " text=\"\(textSummary)\""
    }
}

/// 纯逻辑的语音诊断追踪器：把识别结果与时间信息转换为诊断事件并调用钩子；
/// 与 `SFSpeechRecognizer` / 音频引擎解耦，便于单元测试和上层复用。
struct SpeechDiagnosticTracker: Sendable {
    let privacy: SpeechTextLogPrivacy
    let silenceTimeout: TimeInterval
    let finalizeGrace: TimeInterval
    let source: String
    let requiresOnDeviceRecognition: Bool

    private(set) var utteranceStartedAt: Date?
    private(set) var lastEventAt: Date?
    private(set) var lastPartialConfidence: SpeechConfidence?
    private(set) var lastFinalConfidence: SpeechConfidence?
    private(set) var lastPartialAt: Date?
    private(set) var generation: Int = 0

    init(privacy: SpeechTextLogPrivacy = .default,
         silenceTimeout: TimeInterval = 1.5,
         finalizeGrace: TimeInterval = 0.9,
         source: String = "system-on-device",
         requiresOnDeviceRecognition: Bool = true) {
        self.privacy = privacy
        self.silenceTimeout = silenceTimeout
        self.finalizeGrace = finalizeGrace
        self.source = source
        self.requiresOnDeviceRecognition = requiresOnDeviceRecognition
    }

    /// 聚合分段置信度：空数组（系统不提供）返回 nil。
    static func aggregate(_ scores: [Double]) -> SpeechConfidence? {
        let valid = scores.filter { $0.isFinite }
        guard !valid.isEmpty else { return nil }
        let minimum = valid.min() ?? 0
        let average = valid.reduce(0, +) / Double(valid.count)
        return SpeechConfidence(min: minimum, average: average, segmentCount: valid.count)
    }

    /// 按隐私策略生成文本摘要。
    static func summarize(_ text: String, privacy: SpeechTextLogPrivacy) -> String {
        switch privacy {
        case .full:
            return text
        case .prefix(let limit):
            let count = max(0, limit)
            if text.count <= count { return text }
            return String(text.prefix(count)) + "…"
        case .characterCountOnly:
            return "[\(text.count) chars]"
        }
    }

    /// 识别来源描述（设备端 / 服务器）。
    static func sourceName(requiresOnDeviceRecognition: Bool) -> String {
        requiresOnDeviceRecognition ? "system-on-device" : "system-server"
    }

    mutating func beginUtterance(at date: Date, generation: Int) {
        utteranceStartedAt = date
        lastPartialAt = nil
        lastPartialConfidence = nil
        lastFinalConfidence = nil
        lastEventAt = nil
        self.generation = generation
    }

    mutating func reset() {
        utteranceStartedAt = nil
        lastEventAt = nil
        lastPartialConfidence = nil
        lastFinalConfidence = nil
        lastPartialAt = nil
    }

    mutating func recordPartial(text: String,
                                confidences: [Double],
                                at date: Date,
                                generation: Int) -> SpeechDiagnosticEvent {
        let confidence = Self.aggregate(confidences)
        if let confidence { lastPartialConfidence = confidence }
        lastPartialAt = date
        return makeEvent(
            kind: .partial,
            isFinal: false,
            text: text,
            at: date,
            generation: generation,
            confidence: confidence,
            trigger: nil
        )
    }

    mutating func recordFinal(text: String,
                              confidences: [Double],
                              at date: Date,
                              generation: Int,
                              trigger: String) -> SpeechDiagnosticEvent {
        // 最终句若没有携带分段置信度（例如宽限兜底 / 错误收尾），沿用本句最后一次 partial 的置信度。
        let confidence = Self.aggregate(confidences) ?? lastPartialConfidence
        lastFinalConfidence = confidence
        return makeEvent(
            kind: .final,
            isFinal: true,
            text: text,
            at: date,
            generation: generation,
            confidence: confidence,
            trigger: trigger
        )
    }

    mutating func marker(kind: SpeechDiagnosticEvent.Kind,
                         at date: Date,
                         generation: Int,
                         trigger: String? = nil,
                         detail: String = "") -> SpeechDiagnosticEvent {
        makeEvent(
            kind: kind,
            isFinal: false,
            text: detail,
            at: date,
            generation: generation,
            confidence: nil,
            trigger: trigger
        )
    }

    private mutating func makeEvent(kind: SpeechDiagnosticEvent.Kind,
                                    isFinal: Bool,
                                    text: String,
                                    at date: Date,
                                    generation: Int,
                                    confidence: SpeechConfidence?,
                                    trigger: String?) -> SpeechDiagnosticEvent {
        let utteranceMs = utteranceStartedAt.map { max(0, date.timeIntervalSince($0) * 1000) }
        // 本句第一条事件的间隔从句子开始计；之后从上一事件计。
        let gapMs = (lastEventAt ?? utteranceStartedAt).map { max(0, date.timeIntervalSince($0) * 1000) }
        lastEventAt = date
        return SpeechDiagnosticEvent(
            kind: kind,
            timestamp: date,
            isFinal: isFinal,
            textSummary: Self.summarize(text, privacy: privacy),
            textCharacterCount: text.count,
            utteranceMs: utteranceMs,
            sincePreviousEventMs: gapMs,
            confidence: confidence,
            source: source,
            requiresOnDeviceRecognition: requiresOnDeviceRecognition,
            silenceTimeoutMs: silenceTimeout * 1000,
            finalizeGraceMs: finalizeGrace * 1000,
            trigger: trigger,
            generation: generation
        )
    }
}
