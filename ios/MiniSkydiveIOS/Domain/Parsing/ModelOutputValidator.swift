import Foundation

/// 判定模型「无 DSL 指令」时的原始输出是否是可展示给用户的自然语言回答。
///
/// 背景：真机 D57B6566 末轮输出 `<system>wait 2000</system>`，旧逻辑把它当纯文本
/// 回答直接写入记忆、作为 caption 播报并以 `.completed` 结束。这里把这类伪标签、
/// 提示词标记、代码围栏、非指令 JSON、裸指令片段与空输出统一识别为「无效回合」，
/// 由闭环层写入纠错提示并重试，连续多次则明确失败。
enum ModelOutputValidator {
    enum Classification: Equatable, Sendable {
        /// 正常的用户可见纯文字回答（已 trim）。
        case prose(String)
        /// 空输出（空串/仅空白）。
        case empty
        /// 畸形/非指令/非自然语言输出（不得作为完成摘要或 caption）。
        case malformed(reason: String)
    }

    private static let xmlTagRegex = try! NSRegularExpression(
        pattern: "</?\\s*[A-Za-z][A-Za-z0-9_:.-]*(?:\\s[^<>]{0,200})?/?>"
    )
    private static let specialTokenRegex = try! NSRegularExpression(
        pattern: "<\\|[^|<>\\n]{1,40}\\|>|<<\\s*/?\\s*SYS\\s*>>",
        options: [.caseInsensitive]
    )
    private static let promptMarkerRegex = try! NSRegularExpression(
        pattern: "\\[\\s*/?\\s*(?:SYSTEM|SYS|INST|ASSISTANT|DEVELOPER|PROMPT|TOOL|FUNCTION|OBSERVATION)\\s*\\]",
        options: [.caseInsensitive]
    )
    private static let roleLineRegex = try! NSRegularExpression(
        pattern: "(?m)^\\s*(?:system|assistant|user|tool)\\s*:",
        options: [.caseInsensitive]
    )

    /// 已知 DSL 动词/别名（含旧名）。整段输出若只是「动词 + 参数」却不是一条可解析指令，
    /// 视为裸指令片段（例如 `wait 2000`、`click 100`、`swipe up`），而不是自然语言回答。
    private static let directiveVerbs: Set<String> = [
        "noop", "escalate", "clear", "wait", "sleep", "say", "speak", "done", "finish",
        "caption", "label", "click", "tap", "double_click", "double", "double_tap",
        "right_click", "long_press", "longpress", "move", "drag", "swipe", "scroll",
        "type", "input", "press", "key", "hotkey", "open_app", "launch", "launch_app",
        "openapp", "open-app", "open_url", "browse", "openurl", "open-url",
        "pen", "marker", "stroke", "curve", "line", "circle", "ellipse"
    ]
    private static let directiveSearchRegex = try! NSRegularExpression(
        pattern: "<[A-Za-z/][^>\\n]{0,120}>\\s*[A-Za-z_]+\\s+[0-9]+",
        options: []
    )

    // MARK: - Public API

    /// 分类「模型本轮没有输出任何可解析 DSL 指令」的原始输出。
    static func classify(_ raw: String) -> Classification {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        if let reason = malformedReason(in: trimmed) {
            return .malformed(reason: reason)
        }
        return .prose(trimmed)
    }

    /// 校验整段原始输出里是否夹带绝对不允许的包装/伪系统标记（即使内部某行碰巧能解析成 DSL 指令）。
    /// 例如代码围栏包住的 `wait 2000`、`<foo>` 标签、`[SYSTEM]`/`[INST]` 提示词标记。
    /// 命中时整轮输出按无效处理（不执行其中任何指令，也不作为完成摘要）。
    static func malformedWrapperReason(_ raw: String) -> String? {
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        if contains(xmlTagRegex, in: raw) || contains(specialTokenRegex, in: raw) || contains(directiveSearchRegex, in: raw) {
            return "包含 XML/伪系统标签"
        }
        if contains(promptMarkerRegex, in: raw) {
            return "包含提示词角色标记"
        }
        if raw.contains("```") {
            return "包含代码围栏"
        }
        return nil
    }

