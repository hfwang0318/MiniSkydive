import XCTest
@testable import MiniSkydiveIOS

/// 灵动岛 / 锁屏实时状态（Live Activity）：阶段映射 + 前台/后台生命周期。
@MainActor
final class AppModelLiveActivityTests: XCTestCase {

    private func liveSettings(enabled: Bool = true,
                              keepAliveEnabled: Bool = true,
                              autoStartTask: Bool = false) -> AppSettings {
        var settings = appTestSettings(keepAliveEnabled: keepAliveEnabled)
        settings.asr = ASRSettings(provider: .system, enabled: enabled, language: "zh", autoStartTask: autoStartTask)
        return settings
    }

    // MARK: - 生命周期：离开前台出现，回到前台移除

    func testInactiveStartsLiveActivityAndActiveEndsIt() async {
        let harness = AppTestHarness(settings: liveSettings(autoStartTask: false))
        let live = harness.liveSpeech
        let activity = harness.liveActivity
        let model = harness.model

        model.ensureAutoLiveListening()
        let listening = await waitUntil { model.isLiveListening }
        XCTAssertTrue(listening)

        XCTAssertFalse(activity.isActive, "前台不展示灵动岛实时活动")
        XCTAssertTrue(activity.startStatuses.isEmpty)

        // 切到后台过渡态：开始实时活动，初始为聆听状态
        model.onScenePhaseChange(.inactive)
        XCTAssertTrue(activity.isActive)
        XCTAssertEqual(activity.startStatuses.count, 1)
        XCTAssertEqual(activity.startStatuses.first?.phase, .listening)
        XCTAssertTrue(activity.startStatuses.first?.headline.contains("正在聆听") ?? false,
                      "实际：\(activity.startStatuses.first?.headline ?? "nil")")
        XCTAssertEqual(activity.startStatuses.first?.detail, "说完显示识别文本", "关闭自动开始时提示只显示识别文本")

        // 中间结果实时刷新到 detail
        live.emit(.partial("打开设置"))
        XCTAssertEqual(activity.lastStatus?.phase, .listening)
        XCTAssertEqual(activity.lastStatus?.detail, "打开设置")

        live.emit(.final("打开设置"))
        XCTAssertEqual(activity.lastStatus?.phase, .listening, "关闭自动开始后识别完继续聆听")
        XCTAssertEqual(activity.lastStatus?.detail, "已识别：打开设置")

        // 正式进入后台：不重复创建，只原地刷新
        model.onScenePhaseChange(.background)
        XCTAssertEqual(activity.startStatuses.count, 1, "已在展示时进入后台不应重复请求活动")
        XCTAssertEqual(activity.lastStatus?.phase, .listening)

        // 回到前台：活动立即结束，后续变化不再刷新
        let beforeEndUpdates = activity.updateStatuses.count
        model.onScenePhaseChange(.active)
        XCTAssertFalse(activity.isActive)
        XCTAssertEqual(activity.endCallCount, 1)

        live.emit(.partial("继续"))
        live.emit(.final("继续"))
        XCTAssertEqual(activity.updateStatuses.count, beforeEndUpdates, "回到前台后不应再刷新实时状态")
        XCTAssertTrue(activity.startStatuses.isEmpty == false)

        harness.keeper.stop()
    }

    func testBackgroundWithoutVoiceOrTaskDoesNotStartLiveActivity() async {
        let harness = AppTestHarness(settings: appTestSettings())
        let activity = harness.liveActivity
        let model = harness.model

        // 语音关闭（未点语音球）且没有任务在跑：后台不创建任何灵动岛活动
        model.onScenePhaseChange(.inactive)
        XCTAssertFalse(activity.isActive)
        XCTAssertTrue(activity.startStatuses.isEmpty)

        model.onScenePhaseChange(.background)
        XCTAssertFalse(activity.isActive, "语音关闭且无任务运行时灵动岛不显示任何内容")
        XCTAssertTrue(activity.startStatuses.isEmpty)
        XCTAssertNil(activity.lastStatus)

        model.onScenePhaseChange(.active)
        XCTAssertFalse(activity.isActive)
        XCTAssertEqual(activity.endCallCount, 0)
    }

