import Foundation

enum ActionParser {
    private static let stopPhrases: Set<String> = [
        "停", "停下", "停一下", "停下来", "暂停", "停止", "停止操作", "停止运行",
        "别动", "不要动", "别乱动", "别点了", "别操作了", "别执行了",
        "算了", "取消", "不用了", "不做了", "结束", "结束任务", "退出操作", "退出任务",
        "stop", "cancel", "halt", "abort", "pause", "end"
    ]
    private static let exitPhrases: Set<String> = [
        "退出", "退出悬浮窗", "关闭悬浮窗", "关掉悬浮窗", "退出助手", "关闭助手", "关闭",
        "exit", "quit", "closeoverlay", "quitapp"
    ]
    private static let clearKeywords: [String] = [
        "清除画笔", "擦掉", "清除墨迹", "清屏", "把画擦掉", "clear ink", "clear screen", "erase ink"
    ]
    private static let codeFenceRegex = try! NSRegularExpression(pattern: "^```.*$")
    private static let leadingBulletRegex = try! NSRegularExpression(pattern: "^(?:[-*•]|\\d+[.)])\\s+")
    private static let optionKeys: Set<String> = ["color", "width", "ttl", "bg", "tool"]

    // MARK: - 即时短语匹配

    private static func normalizePhrase(_ utterance: String) -> String {
        let lowered = utterance.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowered.replacingOccurrences(
            of: "[\\s。，！？,.!?…~～、]+",
            with: "",
            options: .regularExpression
        )
    }

    static func matchInstantStop(_ utterance: String) -> Bool {
        stopPhrases.contains(normalizePhrase(utterance))
    }

    static func matchInstantExit(_ utterance: String) -> Bool {
        exitPhrases.contains(normalizePhrase(utterance))
    }

    static func matchInstantClear(_ utterance: String) -> ActionCommand? {
        let norm = utterance.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if norm == "clear" || clearKeywords.contains(where: { norm.contains($0) }) {
            let cmd = ActionCommand(verb: .clear, raw: "clear")
            var overlay = cmd
            overlay.isOverlay = true
            return overlay
        }
        return nil
    }

    // MARK: - Tokenize

