import XCTest
@testable import MiniSkydiveIOS

@MainActor
final class AppModelLiveVoiceTests: XCTestCase {

    private func liveSettings(enabled: Bool = true,
                              language: String = "zh",
                              keepAliveEnabled: Bool = true,
                              autoStartTask: Bool = false) -> AppSettings {
        var settings = appTestSettings(keepAliveEnabled: keepAliveEnabled)
        settings.asr = ASRSettings(provider: .system, enabled: enabled, language: language, autoStartTask: autoStartTask)
        return settings
    }

    private func startListening(_ model: AppModel) async -> Bool {
        model.toggleRecording()
        return await waitUntil { model.isLiveListening && model.isRecordingVoice }
    }

    // MARK: - 实时流式：中间结果与最终结果

    func testStreamingPartialsAndFinalsUpdateInputAndKeepListening() async {
        let harness = AppTestHarness(settings: liveSettings())
        let live = harness.liveSpeech
        let model = harness.model
        model.startKeepAlive()
        XCTAssertTrue(model.keepAliveRunning, "前置：保活在运行")

        let started = await startListening(model)
        XCTAssertTrue(started, "应进入实时监听，实际状态：\(model.statusMessage ?? "")")
        XCTAssertEqual(live.startCallCount, 1)
        XCTAssertEqual(live.lastLanguage, "zh", "应把设置里的语言传给识别器")
        XCTAssertFalse(model.keepAliveRunning, "监听前应暂停静音保活，避免争抢音频会话")
        XCTAssertTrue(model.caption.contains("正在聆听"), "实际：\(model.caption)")

        live.emit(.partial("打开"))
        XCTAssertEqual(model.taskInput, "打开", "中间结果应实时填入输入框")
        XCTAssertTrue(model.caption.contains("正在聆听：打开"))

        live.emit(.partial("打开微信"))
        XCTAssertEqual(model.taskInput, "打开微信", "中间结果应整体替换而不是追加")

        live.emit(.final("打开微信"))
        XCTAssertEqual(model.taskInput, "打开微信")
        XCTAssertEqual(model.caption, "已识别：打开微信")
        XCTAssertTrue(model.isLiveListening, "一句结束后应继续保持监听")
        XCTAssertTrue(model.isRecordingVoice)

        // 自动续听：下一句的中间结果追加在已确认文本之后
        live.emit(.partial("然后"))
        XCTAssertEqual(model.taskInput, "打开微信 然后")
        live.emit(.final("然后打开设置"))
        XCTAssertEqual(model.taskInput, "打开微信 然后打开设置")
        XCTAssertEqual(model.caption, "已识别：然后打开设置")
        XCTAssertTrue(model.isLiveListening)
        XCTAssertNil(model.statusMessage)

        harness.keeper.stop()
    }

    func testFinalAppendsToExistingInput() async {
        let harness = AppTestHarness(settings: liveSettings())
        let live = harness.liveSpeech
        let model = harness.model
        model.taskInput = "  打开设置  "

        let started = await startListening(model)
        XCTAssertTrue(started)

        live.emit(.partial("查看电池"))
        XCTAssertEqual(model.taskInput, "打开设置 查看电池", "实时预览应保留原有输入")
        live.emit(.final("查看电池电量"))
        XCTAssertEqual(model.taskInput, "打开设置 查看电池电量")
    }

    // MARK: - 失败路径可见

    func testLiveStartFailureShowsErrorAndRestoresKeepAlive() async {
        let live = FakeLiveSpeechRecognizer()
        live.startError = ASRError.permissionDenied
        let harness = AppTestHarness(settings: liveSettings(), liveSpeech: live)
        let model = harness.model
        model.startKeepAlive()

        await model.startLiveListening(auto: false)

        XCTAssertFalse(model.isRecordingVoice)
        XCTAssertFalse(model.isLiveListening)
        XCTAssertFalse(model.isStartingRecording)
        XCTAssertEqual(model.statusMessageStyle, .error)
        XCTAssertTrue(model.statusMessage?.contains("无法开始语音输入") ?? false, "实际：\(model.statusMessage ?? "nil")")
        XCTAssertTrue(model.statusMessage?.contains("语音识别权限") ?? false, "实际：\(model.statusMessage ?? "nil")")
        XCTAssertTrue(model.keepAliveRunning, "启动失败后应恢复保活")
        XCTAssertEqual(live.startCallCount, 1)

        // 启动失败后暂停自动重试，避免反复弹权限框
        model.ensureAutoLiveListening()
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(live.startCallCount, 1, "启动失败后不应自动反复重试")

        harness.keeper.stop()
    }

