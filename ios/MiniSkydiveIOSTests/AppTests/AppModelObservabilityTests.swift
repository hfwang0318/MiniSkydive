import XCTest
@testable import MiniSkydiveIOS

/// 可注入精确指标与失败的测试用 LLM（走 W2 的 measured API）。
final class ScriptedMeasuredLlm: LlmService, @unchecked Sendable {
    struct FastCall {
        let messages: [ChatMessage]
        let response: String
        let error: Error?
        let metrics: LlmCallMetrics?
    }

    private let lock = NSLock()
    private let fastResponses: [String]
    private let fastErrors: [Error?]
    private let reflectDecisions: [ReflectionDecision]
    private let fastMetricsFactory: ((Date, [ChatMessage], String?) -> LlmCallMetrics)?
    private let reflectMetricsFactory: ((Date, [ChatMessage]) -> LlmCallMetrics)?
    private var _fastCallCount = 0
    private var _reflectCallCount = 0
    private var _lastCallMetrics: LlmCallMetrics?
    private var _fastCalls: [FastCall] = []

    init(fastResponses: [String],
         fastErrors: [Error?] = [],
         reflectDecisions: [ReflectionDecision] = [],
         fastMetricsFactory: ((Date, [ChatMessage], String?) -> LlmCallMetrics)? = nil,
         reflectMetricsFactory: ((Date, [ChatMessage]) -> LlmCallMetrics)? = nil) {
        self.fastResponses = fastResponses
        self.fastErrors = fastErrors
        self.reflectDecisions = reflectDecisions
        self.fastMetricsFactory = fastMetricsFactory
        self.reflectMetricsFactory = reflectMetricsFactory
    }

    var lastCallMetrics: LlmCallMetrics? {
        lock.lock(); defer { lock.unlock() }; return _lastCallMetrics
    }

    var fastCallCount: Int {
        lock.lock(); defer { lock.unlock() }; return _fastCallCount
    }

    var reflectCallCount: Int {
        lock.lock(); defer { lock.unlock() }; return _reflectCallCount
    }

    var fastCalls: [FastCall] {
        lock.lock(); defer { lock.unlock() }; return _fastCalls
    }