    func testForegroundStateChangesDoNotStartLiveActivity() async {
        let harness = AppTestHarness(settings: liveSettings())
        let live = harness.liveSpeech
        let activity = harness.liveActivity
        let model = harness.model

        model.ensureAutoLiveListening()
        let listening = await waitUntil { model.isLiveListening }
        XCTAssertTrue(listening)

        live.emit(.partial("打开设置"))
        live.emit(.final("打开设置"))

        XCTAssertFalse(activity.isActive, "前台活动不启动实时活动")
        XCTAssertTrue(activity.startStatuses.isEmpty)
        XCTAssertTrue(activity.updateStatuses.isEmpty)
        XCTAssertEqual(activity.endCallCount, 0)

        harness.keeper.stop()
    }

    func testIdleBackgroundWithVoiceOffKeepsDynamicIslandEmpty() async {
        // 默认设置：ASR 未启用、语音球未开启、没有任务在跑
        let harness = AppTestHarness(settings: appTestSettings())
        let activity = harness.liveActivity
        let model = harness.model

        XCTAssertFalse(model.isVoiceEnabled, "初始语音球为关闭状态")
        XCTAssertEqual(model.voiceOrbPresentation.phase, .standby)

        model.onScenePhaseChange(.inactive)
        XCTAssertFalse(activity.isActive, "待命时不创建灵动岛活动")
        XCTAssertTrue(activity.startStatuses.isEmpty)

        model.onScenePhaseChange(.background)
        XCTAssertFalse(activity.isActive, "后台待命时灵动岛不显示任何内容")
        XCTAssertNil(activity.lastStatus)
        XCTAssertTrue(activity.updateStatuses.isEmpty)

        model.onScenePhaseChange(.active)
        XCTAssertFalse(activity.isActive)
        XCTAssertEqual(activity.endCallCount, 0)
    }

    // MARK: - 任务阶段映射：thinking → acting → reflecting → completed

    func testTaskTransitionsThinkingActingReflectingCompleted() async {
        let llm = FakeLlm(
            fastResponses: ["click 10 20\ndone \"已打开\"\n"],
            reflectResponses: [ReflectionDecision(taskCompleted: true, shouldContinue: false, nextActionPlan: "")]
        )
        let harness = AppTestHarness(settings: appTestSettings(), llm: llm)
        let activity = harness.liveActivity
        let model = harness.model
        model.taskInput = "打开设置"

        model.onScenePhaseChange(.inactive)
        XCTAssertFalse(activity.isActive, "语音关闭且尚未开始任务时不展示灵动岛")
        XCTAssertTrue(activity.startStatuses.isEmpty)

        model.startTask()
        let finished = await waitUntil(timeout: 5) {
            model.phase == .completed(summary: "已打开") && !model.isRunning
        }
        XCTAssertTrue(finished, "实际阶段：\(String(describing: model.phase))")

        let statuses = activity.allStatuses

        func firstIndex(_ predicate: (LiveActivityStatus) -> Bool, _ message: String) -> Int? {
            guard let index = statuses.firstIndex(where: predicate) else {
                XCTFail("\(message)；已记录：\(statuses.map { "\($0.phase.rawValue):\($0.headline)" })")
                return nil
            }
            return index
        }

        let thinkingIndex = firstIndex({ $0.phase == .thinking && $0.headline == "正在思考…" && $0.goal == "打开设置" },
                                       "应出现思考中状态")
        let actingIndex = firstIndex({ $0.phase == .acting && $0.detail == "click 10 20" && $0.step == 1 && $0.goal == "打开设置" },
                                     "应出现执行动作状态（含动作原文与步骤号）")
        let reflectingIndex = firstIndex({ $0.phase == .thinking && $0.headline == "正在验证结果…" },
                                         "应出现验证结果状态")
        let completedIndex = firstIndex({ $0.phase == .completed && $0.detail == "已打开" && $0.goal == "打开设置" && $0.step == 1 },
                                        "应出现已完成状态（含摘要与目标）")

        if let thinkingIndex, let actingIndex, let reflectingIndex, let completedIndex {
            XCTAssertLessThan(thinkingIndex, actingIndex, "思考应早于执行动作")
            XCTAssertLessThan(actingIndex, reflectingIndex, "执行动作应早于慢校验")
            XCTAssertLessThan(reflectingIndex, completedIndex, "慢校验应早于完成")
        }
        XCTAssertEqual(activity.lastStatus?.phase, .completed)
        XCTAssertEqual(activity.lastStatus?.step, 1, "完成后保留步骤号")

        // 语音关闭时：终态短暂展示后结束灵动岛活动，不残留「待命中」条目
        let ended = await waitUntil(timeout: 2.5) { !activity.isActive }
        XCTAssertTrue(ended, "语音关闭时任务终态展示后应结束灵动岛活动")
        XCTAssertEqual(activity.endCallCount, 1)
    }