    func testLiveFailureMidSessionShowsErrorAndRestoresKeepAlive() async {
        let harness = AppTestHarness(settings: liveSettings())
        let live = harness.liveSpeech
        let model = harness.model
        model.startKeepAlive()
        let started = await startListening(model)
        XCTAssertTrue(started)

        live.emit(.final("第一句"))
        live.emit(.partial("第二"))
        live.emit(.failed("系统语音识别不可用：模拟错误"))

        XCTAssertEqual(model.statusMessage, "语音识别失败：系统语音识别不可用：模拟错误")
        XCTAssertEqual(model.statusMessageStyle, .error)
        XCTAssertFalse(model.isRecordingVoice)
        XCTAssertFalse(model.isLiveListening)
        XCTAssertFalse(model.isTranscribing)
        XCTAssertTrue(model.keepAliveRunning, "识别出错后应恢复保活")
        XCTAssertEqual(model.taskInput, "第一句 第二", "出错时保留已显示的内容")

        model.ensureAutoLiveListening()
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(live.startCallCount, 1, "出错后不自动重试，等待用户点麦克风")

        harness.keeper.stop()
    }

    // MARK: - 手动暂停 / 继续

    func testToggleMicStopsLiveListeningAndPausesAutoRestart() async {
        let harness = AppTestHarness(settings: liveSettings())
        let live = harness.liveSpeech
        let model = harness.model
        model.startKeepAlive()
        let started = await startListening(model)
        XCTAssertTrue(started)

        live.emit(.partial("打开设置"))
        model.toggleRecording()

        XCTAssertEqual(live.finishCallCount, 1, "再次点麦克风应结束监听")
        XCTAssertTrue(model.isTranscribing, "结束中应显示进度")
        XCTAssertEqual(model.caption, "正在结束语音输入…")

        live.emit(.final("打开设置"))
        live.emit(.ended)

        XCTAssertFalse(model.isRecordingVoice)
        XCTAssertFalse(model.isLiveListening)
        XCTAssertFalse(model.isTranscribing)
        XCTAssertEqual(model.taskInput, "打开设置")
        XCTAssertEqual(model.caption, "已识别：打开设置")
        XCTAssertTrue(model.keepAliveRunning, "停止监听后应恢复保活")

        // 手动暂停后不自动续听
        model.ensureAutoLiveListening()
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(live.startCallCount, 1, "手动暂停后不应自动重新开始监听")

        // 再点一次麦克风恢复
        model.toggleRecording()
        let restarted = await waitUntil { model.isLiveListening }
        XCTAssertTrue(restarted)
        XCTAssertEqual(live.startCallCount, 2)

        harness.keeper.stop()
    }

    // MARK: - 自动监听（像 macOS 端一样开启后随时听）

    func testAutoListeningStartsWhenEnabledWithSystemProvider() async {
        let harness = AppTestHarness(settings: liveSettings(enabled: true, language: "zh-CN"))
        let live = harness.liveSpeech
        let model = harness.model

        model.ensureAutoLiveListening()
        let started = await waitUntil { model.isLiveListening }
        XCTAssertTrue(started, "启用 ASR + iOS 自带识别时应自动开始实时监听")
        XCTAssertEqual(live.startCallCount, 1)
        XCTAssertEqual(live.lastLanguage, "zh-CN")
        XCTAssertTrue(model.caption.contains("正在聆听"))
        XCTAssertTrue(model.isVoiceBusy, "监听中 isVoiceBusy 应为 true")

        harness.keeper.stop()
    }

    func testAutoListeningSkippedWhenDisabledOrCloudProvider() async {
        let disabledHarness = AppTestHarness(settings: liveSettings(enabled: false))
        disabledHarness.model.ensureAutoLiveListening()
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(disabledHarness.liveSpeech.startCallCount, 0, "未启用 ASR 不应自动监听")

        var cloud = appTestSettings()
        cloud.asr = ASRSettings(provider: .openAICompatible, enabled: true,
                                baseURL: "https://asr.test/v1", apiKey: "", model: "whisper-1")
        let cloudHarness = AppTestHarness(settings: cloud)
        cloudHarness.model.ensureAutoLiveListening()
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(cloudHarness.liveSpeech.startCallCount, 0, "云端 ASR 不支持实时流式，不应自动监听")
    }

