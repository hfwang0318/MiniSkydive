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

    func testStartTaskKeepsLiveListeningAndIgnoresPartialsDuringTask() async {
        let llm = FakeLlm(blockingFast: true)
        let harness = AppTestHarness(settings: liveSettings(enabled: true, autoStartTask: false), llm: llm)
        let live = harness.liveSpeech
        let model = harness.model

        model.ensureAutoLiveListening()
        let started = await waitUntil { model.isLiveListening }
        XCTAssertTrue(started)
        live.emit(.partial("打开设置"))
        XCTAssertEqual(model.taskInput, "打开设置")

        model.startTask()
        let running = await waitUntil { llm.fastCallCount == 1 }
        XCTAssertTrue(running)

        XCTAssertTrue(model.isRunning)
        XCTAssertTrue(model.isLiveListening, "任务运行期间保持实时监听（不关麦克风会话），用于接收新指令")
        XCTAssertTrue(model.isRecordingVoice)
        XCTAssertEqual(live.cancelCallCount, 0, "开始任务不应关闭麦克风会话")
        XCTAssertEqual(live.startCallCount, 1, "全程复用同一个监听会话，不重新开麦")
        XCTAssertEqual(model.taskInput, "", "任务开始后输入框应清空")

        // 任务执行中：中间结果不写入界面，也不覆盖任务字幕
        live.emit(.partial("打开微信"))
        XCTAssertEqual(model.taskInput, "", "任务执行中不把中间结果写进输入框")
        XCTAssertFalse(model.caption.hasPrefix("正在聆听"), "任务执行中字幕不应被识别中间结果覆盖")

        // 关闭「识别到后立即开始任务」：新的一句只追加到输入框，不打断当前任务
        live.emit(.final("打开微信"))
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(llm.fastCallCount, 1, "关闭自动开始时新的一句不应中止当前任务")
        XCTAssertTrue(model.isRunning)
        XCTAssertEqual(model.taskInput, "打开微信", "新的一句应填进输入框，等当前任务结束后手动开始")

        model.stopTask()
        let stopped = await waitUntil(timeout: 3) { model.phase == .stopped && !model.isRunning }
        XCTAssertTrue(stopped, "实际阶段：\(model.phase)")
        XCTAssertTrue(model.isLiveListening, "任务结束后继续聆听，无需重新开麦")
        XCTAssertEqual(live.startCallCount, 1)
        XCTAssertEqual(live.cancelCallCount, 0)
        XCTAssertNil(model.statusMessage)

        // 任务结束后下一句照常听写（任务前的旧文本不会拼回来）
        live.emit(.partial("查看时间"))
        XCTAssertEqual(model.taskInput, "打开微信 查看时间")

        harness.keeper.stop()
    }

    // MARK: - 任务执行中收到新指令（barge-in）

    func testNewVoiceInstructionDuringRunningTaskAbortsCurrentActionAndStartsNewTask() async {
        let llm = FakeLlm(fastResponses: ["click 10 20\n", "done \"新任务完成\"\n"])
        let executor = FakeExecutor()
        let gate = AsyncGate()
        executor.startGate = gate
        let harness = AppTestHarness(settings: liveSettings(enabled: true, autoStartTask: true), llm: llm, executor: executor)
        let live = harness.liveSpeech
        let model = harness.model

        model.ensureAutoLiveListening()
        let started = await waitUntil { model.isLiveListening }
        XCTAssertTrue(started)

        live.emit(.final("打开设置"))
        // 旧任务：模型给出 click 指令，执行器停在门口（动作执行中）
        let inAction = await waitUntil(timeout: 4) { executor.startCount == 1 }
        XCTAssertTrue(inAction, "旧任务应开始执行动作")
        XCTAssertEqual(llm.fastCallCount, 1)
        XCTAssertTrue(model.steps.contains { $0.kind == .user && $0.text == "打开设置" })
        XCTAssertTrue(model.isRunning)

        // 动作执行中用户说出新的指令
        live.emit(.final("打开微信"))

        // 旧任务立即被中止：在途模型请求被取消，新任务以新指令为目标开始
        let switched = await waitUntil(timeout: 4) {
            llm.fastCallCount == 2
                && model.steps.contains { $0.kind == .user && $0.text == "打开微信" }
        }
        XCTAssertTrue(switched, "新指令应立即中止当前任务并开始新任务")
        XCTAssertGreaterThanOrEqual(llm.cancelCount, 1, "应取消旧任务在途的模型请求")
        XCTAssertFalse(model.steps.contains { $0.kind == .user && $0.text == "打开设置" }, "旧任务步骤应被新任务替换")
        XCTAssertFalse(model.steps.contains { $0.kind == .action }, "旧任务的动作步骤不应残留到新任务")

        let finished = await waitUntil(timeout: 4) {
            !model.isRunning && model.phase == .completed(summary: "新任务完成")
        }
        XCTAssertTrue(finished, "新任务应正常完成，实际阶段：\(String(describing: model.phase))")

        // 放行旧动作后，旧任务不应再产生任何步骤或事件
        let stepsAfterNewTask = model.steps
        gate.open()
        try? await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(model.steps, stepsAfterNewTask, "旧任务在被中止后不应再写入步骤")
        XCTAssertEqual(llm.fastCallCount, 2, "旧任务不应再调用模型")
        XCTAssertTrue(model.isLiveListening, "新任务完成后继续聆听")

        harness.keeper.stop()
    }

    func testNewVoiceInstructionDuringRunningTaskAppendsToInputWhenAutoStartDisabled() async {
        // 关闭「识别到后立即开始任务」：任务执行中说到新的一句时不打断任务，只追加到任务输入框
        let llm = FakeLlm(fastResponses: ["click 10 20\n", "done \"旧任务完成\"\n"])
        let executor = FakeExecutor()
        let gate = AsyncGate()
        executor.startGate = gate
        let harness = AppTestHarness(settings: liveSettings(enabled: true, autoStartTask: false), llm: llm, executor: executor)
        let live = harness.liveSpeech
        let model = harness.model

        model.ensureAutoLiveListening()
        let started = await waitUntil { model.isLiveListening }
        XCTAssertTrue(started)

        // 自动开始关闭：需手动开始任务
        model.taskInput = "打开设置"
        model.startTask()
        let inAction = await waitUntil(timeout: 4) { executor.startCount == 1 }
        XCTAssertTrue(inAction, "旧任务应开始执行动作")

        live.emit(.final("打开微信"))
        // 中间结果与收尾的新句子都不应打断任务
        XCTAssertTrue(model.isRunning, "自动开始关闭时新指令不应中止当前任务")
        XCTAssertEqual(llm.fastCallCount, 1, "不应为任务中的新句子发起新的模型请求")
        let inputUpdated = await waitUntil(timeout: 2) { model.taskInput == "打开微信" }
        XCTAssertTrue(inputUpdated, "新句子应填入任务输入框，实际：\(model.taskInput)")

        live.emit(.partial("别的"))
        XCTAssertEqual(model.taskInput, "打开微信", "任务执行中的中间结果不应改动输入框")

        gate.open()
        let finished = await waitUntil(timeout: 4) { !model.isRunning && model.phase == .completed(summary: "旧任务完成") }
        XCTAssertTrue(finished, "旧任务应正常完成，实际阶段：\(String(describing: model.phase))")
        XCTAssertTrue(model.isLiveListening, "任务完成后继续聆听")
        XCTAssertEqual(model.taskInput, "打开微信", "任务完成后保留待手动开始的新指令")

        harness.keeper.stop()
    }

    func testNewVoiceInstructionIgnoredByBargeInWhenManuallyPausedTaskNotRunning() async {
        // 防御性：未在运行时（空闲）新指令仍走原有“识别到后自动开始/填入输入框”路径
        let llm = FakeLlm(fastResponses: ["done \"好了\"\n"])
        let harness = AppTestHarness(settings: liveSettings(enabled: true, autoStartTask: true), llm: llm)
        let live = harness.liveSpeech
        let model = harness.model

        model.ensureAutoLiveListening()
        let started = await waitUntil { model.isLiveListening }
        XCTAssertTrue(started)
        live.emit(.final("打开设置"))
        let ran = await waitUntil(timeout: 4) { llm.fastCallCount == 1 }
        XCTAssertTrue(ran)
        let finished = await waitUntil(timeout: 4) { !model.isRunning && model.phase == .completed(summary: "好了") }
        XCTAssertTrue(finished)
        XCTAssertTrue(model.isLiveListening)

        // 完成后再听下一句：仍直接开始新任务
        live.emit(.partial("打开微信"))
        live.emit(.final("打开微信"))
        let second = await waitUntil(timeout: 4) {
            llm.fastCallCount == 2 && model.steps.contains { $0.kind == .user && $0.text == "打开微信" }
        }
        XCTAssertTrue(second, "完成后空闲状态下的下一句应照常开始新任务")
        let secondDone = await waitUntil(timeout: 4) { !model.isRunning }
        XCTAssertTrue(secondDone)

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

        XCTAssertEqual(live.cancelCallCount, 0, "开始任务不应关闭麦克风会话")
        XCTAssertTrue(model.isLiveListening, "任务运行期间保持监听（用于接收新指令）")
        XCTAssertEqual(model.taskInput, "", "任务开始后输入框应清空")
        let ran = await waitUntil(timeout: 4) {
            llm.fastCallCount == 1 && model.steps.contains { $0.kind == .user && $0.text == "打开设置" }
        }
        XCTAssertTrue(ran, "应把识别到的文本作为任务目标立即开始任务")
        let finished = await waitUntil(timeout: 4) { !model.isRunning && model.phase == .completed(summary: "好了") }
        XCTAssertTrue(finished, "实际阶段：\(String(describing: model.phase))")
        XCTAssertTrue(model.isLiveListening, "任务结束后继续监听下一句")
        XCTAssertEqual(live.startCallCount, 1, "全程复用同一个监听会话，不重新开启麦克风")
        XCTAssertEqual(live.cancelCallCount, 0)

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
        // 任务期间保持监听、不关闭也不新开麦克风会话（iOS 不允许后台新开），完成后直接继续听下一句
        XCTAssertTrue(model.isLiveListening, "后台任务结束后应继续聆听")
        XCTAssertEqual(live.cancelCallCount, 0, "任务期间不应关闭麦克风会话")
        XCTAssertEqual(live.startCallCount, 1, "后台不应尝试新开麦克风")
        XCTAssertNil(model.statusMessage, "后台继续聆听不应出现启动失败错误")

        // 回到前台后继续监听，不重复启动
        model.onScenePhaseChange(.active)
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(model.isLiveListening)
        XCTAssertEqual(live.startCallCount, 1)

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

    // MARK: - 真机冷启动自动监听重试

    func testAutoListenRetriesOnceAfterTransientAudioStartFailure() async {
        let harness = AppTestHarness(settings: liveSettings(enabled: true))
        let live = harness.liveSpeech
        let model = harness.model
        live.queuedStartErrors = [
            ASRError.unavailable("无法启动麦克风：未能完成操作。(com.apple.coreaudio.avfaudio 错误 2003329396。)")
        ]

        model.ensureAutoLiveListening()
        let started = await waitUntil(timeout: 3) {
            model.isLiveListening && model.isRecordingVoice
        }
        XCTAssertTrue(started, "冷启动首次音频启动失败后应延迟重试一次并成功")
        XCTAssertEqual(live.startCallCount, 2)
        XCTAssertNil(model.statusMessage, "重试期间不应先弹错误横幅")
        XCTAssertFalse(model.isTranscribing)
        XCTAssertTrue(model.caption.contains("正在聆听"))

        harness.keeper.stop()
    }

    func testAutoListenShowsErrorAfterRetryAlsoFailsAndPausesAutoRetry() async {
        let harness = AppTestHarness(settings: liveSettings(enabled: true))
        let live = harness.liveSpeech
        let model = harness.model
        let transient = ASRError.unavailable("无法启动麦克风：模拟音频失败")
        live.queuedStartErrors = [transient, transient]

        model.ensureAutoLiveListening()
        let failed = await waitUntil(timeout: 3) {
            model.statusMessage?.contains("无法开始语音输入") ?? false
        }
        XCTAssertTrue(failed, "重试仍失败后应显示错误")
        XCTAssertEqual(live.startCallCount, 2, "只自动重试一次")
        XCTAssertFalse(model.isLiveListening)

        model.ensureAutoLiveListening()
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(live.startCallCount, 2, "重试失败后应暂停自动重试，等待用户点麦克风")

        harness.keeper.stop()
    }

    func testAutoListenDoesNotRetryPermissionDenied() async {
        let harness = AppTestHarness(settings: liveSettings(enabled: true))
        let live = harness.liveSpeech
        let model = harness.model
        live.startError = ASRError.permissionDenied

        model.ensureAutoLiveListening()
        let failed = await waitUntil(timeout: 2) {
            model.statusMessage?.contains("无法开始语音输入") ?? false
        }
        XCTAssertTrue(failed)
        try? await Task.sleep(nanoseconds: 650_000_000)
        XCTAssertEqual(live.startCallCount, 1, "权限被拒不应自动重试")
        XCTAssertFalse(model.isLiveListening)

        harness.keeper.stop()
    }
}
