import XCTest
@testable import MiniSkydiveIOS

@MainActor
final class AppModelVoiceTests: XCTestCase {

    private func voiceSettings(enabled: Bool = true,
                               baseURL: String = "https://asr.test/v1",
                               model: String = "whisper-1",
                               keepAliveEnabled: Bool = true) -> AppSettings {
        var settings = appTestSettings(keepAliveEnabled: keepAliveEnabled)
        settings.asr = ASRSettings(
            provider: .openAICompatible,
            enabled: enabled,
            baseURL: baseURL,
            apiKey: "asr-key",
            model: model,
            language: "zh"
        )
        return settings
    }

    // MARK: - 前置校验

    func testStartRecordingRequiresASREnabled() async {
        let harness = AppTestHarness(settings: voiceSettings(enabled: false))
        let model = harness.model

        await model.startRecording()

        XCTAssertEqual(model.statusMessage, "请先在设置中启用语音识别（ASR）", "未启用 ASR 必须给出可见提示")
        XCTAssertEqual(model.statusMessageStyle, .warning)
        XCTAssertFalse(model.isRecordingVoice)
        XCTAssertEqual(harness.voiceRecorder.startCallCount, 0, "校验失败不应启动录音器")
        XCTAssertFalse(model.keepAliveRunning)
    }

    func testStartRecordingRequiresASRConfigured() async {
        let harness = AppTestHarness(settings: voiceSettings(enabled: true, baseURL: "   "))
        let model = harness.model

        await model.startRecording()

        XCTAssertNotNil(model.statusMessage, "未配置 ASR 必须给出可见错误")
        XCTAssertTrue(model.statusMessage?.contains("配置语音识别") ?? false, "实际：\(model.statusMessage ?? "nil")")
        XCTAssertEqual(model.statusMessageStyle, .error)
        XCTAssertFalse(model.isRecordingVoice)
        XCTAssertEqual(harness.voiceRecorder.startCallCount, 0)
    }

    // MARK: - 正常链路：录音 → 暂停保活 → 转写 → 填入输入框 → 恢复保活

    func testRecordingPausesKeepAliveAndTranscribesIntoInput() async {
        let asr = FakeASRService(text: "打开设置并查看 Wi-Fi")
        let harness = AppTestHarness(settings: voiceSettings(), asr: asr)
        let model = harness.model

        model.startKeepAlive()
        XCTAssertTrue(model.keepAliveRunning, "前置：保活在运行")

        await model.startRecording()

        XCTAssertTrue(model.isRecordingVoice, "应进入录音中状态")
        XCTAssertTrue(harness.voiceRecorder.isRecording)
        XCTAssertFalse(model.keepAliveRunning, "录音前应暂停静音保活，避免争抢音频会话")
        XCTAssertTrue(model.caption.contains("正在录音"), "实际：\(model.caption)")
        XCTAssertNil(model.statusMessage)
        XCTAssertFalse(model.isStartingRecording)

        await model.stopRecordingAndTranscribe()

        XCTAssertFalse(model.isRecordingVoice, "转写结束后应退出录音中状态")
        XCTAssertFalse(model.isTranscribing, "转写结束后应复位 isTranscribing")
        XCTAssertEqual(model.taskInput, "打开设置并查看 Wi-Fi", "识别文本应填入任务输入框")
        XCTAssertEqual(asr.callCount, 1, "应调用一次 ASR")
        XCTAssertEqual(asr.lastAudio, Data([0x01, 0x02, 0x03]), "应把录音数据传给 ASR")
        XCTAssertEqual(asr.lastFilename, "task.m4a")
        XCTAssertEqual(asr.lastSettings, model.settings.asr, "应使用设置里的 ASR 配置")
        XCTAssertTrue(model.caption.contains("打开设置并查看 Wi-Fi"), "实际：\(model.caption)")
        XCTAssertNil(model.statusMessage, "成功时不应有错误横幅")
        XCTAssertTrue(model.keepAliveRunning, "转写结束后应恢复静音保活")
        XCTAssertEqual(harness.voiceRecorder.stopCallCount, 1)
        XCTAssertEqual(harness.driver.startSuccessCount, 2, "保活应经历暂停与恢复两次启动")

        harness.keeper.stop()
    }