    func testClearSessionCancelsLiveListeningAndAutoRestarts() async {
        let harness = AppTestHarness(settings: liveSettings(enabled: true))
        let live = harness.liveSpeech
        let model = harness.model

        model.ensureAutoLiveListening()
        let started = await waitUntil { model.isLiveListening }
        XCTAssertTrue(started)
        live.emit(.partial("临时文本"))
        XCTAssertEqual(model.taskInput, "临时文本")

        model.clearSession()

        XCTAssertEqual(live.cancelCallCount, 1, "清空会话应取消当前实时监听")
        XCTAssertEqual(model.taskInput, "", "清空会话应清空输入框")
        let restarted = await waitUntil { model.isLiveListening && live.startCallCount == 2 }
        XCTAssertTrue(restarted, "清空后应自动重新开始监听")
        XCTAssertEqual(model.caption, "正在聆听，随时说话（点麦克风暂停）…")

        harness.keeper.stop()
    }

    func testStartTaskSuspendsLiveListeningAndResumesAfterTaskEnds() async {
        let llm = FakeLlm(fastResponses: ["done \"好了\"\n"])
        let harness = AppTestHarness(settings: liveSettings(enabled: true), llm: llm)
        let live = harness.liveSpeech
        let model = harness.model

        model.ensureAutoLiveListening()
        let started = await waitUntil { model.isLiveListening }
        XCTAssertTrue(started)
        live.emit(.partial("打开设置"))
        XCTAssertEqual(model.taskInput, "打开设置")

        model.startTask()

        XCTAssertEqual(live.suspendCallCount, 1, "开始任务时应暂停识别但保留麦克风会话")
        XCTAssertEqual(live.cancelCallCount, 0, "不应彻底关闭麦克风会话（否则后台无法恢复）")
        XCTAssertTrue(model.isLiveSuspended)
        XCTAssertFalse(model.isLiveListening)
        XCTAssertFalse(model.isRecordingVoice)
        XCTAssertNil(model.statusMessage, "暂停识别不应弹错误")

        let finished = await waitUntil(timeout: 4) { !model.isRunning }
        XCTAssertTrue(finished, "任务应正常结束")
        XCTAssertEqual(model.phase, .completed(summary: "好了"))

        let resumed = await waitUntil { model.isLiveListening && live.resumeCallCount == 1 }
        XCTAssertTrue(resumed, "任务结束后应立即恢复实时监听（复用原会话，不重新开启麦克风）")
        XCTAssertFalse(model.isLiveSuspended)
        XCTAssertEqual(live.startCallCount, 1, "恢复应走 resume，而不是重新 start")
        XCTAssertTrue(model.caption.contains("正在聆听"), "实际：\(model.caption)")

        // 恢复后事件仍走原会话回调，继续听下一句
        live.emit(.partial("再看时间"))
        XCTAssertEqual(model.taskInput, "再看时间")

        harness.keeper.stop()
    }

    func testBackgroundKeepsLiveListeningRunning() async {
        let harness = AppTestHarness(settings: liveSettings(enabled: true))
        let live = harness.liveSpeech
        let model = harness.model
        model.startKeepAlive()

        model.ensureAutoLiveListening()
        let started = await waitUntil { model.isLiveListening }
        XCTAssertTrue(started)
        XCTAssertFalse(model.keepAliveRunning, "监听中静音保活应暂停")
        live.emit(.partial("后台文本"))

        model.onScenePhaseChange(.background)
        try? await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertTrue(model.isLiveListening, "退后台应继续实时监听，不能取消")
        XCTAssertTrue(model.isRecordingVoice)
        XCTAssertEqual(live.cancelCallCount, 0, "退后台不应取消实时监听")
        XCTAssertEqual(model.taskInput, "后台文本", "退后台后已识别的内容应保留")
        XCTAssertFalse(model.keepAliveRunning, "实时监听占用音频会话，无需静音保活")

        live.emit(.final("后台文本"))
        XCTAssertEqual(model.taskInput, "后台文本")
        XCTAssertEqual(model.caption, "已识别：后台文本")

        model.onScenePhaseChange(.active)
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(live.startCallCount, 1, "回前台不应重复启动监听")
        XCTAssertTrue(model.isLiveListening)

        // 手动暂停后再退后台：此时才应由静音保活接管音频
        model.toggleRecording()
        live.emit(.final("后台文本"))
        live.emit(.ended)
        XCTAssertFalse(model.isLiveListening)
        model.onScenePhaseChange(.background)
        XCTAssertTrue(model.keepAliveRunning, "未监听时退后台应由静音保活接管")

        harness.keeper.stop()
    }

