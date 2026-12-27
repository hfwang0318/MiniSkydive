import XCTest
@testable import MiniSkydiveIOS

/// A 项：partial 即时抢先的稳定窗口 / 防误触发 / 去重与失败回落。
@MainActor
final class AppModelPartialStabilityTests: XCTestCase {

    private func partialSettings() -> AppSettings {
        var settings = appTestSettings()
        settings.asr = ASRSettings(
            provider: .system,
            enabled: true,
            language: "zh",
            autoStartTask: true,
            earlyActionOnPartial: true
        )
        return settings
    }

    private func startListening(_ harness: AppTestHarness) async -> Bool {
        harness.model.ensureAutoLiveListening()
        return await waitUntil(timeout: 3) {
            harness.model.isLiveListening && harness.model.isRecordingVoice
        }
    }

    private func auditNames(_ harness: AppTestHarness) -> [(type: String, name: String?)] {
        (harness.model.taskHistory.first?.auditEvents ?? []).map { ($0.type, $0.name) }
    }

    func testIncompleteAppNamePartialDoesNotTriggerUntilFinal() async {
        let previous = AppModel.partialInstantStabilityWindow
        AppModel.partialInstantStabilityWindow = 0.2
        defer { AppModel.partialInstantStabilityWindow = previous }

        let llm = FakeLlm(fastResponses: ["say \"不应调用模型\"\n"])
        let harness = AppTestHarness(
            settings: partialSettings(),
            llm: llm,
            instantCommandsEnabled: true
        )
        let model = harness.model
        let live = harness.liveSpeech
        let listening = await startListening(harness)
        XCTAssertTrue(listening)

        for partial in ["打开美", "打开备", "打开浏"] {
            live.emit(.partial(partial))
            try? await Task.sleep(nanoseconds: 120_000_000)
            XCTAssertFalse(model.isRunning, "残缺 App 名「\(partial)」不应启动任务")
        }
        try? await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertTrue(harness.executor.executed.isEmpty, "「打开美/备/浏」不应触发即时打开")
        XCTAssertEqual(llm.fastCallCount, 0, "短残缺文本也不应触发快模型试探")
        XCTAssertFalse(model.steps.contains { $0.kind == .user })

        live.emit(.final("打开美图秀秀"))
        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "已打开美图秀秀") && !model.isRunning
        }
        XCTAssertTrue(done, "完整 App 名最终句应成功打开，实际阶段：\(model.phase)")
        XCTAssertEqual(harness.executor.executed.count, 1, "只应打开一次美图秀秀")
        XCTAssertEqual(harness.executor.executed.first?.text, "美图秀秀")
        XCTAssertEqual(llm.fastCallCount, 0)
    }

    func testPartialInstantWaitsForStabilityWindowBeforeStarting() async {
        let previous = AppModel.partialInstantStabilityWindow
        AppModel.partialInstantStabilityWindow = 0.3
        defer { AppModel.partialInstantStabilityWindow = previous }

        let llm = FakeLlm(fastResponses: ["done \"后续完成\"\n"])
        let harness = AppTestHarness(
            settings: partialSettings(),
            llm: llm,
            instantCommandsEnabled: true
        )
        let model = harness.model
        let live = harness.liveSpeech
        let listening = await startListening(harness)
        XCTAssertTrue(listening)

        live.emit(.partial("打开美团"))
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertFalse(model.isRunning, "稳定窗口内不应立即启动")
        XCTAssertTrue(harness.executor.executed.isEmpty)

        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "已打开美团") && !model.isRunning
        }
        XCTAssertTrue(done, "稳定窗口后应抢先打开美团，实际阶段：\(model.phase)")
        XCTAssertEqual(harness.executor.executed.count, 1)
        XCTAssertEqual(harness.executor.executed.first?.text, "美团")
        XCTAssertEqual(llm.fastCallCount, 0)
        XCTAssertTrue(auditNames(harness).contains { $0.name == "partial_instant_scheduled" },
                      "应记录稳定窗口排期审计")
        XCTAssertTrue(auditNames(harness).contains { $0.name == "partial_instant_triggered" })

        // 同一句最终句到达：只去重，不再启动第二次（去重审计先缓冲到下一次任务记录）
        live.emit(.final("打开美团"))
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(harness.executor.executed.count, 1, "最终句不应重复执行")
        XCTAssertEqual(model.phase, .completed(summary: "已打开美团"))

        model.taskInput = "后续任务"
        model.startTask()
        let followUp = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "后续完成") && !model.isRunning
        }
        XCTAssertTrue(followUp, "实际阶段：\(model.phase)")
        let deduped = (model.taskHistory.first?.auditEvents ?? []).filter {
            $0.type == TaskAuditEventType.speculativePartial && $0.name == "preempt_deduped_by_final"
        }
        XCTAssertEqual(deduped.count, 1, "被最终句去重时应记录审计")
        XCTAssertEqual(deduped.first?.payload?["context"]?.stringValue, "idle")
    }

    func testPartialInstantDuplicatePartialsKeepTimerAndTriggerOnce() async {
        let previous = AppModel.partialInstantStabilityWindow
        AppModel.partialInstantStabilityWindow = 0.25
        defer { AppModel.partialInstantStabilityWindow = previous }

        let harness = AppTestHarness(
            settings: partialSettings(),
            llm: FakeLlm(fastResponses: ["say \"不应调用模型\"\n"]),
            instantCommandsEnabled: true
        )
        let model = harness.model
        let live = harness.liveSpeech
        let listening = await startListening(harness)
        XCTAssertTrue(listening)

        live.emit(.partial("打开美团"))
        try? await Task.sleep(nanoseconds: 80_000_000)
        live.emit(.partial("打开美团"))
        try? await Task.sleep(nanoseconds: 80_000_000)
        live.emit(.partial("打开美团"))
        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "已打开美团") && !model.isRunning
        }
        XCTAssertTrue(done)
        XCTAssertEqual(harness.executor.executed.count, 1, "重复 partial 不应重复排期/执行")
        let scheduled = auditNames(harness).filter { $0.name == "partial_instant_scheduled" }
        XCTAssertEqual(scheduled.count, 1, "同一候选只排期一次")
        let triggered = auditNames(harness).filter { $0.name == "partial_instant_triggered" }
        XCTAssertEqual(triggered.count, 1)
    }

    func testPartialCandidateGrowthCancelsOldScheduleAndOnlyOpensCompleteApp() async {
        let previous = AppModel.partialInstantStabilityWindow
        AppModel.partialInstantStabilityWindow = 0.3
        defer { AppModel.partialInstantStabilityWindow = previous }

        let harness = AppTestHarness(
            settings: partialSettings(),
            llm: FakeLlm(fastResponses: ["say \"不应调用模型\"\n"]),
            instantCommandsEnabled: true
        )
        let model = harness.model
        let live = harness.liveSpeech
        let listening = await startListening(harness)
        XCTAssertTrue(listening)

        live.emit(.partial("打开美图"))
        try? await Task.sleep(nanoseconds: 100_000_000)
        live.emit(.partial("打开美图秀秀"))
        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "已打开美图秀秀") && !model.isRunning
        }
        XCTAssertTrue(done, "候选增长后应只启动完整名称美图秀秀，实际阶段：\(model.phase)")
        XCTAssertEqual(harness.executor.executed.count, 1, "旧候选排期应被取消，不重复执行")
        XCTAssertEqual(harness.executor.executed.first?.text, "美图秀秀")
        XCTAssertTrue(auditNames(harness).contains {
            $0.type == TaskAuditEventType.speculativePartial && $0.name == "partial_instant_cancelled"
        }, "候选变化应记录取消旧排期审计")
        let cancelled = (model.taskHistory.first?.auditEvents ?? []).filter { $0.name == "partial_instant_cancelled" }
        XCTAssertEqual(cancelled.first?.payload?["reason"]?.stringValue, "candidate_changed")
        XCTAssertEqual(cancelled.first?.payload?["candidateSummary"]?.stringValue?.isEmpty, false)

        live.emit(.final("打开美图秀秀"))
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(harness.executor.executed.count, 1, "最终句不应再次打开")
    }

    func testFinalArrivingDuringStabilityWindowCancelsScheduleAndRunsOnceImmediately() async {
        let previous = AppModel.partialInstantStabilityWindow
        AppModel.partialInstantStabilityWindow = 1.0
        defer { AppModel.partialInstantStabilityWindow = previous }

        let harness = AppTestHarness(
            settings: partialSettings(),
            llm: FakeLlm(fastResponses: ["say \"不应调用模型\"\n"]),
            instantCommandsEnabled: true
        )
        let model = harness.model
        let live = harness.liveSpeech
        let listening = await startListening(harness)
        XCTAssertTrue(listening)

        live.emit(.partial("打开美团"))
        try? await Task.sleep(nanoseconds: 100_000_000)
        live.emit(.final("打开美团"))
        let started = await waitUntil(timeout: 0.7) {
            model.phase == .completed(summary: "已打开美团") && !model.isRunning
        }
        XCTAssertTrue(started, "final 到达应立即执行，不等稳定窗口结束（实际阶段：\(model.phase)）")
        XCTAssertEqual(harness.executor.executed.count, 1)
        XCTAssertEqual(harness.executor.executed.first?.text, "美团")
        let events = model.taskHistory.first?.auditEvents ?? []
        XCTAssertTrue(events.contains {
            $0.name == "partial_instant_cancelled" && $0.payload?["reason"]?.stringValue == "final_arrived"
        }, "等待期 final 到达应取消排期并记录审计")
        XCTAssertFalse(events.contains { $0.name == "partial_instant_triggered" },
                       "已取消的排期不应触发")
        try? await Task.sleep(nanoseconds: 1_150_000_000)
        XCTAssertEqual(harness.executor.executed.count, 1, "窗口过期后也不应重复执行")
    }

    func testPartialInstantFailureFallbackDoesNotFakeCompletionOrBlockFinalRetry() async {
        let previous = AppModel.partialInstantStabilityWindow
        AppModel.partialInstantStabilityWindow = 0.2
        defer { AppModel.partialInstantStabilityWindow = previous }

        let llm = FakeLlm(fastResponses: ["done \"换用模型打开\"\n", "done \"再次处理\"\n"])
        let executor = FakeExecutor(error: AutomationError.rpcError(code: "app_not_resolved", message: "找不到应用：微信"))
        let harness = AppTestHarness(
            settings: partialSettings(),
            llm: llm,
            executor: executor,
            instantCommandsEnabled: true
        )
        let model = harness.model
        let live = harness.liveSpeech
        let listening = await startListening(harness)
        XCTAssertTrue(listening)

        live.emit(.partial("打开微信"))
        let fallbackDone = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "换用模型打开") && !model.isRunning
        }
        XCTAssertTrue(fallbackDone, "即时执行失败应回落模型并完成，实际阶段：\(model.phase)")
        XCTAssertFalse(model.steps.contains { $0.kind == .result && $0.text.contains("已打开微信") },
                       "失败不应产生完成假象")
        XCTAssertFalse(model.caption.contains("已打开微信"))
        let events = model.taskHistory.first?.auditEvents ?? []
        XCTAssertEqual(events.filter { $0.name == "partial_instant_triggered" }.count, 1)

        live.emit(.final("打开微信"))
        let retried = await waitUntil(timeout: 4) {
            llm.fastCallCount >= 2 && !model.isRunning
        }
        XCTAssertTrue(retried, "失败回落后的最终句应允许重新开始完整任务（不能被去重吞掉）")
        XCTAssertGreaterThanOrEqual(llm.fastCallCount, 2)
        XCTAssertEqual(model.taskHistory.count, 2, "失败回落任务与最终句重试任务应各自形成记录")
        XCTAssertEqual(model.taskHistory.first?.goal, "打开微信")
        XCTAssertTrue(model.taskHistory.first?.steps.contains { $0.kind == .user && $0.text == "打开微信" } ?? false)
    }
}
