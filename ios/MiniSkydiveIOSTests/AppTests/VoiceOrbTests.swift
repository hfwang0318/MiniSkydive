import XCTest
@testable import MiniSkydiveIOS

/// 主页语音球：开关切换、状态映射（待命/聆听/思考/执行/完成/失败/停止）、错误可见与灵动岛展示条件。
@MainActor
final class VoiceOrbTests: XCTestCase {

    private func orbSettings(enabled: Bool = true,
                              autoStartTask: Bool = false,
                              keepAliveEnabled: Bool = true) -> AppSettings {
        var settings = appTestSettings(keepAliveEnabled: keepAliveEnabled)
        settings.asr = ASRSettings(
            provider: .system,
            enabled: enabled,
            language: "zh-CN",
            autoStartTask: autoStartTask
        )
        return settings
    }

    private func startOrbListening(_ model: AppModel) async -> Bool {
        model.toggleVoiceOrb()
        return await waitUntil { model.isLiveListening && model.isRecordingVoice }
    }

    // MARK: - 初始待命：静止球体，不自动监听

    func testInitialOrbIsStaticStandbyEvenWhenASREnabled() async {
        let harness = AppTestHarness(settings: orbSettings(enabled: true, autoStartTask: true))
        let model = harness.model

        XCTAssertFalse(model.isVoiceEnabled, "初始语音球关闭")
        XCTAssertFalse(model.isLiveListening)
        XCTAssertFalse(model.isStartingRecording)
        let orb = model.voiceOrbPresentation
        XCTAssertEqual(orb.phase, .standby)
        XCTAssertEqual(orb.title, "待命")
        XCTAssertFalse(orb.isAnimating, "待命状态球体静止")
        XCTAssertEqual(harness.liveSpeech.startCallCount, 0, "启动时不应自动开启麦克风")

        // 未开启语音就退后台：灵动岛不显示任何内容
        model.onScenePhaseChange(.inactive)
        model.onScenePhaseChange(.background)
        XCTAssertFalse(harness.liveActivity.isActive)
        XCTAssertTrue(harness.liveActivity.startStatuses.isEmpty)
    }

    func testVoiceOrbPhaseAnimationAndVoiceProperties() {
        // Metal 参数布局必须与着色器 struct OrbUniforms 一致（float2 + 6×float + 7×float4 = 144 字节）。
        XCTAssertEqual(MemoryLayout<OrbUniforms>.stride, 144)
        XCTAssertTrue(VoiceOrbPhase.starting.isActive)
        XCTAssertTrue(VoiceOrbPhase.listening.isActive)
        XCTAssertTrue(VoiceOrbPhase.thinking.isActive)
        XCTAssertTrue(VoiceOrbPhase.acting.isActive)
        XCTAssertFalse(VoiceOrbPhase.standby.isActive)
        XCTAssertFalse(VoiceOrbPhase.completed.isActive)
        XCTAssertFalse(VoiceOrbPhase.failed.isActive)
        XCTAssertFalse(VoiceOrbPhase.stopped.isActive)

        XCTAssertTrue(VoiceOrbPhase.starting.isVoicePhase)
        XCTAssertTrue(VoiceOrbPhase.listening.isVoicePhase)
        XCTAssertFalse(VoiceOrbPhase.thinking.isVoicePhase)

        let playing = VoiceOrbPresentation(phase: .listening, title: "正在聆听", detail: "")
        XCTAssertTrue(playing.isAnimating)
        let idle = VoiceOrbPresentation(phase: .standby, title: "待命", detail: "")
        XCTAssertFalse(idle.isAnimating)
    }

    // MARK: - 点击语音球：开启聆听 → 再点停止