    // MARK: - 识别到后立即开始任务

    func testLiveFinalImmediatelyStartsTaskAndResumesListeningAfterTask() async {
        let llm = FakeLlm(fastResponses: ["done \"好了\"\n"])
        let harness = AppTestHarness(settings: liveSettings(enabled: true, autoStartTask: true), llm: llm)
        let live = harness.liveSpeech
        let model = harness.model

        model.ensureAutoLiveListening()
        let started = await waitUntil { model.isLiveListening }
        XCTAssertTrue(started)

        live.emit(.partial("打开设置"))
        XCTAssertEqual(llm.fastCallCount, 0, "中间结果阶段不应开始任务")
        XCTAssertFalse(model.isRunning)

        live.emit(.final("打开设置"))

        XCTAssertEqual(live.suspendCallCount, 1, "识别完成后应暂停识别（保留麦克风会话）以开始任务")
        XCTAssertEqual(live.cancelCallCount, 0)
        XCTAssertTrue(model.isLiveSuspended)
        XCTAssertEqual(model.taskInput, "", "任务开始后输入框应清空")
        let ran = await waitUntil(timeout: 4) {
            llm.fastCallCount == 1 && model.steps.contains { $0.kind == .user && $0.text == "打开设置" }
        }
        XCTAssertTrue(ran, "应把识别到的文本作为任务目标立即开始任务")
        let finished = await waitUntil(timeout: 4) { !model.isRunning && model.phase == .completed(summary: "好了") }
        XCTAssertTrue(finished, "实际阶段：\(String(describing: model.phase))")
        let resumed = await waitUntil { model.isLiveListening && live.resumeCallCount == 1 }
        XCTAssertTrue(resumed, "任务结束后应继续监听下一句")
        XCTAssertEqual(live.startCallCount, 1, "恢复识别复用原会话，不重新开启麦克风")

        harness.keeper.stop()
    }

    func testLiveFinalDoesNotAutoStartWhenDisabled() async {
        let llm = FakeLlm(fastResponses: ["done \"好了\"\n"])
        let harness = AppTestHarness(settings: liveSettings(enabled: true, autoStartTask: false), llm: llm)
        let live = harness.liveSpeech
        let model = harness.model

        model.ensureAutoLiveListening()
        let started = await waitUntil { model.isLiveListening }
        XCTAssertTrue(started)
        live.emit(.partial("打开设置"))
        live.emit(.final("打开设置"))
        try? await Task.sleep(nanoseconds: 120_000_000)

        XCTAssertEqual(llm.fastCallCount, 0, "关闭自动开始后只填入输入框")
        XCTAssertTrue(model.isLiveListening)
        XCTAssertFalse(model.isRunning)
        XCTAssertEqual(model.taskInput, "打开设置")
        XCTAssertEqual(live.cancelCallCount, 0)

        harness.keeper.stop()
    }

    func testLiveFinalDoesNotAutoStartWhileManuallyFinishing() async {
        let llm = FakeLlm(fastResponses: ["done \"好了\"\n"])
        let harness = AppTestHarness(settings: liveSettings(enabled: true, autoStartTask: true), llm: llm)
        let live = harness.liveSpeech
        let model = harness.model

        model.ensureAutoLiveListening()
        let started = await waitUntil { model.isLiveListening }
        XCTAssertTrue(started)
        live.emit(.partial("打开设置"))
        model.toggleRecording()
        XCTAssertTrue(model.isTranscribing)

        live.emit(.final("打开设置"))
        live.emit(.ended)
        try? await Task.sleep(nanoseconds: 120_000_000)

        XCTAssertEqual(llm.fastCallCount, 0, "手动暂停监听时不应自动开始任务")
        XCTAssertFalse(model.isLiveListening)
        XCTAssertEqual(model.taskInput, "打开设置")
        XCTAssertEqual(model.caption, "已识别：打开设置")

        harness.keeper.stop()
    }

