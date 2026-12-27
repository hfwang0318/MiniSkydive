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
            let resolved = try await call(method: "resolve_app", params: ["text": query, "distance": 3])
            let rawApps = (resolved["apps"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
            guard let chosen = chooseApp(from: rawApps),
                  let bundleID = chosen["bundle_id"] as? String, !bundleID.isEmpty else {
                throw AutomationError.rpcError(code: "app_not_resolved", message: "找不到应用：\(query)")
            }
            let appName: String
            if let name = chosen["name"] as? String, !name.isEmpty {
                appName = name
            } else {
                appName = query
            }
            let launched = try await call(method: "launch_app", params: ["bundle_id": bundleID])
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

    private func chooseApp(from apps: [[String: Any]]) -> [String: Any]? {
        func isPreferred(_ app: [String: Any]) -> Bool {
            if let installed = app["installed_here"] as? Bool, installed { return true }
            if let n = app["installed_here"] as? NSNumber, n.boolValue { return true }
            if let source = app["source"] as? String, source == "opened_here" { return true }
            return false
        }
        return apps.first(where: isPreferred) ?? apps.first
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
