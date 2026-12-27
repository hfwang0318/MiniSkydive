import XCTest
@testable import MiniSkydiveIOS

@MainActor
final class SkydiveBrainTests: XCTestCase {

    private func makeSnapshot(seq: Int = 1) -> ScreenSnapshot {
        let jpeg = TestImage.jpeg(width: 16, height: 16)
        return ScreenSnapshot(jpegData: jpeg, pixelWidth: 16, pixelHeight: 16, scale: 2, sequence: seq)
    }

    private func makeBrain(snapshot: ScreenSnapshot? = nil,
                           screenshotError: Error? = nil,
                           executor: MockExecutor = MockExecutor(),
                           llm: MockLlm,
                           settings: LlmSettings? = nil,
                           memory: ConversationMemory = ConversationMemory()) -> (SkydiveBrain, MockScreenshotSource, MockExecutor, MockLlm) {
        let source: MockScreenshotSource
        if let screenshotError {
            source = MockScreenshotSource(error: screenshotError)
        } else {
            source = MockScreenshotSource(snapshot: snapshot ?? makeSnapshot())
        }
        let activeSettings = settings ?? testSettings()
        let brain = SkydiveBrain(
            screenshotSource: source,
            executor: executor,
            llm: llm,
            settingsProvider: { activeSettings },
            memory: memory
        )
        return (brain, source, executor, llm)
    }

    // MARK: - 1. 正常任务：click → done

