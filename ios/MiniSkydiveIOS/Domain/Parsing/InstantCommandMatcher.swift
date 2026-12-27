import Foundation

/// 零模型「即时快路径」：把「打开某 App / 打开网址 / 回到桌面 / 锁屏 / 等待」这类
/// 单步、可逆、无歧义的简单语音/文字指令直接映射为 `ActionCommand`，
/// 由 `SkydiveBrain` 在调用快速模型与慢校验之前立即执行。
///
/// 只匹配“整句就是这一个动作”的指令；任何带后续步骤、句内子目标或不确定的表述
/// 都返回 nil，交给正常的模型闭环处理，避免误触发。
enum InstantCommandMatcher {

    // MARK: - 短语表

    /// 去掉空白与标点后的整句短语（小写、去空白）→ 动作。
    private static let homePhrases: Set<String> = [
        "回到桌面", "回到主屏幕", "返回桌面", "返回主屏幕", "回桌面", "回主屏幕",
        "回到主屏", "返回主屏", "回主屏", "回到主屏幕吧", "回到桌面吧",
        "gohome", "home", "backtohome", "returntohome", "backtothehomescreen",
        "gotohomescreen", "gotohome", "backtothehome"
    ]
    private static let lockPhrases: Set<String> = [
        "锁屏", "锁定屏幕", "锁一下屏", "锁屏吧", "锁定手机",
        "lock", "lockscreen", "lockthescreen", "lockphone"
    ]
    private static let waitBarePhrases: Set<String> = [
        "等一下", "等一会", "等会", "稍等", "稍等一下", "wait", "waitamoment"
    ]
    private static let settingsAliases: Set<String> = [
        "设置", "系统设置", "iphone设置", "手机设置", "苹果设置", "ios设置",
        "settings", "systemsettings", "settingsapp", "thesettingsapp"
    ]

    /// 中文打开类动词前缀（按长度降序匹配，覆盖“请帮我打开”等客套说法）。
    private static let chineseOpenPrefixes: [String] = [
        "请帮我打开一下", "请帮我打开", "麻烦帮我打开", "帮我打开一下", "帮我打开", "帮忙打开",
        "请打开一下", "请打开", "麻烦打开", "给我打开", "打开一下", "打开网页", "打开网址", "打开链接", "打开",
        "请启动一下", "请启动", "帮我启动", "启动", "运行", "请运行",
        "请切换到", "帮我切换到", "切换到", "切到", "请进入", "进入", "开一下", "请开一下",
        "访问", "请访问", "帮我访问"
    ]
    /// 英文打开类动词前缀（小写，含结尾空格）。
    private static let englishOpenPrefixes: [String] = [
        "please open ", "can you open ", "could you open ", "please launch ",
        "open the ", "open ", "launch the ", "launch ", "start the ", "start ",
        "switch to the ", "switch to ", "go to the ", "go to "
    ]

    /// 目标是“打开某 App”时，出现这些片段说明句子还有后续步骤/子目标，不按即时指令处理。
    private static let appRejectFragments: [String] = [
        "然后", "并且", "再把", "并", "再", "把", "给", "发", "搜", "搜索", "查", "找",
        "看", "播放", "暂停", "停止", "关闭", "退出", "删除", "新建", "创建", "写",
        "输入", "点击", "点开", "滑动", "返回", "里面", "里的", "上的", "中的",
        "页面", "界面", "之后", "以后", "一下再"
    ]
    private static let englishRejectWords: Set<String> = [
        "and", "then", "to", "in", "on", "with", "for", "send", "search", "play",
        "type", "click", "tap", "pause", "stop", "close", "delete", "create", "open"
    ]

    private static let trailingParticles: [String] = [
        "吧", "呗", "啊", "呀", "哦", "嘛", "吗", "呢", "一下", "please"
    ]

    // MARK: - 入口

    /// 识别整句即时指令；非简单 / 不确定的指令返回 nil（走正常模型闭环）。
    static func match(_ utterance: String) -> ActionCommand? {
        let original = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return nil }
        var text = stripTrailingPunctuation(original)
        guard !text.isEmpty else { return nil }

        // 1) 整句固定短语：回桌面 / 锁屏 / 等待 / 设置
        let compact = compactKey(text)
        if homePhrases.contains(compact) {
            var cmd = ActionCommand(verb: .press, raw: "press home")
            cmd.keys = ["home"]
            return cmd
        }
        if lockPhrases.contains(compact) {
            var cmd = ActionCommand(verb: .press, raw: "press lock")
            cmd.keys = ["lock"]
            return cmd
        }
        if waitBarePhrases.contains(compact) {
            var cmd = ActionCommand(verb: .wait, raw: "wait 800")
            cmd.ms = 800
            return cmd
        }
        if let ms = matchWait(text) {
            var cmd = ActionCommand(verb: .wait, raw: "wait \(ms)")
            cmd.ms = ms
            return cmd
        }

