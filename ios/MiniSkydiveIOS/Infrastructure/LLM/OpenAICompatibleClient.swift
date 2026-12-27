import Foundation

/// OpenAI 兼容的 LLM 客户端（Chat Completions）。
/// 行为对齐 macOS `src/skydive_agent/llm/client.py` 的「同一模型、快慢两档请求模式」：
/// - `streamFastAction`：快执行档，关闭思考（`enable_thinking=false` / DeepSeek `thinking_mode=chat`），
///   SSE 流式读取 `choices[0].delta.content`；代理回普通 JSON 时回退为非流式解析；
/// - `reflect`：慢规划/校验档，开启低强度思考（`enable_thinking=true` + `reasoning_effort=low`，
///   强制 JSON 输出），解析为 `ReflectionDecision`；思考耗尽 max_tokens 导致 content 为空时，
///   用关闭思考的补救请求根据 `reasoning_content` 提取最终 JSON；
/// - 请求 URL 由 `resolveChatCompletionsURL` 按 Kotlin 规则补全；
/// - 错误统一映射为 `LlmError`（中文可读文案）；
/// - 新增加带指标的 `streamFastActionMeasured` / `streamFastAction(onMetrics:)` / `reflectMeasured`，
///   记录 TTFT、首行、流结束、payload 字节、图片/消息数、usage 等（见 `LlmCallMetrics`）。
final class OpenAICompatibleClient: LlmService, @unchecked Sendable {
    /// 请求模式：决定思考开关、温度、max_tokens 与 JSON 输出约束（不是两套模型配置）。
    enum RequestMode {
        case fastAction
        case slowReflect
        case reflectRescue
    }

    static let fastActionMaxTokens = LlmRequestDefaults.fastActionMaxTokens
    static let slowReflectMaxTokens = LlmRequestDefaults.slowReflectMaxTokens
    static let rescueMaxTokens = LlmRequestDefaults.rescueMaxTokens
    static let fastTemperature = LlmRequestDefaults.fastTemperature
    static let slowTemperature = LlmRequestDefaults.slowTemperature
    static let slowReasoningEffort = LlmRequestDefaults.slowReasoningEffort

    private let session: URLSession
    private let lock = NSLock()
    /// 当前在途请求（流式或 reflect）。同一时刻只保留最近一次调用，与 Kotlin 的 activeCallRef 语义一致。
    private var activeCall: (id: UUID, cancel: () -> Void)?
    /// 最近一次调用指标（成功 / 失败 / 校验失败都会更新）。
    private var storedLastCallMetrics: LlmCallMetrics?

    init(session: URLSession = OpenAICompatibleClient.makeDefaultSession()) {
        self.session = session
    }

    // MARK: - Session / URL