    func streamFastAction(settings: LlmSettings, messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        let legacy = streamFastActionMeasured(settings: settings, messages: messages)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await event in legacy {
                        if case .chunk(let chunk) = event { continuation.yield(chunk) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func streamFastActionMeasured(settings: LlmSettings, messages: [ChatMessage]) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        lock.lock()
        let index = _fastCallCount
        _fastCallCount += 1
        let response = index < fastResponses.count ? fastResponses[index] : (fastResponses.last ?? "")
        let error = index < fastErrors.count ? fastErrors[index] : nil
        lock.unlock()

        let startedAt = Date()
        let metrics: LlmCallMetrics
        if let factory = fastMetricsFactory {
            var built = factory(startedAt, messages, error?.localizedDescription)
            if built.imageCount == 0 { built.imageCount = messages.filter { $0.imageJPEGBase64 != nil }.count }
            metrics = built
        } else {
            var built = llmDefaultMetrics(
                mode: .fastAction,
                settings: settings,
                messages: messages,
                maxTokens: LlmRequestDefaults.fastActionMaxTokens,
                temperature: LlmRequestDefaults.fastTemperature,
                requestStartAt: startedAt,
                endAt: startedAt.addingTimeInterval(0.02)
            )
            built.firstTokenAt = startedAt.addingTimeInterval(0.008)
            built.firstLineAt = startedAt.addingTimeInterval(0.012)
            built.payloadBytes = 4321
            built.usagePromptTokens = 120
            built.usageCompletionTokens = 24
            built.usageTotalTokens = 144
            built.error = error?.localizedDescription
            metrics = built
        }
        lock.lock()
        _lastCallMetrics = metrics
        _fastCalls.append(FastCall(messages: messages, response: response, error: error, metrics: metrics))
        lock.unlock()

        return AsyncThrowingStream { continuation in
            if let error {
                continuation.finish(throwing: error)
                return
            }
            for line in response.split(separator: "\n", omittingEmptySubsequences: true) {
                continuation.yield(.chunk(String(line) + "\n"))
            }
            continuation.yield(.completed(metrics))
            continuation.finish()
        }
    }

    func reflect(settings: LlmSettings, messages: [ChatMessage]) async throws -> ReflectionDecision {
        let measured = try await reflectMeasured(settings: settings, messages: messages)
        return measured.0
    }

    func reflectMeasured(settings: LlmSettings, messages: [ChatMessage]) async throws -> (ReflectionDecision, LlmCallMetrics) {
        lock.lock()
        let index = _reflectCallCount
        _reflectCallCount += 1
        let decision = index < reflectDecisions.count ? reflectDecisions[index] : ReflectionDecision()
        lock.unlock()
        let startedAt = Date()
        let metrics: LlmCallMetrics
        if let factory = reflectMetricsFactory {
            metrics = factory(startedAt, messages)
        } else {
            var built = llmDefaultMetrics(
                mode: .slowReflect,
                settings: settings,
                messages: messages,
                maxTokens: LlmRequestDefaults.slowReflectMaxTokens,
                temperature: LlmRequestDefaults.slowTemperature,
                requestStartAt: startedAt,
                endAt: startedAt.addingTimeInterval(0.05)
            )
            built.firstTokenAt = startedAt.addingTimeInterval(0.03)
            built.firstLineAt = startedAt.addingTimeInterval(0.045)
            built.payloadBytes = 2222
            built.usagePromptTokens = 80
            built.usageCompletionTokens = 16
            built.usageTotalTokens = 96
            metrics = built
        }
        lock.lock()
        _lastCallMetrics = metrics
        lock.unlock()
        return (decision, metrics)
    }

    func cancelActiveCall() {}
}

/// B 项：SkydiveBrain 接入 W2 指标 API → BrainEvent → AppModel 写入历史 turns / auditEvents / configSnapshot。
@MainActor
final class AppModelObservabilityTests: XCTestCase {

    private func settings(maxSteps: Int = 12) -> AppSettings {
        var s = appTestSettings(keepAliveEnabled: false)
        s.llm.maxSteps = maxSteps
        return s
    }

    private func runMetricTask(_ harness: AppTestHarness) async -> TaskHistoryRecord? {
        let model = harness.model
        model.taskInput = "点一下然后检查"
        model.startTask()
        let finished = await waitUntil(timeout: 6) {
            model.phase == .completed(summary: "验证完成") && !model.isRunning
        }
        XCTAssertTrue(finished, "任务应完成，实际阶段：\(model.phase)，错误：\(model.statusMessage ?? "nil")")
        return model.taskHistory.first
    }

    func testAppModelRecordsLlmActionReflectionMetricsAndAuditEvents() async {
        let llm = ScriptedMeasuredLlm(
            fastResponses: ["click 200 400\ndone \"验证完成\"\n"],
            reflectDecisions: [ReflectionDecision(taskCompleted: true, shouldContinue: false, nextActionPlan: "无需继续")]
        )
        let screenshot = FakeScreenshotSource()
        // 让截图源带 rpcCompletedAt，覆盖 RPC/解码耗时拆分。
        let harnessWithShot = AppTestHarness(
            settings: settings(),
            screenshotSource: screenshot,
            customLlm: llm
        )
        let executor = harnessWithShot.executor
        executor.settle = ActionSettleFeedback(stable: true, screenChanged: true, waitedMs: 87, samples: 3)
        executor.pageCheck = ActionPageCheckFeedback(samePage: false, changedPct: 12.5)
        harnessWithShot.screenshotSource.rpcLatency = 0.011
        harnessWithShot.screenshotSource.decodeLatency = 0.004

        guard let record = await runMetricTask(harnessWithShot) else { return XCTFail("应有历史记录") }

        // 1) 配置快照：记录模型/参数，不含 API key
        let snapshot = record.configSnapshot
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.model, "test-model")
        XCTAssertEqual(snapshot?.maxSteps, 12)
        XCTAssertEqual(snapshot?.fastMaxTokens, LlmRequestDefaults.fastActionMaxTokens)
        XCTAssertEqual(snapshot?.slowReflectMaxTokens, LlmRequestDefaults.slowReflectMaxTokens)
        XCTAssertNotNil(snapshot?.systemPromptHash)
        let encoded = try? JSONEncoder().encode(record)
        let json = encoded.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        XCTAssertFalse(json.contains("test-key"), "历史 JSON 不得包含 API key")
        XCTAssertFalse(json.contains("apiKey"), "历史 JSON 不应持久化 apiKey 字段")

        // 2) turns：模型 + 动作 + 慢校验阶段
        let turns = record.turns ?? []
        let fastTurn = turns.first { $0.callMode == LlmCallMode.fastAction.rawValue }
        XCTAssertNotNil(fastTurn, "应记录快模型轮次，实际 turns=\(turns.map { $0.callMode ?? "nil" })")
        XCTAssertEqual(fastTurn?.model, "test-model")
        XCTAssertEqual(fastTurn?.step, 0)
        XCTAssertEqual(fastTurn?.payloadBytes, 4321)
        XCTAssertEqual(fastTurn?.imageCount, 1)
        XCTAssertEqual(fastTurn?.usageTotalTokens, 144)
        XCTAssertNotNil(fastTurn?.firstTokenAt)
        XCTAssertNotNil(fastTurn?.firstLineAt)
        XCTAssertGreaterThan(fastTurn?.screenshotRpcMs ?? 0, 0, "应记录截图 RPC 耗时")
        XCTAssertGreaterThan(fastTurn?.screenshotDecodeMs ?? 0, 0, "应记录截图解码耗时")
        // 动作指标合并到同一轮
        XCTAssertEqual(fastTurn?.actionRaw, "click 200 400")
        XCTAssertEqual(fastTurn?.settleMs, 87)
        XCTAssertEqual(fastTurn?.settleChanged, true)
        XCTAssertEqual(fastTurn?.settleStable, true)
        XCTAssertEqual(fastTurn?.samePage, false)
        XCTAssertGreaterThan(fastTurn?.actionRpcMs ?? 0, 0)
        XCTAssertNotNil(fastTurn?.actionRpcStartAt)
        XCTAssertNotNil(fastTurn?.actionRpcEndAt)

        let reflectTurn = turns.first { $0.callMode == LlmCallMode.slowReflect.rawValue }
        XCTAssertNotNil(reflectTurn, "应记录慢校验轮次")
        XCTAssertEqual(reflectTurn?.model, "test-model")
        XCTAssertEqual(reflectTurn?.payloadBytes, 2222)
        XCTAssertEqual(reflectTurn?.reflectDecision, "task_completed")
        XCTAssertEqual(reflectTurn?.reflectNextActionPlan, "无需继续")
        XCTAssertNotNil(reflectTurn?.reflectTrigger)
        XCTAssertGreaterThan(reflectTurn?.reflectMs ?? 0, 0)
        XCTAssertGreaterThan(reflectTurn?.screenshotRpcMs ?? 0, 0)
        XCTAssertGreaterThan(reflectTurn?.screenshotDecodeMs ?? 0, 0)
        XCTAssertNotNil(reflectTurn?.verifyScreenshotRef, "反思轮应关联校验帧引用")
        XCTAssertNotNil(reflectTurn?.usageTotalTokens)

        // 3) auditEvents：model.call / reflect.decision / task.start / task.stop
        let events = record.auditEvents ?? []
        let modelEvents = events.filter { $0.type == TaskAuditEventType.modelCall }
        XCTAssertFalse(modelEvents.isEmpty, "应记录 model.call 审计")
        XCTAssertTrue(modelEvents.contains { $0.payload?["ttftMs"]?.doubleValue != nil })
        XCTAssertTrue(modelEvents.contains { $0.payload?["payloadBytes"]?.intValue == 4321 })
        XCTAssertTrue(modelEvents.contains { $0.payload?["imageCount"]?.intValue == 1 })
        let reflectEvents = events.filter { $0.type == TaskAuditEventType.reflect }
        XCTAssertEqual(reflectEvents.count, 1)
        XCTAssertEqual(reflectEvents.first?.payload?["decision"]?.stringValue, "task_completed")
        XCTAssertEqual(reflectEvents.first?.payload?["nextActionPlan"]?.stringValue, "无需继续")
        XCTAssertNotNil(reflectEvents.first?.payload?["trigger"]?.stringValue)
        XCTAssertNotNil(reflectEvents.first?.payload?["verifyScreenshotRef"]?.stringValue)
        XCTAssertTrue(events.contains { $0.type == TaskAuditEventType.taskStart })
        XCTAssertTrue(events.contains { $0.type == TaskAuditEventType.taskStop })
    }

    func testFakeLlmWithoutMeasuredMetricsStillRecordsTurnsAndDoesNotCrash() async {
        let llm = FakeLlm(fastResponses: ["click 200 400\n", "done \"完成\"\n"])
        let harness = AppTestHarness(settings: settings(), llm: llm)
        harness.executor.settle = ActionSettleFeedback(stable: true, screenChanged: true, waitedMs: 50)
        let model = harness.model

        model.taskInput = "点一下"
        model.startTask()
        let finished = await waitUntil(timeout: 5) {
            model.phase == .completed(summary: "完成") && !model.isRunning
        }
        XCTAssertTrue(finished, "实际阶段：\(model.phase)")

        guard let record = model.taskHistory.first else { return XCTFail("应有历史记录") }
        let turns = record.turns ?? []
        XCTAssertFalse(turns.isEmpty, "即使假 LLM 只实现旧接口，也应有基础轮次指标")
        XCTAssertGreaterThanOrEqual(turns.filter { $0.callMode == LlmCallMode.fastAction.rawValue }.count, 2)
        XCTAssertTrue(turns.contains { $0.actionRaw == "click 200 400" && $0.settleMs == 50 })
        let events = record.auditEvents ?? []
        XCTAssertGreaterThanOrEqual(events.filter { $0.type == TaskAuditEventType.modelCall }.count, 2)
        XCTAssertNotNil(record.configSnapshot?.model)
    }

    func testLlmErrorMetricsRecordedInTurnsAndAudit() async {
        let error = ScriptedMeasuredLlm.SampleError(message: "模拟模型请求失败")
        let llm = ScriptedMeasuredLlm(
            fastResponses: [""],
            fastErrors: [error],
            fastMetricsFactory: { startedAt, messages, errorText in
                var m = LlmCallMetrics(
                    mode: .fastAction,
                    model: "test-model",
                    requestStartAt: startedAt,
                    streamEndAt: startedAt.addingTimeInterval(0.03),
                    payloadBytes: 999,
                    imageCount: messages.filter { $0.imageJPEGBase64 != nil }.count,
                    messageCount: messages.count,
                    maxTokens: LlmRequestDefaults.fastActionMaxTokens,
                    temperature: LlmRequestDefaults.fastTemperature,
                    error: errorText
                )
                m.firstTokenAt = nil
                return m
            }
        )
        let harness = AppTestHarness(settings: settings(), customLlm: llm)
        let model = harness.model
        model.taskInput = "打开点什么"
        model.startTask()
        let failed = await waitUntil(timeout: 4) {
            if case .failed = model.phase { return !model.isRunning }
            return false
        }
        XCTAssertTrue(failed, "模型失败应进入 failed，实际阶段：\(model.phase)")

        guard let record = model.taskHistory.first else { return XCTFail("应有历史记录") }
        let errorTurn = (record.turns ?? []).first { $0.callMode == LlmCallMode.fastAction.rawValue }
        XCTAssertNotNil(errorTurn)
        XCTAssertNotNil(errorTurn?.error, "失败轮次应带错误指标")
        XCTAssertEqual(errorTurn?.payloadBytes, 999)
        let events = record.auditEvents ?? []
        XCTAssertTrue(events.contains {
            $0.type == TaskAuditEventType.modelCall && $0.payload?["error"]?.stringValue != nil
        }, "失败轮次应记录带 error 的 model.call 审计")
        XCTAssertEqual(record.outcome, .failed(message: record.finalMessage))
    }
}

private extension ScriptedMeasuredLlm {
    struct SampleError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}