    func testTappingOrbStartsListeningThenStopsToStaticStandby() async {
        let harness = AppTestHarness(settings: orbSettings(enabled: true, autoStartTask: false))
        let live = harness.liveSpeech
        let activity = harness.liveActivity
        let model = harness.model

        // 第一次点击：开始持续聆听，球体播放动画
        let started = await startOrbListening(model)
        XCTAssertTrue(started, "点击语音球应开始实时监听，实际：\(model.statusMessage ?? "")")
        XCTAssertTrue(model.isVoiceEnabled)
        XCTAssertEqual(live.startCallCount, 1)
        XCTAssertEqual(live.lastLanguage, "zh-CN")
        XCTAssertEqual(model.voiceOrbPresentation.phase, .listening)
        XCTAssertTrue(model.voiceOrbPresentation.isAnimating)
        XCTAssertFalse(activity.isActive, "前台不展示灵动岛")

        // 中间识别文本实时显示在语音球状态说明中
        live.emit(.partial("打开设置"))
        XCTAssertEqual(model.voiceOrbPresentation.phase, .listening)
        XCTAssertEqual(model.voiceOrbPresentation.detail, "打开设置")
        XCTAssertEqual(model.taskInput, "打开设置")

        // 第二次点击：立即停止监听、关闭语音，球体回到静止待命
        model.toggleVoiceOrb()
        XCTAssertFalse(model.isVoiceEnabled, "再次点击立即关闭语音开关")
        XCTAssertFalse(model.isLiveListening)
        XCTAssertFalse(model.isRecordingVoice)
        XCTAssertFalse(model.isStartingRecording)
        XCTAssertEqual(live.cancelCallCount, 1, "立即停止应取消监听会话")
        let orb = model.voiceOrbPresentation
        XCTAssertEqual(orb.phase, .standby)
        XCTAssertFalse(orb.isAnimating, "停止后球体回到静止状态")
        XCTAssertEqual(model.taskInput, "打开设置", "停止时保留已识别的文本")

        // 语音关闭后回到后台：灵动岛不显示任何内容
        model.onScenePhaseChange(.inactive)
        model.onScenePhaseChange(.background)
        XCTAssertFalse(activity.isActive)
        XCTAssertTrue(activity.startStatuses.isEmpty)
        XCTAssertEqual(activity.endCallCount, 0)

        model.onScenePhaseChange(.active)
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertFalse(model.isLiveListening, "语音关闭后回到前台不自动恢复监听")
        XCTAssertEqual(live.startCallCount, 1)
    }

    func testTappingOrbAutoEnablesASRWhenDisabledAndStartsListening() async {
        let harness = AppTestHarness(settings: orbSettings(enabled: false, autoStartTask: false))
        let model = harness.model
        XCTAssertFalse(model.settings.asr.enabled)

        let started = await startOrbListening(model)
        XCTAssertTrue(started, "语音识别未启用时点击语音球应自动启用并开始聆听")
        XCTAssertTrue(model.settings.asr.enabled)
        XCTAssertTrue(harness.store.stored.asr.enabled, "自动启用应持久化到设置存储")
        XCTAssertEqual(model.voiceOrbPresentation.phase, .listening)
        XCTAssertEqual(harness.liveSpeech.startCallCount, 1)
        harness.keeper.stop()
    }

    func testOrbStartFailureShowsVisibleErrorAndReturnsStaticFailedOrb() async {
        let live = FakeLiveSpeechRecognizer()
        live.startError = ASRError.permissionDenied
        let harness = AppTestHarness(settings: orbSettings(enabled: true), liveSpeech: live)
        let model = harness.model

        model.toggleVoiceOrb()
        let failed = await waitUntil { !model.isStartingRecording && model.statusMessage != nil }
        XCTAssertTrue(failed, "启动失败必须给出可见错误")

        XCTAssertFalse(model.isVoiceEnabled)
        XCTAssertFalse(model.isLiveListening)
        XCTAssertEqual(model.statusMessageStyle, .error)
        XCTAssertTrue(model.statusMessage?.contains("无法开始语音输入") ?? false, "实际：\(model.statusMessage ?? "nil")")
        XCTAssertTrue(model.statusMessage?.contains("语音识别权限") ?? false, "实际：\(model.statusMessage ?? "nil")")

        let orb = model.voiceOrbPresentation
        XCTAssertEqual(orb.phase, .failed)
        XCTAssertFalse(orb.isAnimating, "失败状态球体静止")
        XCTAssertTrue(orb.detail.contains("无法开始语音输入"), "语音球下方应显示失败原因，实际：\(orb.detail)")
        XCTAssertEqual(live.startCallCount, 1)

        // 再点一次语音球重试
        model.toggleVoiceOrb()
        let retried = await waitUntil { live.startCallCount == 2 }
        XCTAssertTrue(retried, "失败后再点语音球应重试启动")
    }

    // MARK: - 语音球反映任务状态：聆听 → 思考 → 执行 → 完成 → 回到聆听