        // 2) 打开类：先剥掉客套与动词，再看目标是设置 / URL / App 名
        text = stripPoliteness(text)
        guard let targetRaw = stripOpenVerb(text), !targetRaw.isEmpty else { return nil }

        let target = cleanTarget(targetRaw)
        guard !target.isEmpty else { return nil }

        // 系统设置统一走 open_url App-Prefs:root（与提示词约定一致，避免命中 App Store 同名应用）
        if settingsAliases.contains(compactKey(target)) {
            var cmd = ActionCommand(verb: .open_url, raw: "open_url \"App-Prefs:root\"")
            cmd.text = "App-Prefs:root"
            return cmd
        }

        // 显式 URL / 网址
        if let url = normalizeURL(from: target) {
            var cmd = ActionCommand(verb: .open_url, raw: "open_url \"\(url)\"")
            cmd.text = url
            return cmd
        }

        // App 名：必须像单个应用名，不能带后续动作或从句
        guard isValidAppName(target) else { return nil }
        var cmd = ActionCommand(verb: .open_app, raw: "open_app \"\(target)\"")
        cmd.text = target
        return cmd
    }

    // MARK: - 文本清洗

    private static let trailingPunctuation: Set<Character> = [
        "。", "．", ".", "!", "！", "?", "？", ",", "，", ";", "；", "~", "～", "…", " "
    ]

    private static func stripTrailingPunctuation(_ text: String) -> String {
        var s = text
        while let last = s.last, trailingPunctuation.contains(last) {
            s.removeLast()
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripPoliteness(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            let lowered = s.lowercased()
            for prefix in ["please ", "pls ", "can you ", "could you "] where lowered.hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
                break
            }
            if changed { continue }
            for prefix in ["麻烦你", "麻烦", "请帮我", "帮我", "帮忙", "请"] where s.hasPrefix(prefix) {
                let rest = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty {
                    s = rest
                    changed = true
                    break
                }
            }
        }
        return s
    }

    private static func compactKey(_ text: String) -> String {
        let lowered = stripPoliteness(text).lowercased()
        let removed = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "。．.!！?？,，;；~～…"))
        return String(lowered.unicodeScalars.filter { !removed.contains($0) })
    }

    private static func stripOpenVerb(_ text: String) -> String? {
        let lowered = text.lowercased()
        for prefix in englishOpenPrefixes where lowered.hasPrefix(prefix) {
            let rest = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty { return rest }
        }
        for prefix in chineseOpenPrefixes where text.hasPrefix(prefix) {
            let rest = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty { return rest }
        }
        return nil
    }

    private static func cleanTarget(_ raw: String) -> String {
        var s = stripTrailingPunctuation(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        let pairedQuotes: [(Character, Character)] = [
            ("\"", "\""), ("'", "'"), ("`", "`"), ("“", "”"), ("‘", "’"),
            ("「", "」"), ("『", "』"), ("《", "》"), ("（", "）"), ("(", ")"), ("[", "]"), ("【", "】")
        ]
        var unwrapped = true
        while unwrapped, s.count >= 2 {
            unwrapped = false
            if pairedQuotes.contains(where: { $0.0 == s.first && $0.1 == s.last }) {
                s.removeFirst()
                s.removeLast()
                s = stripTrailingPunctuation(s).trimmingCharacters(in: .whitespacesAndNewlines)
                unwrapped = true
            }
        }
        // 去掉开头的“一下”与英文冠词 the
        if s.hasPrefix("一下"), s.count > 2 {
            s = String(s.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if s.lowercased().hasPrefix("the ") {
            s = String(s.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // 反复去掉尾部语气词 / “app、应用、软件、please”
        var changed = true
        while changed {
            changed = false
            s = stripTrailingPunctuation(s).trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = s.lowercased()
            for suffix in trailingParticles where lower.hasSuffix(suffix) {
                let dropCount = suffix.count
                if s.count > dropCount {
                    s = String(s.dropLast(dropCount)).trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                    break
                }
            }
            if changed { continue }
            let lowerNow = s.lowercased()
            for suffix in [" app", "应用", "软件", "app"] where lowerNow.hasSuffix(suffix) {
                let dropCount = suffix.count
                if s.count > dropCount {
                    s = String(s.dropLast(dropCount)).trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                    break
                }
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 等待

    private static func matchWait(_ text: String) -> Int? {
        let pattern = "^(?:请)?(?:帮我)?(?:等待|等一下|等|稍等|wait|sleep)\\s*(\\d+(?:\\.\\d+)?)\\s*(毫秒|ms|秒钟|秒|s|seconds?|sec)?$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let m = regex.firstMatch(in: text, options: [], range: range),
              let numRange = Range(m.range(at: 1), in: text),
              let value = Double(text[numRange]), value.isFinite else { return nil }
        var unit = ""
        if m.range(at: 2).location != NSNotFound, let unitRange = Range(m.range(at: 2), in: text) {
            unit = String(text[unitRange]).lowercased()
        }
        let ms: Double
        switch unit {
        case "毫秒", "ms":
            ms = value
        case "秒", "秒钟", "s", "sec", "second", "seconds":
            ms = value * 1000.0
        default:
            // 无单位：小数值按秒（“等2”=2 秒），较大的数值按毫秒（“wait 500”=500 毫秒）
            ms = value < 30 ? value * 1000.0 : value
        }
        return min(max(Int(ms.rounded()), 0), 5000)
    }

    // MARK: - URL / App 名校验

    private static let bareDomainRegex: NSRegularExpression = {
        // 例：github.com、www.baidu.com/s?wd=1、example.co.uk
        try! NSRegularExpression(pattern: "^[A-Za-z0-9-]+(?:\\.[A-Za-z0-9-]+)+(?::\\d+)?(?:/[^\\s]*)?$")
    }()
    private static let schemeRegex: NSRegularExpression = {
        try! NSRegularExpression(pattern: "^[A-Za-z][A-Za-z0-9+.-]*://\\S*$")
    }()

    private static func normalizeURL(from target: String) -> String? {
        let s = stripTrailingPunctuation(target)
        guard !s.isEmpty, !s.contains(where: { $0.isWhitespace }) else { return nil }
        let lower = s.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return s
        }
        if lower.hasPrefix("www.") {
            return "https://" + s
        }
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        if schemeRegex.firstMatch(in: s, options: [], range: range) != nil {
            return s
        }
        if bareDomainRegex.firstMatch(in: s, options: [], range: range) != nil {
            // 顶级域至少 2 个字母，避免把 3.14 之类误判为域名
            let tld = s.split(separator: "/").first?.split(separator: ".").last.map(String.init) ?? ""
            if tld.count >= 2, tld.allSatisfy({ $0.isLetter }) {
                return "https://" + s
            }
        }
        return nil
    }

    /// 供上层（如 AppModel 的 partial 抢先路径）复用的「App 名是否完整」判断。
    ///
    /// 会先按 `cleanTarget` 去掉语气词、引号、`app` 等后缀，再要求剩下的名称至少 2 个字符：
    /// 语音尚未说完时常见的残缺前缀（`打开美` / `打开备` / `打开浏` / `open a`）不会触发即时 open_app，
    /// 避免抢先启动错误 App；`打开美图秀秀` 等完整名称不受影响。
    static func isCompleteAppName(_ target: String) -> Bool {
        let cleaned = cleanTarget(target)
        guard !cleaned.isEmpty else { return false }
        return isValidAppName(cleaned)
    }

    private static func isValidAppName(_ target: String) -> Bool {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 24 else { return false }
        // 完整性门槛：App 名至少 2 个字符（去空白后）。中文单字（美/备/浏）与英文单字母均视为不完整前缀，
        // 交给最终句或模型闭环确认，避免 partial 阶段误启动。
        let visibleCount = trimmed.filter { !$0.isWhitespace }.count
        guard visibleCount >= 2 else { return false }
        let bare = compactKey(trimmed)
        if ["app", "应用", "软件", "一个app", "某个app"].contains(bare) { return false }
        // 常见系统开关不是“应用”，交给模型走设置页/URL 深链，避免在 App Store 里搜到同名工具
        let nonAppTargets: Set<String> = [
            "蓝牙", "wifi", "wi-fi", "无线网络", "热点", "个人热点", "飞行模式",
            "蜂窝网络", "定位", "定位服务", "亮度", "音量", "免打扰", "勿扰模式", "屏幕旋转"
        ]
        if nonAppTargets.contains(compactKey(trimmed)) { return false }
        guard !trimmed.contains(where: { $0.isNewline }) else { return false }
        let forbiddenPunctuation: Set<Character> = [",", "，", "。", ".", ":", "：", ";", "；", "!", "！", "?", "？", "、", "/", "\\", "|", "=", "<", ">", "@", "#", "$", "%", "^", "*", "+", "[", "]", "{", "}"]
        if trimmed.contains(where: { forbiddenPunctuation.contains($0) }) { return false }
        // 带连接符的显式协议地址不当作 App 名
        if trimmed.contains("://") { return false }
        // 中文句子/多步指令片段
        if appRejectFragments.contains(where: { trimmed.contains($0) }) { return false }
        // 英文多步指令关键词（按单词边界）
        let lowerWords = trimmed.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if lowerWords.contains(where: { englishRejectWords.contains($0) }) { return false }
        return true
    }
}
