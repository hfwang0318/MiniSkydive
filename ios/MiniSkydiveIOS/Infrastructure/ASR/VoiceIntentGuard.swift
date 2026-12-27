import Foundation

/// 语音意图守卫（纯逻辑，供 AppModel 在 partial/final 及执行敏感动作前复用）：
/// - 识别结果包含支付/下单敏感词 → 需要复述确认（锚定报告“极速支付”误点与“好，去街上”类误识别）；
/// - 识别结果只是裸确认（「好」「嗯」「对」「确认」「是的」「去吧」「可以」等）且 ASR 置信度低（或未知）→ 需要复述确认；
/// - 明确、高置信度且不含敏感词 → 不需要额外确认。
///
/// 置信度缺失（系统不提供分段置信度）按低置信度保守处理。
enum VoiceIntentGuard {

    struct Policy: Equatable, Sendable {
        /// 低置信度阈值：平均置信度低于该值视为低置信度（默认 0.6）。
        var lowConfidenceThreshold: Double

        init(lowConfidenceThreshold: Double = 0.6) {
            self.lowConfidenceThreshold = lowConfidenceThreshold
        }

        static let `default` = Policy()
    }

    enum Reason: String, Equatable, Sendable {
        /// 命中支付/下单敏感词。
        case sensitivePaymentKeyword
        /// 文本是裸确认（好/嗯/对/确认/是的/去吧/可以 等）。
        case bareConfirmation
        /// 置信度低于阈值或未知。
        case lowConfidence
    }

    struct Decision: Equatable, Sendable {
        /// 是否需要先复述金额/动作请用户确认，再执行。
        let requiresConfirmation: Bool
        let hasSensitiveKeyword: Bool
        let matchedKeywords: [String]
        let isBareConfirmation: Bool
        let isLowConfidence: Bool
        let reasons: [Reason]
    }

    /// 支付 / 下单 / 转账相关敏感词（按长度优先匹配，长词优先，避免只报子串）。
    static let sensitiveKeywords: [String] = [
        "极速支付", "立即支付", "确认支付", "去支付", "立即付款", "确认付款",
        "提交订单", "确认下单", "确认支付并下单", "支付密码", "免密支付",
        "支付", "付款", "转账", "下单", "结算", "买入", "购买", "提交"
    ]

    /// 裸确认词（规范化：去空白、标点、常见语气助词后精确匹配）。
    static let bareConfirmations: Set<String> = [
        "好", "好的", "好吧", "好滴",
        "嗯", "嗯嗯", "恩", "恩恩",
        "对", "对的", "对的呀", "是", "是的", "是呀",
        "确认", "确定", "可以", "行", "行吧", "去吧",
        "ok", "okay", "yes", "yeah", "confirm", "sure"
    ]

    /// 对一段识别文本（partial 或 final 均可）给出是否需要复述确认的决策。
    static func evaluate(text: String,
                         confidence: Double?,
                         policy: Policy = .default) -> Decision {
        let normalized = normalize(text)
        let matched = matchedSensitiveKeywords(in: normalized)
        let hasSensitive = !matched.isEmpty
        let bare = isBareConfirmation(normalized)
        let isLow: Bool
        if let confidence, confidence.isFinite {
            isLow = confidence < policy.lowConfidenceThreshold
        } else {
            // 置信度缺失：保守视为低置信度。
            isLow = true
        }

        var reasons: [Reason] = []
        if hasSensitive { reasons.append(.sensitivePaymentKeyword) }
        if bare { reasons.append(.bareConfirmation) }
        if isLow { reasons.append(.lowConfidence) }

        let requires = hasSensitive || (bare && isLow)
        return Decision(
            requiresConfirmation: requires,
            hasSensitiveKeyword: hasSensitive,
            matchedKeywords: matched,
            isBareConfirmation: bare,
            isLowConfidence: isLow,
            reasons: reasons
        )
    }

    /// 文本是否包含支付/下单敏感词。
    static func containsSensitiveKeyword(_ text: String) -> Bool {
        !matchedSensitiveKeywords(in: normalize(text)).isEmpty
    }

    /// 文本是否为裸确认（如「好」「嗯」「确认」「去吧」「好的~」「可以吧」）。
    static func isBareConfirmation(_ text: String) -> Bool {
        let normalized = normalize(text)
        if bareConfirmations.contains(normalized) { return true }
        let stripped = stripTrailingParticles(normalized)
        return bareConfirmations.contains(stripped)
    }

    /// 规范化：小写、去除空白与常见中英文标点。
    static func normalize(_ text: String) -> String {
        let lowered = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let removable = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "。．.!！?？,，、;；:：~～…\"'“”‘’「」『』()（）【】[]"))
        return String(lowered.unicodeScalars.filter { !removable.contains($0) })
    }

    private static func stripTrailingParticles(_ text: String) -> String {
        var s = text
        let particles: [Character] = ["吧", "呀", "啊", "呢", "嘛", "了", "哦", "呗"]
        while let last = s.last, particles.contains(last), s.count > 1 {
            s.removeLast()
        }
        return s
    }

    private static func matchedSensitiveKeywords(in normalized: String) -> [String] {
        guard !normalized.isEmpty else { return [] }
        // 长词优先；若短词已经完全被更长词的命中覆盖，则不重复列出（如“极速支付”不再单列“支付”）。
        let sorted = sensitiveKeywords.sorted { $0.count > $1.count }
        var matched: [String] = []
        var coveredRanges: [Range<String.Index>] = []
        for keyword in sorted {
            guard let range = normalized.range(of: keyword) else { continue }
            if coveredRanges.contains(where: { $0.lowerBound <= range.lowerBound && $0.upperBound >= range.upperBound }) {
                continue
            }
            matched.append(keyword)
            coveredRanges.append(range)
        }
        return matched
    }
}
