import Foundation
import CryptoKit

/// 在途/串行化语义的配置（动作 RPC 同一时刻只允许一个在途；新任务首屏等待旧动作结束有上限）。
struct ActionSerializationConfiguration: Equatable, Sendable {
    /// 新动作等待上一在途动作结束的上限（毫秒），超时以 `action_busy` 清晰失败。
    var actionWaitForPreviousTimeoutMs: Int
    /// 新任务截图等待上一在途动作结束的上限（毫秒），超时后仍发出截图（由 iCTRL 服务端排队）。
    var screenshotWaitForActionTimeoutMs: Int
    /// 等待轮询间隔（毫秒）。
    var pollIntervalMs: Int

    init(actionWaitForPreviousTimeoutMs: Int = 4_000,
         screenshotWaitForActionTimeoutMs: Int = 2_500,
         pollIntervalMs: Int = 8) {
        self.actionWaitForPreviousTimeoutMs = max(0, actionWaitForPreviousTimeoutMs)
        self.screenshotWaitForActionTimeoutMs = max(0, screenshotWaitForActionTimeoutMs)
        self.pollIntervalMs = max(1, pollIntervalMs)
    }

    static let `default` = ActionSerializationConfiguration()
}

/// 在途动作的只读快照（供 AppModel 在停止/打断时显式记录「取消/丢弃在途动作」与等待停服）。
struct InFlightActionInfo: Equatable, Sendable {
    let description: String
    let startedAt: Date
}

/// 执行器可选实现：报告当前是否有动作 RPC 在途，并允许上层等待其结束后再停 iCTRL 服务。
protocol InFlightActionReporting: Sendable {
    var inFlightAction: InFlightActionInfo? { get }
    var isActionInFlight: Bool { get }
    /// 等待在途动作结束（有上限），返回是否已空闲。
    @discardableResult
    func waitForInFlightAction(timeoutMs: Int) async -> Bool
}