    func testRecordingAppendsToExistingInput() async {
        let asr = FakeASRService(text: "查看电池电量")
        let harness = AppTestHarness(settings: voiceSettings(), asr: asr)
        let model = harness.model
        model.taskInput = "  打开设置  "

        await model.startRecording()
        await model.stopRecordingAndTranscribe()

        XCTAssertEqual(model.taskInput, "打开设置 查看电池电量", "已有输入时应以空格追加识别文本")
    }

    func testToggleRecordingFlow() async {
        let asr = FakeASRService(text: "你好")
        let harness = AppTestHarness(settings: voiceSettings(), asr: asr)
        let model = harness.model

        model.toggleRecording()
        let started = await waitUntil { model.isRecordingVoice }
        XCTAssertTrue(started, "第一次 toggle 应开始录音，当前状态：\(model.statusMessage ?? "")")

        model.toggleRecording()
        let finished = await waitUntil { model.taskInput == "你好" && !model.isTranscribing && !model.isRecordingVoice }
        XCTAssertTrue(finished, "第二次 toggle 应结束录音并转写填入输入框")
        XCTAssertEqual(asr.callCount, 1)
        XCTAssertNil(model.statusMessage)
        XCTAssertFalse(model.isVoiceBusy)

        harness.keeper.stop()
    }

    // MARK: - 失败路径必须可见

    func testTranscriptionFailureShowsErrorAndRestoresKeepAlive() async {
        let asrError = NSError(domain: "asr.test", code: 1, userInfo: [NSLocalizedDescriptionKey: "网络超时"])
        let asr = FakeASRService(error: asrError)
        let harness = AppTestHarness(settings: voiceSettings(), asr: asr)
        let model = harness.model

        model.startKeepAlive()
        await model.startRecording()
        await model.stopRecordingAndTranscribe()

        XCTAssertFalse(model.isTranscribing)
        XCTAssertFalse(model.isRecordingVoice)
        XCTAssertNotNil(model.statusMessage, "ASR 报错必须可见")
        XCTAssertTrue(model.statusMessage?.contains("语音识别失败") ?? false, "实际：\(model.statusMessage ?? "nil")")
        XCTAssertTrue(model.statusMessage?.contains("网络超时") ?? false)
        XCTAssertEqual(model.statusMessageStyle, .error)
        XCTAssertEqual(model.taskInput, "", "失败时不应写入输入框")
        XCTAssertTrue(model.keepAliveRunning, "转写失败后也应恢复保活")
        XCTAssertFalse(model.caption.contains("正在识别"), "失败后不应停留在识别中文案，实际：\(model.caption)")

        harness.keeper.stop()
    }

    func testEmptyTranscriptShowsWarning() async {
        let asr = FakeASRService(text: "   ")
        let harness = AppTestHarness(settings: voiceSettings(), asr: asr)
        let model = harness.model
        model.taskInput = ""

        await model.startRecording()
        await model.stopRecordingAndTranscribe()

        XCTAssertEqual(model.statusMessage, "未识别到语音内容，请重试")
        XCTAssertEqual(model.statusMessageStyle, .warning)
        XCTAssertEqual(model.taskInput, "")
        XCTAssertFalse(model.isTranscribing)

        harness.keeper.stop()
    }

    func testRecorderStartFailureShowsErrorAndRestoresKeepAlive() async {
        let recorder = FakeVoiceRecorder()
        recorder.startError = VoiceRecorderError.permissionDenied
        let harness = AppTestHarness(settings: voiceSettings(), voiceRecorder: recorder)
        let model = harness.model

        model.startKeepAlive()
        await model.startRecording()

        XCTAssertFalse(model.isRecordingVoice, "启动失败不应进入录音中状态")
        XCTAssertFalse(model.isStartingRecording, "启动失败应复位 isStartingRecording")
        XCTAssertNotNil(model.statusMessage, "录音启动失败必须可见")
        XCTAssertTrue(model.statusMessage?.contains("无法开始录音") ?? false, "实际：\(model.statusMessage ?? "nil")")
        XCTAssertTrue(model.statusMessage?.contains("麦克风权限") ?? false)
        XCTAssertEqual(model.statusMessageStyle, .error)
        XCTAssertTrue(model.keepAliveRunning, "启动失败后应恢复保活")
        XCTAssertFalse(recorder.isRecording)
    }