    /// ephemeral、无缓存；请求超时 60s、资源 180s；保留系统默认代理配置。
    static func makeDefaultSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 180
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.httpAdditionalHeaders = ["Accept-Language": "zh-CN"]
        return URLSession(configuration: config)
    }

    /// 由用户填写的 Base URL 推导 `/chat/completions` 地址（与 Kotlin `resolveChatCompletionsUrl` 对齐）。
    static func resolveChatCompletionsURL(base: String) -> URL? {
        var trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.isEmpty {
            return validatedURL(string: "https://api.openai.com/v1/chat/completions")
        }
        if trimmed.hasSuffix("/chat/completions") {
            return validatedURL(string: trimmed)
        }
        guard var components = URLComponents(string: trimmed) else { return nil }
        let path = components.path
        if path.isEmpty || path == "/" {
            components.path = "/v1/chat/completions"
        } else {
            components.path = path + "/chat/completions"
        }
        return validated(components.url)
    }

    private static func validatedURL(string: String) -> URL? {
        guard let url = URL(string: string) else { return nil }
        return validated(url)
    }

    private static func validated(_ url: URL?) -> URL? {
        guard let url,
              let scheme = url.scheme, !scheme.isEmpty,
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    // MARK: - LlmService

    var lastCallMetrics: LlmCallMetrics? {
        lock.lock()
        defer { lock.unlock() }
        return storedLastCallMetrics
    }

    private func recordMetrics(_ metrics: LlmCallMetrics) {
        lock.lock()
        storedLastCallMetrics = metrics
        lock.unlock()
    }

    func streamFastAction(settings: LlmSettings, messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        let events = streamFastActionCore(settings: settings, messages: messages, onMetrics: nil)
        return Self.chunkStream(from: events)
    }

    func streamFastAction(
        settings: LlmSettings,
        messages: [ChatMessage],
        onMetrics: (@Sendable (LlmCallMetrics) -> Void)?
    ) -> AsyncThrowingStream<String, Error> {
        let events = streamFastActionCore(settings: settings, messages: messages, onMetrics: onMetrics)
        return Self.chunkStream(from: events)
    }

    func streamFastActionMeasured(
        settings: LlmSettings,
        messages: [ChatMessage]
    ) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        streamFastActionCore(settings: settings, messages: messages, onMetrics: nil)
    }

    /// 把事件流适配为旧的纯文本 chunk 流（丢弃 `.completed`）。
    private static func chunkStream(
        from events: AsyncThrowingStream<LlmStreamEvent, Error>
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await event in events {
                        if case .chunk(let piece) = event {
                            continuation.yield(piece)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func streamFastActionCore(
        settings: LlmSettings,
        messages: [ChatMessage],
        onMetrics: (@Sendable (LlmCallMetrics) -> Void)?
    ) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        let session = self.session
        return AsyncThrowingStream { [weak self] continuation in
            let requestStart = Date()
            var baseMetrics = Self.makeMetrics(
                mode: .fastAction,
                settings: settings,
                messages: messages,
                maxTokens: Self.fastActionMaxTokens,
                temperature: Self.fastTemperature,
                requestStartAt: requestStart,
                payloadBytes: 0
            )

            func failValidation(_ error: LlmError) {
                let endedAt = Date()
                baseMetrics.streamEndAt = endedAt
                baseMetrics.firstLineAt = endedAt
                baseMetrics.error = Self.lmErrorText(error)
                baseMetrics.requestCount = 0
                self?.recordMetrics(baseMetrics)
                onMetrics?(baseMetrics)
                continuation.finish(throwing: error)
            }

            guard settings.isConfigured else {
                failValidation(.notConfigured)
                return
            }
            guard let url = Self.resolveChatCompletionsURL(base: settings.baseURL) else {
                failValidation(.invalidURL(settings.baseURL))
                return
            }
            let request: URLRequest
            do {
                request = try Self.makeRequest(
                    url: url,
                    settings: settings,
                    messages: messages,
                    mode: .fastAction,
                    streaming: true,
                    maxTokens: Self.fastActionMaxTokens
                )
            } catch let error as LlmError {
                failValidation(error)
                return
            } catch {
                failValidation(.decoding(error.localizedDescription))
                return
            }
            baseMetrics.payloadBytes = request.httpBody?.count ?? 0

            let id = UUID()
            let metricsSink: @Sendable (LlmCallMetrics) -> Void = { [weak self] metrics in
                self?.recordMetrics(metrics)
                onMetrics?(metrics)
            }
            let delegate = ChatStreamDelegate(
                continuation: continuation,
                initialMetrics: baseMetrics,
                onMetrics: metricsSink
            )
            let streamSession = URLSession(configuration: session.configuration, delegate: delegate, delegateQueue: nil)
            let task = streamSession.dataTask(with: request)
            delegate.attach(session: streamSession, task: task, onFinish: { [weak self] in
                self?.clearActive(id: id)
            })

            self?.registerActive(id: id) {
                task.cancel()
            }
            continuation.onTermination = { [weak self] _ in
                task.cancel()
                self?.clearActive(id: id)
            }
            task.resume()
        }
    }

    func reflect(settings: LlmSettings, messages: [ChatMessage]) async throws -> ReflectionDecision {
        try await reflectMeasured(settings: settings, messages: messages).0
    }

    func reflectMeasured(
        settings: LlmSettings,
        messages: [ChatMessage]
    ) async throws -> (ReflectionDecision, LlmCallMetrics) {
        let requestStart = Date()
        var metrics = Self.makeMetrics(
            mode: .slowReflect,
            settings: settings,
            messages: messages,
            maxTokens: Self.slowReflectMaxTokens,
            temperature: Self.slowTemperature,
            requestStartAt: requestStart,
            payloadBytes: 0
        )
        do {
            guard settings.isConfigured else { throw LlmError.notConfigured }
            guard let url = Self.resolveChatCompletionsURL(base: settings.baseURL) else {
                throw LlmError.invalidURL(settings.baseURL)
            }
            let slowRequest = try Self.makeNonStreamRequest(
                url: url,
                settings: settings,
                messages: messages,
                mode: .slowReflect,
                maxTokens: Self.slowReflectMaxTokens
            )
            metrics.payloadBytes = slowRequest.httpBody?.count ?? 0
            metrics.requestCount = 1
            let slowData = try await performNonStream(request: slowRequest)
            metrics.firstTokenAt = Date()
            let slowObj = try Self.parseNonStreamObject(slowData)
            let slowMessage = try Self.extractNonStreamMessage(from: slowObj)
            let slowUsage = Self.parseUsage(from: slowObj)
            var totalUsage = slowUsage ?? LlmUsage()
            var content = slowMessage.content.trimmingCharacters(in: .whitespacesAndNewlines)

            if content.isEmpty {
                // 低思考耗尽了 max_tokens、content 落在 <think> 内：立即用关闭思考的补救请求
                // 根据 reasoning_content 末尾摘要输出最终 JSON（对齐 macOS reflect_low_thinking）。
                if Task.isCancelled { throw LlmError.cancelled }
                metrics.rescueUsed = true
                metrics.requestCount = 2
                let reasoningExcerpt = String(slowMessage.reasoning.suffix(2000))
                var rescueMessages = messages
                rescueMessages.append(ChatMessage(
                    role: .user,
                    text: "[Completed reasoning excerpt]\n\(reasoningExcerpt)\n\n" +
                        "Output ONLY the final valid JSON object with exact keys: " +
                        "task_completed, should_continue, next_action_plan."
                ))
                let rescueRequest = try Self.makeNonStreamRequest(
                    url: url,
                    settings: settings,
                    messages: rescueMessages,
                    mode: .reflectRescue,
                    maxTokens: Self.rescueMaxTokens
                )
                let rescueData = try await performNonStream(request: rescueRequest)
                let rescueObj = try Self.parseNonStreamObject(rescueData)
                if let rescueUsage = Self.parseUsage(from: rescueObj) {
                    totalUsage = Self.mergeUsage(totalUsage, rescueUsage)
                }
                content = try Self.extractNonStreamContent(from: rescueObj)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }

            guard !content.isEmpty else { throw LlmError.emptyResponse }
            let decision = ReflectionDecision.parse(content)
            let endedAt = Date()
            metrics.streamEndAt = endedAt
            metrics.firstLineAt = endedAt
            metrics.usagePromptTokens = totalUsage.promptTokens
            metrics.usageCompletionTokens = totalUsage.completionTokens
            metrics.usageTotalTokens = totalUsage.totalTokens
            metrics.error = nil
            recordMetrics(metrics)
            return (decision, metrics)
        } catch {
            let endedAt = Date()
            metrics.streamEndAt = endedAt
            metrics.firstLineAt = endedAt
            metrics.error = Self.lmErrorText(error)
            recordMetrics(metrics)
            throw error
        }
    }

    /// 执行一次非流式请求：65s 读超时、登记/清理 activeCall、错误统一映射。
    private func performNonStream(request: URLRequest) async throws -> Data {
        var request = request
        // 参考 Android 读超时 65s。
        request.timeoutInterval = 65
        if Task.isCancelled { throw LlmError.cancelled }

        let id = UUID()
        let inner = Task { try await session.data(for: request) }
        registerActive(id: id) {
            inner.cancel()
        }
        defer { clearActive(id: id) }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await withTaskCancellationHandler {
                try await inner.value
            } onCancel: {
                inner.cancel()
            }
        } catch {
            throw Self.mapError(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw LlmError.network("无效的 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw LlmError.http(
                status: http.statusCode,
                message: Self.formatHttpError(status: http.statusCode, body: body)
            )
        }
        return data
    }

    private static func makeNonStreamRequest(
        url: URL,
        settings: LlmSettings,
        messages: [ChatMessage],
        mode: RequestMode,
        maxTokens: Int
    ) throws -> URLRequest {
        do {
            return try makeRequest(
                url: url,
                settings: settings,
                messages: messages,
                mode: mode,
                streaming: false,
                maxTokens: maxTokens
            )
        } catch let error as LlmError {
            throw error
        } catch {
            throw LlmError.decoding(error.localizedDescription)
        }
    }

    private static func parseNonStreamObject(_ data: Data) throws -> [String: Any] {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw LlmError.emptyResponse }
        guard let raw = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let obj = raw as? [String: Any] else {
            throw LlmError.decoding("模型响应不是有效的 JSON")
        }
        return obj
    }

    /// 线程安全：可从任意上下文调用，取消当前在途请求。
    func cancelActiveCall() {
        lock.lock()
        let call = activeCall
        activeCall = nil
        lock.unlock()
        call?.cancel()
    }

    // MARK: - Active call bookkeeping

    private func registerActive(id: UUID, cancel: @escaping () -> Void) {
        lock.lock()
        activeCall = (id, cancel)
        lock.unlock()
    }

    private func clearActive(id: UUID) {
        lock.lock()
        if activeCall?.id == id {
            activeCall = nil
        }
        lock.unlock()
    }

    // MARK: - Request building

    /// 与 macOS `_supports_template_kwargs` 对齐：OpenAI 官方 / Gemini / OpenCode 不支持
    /// `chat_template_kwargs`，其余 OpenAI 兼容端点（vLLM / DeepSeek / Qwen 等）支持。
    static func supportsTemplateKwargs(baseURL: String) -> Bool {
        let lower = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("api.openai.com")
            || lower.contains("generativelanguage.googleapis.com")
            || lower.contains("opencode.ai") {
            return false
        }
        return true
    }

    static func isDeepSeekModel(_ model: String) -> Bool {
        model.lowercased().contains("deepseek")
    }

    static func makeRequest(
        url: URL,
        settings: LlmSettings,
        messages: [ChatMessage],
        mode: RequestMode = .fastAction,
        streaming: Bool,
        maxTokens: Int
    ) throws -> URLRequest {
        let model = normalizeField(settings.model)
        let apiKey = normalizeField(settings.apiKey)
        let isSlow = mode == .slowReflect
        var payload: [String: Any] = [
            "model": model,
            "messages": encodeMessages(messages),
            "stream": streaming,
            "temperature": isSlow ? slowTemperature : fastTemperature,
            "max_tokens": maxTokens
        ]
        if streaming {
            // 对齐 macOS：请求流结束时的 usage；多数 OpenAI 兼容代理会忽略该字段。
            payload["stream_options"] = ["include_usage": true]
        }
        if isSlow || mode == .reflectRescue {
            payload["response_format"] = ["type": "json_object"]
        }
        if supportsTemplateKwargs(baseURL: settings.baseURL) {
            let deepSeek = isDeepSeekModel(model)
            if isSlow {
                var kwargs: [String: Any] = [
                    "enable_thinking": true,
                    "reasoning_effort": slowReasoningEffort
                ]
                if deepSeek {
                    kwargs["thinking_mode"] = "thinking"
                } else {
                    payload["reasoning_effort"] = slowReasoningEffort
                }
                payload["chat_template_kwargs"] = kwargs
            } else {
                // 快执行 / 慢校验补救：明确关闭思考，直接输出指令或 JSON。
                var kwargs: [String: Any] = ["enable_thinking": false]
                if deepSeek {
                    kwargs["thinking_mode"] = "chat"
                }
                payload["chat_template_kwargs"] = kwargs
            }
        }
        let body: Data
        do {
            body = try JSONSerialization.data(withJSONObject: payload, options: [])
        } catch {
            throw LlmError.decoding("无法编码请求内容：\(error.localizedDescription)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(streaming ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// 文本消息 → `{"role", "content": "..."}`；带图消息 → 多模态 content 数组（text + image_url data URL）。
    static func encodeMessages(_ messages: [ChatMessage]) -> [[String: Any]] {
        messages.map { message in
            var entry: [String: Any] = ["role": message.role.rawValue]
            if let imageBase64 = message.imageJPEGBase64 {
                entry["content"] = [
                    ["type": "text", "text": message.text],
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(imageBase64)"]]
                ] as [[String: Any]]
            } else {
                entry["content"] = message.text
            }
            return entry
        }
    }

    private static func normalizeField(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func makeMetrics(
        mode: LlmCallMode,
        settings: LlmSettings,
        messages: [ChatMessage],
        maxTokens: Int,
        temperature: Double,
        requestStartAt: Date,
        payloadBytes: Int
    ) -> LlmCallMetrics {
        LlmCallMetrics(
            mode: mode,
            model: normalizeField(settings.model),
            requestStartAt: requestStartAt,
            payloadBytes: payloadBytes,
            imageCount: messages.filter { $0.imageJPEGBase64 != nil }.count,
            messageCount: messages.count,
            maxTokens: maxTokens,
            temperature: temperature
        )
    }

    // MARK: - Response parsing

    /// SSE 单行解析结果。
    enum SSELineResult: Equatable {
        case ignored
        case piece(String)
        case done
    }

    /// SSE 单行详细解析结果：保留 `parseSSELine` 的既有语义，同时带出 `usage`（choices 为空的末尾 chunk）。
    struct SSEDetailedParse: Equatable {
        var result: SSELineResult
        var usage: LlmUsage?
    }

    /// 解析一行 SSE 文本：只看 `data:` 行；`[DONE]` 结束；`error` 字段抛 `.server`。
    static func parseSSELine(_ rawLine: String) throws -> SSELineResult {
        try parseSSELineDetailed(rawLine).result
    }

    /// 解析一行 SSE 文本并提取 `usage`（仅新增字段，不改变 `parseSSELine` 行为）。
    static func parseSSELineDetailed(_ rawLine: String) throws -> SSEDetailedParse {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("data:") else { return SSEDetailedParse(result: .ignored, usage: nil) }
        let data = String(line.dropFirst("data:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        if data.isEmpty { return SSEDetailedParse(result: .ignored, usage: nil) }
        if data == "[DONE]" { return SSEDetailedParse(result: .done, usage: nil) }

        guard let raw = try? JSONSerialization.jsonObject(with: Data(data.utf8)),
              let obj = raw as? [String: Any] else {
            throw LlmError.decoding("无法解析模型流式数据")
        }
        if let errorValue = obj["error"], !(errorValue is NSNull) {
            throw LlmError.server(errorMessageString(errorValue))
        }
        let usage = parseUsage(from: obj)
        guard let choices = obj["choices"] as? [Any],
              let first = choices.first as? [String: Any] else {
            return SSEDetailedParse(result: .ignored, usage: usage)
        }
        if let delta = first["delta"] as? [String: Any] {
            // 仅取 delta.content；reasoning_content 等其他字段忽略。
            if let content = delta["content"] as? String, !content.isEmpty {
                return SSEDetailedParse(result: .piece(content), usage: usage)
            }
            return SSEDetailedParse(result: .ignored, usage: usage)
        }
        if let text = first["text"] as? String, !text.isEmpty {
            return SSEDetailedParse(result: .piece(text), usage: usage)
        }
        return SSEDetailedParse(result: .ignored, usage: usage)
    }

    /// 从响应对象解析 OpenAI 兼容 `usage`（stream chunk / 非流式响应体通用）。
    static func parseUsage(from obj: [String: Any]) -> LlmUsage? {
        guard let raw = obj["usage"] as? [String: Any] else { return nil }
        func value(_ keys: [String]) -> Int? {
            for key in keys {
                if let number = raw[key] as? NSNumber { return number.intValue }
                if let intValue = raw[key] as? Int { return intValue }
                if let doubleValue = raw[key] as? Double { return Int(doubleValue) }
            }
            return nil
        }
        let prompt = value(["prompt_tokens", "input_tokens"])
        let completion = value(["completion_tokens", "output_tokens"])
        let total = value(["total_tokens"])
        guard prompt != nil || completion != nil || total != nil else { return nil }
        return LlmUsage(promptTokens: prompt, completionTokens: completion, totalTokens: total)
    }

    /// 合并两次请求的 usage（用于 reflect 补救请求），逐字段相加。
    static func mergeUsage(_ lhs: LlmUsage, _ rhs: LlmUsage) -> LlmUsage {
        func sum(_ a: Int?, _ b: Int?) -> Int? {
            switch (a, b) {
            case (nil, nil): return nil
            case (let x?, nil): return x
            case (nil, let y?): return y
            case (let x?, let y?): return x + y
            }
        }
        return LlmUsage(
            promptTokens: sum(lhs.promptTokens, rhs.promptTokens),
            completionTokens: sum(lhs.completionTokens, rhs.completionTokens),
            totalTokens: sum(lhs.totalTokens, rhs.totalTokens)
        )
    }

    /// 解析非流式响应体：`error` → `.server`；否则取 `choices[0].message.content` 与思考内容
    /// （`reasoning_content` 或 `reasoning`，供低思考耗尽 max_tokens 时补救）。
    static func extractNonStreamMessage(from obj: [String: Any]) throws -> (content: String, reasoning: String) {
        if let errorValue = obj["error"], !(errorValue is NSNull) {
            throw LlmError.server(errorMessageString(errorValue))
        }
        guard let choices = obj["choices"] as? [Any],
              let first = choices.first as? [String: Any] else {
            return ("", "")
        }
        if let message = first["message"] as? [String: Any] {
            let content = message["content"] as? String ?? ""
            let reasoning = (message["reasoning_content"] as? String)
                ?? (message["reasoning"] as? String)
                ?? ""
            return (content, reasoning)
        }
        if let text = first["text"] as? String {
            return (text, "")
        }
        return ("", "")
    }

    /// 解析非流式响应体：`error` → `.server`；否则取 `choices[0].message.content`（或 `choices[0].text`）。
    static func extractNonStreamContent(from obj: [String: Any]) throws -> String {
        try extractNonStreamMessage(from: obj).content
    }

    /// JSON `error` 字段 → 可读消息（对齐 Kotlin：`error.message` 优先，否则把 `error` 当字符串）。
    static func errorMessageString(_ value: Any) -> String {
        if let dict = value as? [String: Any] {
            if let message = dict["message"] as? String, !message.isEmpty {
                return message
            }
            return "未知错误"
        }
        if let string = value as? String {
            return string
        }
        return String(describing: value)
    }

    /// 非 2xx 响应 → 可读错误消息：优先取 JSON `error.message` / `message`（截断 180 字），
    /// 否则 `HTTP <code>: <body 前 160 字>`，空 body 则 `HTTP <code>`。
    static func formatHttpError(status: Int, body: String?) -> String {
        let trimmed = (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{"),
           let raw = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)),
           let obj = raw as? [String: Any] {
            var candidate: String?
            if let errorDict = obj["error"] as? [String: Any], let message = errorDict["message"] as? String {
                candidate = message
            }
            if candidate?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                if let topMessage = obj["message"] as? String {
                    candidate = topMessage
                } else if let errorString = obj["error"] as? String {
                    candidate = errorString
                }
            }
            if let message = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty {
                return String(message.prefix(180))
            }
        }
        if !trimmed.isEmpty {
            return "HTTP \(status): \(String(trimmed.prefix(160)))"
        }
        return "HTTP \(status)"
    }

    /// 把 URLSession / Task 错误统一映射成 `LlmError`。
    static func mapError(_ error: Error) -> LlmError {
        if let llmError = error as? LlmError { return llmError }
        if error is CancellationError { return .cancelled }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled { return .cancelled }
            return .network(urlError.localizedDescription)
        }
        if Task.isCancelled { return .cancelled }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return .cancelled
        }
        return .network(error.localizedDescription)
    }

    private static func lmErrorText(_ error: Error) -> String {
        if let llm = error as? LlmError {
            return llm.errorDescription ?? "\(llm)"
        }
        if error is CancellationError { return "请求已取消" }
        return error.localizedDescription
    }
}

// MARK: - Streaming delegate

/// 逐块接收流式响应，按行缓冲解析 SSE；同时处理非 event-stream 回退、usage 提取、指标时间戳与错误映射。
private final class ChatStreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let continuation: AsyncThrowingStream<LlmStreamEvent, Error>.Continuation
    private let initialMetrics: LlmCallMetrics
    private let onMetrics: (@Sendable (LlmCallMetrics) -> Void)?
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var onFinish: (() -> Void)?
    private var statusCode: Int = 0
    private var isEventStream = false
    private var lineBuffer: [UInt8] = []
    private var rawBody = Data()
    private var finished = false
    private var firstTokenAt: Date?
    private var firstLineAt: Date?
    private var usage: LlmUsage?

    init(
        continuation: AsyncThrowingStream<LlmStreamEvent, Error>.Continuation,
        initialMetrics: LlmCallMetrics,
        onMetrics: (@Sendable (LlmCallMetrics) -> Void)?
    ) {
        self.continuation = continuation
        self.initialMetrics = initialMetrics
        self.onMetrics = onMetrics
    }

    func attach(session: URLSession, task: URLSessionDataTask, onFinish: @escaping () -> Void) {
        lock.lock()
        self.session = session
        self.task = task
        self.onFinish = onFinish
        lock.unlock()
    }

    // MARK: URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        if let http = response as? HTTPURLResponse {
            statusCode = http.statusCode
            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            isEventStream = contentType.contains("event-stream")
        } else {
            statusCode = 0
        }
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        let streaming = (200..<300).contains(statusCode) && isEventStream
        if streaming {
            lineBuffer.append(contentsOf: data)
            let lines = drainCompleteLinesLocked()
            lock.unlock()
            for line in lines {
                if processLine(line) { return }
            }
        } else {
            rawBody.append(data)
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finishFailure(OpenAICompatibleClient.mapError(error))
            return
        }
        if isFinished() { return }

        lock.lock()
        let status = statusCode
        let streaming = isEventStream
        let body = rawBody
        lock.unlock()

        guard status != 0 else {
            finishFailure(.network("无效的 HTTP 响应"))
            return
        }
        guard (200..<300).contains(status) else {
            let text = String(decoding: body, as: UTF8.self)
            let message = OpenAICompatibleClient.formatHttpError(status: status, body: text)
            finishFailure(.http(status: status, message: message))
            return
        }

        if streaming {
            lock.lock()
            let remaining = lineBuffer.isEmpty ? nil : String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll()
            lock.unlock()
            if let remaining, !remaining.isEmpty {
                if processLine(remaining) { return }
            }
            finishSuccess()
            return
        }

        // 非 event-stream：代理可能直接回普通 JSON，或省略 Content-Type 的 SSE。
        let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            finishSuccess()
            return
        }
        if text.hasPrefix("{") {
            do {
                guard let raw = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
                      let obj = raw as? [String: Any] else {
                    throw LlmError.decoding("模型响应不是有效的 JSON")
                }
                let content = try OpenAICompatibleClient.extractNonStreamContent(from: obj)
                if let parsedUsage = OpenAICompatibleClient.parseUsage(from: obj) {
                    updateUsage(parsedUsage)
                }
                if !content.isEmpty {
                    recordFirstToken()
                    continuation.yield(.chunk(content))
                }
                finishSuccess()
            } catch let error as LlmError {
                finishFailure(error)
            } catch {
                finishFailure(.decoding(error.localizedDescription))
            }
            return
        }
        var terminated = false
        for line in text.split(whereSeparator: \.isNewline) {
            if processLine(String(line)) {
                terminated = true
                break
            }
        }
        if !terminated {
            finishSuccess()
        }
    }

    // MARK: Parsing helpers

    private func isFinished() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    private func drainCompleteLinesLocked() -> [String] {
        var lines: [String] = []
        var lineStart = 0
        var index = 0
        while index < lineBuffer.count {
            if lineBuffer[index] == 0x0A {
                lines.append(String(decoding: lineBuffer[lineStart..<index], as: UTF8.self))
                lineStart = index + 1
            }
            index += 1
        }
        if lineStart > 0 {
            lineBuffer.removeFirst(lineStart)
        }
        return lines
    }

    private func recordFirstToken() {
        lock.lock()
        if firstTokenAt == nil {
            firstTokenAt = Date()
        }
        lock.unlock()
    }

    private func recordPiece(_ piece: String) {
        let now = Date()
        lock.lock()
        if firstTokenAt == nil {
            firstTokenAt = now
        }
        if firstLineAt == nil && piece.contains("\n") {
            firstLineAt = now
        }
        lock.unlock()
    }

    private func updateUsage(_ newUsage: LlmUsage) {
        lock.lock()
        var merged = usage ?? LlmUsage()
        if let value = newUsage.promptTokens { merged.promptTokens = value }
        if let value = newUsage.completionTokens { merged.completionTokens = value }
        if let value = newUsage.totalTokens { merged.totalTokens = value }
        usage = merged
        lock.unlock()
    }

    /// 返回 true 表示流已终止（完成或出错），后续行不再处理。
    private func processLine(_ line: String) -> Bool {
        if isFinished() { return true }
        do {
            let parsed = try OpenAICompatibleClient.parseSSELineDetailed(line)
            if let parsedUsage = parsed.usage {
                updateUsage(parsedUsage)
            }
            switch parsed.result {
            case .ignored:
                return false
            case .piece(let piece):
                recordPiece(piece)
                continuation.yield(.chunk(piece))
                return false
            case .done:
                finishSuccess()
                return true
            }
        } catch let error as LlmError {
            finishFailure(error)
            return true
        } catch {
            finishFailure(.decoding(error.localizedDescription))
            return true
        }
    }

    private func finalizeMetrics(endedAt: Date, errorText: String?) -> LlmCallMetrics {
        lock.lock()
        var metrics = initialMetrics
        metrics.firstTokenAt = firstTokenAt
        metrics.firstLineAt = firstLineAt ?? endedAt
        metrics.streamEndAt = endedAt
        metrics.usagePromptTokens = usage?.promptTokens
        metrics.usageCompletionTokens = usage?.completionTokens
        metrics.usageTotalTokens = usage?.totalTokens
        metrics.requestCount = 1
        metrics.error = errorText
        lock.unlock()
        return metrics
    }

    private func finishSuccess() {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let session = self.session
        let task = self.task
        let onFinish = self.onFinish
        self.session = nil
        self.task = nil
        self.onFinish = nil
        lock.unlock()

        let endedAt = Date()
        let metrics = finalizeMetrics(endedAt: endedAt, errorText: nil)
        onFinish?()
        onMetrics?(metrics)
        continuation.yield(.completed(metrics))
        continuation.finish()
        task?.cancel()
        session?.finishTasksAndInvalidate()
    }

    private func finishFailure(_ error: LlmError) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let session = self.session
        let task = self.task
        let onFinish = self.onFinish
        self.session = nil
        self.task = nil
        self.onFinish = nil
        lock.unlock()

        let endedAt = Date()
        let metrics = finalizeMetrics(
            endedAt: endedAt,
            errorText: error.errorDescription ?? "\(error)"
        )
        onFinish?()
        onMetrics?(metrics)
        continuation.finish(throwing: error)
        task?.cancel()
        session?.finishTasksAndInvalidate()
    }
}
