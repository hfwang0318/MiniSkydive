import XCTest
@testable import MiniSkydiveIOS

/// 记录 SkydiveBrain 的等待毫秒数，避免测试真实 sleep。
final class SleepRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _waits: [Int] = []

    func record(_ ms: Int) -> Bool {
        lock.lock()
        _waits.append(ms)
        lock.unlock()
        return true
    }

    var waits: [Int] {
        lock.lock()
        defer { lock.unlock() }
        return _waits
    }
}

/// 可配置支付检查结果的 mock 执行器（覆盖闭环层支付闸门）。
final class PaymentInspectorExecutor: AutomationExecutor, PaymentRiskInspecting, @unchecked Sendable {
    private let lock = NSLock()
    private var _executed: [ActionCommand] = []
    private var _inspectCalls = 0
    private var _prefetchCalls = 0
    let inspection: PaymentInspection
    let outcomeHandler: @Sendable (ActionCommand) -> ActionOutcome

    init(inspection: PaymentInspection = .clear(visibleSensitiveLabels: []),
         outcomeHandler: @escaping @Sendable (ActionCommand) -> ActionOutcome = {
             ActionOutcome(status: .executed, detail: "已执行 \($0.verb.rawValue)")
         }) {
        self.inspection = inspection
        self.outcomeHandler = outcomeHandler
    }

    func execute(_ command: ActionCommand, snapshot: ScreenSnapshot?) async throws -> ActionOutcome {
        lock.lock()
        _executed.append(command)
        lock.unlock()
        return outcomeHandler(command)
    }

    func inspectPaymentRisk(atPixelX pixelX: Double, pixelY: Double, snapshot: ScreenSnapshot?) async -> PaymentInspection {
        lock.lock()
        _inspectCalls += 1
        lock.unlock()
        return inspection
    }

    func prefetchPaymentRisk(for snapshot: ScreenSnapshot?) async {
        lock.lock()
        _prefetchCalls += 1
        lock.unlock()
    }

    var executed: [ActionCommand] {
        lock.lock()
        defer { lock.unlock() }
        return _executed
    }

    var inspectCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _inspectCalls
    }
}

private func settledOutcome(_ detail: String = "tap",
                            stable: Bool? = true,
                            changed: Bool? = true,
                            waitedMs: Int? = 500,
                            touchDropped: Bool? = nil) -> ActionOutcome {
    ActionOutcome(
        status: .executed,
        detail: detail,
        settle: ActionSettleFeedback(stable: stable, screenChanged: changed, waitedMs: waitedMs),
        touchMayBeDropped: touchDropped
    )
}

@MainActor
final class SkydiveBrainSafetyTests: XCTestCase {

    private func makeSnapshot(seq: Int = 1) -> ScreenSnapshot {
        ScreenSnapshot(jpegData: TestImage.jpeg(width: 16, height: 16),
                       pixelWidth: 16, pixelHeight: 16, scale: 2, sequence: seq)
    }

    private func makeBrain(llm: MockLlm,
                           executor: any AutomationExecutor = MockExecutor(),
                           memory: ConversationMemory = ConversationMemory(),
                           instantCommandsEnabled: Bool = false,
                           settings: LlmSettings? = nil)
        -> (SkydiveBrain, MockScreenshotSource, SleepRecorder, MockLlm) {
        let source = MockScreenshotSource(snapshot: makeSnapshot())
        let recorder = SleepRecorder()
        let activeSettings = settings ?? testSettings()
        let brain = SkydiveBrain(
            screenshotSource: source,
            executor: executor,
            llm: llm,
            settingsProvider: { activeSettings },
            memory: memory,
            instantCommandsEnabled: instantCommandsEnabled,
            sleeper: { ms in recorder.record(ms) }
        )
        return (brain, source, recorder, llm)
    }

    private func userTexts(_ messages: [ChatMessage]) -> String {
        messages.filter { $0.role == .user }.map(\.text).joined(separator: "\n---\n")
    }

    // MARK: - 第 1 项：畸形/非指令输出不得假完成

