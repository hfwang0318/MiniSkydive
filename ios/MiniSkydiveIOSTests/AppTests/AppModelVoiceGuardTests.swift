import XCTest
@testable import MiniSkydiveIOS

struct VoiceTestError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 第一次快模型调用延迟返回（模拟 partial 试探在途），第二次立即返回 done。
final class DelayedSpeculationLlm: LlmService, @unchecked Sendable {
    private let lock = NSLock()
    private var _fastCallCount = 0
    private var _fastMessages: [[ChatMessage]] = []

    var fastCallCount: Int {
        lock.lock(); defer { lock.unlock() }; return _fastCallCount
    }

    var fastMessages: [[ChatMessage]] {
        lock.lock(); defer { lock.unlock() }; return _fastMessages
    }

    func streamFastAction(settings: LlmSettings, messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        let measured = streamFastActionMeasured(settings: settings, messages: messages)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await event in measured {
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
        _fastMessages.append(messages)
        lock.unlock()

        if index == 0 {
            return AsyncThrowingStream { continuation in
                let task = Task {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if Task.isCancelled {
                        continuation.finish(throwing: CancellationError())
                    } else {
                        continuation.yield(.chunk("say \"迟到的试探\"\n"))
                        continuation.finish()
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
        let startedAt = Date()
        var metrics = llmDefaultMetrics(
            mode: .fastAction,
            settings: settings,
            messages: messages,
            maxTokens: LlmRequestDefaults.fastActionMaxTokens,
            temperature: LlmRequestDefaults.fastTemperature,
            requestStartAt: startedAt,
            endAt: startedAt.addingTimeInterval(0.01)
        )
        metrics.firstTokenAt = startedAt
        metrics.firstLineAt = startedAt
        return AsyncThrowingStream { continuation in
            continuation.yield(.chunk("done \"好了\"\n"))
            continuation.yield(.completed(metrics))
            continuation.finish()
        }
    }

    func reflect(settings: LlmSettings, messages: [ChatMessage]) async throws -> ReflectionDecision {
        ReflectionDecision(taskCompleted: true, shouldContinue: false, nextActionPlan: "")
    }

    func cancelActiveCall() {}
}

/// D 项：ASR 审计事件、partial 试探观测、低置信度支付词/裸确认复述确认与 W1 支付闸门协同。
@MainActor
final class AppModelVoiceGuardTests: XCTestCase {

    private func liveSettings(autoStart: Bool = true, earlyAction: Bool = false) -> AppSettings {
        var settings = appTestSettings(keepAliveEnabled: false)
        settings.asr = ASRSettings(
            provider: .system,
            enabled: true,
            language: "zh",
            autoStartTask: autoStart,
            earlyActionOnPartial: earlyAction
        )
        return settings
    }

    private func startListening(_ harness: AppTestHarness) async -> Bool {
        harness.model.ensureAutoLiveListening()
        return await waitUntil(timeout: 3) {
            harness.model.isLiveListening && harness.model.isRecordingVoice
        }
    }

    private func makeDiag(kind: SpeechDiagnosticEvent.Kind,
                          isFinal: Bool,
                          text: String,
                          confidence: Double?,
                          utteranceMs: Double? = nil,
                          gapMs: Double? = nil,
                          trigger: String? = nil) -> SpeechDiagnosticEvent {
        SpeechDiagnosticEvent(
            kind: kind,
            timestamp: Date(),
            isFinal: isFinal,
            textSummary: SpeechDiagnosticTracker.summarize(text, privacy: .default),
            textCharacterCount: text.count,
            utteranceMs: utteranceMs,
            sincePreviousEventMs: gapMs,
            confidence: confidence.map { SpeechConfidence(min: $0, average: $0, segmentCount: 1) },
            source: "system-on-device",
            requiresOnDeviceRecognition: true,
            silenceTimeoutMs: 1500,
            finalizeGraceMs: 900,
            trigger: trigger,
            generation: 1
        )
    }

    // MARK: - ASR partial/final 审计事件（脱敏摘要、置信度、耗时、来源）

    func testASRPartialAndFinalAuditEventsContainSummarizedMetadataOnly() async {
        let longText = "帮我打开非常非常长的语音测试文本内容超过二十四个字符用于验证脱敏"
        var settings = liveSettings(autoStart: true, earlyAction: false)
        settings.asr.earlyActionOnPartial = false
        let harness = AppTestHarness(settings: settings, llm: FakeLlm(fastResponses: ["say \"好的\"\n"]))
        let model = harness.model
        let live = harness.liveSpeech
        let listening = await startListening(harness)
        XCTAssertTrue(listening)

        live.lastPartialConfidence = 0.82
        live.lastDiagnosticEvent = makeDiag(
            kind: .partial,
            isFinal: false,
            text: longText,
            confidence: 0.82,
            utteranceMs: 210,
            gapMs: 65
        )
        live.emit(.partial(longText))
        live.lastFinalConfidence = 0.93
        live.lastDiagnosticEvent = makeDiag(
            kind: .final,
            isFinal: true,
            text: "帮我看看屏幕",
            confidence: 0.93,
            utteranceMs: 420,
            gapMs: 80,
            trigger: "systemFinal"
        )
        live.emit(.final("帮我看看屏幕"))
        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "好的") && !model.isRunning
        }
        XCTAssertTrue(done, "实际阶段：\(model.phase)，错误：\(model.statusMessage ?? "nil")")

        let events = model.taskHistory.first?.auditEvents ?? []
        let partial = events.first { $0.type == TaskAuditEventType.asrPartial }
        let final = events.first { $0.type == TaskAuditEventType.asrFinal }
        XCTAssertNotNil(partial)
        XCTAssertNotNil(final)
        XCTAssertEqual(partial?.payload?["isFinal"]?.boolValue, false)
        XCTAssertEqual(partial?.payload?["textChars"]?.intValue, longText.count)
        XCTAssertEqual(partial?.payload?["confidence"]?.doubleValue ?? 0, 0.82, accuracy: 0.0001)
        XCTAssertEqual(partial?.payload?["source"]?.stringValue, "system-on-device")
        XCTAssertEqual(partial?.payload?["onDevice"]?.boolValue, true)
        XCTAssertEqual(partial?.payload?["utteranceMs"]?.doubleValue, 210)
        XCTAssertEqual(partial?.payload?["gapMs"]?.doubleValue, 65)
        let partialSummary = partial?.payload?["textSummary"]?.stringValue ?? ""
        XCTAssertTrue(partialSummary.hasSuffix("…"), "长文本应截断为脱敏摘要，实际：\(partialSummary)")
        XCTAssertNotEqual(partialSummary, longText)
        XCTAssertFalse(partialSummary.contains("二十四个字符用于验证脱敏"), "摘要只保留前 24 字")

        XCTAssertEqual(final?.payload?["isFinal"]?.boolValue, true)
        XCTAssertEqual(final?.payload?["confidence"]?.doubleValue ?? 0, 0.93, accuracy: 0.0001)
        XCTAssertEqual(final?.payload?["utteranceMs"]?.doubleValue, 420)
        XCTAssertEqual(final?.payload?["gapMs"]?.doubleValue, 80)
        XCTAssertEqual(final?.payload?["trigger"]?.stringValue, "systemFinal")
        XCTAssertEqual(final?.payload?["source"]?.stringValue, "system-on-device")
        XCTAssertEqual(final?.payload?["textSummary"]?.stringValue, "帮我看看屏幕")
    }

    // MARK: - partial 快模型试探观测

    func testPartialSpeculationAuditRecordsAttemptOutcomeNoopAndNoMemoryCommit() async {
        let llm = FakeLlm(fastResponses: ["noop\n", "done \"好了\"\n"])
        let harness = AppTestHarness(
            settings: liveSettings(autoStart: true, earlyAction: true),
            llm: llm,
            instantCommandsEnabled: true
        )
        let model = harness.model
        let live = harness.liveSpeech
        let listening = await startListening(harness)
        XCTAssertTrue(listening)

        let partial = "帮我看看这个页面现在是什么情况"
        live.lastPartialConfidence = 0.9
        live.emit(.partial(partial))
        let called = await waitUntil(timeout: 4) { llm.fastCallCount == 1 }
        XCTAssertTrue(called, "partial 应触发一次快模型安全试探")
        try? await Task.sleep(nanoseconds: 150_000_000)
        let noopBefore = model.taskHistory.first?.auditEvents ?? []
        XCTAssertTrue(noopBefore.isEmpty, "任务开始前的审计先缓冲")

        live.lastFinalConfidence = 0.95
        live.emit(.final(partial))
        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "好了") && !model.isRunning
        }
        XCTAssertTrue(done, "实际阶段：\(model.phase)，错误：\(model.statusMessage ?? "nil")")
        XCTAssertEqual(llm.fastCallCount, 2, "部分试探 1 次 + 完整任务 1 次")

        let events = model.taskHistory.first?.auditEvents ?? []
        let attempt = events.first { $0.type == TaskAuditEventType.speculativePartial && $0.name == "attempt" }
        XCTAssertNotNil(attempt)
        XCTAssertEqual(attempt?.payload?["attempt"]?.intValue, 1)
        XCTAssertEqual(attempt?.payload?["candidateChars"]?.intValue, partial.count)
        XCTAssertNotNil(attempt?.payload?["candidateSummary"]?.stringValue)
        XCTAssertEqual(attempt?.payload?["rawPartialChars"]?.intValue, partial.count)
        let outcome = events.first { $0.type == TaskAuditEventType.speculativePartial && $0.name == "outcome" }
        XCTAssertNotNil(outcome)
        XCTAssertEqual(outcome?.payload?["decision"]?.stringValue, "none")
        XCTAssertEqual(outcome?.payload?["acted"]?.boolValue, false)
        XCTAssertEqual(outcome?.payload?["committed"]?.boolValue, false)
        XCTAssertEqual(outcome?.payload?["cancelledByFinal"]?.boolValue, false)
        XCTAssertNotNil(outcome?.payload?["durationMs"]?.doubleValue)
        XCTAssertEqual(outcome?.payload?["screenshotSequence"]?.intValue, 1)
        XCTAssertEqual(outcome?.payload?["rawSummary"]?.stringValue, "noop")
        XCTAssertEqual(outcome?.payload?["model"]?.stringValue, "test-model")
        XCTAssertEqual(outcome?.payload?["imageCount"]?.intValue, 1)
        XCTAssertNotNil(outcome?.payload?["ttftMs"]?.doubleValue)
        XCTAssertNil(outcome?.payload?["error"])

        // noop 不提交记忆：最终句的完整任务上下文中没有 partial 试探回合
        XCTAssertEqual(llm.fastMessages.count, 2)
        XCTAssertFalse(llm.fastMessages[1].contains { $0.text.contains("Trigger: partial_speech") },
                       "noop 不应写入记忆")
        XCTAssertFalse(model.steps.contains { $0.kind == .action })
    }

    func testPartialSpeculationAuditRecordsFailureWithoutCommit() async {
        let llm = ScriptedMeasuredLlm(
            fastResponses: ["", "done \"好了\"\n"],
            fastErrors: [VoiceTestError(message: "模拟 partial 快模型失败"), nil]
        )
        let harness = AppTestHarness(
            settings: liveSettings(autoStart: true, earlyAction: true),
            instantCommandsEnabled: true,
            customLlm: llm
        )
        let model = harness.model
        let live = harness.liveSpeech
        let listening = await startListening(harness)
        XCTAssertTrue(listening)

        let partial = "帮我看看这个页面现在是什么情况"
        live.lastPartialConfidence = 0.9
        live.emit(.partial(partial))
        let called = await waitUntil(timeout: 4) { llm.fastCallCount == 1 }
        XCTAssertTrue(called)
        try? await Task.sleep(nanoseconds: 150_000_000)

        live.lastFinalConfidence = 0.95
        live.emit(.final(partial))
        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "好了") && !model.isRunning
        }
        XCTAssertTrue(done, "实际阶段：\(model.phase)，错误：\(model.statusMessage ?? "nil")")

