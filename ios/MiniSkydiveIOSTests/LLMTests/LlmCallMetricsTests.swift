import XCTest
@testable import MiniSkydiveIOS

private final class W2MetricsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [LlmCallMetrics] = []

    func append(_ value: LlmCallMetrics) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    var all: [LlmCallMetrics] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    var last: LlmCallMetrics? { all.last }
}

private final class W2LegacyOnlyLlm: LlmService, @unchecked Sendable {
    let chunks: [String]
    let error: Error?
    let decision: ReflectionDecision

    init(chunks: [String] = ["noop"], error: Error? = nil, decision: ReflectionDecision = ReflectionDecision()) {
        self.chunks = chunks
        self.error = error
        self.decision = decision
    }

    func streamFastAction(settings: LlmSettings, messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            if let error {
                continuation.finish(throwing: error)
                return
            }
            for chunk in chunks { continuation.yield(chunk) }
            continuation.finish()
        }
    }

    func reflect(settings: LlmSettings, messages: [ChatMessage]) async throws -> ReflectionDecision {
        decision
    }

    func cancelActiveCall() {}
}

final class LlmCallMetricsTests: XCTestCase {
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

    private func makeSettings(model: String = "gpt-metrics") -> LlmSettings {
        LlmSettings(baseURL: "https://llm.test/v1", apiKey: "sk-metrics", model: model, maxSteps: 12)
    }

    private func collectEvents(
        _ stream: AsyncThrowingStream<LlmStreamEvent, Error>
    ) async -> (chunks: [String], completed: [LlmCallMetrics], error: Error?) {
        var chunks: [String] = []
        var completed: [LlmCallMetrics] = []
        do {
            for try await event in stream {
                switch event {
                case .chunk(let piece): chunks.append(piece)
                case .completed(let metrics): completed.append(metrics)
                }
            }
            return (chunks, completed, nil)
        } catch {
            return (chunks, completed, error)
        }
    }

    // MARK: - Fast action metrics

