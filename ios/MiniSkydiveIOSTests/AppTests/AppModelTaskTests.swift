import XCTest
@testable import MiniSkydiveIOS

@MainActor
final class AppModelTaskTests: XCTestCase {

    private let device = ICTRLDeviceInfo(deviceID: "abcdef1234567890", protocolVersion: "1", serverVersion: "0.1")

    // MARK: - 前置校验

    func testStartTaskWithEmptyInputShowsPromptAndDoesNotRun() {
        let llm = FakeLlm(fastResponses: ["done \"不应被调用\"\n"])
        let harness = AppTestHarness(llm: llm)
        let model = harness.model

        model.taskInput = "   \n  "
        model.startTask()

        XCTAssertEqual(model.statusMessage, "请输入任务内容", "空输入必须给出可见提示")
        XCTAssertEqual(model.statusMessageStyle, .warning)
        XCTAssertFalse(model.isRunning, "空输入不应开始运行")
        XCTAssertEqual(model.phase, .idle, "阶段应保持空闲")
        XCTAssertEqual(llm.fastCallCount, 0, "不应调用模型")
        XCTAssertEqual(harness.screenshotSource.captureCount, 0, "不应截图")
        XCTAssertFalse(harness.container.brain.isRunning, "brain 不应被启动")
        XCTAssertEqual(model.taskInput, "   \n  ", "校验失败时应保留用户输入")
    }

    func testStartTaskWithoutModelConfigShowsErrorAndDoesNotRun() async {
        let llm = FakeLlm(fastResponses: ["done \"完成\"\n"])
        let harness = AppTestHarness(settings: appTestSettings(llmConfigured: false), llm: llm)
        let model = harness.model

        model.taskInput = "打开设置并查看 Wi-Fi"
        model.startTask()

        XCTAssertNotNil(model.statusMessage, "未配置模型必须给出可见错误")
        XCTAssertTrue(
            model.statusMessage?.contains("请先在设置中配置模型") ?? false,
            "错误文案应引导用户去配置模型，实际：\(model.statusMessage ?? "nil")"
        )
        XCTAssertEqual(model.statusMessageStyle, .error)
        XCTAssertFalse(model.isRunning)
        XCTAssertEqual(model.phase, .idle)
        XCTAssertEqual(llm.fastCallCount, 0, "不应调用模型")
        XCTAssertEqual(harness.screenshotSource.captureCount, 0, "不应截图")
        XCTAssertFalse(harness.container.brain.isRunning)

        // 稍等片刻确保没有任何后台事件偷偷改变状态
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertFalse(model.isRunning)
        XCTAssertTrue(model.steps.isEmpty, "校验失败不应产生步骤")
    }

    // MARK: - 正常任务流程