        let events = model.taskHistory.first?.auditEvents ?? []
        let outcome = events.first { $0.type == TaskAuditEventType.speculativePartial && $0.name == "outcome" }
        XCTAssertNotNil(outcome)
        XCTAssertEqual(outcome?.payload?["decision"]?.stringValue, "error")
        XCTAssertEqual(outcome?.payload?["acted"]?.boolValue, false)
        XCTAssertEqual(outcome?.payload?["committed"]?.boolValue, false)
        XCTAssertTrue(outcome?.payload?["error"]?.stringValue?.contains("模拟 partial 快模型失败") ?? false)
        XCTAssertFalse(llm.fastCalls[1].messages.contains { $0.text.contains("Trigger: partial_speech") },
                       "失败的 partial 试探不应提交记忆")
        XCTAssertTrue(model.steps.contains { $0.kind == .warning && $0.text.contains("partial 预执行失败") } == false,
                      "无动作失败不应显示已执行动作")
    }

    func testInFlightPartialSpeculationCancelledByFinalTimeoutAndLaterResultIgnored() async {
        let llm = DelayedSpeculationLlm()
        let harness = AppTestHarness(
            settings: liveSettings(autoStart: true, earlyAction: true),
            instantCommandsEnabled: true,
            customLlm: llm
        )
        let model = harness.model
        let live = harness.liveSpeech
        let listening = await startListening(harness)
        XCTAssertTrue(listening)

        let partial = "帮我看看这个页面现在是什么情况"
        live.lastPartialConfidence = 0.9
        live.emit(.partial(partial))
        let called = await waitUntil(timeout: 4) { llm.fastCallCount == 1 }
        XCTAssertTrue(called)

        live.lastFinalConfidence = 0.95
        live.emit(.final(partial))
        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "好了") && !model.isRunning
        }
        XCTAssertTrue(done, "final 应最多等 0.6s 后取消试探并启动完整任务，实际阶段：\(model.phase)")

        let events = model.taskHistory.first?.auditEvents ?? []
        XCTAssertTrue(events.contains {
            $0.type == TaskAuditEventType.speculativePartial && $0.name == "final_wait"
        }, "final 到达且试探在途应记录 final_wait")
        XCTAssertTrue(events.contains {
            $0.type == TaskAuditEventType.speculativePartial && $0.name == "timeout_cancelled"
                && $0.payload?["cancelledByFinal"]?.boolValue == true
        }, "超时应记录 timeout_cancelled")

        // 迟到的 partial 试探结果不得写入界面/新任务
        try? await Task.sleep(nanoseconds: 550_000_000)
        XCTAssertEqual(llm.fastCallCount, 2)
        XCTAssertFalse(model.steps.contains { $0.text.contains("迟到的试探") })
        XCTAssertNotEqual(model.caption, "迟到的试探")
        XCTAssertFalse(llm.fastMessages[1].contains { $0.text.contains("Trigger: partial_speech") },
                       "超时取消的试探结果不提交记忆")
    }

    // MARK: - 支付/裸确认守卫

    func testLowConfidencePaymentKeywordRequiresRepromptAndSkipsPartialSpeculation() async {
        let harness = AppTestHarness(
            settings: liveSettings(autoStart: true, earlyAction: true),
            llm: FakeLlm(fastResponses: ["done \"好了\"\n"]),
            instantCommandsEnabled: true
        )
        let model = harness.model
        let live = harness.liveSpeech
        let listening = await startListening(harness)
        XCTAssertTrue(listening)
        let llm = harness.llm

        // partial 阶段低置信度支付词不应触发安全试探或即时抢先
        live.lastPartialConfidence = 0.3
        live.emit(.partial("帮我确认支付并下单"))
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(llm.fastCallCount, 0, "低置信度支付 partial 不应触发快模型试探")
        XCTAssertFalse(model.isRunning)

        // 最终句低置信度 + 支付词：复述确认，不启动任务
        live.lastFinalConfidence = 0.3
        live.emit(.final("确认支付"))
        XCTAssertFalse(model.isRunning, "低置信度支付词不应启动任务")
        XCTAssertTrue(model.taskHistory.isEmpty, "未开始任务不应产生历史记录")
        XCTAssertEqual(llm.fastCallCount, 0)
        XCTAssertEqual(model.statusMessageStyle, .warning)
        let prompt = model.statusMessage ?? ""
        XCTAssertTrue(prompt.contains("请先确认"), "实际：\(prompt)")
        XCTAssertTrue(prompt.contains("确认支付"), "实际：\(prompt)")
        XCTAssertEqual(model.caption, prompt)

        // 高置信度普通指令不误拦：正常开始任务并归档此前的 payment.guard 审计
        live.lastFinalConfidence = 0.95
        live.emit(.final("帮我看看天气"))
        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "好了") && !model.isRunning
        }
        XCTAssertTrue(done, "普通高置信度指令不应被支付守卫拦住，实际阶段：\(model.phase)")
        XCTAssertEqual(llm.fastCallCount, 1)
        guard let record = model.taskHistory.first else { return XCTFail("应有任务记录") }
        XCTAssertEqual(record.goal, "帮我看看天气", "被复述确认拦下的句子不应成为任务目标")
        let events = record.auditEvents ?? []
        let guardEvent = events.first { $0.type == TaskAuditEventType.paymentGuard }
        XCTAssertNotNil(guardEvent, "应记录 payment.guard 审计")
        XCTAssertEqual(guardEvent?.name, "requires_explicit_confirmation")
        XCTAssertEqual(guardEvent?.payload?["lowConfidenceSensitive"]?.boolValue, true)
        XCTAssertEqual(guardEvent?.payload?["bareConfirmationInPaymentPrompt"]?.boolValue, false)
        XCTAssertEqual(guardEvent?.payload?["confidence"]?.doubleValue ?? 0, 0.3, accuracy: 0.0001)
        let reasons = guardEvent?.payload?["reasons"]?.arrayValueOfStrings ?? []
        XCTAssertTrue(reasons.contains("sensitivePaymentKeyword"))
        XCTAssertTrue(reasons.contains("lowConfidence"))
        XCTAssertFalse(events.contains { $0.type == TaskAuditEventType.paymentConfirm },
                       "低置信度句不应记为明确支付确认")
        let taskStart = events.first { $0.type == TaskAuditEventType.taskStart }
        XCTAssertEqual(taskStart?.payload?["confirmedPayment"]?.boolValue, false)
        let skipped = events.first { $0.type == TaskAuditEventType.speculativePartial && $0.name == "skipped" }
        XCTAssertEqual(skipped?.payload?["reason"]?.stringValue, "payment_low_confidence_partial")
    }

    func testBareConfirmationAfterPaymentPromptIsNotTreatedAsAuthorization() async {
        let llm = FakeLlm(fastResponses: [
            "say \"要现在点极速支付吗？\"\n",
            "done \"已确认处理\"\n"
        ])
        let harness = AppTestHarness(settings: liveSettings(autoStart: true, earlyAction: false), llm: llm)
        let model = harness.model
        let live = harness.liveSpeech
        let listening = await startListening(harness)
        XCTAssertTrue(listening)
        live.lastFinalConfidence = 0.95
        live.emit(.final("帮我看看这个订单"))
        let firstDone = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "要现在点极速支付吗？") && !model.isRunning
        }
        XCTAssertTrue(firstDone, "实际阶段：\(model.phase)，错误：\(model.statusMessage ?? "nil")")
        XCTAssertEqual(llm.fastCallCount, 1)

        // 助手刚问过支付确认：高置信度裸确认「好」也不能当支付授权
        live.emit(.final("好"))
        XCTAssertFalse(model.isRunning, "裸确认不应直接开始支付任务")
        XCTAssertEqual(llm.fastCallCount, 1)
        XCTAssertEqual(model.taskHistory.count, 1)
        let prompt = model.statusMessage ?? ""
        XCTAssertTrue(prompt.contains("请先确认"), "实际：\(prompt)")
        XCTAssertTrue(prompt.contains("极速支付"), "应复述上一轮询问的支付语境，实际：\(prompt)")
        XCTAssertTrue(model.caption.contains("请先确认"))

        // 明确高置信度「确认支付」才放行，并一次性传给 Brain
        live.emit(.final("确认支付"))
        let secondDone = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "已确认处理") && !model.isRunning
        }
        XCTAssertTrue(secondDone, "明确确认句应放行任务，实际阶段：\(model.phase)")
        XCTAssertEqual(llm.fastCallCount, 2)
        XCTAssertEqual(model.taskHistory.count, 2)
        guard let record = model.taskHistory.first else { return XCTFail("应有新任务记录") }
        let events = record.auditEvents ?? []
        let guardEvent = events.first { $0.type == TaskAuditEventType.paymentGuard }
        XCTAssertEqual(guardEvent?.payload?["bareConfirmationInPaymentPrompt"]?.boolValue, true)
        XCTAssertEqual(guardEvent?.payload?["confidence"]?.doubleValue ?? 0, 0.95, accuracy: 0.0001)
        XCTAssertTrue(events.contains { $0.type == TaskAuditEventType.paymentConfirm })
        let taskStart = events.first { $0.type == TaskAuditEventType.taskStart }
        XCTAssertEqual(taskStart?.payload?["confirmedPayment"]?.boolValue, true)
    }

    func testHighConfidenceExplicitPaymentConfirmationPassesW1GuardAndExecutesTap() async {
        let llm = FakeLlm(fastResponses: ["click 200 400\n", "done \"支付完成\"\n"])
        let harness = AppTestHarness(settings: liveSettings(autoStart: true, earlyAction: false), llm: llm)
        let executor = harness.executor
        executor.paymentInspection = .sensitive(
            PaymentControlMatch(label: "极速支付", frame: PaymentFrame(x: 0, y: 0, width: 600, height: 1200)),
            visibleSensitiveLabels: ["极速支付"]
        )
        executor.settle = ActionSettleFeedback(stable: true, screenChanged: true, waitedMs: 70)
        let model = harness.model
        let live = harness.liveSpeech
        let listening = await startListening(harness)
        XCTAssertTrue(listening)

        live.lastFinalConfidence = 0.96
        live.emit(.final("确认支付"))
        let done = await waitUntil(timeout: 5) {
            model.phase == .completed(summary: "支付完成") && !model.isRunning
        }
        XCTAssertTrue(done, "高置信度明确确认应允许支付点击，实际阶段：\(model.phase)，错误：\(model.statusMessage ?? "nil")")
        XCTAssertEqual(executor.executed.count, 1)
        XCTAssertEqual(executor.executed.first?.verb, .click)
        XCTAssertEqual(executor.executed.first?.paymentConfirmed, true, "应把一次性确认传给执行器")
        XCTAssertEqual(executor.prefetchCount, 0, "已确认支付时无需再预取支付风险检查")
        let record = model.taskHistory.first
        let events = record?.auditEvents ?? []
        XCTAssertTrue(events.contains { $0.type == TaskAuditEventType.paymentConfirm })
        XCTAssertEqual(events.first { $0.type == TaskAuditEventType.taskStart }?.payload?["confirmedPayment"]?.boolValue, true)
        XCTAssertEqual(record?.outcome, .completed(summary: "支付完成"))
    }
}

private extension JSONValue {
    var arrayValueOfStrings: [String] {
        guard case .array(let values) = self else { return [] }
        return values.compactMap(\.stringValue)
    }
}