    func testStreamMeasuredRecordsTTFTFirstLineUsageAndPayload() async throws {
        let sseChunks = [
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"click 100 200\"}}]}\n\n",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"\\n\"},\"finish_reason\":\"stop\"}]}\n\n",
            "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":321,\"completion_tokens\":45,\"total_tokens\":366}}\n\n",
            "data: [DONE]\n\n"
        ]
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/event-stream; charset=utf-8"],
                chunks: sseChunks.map { Data($0.utf8) },
                chunkDelay: 0.03
            )
        }
        let messages: [ChatMessage] = [
            ChatMessage(role: .system, text: "sys"),
            ChatMessage(role: .user, text: "step", imageJPEGBase64: "QUJD"),
            ChatMessage(role: .assistant, text: "ok")
        ]
        let result = await collectEvents(
            client.streamFastActionMeasured(settings: makeSettings(), messages: messages)
        )
        XCTAssertNil(result.error)
        XCTAssertEqual(result.chunks.joined(), "click 100 200\n")
        XCTAssertEqual(result.completed.count, 1, "成功结束时发出一条 .completed 指标")
        let metrics = try XCTUnwrap(result.completed.first)

        XCTAssertEqual(metrics.mode, .fastAction)
        XCTAssertEqual(metrics.model, "gpt-metrics")
        XCTAssertEqual(metrics.payloadBytes, W3URLProtocol.capturedRequests.first?.body?.count,
                       "payloadBytes 等于实际发出的 HTTP body 字节数")
        XCTAssertGreaterThan(metrics.payloadBytes, 0)
        XCTAssertEqual(metrics.imageCount, 1)
        XCTAssertEqual(metrics.messageCount, 3)
        XCTAssertEqual(metrics.maxTokens, 768)
        XCTAssertEqual(metrics.temperature, 0.1, accuracy: 0.0001)
        XCTAssertEqual(metrics.usagePromptTokens, 321)
        XCTAssertEqual(metrics.usageCompletionTokens, 45)
        XCTAssertEqual(metrics.usageTotalTokens, 366)
        XCTAssertNil(metrics.error)
        XCTAssertEqual(metrics.requestCount, 1)

        let firstToken = try XCTUnwrap(metrics.firstTokenAt, "应记录首 token 时间")
        let firstLine = try XCTUnwrap(metrics.firstLineAt, "应记录首个换行/首行时间")
        let streamEnd = try XCTUnwrap(metrics.streamEndAt, "应记录流结束时间")
        XCTAssertLessThanOrEqual(metrics.requestStartAt, firstToken)
        XCTAssertLessThanOrEqual(firstToken, firstLine)
        XCTAssertLessThanOrEqual(firstLine, streamEnd)
        XCTAssertGreaterThan(firstLine.timeIntervalSince(firstToken), 0.01,
                             "首行在第二个 chunk 才到达，应晚于首 token")
        let totalMs = try XCTUnwrap(metrics.totalMs)
        let ttftMs = try XCTUnwrap(metrics.timeToFirstTokenMs)
        let firstLineMs = try XCTUnwrap(metrics.timeToFirstLineMs)
        XCTAssertGreaterThan(totalMs, ttftMs)
        XCTAssertGreaterThanOrEqual(firstLineMs, ttftMs)
        XCTAssertEqual(client.lastCallMetrics, metrics, "lastCallMetrics 应记录最近一次指标")
    }

    func testStreamMetricsWithoutUsageChunkLeaveUsageNil() async throws {
        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"noop\"}}]}\n\ndata: [DONE]\n\n"
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 200, headers: ["Content-Type": "text/event-stream"], chunks: [Data(sse.utf8)])
        }
        let result = await collectEvents(
            client.streamFastActionMeasured(settings: makeSettings(), messages: [ChatMessage(role: .user, text: "hi")])
        )
        let metrics = try XCTUnwrap(result.completed.first)
        XCTAssertNil(metrics.usagePromptTokens)
        XCTAssertNil(metrics.usageCompletionTokens)
        XCTAssertNil(metrics.usageTotalTokens)
        // 内容中没有换行：首行时间回退为流结束时间
        XCTAssertEqual(metrics.firstLineAt, metrics.streamEndAt)
        XCTAssertEqual(metrics.imageCount, 0)
        XCTAssertEqual(metrics.messageCount, 1)
    }

    func testNonStreamJSONFallbackRecordsMetricsAndUsage() async throws {
        let payload: [String: Any] = [
            "choices": [["index": 0, "message": ["role": "assistant", "content": "done \"完成\""]]],
            "usage": ["prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15]
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 200, headers: ["Content-Type": "application/json"], chunks: [body])
        }
        let result = await collectEvents(
            client.streamFastActionMeasured(settings: makeSettings(), messages: [ChatMessage(role: .user, text: "hi")])
        )
        XCTAssertNil(result.error)
        XCTAssertEqual(result.chunks, ["done \"完成\""])
        let metrics = try XCTUnwrap(result.completed.first)
        XCTAssertNotNil(metrics.firstTokenAt)
        XCTAssertEqual(metrics.firstLineAt, metrics.streamEndAt, "非流式首行=结束")
        XCTAssertEqual(metrics.usageTotalTokens, 15)
        XCTAssertEqual(metrics.usagePromptTokens, 10)
        XCTAssertEqual(metrics.usageCompletionTokens, 5)
        XCTAssertEqual(metrics.payloadBytes, W3URLProtocol.capturedRequests.first?.body?.count)
    }

    func testErrorPathMetricsCarryErrorViaCallbackAndLastCallMetrics() async {
        let body = try! JSONSerialization.data(withJSONObject: ["error": ["message": "server exploded"]])
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 500, headers: ["Content-Type": "application/json"], chunks: [body])
        }
        let box = W2MetricsBox()
        let outcome = await w3Collect(
            client.streamFastAction(settings: makeSettings(), messages: [ChatMessage(role: .user, text: "hi")], onMetrics: { metrics in
                box.append(metrics)
            })
        )
        XCTAssertEqual(outcome.llmError, .http(status: 500, message: "server exploded"))
        XCTAssertEqual(box.all.count, 1, "错误路径 onMetrics 也应回调一次")
        let metrics = box.last
        XCTAssertNotNil(metrics?.error)
        XCTAssertTrue(metrics?.error?.contains("server exploded") ?? false, "实际：\(String(describing: metrics?.error))")
        XCTAssertNotNil(metrics?.streamEndAt)
        XCTAssertEqual(metrics?.mode, .fastAction)
        XCTAssertEqual(metrics?.imageCount, 0)
        XCTAssertEqual(metrics?.messageCount, 1)
        XCTAssertEqual(client.lastCallMetrics?.error, metrics?.error)
    }

    func testValidationFailureRecordsErrorMetricsWithoutRequest() async {
        let box = W2MetricsBox()
        let outcome = await w3Collect(
            client.streamFastAction(
                settings: makeSettings(model: "   "),
                messages: [ChatMessage(role: .user, text: "hi")],
                onMetrics: { box.append($0) }
            )
        )
        XCTAssertEqual(outcome.llmError, .notConfigured)
        XCTAssertTrue(W3URLProtocol.capturedRequests.isEmpty)
        let metrics = box.last
        XCTAssertNotNil(metrics?.error)
        XCTAssertEqual(metrics?.payloadBytes, 0)
        XCTAssertEqual(metrics?.requestCount, 0)
        XCTAssertNotNil(client.lastCallMetrics?.error)
    }

    func testLegacyChunkStreamStillYieldsOnlyChunksAndKeepsErrorSemantics() async throws {
        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"A\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"B\"}}]}\n\ndata: [DONE]\n\n"
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 200, headers: ["Content-Type": "text/event-stream"], chunks: [Data(sse.utf8)])
        }
        let outcome = await w3Collect(
            client.streamFastAction(settings: makeSettings(), messages: [ChatMessage(role: .user, text: "hi")])
        )
        XCTAssertNil(outcome.llmError)
        XCTAssertEqual(outcome.chunks, ["A", "B"])
        XCTAssertNotNil(client.lastCallMetrics, "旧接口调用也会更新 lastCallMetrics")
    }

    // MARK: - Reflect metrics

    func testReflectMeasuredReportsPayloadTimingUsageAndConfig() async throws {
        let payload: [String: Any] = [
            "choices": [[
                "index": 0,
                "message": ["role": "assistant", "content": "{\"task_completed\": true, \"should_continue\": false, \"next_action_plan\": \"\"}"],
                "finish_reason": "stop"
            ]],
            "usage": ["prompt_tokens": 50, "completion_tokens": 10, "total_tokens": 60]
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 200, headers: ["Content-Type": "application/json"], chunks: [body])
        }
        let messages: [ChatMessage] = [
            ChatMessage(role: .system, text: "sys"),
            ChatMessage(role: .user, text: "reflect", imageJPEGBase64: "QUJD")
        ]
        let (decision, metrics) = try await client.reflectMeasured(settings: makeSettings(), messages: messages)
        XCTAssertTrue(decision.taskCompleted)
        XCTAssertEqual(metrics.mode, .slowReflect)
        XCTAssertEqual(metrics.model, "gpt-metrics")
        XCTAssertEqual(metrics.payloadBytes, W3URLProtocol.capturedRequests.first?.body?.count)
        XCTAssertEqual(metrics.imageCount, 1)
        XCTAssertEqual(metrics.messageCount, 2)
        XCTAssertEqual(metrics.maxTokens, 6144)
        XCTAssertEqual(metrics.temperature, 0.2, accuracy: 0.0001)
        XCTAssertEqual(metrics.usagePromptTokens, 50)
        XCTAssertEqual(metrics.usageCompletionTokens, 10)
        XCTAssertEqual(metrics.usageTotalTokens, 60)
        XCTAssertEqual(metrics.requestCount, 1)
        XCTAssertNil(metrics.rescueUsed)
        XCTAssertNil(metrics.error)
        XCTAssertNotNil(metrics.firstTokenAt)
        XCTAssertEqual(metrics.firstLineAt, metrics.streamEndAt)
        XCTAssertGreaterThanOrEqual(metrics.totalMs ?? -1, 0)
        XCTAssertEqual(client.lastCallMetrics, metrics)
    }

    func testReflectMeasuredRescueAggregatesUsageAndRequestCount() async throws {
        let first = try JSONSerialization.data(withJSONObject: [
            "choices": [[
                "index": 0,
                "message": ["role": "assistant", "content": "", "reasoning_content": "思考内容"],
                "finish_reason": "length"
            ]],
            "usage": ["prompt_tokens": 100, "completion_tokens": 200, "total_tokens": 300]
        ])
        let second = try JSONSerialization.data(withJSONObject: [
            "choices": [[
                "index": 0,
                "message": ["role": "assistant", "content": "{\"task_completed\": false, \"should_continue\": true, \"next_action_plan\": \"继续\"}"],
                "finish_reason": "stop"
            ]],
            "usage": ["prompt_tokens": 30, "completion_tokens": 20, "total_tokens": 50]
        ])
        var callIndex = 0
        W3URLProtocol.configure { _ in
            let index = callIndex
            callIndex += 1
            return W3StubResponse(statusCode: 200, headers: ["Content-Type": "application/json"], chunks: [index == 0 ? first : second])
        }
        let (decision, metrics) = try await client.reflectMeasured(
            settings: makeSettings(model: "deepseek-v3.2"),
            messages: [ChatMessage(role: .user, text: "reflect")]
        )
        XCTAssertFalse(decision.taskCompleted)
        XCTAssertTrue(decision.shouldContinue)
        XCTAssertEqual(W3URLProtocol.capturedRequests.count, 2)
        XCTAssertEqual(metrics.rescueUsed, true)
        XCTAssertEqual(metrics.requestCount, 2)
        XCTAssertEqual(metrics.payloadBytes, W3URLProtocol.capturedRequests.first?.body?.count)
        XCTAssertEqual(metrics.usagePromptTokens, 130)
        XCTAssertEqual(metrics.usageCompletionTokens, 220)
        XCTAssertEqual(metrics.usageTotalTokens, 350)
    }

    func testReflectMeasuredErrorPopulatesLastCallMetricsError() async {
        let body = try! JSONSerialization.data(withJSONObject: ["error": ["message": "invalid key"]])
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 401, headers: ["Content-Type": "application/json"], chunks: [body])
        }
        do {
            _ = try await client.reflectMeasured(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "reflect")]
            )
            XCTFail("应抛出 HTTP 错误")
        } catch let error as LlmError {
            XCTAssertEqual(error, .http(status: 401, message: "invalid key"))
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
        let metrics = client.lastCallMetrics
        XCTAssertEqual(metrics?.mode, .slowReflect)
        XCTAssertNotNil(metrics?.error)
        XCTAssertTrue(metrics?.error?.contains("invalid key") ?? false)
        XCTAssertNotNil(metrics?.streamEndAt)
        XCTAssertEqual(metrics?.payloadBytes, W3URLProtocol.capturedRequests.first?.body?.count)
    }

    // MARK: - SSE usage parsing / default extension methods

    func testParseSSELineDetailedExtractsUsageWithoutChangingParseSSELine() throws {
        let usageLine = "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":7,\"completion_tokens\":3,\"total_tokens\":10}}"
        XCTAssertEqual(try OpenAICompatibleClient.parseSSELine(usageLine), .ignored,
                       "原有 parseSSELine 对 choices 为空的 usage chunk 仍返回 .ignored")
        let detailed = try OpenAICompatibleClient.parseSSELineDetailed(usageLine)
        XCTAssertEqual(detailed.result, .ignored)
        XCTAssertEqual(detailed.usage, LlmUsage(promptTokens: 7, completionTokens: 3, totalTokens: 10))

        let pieceLine = "data: {\"choices\":[{\"delta\":{\"content\":\"click\"}}]}"
        XCTAssertEqual(try OpenAICompatibleClient.parseSSELine(pieceLine), .piece("click"))
        XCTAssertNil(try OpenAICompatibleClient.parseSSELineDetailed(pieceLine).usage)
        XCTAssertEqual(try OpenAICompatibleClient.parseSSELine("data: [DONE]"), .done)
    }

    func testDefaultProtocolMeasuredMethodsWorkForLegacyMock() async throws {
        let legacy = W2LegacyOnlyLlm(chunks: ["noop"], decision: ReflectionDecision(taskCompleted: true))
        let result = await collectEvents(
            legacy.streamFastActionMeasured(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "hi", imageJPEGBase64: "QUJD")]
            )
        )
        XCTAssertNil(result.error)
        XCTAssertEqual(result.chunks, ["noop"])
        let completed = try XCTUnwrap(result.completed.first)
        XCTAssertEqual(completed.mode, .fastAction)
        XCTAssertEqual(completed.model, "gpt-metrics")
        XCTAssertEqual(completed.messageCount, 1)
        XCTAssertEqual(completed.imageCount, 1)
        XCTAssertEqual(completed.payloadBytes, 0, "默认包装无法得知真实请求体字节数")
        XCTAssertNil(legacy.lastCallMetrics)

        let (decision, metrics) = try await legacy.reflectMeasured(
            settings: makeSettings(),
            messages: [ChatMessage(role: .user, text: "reflect")]
        )
        XCTAssertTrue(decision.taskCompleted)
        XCTAssertEqual(metrics.mode, .slowReflect)
        XCTAssertEqual(metrics.imageCount, 0)

        // 默认 onMetrics 重载的成功与失败路径
        let successBox = W2MetricsBox()
        let success = await w3Collect(
            legacy.streamFastAction(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "hi")],
                onMetrics: { successBox.append($0) }
            )
        )
        XCTAssertNil(success.llmError)
        XCTAssertEqual(success.chunks, ["noop"])
        XCTAssertEqual(successBox.all.count, 1)
        XCTAssertNil(successBox.last?.error)

        let failing = W2LegacyOnlyLlm(error: LlmError.network("offline"))
        let failureBox = W2MetricsBox()
        let failure = await w3Collect(
            failing.streamFastAction(
                settings: makeSettings(),
                messages: [ChatMessage(role: .user, text: "hi")],
                onMetrics: { failureBox.append($0) }
            )
        )
        XCTAssertEqual(failure.llmError, .network("offline"))
        XCTAssertEqual(failureBox.all.count, 1)
        XCTAssertNotNil(failureBox.last?.error)
    }
}