    func testStartTaskRunsClickThenDone() async {
        let llm = FakeLlm(fastResponses: ["click 100 200\n", "done \"完成\"\n"])
        let harness = AppTestHarness(llm: llm)
        let model = harness.model
        model.taskInput = "打开设置并查看 Wi-Fi"

        model.startTask()

        XCTAssertTrue(model.isRunning, "startTask 后立即进入运行状态")
        XCTAssertEqual(model.phase, .working(detail: String("打开设置并查看 Wi-Fi".prefix(32))))
        XCTAssertTrue(model.keepAliveRunning, "开启保活开关时任务开始应确保静音音频在运行")
        XCTAssertEqual(model.taskInput, "", "开始任务后输入框应清空")

        let finished = await waitUntil(timeout: 5) {
            model.phase == .completed(summary: "完成") && !model.isRunning
        }
        XCTAssertTrue(finished, "任务应在 click → done 后完成，当前阶段：\(model.phase)")

        XCTAssertFalse(model.isRunning, "终态后 isRunning 应为 false")
        XCTAssertEqual(model.phase, .completed(summary: "完成"))
        XCTAssertEqual(model.caption, "完成", "done 文本应显示为字幕")
        XCTAssertEqual(llm.fastCallCount, 2, "两轮：click 一轮、done 一轮")

        // 步骤流包含 action 与 result
        XCTAssertTrue(
            model.steps.contains { $0.kind == .action && $0.text == "click 100 200" },
            "步骤应包含 click 动作"
        )
        XCTAssertTrue(model.steps.contains { $0.kind == .result }, "步骤应包含执行结果")
        XCTAssertTrue(model.steps.contains { $0.kind == .user && $0.text == "打开设置并查看 Wi-Fi" }, "步骤应记录用户目标")
        XCTAssertTrue(model.steps.contains { $0.kind == .model && $0.text == "done \"完成\"" }, "步骤应记录模型指令")

        // 截图预览
        XCTAssertNotNil(model.latestScreenshot, "应收到截图事件")
        XCTAssertEqual(model.latestScreenshot?.pixelWidth, 36)
        XCTAssertEqual(model.latestScreenshot?.pixelHeight, 72)
        XCTAssertGreaterThanOrEqual(harness.screenshotSource.captureCount, 2)

        // 执行器确实执行了 click
        XCTAssertEqual(harness.executor.executed.count, 1)
        XCTAssertEqual(harness.executor.executed.first?.verb, .click)
        XCTAssertEqual(harness.executor.executed.first?.x, 100)
        XCTAssertEqual(harness.executor.executed.first?.y, 200)

        // 保活开关语义：开启时任务结束后继续运行
        XCTAssertTrue(model.keepAliveRunning, "保活开关开启时任务结束后应继续运行")
        XCTAssertNil(model.statusMessage, "正常完成不应有错误横幅")
    }