    // MARK: - 状态互斥与取消

    func testStartTaskBlockedWhileTranscribing() async {
        let asr = FakeASRService(text: "你好")
        let gate = AsyncGate()
        asr.gate = gate
        let harness = AppTestHarness(settings: voiceSettings(), asr: asr)
        let model = harness.model

        await model.startRecording()
        let transcribeTask = Task { await model.stopRecordingAndTranscribe() }
        let transcribing = await waitUntil { model.isTranscribing }
        XCTAssertTrue(transcribing, "应进入转写中状态")

        // 转写期间不应开始任务
        model.taskInput = "打开设置"
        model.startTask()
        XCTAssertFalse(model.isRunning, "转写期间不应开始任务")
        XCTAssertEqual(model.statusMessage, "正在识别语音，请稍候再开始任务")
        XCTAssertFalse(harness.container.brain.isRunning)

        // 转写期间再次点麦克风应被忽略
        model.toggleRecording()
        XCTAssertEqual(harness.voiceRecorder.startCallCount, 1)

        gate.open()
        await transcribeTask.value

        XCTAssertFalse(model.isTranscribing)
        XCTAssertEqual(model.taskInput, "打开设置 你好", "转写完成后应追加到原有输入")
        XCTAssertFalse(model.isRunning)

        harness.keeper.stop()
    }

    func testClearSessionCancelsRecordingAndRestoresKeepAlive() async {
        let harness = AppTestHarness(settings: voiceSettings())
        let model = harness.model
        model.startKeepAlive()
        await model.startRecording()
        XCTAssertTrue(model.isRecordingVoice)
        XCTAssertFalse(model.keepAliveRunning)

        model.clearSession()

        XCTAssertFalse(model.isRecordingVoice, "清空会话应取消录音")
        XCTAssertEqual(harness.voiceRecorder.cancelCallCount, 1)
        XCTAssertFalse(harness.voiceRecorder.isRecording)
        XCTAssertEqual(model.caption, "")
        XCTAssertEqual(model.phase, .idle)
        XCTAssertTrue(model.keepAliveRunning, "取消录音后应恢复保活")

        harness.keeper.stop()
    }

    func testStartTaskCancelsRecordingBeforeRunning() async {
        let harness = AppTestHarness(settings: voiceSettings())
        let model = harness.model
        model.startKeepAlive()
        await model.startRecording()
        XCTAssertTrue(model.isRecordingVoice)

        model.taskInput = "打开设置"
        model.startTask()

        XCTAssertFalse(model.isRecordingVoice, "开始任务前应取消录音")
        XCTAssertEqual(harness.voiceRecorder.cancelCallCount, 1)
        XCTAssertTrue(model.isRunning)

        let finished = await waitUntil(timeout: 4) { !model.isRunning }
        XCTAssertTrue(finished)
        harness.keeper.stop()
    }

    func testToggleIgnoredWhileTaskRunning() async {
        let llm = FakeLlm(blockingFast: true)
        let harness = AppTestHarness(settings: voiceSettings(), llm: llm)
        let model = harness.model
        model.taskInput = "打开设置"
        model.startTask()
        let started = await waitUntil { llm.fastCallCount >= 1 }
        XCTAssertTrue(started)

        model.toggleRecording()

        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(harness.voiceRecorder.startCallCount, 0, "任务运行中不应开始录音")
        XCTAssertFalse(model.isRecordingVoice)

        model.stopTask()
        _ = await waitUntil { !model.isRunning }
    }

    // MARK: - 真实 VoiceRecorder 的非麦克风安全检查

    func testVoiceRecorderWithoutRecordingIsSafe() async {
        let recorder = VoiceRecorder()
        XCTAssertFalse(recorder.isRecording)
        recorder.cancelRecording()
        XCTAssertFalse(recorder.isRecording)

        do {
            _ = try await recorder.stopRecording()
            XCTFail("未开始录音时 stopRecording 应抛出 noRecording")
        } catch let error as VoiceRecorderError {
            XCTAssertEqual(error, .noRecording)
        } catch {
            XCTFail("应抛出 VoiceRecorderError.noRecording，实际：\(error)")
        }
    }
}
