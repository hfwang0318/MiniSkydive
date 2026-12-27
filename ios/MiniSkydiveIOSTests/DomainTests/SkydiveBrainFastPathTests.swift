import XCTest
@testable import MiniSkydiveIOS

/// 可选择性抛错 / 记录动作的执行器，用于验证开放 App 快路径的失败回退与成功收尾。
final class ScriptedExecutor: AutomationExecutor, @unchecked Sendable {
    private let lock = NSLock()
    private var _attempts: [ActionCommand] = []
    private var _executed: [ActionCommand] = []
    private let handler: @Sendable (ActionCommand) throws -> ActionOutcome

    init(handler: @escaping @Sendable (ActionCommand) throws -> ActionOutcome) {
        self.handler = handler
    }

    func execute(_ command: ActionCommand, snapshot: ScreenSnapshot?) async throws -> ActionOutcome {
        lock.lock()
        _attempts.append(command)
        lock.unlock()
        let outcome = try handler(command)
        if outcome.status == .executed {
            lock.lock()
            _executed.append(command)
            lock.unlock()
        }
        return outcome
    }

    var attempts: [ActionCommand] {
        lock.lock(); defer { lock.unlock() }; return _attempts
    }

    var executed: [ActionCommand] {
        lock.lock(); defer { lock.unlock() }; return _executed
    }
}

@MainActor
final class SkydiveBrainFastPathTests: XCTestCase {

    private func makeSnapshot() -> ScreenSnapshot {
        ScreenSnapshot(jpegData: TestImage.jpeg(width: 16, height: 16),
                       pixelWidth: 16, pixelHeight: 16, scale: 2, sequence: 1)
    }

    private func makeBrain(llm: MockLlm,
                           executor: (any AutomationExecutor)? = nil,
                           snapshot: ScreenSnapshot? = nil,
                           instantCommandsEnabled: Bool = false,
                           memory: ConversationMemory = ConversationMemory())
        -> (SkydiveBrain, MockScreenshotSource, any AutomationExecutor) {
        let source = MockScreenshotSource(snapshot: snapshot ?? makeSnapshot())
        let activeExecutor: any AutomationExecutor = executor ?? MockExecutor()
        let brain = SkydiveBrain(
            screenshotSource: source,
            executor: activeExecutor,
            llm: llm,
            settingsProvider: { testSettings() },
            memory: memory,
            instantCommandsEnabled: instantCommandsEnabled
        )
        return (brain, source, activeExecutor)
    }

    // MARK: - 快速模型 open_app 成功且不进入慢校验

