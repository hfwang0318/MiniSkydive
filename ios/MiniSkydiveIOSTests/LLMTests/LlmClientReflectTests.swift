import XCTest
@testable import MiniSkydiveIOS

final class LlmClientReflectTests: XCTestCase {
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
        apiKey: String = "sk-reflect-key",
        model: String = "gpt-reflect"
    ) -> LlmSettings {
        LlmSettings(baseURL: baseURL, apiKey: apiKey, model: model, maxSteps: 24)
    }

    private func chatResponseBody(content: String) throws -> Data {
        let payload: [String: Any] = [
            "id": "chatcmpl-reflect",
            "choices": [
                [
                    "index": 0,
                    "message": ["role": "assistant", "content": content],
                    "finish_reason": "stop"
                ]
            ]
        ]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    // MARK: - Happy path

    func testReflectSendsNonStreamRequestAndParsesFencedJSON() async throws {
        let modelContent = "```json\n{\"task_completed\": true, \"should_continue\": true, \"next_action_plan\": \"验证页面结果\"}\n```"
        let body = try chatResponseBody(content: modelContent)
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 200, headers: ["Content-Type": "application/json"], chunks: [body])
        }

        let messages: [ChatMessage] = [
            ChatMessage(role: .system, text: "system prompt"),
            ChatMessage(role: .user, text: "请校验", imageJPEGBase64: "QUJD")
        ]
        let decision = try await client.reflect(settings: makeSettings(), messages: messages)

        XCTAssertTrue(decision.taskCompleted)
        XCTAssertFalse(decision.shouldContinue, "task_completed=true 时 shouldContinue 必须为 false")
        XCTAssertEqual(decision.nextActionPlan, "验证页面结果")

        let request = try XCTUnwrap(W3URLProtocol.capturedRequests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://llm.test/v1/chat/completions")
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.header("Authorization"), "Bearer sk-reflect-key")
        XCTAssertEqual(request.header("Content-Type"), "application/json")

        let bodyData = try XCTUnwrap(request.body)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "gpt-reflect")
        XCTAssertEqual(json["stream"] as? Bool, false)
        XCTAssertEqual((json["temperature"] as? NSNumber)?.doubleValue ?? -1, 0.2, accuracy: 0.0001)
        XCTAssertEqual((json["max_tokens"] as? NSNumber)?.intValue, 6144, "对齐 macOS reflect_max_tokens")
        XCTAssertEqual((json["response_format"] as? [String: Any])?["type"] as? String, "json_object")
        XCTAssertEqual(json["reasoning_effort"] as? String, "low", "非 DeepSeek 端点同时带顶层 reasoning_effort")
        let kwargs = try XCTUnwrap(json["chat_template_kwargs"] as? [String: Any])
        XCTAssertEqual(kwargs["enable_thinking"] as? Bool, true, "慢规划应开启低强度思考")
        XCTAssertEqual(kwargs["reasoning_effort"] as? String, "low")
        XCTAssertNil(kwargs["thinking_mode"], "非 DeepSeek 模型不带 thinking_mode")

        let encoded = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(encoded.count, 2)
        XCTAssertEqual(encoded[0]["content"] as? String, "system prompt")
        let multimodal = try XCTUnwrap(encoded[1]["content"] as? [[String: Any]])
        XCTAssertEqual(multimodal.first?["text"] as? String, "请校验")
    }

    func testReflectParsesContinueDecision() async throws {
        let modelContent = "{\"task_completed\": false, \"should_continue\": true, \"next_action_plan\": \"再点击一次\"}"
        let body = try chatResponseBody(content: modelContent)
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 200, headers: ["Content-Type": "application/json"], chunks: [body])
        }
        let decision = try await client.reflect(
            settings: makeSettings(),
            messages: [ChatMessage(role: .user, text: "reflect")]
        )
        XCTAssertFalse(decision.taskCompleted)
        XCTAssertTrue(decision.shouldContinue)
        XCTAssertEqual(decision.nextActionPlan, "再点击一次")
    }

    // MARK: - Slow planner mode & reasoning rescue (macOS alignment)

    func testReflectDeepSeekUsesThinkingModeWithoutTopLevelEffort() async throws {
        let body = try chatResponseBody(content: "{\"task_completed\": false, \"should_continue\": true, \"next_action_plan\": \"下一步\"}")
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 200, headers: ["Content-Type": "application/json"], chunks: [body])
        }
        _ = try await client.reflect(
            settings: makeSettings(model: "deepseek-v3.2"),
            messages: [ChatMessage(role: .user, text: "reflect")]
        )
        let request = try XCTUnwrap(W3URLProtocol.capturedRequests.first)
        let reqBody = try XCTUnwrap(request.body)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: reqBody) as? [String: Any])
        let kwargs = try XCTUnwrap(json["chat_template_kwargs"] as? [String: Any])
        XCTAssertEqual(kwargs["enable_thinking"] as? Bool, true)
        XCTAssertEqual(kwargs["reasoning_effort"] as? String, "low")
        XCTAssertEqual(kwargs["thinking_mode"] as? String, "thinking")
        XCTAssertNil(json["reasoning_effort"], "DeepSeek 通过 thinking_mode 切换，不重复传顶层字段")
    }

    func testReflectOpenAIHostOmitsTemplateKwargs() async throws {
        let body = try chatResponseBody(content: "{\"task_completed\": true, \"should_continue\": false, \"next_action_plan\": \"\"}")
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 200, headers: ["Content-Type": "application/json"], chunks: [body])
        }
        _ = try await client.reflect(
            settings: makeSettings(baseURL: "https://api.openai.com/v1", model: "gpt-4o-mini"),
            messages: [ChatMessage(role: .user, text: "reflect")]
        )
        let request = try XCTUnwrap(W3URLProtocol.capturedRequests.first)
        let reqBody = try XCTUnwrap(request.body)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: reqBody) as? [String: Any])
        XCTAssertNil(json["chat_template_kwargs"])
        XCTAssertNil(json["reasoning_effort"])
        XCTAssertEqual((json["response_format"] as? [String: Any])?["type"] as? String, "json_object")
        XCTAssertEqual((json["max_tokens"] as? NSNumber)?.intValue, 6144)
    }

    func testReflectEmptyContentRescuesFromReasoningWithThinkingDisabled() async throws {
        let longReasoning = String(repeating: "分析步骤 ", count: 30) + "最终结论：任务已完成"
        let first = try JSONSerialization.data(withJSONObject: [
            "choices": [[
                "index": 0,
                "message": ["role": "assistant", "content": "", "reasoning_content": longReasoning],
                "finish_reason": "length"
            ]]
        ])
        let second = try chatResponseBody(content: "{\"task_completed\": true, \"should_continue\": false, \"next_action_plan\": \"\"}")
        var callIndex = 0
        W3URLProtocol.configure { _ in
            let index = callIndex
            callIndex += 1
            return W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "application/json"],
                chunks: [index == 0 ? first : second]
            )
        }
        let decision = try await client.reflect(
            settings: makeSettings(model: "deepseek-v3.2"),
            messages: [ChatMessage(role: .system, text: "sys"), ChatMessage(role: .user, text: "reflect")]
        )
        XCTAssertTrue(decision.taskCompleted)
        XCTAssertEqual(W3URLProtocol.capturedRequests.count, 2, "content 为空时应补发一次关闭思考的 JSON 补救请求")

        let rescueReq = W3URLProtocol.capturedRequests[1]
        let bodyData = try XCTUnwrap(rescueReq.body)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(json["stream"] as? Bool, false)
        XCTAssertEqual((json["max_tokens"] as? NSNumber)?.intValue, 512)
        XCTAssertEqual((json["response_format"] as? [String: Any])?["type"] as? String, "json_object")
        let kwargs = try XCTUnwrap(json["chat_template_kwargs"] as? [String: Any])
        XCTAssertEqual(kwargs["enable_thinking"] as? Bool, false, "补救请求应关闭思考")
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        let lastContent = try XCTUnwrap(messages.last?["content"] as? String)
        XCTAssertTrue(lastContent.contains("[Completed reasoning excerpt]"))
        XCTAssertTrue(lastContent.contains("最终结论：任务已完成"))
        XCTAssertTrue(lastContent.contains("task_completed, should_continue, next_action_plan"))
    }

    // MARK: - Errors

    func testReflectHTTPErrorSurfacesServerMessage() async throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "error": ["message": "invalid key"]
        ])
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 401, headers: ["Content-Type": "application/json"], chunks: [body])
        }
        do {
            _ = try await client.reflect(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "reflect")]
            )
            XCTFail("401 应抛错")
        } catch let error as LlmError {
            XCTAssertEqual(error, .http(status: 401, message: "invalid key"))
            XCTAssertTrue((error.errorDescription ?? "").contains("invalid key"))
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
    }

    func testReflectEmptyChoicesThrowsEmptyResponse() async throws {
        let body = try JSONSerialization.data(withJSONObject: ["choices": [Any]()])
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 200, headers: ["Content-Type": "application/json"], chunks: [body])
        }
        do {
            _ = try await client.reflect(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "reflect")]
            )
            XCTFail("空 choices 应抛 emptyResponse")
        } catch let error as LlmError {
            XCTAssertEqual(error, .emptyResponse)
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
    }

    func testReflectBlankContentThrowsEmptyResponse() async throws {
        let body = try chatResponseBody(content: "   \n ")
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 200, headers: ["Content-Type": "application/json"], chunks: [body])
        }
        do {
            _ = try await client.reflect(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "reflect")]
            )
            XCTFail("空内容应抛 emptyResponse")
        } catch let error as LlmError {
            XCTAssertEqual(error, .emptyResponse)
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
    }

    func testReflectErrorFieldThrowsServerError() async throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "error": ["message": "model overloaded"]
        ])
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 200, headers: ["Content-Type": "application/json"], chunks: [body])
        }
        do {
            _ = try await client.reflect(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "reflect")]
            )
            XCTFail("error 字段应抛 server 错误")
        } catch let error as LlmError {
            XCTAssertEqual(error, .server("model overloaded"))
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
    }

    func testReflectNotConfiguredWhenModelEmpty() async {
        do {
            _ = try await client.reflect(
                settings: makeSettings(model: ""),
                messages: [ChatMessage(role: .user, text: "reflect")]
            )
            XCTFail("未配置应抛 notConfigured")
        } catch let error as LlmError {
            XCTAssertEqual(error, .notConfigured)
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
        XCTAssertTrue(W3URLProtocol.capturedRequests.isEmpty)
    }

    func testReflectNetworkErrorMapsToNetwork() async {
        W3URLProtocol.configure { _ in
            W3StubResponse(error: URLError(.notConnectedToInternet))
        }
        do {
            _ = try await client.reflect(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "reflect")]
            )
            XCTFail("网络错误应抛错")
        } catch let error as LlmError {
            guard case .network = error else {
                XCTFail("应为 LlmError.network，实际：\(error)")
                return
            }
            XCTAssertTrue((error.errorDescription ?? "").hasPrefix("网络错误："))
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
    }

    func testReflectMalformedJSONBodyThrowsDecoding() async {
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "application/json"],
                chunks: [Data("not json at all".utf8)]
            )
        }
        do {
            _ = try await client.reflect(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "reflect")]
            )
            XCTFail("非 JSON 响应应抛 decoding")
        } catch let error as LlmError {
            guard case .decoding = error else {
                XCTFail("应为 LlmError.decoding，实际：\(error)")
                return
            }
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
    }
}
