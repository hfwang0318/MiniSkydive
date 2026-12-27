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
        XCTAssertEqual(activity.startStatuses.first?.detail, "说完填入输入框", "关闭自动开始时提示只填入输入框")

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

    func testBackgroundWithoutInactiveStillAttemptsToStart() async {
        let harness = AppTestHarness(settings: appTestSettings())
        let activity = harness.liveActivity
        let model = harness.model

        // 某些路径可能直接进入 background（没有经过 inactive 回调）：后台再做一次兜底尝试
        model.onScenePhaseChange(.background)
        XCTAssertTrue(activity.isActive)
        XCTAssertEqual(activity.startStatuses.count, 1)
        XCTAssertEqual(activity.startStatuses.first?.phase, .idle)

        model.onScenePhaseChange(.active)
        XCTAssertFalse(activity.isActive)
        XCTAssertEqual(activity.endCallCount, 1)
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

    func testIdleStatusWhenBackgroundedWithoutListeningOrTask() async {
        // 默认设置：ASR 未启用、没有任务在跑
        let harness = AppTestHarness(settings: appTestSettings())
        let activity = harness.liveActivity
        let model = harness.model

        model.onScenePhaseChange(.inactive)
        XCTAssertEqual(activity.startStatuses.first?.phase, .idle)
        XCTAssertEqual(activity.startStatuses.first?.headline, "待命中")

        model.onScenePhaseChange(.background)
        XCTAssertEqual(activity.startStatuses.count, 1)
        XCTAssertEqual(activity.lastStatus?.phase, .idle, "后台待命时保持待命中状态")

        model.onScenePhaseChange(.active)
        XCTAssertFalse(activity.isActive)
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
        XCTAssertEqual(activity.startStatuses.first?.phase, .idle)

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

        // 任务一结束就已恢复聆听（resume 原会话，不新开麦克风）
        XCTAssertTrue(model.isLiveListening, "后台任务完成后应立即恢复聆听，继续听下一轮指示")
        XCTAssertFalse(model.isLiveSuspended)
        XCTAssertEqual(live.suspendCallCount, 1)
        XCTAssertEqual(live.resumeCallCount, 1)
        XCTAssertEqual(live.cancelCallCount, 0)
        XCTAssertEqual(live.startCallCount, 1, "恢复聆听不应在后台新开麦克风")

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

    func testResumeFailureKeepsCompletedAndRestartsInForeground() async {
        let previousHold = AppModel.liveActivityTerminalHold
        AppModel.liveActivityTerminalHold = 0.1
        defer { AppModel.liveActivityTerminalHold = previousHold }

        let llm = FakeLlm(fastResponses: ["done \"好了\"\n"])
        let harness = AppTestHarness(settings: liveSettings(enabled: true, autoStartTask: true), llm: llm)
        let live = harness.liveSpeech
        live.resumeResult = false // 模拟音频会话在任务期间失效（如被来电打断）
        let activity = harness.liveActivity
        let model = harness.model

        model.ensureAutoLiveListening()
        let listening = await waitUntil { model.isLiveListening }
        XCTAssertTrue(listening)
        model.onScenePhaseChange(.inactive)
        model.onScenePhaseChange(.background)

        live.emit(.final("打开设置"))
        let finished = await waitUntil(timeout: 4) { model.phase == .completed(summary: "好了") && !model.isRunning }
        XCTAssertTrue(finished)
        let failedResume = await waitUntil { live.resumeCallCount == 1 && !model.isLiveSuspended }
        XCTAssertTrue(failedResume, "resume 失败后应清理暂停状态")
        XCTAssertFalse(model.isLiveListening, "会话失效时无法在后台继续监听")
        XCTAssertGreaterThanOrEqual(live.cancelCallCount, 1, "resume 失败后应取消失效会话")
        XCTAssertEqual(live.startCallCount, 1, "后台不应尝试新开麦克风")
        XCTAssertNil(model.statusMessage, "后台恢复失败不弹横幅，回到前台再重试")

        // 保持期过后仍停留在「已完成」（因为没有恢复聆听）
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(activity.lastStatus?.phase, .completed)

        // 回到前台：重新开始监听并移除实时活动
        model.onScenePhaseChange(.active)
        XCTAssertFalse(activity.isActive)
        let restarted = await waitUntil { model.isLiveListening && live.startCallCount == 2 }
        XCTAssertTrue(restarted, "回到前台后应重新开启监听")
        XCTAssertEqual(live.resumeCallCount, 1)
        XCTAssertEqual(model.taskInput, "")

        harness.keeper.stop()
    }

    // MARK: - 暂停会话的清理

    func testClearSessionWhileSuspendedCancelsSessionAndRestartsListening() async {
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
        XCTAssertTrue(model.isLiveSuspended)
        XCTAssertEqual(live.suspendCallCount, 1)
        XCTAssertEqual(live.cancelCallCount, 0)

        model.clearSession()

        XCTAssertFalse(model.isRunning)
        XCTAssertFalse(model.isLiveSuspended)
        XCTAssertEqual(live.cancelCallCount, 1, "清空会话应彻底关闭暂停中的麦克风会话")
        XCTAssertGreaterThanOrEqual(live.cancelCallCount, 1)
        // 回到前台空闲后自动重新开始监听
        let restarted = await waitUntil { model.isLiveListening && live.startCallCount == 2 }
        XCTAssertTrue(restarted, "清空会话后应重新开始实时监听")
        XCTAssertEqual(live.resumeCallCount, 0, "已取消的会话不应再 resume")

        harness.keeper.stop()
    }

    func testDisablingASRWhileSuspendedCancelsSession() async {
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
        XCTAssertTrue(model.isLiveSuspended)

        var updated = model.settings
        updated.asr.enabled = false
        model.saveSettings(updated)

        XCTAssertFalse(model.isLiveSuspended)
        XCTAssertFalse(model.isLiveListening)
        XCTAssertEqual(live.cancelCallCount, 1, "关闭语音识别应结束暂停中的会话")
        XCTAssertEqual(live.suspendCallCount, 1)

        model.stopTask()
        let stopped = await waitUntil(timeout: 3) { model.phase == .stopped && !model.isRunning }
        XCTAssertTrue(stopped)
        XCTAssertEqual(live.resumeCallCount, 0, "语音识别已关闭，任务结束不应恢复监听")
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
        XCTAssertEqual(activity.startStatuses.first?.phase, .idle)

        model.toggleRecording()
        let recording = await waitUntil { model.isRecordingVoice }
        XCTAssertTrue(recording)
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
        XCTAssertEqual(activity.lastStatus?.phase, .idle, "转写完且未监听时回到待命中")
        XCTAssertTrue(activity.allStatuses.contains { $0.phase == .listening && $0.headline == "正在开启录音…" },
                      "启动麦克风阶段应显示正在开启录音：\(activity.allStatuses.map { "\($0.phase.rawValue):\($0.headline)" })")
    }
}