/// Bridges the app's action DSL (`ActionCommand`, screenshot pixel coordinates)
/// onto iCTRL RPC calls (point coordinates, `point = pixel / scale`).
///
/// Unsupported verbs / overlay annotations return `.unsupported` / `.ignored`
/// instead of throwing; real transport/RPC failures propagate as `AutomationError`.
///
/// 串行化：iCTRL 服务端动作不可取消且串行执行，桥接层保证同一时刻只有一个动作 RPC 在途；
/// 动作 RPC 在非结构化的独立 Task 中执行，调用方（旧任务）被取消时仅丢弃结果消费，
/// 在途 RPC 仍跑到结束以准确释放门锁，新任务的首个截图/动作据此等待旧动作结束（有上限）。
final class ICTRLExecutorBridge: ScreenshotSource, AutomationExecutor, PaymentRiskInspecting,
                                 InFlightActionReporting, @unchecked Sendable {

    private let client: ICTRLClientProtocol
    private let baseURLProvider: @Sendable () -> String
    private let defaultScale: Double
    let serialization: ActionSerializationConfiguration

    private let lock = NSLock()
    private var sequence = 0
    private var lastScale: Double?
    private var lastPointWidth: Double?
    private var lastPointHeight: Double?

    private var actionInFlight = false
    private var activeActionToken: UUID?
    private var inFlightDescription: String?
    private var inFlightStartedAt: Date?

    // 支付安全检查缓存：按截图内容哈希缓存 page_source 解析结果，同画面只查询一次。
    private let paymentCacheTTL: TimeInterval = 30
    private let paymentCacheMaxEntries = 8
    private var paymentCache: [String: PaymentCacheEntry] = [:]

    init(client: ICTRLClientProtocol,
         baseURLProvider: @escaping @Sendable () -> String,
         defaultScale: Double = 2,
         serialization: ActionSerializationConfiguration = .default) {
        self.client = client
        self.baseURLProvider = baseURLProvider
        self.defaultScale = defaultScale > 0 ? defaultScale : 2
        self.serialization = serialization
    }

    // MARK: - ScreenshotSource

    func captureScreenshot() async throws -> ScreenSnapshot {
        // 新任务首屏：等待上一任务/旧动作的在途 RPC 结束（有上限，超时仍发截图由服务端排队）。
        try await waitForInFlightActionBeforeScreenshot()
        let result = try await call(method: "screenshot",
                                    params: ["scale": defaultScale, "format": "jpeg"])
        let rpcCompletedAt = Date()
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
                              capturedAt: Date(),
                              rpcCompletedAt: rpcCompletedAt)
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

        // 同一时刻只允许一个动作 RPC 在途；新动作等待上一动作结束（有上限），超时给出清晰提示。
        guard let actionToken = await acquireActionSlot(description: command.raw) else {
            if Task.isCancelled { throw AutomationError.cancelled }
            let timeout = serialization.actionWaitForPreviousTimeoutMs
            let desc = currentInFlightAction()?.description ?? "上一动作"
            throw AutomationError.rpcError(
                code: "action_busy",
                message: "等待上一动作结束超时（\(timeout)ms，仍在执行：\(desc)），未执行：\(command.raw)"
            )
        }
        defer { releaseActionSlot(token: actionToken) }
        if Task.isCancelled { throw AutomationError.cancelled }

        switch command.verb {
        case .click:
            let point = toPoint(command.x, command.y, snapshot: snapshot)
            try await enforcePaymentGuard(for: command, snapshot: snapshot)
            if command.button.lowercased() == "right" {
                let result = try await actionCall(method: "long_press", params: ["x": point.x, "y": point.y])
                return executed("long_press (\(format(point.x)), \(format(point.y)))", result)
            }
            let result = try await actionCall(method: "tap", params: ["x": point.x, "y": point.y])
            return executed("tap (\(format(point.x)), \(format(point.y)))", result)

        case .double_click:
            let point = toPoint(command.x, command.y, snapshot: snapshot)
            try await enforcePaymentGuard(for: command, snapshot: snapshot)
            let result = try await actionCall(method: "double_tap", params: ["x": point.x, "y": point.y])
            return executed("double_tap (\(format(point.x)), \(format(point.y)))", result)

        case .right_click:
            let point = toPoint(command.x, command.y, snapshot: snapshot)
            try await enforcePaymentGuard(for: command, snapshot: snapshot)
            let result = try await actionCall(method: "long_press", params: ["x": point.x, "y": point.y])
            return executed("long_press (\(format(point.x)), \(format(point.y)))", result)

        case .drag:
            if command.x != 0 || command.y != 0 || command.x2 != 0 || command.y2 != 0 {
                let from = toPoint(command.x, command.y, snapshot: snapshot)
                let to = toPoint(command.x2, command.y2, snapshot: snapshot)
                let result = try await actionCall(method: "drag", params: [
                    "from_x": from.x, "from_y": from.y,
                    "to_x": to.x, "to_y": to.y,
                ])
                let base = "drag (\(format(from.x)), \(format(from.y))) → (\(format(to.x)), \(format(to.y)))"
                return executed(base, result)
            }
            if command.points.count >= 2 {
                let converted = command.points.map { toPoint($0.x, $0.y, snapshot: snapshot) }
                let payload: [[String: Any]] = converted.map { ["x": $0.x, "y": $0.y] }
                let result = try await actionCall(method: "drag", params: ["points": payload])
                let first = converted[0]
                let last = converted[converted.count - 1]
                let base = "drag (\(format(first.x)), \(format(first.y))) → (\(format(last.x)), \(format(last.y)))"
                return executed(base, result)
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
            let result = try await actionCall(method: "swipe", params: params)
            return executed("swipe \(direction) \(format(distance))pt", result)

        case .type:
            if command.text.isEmpty {
                return ActionOutcome(status: .ignored, detail: "type 文本为空，已忽略")
            }
            let result = try await actionCall(method: "type", params: ["text": command.text])
            return executed("type \"\(truncate(command.text, 40))\"", result)

        case .press:
            return try await executePress(command)

        case .open_app:
            let query = command.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                throw AutomationError.rpcError(code: "app_not_resolved", message: "找不到应用：\(command.text)（应用名称为空）")
            }
            let bundleID: String
            let appName: String
            if let system = Self.systemApp(for: query) {
                // iOS 自带 App（备忘录/相机/日历/地图/Safari 等）不在 iCTRL 的 App Store 搜索目录里，
                // 直接按 bundle id 启动，避免 resolve_app 搜到 App Store 同名应用或搜不到。
                bundleID = system.bundleID
                appName = system.displayName
            } else {
                let resolved = try await actionCall(method: "resolve_app", params: ["text": query, "distance": 3])
                let rawApps = (resolved["apps"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
                guard let chosen = chooseApp(from: rawApps, query: query),
                      let resolvedBundleID = chosen["bundle_id"] as? String, !resolvedBundleID.isEmpty else {
                    let singleCharNote = query.count == 1 ? "（单字名称仅接受精确匹配，请提供完整 App 名称）" : ""
                    let candidates = Self.candidateSummary(rawApps)
                    throw AutomationError.rpcError(
                        code: "app_not_resolved",
                        message: "找不到应用：\(query)\(singleCharNote)（候选：\(candidates)）"
                    )
                }
                bundleID = resolvedBundleID
                if let name = chosen["name"] as? String, !name.isEmpty {
                    appName = name
                } else {
                    appName = query
                }
            }
            if Task.isCancelled { throw AutomationError.cancelled }
            let launched: [String: Any]
            do {
                launched = try await actionCall(method: "launch_app", params: ["bundle_id": bundleID])
            } catch let error as AutomationError {
                // launch_app 失败通常表示该应用未安装（resolve_app 可能只查到了商店条目）。
                // 区分「找不到/未解析」与「已解析到 App 但启动失败」，并带上名称与 bundle id。
                if case .rpcError(_, let message) = error {
                    throw AutomationError.rpcError(
                        code: "app_launch_failed",
                        message: "无法启动应用 \(appName) (\(bundleID))：已解析到该 App 但启动失败，可能未安装（\(message)）"
                    )
                }
                throw error
            }
            return executed("launch_app \(appName) (\(bundleID))", launched)

        case .open_url:
            let url = command.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if url.isEmpty {
                return ActionOutcome(status: .ignored, detail: "open_url 地址为空，已忽略")
            }
            let result = try await actionCall(method: "open_url", params: ["url": command.text])
            return executed("open_url \(truncate(command.text, 60))", result)

        case .wait:
            let duration = min(max(Double(command.ms) / 1000.0, 0.05), 10.0)
            let result = try await actionCall(method: "wait", params: ["duration": duration])
            return executed("wait \(formatSeconds(duration))s", result)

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
            let result = try await actionCall(method: "type", params: ["text": "", "submit": true])
            return executed("press \(keys[0])（提交）", result)
        }
        let key = keys[0]
        switch key {
        case "home":
            let result = try await actionCall(method: "home", params: [:])
            return executed("press home", result)
        case "lock":
            let result = try await actionCall(method: "lock", params: [:])
            return executed("press lock", result)
        case "unlock":
            let result = try await actionCall(method: "unlock", params: [:])
            return executed("press unlock", result)
        default:
            return ActionOutcome(status: .unsupported,
                                 detail: "iOS 端不支持 \(key) 按键（iCTRL 无对应 RPC），已忽略")
        }
    }

    /// 从 `resolve_app` 的候选里挑出可信的结果（精确优先，绝不因 installed_here/顺序把近似名误当目标）：
    /// 1. 名称（或“- / (”之前的名称主体）与查询（含别名等价组）完全一致且本机验证安装（installed_here / opened_here）；
    /// 2. 名称完全一致的其它条目（例如候选靠后的 WeChat 仍必须胜过已安装的“企业微信”）；
    /// 3. 查询 ≥2 字时：本机已验证安装且名称主体以查询开头的条目（如 “WeChat”→“WeChat 国际版”）；
    /// 4. 查询 ≥2 字时：离线目录（built-in / learned / opened_here）里名称主体以查询开头的条目（如“携程”→“携程旅行”）；
    /// 5. 单字查询只接受精确匹配；都不满足时返回 nil 并回报候选摘要（App Store 模糊结果不能确定就是目标 App，
    ///    “企业微信”也不是“微信”的别名，不能靠 installed_here 兜底误选）。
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
            if let source = app["source"] as? String, source.lowercased() == "opened_here" { return true }
            return false
        }
        func isOfflineCatalog(_ app: [String: Any]) -> Bool {
            guard let source = app["source"] as? String else { return false }
            return ["opened_here", "built-in", "learned", "offline"].contains(source.lowercased())
        }
        func isPrefixMatch(_ app: [String: Any], requireOfflineCatalog: Bool) -> Bool {
            // 单字查询不做前缀/模糊匹配
            guard target.count >= 2 else { return false }
            if requireOfflineCatalog && !isOfflineCatalog(app) { return false }
            return primaryName(app).hasPrefix(target)
        }

        if let app = apps.first(where: { isExact($0) && isVerified($0) }) { return app }
        if let app = apps.first(where: { isExact($0) }) { return app }
        if let app = apps.first(where: { isPrefixMatch($0, requireOfflineCatalog: false) && isVerified($0) }) { return app }
        if let app = apps.first(where: { isPrefixMatch($0, requireOfflineCatalog: true) }) { return app }
        return nil
    }

    /// 未命中时给模型/步骤日志看的候选摘要：名称、bundle_id、source、installed_here，最多 `limit` 条并截断。
    static func candidateSummary(_ apps: [[String: Any]], limit: Int = 3, maxLength: Int = 180) -> String {
        guard !apps.isEmpty else { return "无候选" }
        func boolFlag(_ value: Any?) -> String {
            if let b = value as? Bool { return b ? "true" : "false" }
            if let n = value as? NSNumber { return n.boolValue ? "true" : "false" }
            return "unknown"
        }
        var parts: [String] = []
        for app in apps.prefix(limit) {
            let name = (app["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "(未命名)"
            let bundleID = (app["bundle_id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "(无 bundle_id)"
            let source = (app["source"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
            let installed = boolFlag(app["installed_here"])
            parts.append("\(name)[\(bundleID), source=\(source), installed_here=\(installed)]")
        }
        var summary = parts.joined(separator: "；")
        if apps.count > limit {
            summary += "；…共 \(apps.count) 个候选"
        }
        return summary.count > maxLength ? String(summary.prefix(maxLength)) + "…" : summary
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

    private enum PaymentNodesResult: Sendable {
        case nodes([PaymentPageNode])
        case unavailable(String)
    }

    private struct PaymentCacheEntry: Sendable {
        let result: PaymentNodesResult
        let at: Date
    }

    private struct ParsedActionFeedback {
        var settle: ActionSettleFeedback?
        var pageCheck: ActionPageCheckFeedback?
        var hint: String?
        var touchMayBeDropped: Bool?
        var appSwitchedTo: String?
        var foregroundApp: String?
    }

    /// 把 iCTRL 动作结果里的 message + settle/page_check/hint 等拼成 ActionOutcome。
    private func executed(_ base: String, _ result: [String: Any]) -> ActionOutcome {
        let fb = parseActionFeedback(result)
        var detail = base
        if let message = result["message"] as? String {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                detail += " · \(truncate(trimmed, 80))"
            }
        }
        detail += feedbackDetailSuffix(fb)
        return ActionOutcome(status: .executed,
                             detail: detail,
                             settle: fb.settle,
                             pageCheck: fb.pageCheck,
                             hint: fb.hint,
                             touchMayBeDropped: fb.touchMayBeDropped,
                             appSwitchedTo: fb.appSwitchedTo,
                             foregroundApp: fb.foregroundApp)
    }

    private func parseActionFeedback(_ result: [String: Any]) -> ParsedActionFeedback {
        var fb = ParsedActionFeedback()

        if let rawSettle = result["settle"] as? [String: Any] {
            var settle = ActionSettleFeedback()
            settle.stable = boolValue(rawSettle["stable"])
            settle.screenChanged = boolValue(rawSettle["screen_changed"])
            settle.waitedMs = intValue(rawSettle["waited_ms"])
            settle.samples = intValue(rawSettle["samples"])
            settle.firstChangeMs = intValue(rawSettle["first_change_ms"])
            settle.continuousMotion = boolValue(rawSettle["continuous_motion"])
            settle.smallChangeNearTap = boolValue(rawSettle["small_change_near_tap"])
            if let skipped = rawSettle["skipped"] as? String, !skipped.isEmpty {
                settle.skippedReason = truncate(skipped, 120)
            }
            fb.settle = settle.isEmpty ? nil : settle
        }

        if let rawCheck = result["page_check"] as? [String: Any] {
            var check = ActionPageCheckFeedback()
            check.samePage = boolValue(rawCheck["same_page"])
            check.changedPct = number(rawCheck["changed_pct"])
            check.appChanged = boolValue(rawCheck["app_changed"])
            check.seenMsAgo = intValue(rawCheck["seen_ms_ago"])
            if check.samePage != nil || check.changedPct != nil || check.appChanged != nil || check.seenMsAgo != nil {
                fb.pageCheck = check
            }
        }

        if let hint = result["hint"] as? String {
            let trimmed = hint.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { fb.hint = truncate(trimmed, 240) }
        }
        fb.touchMayBeDropped = boolValue(result["touch_may_be_dropped"])
        if let app = result["app_switched_to"] as? String, !app.isEmpty {
            fb.appSwitchedTo = truncate(app, 80)
        }
        if let app = result["foreground_app"] as? String, !app.isEmpty {
            fb.foregroundApp = truncate(app, 80)
        }
        return fb
    }

    private func feedbackDetailSuffix(_ fb: ParsedActionFeedback) -> String {
        var parts: [String] = []
        if let settle = fb.settle {
            let waited = settle.waitedMs.map { "\($0)ms" } ?? "未知时长"
            if settle.stable == false {
                parts.append("画面仍在变化（已等待 \(waited)）")
            } else if settle.screenChanged == false {
                parts.append(settle.stable == true ? "画面无变化（已稳定 \(waited)）" : "画面无变化（已观察 \(waited)）")
            } else if settle.continuousMotion == true {
                parts.append("画面已稳定（持续动画中）")
            } else if settle.smallChangeNearTap == true {
                parts.append("画面已稳定（点击附近有小变化）")
            }
        }
        if fb.pageCheck?.samePage == false {
            parts.append("页面已变（same_page=false）")
        }
        if fb.touchMayBeDropped == true {
            parts.append("触摸可能被系统丢弃（touch_may_be_dropped=true）")
        }
        if let app = fb.appSwitchedTo, !app.isEmpty {
            parts.append("已切换到 \(app)")
        }
        if let hint = fb.hint, !hint.isEmpty {
            parts.append("提示：\(truncate(hint, 120))")
        }
        return parts.isEmpty ? "" : " · " + parts.joined(separator: " · ")
    }

    private func boolValue(_ any: Any?) -> Bool? {
        if let b = any as? Bool { return b }
        if let n = any as? NSNumber {
            // JSONSerialization 的布尔值也可能是 NSNumber（CFBoolean 桥接）。
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
            return n.boolValue
        }
        if let s = any as? String {
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }

    private func intValue(_ any: Any?) -> Int? {
        guard let d = number(any), d.isFinite else { return nil }
        return Int(d.rounded())
    }

    // MARK: - RPC

    private func call(method: String, params: [String: Any]) async throws -> [String: Any] {
        try await client.call(baseURL: baseURLProvider(), method: method, params: params)
    }

    /// 动作 RPC：在非结构化 Task 中执行，调用方取消不会中断已发出的服务端动作；
    /// 这样门锁在动作真正完成前保持占用，新任务的截图/动作可据此等待旧动作结束。
    private func actionCall(method: String, params: [String: Any]) async throws -> [String: Any] {
        if Task.isCancelled { throw AutomationError.cancelled }
        let client = self.client
        let baseURL = baseURLProvider()
        return try await Task {
            try await client.call(baseURL: baseURL, method: method, params: params)
        }.value
    }

    // MARK: - Action serialization / in-flight reporting

    var inFlightAction: InFlightActionInfo? {
        currentInFlightAction()
    }

    var isActionInFlight: Bool {
        lock.lock()
        defer { lock.unlock() }
        return actionInFlight
    }

    @discardableResult
    func waitForInFlightAction(timeoutMs: Int) async -> Bool {
        let deadline = Date().addingTimeInterval(Double(max(0, timeoutMs)) / 1000)
        while true {
            lock.lock()
            let busy = actionInFlight
            lock.unlock()
            if !busy { return true }
            if Date() >= deadline { return false }
            if Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: UInt64(serialization.pollIntervalMs) * 1_000_000)
            if Task.isCancelled { return false }
        }
    }

    private func currentInFlightAction() -> InFlightActionInfo? {
        lock.lock()
        defer { lock.unlock() }
        guard actionInFlight, let description = inFlightDescription, let startedAt = inFlightStartedAt else {
            return nil
        }
        return InFlightActionInfo(description: description, startedAt: startedAt)
    }

    /// 截图前等待在途动作结束：有上限（默认 2.5s）；超时后仍发出截图（由 iCTRL 服务端排队完成）。
    private func waitForInFlightActionBeforeScreenshot() async throws {
        let deadline = Date().addingTimeInterval(Double(serialization.screenshotWaitForActionTimeoutMs) / 1000)
        while true {
            if Task.isCancelled { throw AutomationError.cancelled }
            lock.lock()
            let busy = actionInFlight
            lock.unlock()
            if !busy { return }
            if Date() >= deadline { return }
            do {
                try await Task.sleep(nanoseconds: UInt64(serialization.pollIntervalMs) * 1_000_000)
            } catch {
                throw AutomationError.cancelled
            }
        }
    }

    private func acquireActionSlot(description: String) async -> UUID? {
        let deadline = Date().addingTimeInterval(Double(serialization.actionWaitForPreviousTimeoutMs) / 1000)
        while true {
            if Task.isCancelled { return nil }
            lock.lock()
            if !actionInFlight {
                let token = UUID()
                actionInFlight = true
                activeActionToken = token
                inFlightDescription = description
                inFlightStartedAt = Date()
                lock.unlock()
                return token
            }
            lock.unlock()
            if Date() >= deadline { return nil }
            do {
                try await Task.sleep(nanoseconds: UInt64(serialization.pollIntervalMs) * 1_000_000)
            } catch {
                return nil
            }
        }
    }

    private func releaseActionSlot(token: UUID) {
        lock.lock()
        if activeActionToken == token {
            actionInFlight = false
            activeActionToken = nil
            inFlightDescription = nil
            inFlightStartedAt = nil
        }
        lock.unlock()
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

    // MARK: - PaymentRiskInspecting / payment guard

    func inspectPaymentRisk(atPixelX pixelX: Double, pixelY: Double, snapshot: ScreenSnapshot?) async -> PaymentInspection {
        let pt = toPoint(pixelX, pixelY, snapshot: snapshot)
        let loaded = await loadPaymentNodes(snapshot: snapshot)
        switch loaded {
        case .unavailable(let reason):
            return .unknown(reason)
        case .nodes(let nodes):
            let visible = PaymentGuard.visibleSensitiveLabels(in: nodes)
            if let match = PaymentGuard.match(nodes: nodes, pointX: pt.x, pointY: pt.y) {
                return .sensitive(match, visibleSensitiveLabels: visible)
            }
            return .clear(visibleSensitiveLabels: visible)
        }
    }

    func prefetchPaymentRisk(for snapshot: ScreenSnapshot?) async {
        _ = await loadPaymentNodes(snapshot: snapshot)
    }

    /// 在执行层兜底拦截敏感支付/下单点击（闭环层 SkydiveBrain 也会先做同样检查）。
    /// - `paymentConfirmed == true`：用户已明确确认，直接放行（也不发 page_source，节省一次 RPC）。
    /// - 命中敏感控件：抛 `payment_confirmation_required`。
    /// - page_source 不可用/无文本节点：仅当 `paymentRiskContext == true` 时保守拦截
    ///   (`payment_check_unavailable`)；普通画面放行，不阻塞正常点击。
    private func enforcePaymentGuard(for command: ActionCommand, snapshot: ScreenSnapshot?) async throws {
        guard !command.paymentConfirmed else { return }
        switch command.verb {
        case .click, .double_click, .right_click:
            break
        default:
            return
        }
        let inspection = await inspectPaymentRisk(atPixelX: command.x, pixelY: command.y, snapshot: snapshot)
        if let match = inspection.underPoint {
            throw AutomationError.rpcError(code: "payment_confirmation_required",
                                          message: PaymentGuard.blockedMessage(label: match.label))
        }
        if inspection.status == .unknown, command.paymentRiskContext {
            let why = inspection.reason ?? "page_source 不可用"
            throw AutomationError.rpcError(
                code: "payment_check_unavailable",
                message: "无法确认点击目标是否为支付/下单按钮（\(why)），已按支付风险保守拦截；请先向用户确认后再操作"
            )
        }
    }

    /// 读取当前画面的可见节点；同画面（按截图内容哈希）只查询一次 page_source。
    private func loadPaymentNodes(snapshot: ScreenSnapshot?) async -> PaymentNodesResult {
        let key = snapshot.flatMap { paymentCacheKey(for: $0) }
        if let key, let cached = cachedPaymentNodes(for: key) {
            return cached
        }
        let response: [String: Any]
        do {
            response = try await call(method: "page_source", params: ["visible_only": true, "max_children": 50])
        } catch {
            return .unavailable("page_source 失败：\(truncate(error.localizedDescription, 100))")
        }
        let parsed = PaymentPageSourceParser.parse(response: response)
        let result: PaymentNodesResult
        if !parsed.hadReadablePayload {
            result = .unavailable("page_source 响应缺少可读节点")
        } else if !parsed.hasLabelledNode {
            result = .unavailable("page_source 未返回带文本的界面节点")
        } else {
            result = .nodes(parsed.nodes)
        }
        if let key { storePaymentNodes(result, for: key) }
        return result
    }

    private func paymentCacheKey(for snapshot: ScreenSnapshot) -> String {
        var hasher = SHA256()
        hasher.update(data: snapshot.jpegData)
        hasher.update(data: Data("|\(snapshot.pixelWidth)x\(snapshot.pixelHeight)@\(snapshot.scale)".utf8))
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func cachedPaymentNodes(for key: String) -> PaymentNodesResult? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = paymentCache[key] else { return nil }
        if Date().timeIntervalSince(entry.at) > paymentCacheTTL {
            paymentCache.removeValue(forKey: key)
            return nil
        }
        return entry.result
    }

    private func storePaymentNodes(_ result: PaymentNodesResult, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        if paymentCache[key] == nil, paymentCache.count >= paymentCacheMaxEntries,
           let oldest = paymentCache.min(by: { $0.value.at < $1.value.at })?.key {
            paymentCache.removeValue(forKey: oldest)
        }
        paymentCache[key] = PaymentCacheEntry(result: result, at: Date())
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
