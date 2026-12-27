import Foundation

/// Bridges the app's action DSL (`ActionCommand`, screenshot pixel coordinates)
/// onto iCTRL RPC calls (point coordinates, `point = pixel / scale`).
///
/// Unsupported verbs / overlay annotations return `.unsupported` / `.ignored`
/// instead of throwing; real transport/RPC failures propagate as `AutomationError`.
final class ICTRLExecutorBridge: ScreenshotSource, AutomationExecutor, @unchecked Sendable {

    private let client: ICTRLClientProtocol
    private let baseURLProvider: @Sendable () -> String
    private let defaultScale: Double

    private let lock = NSLock()
    private var sequence = 0
    private var lastScale: Double?
    private var lastPointWidth: Double?
    private var lastPointHeight: Double?

    init(client: ICTRLClientProtocol,
         baseURLProvider: @escaping @Sendable () -> String,
         defaultScale: Double = 2) {
        self.client = client
        self.baseURLProvider = baseURLProvider
        self.defaultScale = defaultScale > 0 ? defaultScale : 2
    }

    // MARK: - ScreenshotSource

    func captureScreenshot() async throws -> ScreenSnapshot {
        let result = try await call(method: "screenshot",
                                    params: ["scale": defaultScale, "format": "jpeg"])
        guard let base64 = result["data"] as? String,
              let jpeg = Data(base64Encoded: base64), !jpeg.isEmpty else {
            throw AutomationError.decoding("截图响应缺少有效的图像数据")
        }
        guard let pixelWidth = number(result["pixel_width"]), pixelWidth > 0,
              let pixelHeight = number(result["pixel_height"]), pixelHeight > 0 else {
            throw AutomationError.decoding("截图响应缺少像素尺寸")
        }
        let scale = number(result["scale"]).flatMap { $0 > 0 ? $0 : nil } ?? defaultScale
        let pointWidth = number(result["point_width"]).flatMap { $0 > 0 ? $0 : nil } ?? (pixelWidth / scale)
        let pointHeight = number(result["point_height"]).flatMap { $0 > 0 ? $0 : nil } ?? (pixelHeight / scale)

        let seq = nextSequence()
        recordScreen(scale: scale, pointWidth: pointWidth, pointHeight: pointHeight)
        return ScreenSnapshot(jpegData: jpeg,
                              pixelWidth: Int(pixelWidth.rounded()),
                              pixelHeight: Int(pixelHeight.rounded()),
                              scale: scale,
                              sequence: seq,
                              capturedAt: Date())
    }

    // MARK: - AutomationExecutor