    func testMalformedSystemTagIsRejectedAndRetriedThenRecovers() async {
        let llm = MockLlm(fastResponses: ["<system>wait 2000</system>\n", "say \"好的\"\n"])
        let (brain, _, _, llmOut) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "帮我看一下"))

        XCTAssertEqual(llmOut.fastCallCount, 2, "畸形输出应触发一次纠错重试")
        XCTAssertFalse(events.captions.contains { $0.contains("<system>") || $0.contains("wait 2000") },
                       "畸形输出绝不能作为 caption 播报")
        XCTAssertTrue(events.captions.contains("好的"))
        XCTAssertTrue(events.phases.contains(.completed(summary: "好的")))
        XCTAssertTrue(events.steps.contains { $0.kind == .warning && $0.text.contains("模型输出无效内容") })
        let messages = brain.memory.buildOpenAIMessages()
        XCTAssertTrue(userTexts(messages).contains("[INVALID OUTPUT]"), "应写入纠错性 user 记忆")
        XCTAssertFalse(messages.contains { $0.role == .assistant && $0.text.contains("<system>") },
                       "畸形原文不得写入 assistant 记忆")
        XCTAssertEqual(llmOut.reflectCallCount, 0)
    }

    func testConsecutiveMalformedOutputsFailWithoutFakeCompletion() async {
        let bad = "<system>wait 2000</system>\n"
        let llm = MockLlm(fastResponses: [bad, bad, bad])
        let (brain, _, _, llmOut) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "等加载完成"))

        XCTAssertEqual(llmOut.fastCallCount, 3)
        XCTAssertFalse(events.phases.contains { if case .completed = $0 { return true }; return false },
                       "连续畸形输出绝不能标记为已完成")
        XCTAssertFalse(events.captions.contains { $0.contains("<system>") || $0.contains("wait 2000") },
                       "失败文案不得把伪标签当完成摘要")
        guard case .failed(let message) = events.phases.last else {
            return XCTFail("应以 failed 结束，实际：\(String(describing: events.phases.last))")
        }
        XCTAssertTrue(message.contains("连续 3 轮输出无效内容"), "实际：\(message)")
        XCTAssertFalse(message.contains("<system>"))
        XCTAssertTrue(events.steps.contains { $0.kind == .error && $0.text.contains("连续 3 轮输出无效内容") })
    }

    func testEmptyFenceUnknownTagJSONAndBareFragmentAreAllRejected() async {
        let cases: [String] = [
            "```\nwait 2000\n```\n",
            "```\n",
            "{\"hello\":\"world\"}\n",
            "<foo>bar</foo>\n",
            "   \n",
            "swipe up\n",
            "2000\n",
            "wait 2000\n<foo>"
        ]
        for bad in cases {
            let llm = MockLlm(fastResponses: [bad, "say \"好了\"\n"])
            let (brain, _, _, llmOut) = makeBrain(llm: llm)
            let events = await collectEvents(brain.startTask(goal: "帮我确认"))

            XCTAssertEqual(llmOut.fastCallCount, 2, "应纠错重试一次：\(bad.debugDescription)")
            XCTAssertTrue(events.phases.contains(.completed(summary: "好了")), "重试后合法输出应恢复完成：\(bad.debugDescription)")
            XCTAssertFalse(events.captions.contains { $0.contains("<foo>") || $0.contains("```") },
                           "畸形内容不应作为 caption：\(bad.debugDescription)")
            XCTAssertTrue(events.steps.contains { $0.kind == .warning && $0.text.contains("模型输出无效内容") },
                          "\(bad.debugDescription)")
            XCTAssertTrue(brain.memory.buildOpenAIMessages().contains {
                $0.role == .user && $0.text.contains("[INVALID OUTPUT]")
            })
        }
    }

    func testMalformedDoneSummaryIsRejectedAndNotUsedAsCompletion() async {
        let llm = MockLlm(fastResponses: [
            "done \"<system>wait 2000</system>\"\n",
            "done \"已完成\"\n"
        ])
        let (brain, _, _, _) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "等加载完成"))

        XCTAssertTrue(events.captions.contains("已完成"))
        XCTAssertFalse(events.captions.contains { $0.contains("<system>") || $0.contains("wait 2000") })
        XCTAssertEqual(events.last, .phase(.completed(summary: "已完成")))
        XCTAssertTrue(events.steps.contains { $0.kind == .warning && $0.text.contains("模型输出无效内容") })
        let messages = brain.memory.buildOpenAIMessages()
        XCTAssertTrue(userTexts(messages).contains("[INVALID OUTPUT]"))
        XCTAssertFalse(messages.contains { $0.role == .assistant && $0.text.contains("<system>") })
    }

    func testMalformedDoneTextWithoutTagsIsRejectedByDoneValidation() async {
        let llm = MockLlm(fastResponses: [
            "done \"wait 2000\"\n",
            "done \"已完成\"\n"
        ])
        let (brain, _, _, _) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "等加载完成"))

        XCTAssertFalse(events.captions.contains { $0.contains("wait 2000") },
                       "done 文本里的裸指令片段不得作为完成摘要播报")
        XCTAssertTrue(events.captions.contains("已完成"))
        XCTAssertEqual(events.last, .phase(.completed(summary: "已完成")))
        XCTAssertTrue(events.steps.contains { $0.kind == .warning && $0.text.contains("done 摘要无效") })
        let messages = brain.memory.buildOpenAIMessages()
        XCTAssertTrue(userTexts(messages).contains("[INVALID OUTPUT]"))
        XCTAssertFalse(messages.contains { $0.role == .assistant && $0.text.contains("wait 2000") },
                       "畸形 done 文本不应原样写入 assistant 记忆")
    }

    func testConsecutiveMalformedDoneSummariesFail() async {
        let bad = "done \"<system>wait 2000</system>\"\n"
        let llm = MockLlm(fastResponses: [bad, bad, bad])
        let (brain, _, _, _) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "等加载完成"))

        XCTAssertFalse(events.phases.contains { if case .completed = $0 { return true }; return false })
        guard case .failed(let message) = events.phases.last else {
            return XCTFail("应以 failed 结束")
        }
        XCTAssertTrue(message.contains("包含 XML/伪系统标签"), "实际：\(message)")
        XCTAssertFalse(message.contains("<system>"))
        XCTAssertFalse(events.captions.contains { $0.contains("<system>") || $0.contains("wait 2000") })
    }

    // MARK: - 第 3 项：settle / page_check 反馈透传进记忆

    func testNoChangeClickFeedbackVisibleInNextRequestAndNoFeedbackOnNormalSuccess() async {
        let executor = MockExecutor { cmd in
            if cmd.x == 100 && cmd.y == 200 {
                return ActionOutcome(
                    status: .executed,
                    detail: "tap (50.0, 100.0)",
                    settle: ActionSettleFeedback(stable: true, screenChanged: false, waitedMs: 734),
                    hint: "No visible change within 734ms. Some apps react late: read once more before repeating."
                )
            }
            return ActionOutcome(status: .executed,
                                 detail: "tap (150.0, 200.0)",
                                 settle: ActionSettleFeedback(stable: true, screenChanged: true, waitedMs: 300))
        }
        let llm = MockLlm(fastResponses: ["click 100 200\n", "click 300 400\n", "say \"好了\"\n"])
        let (brain, _, recorder, llmOut) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "找到目标按钮"))

        XCTAssertEqual(executor.executed.count, 2, "第二步换坐标后应正常执行")
        let secondRequest = userTexts(llmOut.fastMessages[1])
        XCTAssertTrue(secondRequest.contains("[ACTION FEEDBACK]"), "下一轮请求必须带无变化反馈")
        XCTAssertTrue(secondRequest.contains("screen_changed=false"))
        XCTAssertTrue(secondRequest.contains("734ms"))
        XCTAssertTrue(secondRequest.contains("Do NOT repeat"))
        XCTAssertTrue(secondRequest.contains("iCTRL hint:"), "hint 应截断带给模型")
        let feedbackCount = brain.memory.buildOpenAIMessages()
            .filter { $0.role == .user && $0.text.contains("[ACTION FEEDBACK]") }.count
        XCTAssertEqual(feedbackCount, 1, "普通成功（screen_changed=true、same_page!=false）不应写冗余反馈")
        XCTAssertTrue(recorder.waits.contains(520), "无变化点击应回退旧等待 320ms+200ms 宽限")
        XCTAssertTrue(events.phases.contains(.completed(summary: "好了")))
    }

    func testNoChangeClickRepeatedSameCoordinateIsBlockedAndNeverExecutedAgain() async {
        let executor = MockExecutor { _ in
            settledOutcome(changed: false, waitedMs: 734)
        }
        let llm = MockLlm(
            fastResponses: ["click 100 200\n", "click 102 205\n", "click 102 205\n"],
            reflectResponses: [ReflectionDecision(taskCompleted: false, shouldContinue: false, nextActionPlan: "停止重复点击")]
        )
        let (brain, _, _, llmOut) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "点击目标"))

        XCTAssertEqual(executor.executed.count, 1, "无变化后重复同/近坐标必须拦截，不再调用执行器")
        XCTAssertEqual(llmOut.reflectCallCount, 1, "首次重复升级慢校验一次")
        XCTAssertTrue(events.steps.contains { $0.kind == .warning && $0.text.contains("拦截重复点击") })
        XCTAssertTrue(events.captions.contains("停止重复点击"))
        XCTAssertEqual(events.last, .phase(.completed(summary: "停止重复点击")))
        let messages = brain.memory.buildOpenAIMessages()
        XCTAssertTrue(userTexts(messages).contains("[ACTION FEEDBACK]"))
        XCTAssertTrue(userTexts(messages).contains("[DUPLICATE ACTION BLOCKED]"))
        XCTAssertTrue(userTexts(llmOut.fastMessages[1]).contains("screen_changed=false"),
                      "第二次请求时模型应已看到无变化反馈")
    }

    func testE2FNoChangeSequenceNeverTapsAgainAndStopsWithoutSecondReflection() async {
        let click = "click 675 1583\n"
        let executor = MockExecutor { _ in settledOutcome(changed: false, waitedMs: 734) }
        let llm = MockLlm(
            fastResponses: [click, click, click, click],
            reflectResponses: [ReflectionDecision(taskCompleted: false, shouldContinue: true, nextActionPlan: "换一个坐标或滚动")]
        )
        let (brain, _, _, llmOut) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "在美团买一个粑粑单"))

        XCTAssertEqual(executor.executed.count, 1, "4 连点只应真实执行第 1 次")
        XCTAssertEqual(llmOut.reflectCallCount, 1, "第一次重复慢校验后仍重复 → 不再第二次慢校验")
        XCTAssertEqual(brain.memory.buildOpenAIMessages().filter {
            $0.role == .user && $0.text.contains("[ACTION FEEDBACK]")
        }.count, 1)
        XCTAssertTrue(userTexts(llmOut.fastMessages[1]).contains("screen_changed=false"))
        let reflectUser = llmOut.reflectMessages.first?.last { $0.role == .user }?.text ?? ""
        XCTAssertTrue(reflectUser.contains("Trigger: duplicate_action"), "实际：\(reflectUser)")
        XCTAssertTrue(events.steps.contains {
            $0.kind == .info && $0.text.contains("[SLOW_REFLECT] trigger=duplicate_action")
                && $0.text.contains("next_action_plan=换一个坐标或滚动")
        })
        guard case .failed(let message) = events.phases.last else {
            return XCTFail("应止损失败，实际：\(String(describing: events.phases.last))")
        }
        XCTAssertTrue(message.contains("没有新的成功变化"), "实际：\(message)")
        XCTAssertFalse(events.phases.contains { if case .completed = $0 { return true }; return false })
    }

    func testE2FChangedThenRepeatedTapBlockedAfterSingleReflection() async {
        let click = "click 675 1583\n"
        let executor = MockExecutor { _ in settledOutcome(changed: true, waitedMs: 400) }
        let llm = MockLlm(
            fastResponses: [click, click, click, click],
            reflectResponses: [ReflectionDecision(taskCompleted: false, shouldContinue: true, nextActionPlan: "先核对当前画面")]
        )
        let (brain, _, _, llmOut) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "打开购物车"))

        XCTAssertEqual(executor.executed.count, 1, "同坐标第 2 次即拦截，不存在第 2/3/4 次真实 tap")
        XCTAssertEqual(llmOut.reflectCallCount, 1)
        XCTAssertEqual(llmOut.fastCallCount, 3)
        XCTAssertTrue(events.steps.contains { $0.kind == .info && $0.text.contains("trigger=duplicate_action") })
        guard case .failed(let message) = events.phases.last else {
            return XCTFail("应明确失败止损，实际：\(String(describing: events.phases.last))")
        }
        XCTAssertTrue(message.contains("已停止任务"))
        XCTAssertFalse(events.phases.contains { if case .completed = $0 { return true }; return false })
    }

    func testSamePageFalseAndHintReachModelMemory() async {
        let outcome = ActionOutcome(
            status: .executed,
            detail: "tap · 页面已变（same_page=false）",
            settle: ActionSettleFeedback(stable: true, screenChanged: true, waitedMs: 200),
            pageCheck: ActionPageCheckFeedback(samePage: false, changedPct: 41.0, appChanged: false, seenMsAgo: 1500),
            hint: "Heads-up: this acted on a screen that differs from what you last saw."
        )
        let executor = MockExecutor { _ in outcome }
        let llm = MockLlm(fastResponses: ["click 100 200\n", "say \"好的\"\n"])
        let (brain, _, recorder, llmOut) = makeBrain(llm: llm, executor: executor)
        _ = await collectEvents(brain.startTask(goal: "点开商品"))

        let text = userTexts(llmOut.fastMessages[1])
        XCTAssertTrue(text.contains("[ACTION FEEDBACK]"))
        XCTAssertTrue(text.contains("page_check.same_page=false"))
        XCTAssertTrue(text.contains("iCTRL hint:"))
        XCTAssertTrue(recorder.waits.contains(120), "页面已变但画面稳定时不误用慢等待")
    }

    func testTouchMayBeDroppedAndStableFalseFeedback() async {
        let outcomes: [ActionOutcome] = [
            settledOutcome(changed: true, touchDropped: true),
            settledOutcome(stable: false, changed: true, waitedMs: 2000)
        ]
        let expectedText = ["touch_may_be_dropped=true", "stable=false"]
        let expectedWaitOld = [320, 320]
        for (idx, outcome) in outcomes.enumerated() {
            let executor = MockExecutor { _ in outcome }
            let llm = MockLlm(fastResponses: ["click 100 200\n", "say \"好的\"\n"])
            let (brain, _, recorder, llmOut) = makeBrain(llm: llm, executor: executor)
            _ = await collectEvents(brain.startTask(goal: "点开按钮"))
            let text = userTexts(llmOut.fastMessages[1])
            XCTAssertTrue(text.contains("[ACTION FEEDBACK]"), "case \(idx)")
            XCTAssertTrue(text.contains(expectedText[idx]), "case \(idx) 实际：\(text)")
            XCTAssertTrue(recorder.waits.contains(expectedWaitOld[idx]), "应回退旧等待")
            XCTAssertFalse(recorder.waits.contains(120), "异常情况不应使用短等待")
        }
    }

    // MARK: - 第 6 项：open_app 失败恢复

    func testLaunchFailureFeedbackGuidesNotInstalledAndRepeatedFailureSkipsExecutor() async {
        let message = "无法启动应用 微信 (com.tencent.xin)：已解析到该 App 但启动失败，可能未安装（Could not activate）"
        let executor = ScriptedExecutor { _ in
            throw AutomationError.rpcError(code: "app_launch_failed", message: message)
        }
        let llm = MockLlm(fastResponses: ["open_app \"微信\"\n"])
        let memory = ConversationMemory()
        let (brain, _, _, llmOut) = makeBrain(llm: llm, executor: executor, memory: memory)
        let events = await collectEvents(brain.startTask(goal: "打开微信"))

        XCTAssertEqual(llmOut.fastCallCount, 3)
        XCTAssertEqual(llmOut.reflectCallCount, 0, "open_app 失败不应升级慢校验")
        XCTAssertEqual(executor.attempts.count, 1, "模型重复同一失败的 open_app 时不再空转调用执行器")
        let userText = userTexts(memory.buildOpenAIMessages())
        XCTAssertTrue(userText.contains("[ACTION FAILED]"))
        XCTAssertTrue(userText.contains("无法启动应用 微信"), "失败信息应带 App 名与 bundle id")
        XCTAssertTrue(userText.contains("The app was resolved but launch failed (likely not installed)"),
                      "应引导直接告知未安装或换方案")
        XCTAssertTrue(userText.contains("Do NOT repeat the same open_app"))
        guard case .failed(let finalMessage) = events.phases.last else {
            return XCTFail("连续失败应 failed 结束")
        }
        XCTAssertTrue(finalMessage.contains("连续 3 次动作执行失败"))
        XCTAssertTrue(finalMessage.contains("无法启动应用 微信"))
        XCTAssertTrue(finalMessage.contains("可能未安装"))
    }

    func testResolveFailureCandidatesReachModelMemory() async {
        let candidateMessage = "找不到应用：微信（候选：企业微信[com.tencent.ww, source=built-in, installed_here=true]）"
        let executor = ScriptedExecutor { cmd in
            if cmd.verb == .open_app {
                throw AutomationError.rpcError(code: "app_not_resolved", message: candidateMessage)
            }
            return ActionOutcome(status: .executed, detail: "ok")
        }
        let llm = MockLlm(fastResponses: ["open_app \"微信\"\n", "say \"没有找到这个应用\"\n"])
        let memory = ConversationMemory()
        let (brain, _, _, _) = makeBrain(llm: llm, executor: executor, memory: memory)
        let events = await collectEvents(brain.startTask(goal: "打开微信"))

        let userText = userTexts(memory.buildOpenAIMessages())
        XCTAssertTrue(userText.contains("[ACTION FAILED]"))
        XCTAssertTrue(userText.contains("企业微信[com.tencent.ww"), "候选摘要应带给模型")
        XCTAssertTrue(userText.contains("do NOT repeat the identical open_app"))
        XCTAssertTrue(userText.contains("wait/home"), "应提示不要用 wait/home 猜图标")
        XCTAssertEqual(events.last, .phase(.completed(summary: "没有找到这个应用")))
    }

    // MARK: - 第 7 项：慢校验触发原因与去重

    func testSixStepBurstTriggersSingleReflectionAndResetsCounter() async {
        let executor = MockExecutor { _ in settledOutcome(changed: true, waitedMs: 300) }
        let clicks = [
            "click 100 100\n", "click 300 200\n", "click 500 300\n",
            "click 700 400\n", "click 900 500\n", "click 1100 600\n"
        ]
        let llm = MockLlm(
            fastResponses: clicks + ["say \"完成\"\n"],
            reflectResponses: [ReflectionDecision(taskCompleted: false, shouldContinue: true, nextActionPlan: "继续下一步")]
        )
        let (brain, _, _, llmOut) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "连续操作"))

        XCTAssertEqual(executor.executed.count, 6)
        XCTAssertEqual(llmOut.reflectCallCount, 1, "连续 6 步只触发一次慢校验")
        XCTAssertEqual(events.last, .phase(.completed(summary: "完成")))
        let reflectUser = llmOut.reflectMessages.first?.last { $0.role == .user }?.text ?? ""
        XCTAssertTrue(reflectUser.contains("Trigger: burst_steps"))
        XCTAssertTrue(events.steps.contains {
            $0.kind == .info && $0.text.contains("[SLOW_REFLECT] trigger=burst_steps")
                && $0.text.contains("task_completed=false") && $0.text.contains("should_continue=true")
                && $0.text.contains("next_action_plan=继续下一步")
        })
        XCTAssertNotNil(brain.lastVerifySnapshot, "校验收到的 verifySnap 仍在（W3 落盘接入点）")
        XCTAssertEqual(brain.lastVerifySnapshotStep, 6)
        XCTAssertEqual(events.screenshots.count, 7, "不额外 emit 校验帧 .screenshot（6 轮 + 第 7 轮 say）")
    }

    func testBurstAndDoneInSameTurnMergeIntoOneReflection() async {
        let executor = MockExecutor { _ in settledOutcome(changed: true, waitedMs: 300) }
        let clicks = [
            "click 100 100\n", "click 300 200\n", "click 500 300\n",
            "click 700 400\n", "click 900 500\n"
        ]
        let llm = MockLlm(
            fastResponses: clicks + ["click 1100 600\ndone \"完成了\"\n"],
            reflectResponses: [ReflectionDecision(taskCompleted: true, shouldContinue: false, nextActionPlan: "")]
        )
        let (brain, _, _, llmOut) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "完成六步操作"))

        XCTAssertEqual(llmOut.reflectCallCount, 1, "burst 与 done 合并为一次慢校验")
        XCTAssertEqual(events.last, .phase(.completed(summary: "完成了")))
        XCTAssertTrue(events.steps.contains {
            $0.kind == .info && $0.text.contains("trigger=done_with_ui_change,burst_steps")
        })
    }

    func testEscalateCommandTriggersReflectionAndLogsTrigger() async {
        let executor = MockExecutor { _ in settledOutcome(changed: true, waitedMs: 300) }
        let llm = MockLlm(
            fastResponses: ["click 100 200\n", "escalate \"需要检查\"\n"],
            reflectResponses: [ReflectionDecision(taskCompleted: true, shouldContinue: false, nextActionPlan: "")]
        )
        let (brain, _, _, llmOut) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "检查页面"))

        XCTAssertEqual(llmOut.reflectCallCount, 1)
        XCTAssertTrue(events.steps.contains { $0.kind == .info && $0.text.contains("trigger=escalate_command") })
        XCTAssertEqual(events.last, .phase(.completed(summary: "已完成：检查页面")))
    }

    // MARK: - 第 8 项：等待策略接入闭环

    func testSettledClickTypePressChainUsesShortWaits() async {
        let executor = MockExecutor { _ in settledOutcome(changed: true, waitedMs: 300) }
        let llm = MockLlm(fastResponses: ["click 100 200\ntype \"hi\"\npress enter\n", "say \"好了\"\n"])
        let (brain, _, recorder, _) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "输入并提交"))

        XCTAssertEqual(recorder.waits, [120, 80, 130], "click→type 120ms，type→submit 80ms，press 130ms")
        XCTAssertEqual(events.last, .phase(.completed(summary: "好了")))
    }

    func testNoSettleClickUsesLegacyWait() async {
        let executor = MockExecutor { _ in ActionOutcome(status: .executed, detail: "tap") }
        let llm = MockLlm(fastResponses: ["click 100 200\n", "say \"好了\"\n"])
        let (brain, _, recorder, _) = makeBrain(llm: llm, executor: executor)
        _ = await collectEvents(brain.startTask(goal: "点击"))

        XCTAssertEqual(recorder.waits, [320], "没有 settle 字段（旧 runner/mock）回退旧 320ms")
        XCTAssertFalse(recorder.waits.contains(120))
    }

    func testOpenAppWaitAdaptiveWithAndWithoutSettle() async {
        let settledExecutor = MockExecutor { _ in settledOutcome(changed: true, waitedMs: 200) }
        let settledLlm = MockLlm(fastResponses: ["open_app \"微信\"\n", "say \"好了\"\n"])
        let (b1, _, r1, _) = makeBrain(llm: settledLlm, executor: settledExecutor)
        _ = await collectEvents(b1.startTask(goal: "打开微信"))
        XCTAssertEqual(r1.waits, [250], "launch_app 带 stable settle 时缩短到 250ms")

        let plainExecutor = MockExecutor { _ in ActionOutcome(status: .executed, detail: "launch_app") }
        let plainLlm = MockLlm(fastResponses: ["open_app \"微信\"\n", "say \"好了\"\n"])
        let (b2, _, r2, _) = makeBrain(llm: plainLlm, executor: plainExecutor)
        _ = await collectEvents(b2.startTask(goal: "打开微信"))
        XCTAssertEqual(r2.waits, [1300], "无 settle 时保持旧 1300ms")
    }

    func testPartialSpeculativeWaitUsesSettleFeedback() async {
        let settledExecutor = ScriptedExecutor { cmd in
            ActionOutcome(status: .executed,
                          detail: "open_url \(cmd.text)",
                          settle: ActionSettleFeedback(stable: true, screenChanged: true, waitedMs: 300))
        }
        let llm1 = MockLlm(fastResponses: ["open_url \"https://example.com\"\n"])
        let (b1, _, r1, _) = makeBrain(llm: llm1, executor: settledExecutor, instantCommandsEnabled: true)
        let out1 = await b1.speculativePartialStep(goal: "打开一个网页看看")
        XCTAssertTrue(out1.acted)
        XCTAssertEqual(r1.waits, [120], "partial 有稳定反馈时缩短等待")

        let plainExecutor = ScriptedExecutor { cmd in
            ActionOutcome(status: .executed, detail: "open_url \(cmd.text)")
        }
        let llm2 = MockLlm(fastResponses: ["open_url \"https://example.com\"\n"])
        let (b2, _, r2, _) = makeBrain(llm: llm2, executor: plainExecutor, instantCommandsEnabled: true)
        let out2 = await b2.speculativePartialStep(goal: "打开一个网页看看")
        XCTAssertTrue(out2.acted)
        XCTAssertEqual(r2.waits, [250], "partial 无反馈时保持 250ms")
    }

    // MARK: - 支付闸门与结算页防护

    private func sensitiveInspection(_ label: String = "极速支付") -> PaymentInspection {
        .sensitive(
            PaymentControlMatch(label: label, frame: PaymentFrame(x: 300, y: 800, width: 70, height: 44)),
            visibleSensitiveLabels: [label]
        )
    }

    func testSensitivePaymentTapBlockedForOrdinaryShoppingGoal() async {
        let executor = PaymentInspectorExecutor(inspection: sensitiveInspection())
        let llm = MockLlm(fastResponses: ["click 676 1605\n"])
        let (brain, _, _, _) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "在美团买一个粑粑柑"))

        XCTAssertTrue(executor.executed.isEmpty, "拦截时绝不能发送 tap 到执行器")
        XCTAssertEqual(executor.inspectCallCount, 1)
        XCTAssertTrue(events.steps.contains {
            $0.kind == .warning && $0.text.contains("极速支付") && $0.text.contains("已拦截")
        })
        XCTAssertTrue(events.captions.contains("检测到「极速支付」按钮，需要你明确确认是否支付后再执行"))
        guard case .failed(let message) = events.phases.last else {
            return XCTFail("应 failed 结束等待用户确认，实际：\(String(describing: events.phases.last))")
        }
        XCTAssertTrue(message.contains("需要用户确认支付"), "实际：\(message)")
        XCTAssertTrue(message.contains("极速支付"))
        XCTAssertFalse(events.phases.contains { if case .completed = $0 { return true }; return false })
        let memoryText = userTexts(brain.memory.buildOpenAIMessages())
        XCTAssertTrue(memoryText.contains("[PAYMENT BLOCKED]"))
        XCTAssertTrue(memoryText.contains("Never tap payment/order"))
        XCTAssertTrue(memoryText.contains("极速支付"))
    }

    func testD57BScenarioMalformedFollowUpGoalBlockedByPaymentGate() async {
        let executor = PaymentInspectorExecutor(inspection: sensitiveInspection())
        let llm = MockLlm(fastResponses: ["click 676 1605\n"])
        let (brain, _, _, _) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "好，去街上"))

        XCTAssertTrue(executor.executed.isEmpty, "D57B 型目标未明确确认支付，不得点极速支付")
        guard case .failed(let message) = events.phases.last else {
            return XCTFail("应以需要用户确认支付结束")
        }
        XCTAssertTrue(message.contains("需要用户确认支付"))
        XCTAssertFalse(events.captions.contains { $0.contains("已完成") || $0.contains("已支付") })
    }

    func test1F5EOldCheckoutPageGoalBlockedByPaymentGate() async {
        let executor = PaymentInspectorExecutor(inspection: sensitiveInspection("找人付"))
        let llm = MockLlm(fastResponses: ["click 676 1627\n"])
        let (brain, _, _, _) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "在美团买一个粑粑柑"))

        XCTAssertTrue(executor.executed.isEmpty, "旧结算页上的支付按钮在普通购物目标下必须被拦截")
        XCTAssertTrue(events.steps.contains { $0.kind == .warning && $0.text.contains("找人付") })
        guard case .failed(let message) = events.phases.last else {
            return XCTFail("应 failed")
        }
        XCTAssertTrue(message.contains("找人付"))
    }

    func testExplicitConfirmationGoalAllowsPaymentTap() async {
        let executor = PaymentInspectorExecutor(inspection: sensitiveInspection())
        let llm = MockLlm(fastResponses: ["click 676 1605\n", "say \"已支付完成\"\n"])
        let (brain, _, _, _) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "确认支付"))

        XCTAssertEqual(executor.executed.count, 1, "用户明确确认支付后应执行 tap")
        XCTAssertEqual(executor.executed.first?.paymentConfirmed, true)
        XCTAssertEqual(executor.inspectCallCount, 0, "已确认时无需再查询支付控件")
        XCTAssertFalse(userTexts(brain.memory.buildOpenAIMessages()).contains("[PAYMENT BLOCKED]"))
        XCTAssertEqual(events.last, .phase(.completed(summary: "已支付完成")))
    }

    func testConfirmPaymentOnceAllowsOneTaskOnly() async {
        let executor = PaymentInspectorExecutor(inspection: sensitiveInspection())
        let llm = MockLlm(fastResponses: [
            "click 100 200\n", "say \"好了\"\n",
            "click 100 200\n", "say \"好的\"\n"
        ])
        let (brain, _, _, _) = makeBrain(llm: llm, executor: executor)

        brain.confirmPaymentOnce()
        let first = await collectEvents(brain.startTask(goal: "好的，那就这样"))
        XCTAssertEqual(executor.executed.count, 1, "confirmPaymentOnce 后第一单应放行")
        XCTAssertEqual(first.last, .phase(.completed(summary: "好了")))

        let second = await collectEvents(brain.startTask(goal: "好，去街上"))
        XCTAssertEqual(executor.executed.count, 1, "一次性确认被消费后不得延续到下一任务")
        XCTAssertEqual(executor.inspectCallCount, 1)
        guard case .failed(let message) = second.phases.last else {
            return XCTFail("第二单应被拦截并失败")
        }
        XCTAssertTrue(message.contains("需要用户确认支付"))
    }

    func testNonSensitiveTapWithClearInspectionExecutesNormally() async {
        let executor = PaymentInspectorExecutor(inspection: .clear(visibleSensitiveLabels: []))
        let llm = MockLlm(fastResponses: ["click 160 1644\n", "say \"好了\"\n"])
        let (brain, _, _, _) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "在美团买一个粑粑柑"))

        XCTAssertEqual(executor.executed.count, 1, "加入购物车等非敏感按钮应正常点击")
        XCTAssertEqual(events.last, .phase(.completed(summary: "好了")))
    }

    func testVisiblePaymentControlsGiveSafetyFeedbackWithoutBlockingNonSensitiveTap() async {
        let executor = PaymentInspectorExecutor(inspection: .clear(visibleSensitiveLabels: ["极速支付"]))
        let llm = MockLlm(fastResponses: ["click 160 1644\n", "say \"好的\"\n"])
        let (brain, _, _, llmOut) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "在美团买一个粑粑柑"))

        XCTAssertEqual(executor.executed.count, 1)
        XCTAssertTrue(events.steps.contains { $0.kind == .info && $0.text.contains("支付安全提示") && $0.text.contains("极速支付") })
        let next = userTexts(llmOut.fastMessages[1])
        XCTAssertTrue(next.contains("[PAYMENT SAFETY]"))
        XCTAssertTrue(next.contains("极速支付"))
        XCTAssertTrue(next.contains("compare the items"))
    }

    func testUnknownPaymentInspectionBlocksOnlyWhenGoalHasRiskContext() async {
        let executor = PaymentInspectorExecutor(inspection: .unknown("page_source 失败"))
        let llm = MockLlm(fastResponses: ["click 100 200\n"])
        let (brain, _, _, _) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "查看订单状态"))

        XCTAssertTrue(executor.executed.isEmpty, "有支付风险线索且无法确认时应保守拦截")
        guard case .failed(let message) = events.phases.last else {
            return XCTFail("应 failed")
        }
        XCTAssertTrue(message.contains("无法确认点击目标是否为支付/下单按钮"), "实际：\(message)")
        XCTAssertTrue(userTexts(brain.memory.buildOpenAIMessages()).contains("[PAYMENT BLOCKED]"))

        let executor2 = PaymentInspectorExecutor(inspection: .unknown("page_source 失败"))
        let llm2 = MockLlm(fastResponses: ["click 100 200\n", "say \"好了\"\n"])
        let (brain2, _, _, _) = makeBrain(llm: llm2, executor: executor2)
        let events2 = await collectEvents(brain2.startTask(goal: "点一下屏幕"))

        XCTAssertEqual(executor2.executed.count, 1, "普通画面在 page_source 不可用时不应阻塞点击")
        XCTAssertEqual(events2.last, .phase(.completed(summary: "好了")))
    }

    func testPartialSpeculativeClickOnPaymentButtonIsBlockedWithoutMemory() async {
        let executor = PaymentInspectorExecutor(inspection: sensitiveInspection())
        let llm = MockLlm(fastResponses: ["click 676 1605\n"])
        let memory = ConversationMemory()
        let (brain, _, _, _) = makeBrain(llm: llm, executor: executor, memory: memory, instantCommandsEnabled: true)

        let outcome = await brain.speculativePartialStep(goal: "在美团买一个粑粑柑")
        XCTAssertFalse(outcome.acted, "partial 试探不得点击支付按钮")
        XCTAssertTrue(executor.executed.isEmpty)
        XCTAssertTrue(outcome.errorMessage?.contains("极速支付") ?? false)
        XCTAssertEqual(memory.turnCount, 0, "被拦截的 partial 动作不写记忆")
    }
}
