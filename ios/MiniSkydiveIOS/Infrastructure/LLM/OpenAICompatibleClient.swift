import Foundation

/// OpenAI 兼容的 LLM 客户端（Chat Completions）。
/// 行为对齐 Android `ai.miniskydive.app.brain.OpenAICompatibleClient.kt`：
/// - `streamFastAction`：SSE 流式读取 `choices[0].delta.content`；代理回普通 JSON 时回退为非流式解析；
/// - `reflect`：非流式低思考校验，解析为 `ReflectionDecision`；
/// - 请求 URL 由 `resolveChatCompletionsURL` 按 Kotlin 规则补全；
/// - 错误统一映射为 `LlmError`（中文可读文案）。
final class OpenAICompatibleClient: LlmService, @unchecked Sendable {
    private let session: URLSession
    private let lock = NSLock()
    /// 当前在途请求（流式或 reflect）。同一时刻只保留最近一次调用，与 Kotlin 的 activeCallRef 语义一致。
    private var activeCall: (id: UUID, cancel: () -> Void)?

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

    func streamFastAction(settings: LlmSettings, messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { [session] continuation in
            guard settings.isConfigured else {
                continuation.finish(throwing: LlmError.notConfigured)
                return
            }
            guard let url = Self.resolveChatCompletionsURL(base: settings.baseURL) else {
                continuation.finish(throwing: LlmError.invalidURL(settings.baseURL))
                return
            }
            let request: URLRequest
            do {
                request = try Self.makeRequest(
                    url: url,
                    settings: settings,
                    messages: messages,
                    streaming: true,
                    maxTokens: 512
                )
            } catch {
                continuation.finish(throwing: error)
                return
            }

            let id = UUID()
            let delegate = ChatStreamDelegate(continuation: continuation)
            let streamSession = URLSession(configuration: session.configuration, delegate: delegate, delegateQueue: nil)
            let task = streamSession.dataTask(with: request)
            delegate.attach(session: streamSession, task: task, onFinish: { [weak self] in
                self?.clearActive(id: id)
            })

            self.registerActive(id: id) {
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
        guard settings.isConfigured else { throw LlmError.notConfigured }
        guard let url = Self.resolveChatCompletionsURL(base: settings.baseURL) else {
            throw LlmError.invalidURL(settings.baseURL)
        }
        var request: URLRequest
        do {
            request = try Self.makeRequest(
                url: url,
                settings: settings,
                messages: messages,
                streaming: false,
                maxTokens: 256
            )
        } catch let error as LlmError {
            throw error
        } catch {
            throw LlmError.decoding(error.localizedDescription)
        }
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

        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw LlmError.emptyResponse }
        guard let raw = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let obj = raw as? [String: Any] else {
            throw LlmError.decoding("模型响应不是有效的 JSON")
        }
        let content = try Self.extractNonStreamContent(from: obj)
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LlmError.emptyResponse }
        return ReflectionDecision.parse(trimmed)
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

    static func makeRequest(
        url: URL,
        settings: LlmSettings,
        messages: [ChatMessage],
        streaming: Bool,
        maxTokens: Int
    ) throws -> URLRequest {
        let model = normalizeField(settings.model)
        let apiKey = normalizeField(settings.apiKey)
        let payload: [String: Any] = [
            "model": model,
            "messages": encodeMessages(messages),
            "stream": streaming,
            "temperature": 0.1,
            "max_tokens": maxTokens
        ]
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

    // MARK: - Response parsing

    /// SSE 单行解析结果。
    enum SSELineResult: Equatable {
        case ignored
        case piece(String)
        case done
    }

    /// 解析一行 SSE 文本：只看 `data:` 行；`[DONE]` 结束；`error` 字段抛 `.server`。
    static func parseSSELine(_ rawLine: String) throws -> SSELineResult {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("data:") else { return .ignored }
        let data = String(line.dropFirst("data:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        if data.isEmpty { return .ignored }
        if data == "[DONE]" { return .done }

        guard let raw = try? JSONSerialization.jsonObject(with: Data(data.utf8)),
              let obj = raw as? [String: Any] else {
            throw LlmError.decoding("无法解析模型流式数据")
        }
        if let errorValue = obj["error"], !(errorValue is NSNull) {
            throw LlmError.server(errorMessageString(errorValue))
        }
        guard let choices = obj["choices"] as? [Any],
              let first = choices.first as? [String: Any] else {
            return .ignored
        }
        if let delta = first["delta"] as? [String: Any] {
            // 仅取 delta.content；reasoning_content 等其他字段忽略。
            if let content = delta["content"] as? String, !content.isEmpty {
                return .piece(content)
            }
            return .ignored
        }
        if let text = first["text"] as? String, !text.isEmpty {
            return .piece(text)
        }
        return .ignored
    }

    /// 解析非流式响应体：`error` → `.server`；否则取 `choices[0].message.content`（或 `choices[0].text`）。
    static func extractNonStreamContent(from obj: [String: Any]) throws -> String {
        if let errorValue = obj["error"], !(errorValue is NSNull) {
            throw LlmError.server(errorMessageString(errorValue))
        }
        guard let choices = obj["choices"] as? [Any],
              let first = choices.first as? [String: Any] else {
            return ""
        }
        if let message = first["message"] as? [String: Any], let content = message["content"] as? String {
            return content
        }
        if let text = first["text"] as? String {
            return text
        }
        return ""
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
}

// MARK: - Streaming delegate

/// 逐块接收流式响应，按行缓冲解析 SSE；同时处理非 event-stream 回退与错误映射。
private final class ChatStreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let continuation: AsyncThrowingStream<String, Error>.Continuation
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var onFinish: (() -> Void)?
    private var statusCode: Int = 0
    private var isEventStream = false
    private var lineBuffer: [UInt8] = []
    private var rawBody = Data()
    private var finished = false

    init(continuation: AsyncThrowingStream<String, Error>.Continuation) {
        self.continuation = continuation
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
                if !content.isEmpty {
                    continuation.yield(content)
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

    /// 返回 true 表示流已终止（完成或出错），后续行不再处理。
    private func processLine(_ line: String) -> Bool {
        if isFinished() { return true }
        do {
            switch try OpenAICompatibleClient.parseSSELine(line) {
            case .ignored:
                return false
            case .piece(let piece):
                continuation.yield(piece)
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

        onFinish?()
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

        onFinish?()
        continuation.finish(throwing: error)
        task?.cancel()
        session?.finishTasksAndInvalidate()
    }
}