    func testFailedTaskShowsFailedStatus() async {
        let llm = FakeLlm(fastError: FakeLlm.SampleError(message: "网络超时"))
        let harness = AppTestHarness(settings: appTestSettings(), llm: llm)
        let activity = harness.liveActivity
        let model = harness.model
        model.taskInput = "打开设置"

        model.onScenePhaseChange(.inactive)
        model.startTask()
        let failed = await waitUntil(timeout: 4) {
            if case .failed = model.phase, !model.isRunning { return true }
            return false
        }
        XCTAssertTrue(failed, "实际阶段：\(String(describing: model.phase))")

        XCTAssertEqual(activity.lastStatus?.phase, .failed)
        XCTAssertEqual(activity.lastStatus?.headline, "任务失败")
        XCTAssertTrue(activity.lastStatus?.detail.contains("网络超时") ?? false, "实际：\(activity.lastStatus?.detail ?? "nil")")
        XCTAssertEqual(activity.lastStatus?.goal, "打开设置")
    }

    func testStoppedTaskShowsStoppedStatus() async {
        let llm = FakeLlm(blockingFast: true)
        let harness = AppTestHarness(settings: appTestSettings(), llm: llm)
        let activity = harness.liveActivity
        let model = harness.model
        model.taskInput = "打开设置"

        model.onScenePhaseChange(.inactive)
        model.startTask()
        let started = await waitUntil { llm.fastCallCount >= 1 }
        XCTAssertTrue(started)
        XCTAssertEqual(activity.lastStatus?.phase, .thinking)

        model.stopTask()
        XCTAssertEqual(activity.lastStatus?.headline, "正在停止…", "请求停止后立即反映到灵动岛")

        let stopped = await waitUntil(timeout: 3) { model.phase == .stopped && !model.isRunning }
        XCTAssertTrue(stopped, "实际阶段：\(String(describing: model.phase))")
        XCTAssertEqual(activity.lastStatus?.phase, .stopped)
        XCTAssertEqual(activity.lastStatus?.headline, "已停止")
        XCTAssertEqual(activity.lastStatus?.goal, "打开设置")
    }

    // MARK: - 后台语音自动开始任务：聆听 → 思考/执行 → 短暂完成 → 立即继续聆听

