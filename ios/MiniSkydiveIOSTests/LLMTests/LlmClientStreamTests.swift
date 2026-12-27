import XCTest
@testable import MiniSkydiveIOS

final class LlmClientStreamTests: XCTestCase {
    private var session: URLSession!
    private var client: OpenAICompatibleClient!

    override func setUp() {
        super.setUp()
        W3URLProtocol.reset()
        session = w3MakeTestSession()
        client = OpenAICompatibleClient(session: session)
    }

    override func tearDown() {
        client?.cancelActiveCall()
        session?.invalidateAndCancel()
        W3URLProtocol.reset()
        client = nil
        session = nil
        super.tearDown()
    }

    private func makeSettings(
        baseURL: String = "https://llm.test/v1",
        apiKey: String = "sk-test-key",
        model: String = "gpt-test"
    ) -> LlmSettings {
        LlmSettings(baseURL: baseURL, apiKey: apiKey, model: model, maxSteps: 12)
    }

    // MARK: - SSE happy path + request shape

    func testStreamFastActionParsesSSEAndSendsExpectedRequest() async throws {
        let sseText = [
            "data: {\"id\":\"chatcmpl-1\",\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\"},\"finish_reason\":null}]}",
            "",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"reasoning_content\":\"hidden thinking\"}}]}",
            "",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"你\"}}]}",
            "",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"好，\"}}]}",
            "",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"世界\"},\"finish_reason\":\"stop\"}]}",
            "",
            "data: [DONE]",
            ""
        ].joined(separator: "\n")
        let fullData = Data(sseText.utf8)

        // 构造跨 chunk 边界：在有意的位置切开（落在中文字符的 UTF-8 多字节序列中间）。
        let niRange = try XCTUnwrap(fullData.range(of: Data("你".utf8)))
        let haoRange = try XCTUnwrap(fullData.range(of: Data("好".utf8)))
        let cut1 = niRange.lowerBound + 1
        let cut2 = haoRange.lowerBound + 2
        var chunks: [Data] = [
            fullData.subdata(in: 0..<cut1),
            fullData.subdata(in: cut1..<cut2),
            fullData.subdata(in: cut2..<fullData.count)
        ]
        // 再细分成更多小块，确保一行 JSON 可能被拆到多个 data 回调里。
        let fineChunks = chunks.flatMap { chunk -> [Data] in
            guard chunk.count > 17 else { return [chunk] }
            var pieces: [Data] = []
            var start = chunk.startIndex
            while start < chunk.endIndex {
                let end = min(start + 17, chunk.endIndex)
                pieces.append(chunk.subdata(in: start..<end))
                start = end
            }
            return pieces
        }
        chunks = fineChunks

        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/event-stream; charset=utf-8"],
                chunks: chunks,
                chunkDelay: 0.002
            )
        }

        let messages: [ChatMessage] = [
            ChatMessage(role: .system, text: "你是测试助手"),
            ChatMessage(role: .user, text: "点击按钮", imageJPEGBase64: "QUJD"),
            ChatMessage(role: .assistant, text: "好的"),
            ChatMessage(role: .user, text: "继续")
        ]
        let outcome = await w3Collect(
            client.streamFastAction(settings: makeSettings(), messages: messages)
        )

        XCTAssertNil(outcome.llmError, "流式请求不应失败：\(outcome.rawError ?? "")")
        XCTAssertEqual(outcome.chunks, ["你", "好，", "世界"], "应只拼接 delta.content，忽略 reasoning_content")
        XCTAssertEqual(outcome.joined, "你好，世界")

        // 请求形态校验
        let requests = W3URLProtocol.capturedRequests
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://llm.test/v1/chat/completions")
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.header("Authorization"), "Bearer sk-test-key")
        XCTAssertEqual(request.header("Content-Type"), "application/json")
        XCTAssertEqual(request.header("Accept"), "text/event-stream")

        let body = try XCTUnwrap(request.body, "请求体不应为空")
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "gpt-test")
        XCTAssertEqual(json["stream"] as? Bool, true)
        XCTAssertEqual((json["temperature"] as? NSNumber)?.doubleValue ?? -1, 0.1, accuracy: 0.0001)
        XCTAssertEqual((json["max_tokens"] as? NSNumber)?.intValue, 768, "对齐 macOS action_max_tokens")
        XCTAssertNil(json["response_format"], "快执行不要求 JSON 输出")
        let streamOptions = try XCTUnwrap(json["stream_options"] as? [String: Any])
        XCTAssertEqual(streamOptions["include_usage"] as? Bool, true)
        let kwargs = try XCTUnwrap(json["chat_template_kwargs"] as? [String: Any],
                                   "支持模板参数的端点应关闭快执行思考")
        XCTAssertEqual(kwargs["enable_thinking"] as? Bool, false)
        XCTAssertNil(kwargs["thinking_mode"], "非 DeepSeek 模型不带 thinking_mode")

        let encodedMessages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(encodedMessages.count, 4)

        XCTAssertEqual(encodedMessages[0]["role"] as? String, "system")
        XCTAssertEqual(encodedMessages[0]["content"] as? String, "你是测试助手")

        XCTAssertEqual(encodedMessages[1]["role"] as? String, "user")
        let multimodal = try XCTUnwrap(encodedMessages[1]["content"] as? [[String: Any]])
        XCTAssertEqual(multimodal.count, 2)
        XCTAssertEqual(multimodal[0]["type"] as? String, "text")
        XCTAssertEqual(multimodal[0]["text"] as? String, "点击按钮")
        XCTAssertEqual(multimodal[1]["type"] as? String, "image_url")
        let imageURL = try XCTUnwrap(multimodal[1]["image_url"] as? [String: Any])
        XCTAssertEqual(imageURL["url"] as? String, "data:image/jpeg;base64,QUJD")

        XCTAssertEqual(encodedMessages[2]["role"] as? String, "assistant")
        XCTAssertEqual(encodedMessages[2]["content"] as? String, "好的")
        XCTAssertEqual(encodedMessages[3]["role"] as? String, "user")
        XCTAssertEqual(encodedMessages[3]["content"] as? String, "继续")
    }

    // MARK: - Fast mode dialect switches (macOS alignment)

    func testFastActionDeepSeekDisablesThinkingWithChatMode() async throws {
        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"noop\"}}]}\n\ndata: [DONE]\n\n"
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/event-stream"],
                chunks: [Data(sse.utf8)]
            )
        }
        _ = await w3Collect(
            client.streamFastAction(
                settings: makeSettings(model: "deepseek-v3.2"),
                messages: [ChatMessage(role: .user, text: "hi")]
            )
        )
        let request = try XCTUnwrap(W3URLProtocol.capturedRequests.first)
        let body = try XCTUnwrap(request.body)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let kwargs = try XCTUnwrap(json["chat_template_kwargs"] as? [String: Any])
        XCTAssertEqual(kwargs["enable_thinking"] as? Bool, false)
        XCTAssertEqual(kwargs["thinking_mode"] as? String, "chat")
    }

    func testFastActionOpenAIHostOmitsTemplateKwargs() async throws {
        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"noop\"}}]}\n\ndata: [DONE]\n\n"
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/event-stream"],
                chunks: [Data(sse.utf8)]
            )
        }
        _ = await w3Collect(
            client.streamFastAction(
                settings: makeSettings(baseURL: "https://api.openai.com/v1", model: "gpt-4o-mini"),
                messages: [ChatMessage(role: .user, text: "hi")]
            )
        )
        let request = try XCTUnwrap(W3URLProtocol.capturedRequests.first)
        let body = try XCTUnwrap(request.body)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertNil(json["chat_template_kwargs"], "OpenAI 官方端点不支持 chat_template_kwargs")
        XCTAssertEqual((json["max_tokens"] as? NSNumber)?.intValue, 768)
    }

    // MARK: - Authorization header

    func testRequestOmitsAuthorizationWhenAPIKeyBlank() async throws {
        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\ndata: [DONE]\n\n"
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/event-stream"],
                chunks: [Data(sse.utf8)]
            )
        }
        let outcome = await w3Collect(
            client.streamFastAction(
                settings: makeSettings(apiKey: "   "),
                messages: [ChatMessage(role: .user, text: "hi")]
            )
        )
        XCTAssertNil(outcome.llmError)
        XCTAssertEqual(outcome.joined, "ok")

        let request = try XCTUnwrap(W3URLProtocol.capturedRequests.first)
        XCTAssertNil(request.header("Authorization"), "API Key 为空时不应带 Authorization 头")
    }

    // MARK: - Non-stream fallback

    func testNonEventStreamJSONResponseYieldsContentOnce() async throws {
        let payload: [String: Any] = [
            "id": "chatcmpl-json",
            "choices": [
                [
                    "index": 0,
                    "message": ["role": "assistant", "content": "直接回答"],
                    "finish_reason": "stop"
                ]
            ]
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "application/json"],
                chunks: [body]
            )
        }
        let outcome = await w3Collect(
            client.streamFastAction(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "hi")]
            )
        )
        XCTAssertNil(outcome.llmError)
        XCTAssertEqual(outcome.chunks, ["直接回答"], "代理回普通 JSON 时应一次性 yield 并结束")
    }

    func testMissingEventStreamContentTypeStillParsesSSELines() async throws {
        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"A\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"B\"}}]}\n\ndata: [DONE]\n\n"
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/plain"],
                chunks: [Data(sse.utf8)]
            )
        }
        let outcome = await w3Collect(
            client.streamFastAction(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "hi")]
            )
        )
        XCTAssertNil(outcome.llmError)
        XCTAssertEqual(outcome.chunks, ["A", "B"], "缺少 event-stream 头时应回退按 SSE 行解析")
    }

    func testSSEFinalLineWithoutNewlineAndChoiceTextFallback() async throws {
        // 最后一行没有换行符、没有 [DONE]，且使用 choices[0].text（部分兼容实现）。
        let sse = "data: {\"choices\":[{\"text\":\"首\"}]}\n\ndata: {\"choices\":[{\"text\":\"尾\"}]}"
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/event-stream"],
                chunks: [Data(sse.utf8)]
            )
        }
        let outcome = await w3Collect(
            client.streamFastAction(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "hi")]
            )
        )
        XCTAssertNil(outcome.llmError)
        XCTAssertEqual(outcome.chunks, ["首", "尾"], "无换行尾行也应被处理，并兼容 choices[0].text")
    }

    // MARK: - HTTP errors

    func testHTTP401SurfacesServerMessage() async throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "error": ["message": "Incorrect API key provided", "type": "invalid_request_error"]
        ])
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 401, headers: ["Content-Type": "application/json"], chunks: [body])
        }
        let outcome = await w3Collect(
            client.streamFastAction(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "hi")]
            )
        )
        XCTAssertEqual(outcome.llmError, .http(status: 401, message: "Incorrect API key provided"))
        let description = outcome.llmError?.errorDescription ?? ""
        XCTAssertTrue(description.contains("Incorrect API key provided"), "错误文案应包含服务端消息：\(description)")
        XCTAssertTrue(description.contains("401"), "错误文案应包含状态码：\(description)")
    }

    func testHTTP429SurfacesRateLimitMessage() async throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "error": ["message": "Rate limit reached for requests", "type": "requests"]
        ])
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 429, headers: ["Content-Type": "application/json"], chunks: [body])
        }
        let outcome = await w3Collect(
            client.streamFastAction(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "hi")]
            )
        )
        XCTAssertEqual(outcome.llmError, .http(status: 429, message: "Rate limit reached for requests"))
    }

    func testHTTP500NonJSONBodyFormatsHTTPError() async throws {
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 500,
                headers: ["Content-Type": "text/plain"],
                chunks: [Data("upstream exploded".utf8)]
            )
        }
        let outcome = await w3Collect(
            client.streamFastAction(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "hi")]
            )
        )
        XCTAssertEqual(outcome.llmError, .http(status: 500, message: "HTTP 500: upstream exploded"))
        let description = outcome.llmError?.errorDescription ?? ""
        XCTAssertTrue(description.contains("HTTP 500: upstream exploded"), "错误文案应包含 HTTP 状态与响应体：\(description)")
    }

    func testSSEErrorEventThrowsServerError() async throws {
        let sse = "data: {\"error\":{\"message\":\"rate limit\"}}\n\n"
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/event-stream"],
                chunks: [Data(sse.utf8)]
            )
        }
        let outcome = await w3Collect(
            client.streamFastAction(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "hi")]
            )
        )
        XCTAssertEqual(outcome.llmError, .server("rate limit"))
        XCTAssertTrue((outcome.llmError?.errorDescription ?? "").contains("rate limit"))
    }

    func testMalformedSSEDataLineThrowsDecodingError() async throws {
        let sse = "data: {not-json}\n\n"
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/event-stream"],
                chunks: [Data(sse.utf8)]
            )
        }
        let outcome = await w3Collect(
            client.streamFastAction(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "hi")]
            )
        )
        guard case .decoding = outcome.llmError else {
            XCTFail("应抛 LlmError.decoding，实际：\(String(describing: outcome.llmError))")
            return
        }
    }

    // MARK: - Local validation

    func testNotConfiguredWhenModelEmpty() async {
        let outcome = await w3Collect(
            client.streamFastAction(
                settings: makeSettings(model: "   "),
                messages: [ChatMessage(role: .user, text: "hi")]
            )
        )
        XCTAssertEqual(outcome.llmError, .notConfigured)
        XCTAssertEqual(outcome.chunks, [])
        XCTAssertTrue(W3URLProtocol.capturedRequests.isEmpty, "未配置时不应发出网络请求")
    }

    func testNotConfiguredWhenBaseURLEmpty() async {
        let outcome = await w3Collect(
            client.streamFastAction(
                settings: makeSettings(baseURL: ""),
                messages: [ChatMessage(role: .user, text: "hi")]
            )
        )
        XCTAssertEqual(outcome.llmError, .notConfigured)
        XCTAssertTrue(W3URLProtocol.capturedRequests.isEmpty)
    }

    func testInvalidURLFailsWithoutRequest() async {
        let outcome = await w3Collect(
            client.streamFastAction(
                settings: makeSettings(baseURL: "not a valid url"),
                messages: [ChatMessage(role: .user, text: "hi")]
            )
        )
        guard case .invalidURL = outcome.llmError else {
            XCTFail("应抛 LlmError.invalidURL，实际：\(String(describing: outcome.llmError))")
            return
        }
        XCTAssertTrue(W3URLProtocol.capturedRequests.isEmpty)
    }

    // MARK: - Cancellation

    func testCancelActiveCallEndsStreamWithCancelled() async throws {
        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"late\"}}]}\n\n"
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/event-stream"],
                chunks: [Data(sse.utf8)],
                responseDelay: 5.0
            )
        }

        let stream = client.streamFastAction(
            settings: makeSettings(),
            messages: [ChatMessage(role: .user, text: "hi")]
        )
        let consumer = Task { await w3Collect(stream) }

        await w3WaitUntil(timeout: 1.5) { W3URLProtocol.capturedRequests.count == 1 }
        XCTAssertEqual(W3URLProtocol.capturedRequests.count, 1, "请求应已发出并挂起")
        try await Task.sleep(nanoseconds: 100_000_000)

        // 从任意线程调用都不应崩溃/死锁。
        client.cancelActiveCall()
        let outcome = await w3WithTimeout(2.0) { await consumer.value }
        let resolved = try XCTUnwrap(outcome, "cancelActiveCall 后流应在 2 秒内结束")
        XCTAssertEqual(resolved.llmError, .cancelled, "应统一映射为 LlmError.cancelled")
        XCTAssertTrue(resolved.chunks.isEmpty)
        XCTAssertEqual(resolved.llmError?.errorDescription, "请求已取消")
    }

    func testConsumerTaskCancellationEndsStream() async throws {
        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"late\"}}]}\n\n"
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/event-stream"],
                chunks: [Data(sse.utf8)],
                responseDelay: 5.0
            )
        }

        let stream = client.streamFastAction(
            settings: makeSettings(),
            messages: [ChatMessage(role: .user, text: "hi")]
        )
        let consumer = Task { await w3Collect(stream) }

        await w3WaitUntil(timeout: 1.5) { W3URLProtocol.capturedRequests.count == 1 }
        XCTAssertEqual(W3URLProtocol.capturedRequests.count, 1)
        try await Task.sleep(nanoseconds: 100_000_000)

        consumer.cancel()
        let outcome = await w3WithTimeout(2.0) { await consumer.value }
        let resolved = try XCTUnwrap(outcome, "取消消费任务后流应在 2 秒内结束")

        // 流的结束方式取决于取消时序：可能直接以 CancellationError / LlmError.cancelled 结束，也可能正常结束。
        XCTAssertTrue(
            resolved.wasCancellation || resolved.llmError == .cancelled || resolved.llmError == nil,
            "取消后流应干净结束，实际 rawError=\(resolved.rawError ?? "nil") llmError=\(String(describing: resolved.llmError))"
        )

        // onTermination 应取消底层请求（URLProtocol 收到 stopLoading）。
        await w3WaitUntil(timeout: 1.5) { W3URLProtocol.stopCount > 0 }
        XCTAssertGreaterThan(W3URLProtocol.stopCount, 0, "提前结束迭代/取消任务时应取消底层网络请求")
    }
}