    func testOrbReflectsTaskPhasesAndReturnsToListeningAfterCompletion() async {
        let previousHold = AppModel.liveActivityTerminalHold
        AppModel.liveActivityTerminalHold = 0.3
        defer { AppModel.liveActivityTerminalHold = previousHold }

        let llm = FakeLlm(
            fastResponses: ["click 10 20\n", "done \"已打开\"\n"],
            reflectResponses: [ReflectionDecision(taskCompleted: true, shouldContinue: false, nextActionPlan: "")]
        )
        let executor = FakeExecutor()
        let gate = AsyncGate()
        executor.startGate = gate
        let harness = AppTestHarness(settings: orbSettings(enabled: true, autoStartTask: true), llm: llm, executor: executor)
        let live = harness.liveSpeech
        let model = harness.model

        let started = await startOrbListening(model)
        XCTAssertTrue(started)

        // 识别到一句自动开始任务：进入思考
        live.emit(.final("打开设置"))
        let thinking = await waitUntil(timeout: 4) {
            model.isRunning && model.voiceOrbPresentation.phase == .thinking
        }
        XCTAssertTrue(thinking, "任务开始后语音球应显示思考，实际：\(model.voiceOrbPresentation)")
        XCTAssertTrue(model.voiceOrbPresentation.isAnimating)

        // 执行动作：显示执行阶段与动作原文
        let acting = await waitUntil(timeout: 4) { executor.startCount == 1 }
        XCTAssertTrue(acting)
        XCTAssertEqual(model.voiceOrbPresentation.phase, .acting)
        XCTAssertTrue(model.voiceOrbPresentation.detail.contains("click 10 20"),
                      "实际：\(model.voiceOrbPresentation.detail)")
        XCTAssertTrue(model.isLiveListening, "任务期间保持监听以接收新指令")
        XCTAssertEqual(live.cancelCallCount, 0)

        gate.open()
        let completed = await waitUntil(timeout: 4) { model.phase == .completed(summary: "已打开") && !model.isRunning }
        XCTAssertTrue(completed, "实际阶段：\(String(describing: model.phase))")
        let orbCompleted = model.voiceOrbPresentation
        XCTAssertEqual(orbCompleted.phase, .completed, "终态保持期内语音球显示已完成")
        XCTAssertEqual(orbCompleted.title, "已完成")
        XCTAssertEqual(orbCompleted.detail, "已打开")
        XCTAssertFalse(orbCompleted.isAnimating, "完成状态球体静止")

        // 保持期结束：自动回到继续聆听（动画恢复）
        let backToListening = await waitUntil(timeout: 2) {
            model.voiceOrbPresentation.phase == .listening
        }
        XCTAssertTrue(backToListening, "完成后应自动回到聆听，实际：\(model.voiceOrbPresentation)")
        XCTAssertTrue(model.voiceOrbPresentation.isAnimating)
        XCTAssertTrue(model.isLiveListening)

        // 再点语音球停止：回到静止待命
        model.toggleVoiceOrb()
        XCTAssertEqual(model.voiceOrbPresentation.phase, .standby, "关闭语音后语音球回到待命")
        XCTAssertFalse(model.voiceOrbPresentation.isAnimating)
        XCTAssertEqual(model.voiceOrbPresentation.title, "待命")

        harness.keeper.stop()
    }

    // MARK: - 失败与完成在语音关闭时的可见性

    func testTypedTaskFailureShowsFailedOrbWithReason() async {
        let llm = FakeLlm(fastError: FakeLlm.SampleError(message: "网络超时"))
        let harness = AppTestHarness(settings: orbSettings(enabled: true), llm: llm)
        let model = harness.model

        model.taskInput = "打开设置"
        model.startTask()
        let failed = await waitUntil(timeout: 4) {
            if case .failed = model.phase { return !model.isRunning }
            return false
        }
        XCTAssertTrue(failed, "实际阶段：\(String(describing: model.phase))")

        let orb = model.voiceOrbPresentation
        XCTAssertEqual(orb.phase, .failed)
        XCTAssertEqual(orb.title, "任务失败")
        XCTAssertFalse(orb.isAnimating)
        XCTAssertTrue(orb.detail.contains("调用模型出错"), "实际：\(orb.detail)")
        XCTAssertTrue(orb.detail.contains("网络超时"), "失败原因应对用户可见，实际：\(orb.detail)")
        XCTAssertEqual(model.statusMessageStyle, .error)
        XCTAssertNotNil(model.statusMessage, "顶部错误横幅同步可见")
        XCTAssertFalse(model.isRunning)

        // 点击语音球重新开始语音：清除错误横幅并进入聆听
        model.toggleVoiceOrb()
        let listening = await waitUntil { model.isLiveListening }
        XCTAssertTrue(listening, "失败后点语音球仍可开启聆听")
        XCTAssertNil(model.statusMessage)
        XCTAssertEqual(model.voiceOrbPresentation.phase, .listening)
        harness.keeper.stop()
    }