    func testOpenAppThenDoneCompletesWithoutSlowReflection() async {
        let llm = MockLlm(fastResponses: ["open_app \"备忘录\"\n", "done \"已打开备忘录\"\n"])
        let executor = ScriptedExecutor { cmd in
            ActionOutcome(status: .executed, detail: "launch_app 备忘录 (com.apple.mobilenotes) \(cmd.verb.rawValue)")
        }
        let (brain, _, scripted) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "打开备忘录"))

        let exec = scripted as? ScriptedExecutor
        XCTAssertEqual(exec?.executed.count, 1, "应执行一次 open_app")
        XCTAssertEqual(exec?.executed.first?.verb, .open_app)
        XCTAssertEqual(exec?.executed.first?.text, "备忘录", "中文应用名应原样传入执行器")
        XCTAssertEqual(llm.fastCallCount, 2)
        XCTAssertEqual(llm.reflectCallCount, 0, "打开 App 成功不应进入慢校验（慢思考）")
        XCTAssertFalse(events.phases.contains { if case .reflecting = $0 { return true }; return false })
        XCTAssertEqual(events.last, .phase(.completed(summary: "已打开备忘录")))
        XCTAssertTrue(events.captions.contains("已打开备忘录"))
    }

    /// 复现根因之一：模型在 open_app 同一轮附带了 done 时，旧逻辑会强制走 SLOW_REFLECT 慢校验。
    func testOpenAppWithDoneInSameTurnCompletesWithoutSlowReflection() async {
        let llm = MockLlm(fastResponses: ["open_app \"微信\"\ndone \"已打开微信\"\n"])
        let executor = ScriptedExecutor { _ in
            ActionOutcome(status: .executed, detail: "launch_app 微信 (com.tencent.xin)")
        }
        let (brain, _, _) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "打开微信"))

        XCTAssertEqual(llm.fastCallCount, 1)
        XCTAssertEqual(llm.reflectCallCount, 0, "open_app + done 同轮也应直接完成，不做慢校验")
        XCTAssertFalse(events.phases.contains { if case .reflecting = $0 { return true }; return false })
        XCTAssertEqual(events.last, .phase(.completed(summary: "已打开微信")))
    }

    /// 普通点击 + done 仍保留慢校验（不破坏原有行为）。
    func testClickWithDoneStillTriggersSlowReflection() async {
        let llm = MockLlm(
            fastResponses: ["click 100 200\ndone \"完成了\"\n"],
            reflectResponses: [ReflectionDecision(taskCompleted: true, shouldContinue: false, nextActionPlan: "")]
        )
        let (brain, _, _) = makeBrain(llm: llm)
        let events = await collectEvents(brain.startTask(goal: "打开设置"))

        XCTAssertEqual(llm.reflectCallCount, 1, "点击类动作 + done 仍需慢校验")
        XCTAssertEqual(events.last, .phase(.completed(summary: "完成了")))
    }

    // MARK: - resolve_app 失败：不再误判成功、不进入慢校验、反馈给模型

    /// 复现根因之二：旧逻辑把执行器抛错（如 resolve_app 找不到应用）当成已执行成功，
    /// 下一轮模型重复 open_app 时被当成“重复启动”升级慢校验。
    /// 修复后应把失败原因写回记忆，模型换一种方式即可继续，全程不触发慢校验。
    func testOpenAppFailureIsReportedToModelInsteadOfEscalatingToSlowReflection() async {
        let llm = MockLlm(fastResponses: [
            "open_app \"备忘录\"\n",
            "open_url \"App-Prefs:root\"\ndone \"已打开设置\"\n"
        ])
        let executor = ScriptedExecutor { cmd in
            if cmd.verb == .open_app {
                throw AutomationError.rpcError(code: "app_not_resolved", message: "找不到应用：备忘录")
            }
            return ActionOutcome(status: .executed, detail: "open_url App-Prefs:root")
        }
        let memory = ConversationMemory()
        let (brain, _, _) = makeBrain(llm: llm, executor: executor, memory: memory)
        let events = await collectEvents(brain.startTask(goal: "打开备忘录"))

        XCTAssertEqual(llm.fastCallCount, 2)
        XCTAssertEqual(llm.reflectCallCount, 0, "执行失败不应升级慢校验，应反馈给模型换方式")
        XCTAssertTrue(events.steps.contains { $0.kind == .error && $0.text.contains("执行失败：open_app \"备忘录\"") })
        XCTAssertTrue(events.steps.contains { $0.kind == .warning && $0.text.contains("动作执行失败") })
        XCTAssertEqual(events.last, .phase(.completed(summary: "已打开设置")))
        let messages = memory.buildOpenAIMessages()
        XCTAssertTrue(messages.contains { $0.role == .user && $0.text.contains("[ACTION FAILED]") && $0.text.contains("找不到应用：备忘录") },
                      "失败原因应写回记忆，帮助模型换一种方式")
        XCTAssertTrue(messages.contains { $0.role == .assistant && $0.text.contains("open_url \"App-Prefs:root\"") },
                      "模型应在收到失败反馈后改用 open_url")
    }

    func testRepeatedOpenAppFailureFailsClearlyWithoutSlowReflection() async {
        let llm = MockLlm(fastResponses: ["open_app \"不存在的应用\"\n"])
        let executor = ScriptedExecutor { _ in
            throw AutomationError.rpcError(code: "app_not_resolved", message: "找不到应用：不存在的应用")
        }
        let (brain, _, _) = makeBrain(llm: llm, executor: executor)
        let events = await collectEvents(brain.startTask(goal: "打开不存在的应用"))

        XCTAssertEqual(llm.fastCallCount, 3, "连续 3 轮执行失败后停止")
        XCTAssertEqual(llm.reflectCallCount, 0, "不应把查找失败变成慢思考")
        XCTAssertFalse(events.phases.contains { if case .completed = $0 { return true }; return false })
        guard case .failed(let message) = events.phases.last else {
            return XCTFail("应以 failed 清晰报错结束，实际：\(String(describing: events.phases.last))")
        }
        XCTAssertTrue(message.contains("连续 3 次动作执行失败"), "实际：\(message)")
        XCTAssertTrue(message.contains("找不到应用：不存在的应用"), "应包含清晰原因，实际：\(message)")
        XCTAssertTrue(events.captions.contains { $0.contains("连续 3 次动作执行失败") })
    }

    // MARK: - 零模型即时快路径

    func testInstantOpenAppExecutesWithoutModelOrScreenshot() async {
        let llm = MockLlm(fastResponses: ["click 1 2\n"])
        let executor = ScriptedExecutor { _ in
            ActionOutcome(status: .executed, detail: "launch_app 备忘录 (com.apple.mobilenotes)")
        }
        let (brain, source, _) = makeBrain(llm: llm, executor: executor, instantCommandsEnabled: true)
        let events = await collectEvents(brain.startTask(goal: "打开备忘录"))

        let scripted = executor as! ScriptedExecutor
        XCTAssertEqual(llm.fastCallCount, 0, "即时快路径不应调用快速模型")
        XCTAssertEqual(llm.reflectCallCount, 0, "即时快路径不应进入慢校验")
        XCTAssertEqual(source.captureCount, 0, "即时快路径无需截图")
        XCTAssertEqual(scripted.executed.count, 1)
        XCTAssertEqual(scripted.executed.first?.verb, .open_app)
        XCTAssertEqual(scripted.executed.first?.text, "备忘录")
        XCTAssertEqual(events.last, .phase(.completed(summary: "已打开备忘录")))
        XCTAssertTrue(events.captions.contains("已打开备忘录"), "应立即给出完成字幕")
        XCTAssertFalse(events.steps.contains { $0.kind == .model }, "不应出现模型指令步骤")
        XCTAssertTrue(events.steps.contains { $0.kind == .info && $0.text.contains("即时快路径") })
        XCTAssertTrue(events.steps.contains { $0.kind == .action && $0.text == "open_app \"备忘录\"" })
        XCTAssertTrue(events.steps.contains { $0.kind == .result && $0.text.contains("com.apple.mobilenotes") })
        XCTAssertFalse(brain.isRunning)
    }

    func testInstantOpenSettingsAndSimpleCommandsRunWithoutModel() async {
        let cases: [(goal: String, verb: ActionCommand.Verb, check: (ActionCommand) -> Bool, summary: String)] = [
            ("打开设置", .open_url, { $0.text == "App-Prefs:root" }, "已打开设置"),
            ("回到桌面", .press, { $0.keys == ["home"] }, "已回到桌面"),
            ("锁屏", .press, { $0.keys == ["lock"] }, "已锁屏"),
            ("等待2秒", .wait, { $0.ms == 2000 }, "已等待 2000 毫秒"),
            ("打开 https://example.com", .open_url, { $0.text == "https://example.com" }, "已打开网页")
        ]
        for c in cases {
            let llm = MockLlm(fastResponses: ["click 1 2\n"])
            let executor = ScriptedExecutor { _ in ActionOutcome(status: .executed, detail: "ok") }
            let (brain, source, _) = makeBrain(llm: llm, executor: executor, instantCommandsEnabled: true)
            let events = await collectEvents(brain.startTask(goal: c.goal))

            let scripted = executor as! ScriptedExecutor
            XCTAssertEqual(llm.fastCallCount, 0, "\(c.goal) 不应调用模型")
            XCTAssertEqual(llm.reflectCallCount, 0, "\(c.goal) 不应进入慢校验")
            XCTAssertEqual(source.captureCount, 0, "\(c.goal) 无需截图")
            XCTAssertEqual(scripted.executed.count, 1, "\(c.goal) 应执行一次")
            XCTAssertEqual(scripted.executed.first?.verb, c.verb, "\(c.goal) 动作类型")
            XCTAssertTrue(scripted.executed.first.map(c.check) ?? false, "\(c.goal) 动作参数不对：\(String(describing: scripted.executed.first))")
            XCTAssertEqual(events.last, .phase(.completed(summary: c.summary)), "\(c.goal) 完成摘要")
        }
    }

    func testInstantOpenAppFailureFallsBackToModelFlow() async {
        let llm = MockLlm(fastResponses: ["say \"没有找到这个应用\"\n"])
        let executor = ScriptedExecutor { cmd in
            if cmd.verb == .open_app {
                throw AutomationError.rpcError(code: "app_not_resolved", message: "找不到应用：不存在的应用")
            }
            return ActionOutcome(status: .executed, detail: "ok")
        }
        let memory = ConversationMemory()
        let (brain, source, _) = makeBrain(llm: llm, executor: executor, instantCommandsEnabled: true, memory: memory)
        let events = await collectEvents(brain.startTask(goal: "打开不存在的应用"))

        XCTAssertEqual(llm.fastCallCount, 1, "即时解析失败应回落到模型流程")
        XCTAssertEqual(llm.reflectCallCount, 0)
        XCTAssertGreaterThanOrEqual(source.captureCount, 1, "回落模型流程后需要截图")
        XCTAssertTrue(events.steps.contains { $0.kind == .warning && $0.text.contains("即时执行失败") })
        XCTAssertEqual(events.last, .phase(.completed(summary: "没有找到这个应用")))
        let messages = memory.buildOpenAIMessages()
        XCTAssertTrue(messages.contains { $0.role == .user && $0.text.contains("[INSTANT ACTION FAILED]") && $0.text.contains("找不到应用") })
    }

    func testInstantPathSkipsComplexGoals() async {
        let llm = MockLlm(fastResponses: ["done \"完成\"\n"])
        let executor = ScriptedExecutor { _ in ActionOutcome(status: .executed, detail: "ok") }
        let (brain, source, _) = makeBrain(llm: llm, executor: executor, instantCommandsEnabled: true)
        let events = await collectEvents(brain.startTask(goal: "打开设置并查看 Wi-Fi"))

        let scripted = executor as! ScriptedExecutor
        XCTAssertEqual(llm.fastCallCount, 1, "复合指令应交给模型，不走即时快路径")
        XCTAssertEqual(scripted.attempts.count, 0, "即时快路径不应执行动作")
        XCTAssertGreaterThanOrEqual(source.captureCount, 1)
        XCTAssertEqual(events.last, .phase(.completed(summary: "完成")))
    }

    func testInstantOpenAppIgnoredOutcomeFallsBackToModelFlow() async {
        let llm = MockLlm(fastResponses: ["done \"交给模型处理了\"\n"])
        let executor = ScriptedExecutor { _ in
            ActionOutcome(status: .ignored, detail: "未匹配到可信应用")
        }
        let (brain, _, _) = makeBrain(llm: llm, executor: executor, instantCommandsEnabled: true)
        let events = await collectEvents(brain.startTask(goal: "打开不存在的应用"))

        XCTAssertEqual(llm.fastCallCount, 1, "非 executed 结果应回落模型流程")
        XCTAssertTrue(events.steps.contains { $0.kind == .warning && $0.text.contains("未匹配到可信应用") })
        XCTAssertEqual(events.last, .phase(.completed(summary: "交给模型处理了")))
    }

    // MARK: - partial 抢先执行：快模型安全试探（对齐 macOS early_partial）

    func testSpeculativePartialExecutesSafeActionAndCommitsMemory() async {
        let llm = MockLlm(fastResponses: ["open_url \"App-Prefs:root\"\n"])
        let executor = ScriptedExecutor { cmd in
            ActionOutcome(status: .executed, detail: "open_url \(cmd.text)")
        }
        let memory = ConversationMemory()
        let (brain, source, _) = makeBrain(
            llm: llm,
            executor: executor,
            instantCommandsEnabled: true,
            memory: memory
        )

        let outcome = await brain.speculativePartialStep(goal: "打开设置里的蓝牙")
        let scripted = executor as! ScriptedExecutor
        XCTAssertTrue(outcome.acted)
        XCTAssertEqual(outcome.command?.verb, .open_url)
        XCTAssertEqual(scripted.executed.count, 1)
        XCTAssertEqual(scripted.executed.first?.text, "App-Prefs:root")
        XCTAssertEqual(llm.fastCallCount, 1, "partial 试探走快模型档")
        XCTAssertEqual(llm.reflectCallCount, 0, "partial 试探不进入慢规划")
        XCTAssertGreaterThanOrEqual(source.captureCount, 1)
        XCTAssertFalse(brain.isRunning, "试探不占用任务运行态")

        let prompt = llm.fastMessages[0].last?.text ?? ""
        XCTAssertTrue(prompt.contains("[MODE: FAST_ACTION]"))
        XCTAssertTrue(prompt.contains("Trigger: partial_speech"))
        XCTAssertTrue(prompt.contains("打开设置里的蓝牙"))
        XCTAssertNotNil(llm.fastMessages[0].last?.imageJPEGBase64)

        let turns = memory.buildOpenAIMessages()
        XCTAssertTrue(turns.contains { $0.role == .user && $0.text.contains("Trigger: partial_speech") && $0.imageJPEGBase64 != nil },
                      "执行成功后才把 partial 回合写入记忆")
        XCTAssertTrue(turns.contains { $0.role == .assistant && $0.text.contains("open_url \"App-Prefs:root\"") })
    }

    func testSpeculativePartialSayActsWithoutExecutorAndCommitsMemory() async {
        let llm = MockLlm(fastResponses: ["say \"好的，正在处理\"\n"])
        let executor = ScriptedExecutor { _ in ActionOutcome(status: .executed, detail: "unexpected") }
        let memory = ConversationMemory()
        let (brain, _, _) = makeBrain(
            llm: llm,
            executor: executor,
            instantCommandsEnabled: true,
            memory: memory
        )

        let outcome = await brain.speculativePartialStep(goal: "帮我打开设置")
        XCTAssertTrue(outcome.acted)
        XCTAssertEqual(outcome.spokenText, "好的，正在处理")
        XCTAssertEqual(outcome.command?.verb, .say)
        let scripted = executor as! ScriptedExecutor
        XCTAssertTrue(scripted.attempts.isEmpty, "say 不需要执行器")
        XCTAssertEqual(memory.turnCount, 2)
    }

    func testSpeculativePartialDefersUnsafeDoneNoopAndEmptyWithoutMemory() async {
        let cases: [(String, String)] = [
            ("type \"hello\"\n", "type"),
            ("press home\n", "press"),
            ("right_click 100 200\n", "right_click"),
            ("drag 1 2 3 4\n", "drag"),
            ("done \"done\"\n", "done"),
            ("noop\n", "noop"),
            ("", "空输出")
        ]
        for (response, label) in cases {
            let llm = MockLlm(fastResponses: [response])
            let executor = ScriptedExecutor { _ in ActionOutcome(status: .executed, detail: "unexpected") }
            let memory = ConversationMemory()
            let (brain, _, _) = makeBrain(
                llm: llm,
                executor: executor,
                instantCommandsEnabled: true,
                memory: memory
            )
            let outcome = await brain.speculativePartialStep(goal: "帮我把这个页面按回桌面看看")
            let scripted = executor as! ScriptedExecutor
            XCTAssertFalse(outcome.acted, "\(label) 不应算 partial 安全动作")
            XCTAssertTrue(scripted.attempts.isEmpty, "\(label) 不应执行")
            XCTAssertEqual(memory.turnCount, 0, "\(label) 不应污染记忆")
            XCTAssertEqual(llm.reflectCallCount, 0, "\(label) 不应进入慢规划")
        }
    }

    func testSpeculativePartialRejectedOrFailedActionDoesNotCommitMemory() async {
        let rejectedLlm = MockLlm(fastResponses: ["click 10 20\n"])
        let rejectedExecutor = ScriptedExecutor { _ in
            ActionOutcome(status: .ignored, detail: "动作被忽略")
        }
        let rejectedMemory = ConversationMemory()
        let (rejectedBrain, _, _) = makeBrain(
            llm: rejectedLlm,
            executor: rejectedExecutor,
            instantCommandsEnabled: true,
            memory: rejectedMemory
        )
        let rejected = await rejectedBrain.speculativePartialStep(goal: "帮我把这个列表滚动一下")
        XCTAssertFalse(rejected.acted)
        XCTAssertEqual(rejected.command?.verb, .click)
        XCTAssertEqual(rejectedMemory.turnCount, 0, "被忽略的动作不算执行成功，不写记忆")

        let failedLlm = MockLlm(fastResponses: ["open_app \"微信\"\n"])
        let failedExecutor = ScriptedExecutor { _ in
            throw AutomationError.rpcError(code: "app_not_resolved", message: "找不到应用：微信")
        }
        let failedMemory = ConversationMemory()
        let (failedBrain, _, _) = makeBrain(
            llm: failedLlm,
            executor: failedExecutor,
            instantCommandsEnabled: true,
            memory: failedMemory
        )
        let failed = await failedBrain.speculativePartialStep(goal: "帮我打开微信看看")
        XCTAssertFalse(failed.acted)
        XCTAssertEqual(failed.errorMessage, "执行失败（app_not_resolved）：找不到应用：微信")
        XCTAssertEqual(failedMemory.turnCount, 0, "执行失败不写记忆")
    }

    func testSpeculativePartialDoesNothingWhenFastPathDisabled() async {
        let llm = MockLlm(fastResponses: ["open_app \"微信\"\n"])
        let executor = ScriptedExecutor { _ in ActionOutcome(status: .executed, detail: "unexpected") }
        let memory = ConversationMemory()
        let (brain, source, _) = makeBrain(
            llm: llm,
            executor: executor,
            instantCommandsEnabled: false,
            memory: memory
        )
        let outcome = await brain.speculativePartialStep(goal: "帮我把屏幕上的东西往回滑")
        XCTAssertFalse(outcome.acted)
        XCTAssertEqual(llm.fastCallCount, 0)
        XCTAssertEqual(source.captureCount, 0)
        XCTAssertEqual(memory.turnCount, 0)
    }
}