    func execute(_ command: ActionCommand, snapshot: ScreenSnapshot?) async throws -> ActionOutcome {
        // Overlay / annotation verbs have no iOS equivalent.
        switch command.verb {
        case .clear:
            return ActionOutcome(status: .ignored, detail: "清屏批注在 iOS 端无覆盖层，已忽略")
        case .pen, .marker, .stroke, .circle, .ellipse, .caption, .label, .move, .escalate:
            return unsupported(command)
        case .noop, .say, .done:
            return ActionOutcome(status: .ignored, detail: "iOS 端忽略 \(command.verb.rawValue) 指令")
        case .click, .double_click, .right_click, .drag, .scroll, .type, .press, .open_app, .open_url, .wait:
            break
        }
        if command.isOverlay {
            return unsupported(command)
        }

        switch command.verb {
        case .click:
            let point = toPoint(command.x, command.y, snapshot: snapshot)
            if command.button.lowercased() == "right" {
                let result = try await call(method: "long_press", params: ["x": point.x, "y": point.y])
                return executed(withMessage("long_press (\(format(point.x)), \(format(point.y)))", result))
            }
            let result = try await call(method: "tap", params: ["x": point.x, "y": point.y])
            return executed(withMessage("tap (\(format(point.x)), \(format(point.y)))", result))

        case .double_click:
            let point = toPoint(command.x, command.y, snapshot: snapshot)
            let result = try await call(method: "double_tap", params: ["x": point.x, "y": point.y])
            return executed(withMessage("double_tap (\(format(point.x)), \(format(point.y)))", result))

        case .right_click:
            let point = toPoint(command.x, command.y, snapshot: snapshot)
            let result = try await call(method: "long_press", params: ["x": point.x, "y": point.y])
            return executed(withMessage("long_press (\(format(point.x)), \(format(point.y)))", result))

        case .drag:
            if command.x != 0 || command.y != 0 || command.x2 != 0 || command.y2 != 0 {
                let from = toPoint(command.x, command.y, snapshot: snapshot)
                let to = toPoint(command.x2, command.y2, snapshot: snapshot)
                let result = try await call(method: "drag", params: [
                    "from_x": from.x, "from_y": from.y,
                    "to_x": to.x, "to_y": to.y,
                ])
                let base = "drag (\(format(from.x)), \(format(from.y))) → (\(format(to.x)), \(format(to.y)))"
                return executed(withMessage(base, result))
            }
            if command.points.count >= 2 {
                let converted = command.points.map { toPoint($0.x, $0.y, snapshot: snapshot) }
                let payload: [[String: Any]] = converted.map { ["x": $0.x, "y": $0.y] }
                let result = try await call(method: "drag", params: ["points": payload])
                let first = converted[0]
                let last = converted[converted.count - 1]
                let base = "drag (\(format(first.x)), \(format(first.y))) → (\(format(last.x)), \(format(last.y)))"
                return executed(withMessage(base, result))
            }
            return ActionOutcome(status: .ignored, detail: "drag 缺少起点/终点，已忽略")

        case .scroll:
            let dx = command.dx
            let dy = command.dy
            if dx == 0 && dy == 0 {
                return ActionOutcome(status: .ignored, detail: "scroll 位移为 0，已忽略")
            }
            let direction: String
            if abs(dy) >= abs(dx) {
                direction = dy < 0 ? "up" : "down"
            } else {
                direction = dx < 0 ? "left" : "right"
            }
            let scale = currentScale(snapshot: snapshot)
            let rawDistance = Double(max(abs(dx), abs(dy))) / scale
            let upper: Double = snapshot.map { $0.pointHeight * 0.8 } ?? 600.0
            let distance = round1(min(max(rawDistance, 30.0), max(upper, 30.0)))
            var params: [String: Any] = ["direction": direction, "distance": distance]
            if command.x != 0 || command.y != 0 {
                let start = toPoint(command.x, command.y, snapshot: snapshot)
                params["x"] = start.x
                params["y"] = start.y
            }
            let result = try await call(method: "swipe", params: params)
            return executed(withMessage("swipe \(direction) \(format(distance))pt", result))

        case .type:
            if command.text.isEmpty {
                return ActionOutcome(status: .ignored, detail: "type 文本为空，已忽略")
            }
            let result = try await call(method: "type", params: ["text": command.text])
            return executed(withMessage("type \"\(truncate(command.text, 40))\"", result))

        case .press:
            return try await executePress(command)

        case .open_app:
            let query = command.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                throw AutomationError.rpcError(code: "app_not_resolved", message: "找不到应用：\(command.text)")
            }
            let bundleID: String
            let appName: String
            if let system = Self.systemApp(for: query) {
                // iOS 自带 App（备忘录/相机/日历/地图/Safari 等）不在 iCTRL 的 App Store 搜索目录里，
                // 直接按 bundle id 启动，避免 resolve_app 搜到 App Store 同名应用或搜不到。
                bundleID = system.bundleID
                appName = system.displayName
            } else {
                let resolved = try await call(method: "resolve_app", params: ["text": query, "distance": 3])
                let rawApps = (resolved["apps"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
                guard let chosen = chooseApp(from: rawApps, query: query),
                      let resolvedBundleID = chosen["bundle_id"] as? String, !resolvedBundleID.isEmpty else {
                    throw AutomationError.rpcError(code: "app_not_resolved", message: "找不到应用：\(query)")
                }
                bundleID = resolvedBundleID
                if let name = chosen["name"] as? String, !name.isEmpty {
                    appName = name
                } else {
                    appName = query
                }
            }
            let launched: [String: Any]
            do {
                launched = try await call(method: "launch_app", params: ["bundle_id": bundleID])
            } catch let error as AutomationError {
                // launch_app 失败通常表示该应用未安装（resolve_app 可能只查到了商店条目）
                if case .rpcError(_, let message) = error {
                    throw AutomationError.rpcError(code: "app_launch_failed", message: "无法启动应用 \(query)：\(message)")
                }
                throw error
            }
            return executed(withMessage("launch_app \(appName) (\(bundleID))", launched))

        case .open_url:
            let url = command.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if url.isEmpty {
                return ActionOutcome(status: .ignored, detail: "open_url 地址为空，已忽略")
            }
            let result = try await call(method: "open_url", params: ["url": command.text])
            return executed(withMessage("open_url \(truncate(command.text, 60))", result))

        case .wait:
            let duration = min(max(Double(command.ms) / 1000.0, 0.05), 10.0)
            let result = try await call(method: "wait", params: ["duration": duration])
            return executed(withMessage("wait \(formatSeconds(duration))s", result))

        case .clear, .pen, .marker, .stroke, .circle, .ellipse, .caption, .label, .move, .escalate,
             .noop, .say, .done:
            return unsupported(command)
        }
    }

    // MARK: - Verb helpers

    private func executePress(_ command: ActionCommand) async throws -> ActionOutcome {
        let keys = command.keys
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !keys.isEmpty else {
            return ActionOutcome(status: .unsupported, detail: "iOS 端不支持空按键指令，已忽略")
        }
        // Enter/Return/Search: iCTRL type{submit:true} appends a Return/Search key event
        // (empty text is valid — ActionHandler only requires text OR clear:true).
        if keys.contains(where: { ["enter", "return", "search"].contains($0) }) {
            let result = try await call(method: "type", params: ["text": "", "submit": true])
            return executed(withMessage("press \(keys[0])（提交）", result))
        }
        let key = keys[0]
        switch key {
        case "home":
            let result = try await call(method: "home", params: [:])
            return executed(withMessage("press home", result))
        case "lock":
            let result = try await call(method: "lock", params: [:])
            return executed(withMessage("press lock", result))
        case "unlock":
            let result = try await call(method: "unlock", params: [:])
            return executed(withMessage("press unlock", result))
        default:
            return ActionOutcome(status: .unsupported,
                                 detail: "iOS 端不支持 \(key) 按键（iCTRL 无对应 RPC），已忽略")
        }
    }

    /// 从 `resolve_app` 的候选里挑出可信的结果：
    /// 1. 名称（或“- / (”之前的名称主体）与查询完全一致的已验证条目；
    /// 2. 名称完全一致的条目；
    /// 3. 离线目录（built-in / learned / opened_here）里名称主体以查询开头的条目（如“携程”→“携程旅行”）；
    /// 4. 本机已验证安装（installed_here / opened_here）的条目；
    /// 5. 离线目录返回的条目；
    /// 都不满足时返回 nil（只有 App Store 模糊搜索结果，不能确定就是用户要的 App）。
    private func chooseApp(from apps: [[String: Any]], query: String) -> [String: Any]? {
        guard !apps.isEmpty else { return nil }
        let target = Self.normalizeAppName(query)
        guard !target.isEmpty else { return nil }

        func appName(_ app: [String: Any]) -> String {
            app["name"] as? String ?? ""
        }
        func primaryName(_ app: [String: Any]) -> String {
            let name = appName(app)
            let delimiters = CharacterSet(charactersIn: "-–—(（:：|｜")
            let head = name.components(separatedBy: delimiters).first ?? name
            return Self.normalizeAppName(head)
        }
        let targetAliases = Self.appNameAliases(for: target)
        func isExact(_ app: [String: Any]) -> Bool {
            targetAliases.contains(Self.normalizeAppName(appName(app)))
                || targetAliases.contains(primaryName(app))
        }
        func isVerified(_ app: [String: Any]) -> Bool {
            if let installed = app["installed_here"] as? Bool, installed { return true }
            if let n = app["installed_here"] as? NSNumber, n.boolValue { return true }
            if let source = app["source"] as? String, source == "opened_here" { return true }
            return false
        }
        func isOfflineCatalog(_ app: [String: Any]) -> Bool {
            guard let source = app["source"] as? String else { return false }
            return ["opened_here", "built-in", "learned", "offline"].contains(source)
        }
        func isPrefixMatch(_ app: [String: Any]) -> Bool {
            guard target.count >= 2, isOfflineCatalog(app) else { return false }
            return primaryName(app).hasPrefix(target)
        }

        if let app = apps.first(where: { isExact($0) && isVerified($0) }) { return app }
        if let app = apps.first(where: { isExact($0) }) { return app }
        if let app = apps.first(where: { isPrefixMatch($0) && isVerified($0) }) { return app }
        if let app = apps.first(where: { isPrefixMatch($0) }) { return app }
        if let app = apps.first(where: { isVerified($0) }) { return app }
        if let app = apps.first(where: { isOfflineCatalog($0) }) { return app }
        return nil
    }

    // MARK: - iOS built-in apps

    /// 常见 iOS 自带 App 的名称别名（中文/英文/俗称）→ bundle id。
    /// key 为小写、去空白的名称；同一 App 的多个别名映射到同一 bundle id。
    private static let systemAppAliases: [(keys: [String], bundleID: String, displayName: String)] = [
        (["备忘录", "notes", "note", "apple notes", "苹果备忘录"], "com.apple.mobilenotes", "备忘录"),
        (["设置", "系统设置", "settings", "system settings", "iphone设置", "手机设置"], "com.apple.Preferences", "设置"),
        (["相机", "camera"], "com.apple.camera", "相机"),
        (["照片", "相册", "photos", "photo"], "com.apple.mobileslideshow", "照片"),
        (["时钟", "clock", "闹钟"], "com.apple.mobiletimer", "时钟"),
        (["计算器", "calculator"], "com.apple.calculator", "计算器"),
        (["日历", "calendar"], "com.apple.mobilecal", "日历"),
        (["提醒事项", "提醒", "reminders", "reminder"], "com.apple.reminders", "提醒事项"),
        (["地图", "maps", "apple maps", "苹果地图"], "com.apple.Maps", "地图"),
        (["邮件", "mail"], "com.apple.mobilemail", "邮件"),
        (["信息", "短信", "messages", "message"], "com.apple.MobileSMS", "信息"),
        (["电话", "phone"], "com.apple.mobilephone", "电话"),
        (["facetime"], "com.apple.facetime", "FaceTime"),
        (["safari", "浏览器", "safari浏览器"], "com.apple.mobilesafari", "Safari"),
        (["音乐", "music", "苹果音乐"], "com.apple.Music", "音乐"),
        (["播客", "podcasts", "podcast"], "com.apple.podcasts", "播客"),
        (["视频", "电视", "tv", "apple tv"], "com.apple.tv", "视频"),
        (["图书", "books", "apple books"], "com.apple.iBooks", "图书"),
        (["app store", "appstore", "应用商店", "苹果商店"], "com.apple.AppStore", "App Store"),
        (["天气", "weather"], "com.apple.weather", "天气"),
        (["文件", "files", "文件app"], "com.apple.DocumentsApp", "文件"),
        (["健康", "health"], "com.apple.Health", "健康"),
        (["钱包", "wallet"], "com.apple.Passbook", "钱包"),
        (["快捷指令", "shortcuts"], "com.apple.shortcuts", "快捷指令"),
        (["翻译", "translate"], "com.apple.Translate", "翻译"),
        (["语音备忘录", "voice memos", "voicememos"], "com.apple.VoiceMemos", "语音备忘录"),
        (["通讯录", "contacts", "联系人"], "com.apple.MobileAddressBook", "通讯录"),
        (["指南针", "compass"], "com.apple.compass", "指南针"),
        (["测距仪", "measure"], "com.apple.measure", "测距仪"),
        (["放大器", "放大镜", "magnifier"], "com.apple.Magnifier", "放大器"),
        (["查找", "find my", "findmy"], "com.apple.findmy", "查找"),
        (["家庭", "home"], "com.apple.Home", "家庭"),
        (["提示", "tips"], "com.apple.tips", "提示"),
        (["新闻", "news"], "com.apple.news", "新闻"),
        (["股市", "stocks"], "com.apple.stocks", "股市"),
        (["无边记", "freeform"], "com.apple.freeform", "无边记"),
        (["密码", "passwords"], "com.apple.Passwords", "密码"),
        (["日记", "journal"], "com.apple.journal", "日记")
    ]

    static func normalizeAppName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let removed = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "。．.!！?？·"))
        return String(trimmed.unicodeScalars.filter { !removed.contains($0) })
    }

    /// 同一 App 的中英文/常见别名（均为 normalizeAppName 后的形式）。
    /// 真机实测 iCTRL 离线目录里“微信”的候选依次是“企业微信”和英文名 “WeChat”；
    /// 若只按中文名精确匹配会误选企业微信（com.tencent.ww）并启动失败，这里做别名等价匹配。
    private static let appNameEquivalentGroups: [[String]] = [
        ["微信", "wechat", "weixin"],
        ["企业微信", "wecom", "workwechat"],
        ["支付宝", "alipay"],
        ["小红书", "xiaohongshu", "rednote"],
        ["哔哩哔哩", "bilibili"],
        ["抖音", "douyin"],
        ["淘宝", "taobao"],
        ["微博", "weibo"],
        ["飞书", "lark", "feishu"],
        ["高德地图", "amap"],
        ["百度网盘", "baidunetdisk"],
        ["腾讯会议", "voovmeeting", "tencentmeeting"]
    ]

    /// 返回查询名及其所有等价别名（已归一化）；不在别名表中时只返回自身。
    static func appNameAliases(for normalizedQuery: String) -> Set<String> {
        guard !normalizedQuery.isEmpty else { return [] }
        for group in appNameEquivalentGroups where group.contains(normalizedQuery) {
            return Set(group)
        }
        return [normalizedQuery]
    }

    /// 命中 iOS 自带 App 时返回 bundle id 与展示名；未知名称返回 nil。
    static func systemApp(for query: String) -> (bundleID: String, displayName: String)? {
        let key = normalizeAppName(query)
        guard !key.isEmpty else { return nil }
        for entry in systemAppAliases {
            let keys = entry.keys.map { normalizeAppName($0) }
            if keys.contains(key) {
                return (entry.bundleID, entry.displayName)
            }
        }
        return nil
    }

    private func unsupported(_ command: ActionCommand) -> ActionOutcome {
        ActionOutcome(status: .unsupported,
                      detail: "iOS 端暂不支持 \(command.verb.rawValue) 指令，已忽略")
    }

    private func executed(_ detail: String) -> ActionOutcome {
        ActionOutcome(status: .executed, detail: detail)
    }

    // MARK: - RPC

    private func call(method: String, params: [String: Any]) async throws -> [String: Any] {
        try await client.call(baseURL: baseURLProvider(), method: method, params: params)
    }

    // MARK: - Coordinate conversion

    /// Screenshot pixel -> iCTRL point, clamped to the screen bounds when known.
    private func toPoint(_ pixelX: Double, _ pixelY: Double, snapshot: ScreenSnapshot?) -> (x: Double, y: Double) {
        let scale: Double
        let maxX: Double?
        let maxY: Double?
        if let snapshot, snapshot.scale > 0 {
            scale = snapshot.scale
            maxX = snapshot.pointWidth
            maxY = snapshot.pointHeight
        } else {
            let state = currentScreen()
            scale = (state.scale ?? defaultScale) > 0 ? (state.scale ?? defaultScale) : defaultScale
            maxX = state.pointWidth
            maxY = state.pointHeight
        }
        var x = round1(pixelX / scale)
        var y = round1(pixelY / scale)
        x = max(0, x)
        y = max(0, y)
        if let maxX { x = min(x, maxX) }
        if let maxY { y = min(y, maxY) }
        return (x, y)
    }

    private func currentScale(snapshot: ScreenSnapshot?) -> Double {
        if let snapshot, snapshot.scale > 0 { return snapshot.scale }
        let cached = currentScreen().scale ?? defaultScale
        return cached > 0 ? cached : defaultScale
    }

    private func round1(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return (value * 10).rounded() / 10
    }

    private func format(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    private func formatSeconds(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        if rounded == rounded.rounded() { return String(format: "%.1f", rounded) }
        return String(format: "%.2f", rounded)
    }

    // MARK: - Result helpers

    private func number(_ any: Any?) -> Double? {
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.doubleValue
        }
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String { return Double(s) }
        return nil
    }

    private func truncate(_ text: String, _ maxLength: Int) -> String {
        if text.count <= maxLength { return text }
        return String(text.prefix(maxLength)) + "…"
    }

    private func withMessage(_ base: String, _ result: [String: Any]) -> String {
        guard let message = result["message"] as? String else { return base }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        return "\(base) · \(truncate(trimmed, 80))"
    }

    // MARK: - Locked state

    private func nextSequence() -> Int {
        lock.lock()
        defer { lock.unlock() }
        sequence += 1
        return sequence
    }

    private func recordScreen(scale: Double, pointWidth: Double, pointHeight: Double) {
        lock.lock()
        lastScale = scale
        lastPointWidth = pointWidth
        lastPointHeight = pointHeight
        lock.unlock()
    }

    private func currentScreen() -> (scale: Double?, pointWidth: Double?, pointHeight: Double?) {
        lock.lock()
        defer { lock.unlock() }
        return (lastScale, lastPointWidth, lastPointHeight)
    }
}