    func testTypedTaskCompletionShowsCompletedOrbStaticWithoutLiveActivity() async {
        let llm = FakeLlm(fastResponses: ["done \"完成\"\n"])
        let harness = AppTestHarness(settings: orbSettings(enabled: false), llm: llm)
        let activity = harness.liveActivity
        let model = harness.model

        model.taskInput = "打开设置"
        model.startTask()
        let finished = await waitUntil(timeout: 4) { model.phase == .completed(summary: "完成") && !model.isRunning }
        XCTAssertTrue(finished)

        let orb = model.voiceOrbPresentation
        XCTAssertEqual(orb.phase, .completed)
        XCTAssertEqual(orb.title, "已完成")
        XCTAssertEqual(orb.detail, "完成")
        XCTAssertFalse(orb.isAnimating)
        XCTAssertFalse(model.isVoiceEnabled)

        // 语音关闭且任务已结束：退后台不展示灵动岛
        model.onScenePhaseChange(.inactive)
        model.onScenePhaseChange(.background)
        XCTAssertFalse(activity.isActive)
        XCTAssertTrue(activity.startStatuses.isEmpty)
        XCTAssertEqual(activity.endCallCount, 0)
    }

    func testValidationErrorShowsFailedOrbEvenWhenVoiceOff() {
        let harness = AppTestHarness(settings: appTestSettings(llmConfigured: false))
        let model = harness.model
        model.taskInput = "打开设置"
        model.startTask()

        XCTAssertEqual(model.statusMessageStyle, .error)
        let orb = model.voiceOrbPresentation
        XCTAssertEqual(orb.phase, .failed)
        XCTAssertEqual(orb.title, "出错了")
        XCTAssertTrue(orb.detail.contains("请先在设置中配置模型"), "实际：\(orb.detail)")
        XCTAssertFalse(orb.isAnimating)
    }

    // MARK: - 实时音量联动：voiceInputLevel 跟随 audioLevel，并分档推送到灵动岛

    func testVoiceInputLevelFollowsAudioLevelAndDrivesOrbAndLiveActivity() async {
        let harness = AppTestHarness(settings: orbSettings(enabled: true, autoStartTask: false))
        let live = harness.liveSpeech
        let activity = harness.liveActivity
        let model = harness.model

        let started = await startOrbListening(model)
        XCTAssertTrue(started)
        XCTAssertEqual(model.voiceInputLevel, 0, accuracy: 0.0001, "静默时音量为 0")

        // 后台聆听：音量拉高后 voiceInputLevel 上升，并低频分档推送到灵动岛
        model.onScenePhaseChange(.inactive)
        XCTAssertTrue(activity.isActive)
        live.audioLevel = 0.95
        let rose = await waitUntil(timeout: 2) {
            model.voiceInputLevel > 0.5 && (activity.lastStatus?.audioLevel ?? 0) >= 0.66
        }
        XCTAssertTrue(rose, "实际音量：\(model.voiceInputLevel)，灵动岛：\(String(describing: activity.lastStatus?.audioLevel))")
        XCTAssertEqual(activity.lastStatus?.phase, .listening)
        XCTAssertLessThanOrEqual(
            activity.updateStatuses.count, 25,
            "灵动岛音量推送必须限流，不能按 20 Hz 高频刷新（实际 \(activity.updateStatuses.count) 次）"
        )

        // 安静下来：音量回落，灵动岛档位回到 0
        live.audioLevel = 0
        let fell = await waitUntil(timeout: 3) {
            model.voiceInputLevel < 0.15 && (activity.lastStatus?.audioLevel ?? 1) == 0
        }
        XCTAssertTrue(fell, "实际音量：\(model.voiceInputLevel)，灵动岛：\(String(describing: activity.lastStatus?.audioLevel))")

        // 停止语音：音量复位
        model.onScenePhaseChange(.active)
        model.toggleVoiceOrb()
        XCTAssertEqual(model.voiceInputLevel, 0, accuracy: 0.0001)
        harness.keeper.stop()
    }

    // MARK: - 灵动岛展示条件：语音开→后台显示；语音关→后台不显示

