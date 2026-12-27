import XCTest
@testable import MiniSkydiveIOS

/// 对齐 macOS early_action_on_partial：语音还没说完（partial）就抢先执行安全动作，
/// 最终句到达时按同一意图去重或交给完整任务续上。
@MainActor
final class AppModelPartialPreemptTests: XCTestCase {

    private func partialSettings(enabled: Bool = true,
                                 autoStartTask: Bool = true,
                                 earlyActionOnPartial: Bool = true) -> AppSettings {
        var settings = appTestSettings()
        settings.asr = ASRSettings(
            provider: .system,
            enabled: enabled,
            language: "zh",
            autoStartTask: autoStartTask,
            earlyActionOnPartial: earlyActionOnPartial
        )
        return settings
    }

    private func startListening(_ harness: AppTestHarness) async -> Bool {
        harness.model.ensureAutoLiveListening()
        return await waitUntil(timeout: 3) {
            harness.model.isLiveListening && harness.model.isRecordingVoice
        }
    }

    // MARK: - 零模型即时快路径：partial 直接打开 App，最终句同意图不重复启动

    func testPartialInstantOpenAppPreemptsBeforeFinalAndDedupesFinal() async {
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

        live.emit(.partial("打开备忘录"))
        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "已打开备忘录") && !model.isRunning
        }
        XCTAssertTrue(done, "partial 命中即时快路径后应在最终句之前完成，当前阶段：\(model.phase)")
        XCTAssertEqual(llm.fastCallCount, 0, "即时快路径不应调用快模型")
        XCTAssertEqual(llm.reflectCallCount, 0, "即时快路径不应进入慢规划")
        XCTAssertEqual(harness.screenshotSource.captureCount, 0, "即时快路径无需截图")
        XCTAssertEqual(harness.executor.executed.count, 1)
        XCTAssertEqual(harness.executor.executed.first?.verb, .open_app)
        XCTAssertEqual(harness.executor.executed.first?.text, "备忘录")
        XCTAssertEqual(model.caption, "已打开备忘录")
        XCTAssertTrue(model.steps.contains { $0.kind == .user && $0.text == "打开备忘录" })
        XCTAssertTrue(model.isLiveListening, "抢先执行不关闭实时监听")

        // 同一句的最终结果到达（可带语气词）：不得再启动一次任务/重复打开
        live.emit(.final("打开备忘录吧"))
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(harness.executor.executed.count, 1, "同一意图的最终句不应重复执行")
        XCTAssertEqual(llm.fastCallCount, 0)
        XCTAssertEqual(model.phase, .completed(summary: "已打开备忘录"), "应保留完成结果，不重开任务")
        XCTAssertEqual(model.caption, "已打开备忘录")
        XCTAssertEqual(model.taskInput, "", "最终句被去重消费后输入框保持清空")
        XCTAssertTrue(model.isLiveListening)
    }

    func testPartialInstantStillRunningWhenFinalArrivesDoesNotRestart() async {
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

        let gate = AsyncGate()
        harness.executor.startGate = gate
        live.emit(.partial("打开备忘录"))
        let started = await waitUntil(timeout: 3) {
            harness.executor.startCount == 1 && model.isRunning
        }
        XCTAssertTrue(started, "partial 应已开始执行 open_app")

        // 动作还没返回时最终句到达：不应 barge-in 重启或取消当前打开动作
        live.emit(.final("打开备忘录"))
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(model.isRunning)
        XCTAssertEqual(harness.executor.startCount, 1, "不应重复发起动作")
        XCTAssertEqual(llm.fastCallCount, 0, "不应重启为模型任务")
        XCTAssertEqual(llm.cancelCount, 0, "不应取消正在执行的抢先任务")

        gate.open()
        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "已打开备忘录") && !model.isRunning
        }
        XCTAssertTrue(done, "放行动作后应正常完成，当前阶段：\(model.phase)")
        XCTAssertEqual(harness.executor.executed.count, 1)
        XCTAssertEqual(model.caption, "已打开备忘录")
    }

    func testPartialInstantThenDifferentFinalSupersedesWithFullTask() async {
        let llm = FakeLlm(fastResponses: ["say \"继续处理\"\n"])
        let harness = AppTestHarness(
            settings: partialSettings(),
            llm: llm,
            instantCommandsEnabled: true
        )
        let model = harness.model
        let live = harness.liveSpeech
        let listening = await startListening(harness)
        XCTAssertTrue(listening)

        live.emit(.partial("打开设置"))
        let preempted = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "已打开设置") && !model.isRunning
        }
        XCTAssertTrue(preempted)
        XCTAssertEqual(harness.executor.executed.last?.verb, .open_url)
        XCTAssertEqual(harness.executor.executed.last?.text, "App-Prefs:root")

        let finalGoal = "打开设置然后打开备忘录"
        live.emit(.final(finalGoal))
        let finished = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "继续处理") && !model.isRunning
        }
        XCTAssertTrue(finished, "最终句意图不同，应启动完整任务，当前阶段：\(model.phase)")
        XCTAssertEqual(llm.fastCallCount, 1, "不同意图的最终句应由模型继续处理")
        XCTAssertEqual(harness.executor.executed.count, 1, "完整任务由模型 say 完成，不再重复打开")
        XCTAssertTrue(model.steps.contains { $0.kind == .user && $0.text == finalGoal })
    }

    // MARK: - 快模型安全试探：partial 期间只执行一条安全动作

    func testPartialFastModelExecutesSafePrepActionAndFinalContinues() async {
        let llm = FakeLlm(fastResponses: [
            "scroll 100 800 0 -500\n",
            "done \"好了\"\n"
        ])
        let harness = AppTestHarness(
            settings: partialSettings(),
            llm: llm,
            instantCommandsEnabled: true
        )
        let model = harness.model
        let live = harness.liveSpeech
        let listening = await startListening(harness)
        XCTAssertTrue(listening)

        let partial = "帮我把屏幕上的东西往回滑"
        live.emit(.partial(partial))
        let acted = await waitUntil(timeout: 4) {
            harness.executor.executed.contains { $0.verb == .scroll }
                && model.steps.contains { $0.kind == .info && $0.text.contains("partial 预执行") }
        }
        XCTAssertTrue(acted, "非即时指令应通过快模型在 partial 阶段试执行一条安全动作")
        XCTAssertEqual(llm.fastCallCount, 1)
        XCTAssertEqual(llm.reflectCallCount, 0, "partial 试探不进入慢规划")
        XCTAssertGreaterThanOrEqual(harness.screenshotSource.captureCount, 1, "试探需要一张当前屏幕截图")
        XCTAssertTrue(model.isLiveListening)
        XCTAssertFalse(model.isRunning, "试探本身不占用完整任务运行态")
        XCTAssertTrue(model.steps.contains { $0.kind == .info && $0.text.contains("partial 预执行") })

        let firstMessages = llm.fastMessages[0]
        XCTAssertTrue(firstMessages.contains { $0.text.contains("[MODE: FAST_ACTION]") && $0.text.contains("Trigger: partial_speech") },
                      "partial 试探应使用 macOS 对齐的 partial_speech 触发提示词")
        XCTAssertTrue(firstMessages.contains { $0.text.contains("Trigger: partial_speech") && $0.text.contains(partial) },
                      "提示词应带上当前 partial 文本")
        XCTAssertTrue(firstMessages.last?.imageJPEGBase64 != nil, "试探应附带当前截图")

        // 最终句到达：启动完整任务（记忆里已有 partial 动作，由模型决定是否继续）
        live.emit(.final(partial))
        let finished = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "好了") && !model.isRunning
        }
        XCTAssertTrue(finished, "最终句应启动完整任务并完成，当前阶段：\(model.phase)")
        XCTAssertEqual(llm.fastCallCount, 2)
        XCTAssertEqual(llm.reflectCallCount, 0)
        XCTAssertEqual(harness.executor.executed.count, 1, "完整任务只输出 done，不再重复滚动")
        let secondMessages = llm.fastMessages[1]
        XCTAssertTrue(secondMessages.contains { $0.text.contains("Trigger: partial_speech") },
                      "最终句的模型上下文应包含 partial 抢先动作")
        XCTAssertTrue(secondMessages.contains { $0.role == .assistant && $0.text.contains("scroll 100 800 0 -500") },
                      "partial 动作应写入记忆供最终任务复用")
    }

    func testPartialFastModelUnsafeAndNoopActionsAreNotExecutedOrRemembered() async {
        let cases: [(partial: String, response: String, expectedScreenshot: Int)] = [
            ("帮我在输入框里写一句问候吧", "type \"hello\"\n", 1),
            ("帮我把这个页面按回桌面看看", "press home\n", 1),
            ("帮我看看这个页面现在是什么情况", "noop\n", 1)
        ]
        for c in cases {
            let llm = FakeLlm(fastResponses: [c.response, "done \"好了\"\n"])
            let harness = AppTestHarness(
                settings: partialSettings(),
                llm: llm,
                instantCommandsEnabled: true
            )
            let model = harness.model
            let live = harness.liveSpeech
            let listening = await startListening(harness)
            XCTAssertTrue(listening, "\(c.partial) 应开始监听")

            live.emit(.partial(c.partial))
            let called = await waitUntil(timeout: 4) { llm.fastCallCount == 1 }
            XCTAssertTrue(called, "\(c.partial) 应触发一次 partial 试探")
            try? await Task.sleep(nanoseconds: 100_000_000)
            XCTAssertTrue(harness.executor.executed.isEmpty,
                          "\(c.partial) 的 partial 输出（\(c.response.trimmingCharacters(in: .newlines))）不应被立即执行")
            XCTAssertFalse(model.isRunning)
            XCTAssertFalse(model.steps.contains { $0.kind == .action || $0.kind == .model },
                           "\(c.partial) 不应留下已执行动作步骤")
            XCTAssertEqual(model.taskInput, c.partial, "未执行动作时输入框保留当前 partial 文本")

            live.emit(.final(c.partial))
            let finished = await waitUntil(timeout: 4) {
                model.phase == .completed(summary: "好了") && !model.isRunning
            }
            XCTAssertTrue(finished, "\(c.partial) 最终句应正常走完整任务")
            let finalMessages = llm.fastMessages[1]
            XCTAssertFalse(finalMessages.contains { $0.text.contains("Trigger: partial_speech") },
                           "\(c.partial) 没有执行安全动作时不应污染记忆")
        }
    }

    func testPartialEarlyActionDisabledDoesNothingUntilFinal() async {
        let llm = FakeLlm(fastResponses: ["say \"不应调用模型\"\n"])
        let harness = AppTestHarness(
            settings: partialSettings(earlyActionOnPartial: false),
            llm: llm,
            instantCommandsEnabled: true
        )
        let model = harness.model
        let live = harness.liveSpeech
        let listening = await startListening(harness)
        XCTAssertTrue(listening)

        live.emit(.partial("打开备忘录"))
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertTrue(harness.executor.executed.isEmpty, "关闭说到一半提前执行后 partial 不应执行动作")
        XCTAssertEqual(llm.fastCallCount, 0)
        XCTAssertFalse(model.isRunning)
        XCTAssertEqual(model.taskInput, "打开备忘录")

        live.emit(.final("打开备忘录"))
        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "已打开备忘录") && !model.isRunning
        }
        XCTAssertTrue(done, "最终句仍应正常走即时快路径，当前阶段：\(model.phase)")
        XCTAssertEqual(harness.executor.executed.count, 1)
        XCTAssertEqual(llm.fastCallCount, 0)
    }

    func testPartialInstantFailureFallsBackAndFinalCanRetry() async {
        let llm = FakeLlm(fastResponses: ["done \"换用模型打开\"\n"])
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
        XCTAssertTrue(fallbackDone, "partial 即时执行失败应回落到模型并完成，当前阶段：\(model.phase)")
        XCTAssertEqual(llm.fastCallCount, 1)
        XCTAssertTrue(model.steps.contains { $0.kind == .warning && $0.text.contains("即时执行失败") })

        // 同一句最终句到达：由于抢先执行已经失败，应允许重新开始完整任务
        live.emit(.final("打开微信"))
        let retried = await waitUntil(timeout: 4) {
            model.steps.contains { $0.kind == .user && $0.text == "打开微信" }
                && !model.isRunning
        }
        XCTAssertTrue(retried, "失败后最终句应能重新走完整流程")
        XCTAssertGreaterThanOrEqual(llm.fastCallCount, 2)
    }
}