    static func tokenize(_ line: String) -> [String] {
        var out: [String] = []
        var current = ""
        var quote: Character? = nil
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                if c == "\\", i + 1 < chars.count {
                    let next = chars[i + 1]
                    switch next {
                    case "n": current.append("\n")
                    case "t": current.append("\t")
                    case "\"", "'", "\\": current.append(next)
                    default:
                        current.append("\\")
                        current.append(next)
                    }
                    i += 2
                    continue
                } else if c == q {
                    quote = nil
                    i += 1
                    continue
                } else {
                    current.append(c)
                }
            } else {
                if c == "\"" || c == "'" {
                    quote = c
                } else if c.isWhitespace {
                    if !current.isEmpty {
                        out.append(current)
                        current = ""
                    }
                } else {
                    current.append(c)
                }
            }
            i += 1
        }
        if !current.isEmpty {
            out.append(current)
        }
        return out
    }

    // MARK: - Parse line

    private static func matches(_ regex: NSRegularExpression, _ string: String) -> Bool {
        let range = NSRange(string.startIndex..<string.endIndex, in: string)
        return regex.firstMatch(in: string, options: [], range: range) != nil
    }

    static func parseLine(_ rawLine: String) -> ActionCommand? {
        var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty || matches(codeFenceRegex, line) || line.hasPrefix("#") || line.hasPrefix("//") {
            return nil
        }
        if let bulletMatch = leadingBulletRegex.firstMatch(
            in: line, options: [], range: NSRange(line.startIndex..<line.endIndex, in: line)
        ), let range = Range(bulletMatch.range, in: line) {
            line.removeSubrange(range)
        }
        line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty { return nil }

        let tokens = tokenize(line)
        if tokens.isEmpty { return nil }
        let verbRaw = tokens[0].lowercased()
        let argsRaw = Array(tokens.dropFirst())

        // Separate trailing `key=value` style options for drawing/overlay commands
        var opts: [String: String] = [:]
        var pos: [String] = []
        for tok in argsRaw {
            if let eq = tok.firstIndex(of: "="), eq != tok.startIndex {
                let key = String(tok[tok.startIndex..<eq]).lowercased()
                if optionKeys.contains(key) {
                    opts[key] = String(tok[tok.index(after: eq)...])
                    continue
                }
            }
            pos.append(tok)
        }
        let color = opts["color"] ?? "coral"
        let strokeW: Double = opts["width"].flatMap { Double($0) }.map { min(max($0, 1.5), 32.0) } ?? 4.5
        let ttl: Int = opts["ttl"].flatMap { Int($0) }.map { min(max($0, 800), 20000) } ?? 10000
        let hasOverlayStyle = !opts.isEmpty

        func d(_ s: String) -> Double? {
            guard let v = Double(s), v.isFinite else { return nil }
            return v
        }

        switch verbRaw {
        case "noop":
            return ActionCommand(verb: .noop, raw: line)

        case "escalate":
            var cmd = ActionCommand(verb: .escalate, raw: line)
            cmd.text = pos.joined(separator: " ")
            return cmd

        case "clear":
            var cmd = ActionCommand(verb: .clear, raw: line)
            cmd.isOverlay = true
            return cmd

        case "wait", "sleep":
            let msRaw: Double = pos.first.flatMap { d($0) } ?? 350
            let ms = min(max(msRaw.rounded(), 0), 5000)
            var cmd = ActionCommand(verb: .wait, raw: line)
            cmd.ms = Int(ms)
            return cmd

        case "say", "speak":
            let text = extractRestPayload(line: line, verbToken: tokens[0], fallbackTokens: pos)
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
            var cmd = ActionCommand(verb: .say, raw: line)
            cmd.text = text
            return cmd

        case "done", "finish":
            let text = extractRestPayload(line: line, verbToken: tokens[0], fallbackTokens: pos)
            var cmd = ActionCommand(verb: .done, raw: line)
            cmd.text = text
            return cmd

        case "caption":
            let text = pos.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return nil }
            var cmd = ActionCommand(verb: .caption, raw: line)
            cmd.text = text
            cmd.color = color
            cmd.ttlMs = ttl
            cmd.isOverlay = true
            return cmd

        case "label":
            if pos.count < 3 { return nil }
            guard let x = d(pos[0]), let y = d(pos[1]) else { return nil }
            var cmd = ActionCommand(verb: .label, raw: line)
            cmd.x = x
            cmd.y = y
            cmd.text = pos.dropFirst(2).joined(separator: " ")
            cmd.color = color
            cmd.ttlMs = ttl
            cmd.isOverlay = true
            return cmd

        case "click", "tap":
            if pos.count < 2 { return nil }
            guard let x = d(pos[0]), let y = d(pos[1]) else { return nil }
            let btn = pos.count > 2 ? pos[2].lowercased() : "left"
            var cmd = ActionCommand(verb: btn == "right" ? .right_click : .click, raw: line)
            cmd.x = x
            cmd.y = y
            cmd.button = btn
            return cmd

        case "double_click", "double", "double_tap":
            if pos.count < 2 { return nil }
            guard let x = d(pos[0]), let y = d(pos[1]) else { return nil }
            var cmd = ActionCommand(verb: .double_click, raw: line)
            cmd.x = x
            cmd.y = y
            return cmd

        case "right_click", "long_press", "longpress":
            if pos.count < 2 { return nil }
            guard let x = d(pos[0]), let y = d(pos[1]) else { return nil }
            var cmd = ActionCommand(verb: .right_click, raw: line)
            cmd.x = x
            cmd.y = y
            cmd.button = "right"
            return cmd

        case "move":
            if pos.count < 2 { return nil }
            guard let x = d(pos[0]), let y = d(pos[1]) else { return nil }
            var cmd = ActionCommand(verb: .move, raw: line)
            cmd.x = x
            cmd.y = y
            return cmd

        case "drag", "swipe":
            if pos.count < 4 { return nil }
            guard let x = d(pos[0]), let y = d(pos[1]), let x2 = d(pos[2]), let y2 = d(pos[3]) else { return nil }
            var cmd = ActionCommand(verb: .drag, raw: line)
            cmd.x = x
            cmd.y = y
            cmd.x2 = x2
            cmd.y2 = y2
            return cmd

        case "scroll":
            if pos.count < 4 { return nil }
            guard let x = d(pos[0]), let y = d(pos[1]), let dx = d(pos[2]), let dy = d(pos[3]) else { return nil }
            var cmd = ActionCommand(verb: .scroll, raw: line)
            cmd.x = x
            cmd.y = y
            cmd.dx = Int(dx.rounded())
            cmd.dy = Int(dy.rounded())
            return cmd

        case "type", "input":
            let text = extractRestPayload(line: line, verbToken: tokens[0], fallbackTokens: argsRaw)
            if text.isEmpty { return nil }
            var cmd = ActionCommand(verb: .type, raw: line)
            cmd.text = text
            return cmd

        case "press", "key", "hotkey":
            if pos.isEmpty { return nil }
            let keys = pos.flatMap { $0.split(separator: "+").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } }
                .filter { !$0.isEmpty }
            if keys.isEmpty { return nil }
            var cmd = ActionCommand(verb: .press, raw: line)
            cmd.keys = keys
            return cmd

        case "open_app", "launch":
            let app = extractRestPayload(line: line, verbToken: tokens[0], fallbackTokens: pos)
            if app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
            var cmd = ActionCommand(verb: .open_app, raw: line)
            cmd.text = app
            return cmd

        case "open_url", "browse":
            let url = extractRestPayload(line: line, verbToken: tokens[0], fallbackTokens: pos)
            if url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
            var cmd = ActionCommand(verb: .open_url, raw: line)
            cmd.text = url
            return cmd

        case "pen", "marker", "stroke", "curve", "line":
            let nums = pos.compactMap { d($0) }
            if nums.count < 4 { return nil }
            var pts: [ActionPoint] = []
            var idx = 0
            while idx + 1 < nums.count {
                pts.append(ActionPoint(x: nums[idx], y: nums[idx + 1]))
                idx += 2
            }
            let overlayOnly = verbRaw == "pen" || verbRaw == "marker" || hasOverlayStyle
            let verb: ActionCommand.Verb = overlayOnly ? (verbRaw == "marker" ? .marker : .pen) : .stroke
            var cmd = ActionCommand(verb: verb, raw: line)
            cmd.points = pts
            cmd.color = color
            cmd.width = strokeW
            cmd.ttlMs = ttl
            cmd.isOverlay = overlayOnly
            return cmd

        case "circle":
            if pos.count < 3 { return nil }
            guard let cx = d(pos[0]), let cy = d(pos[1]), let rRaw = d(pos[2]) else { return nil }
            let r = max(rRaw, 2.0)
            let segsRaw = pos.count > 3 ? (Int(pos[3]) ?? 28) : 28
            let segs = min(max(segsRaw, 12), 64)
            var pts: [ActionPoint] = []
            for i in 0...segs {
                let th = 2.0 * Double.pi * Double(i) / Double(segs)
                pts.append(ActionPoint(x: cx + r * cos(th), y: cy + r * sin(th)))
            }
            var cmd = ActionCommand(verb: hasOverlayStyle ? .pen : .circle, raw: line)
            cmd.x = cx
            cmd.y = cy
            cmd.rx = r
            cmd.ry = r
            cmd.points = pts
            cmd.color = color
            cmd.width = strokeW
            cmd.ttlMs = ttl
            cmd.isOverlay = hasOverlayStyle
            return cmd

        case "ellipse":
            if pos.count < 4 { return nil }
            guard let cx = d(pos[0]), let cy = d(pos[1]), let rxRaw = d(pos[2]), let ryRaw = d(pos[3]) else { return nil }
            let rx = max(rxRaw, 2.0)
            let ry = max(ryRaw, 2.0)
            let angDeg = pos.count > 4 ? (d(pos[4]) ?? 0) : 0
            let rad = angDeg * Double.pi / 180.0
            let cs = cos(rad)
            let sn = sin(rad)
            let segs = 32
            var pts: [ActionPoint] = []
            for i in 0...segs {
                let th = 2.0 * Double.pi * Double(i) / Double(segs)
                let lx = rx * cos(th)
                let ly = ry * sin(th)
                pts.append(ActionPoint(x: cx + (lx * cs - ly * sn), y: cy + (lx * sn + ly * cs)))
            }
            var cmd = ActionCommand(verb: hasOverlayStyle ? .pen : .ellipse, raw: line)
            cmd.x = cx
            cmd.y = cy
            cmd.rx = rx
            cmd.ry = ry
            cmd.angle = angDeg
            cmd.points = pts
            cmd.color = color
            cmd.width = strokeW
            cmd.ttlMs = ttl
            cmd.isOverlay = hasOverlayStyle
            return cmd

        default:
            return nil
        }
    }

    private static func extractRestPayload(line: String, verbToken: String, fallbackTokens: [String]) -> String {
        var afterVerb = line
        if afterVerb.hasPrefix(verbToken) {
            afterVerb.removeFirst(verbToken.count)
        }
        afterVerb = afterVerb.trimmingCharacters(in: .whitespacesAndNewlines)
        let chars = Array(afterVerb)
        if chars.count >= 2 {
            let first = chars.first!
            let last = chars.last!
            if (first == "\"" && last == "\"") || (first == "'" && last == "'") {
                if let token = tokenize(afterVerb).first {
                    return token
                }
                return String(chars.dropFirst().dropLast())
            }
        }
        return fallbackTokens.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 流式 SSE token chunk -> 完整命令行。
struct LineActionParser {
    private var buffer = ""

    init() {}

    mutating func feed(_ chunk: String) -> [ActionCommand] {
        buffer.append(chunk)
        var out: [ActionCommand] = []
        while let nl = buffer.firstIndex(of: "\n") {
            let line = String(buffer[buffer.startIndex..<nl])
            buffer.removeSubrange(buffer.startIndex...nl)
            if let cmd = ActionParser.parseLine(line) {
                out.append(cmd)
            }
        }
        return out
    }

    mutating func flush() -> [ActionCommand] {
        if buffer.isEmpty { return [] }
        let rem = buffer
        buffer = ""
        if let cmd = ActionParser.parseLine(rem) {
            return [cmd]
        }
        return []
    }
}