    /// 校验 `done "..."` 的摘要文本；返回 nil 表示可接受，否则返回拒绝原因。
    /// 空摘要允许（沿用「已完成：目标」回退），非空摘要必须是不含伪标签/系统指令的自然语言。
    static func invalidCompletionTextReason(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        return malformedReason(in: trimmed)
    }

    /// 清洗任意文本用于日志/错误信息展示：去掉 XML/提示词标记并截断，绝不让伪标签原样进入
    /// caption 或最终文案。
    static func sanitizedForDisplay(_ raw: String, maxLength: Int = 120) -> String {
        var s = raw
        s = xmlTagRegex.stringByReplacingMatches(in: s, range: fullRange(s), withTemplate: " ")
        s = specialTokenRegex.stringByReplacingMatches(in: s, range: fullRange(s), withTemplate: " ")
        s = promptMarkerRegex.stringByReplacingMatches(in: s, range: fullRange(s), withTemplate: " ")
        s = s.replacingOccurrences(of: "```", with: " ")
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count > maxLength {
            s = String(s.prefix(maxLength)) + "…"
        }
        return s
    }

    // MARK: - Malformed detection

    private static func malformedReason(in text: String) -> String? {
        if contains(xmlTagRegex, in: text) || contains(specialTokenRegex, in: text) || contains(directiveSearchRegex, in: text) {
            return "包含 XML/伪系统标签"
        }
        if contains(promptMarkerRegex, in: text) {
            return "包含提示词角色标记"
        }
        if contains(roleLineRegex, in: text) {
            return "包含 system/assistant 角色前缀"
        }
        if text.contains("```") {
            return "包含代码围栏"
        }
        if isJSONLike(text) {
            return "非指令 JSON"
        }
        if isBareDirectiveFragment(text) {
            return "裸指令片段而非自然语言回答"
        }
        if hasOnlyControlOrPunctuation(text) {
            return "仅包含标点/控制字符"
        }
        return nil
    }

    private static func isJSONLike(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = t.first, let last = t.last else { return false }
        if (first == "{" && last == "}") || (first == "[" && last == "]") {
            if let data = t.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data)) != nil {
                return true
            }
            // 看起来像 JSON 对象/数组但解析失败（如被截断）也是非自然语言片段
            return t.contains("\":") || t.contains("\": ")
        }
        return false
    }

    private static func isBareDirectiveFragment(_ text: String) -> Bool {
        guard !text.contains("\n") else { return false }
        let tokens = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let head = tokens.first else { return false }
        let verb = head.lowercased()
        if directiveVerbs.contains(verb) {
            // 能解析的指令在到达校验器之前就已被 LineActionParser 解析为命令；
            // 能走到这里的「DSL 动词开头」单行输出是语法不合法/裸指令片段（如 `click 100`、`swipe up`）。
            return true
        }
        // 仅 ASCII 的纯数字/坐标片段（如 "2000"、"100 200"）不是自然语言回答；
        // 中文数字（"一"、"二"）属于正常数字词/短回答，不能用 Character.isNumber 误伤。
        return tokens.count <= 4 && tokens.allSatisfy { tok in
            !tok.isEmpty && tok.allSatisfy { ch in
                ch.isASCII && (ch.isNumber || ch == "." || ch == "," || ch == "-" || ch == "+")
            }
        }
    }

    private static func hasOnlyControlOrPunctuation(_ text: String) -> Bool {
        let keep = text.unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
        }
        return keep.isEmpty
    }

    private static func fullRange(_ s: String) -> NSRange {
        NSRange(s.startIndex..<s.endIndex, in: s)
    }

    private static func contains(_ regex: NSRegularExpression, in text: String) -> Bool {
        regex.firstMatch(in: text, options: [], range: fullRange(text)) != nil
    }
}