    func testVoiceOnBackgroundShowsLiveActivityAndVoiceOffBackgroundDoesNot() async {
        let harness = AppTestHarness(settings: orbSettings(enabled: true, autoStartTask: false))
        let live = harness.liveSpeech
        let activity = harness.liveActivity
        let model = harness.model

        let started = await startOrbListening(model)
        XCTAssertTrue(started)

        // 语音监听开启时退到后台：灵动岛展示聆听状态
        model.onScenePhaseChange(.inactive)
        XCTAssertTrue(activity.isActive, "语音监听开启时退后台应展示实时活动")
        XCTAssertEqual(activity.startStatuses.count, 1)
        XCTAssertEqual(activity.startStatuses.first?.phase, .listening)
        XCTAssertTrue(activity.startStatuses.first?.headline.contains("正在聆听") ?? false)

        model.onScenePhaseChange(.background)
        XCTAssertTrue(activity.isActive)
        XCTAssertEqual(activity.startStatuses.count, 1, "进入后台不重复创建活动")
        live.emit(.partial("打开设置"))
        XCTAssertEqual(activity.lastStatus?.phase, .listening)
        XCTAssertEqual(activity.lastStatus?.detail, "打开设置")

        // 回到前台：移除活动
        model.onScenePhaseChange(.active)
        XCTAssertFalse(activity.isActive)
        XCTAssertEqual(activity.endCallCount, 1)

        // 点击语音球停止语音，再退到后台：灵动岛不显示任何内容（不新建、不残留）
        model.toggleVoiceOrb()
        XCTAssertFalse(model.isVoiceEnabled)
        XCTAssertFalse(model.isLiveListening)
        model.onScenePhaseChange(.inactive)
        XCTAssertFalse(activity.isActive, "语音关闭后 inactive 不创建活动")
        model.onScenePhaseChange(.background)
        XCTAssertFalse(activity.isActive, "语音关闭后后台灵动岛不残留")
        XCTAssertEqual(activity.startStatuses.count, 1, "结束后不应再次创建活动")
        XCTAssertEqual(activity.endCallCount, 1)

        harness.keeper.stop()
    }

    func testVoiceOffTaskRunningInBackgroundShowsStatusThenEndsActivityAfterCompletion() async {
        let previousHold = AppModel.liveActivityTerminalHold
        AppModel.liveActivityTerminalHold = 0.25
        defer { AppModel.liveActivityTerminalHold = previousHold }

        let llm = FakeLlm(fastResponses: ["click 10 20\n", "done \"好了\"\n"])
        let executor = FakeExecutor()
        let gate = AsyncGate()
        executor.startGate = gate
        let harness = AppTestHarness(settings: orbSettings(enabled: false), llm: llm, executor: executor)
        let activity = harness.liveActivity
        let model = harness.model
        XCTAssertFalse(model.isVoiceEnabled)

        model.taskInput = "打开设置"
        model.startTask()
        let acting = await waitUntil(timeout: 4) { executor.startCount == 1 }
        XCTAssertTrue(acting)

        // 语音关闭但任务运行中退后台：按任务状态展示
        model.onScenePhaseChange(.inactive)
        XCTAssertTrue(activity.isActive, "任务运行中退后台应展示灵动岛")
        XCTAssertEqual(activity.startStatuses.first?.phase, .acting)
        XCTAssertEqual(activity.lastStatus?.canStop, true)
        XCTAssertEqual(activity.lastStatus?.goal, "打开设置")
        XCTAssertEqual(model.voiceOrbPresentation.phase, .acting)

        gate.open()
        let completed = await waitUntil(timeout: 4) { model.phase == .completed(summary: "好了") && !model.isRunning }
        XCTAssertTrue(completed)
        XCTAssertEqual(activity.lastStatus?.phase, .completed, "完成瞬间显示已完成（短暂停留）")

        // 语音关闭：终态短暂停留后结束灵动岛活动，不显示待命条目
        let ended = await waitUntil(timeout: 2) { !activity.isActive }
        XCTAssertTrue(ended, "语音关闭时任务完成后应结束灵动岛活动")
        XCTAssertEqual(activity.endCallCount, 1)
        XCTAssertEqual(model.voiceOrbPresentation.phase, .completed, "语音球保持显示完成结果")
        XCTAssertFalse(model.voiceOrbPresentation.isAnimating)
    }