    func testBackgroundVoiceAutoStartShowsCompletedThenResumesListening() async {
        let previousHold = AppModel.liveActivityTerminalHold
        AppModel.liveActivityTerminalHold = 0.25
        defer { AppModel.liveActivityTerminalHold = previousHold }

        let llm = FakeLlm(fastResponses: ["done \"好了\"\n"])
        let harness = AppTestHarness(settings: liveSettings(enabled: true, autoStartTask: true), llm: llm)
        let live = harness.liveSpeech
        let activity = harness.liveActivity
        let model = harness.model

        model.ensureAutoLiveListening()
        let listening = await waitUntil { model.isLiveListening }
        XCTAssertTrue(listening)

        model.onScenePhaseChange(.inactive)
        model.onScenePhaseChange(.background)
        XCTAssertTrue(activity.isActive)
        XCTAssertEqual(activity.startStatuses.first?.phase, .listening)
        XCTAssertEqual(activity.startStatuses.first?.detail, "说完自动开始任务")

        live.emit(.partial("打开设置"))
        XCTAssertEqual(activity.lastStatus?.phase, .listening)
        XCTAssertEqual(activity.lastStatus?.detail, "打开设置")

        live.emit(.final("打开设置"))
        let finished = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "好了") && !model.isRunning
        }
        XCTAssertTrue(finished, "后台识别到指令应自动开始并完成任务，实际阶段：\(String(describing: model.phase))")

        // 监听全程未中断（任务期间持续识别用于接收新指令），也没有新开麦克风
        XCTAssertTrue(model.isLiveListening, "后台任务完成后继续聆听，继续听下一轮指示")
        XCTAssertEqual(live.cancelCallCount, 0)
        XCTAssertEqual(live.startCallCount, 1, "全程复用同一个监听会话")

        // 灵动岛先保留「已完成」一小段时间给结果反馈……
        XCTAssertEqual(activity.lastStatus?.phase, .completed)
        XCTAssertEqual(activity.lastStatus?.detail, "好了")
        XCTAssertEqual(activity.lastStatus?.goal, "打开设置")

        // ……保持结束后立即切回聆听状态，等待下一轮指示
        let backToListening = await waitUntil(timeout: 2) {
            activity.lastStatus?.phase == .listening
        }
        XCTAssertTrue(backToListening, "完成展示后应自动切回聆听：\(activity.allStatuses.suffix(3).map { "\($0.phase.rawValue):\($0.headline)" })")
        XCTAssertEqual(activity.lastStatus?.detail, "说完自动开始任务")
        let statuses = activity.allStatuses
        XCTAssertTrue(statuses.contains { $0.phase == .thinking && $0.goal == "打开设置" },
                      "任务开始时应切到思考中：\(statuses.map { "\($0.phase.rawValue):\($0.headline)" })")
        let completedIndex = statuses.lastIndex { $0.phase == .completed }
        let listeningIndex = statuses.lastIndex { $0.phase == .listening && $0.detail == "说完自动开始任务" }
        XCTAssertNotNil(completedIndex)
        XCTAssertNotNil(listeningIndex)
        if let completedIndex, let listeningIndex {
            XCTAssertLessThan(completedIndex, listeningIndex, "应先显示完成，再切回聆听")
        }

        // 下一轮指示照常自动开始任务
        live.emit(.partial("打开微信"))
        XCTAssertEqual(activity.lastStatus?.phase, .listening)
        XCTAssertEqual(activity.lastStatus?.detail, "打开微信")

        model.onScenePhaseChange(.active)
        XCTAssertFalse(activity.isActive, "回到 App 后移除灵动岛实时活动")
        XCTAssertEqual(activity.endCallCount, 1)

        harness.keeper.stop()
    }

    func testSpeakingRightAfterCompletionSwitchesIslandToListeningImmediately() async {
        let previousHold = AppModel.liveActivityTerminalHold
        AppModel.liveActivityTerminalHold = 3.0
        defer { AppModel.liveActivityTerminalHold = previousHold }

        let llm = FakeLlm(fastResponses: ["done \"好了\"\n"])
        let harness = AppTestHarness(settings: liveSettings(enabled: true, autoStartTask: false), llm: llm)
        let live = harness.liveSpeech
        let activity = harness.liveActivity
        let model = harness.model

        model.ensureAutoLiveListening()
        let listening = await waitUntil { model.isLiveListening }
        XCTAssertTrue(listening)
        model.taskInput = "打开设置"
        model.onScenePhaseChange(.inactive)
        model.startTask()
        let finished = await waitUntil(timeout: 4) { model.phase == .completed(summary: "好了") && !model.isRunning }
        XCTAssertTrue(finished)
        XCTAssertEqual(activity.lastStatus?.phase, .completed, "完成瞬间显示已完成")
        XCTAssertTrue(model.isLiveListening, "完成后已恢复聆听")

        // 用户在保持期内马上说下一句：立即结束「完成」停留，切回聆听并显示实时文本
        live.emit(.partial("打开微信"))
        XCTAssertEqual(activity.lastStatus?.phase, .listening)
        XCTAssertEqual(activity.lastStatus?.detail, "打开微信")

        harness.keeper.stop()
    }

    func testBargeInDuringBackgroundTaskReplacesIslandStatusWithNewTask() async {
        let previousHold = AppModel.liveActivityTerminalHold
        AppModel.liveActivityTerminalHold = 0.2
        defer { AppModel.liveActivityTerminalHold = previousHold }

        let llm = FakeLlm(blockingFast: true)
        let harness = AppTestHarness(settings: liveSettings(enabled: true, autoStartTask: true), llm: llm)
        let live = harness.liveSpeech
        let activity = harness.liveActivity
        let model = harness.model

        model.ensureAutoLiveListening()
        let listening = await waitUntil { model.isLiveListening }
        XCTAssertTrue(listening)
        model.onScenePhaseChange(.inactive)
        model.onScenePhaseChange(.background)

        live.emit(.final("打开设置"))
        let firstRunning = await waitUntil(timeout: 4) { llm.fastCallCount == 1 && model.isRunning }
        XCTAssertTrue(firstRunning, "第一轮任务应开始")
        XCTAssertEqual(activity.lastStatus?.phase, .thinking)
        XCTAssertEqual(activity.lastStatus?.goal, "打开设置")
        XCTAssertEqual(activity.lastStatus?.canStop, true, "任务运行中应显示「停止任务」按钮")

        // 任务执行中用户说出新指令：中止当前任务，立即以新指令开始
        live.emit(.final("打开微信"))
        let switched = await waitUntil(timeout: 4) {
            llm.fastCallCount == 2
                && model.isRunning
                && model.steps.contains { $0.kind == .user && $0.text == "打开微信" }
        }
        XCTAssertTrue(switched, "新指令应中止当前任务并开始新任务")
        XCTAssertGreaterThanOrEqual(llm.cancelCount, 1, "旧任务在途模型请求应被取消")
        XCTAssertFalse(model.steps.contains { $0.kind == .user && $0.text == "打开设置" })
        XCTAssertEqual(activity.lastStatus?.goal, "打开微信", "灵动岛应立即显示新任务目标")
        XCTAssertEqual(activity.lastStatus?.phase, .thinking)
        XCTAssertEqual(activity.lastStatus?.canStop, true)
        XCTAssertTrue(model.isLiveListening, "任务期间保持监听以接收后续指令")

        // 停止新任务：灵动岛显示已停止（可停止按钮消失）→ 保持结束回到聆听
        model.stopTask()
        let stopped = await waitUntil(timeout: 3) { model.phase == .stopped && !model.isRunning }
        XCTAssertTrue(stopped)
        XCTAssertEqual(activity.lastStatus?.phase, .stopped)
        XCTAssertEqual(activity.lastStatus?.canStop, false)
        let backToListening = await waitUntil(timeout: 2) { activity.lastStatus?.phase == .listening }
        XCTAssertTrue(backToListening, "停止后应回到聆听：\(activity.allStatuses.suffix(3).map { "\($0.phase.rawValue):\($0.headline)" })")

        model.onScenePhaseChange(.active)
        XCTAssertFalse(activity.isActive)

        harness.keeper.stop()
    }

    // MARK: - 灵动岛「停止任务」按钮

    func testStopButtonSignalStopsRunningTaskAndReturnsIslandToListening() async {
        let previousHold = AppModel.liveActivityTerminalHold
        AppModel.liveActivityTerminalHold = 0.15
        defer {
            LiveActivityStopSignal.reset()
            AppModel.liveActivityTerminalHold = previousHold
        }
        LiveActivityStopSignal.reset()

        let llm = FakeLlm(blockingFast: true)
        let harness = AppTestHarness(settings: liveSettings(enabled: true, autoStartTask: false), llm: llm)
        let live = harness.liveSpeech
        let activity = harness.liveActivity
        let model = harness.model

        model.ensureAutoLiveListening()
        let listening = await waitUntil { model.isLiveListening }
        XCTAssertTrue(listening)
        model.onScenePhaseChange(.inactive)
        model.taskInput = "打开设置"
        model.startTask()
        let running = await waitUntil(timeout: 4) { llm.fastCallCount == 1 && model.isRunning }
        XCTAssertTrue(running)
        XCTAssertEqual(activity.lastStatus?.canStop, true)
        XCTAssertEqual(activity.lastStatus?.phase, .thinking)

        // 模拟在灵动岛展开态点按「停止任务」：LiveActivityIntent 在 App 进程内发出停止信号
        LiveActivityStopSignal.requestStop()

        let stopped = await waitUntil(timeout: 3) { model.phase == .stopped && !model.isRunning }
        XCTAssertTrue(stopped, "点按停止按钮应直接停止当前任务，实际阶段：\(String(describing: model.phase))")
        XCTAssertEqual(model.caption, "已停止")
        XCTAssertGreaterThanOrEqual(llm.cancelCount, 1)
        XCTAssertEqual(activity.lastStatus?.phase, .stopped)
        XCTAssertEqual(activity.lastStatus?.canStop, false, "任务停止后不再显示停止按钮")

        let backToListening = await waitUntil(timeout: 2) { activity.lastStatus?.phase == .listening }
        XCTAssertTrue(backToListening, "停止后灵动岛回到聆听，等待下一轮指示")
        XCTAssertTrue(model.isLiveListening)
        XCTAssertEqual(live.cancelCallCount, 0, "停止任务不影响持续监听")

        harness.keeper.stop()
    }

    func testStopButtonSignalIgnoredWhenNoTaskIsRunning() async {
        defer { LiveActivityStopSignal.reset() }
        LiveActivityStopSignal.reset()

        let harness = AppTestHarness(settings: liveSettings(enabled: true, autoStartTask: false))
        let live = harness.liveSpeech
        let model = harness.model

        model.ensureAutoLiveListening()
        let listening = await waitUntil { model.isLiveListening }
        XCTAssertTrue(listening)

        LiveActivityStopSignal.requestStop()
        try? await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertFalse(model.isRunning)
        XCTAssertEqual(model.phase, .idle)
        XCTAssertTrue(model.isLiveListening, "空闲时收到停止信号不应打断监听")
        XCTAssertEqual(live.finishCallCount, 0)
        XCTAssertEqual(live.cancelCallCount, 0)

        harness.keeper.stop()
    }

    func testContentMappingCarriesCanStop() {
        let running = LiveActivityStatus(
            phase: .acting, headline: "正在执行动作", detail: "open_url \"App-Prefs:root\"",
            goal: "打开设置", step: 2, canStop: true
        )
        let content = TaskLiveActivityController.content(from: running)
        XCTAssertEqual(content.state.phase, .acting)
        XCTAssertEqual(content.state.canStop, true)
        XCTAssertEqual(content.state.step, 2)
        XCTAssertEqual(content.state.goal, "打开设置")

        let listening = LiveActivityStatus(phase: .listening, headline: "正在聆听…", detail: "", goal: "", step: 0)
        XCTAssertEqual(TaskLiveActivityController.content(from: listening).state.canStop, false)
    }

    // MARK: - 任务运行中关闭会话 / 语音识别

    func testClearSessionDuringTaskCancelsListeningAndTask() async {
        let llm = FakeLlm(blockingFast: true)
        let harness = AppTestHarness(settings: liveSettings(enabled: true), llm: llm)
        let live = harness.liveSpeech
        let model = harness.model

        model.ensureAutoLiveListening()
        let listening = await waitUntil { model.isLiveListening }
        XCTAssertTrue(listening)

        model.taskInput = "打开设置"
        model.startTask()
        let started = await waitUntil { llm.fastCallCount >= 1 }
        XCTAssertTrue(started)
        XCTAssertTrue(model.isRunning)
        XCTAssertTrue(model.isLiveListening, "任务期间监听保持运行")
        XCTAssertEqual(live.cancelCallCount, 0)

        model.clearSession()

        XCTAssertFalse(model.isRunning)
        XCTAssertEqual(live.cancelCallCount, 1, "清空会话应关闭当前监听会话")
        // 回到前台空闲后自动重新开始监听
        let restarted = await waitUntil { model.isLiveListening && live.startCallCount == 2 }
        XCTAssertTrue(restarted, "清空会话后应重新开始实时监听")

        harness.keeper.stop()
    }

    func testDisablingASRDuringTaskStopsListening() async {
        let llm = FakeLlm(blockingFast: true)
        let harness = AppTestHarness(settings: liveSettings(enabled: true), llm: llm)
        let live = harness.liveSpeech
        let model = harness.model

        model.ensureAutoLiveListening()
        let listening = await waitUntil { model.isLiveListening }
        XCTAssertTrue(listening)
        model.taskInput = "打开设置"
        model.startTask()
        let started = await waitUntil { llm.fastCallCount >= 1 }
        XCTAssertTrue(started)
        XCTAssertTrue(model.isLiveListening)

        var updated = model.settings
        updated.asr.enabled = false
        model.saveSettings(updated)

        XCTAssertFalse(model.isLiveListening)
        XCTAssertEqual(live.cancelCallCount, 1, "关闭语音识别应关闭当前监听会话")

        model.stopTask()
        let stopped = await waitUntil(timeout: 3) { model.phase == .stopped && !model.isRunning }
        XCTAssertTrue(stopped)
        XCTAssertFalse(model.isLiveListening, "语音识别已关闭，任务结束不应重新监听")
        XCTAssertEqual(live.startCallCount, 1)

        harness.keeper.stop()
    }

    // MARK: - 云端录音 → 转写阶段

    func testCloudRecordingAndTranscribingMapToListeningAndThinking() async {
        var settings = appTestSettings()
        settings.asr = ASRSettings(provider: .openAICompatible, enabled: true,
                                   baseURL: "https://asr.test/v1", apiKey: "asr-key", model: "whisper-1")
        let gate = AsyncGate()
        let asr = FakeASRService(text: "打开设置")
        asr.gate = gate
        let harness = AppTestHarness(settings: settings, asr: asr)
        let activity = harness.liveActivity
        let model = harness.model

        model.onScenePhaseChange(.inactive)
        XCTAssertFalse(activity.isActive, "语音关闭且无任务时不创建灵动岛活动")

        model.toggleRecording()
        let recording = await waitUntil { model.isRecordingVoice }
        XCTAssertTrue(recording)
        XCTAssertTrue(activity.isActive, "开始录音（语音会话活跃）时在后台过渡态启动实时活动")
        XCTAssertEqual(activity.lastStatus?.phase, .listening)
        XCTAssertEqual(activity.lastStatus?.headline, "正在录音…")

        model.toggleRecording()
        let transcribing = await waitUntil { model.isTranscribing }
        XCTAssertTrue(transcribing)
        XCTAssertEqual(activity.lastStatus?.phase, .thinking)
        XCTAssertEqual(activity.lastStatus?.headline, "正在识别语音…")

        gate.open()
        let done = await waitUntil { !model.isTranscribing && model.taskInput == "打开设置" }
        XCTAssertTrue(done)
        XCTAssertFalse(model.isVoiceEnabled, "云端单次录音转写完成后语音关闭")
        XCTAssertFalse(activity.isActive, "语音关闭且未运行任务时结束灵动岛活动，不显示待命条目")
        XCTAssertEqual(activity.endCallCount, 1)
        XCTAssertEqual(activity.lastStatus?.headline, "正在识别语音…")
        XCTAssertTrue(activity.allStatuses.contains { $0.phase == .listening && $0.headline == "正在开启录音…" },
                      "启动麦克风阶段应显示正在开启录音：\(activity.allStatuses.map { "\($0.phase.rawValue):\($0.headline)" })")
    }
}