    func testStartTaskWithKeepAliveDisabledDoesNotStartAudio() async {
        let llm = FakeLlm(fastResponses: ["done \"完成\"\n"])
        let harness = AppTestHarness(settings: appTestSettings(keepAliveEnabled: false), llm: llm)
        let model = harness.model
        model.taskInput = "打个招呼"

        model.startTask()
        XCTAssertFalse(model.keepAliveRunning, "保活开关关闭时不应启动静音音频")

        let finished = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "完成") && !model.isRunning
        }
        XCTAssertTrue(finished)
        XCTAssertFalse(model.keepAliveRunning)
        XCTAssertEqual(harness.driver.activateCount, 0, "保活开关关闭时不应触碰音频会话")
    }

    // MARK: - 停止

    func testStopTaskStopsAndShowsStopped() async {
        let llm = FakeLlm(blockingFast: true)
        let harness = AppTestHarness(llm: llm)
        let model = harness.model
        model.taskInput = "打开设置"

        model.startTask()
        let started = await waitUntil { llm.fastCallCount >= 1 }
        XCTAssertTrue(started, "任务应开始并调用模型")
        XCTAssertTrue(model.isRunning)

        model.stopTask()

        XCTAssertEqual(model.caption, "正在停止…", "stopTask 后应立即在字幕显示正在停止")
        XCTAssertTrue(model.steps.contains { $0.text == "已请求停止任务" }, "步骤流应记录停止请求")

        let stopped = await waitUntil(timeout: 3) {
            model.phase == .stopped && !model.isRunning
        }
        XCTAssertTrue(stopped, "应收到 .stopped 事件并结束运行，当前阶段：\(model.phase)")
        XCTAssertFalse(model.isRunning)
        XCTAssertEqual(model.phase, .stopped)
        XCTAssertEqual(model.caption, "已停止")
        XCTAssertGreaterThanOrEqual(llm.cancelCount, 1, "停止时应取消在途 LLM 请求")
        XCTAssertFalse(harness.container.brain.isRunning, "brain 应已停止")
    }

    // MARK: - 清空会话

    func testClearSessionResetsEverything() async {
        let llm = FakeLlm(fastResponses: ["click 100 200\n", "done \"完成\"\n"])
        let harness = AppTestHarness(llm: llm)
        let model = harness.model
        model.taskInput = "打开设置并查看 Wi-Fi"
        model.startTask()
        let finished = await waitUntil(timeout: 5) { model.phase == .completed(summary: "完成") }
        XCTAssertTrue(finished)
        XCTAssertFalse(model.steps.isEmpty)
        XCTAssertFalse(model.caption.isEmpty)
        XCTAssertNotNil(model.latestScreenshot)
        model.taskInput = "下一项任务的草稿"
        XCTAssertTrue(model.canClearSession)

        model.clearSession()

        XCTAssertEqual(model.taskInput, "", "清空会话应同时清空输入框草稿")
        XCTAssertTrue(model.steps.isEmpty, "清空会话应清空步骤")
        XCTAssertEqual(model.caption, "", "清空会话应清空字幕")
        XCTAssertNil(model.latestScreenshot, "清空会话应清空截图")
        XCTAssertNil(model.statusMessage, "清空会话应清空错误横幅")
        XCTAssertEqual(model.phase, .idle, "清空会话应回到空闲阶段")
        XCTAssertFalse(model.isRunning)
        XCTAssertFalse(model.canClearSession, "清空后没有可清空内容")
        XCTAssertFalse(harness.container.brain.isRunning)
        XCTAssertEqual(harness.container.brain.memory.turnCount, 0, "清空会话应清空 brain 记忆")
    }

    func testClearSessionWhileRunningStopsTask() async {
        let llm = FakeLlm(blockingFast: true)
        let harness = AppTestHarness(llm: llm)
        let model = harness.model
        model.taskInput = "打开设置"
        model.startTask()
        let started = await waitUntil { llm.fastCallCount >= 1 }
        XCTAssertTrue(started)
        XCTAssertTrue(model.isRunning)

        model.clearSession()

        XCTAssertFalse(model.isRunning, "运行中清空会话应立即停止")
        XCTAssertEqual(model.phase, .idle)
        XCTAssertTrue(model.steps.isEmpty)
        XCTAssertEqual(model.caption, "")
        XCTAssertNil(model.latestScreenshot)
        XCTAssertFalse(harness.container.brain.isRunning, "brain 应被停止")
        XCTAssertGreaterThanOrEqual(llm.cancelCount, 1, "应取消在途 LLM 请求")

        // 稍等确保没有旧任务事件再写入界面
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertTrue(model.steps.isEmpty, "旧任务事件不应串到清空后的界面")
        XCTAssertEqual(model.phase, .idle)
    }

    // MARK: - 错误可见性

    func testLlmErrorIsVisibleInCaptionBannerAndSteps() async {
        let llm = FakeLlm(fastError: FakeLlm.SampleError(message: "HTTP 500：服务端错误"))
        let harness = AppTestHarness(llm: llm)
        let model = harness.model
        model.taskInput = "打开设置"

        model.startTask()
        let failed = await waitUntil(timeout: 4) {
            if case .failed = model.phase { return !model.isRunning }
            return false
        }
        XCTAssertTrue(failed, "LLM 报错应以 failed 阶段收尾，当前阶段：\(model.phase)")

        guard case .failed(let message) = model.phase else {
            return XCTFail("阶段应为 .failed")
        }
        XCTAssertTrue(message.contains("调用模型出错"), "失败原因应说明调用模型出错，实际：\(message)")
        XCTAssertTrue(message.contains("HTTP 500"), "失败原因应包含底层错误，实际：\(message)")

        XCTAssertTrue(model.caption.contains("调用模型出错"), "字幕应显示错误，实际：\(model.caption)")
        XCTAssertTrue(model.caption.contains("HTTP 500"))
        XCTAssertNotNil(model.statusMessage, "顶部错误横幅必须可见")
        XCTAssertTrue(model.statusMessage?.contains("调用模型出错") ?? false, "横幅应包含错误，实际：\(model.statusMessage ?? "nil")")
        XCTAssertEqual(model.statusMessageStyle, .error)
        XCTAssertTrue(model.steps.contains { $0.kind == .error }, "步骤流应包含错误条目")
        XCTAssertFalse(model.isRunning, "出错后不应保持运行中")
    }

    func testScreenshotErrorIsVisible() async {
        let harness = AppTestHarness(screenshotSource: FakeScreenshotSource(error: AutomationError.notPaired))
        let model = harness.model
        model.taskInput = "打开设置"

        model.startTask()
        let failed = await waitUntil(timeout: 4) {
            if case .failed = model.phase { return !model.isRunning }
            return false
        }
        XCTAssertTrue(failed, "截图失败应以 failed 收尾")

        XCTAssertTrue(model.caption.contains("无法截取屏幕"), "字幕应显示截图错误，实际：\(model.caption)")
        XCTAssertTrue(model.caption.contains("配对"), "错误应指明未配对，实际：\(model.caption)")
        XCTAssertNotNil(model.statusMessage, "截图错误应在顶部横幅可见")
        XCTAssertTrue(model.statusMessage?.contains("无法截取屏幕") ?? false)
        XCTAssertTrue(model.steps.contains { $0.kind == .error }, "步骤流应包含错误条目")
        XCTAssertFalse(model.isRunning)
        XCTAssertNil(model.latestScreenshot)
    }

    func testRunnerNotRunningShowsWarningButStillRunsBrain() async {
        let harness = AppTestHarness(screenshotSource: FakeScreenshotSource(error: AutomationError.runnerUnreachable("connection refused")))
        let model = harness.model
        harness.client.connectionStatusResult = .runnerNotRunning("connection refused")
        await model.refreshStatus()
        XCTAssertEqual(model.connectionStatusText, "未启动")

        model.taskInput = "打开设置"
        model.startTask()

        XCTAssertTrue(model.isRunning, "引擎不可达时仍允许 brain 运行")
        XCTAssertEqual(model.statusMessageStyle, .warning, "开始时先给出警告提示")
        XCTAssertTrue(
            model.statusMessage?.contains("iCTRL 引擎未启动") ?? false,
            "应提示引擎未启动，实际：\(model.statusMessage ?? "nil")"
        )

        let failed = await waitUntil(timeout: 4) {
            if case .failed = model.phase { return !model.isRunning }
            return false
        }
        XCTAssertTrue(failed, "brain 的截图错误应反馈到界面")
        XCTAssertTrue(model.caption.contains("无法截取屏幕"), "实际：\(model.caption)")
        XCTAssertEqual(model.statusMessageStyle, .error, "最终错误横幅应升级为错误样式")
        XCTAssertTrue(model.statusMessage?.contains("无法截取屏幕") ?? false)
    }

    func testNotPairedStatusShowsWarningOnStart() async {
        let harness = AppTestHarness()
        let model = harness.model
        harness.client.connectionStatusResult = .notPaired(device)
        await model.refreshStatus()
        XCTAssertEqual(model.connectionStatusText, "未配对")

        model.taskInput = "打开设置"
        // 用默认的 FakeLlm（返回空响应，立即完成）以尽快结束
        model.startTask()

        XCTAssertTrue(model.isRunning)
        XCTAssertEqual(model.statusMessageStyle, .warning)
        XCTAssertTrue(model.statusMessage?.contains("尚未配对") ?? false, "实际：\(model.statusMessage ?? "nil")")

        let finished = await waitUntil(timeout: 4) { !model.isRunning }
        XCTAssertTrue(finished)
        model.clearSession()
    }

    func testExecutorFailureIsLoggedAndTaskContinues() async {
        let llm = FakeLlm(fastResponses: ["click 100 200\n", "done \"完成\"\n"])
        let executor = FakeExecutor(error: AutomationError.rpcError(code: "tap_failed", message: "界面无响应"))
        let harness = AppTestHarness(llm: llm, executor: executor)
        let model = harness.model
        model.taskInput = "打开设置"

        model.startTask()
        let finished = await waitUntil(timeout: 5) {
            model.phase == .completed(summary: "完成") && !model.isRunning
        }
        XCTAssertTrue(finished, "执行失败不应终止任务，应继续下一轮并完成，当前阶段：\(model.phase)")

        let errorStep = model.steps.first { $0.kind == .error }
        XCTAssertNotNil(errorStep, "执行失败应记录为错误步骤")
        XCTAssertTrue(errorStep?.text.contains("执行失败") ?? false, "实际：\(errorStep?.text ?? "nil")")
        XCTAssertTrue(errorStep?.text.contains("界面无响应") ?? false)
        XCTAssertEqual(model.caption, "完成")
    }
}