    func testLiveFinalAutoStartSkippedWhenModelUnconfiguredAndKeepsListening() async {
        var settings = liveSettings(enabled: true, autoStartTask: true)
        settings.llm.model = ""
        let llm = FakeLlm(fastResponses: ["done \"好了\"\n"])
        let harness = AppTestHarness(settings: settings, llm: llm)
        let live = harness.liveSpeech
        let model = harness.model

        model.ensureAutoLiveListening()
        let started = await waitUntil { model.isLiveListening }
        XCTAssertTrue(started)

        live.emit(.final("打开设置"))

        XCTAssertEqual(model.statusMessage, "请先在设置中配置模型 Base URL 与 Model")
        XCTAssertEqual(llm.fastCallCount, 0)
        XCTAssertTrue(model.isLiveListening, "模型未配置导致无法开始时仍应继续监听")
        XCTAssertEqual(model.taskInput, "打开设置")

        harness.keeper.stop()
    }

    func testBackgroundFinalAutoStartsTask() async {
        let llm = FakeLlm(fastResponses: ["done \"好了\"\n"])
        let harness = AppTestHarness(settings: liveSettings(enabled: true, autoStartTask: true), llm: llm)
        let live = harness.liveSpeech
        let model = harness.model

        model.ensureAutoLiveListening()
        let started = await waitUntil { model.isLiveListening }
        XCTAssertTrue(started)
        model.onScenePhaseChange(.background)

        live.emit(.final("打开设置"))

        let ran = await waitUntil(timeout: 4) {
            llm.fastCallCount == 1 && model.steps.contains { $0.kind == .user && $0.text == "打开设置" }
        }
        XCTAssertTrue(ran, "后台监听识别到指令后也应立即开始任务")
        let finished = await waitUntil(timeout: 4) { !model.isRunning && model.phase == .completed(summary: "好了") }
        XCTAssertTrue(finished, "实际阶段：\(String(describing: model.phase))")
        // 任务期间只是暂停识别（suspend）、音频会话保持活跃：任务结束回到聆听时只需 resume，
        // 不需要在后台新开麦克风会话（iOS 不允许，会报 CoreAudio 2003329396），也不应弹错误。
        let resumedInBackground = await waitUntil { model.isLiveListening && live.resumeCallCount == 1 }
        XCTAssertTrue(resumedInBackground, "后台任务结束后应立即恢复聆听（resume 原会话）")
        XCTAssertFalse(model.isLiveSuspended)
        XCTAssertEqual(live.suspendCallCount, 1)
        XCTAssertEqual(live.cancelCallCount, 0, "任务期间不应关闭麦克风会话")
        XCTAssertEqual(live.startCallCount, 1, "后台不应尝试新开麦克风（startLiveListening）")
        XCTAssertNil(model.statusMessage, "后台恢复聆听不应出现启动失败错误")

        // 回到前台后继续监听，不重复启动
        model.onScenePhaseChange(.active)
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(model.isLiveListening)
        XCTAssertEqual(live.startCallCount, 1)
        XCTAssertEqual(live.resumeCallCount, 1)

        harness.keeper.stop()
    }

    // MARK: - 云端 provider 仍走录音 → 转写

    func testCloudProviderToggleStillUsesRecorderNotLive() async {
        var settings = appTestSettings()
        settings.asr = ASRSettings(provider: .openAICompatible, enabled: true,
                                   baseURL: "https://asr.test/v1", apiKey: "asr-key", model: "whisper-1")
        let harness = AppTestHarness(settings: settings)
        let model = harness.model

        model.toggleRecording()
        let started = await waitUntil { model.isRecordingVoice }
        XCTAssertTrue(started)
        XCTAssertFalse(model.isLiveListening, "云端模式不应进入实时监听")
        XCTAssertEqual(harness.liveSpeech.startCallCount, 0)
        XCTAssertEqual(harness.voiceRecorder.startCallCount, 1)

        model.toggleRecording()
        let finished = await waitUntil { model.taskInput == "打开设置" && !model.isVoiceBusy }
        XCTAssertTrue(finished, "云端模式第二次点击应结束录音并转写")
        XCTAssertEqual(harness.asr.callCount, 1)

        harness.keeper.stop()
    }
}