    func testClickThenDoneCompletes() async {
        let llm = MockLlm(fastResponses: ["click 100 200\n", "done \"完成了\"\n"])
        let (brain, _, executor, _) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "打开设置"))

        XCTAssertEqual(executor.executedCount, 1, "应只执行一次 click")
        let click = executor.executed.first
        XCTAssertEqual(click?.verb, .click)
        XCTAssertEqual(click?.x, 100)
        XCTAssertEqual(click?.y, 200)
        XCTAssertFalse(events.screenshots.isEmpty, "至少应产出原始截图事件")
        XCTAssertTrue(events.steps.contains { $0.kind == .action && $0.text == "click 100 200" }, "应有 click 的 action 步骤")
        XCTAssertTrue(events.steps.contains { $0.kind == .result }, "应有执行结果步骤")
        XCTAssertTrue(events.captions.contains("完成了"), "done 文本应作为 caption 输出")
        XCTAssertTrue(events.phases.contains(.completed(summary: "完成了")), "应以 completed(完成了) 收尾")
        XCTAssertEqual(events.last, .phase(.completed(summary: "完成了")), "终态事件应在最后")
        XCTAssertEqual(llm.fastCallCount, 2)
        XCTAssertEqual(llm.reflectCallCount, 0, "普通点击后收尾不应进入慢校验")
        XCTAssertEqual(brain.memory.turnCount, 4, "两轮对话各 user+assistant")
        XCTAssertFalse(brain.isRunning)
    }

    // MARK: - 2. 纯问答 say

    func testSayOnlyCompletesWithoutExecuting() async {
        let llm = MockLlm(fastResponses: ["say \"你好\"\n"])
        let (brain, source, executor, _) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "你好"))

        XCTAssertEqual(executor.executedCount, 0, "say 不应调用执行器")
        XCTAssertTrue(events.captions.contains("你好"), "应输出 caption 你好")
        XCTAssertTrue(events.phases.contains(.completed(summary: "你好")))
        XCTAssertEqual(llm.reflectCallCount, 0, "纯问答不进入慢校验")
        XCTAssertEqual(source.captureCount, 1)
    }

    // MARK: - 3. 纯文字回复

    func testPlainProseResponseCompletes() async {
        let prose = "屏幕上显示的是微信首页，目前没有打开的聊天。"
        let llm = MockLlm(fastResponses: [prose])
        let (brain, _, executor, _) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "屏幕上有什么"))

        XCTAssertEqual(executor.executedCount, 0)
        XCTAssertTrue(events.captions.contains(prose), "纯文字回复原文应作为 caption")
        XCTAssertTrue(events.phases.contains(.completed(summary: prose)))
        XCTAssertEqual(llm.reflectCallCount, 0)

        let messages = brain.memory.buildOpenAIMessages()
        let lastAssistant = messages.last { $0.role == .assistant }
        XCTAssertEqual(lastAssistant?.text, prose, "assistant 记忆应写入模型原文")
    }

    // MARK: - 4. 模型未配置

    func testUnconfiguredModelFailsWithoutTouchingScreenOrExecutor() async {
        let settings = LlmSettings(baseURL: "https://llm.test/v1", apiKey: "", model: "", maxSteps: 10)
        let llm = MockLlm(fastResponses: ["click 1 2\n"])
        let (brain, source, executor, _) = makeBrain(llm: llm, settings: settings)
        let events = await collectEvents(brain.startTask(goal: "打开设置"))

        XCTAssertEqual(events.captions.first, "请先在设置中填写模型配置（Base URL / Model / API Key）")
        XCTAssertTrue(events.steps.contains { $0.kind == .error }, "应记录 error 步骤")
        let failed = events.phases.last
        if case .failed(let message) = failed {
            XCTAssertTrue(message.contains("模型配置"))
        } else {
            XCTFail("应以 failed 结束，实际：\(String(describing: failed))")
        }
        XCTAssertEqual(source.captureCount, 0, "未配置模型不应截图")
        XCTAssertEqual(executor.executedCount, 0, "未配置模型不应调用执行器")
        XCTAssertEqual(llm.fastCallCount, 0)
    }

    // MARK: - 5. 截图失败

    func testScreenshotFailureNotPairedFailsWithReadableCaption() async {
        let llm = MockLlm(fastResponses: ["click 1 2\n"])
        let (brain, _, executor, _) = makeBrain(screenshotError: AutomationError.notPaired, llm: llm)
        let events = await collectEvents(brain.startTask(goal: "打开设置"))

        let caption = events.captions.first ?? ""
        XCTAssertTrue(caption.contains("无法截取屏幕"), "caption 应说明无法截取屏幕")
        XCTAssertTrue(caption.contains("配对"), "caption 应包含可读原因（未配对）")
        XCTAssertTrue(events.steps.contains { $0.kind == .error && $0.text.contains("无法截取屏幕") })
        let failed = events.phases.last
        if case .failed(let message) = failed {
            XCTAssertTrue(message.contains("配对"))
        } else {
            XCTFail("应以 failed 结束，实际：\(String(describing: failed))")
        }
        XCTAssertEqual(executor.executedCount, 0)
        XCTAssertEqual(llm.fastCallCount, 0)
    }

    // MARK: - 6. LLM 抛错

    func testLlmErrorFailsWithCaption() async {
        let error = MockLlm.SampleError(message: "服务器 500")
        let llm = MockLlm(fastResponses: ["click 1 2\n"], fastError: error)
        let (brain, _, executor, _) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "打开设置"))

        let caption = events.captions.first ?? ""
        XCTAssertTrue(caption.contains("调用模型出错"), "caption 应含 调用模型出错，实际：\(caption)")
        XCTAssertTrue(caption.contains("服务器 500"))
        XCTAssertTrue(events.steps.contains { $0.kind == .error && $0.text.contains("调用模型出错") })
        if case .failed(let message) = events.phases.last {
            XCTAssertTrue(message.contains("调用模型出错"))
        } else {
            XCTFail("应以 failed 结束")
        }
        XCTAssertEqual(executor.executedCount, 0)
    }

    // MARK: - 7. 最大步数

    func testMaxStepsStopsWithFailure() async {
        let llm = MockLlm(fastResponses: ["click 100 100\n", "click 300 400\n", "click 600 700\n"])
        let (brain, _, executor, _) = makeBrain(llm: llm, settings: testSettings(maxSteps: 2))
        let events = await collectEvents(brain.startTask(goal: "无限点击"))

        XCTAssertLessThanOrEqual(executor.executedCount, 2, "最大步数 2 时执行次数不超过 2")
        XCTAssertEqual(executor.executedCount, 2)
        XCTAssertTrue(events.steps.contains { $0.kind == .warning && $0.text.contains("已达到最大步数（2）") })
        if case .failed(let message) = events.phases.last {
            XCTAssertTrue(message.contains("已达到最大步数（2）"), "应以最大步数 failed 结束，实际：\(message)")
        } else {
            XCTFail("应以 failed 结束")
        }
        XCTAssertFalse(brain.isRunning)
    }

    // MARK: - 8. stop 打断流式请求

    func testStopWhileStreamingEmitsStoppedAndRecordsCancellation() async {
        let llm = MockLlm(blockingFast: true)
        let (brain, _, executor, _) = makeBrain(llm: llm)
        let stream = brain.startTask(goal: "打开设置")

        let consumer = Task { @MainActor in
            await collectEvents(stream)
        }

        // 等待循环真正进入 LLM 流式等待
        var waited = 0
        while llm.fastCallCount == 0 && waited < 200 {
            try? await Task.sleep(nanoseconds: 5_000_000)
            waited += 1
        }
        XCTAssertEqual(llm.fastCallCount, 1, "应已发起一次流式请求")
        XCTAssertTrue(brain.isRunning)
        let memoryBefore = brain.memory.turnCount
        XCTAssertGreaterThanOrEqual(memoryBefore, 1, "截图请求前应已写入 user 提示")

        brain.stop()
        XCTAssertFalse(brain.isRunning, "stop 后 isRunning 应为 false")
        XCTAssertGreaterThanOrEqual(llm.cancelCount, 1, "应调用 llm.cancelActiveCall")

        let events = await consumer.value
        XCTAssertEqual(events.last, .phase(.stopped), "应以 .stopped 结束，实际：\(String(describing: events.last))")
        XCTAssertEqual(events.phases.filter { $0 == .stopped }.count, 1, "只应产出一次 stopped")
        XCTAssertEqual(executor.executedCount, 0, "stop 后不应执行任何动作")
        XCTAssertTrue(events.steps.allSatisfy { $0.kind != .action }, "不应出现 action 步骤")

        let messages = brain.memory.buildOpenAIMessages()
        XCTAssertTrue(messages.contains { $0.role == .user && $0.text.contains("[USER STOPPED TASK (user_stop)]") },
                      "memory 应记录用户取消")
        XCTAssertGreaterThanOrEqual(brain.memory.turnCount, memoryBefore + 2, "取消应追加两条记忆")

        // 幂等：再次 stop 不应崩溃或再发事件
        brain.stop()
    }

    // MARK: - 9. done + 慢校验

    func testDoneWithReflectionTaskCompleted() async {
        let llm = MockLlm(
            fastResponses: ["click 100 200\ndone \"完成了\"\n"],
            reflectResponses: [ReflectionDecision(taskCompleted: true, shouldContinue: false, nextActionPlan: "")]
        )
        let (brain, source, executor, _) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "打开设置"))

        XCTAssertEqual(executor.executedCount, 1)
        XCTAssertEqual(llm.reflectCallCount, 1, "click+done 应触发慢校验")
        XCTAssertEqual(source.captureCount, 2, "首轮截图 + 校验截图")
        XCTAssertTrue(events.phases.contains(.reflecting(detail: "正在验证执行结果…")))
        XCTAssertTrue(events.captions.contains("完成了"))
        XCTAssertEqual(events.last, .phase(.completed(summary: "完成了")))

        // 慢校验提示应包含目标、最后动作和截图尺寸
        let reflectLast = llm.reflectMessages.last ?? []
        let reflectUser = reflectLast.last { $0.role == .user }
        XCTAssertTrue(reflectUser?.text.contains("[MODE: SLOW_REFLECT]") ?? false)
        XCTAssertTrue(reflectUser?.text.contains("User goal: 打开设置") ?? false)
        XCTAssertTrue(reflectUser?.text.contains("click 100 200") ?? false)
        XCTAssertTrue(reflectUser?.text.contains("16x16 px") ?? false)
        XCTAssertNotNil(reflectUser?.imageJPEGBase64, "校验截图应作为多模态图片发送")
    }

    func testReflectionShouldContinueFalseShowsPlanAndCompletes() async {
        let llm = MockLlm(
            fastResponses: ["click 100 200\ndone \"处理中\"\n"],
            reflectResponses: [ReflectionDecision(taskCompleted: false, shouldContinue: false, nextActionPlan: "已完成搜索")]
        )
        let (brain, _, _, _) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "搜索天气"))

        XCTAssertEqual(llm.reflectCallCount, 1)
        XCTAssertTrue(events.captions.contains("已完成搜索"), "should_continue=false 时 caption 应为 plan")
        XCTAssertEqual(events.last, .phase(.completed(summary: "已完成搜索")))
    }

    // MARK: - 10. 重复点击保护

    func testRepeatedClicksEscalateToReflectionInsteadOfLooping() async {
        let repeatClick = "click 100 200\n"
        let llm = MockLlm(
            fastResponses: [repeatClick, repeatClick, repeatClick, repeatClick],
            reflectResponses: [ReflectionDecision(taskCompleted: false, shouldContinue: false, nextActionPlan: "停止重复点击")]
        )
        let (brain, _, executor, _) = makeBrain(llm: llm, settings: testSettings(maxSteps: 20))
        let events = await collectEvents(brain.startTask(goal: "打开设置"))

        XCTAssertEqual(executor.executedCount, 1, "同一坐标重复点击第 2 次即拦截并升级，只应执行 1 次")
        XCTAssertEqual(llm.reflectCallCount, 1, "应进入慢校验")
        XCTAssertTrue(events.captions.contains("停止重复点击"))
        XCTAssertEqual(events.last, .phase(.completed(summary: "停止重复点击")))
        XCTAssertLessThan(llm.fastCallCount, 6, "不应无限循环")
    }

    // MARK: - 11. overlay 指令

    func testOverlayCommandsAreIgnoredWithWarnings() async {
        let llm = MockLlm(fastResponses: ["pen 10 10 20 20\ncaption \"hi\"\n", "done \"无法标注\"\n"])
        let (brain, _, executor, _) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "标注一下"))

        XCTAssertEqual(executor.executedCount, 0, "覆盖层指令不应调用执行器")
        let warnings = events.steps.filter { $0.kind == .warning }
        let overlayWarnings = warnings.filter { $0.text.contains("iOS 端暂不支持批注/覆盖层指令") }
        XCTAssertEqual(overlayWarnings.count, 2, "pen 和 caption 各应产出一条覆盖层 warning")
        XCTAssertTrue(overlayWarnings.contains { $0.text.contains("已忽略：pen 10 10 20 20") })
        XCTAssertTrue(overlayWarnings.contains { $0.text.contains("已忽略：caption \"hi\"") })
        XCTAssertTrue(warnings.contains { $0.text.contains("只输出了 iOS 不支持的指令") },
                      "仅含被忽略指令的轮次应提示无效并要求重试")
        XCTAssertFalse(events.captions.contains { $0.contains("hi") }, "覆盖层 caption 不应产生字幕")
        XCTAssertEqual(llm.fastCallCount, 2, "无效轮次应重试一次，随后 done 收尾")
        XCTAssertEqual(events.last, .phase(.completed(summary: "无法标注")), "重试后的 done 应正常完成")
        let messages = brain.memory.buildOpenAIMessages()
        XCTAssertTrue(messages.contains { $0.role == .user && $0.text.contains("[INVALID OUTPUT]") },
                      "重试前应把纠错提示写入记忆")
        XCTAssertEqual(llm.reflectCallCount, 0)
    }

    func testOverlayOnlyTurnsFailInsteadOfCompletingPrematurely() async {
        let llm = MockLlm(fastResponses: [
            "pen 10 10 20 20\n",
            "circle 50 50 20 color=amber\n",
            "caption \"hi\"\n"
        ])
        let (brain, _, executor, _) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "标注一下"))

        XCTAssertEqual(executor.executedCount, 0, "覆盖层指令不应调用执行器")
        XCTAssertEqual(llm.fastCallCount, 3, "连续 3 轮无效输出后应停止")
        XCTAssertFalse(events.phases.contains { if case .completed = $0 { return true }; return false },
                       "只含被忽略指令的轮次绝不能显示为已完成")
        guard case .failed(let message) = events.phases.last else {
            return XCTFail("应以 failed 结束，实际：\(String(describing: events.phases.last))")
        }
        XCTAssertTrue(message.contains("只输出 iOS 不支持的指令"), "失败信息应说明原因，实际：\(message)")
        XCTAssertTrue(events.steps.contains { $0.kind == .error && $0.text.contains("只输出 iOS 不支持的指令") })
        XCTAssertFalse(brain.isRunning)
    }

    func testUnsupportedExecutorOutcomeOnlyTurnsFailInsteadOfCompleting() async {
        let executor = MockExecutor { command in
            if command.verb == .press {
                return ActionOutcome(status: .unsupported, detail: "iOS 不支持按键 back")
            }
            return ActionOutcome(status: .executed, detail: "已执行 \(command.verb.rawValue)")
        }
        let llm = MockLlm(fastResponses: ["press back\n", "press back\n", "press back\n"])
        let (brain, _, mockExecutor, _) = makeBrain(executor: executor, llm: llm)
        let events = await collectEvents(brain.startTask(goal: "返回上一页"))

        XCTAssertEqual(mockExecutor.executedCount, 3, "每轮都会尝试一次 press back")
        XCTAssertEqual(llm.fastCallCount, 3)
        XCTAssertFalse(events.phases.contains { if case .completed = $0 { return true }; return false },
                       "只返回 unsupported 的轮次不能被当作已完成")
        guard case .failed(let message) = events.phases.last else {
            return XCTFail("应以 failed 结束，实际：\(String(describing: events.phases.last))")
        }
        XCTAssertTrue(message.contains("只输出 iOS 不支持的指令"), "实际：\(message)")
    }

    func testWaitOnlyTurnContinuesInsteadOfCompleting() async {
        let llm = MockLlm(fastResponses: ["wait 500\n", "click 100 200\n", "done \"好了\"\n"])
        let (brain, _, executor, _) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "等待加载后点击"))

        XCTAssertEqual(executor.executed.map(\.verb), [.wait, .click], "wait 后应继续循环并执行 click")
        XCTAssertEqual(llm.fastCallCount, 3)
        XCTAssertEqual(llm.reflectCallCount, 0)
        XCTAssertEqual(events.last, .phase(.completed(summary: "好了")), "只有 done 才能收尾，wait 单独出现不应完成")
    }

    // MARK: - 12. 执行器返回 unsupported

    func testUnsupportedOutcomeIsVisibleAndTaskContinues() async {
        let executor = MockExecutor { command in
            if command.verb == .press {
                return ActionOutcome(status: .unsupported, detail: "iOS 不支持按键 back")
            }
            return ActionOutcome(status: .executed, detail: "已执行 \(command.verb.rawValue)")
        }
        let llm = MockLlm(fastResponses: ["press back\n", "done \"好了\"\n"])
        let (brain, _, mockExecutor, _) = makeBrain(executor: executor, llm: llm)
        let events = await collectEvents(brain.startTask(goal: "返回上一页"))

        XCTAssertEqual(mockExecutor.executedCount, 1)
        XCTAssertEqual(mockExecutor.executed.first?.verb, .press)
        XCTAssertEqual(mockExecutor.executed.first?.keys, ["back"])
        XCTAssertTrue(events.steps.contains { $0.kind == .warning && $0.text == "iOS 不支持按键 back" },
                      "unsupported 结果应在步骤日志可见")
        XCTAssertEqual(llm.fastCallCount, 2, "任务应继续到下一轮")
        XCTAssertTrue(events.phases.contains(.completed(summary: "好了")))
        XCTAssertEqual(events.last, .phase(.completed(summary: "好了")))
    }

    // MARK: - 13. type 后紧跟 press enter

    func testTypeThenPressEnterRunsBothInSameTurn() async {
        let llm = MockLlm(fastResponses: ["type \"hello\"\npress enter\n", "done \"已发送\"\n"])
        let (brain, _, executor, _) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "发送 hello"))

        let verbs = executor.executed.map(\.verb)
        XCTAssertEqual(verbs, [.type, .press], "同轮应依次执行 type 与 press")
        XCTAssertEqual(executor.executed.first?.text, "hello")
        XCTAssertEqual(executor.executed.last?.keys, ["enter"])
        let actionSteps = events.steps.filter { $0.kind == .action }.map(\.text)
        XCTAssertEqual(actionSteps, ["type \"hello\"", "press enter"])
        XCTAssertEqual(events.last, .phase(.completed(summary: "已发送")))
        XCTAssertEqual(llm.reflectCallCount, 0, "burstSteps=2 未达到慢校验阈值")
    }

    // MARK: - 14. wait 不计为 UI 变更

    func testWaitDoesNotCountAsUiMutationAndAllowsFollowingClick() async {
        let llm = MockLlm(fastResponses: ["wait 500\nclick 100 200\n", "done \"好了\"\n"])
        let (brain, _, executor, _) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "等待后点击"))

        let verbs = executor.executed.map(\.verb)
        XCTAssertEqual(verbs, [.wait, .click], "wait 经执行器执行后同轮 click 仍应执行")
        XCTAssertEqual(executor.executed.first?.ms, 500)
        XCTAssertEqual(executor.executed.last?.x, 100)
        XCTAssertEqual(executor.executed.last?.y, 200)
        XCTAssertTrue(events.steps.contains { $0.kind == .action && $0.text == "wait 500" })
        XCTAssertTrue(events.steps.contains { $0.kind == .action && $0.text == "click 100 200" })
        XCTAssertEqual(events.last, .phase(.completed(summary: "好了")))
    }

    // MARK: - 额外：clearSession 与重新 startTask

    func testClearSessionStopsRunningTaskAndClearsMemory() async {
        let llm = MockLlm(blockingFast: true)
        let (brain, _, _, _) = makeBrain(llm: llm)
        let stream = brain.startTask(goal: "打开设置")
        let consumer = Task { @MainActor in await collectEvents(stream) }

        var waited = 0
        while llm.fastCallCount == 0 && waited < 200 {
            try? await Task.sleep(nanoseconds: 5_000_000)
            waited += 1
        }
        XCTAssertTrue(brain.isRunning)
        brain.clearSession()
        let events = await consumer.value
        XCTAssertEqual(events.last, .phase(.stopped))
        XCTAssertEqual(brain.memory.turnCount, 0, "clearSession 应清空记忆")
        XCTAssertFalse(brain.isRunning)
    }

    func testStartTaskWhileRunningStopsPreviousTask() async {
        let llm = MockLlm(blockingFast: true)
        let (brain, _, _, _) = makeBrain(llm: llm)
        let firstStream = brain.startTask(goal: "第一个任务")
        let firstConsumer = Task { @MainActor in await collectEvents(firstStream) }

        var waited = 0
        while llm.fastCallCount == 0 && waited < 200 {
            try? await Task.sleep(nanoseconds: 5_000_000)
            waited += 1
        }
        XCTAssertTrue(brain.isRunning)

        let secondStream = brain.startTask(goal: "第二个任务")
        let firstEvents = await firstConsumer.value
        XCTAssertEqual(firstEvents.last, .phase(.stopped), "旧任务应收到 stopped 并结束")
        XCTAssertTrue(brain.isRunning, "新任务应处于运行状态")

        // 清理第二个任务
        brain.stop()
        let secondConsumer = Task { @MainActor in await collectEvents(secondStream) }
        let secondEvents = await secondConsumer.value
        XCTAssertEqual(secondEvents.last, .phase(.stopped))
    }
}