    func testStoppingVoiceDuringRunningTaskStopsTaskThenLiveActivityEnds() async {
        let previousHold = AppModel.liveActivityTerminalHold
        AppModel.liveActivityTerminalHold = 0.2
        defer { AppModel.liveActivityTerminalHold = previousHold }

        let llm = FakeLlm(blockingFast: true)
        let harness = AppTestHarness(settings: orbSettings(enabled: true, autoStartTask: true), llm: llm)
        let live = harness.liveSpeech
        let activity = harness.liveActivity
        let model = harness.model

        let started = await startOrbListening(model)
        XCTAssertTrue(started)

        // 语音指令自动开始任务
        live.emit(.final("打开设置"))
        let running = await waitUntil(timeout: 4) { llm.fastCallCount == 1 && model.isRunning }
        XCTAssertTrue(running)
        XCTAssertEqual(model.voiceOrbPresentation.phase, .thinking)

        // 退后台：按任务运行中展示（可停止）
        model.onScenePhaseChange(.inactive)
        XCTAssertTrue(activity.isActive)
        XCTAssertEqual(activity.startStatuses.first?.phase, .thinking)
        XCTAssertEqual(activity.startStatuses.first?.canStop, true)
        XCTAssertEqual(activity.startStatuses.first?.goal, "打开设置")

        // 任务运行中用户点语音球关闭语音：按现有停止任务逻辑先停止任务
        model.toggleVoiceOrb()
        XCTAssertFalse(model.isVoiceEnabled)
        XCTAssertFalse(model.isLiveListening)
        let stopped = await waitUntil(timeout: 3) { model.phase == .stopped && !model.isRunning }
        XCTAssertTrue(stopped, "关闭语音时应停止正在运行的任务")
        XCTAssertEqual(activity.lastStatus?.phase, .stopped)
        XCTAssertEqual(activity.lastStatus?.canStop, false)

        // 终态保持期后结束活动；语音球保留已停止结果（直到下一次操作）
        let ended = await waitUntil(timeout: 2) { !activity.isActive }
        XCTAssertTrue(ended, "语音关闭且任务停止后应结束灵动岛活动")
        XCTAssertEqual(activity.endCallCount, 1)
        XCTAssertEqual(model.voiceOrbPresentation.phase, .stopped)
    }

    func testStartingVoiceDuringRunningTaskEnablesBargeIn() async {
        let llm = FakeLlm(fastResponses: ["click 10 20\n", "click 30 40\n", "done \"新任务完成\"\n"])
        let executor = FakeExecutor()
        let gate = AsyncGate()
        executor.startGate = gate
        let harness = AppTestHarness(settings: orbSettings(enabled: true, autoStartTask: true), llm: llm, executor: executor)
        let live = harness.liveSpeech
        let model = harness.model

        // 文字任务开始（语音关闭，任务运行中）
        model.taskInput = "打开设置"
        model.startTask()
        let inAction = await waitUntil(timeout: 4) { executor.startCount == 1 }
        XCTAssertTrue(inAction)
        XCTAssertFalse(model.isLiveListening)

        // 任务运行中点语音球：开启监听（允许任务期间开启）
        model.toggleVoiceOrb()
        let listening = await waitUntil { model.isLiveListening }
        XCTAssertTrue(listening, "任务运行中点击语音球也能开启监听以接收新指令")
        XCTAssertTrue(model.isVoiceEnabled)
        XCTAssertEqual(model.voiceOrbPresentation.phase, .acting, "语音球仍优先反映任务执行状态")

        // 说出新指令：barge-in 中止当前任务并开始新任务（新任务停在第二个动作上，保持运行中）
        live.emit(.final("打开微信"))
        let switched = await waitUntil(timeout: 4) {
            llm.fastCallCount == 2
                && model.steps.contains { $0.kind == .user && $0.text == "打开微信" }
                && model.steps.contains { $0.kind == .action && $0.text == "click 30 40" }
        }
        XCTAssertTrue(switched, "任务中开启的监听识别到新指令应中止旧任务并开始新任务")
        XCTAssertGreaterThanOrEqual(llm.cancelCount, 1)
        XCTAssertTrue(model.isRunning)
        XCTAssertEqual(model.taskHistory.filter { $0.isRunning }.count, 1)

        gate.open()
        let finished = await waitUntil(timeout: 4) { !model.isRunning && model.phase == .completed(summary: "新任务完成") }
        XCTAssertTrue(finished, "实际阶段：\(String(describing: model.phase))")
        XCTAssertTrue(model.isLiveListening, "新任务完成后继续聆听")
        harness.keeper.stop()
    }
}
