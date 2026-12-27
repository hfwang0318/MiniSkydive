import XCTest
@testable import MiniSkydiveIOS

/// C 项：startTask 前确保 iCTRL 就绪、准备阶段取消/新任务/停止、停服防抖合并、
/// 在途动作取消审计、停服前等待在途动作完成。
@MainActor
final class AppModelICTRLReadinessTests: XCTestCase {

    private let pairedDevice = ICTRLDeviceInfo(deviceID: "dev-1234567890", protocolVersion: "1", serverVersion: "0.1")
    private var pairedStatus: ICTRLConnectionStatus {
        .paired(pairedDevice, expiresAt: nil)
    }

    private func configurePaired(_ client: FakeICTRLClient) {
        client.connectionStatusResult = pairedStatus
        client.pairingStatusResult = ICTRLPairingStatus(
            isPaired: true,
            deviceID: pairedDevice.deviceID,
            clientName: "MiniSkydive"
        )
    }

    private func settings(autoLaunch: Bool = true,
                          autoStartTask: Bool = false,
                          keepAlive: Bool = false,
                          llmConfigured: Bool = true) -> AppSettings {
        var s = appTestSettings(llmConfigured: llmConfigured, keepAliveEnabled: keepAlive, autoLaunchICTRLEnabled: autoLaunch)
        s.asr = ASRSettings(
            provider: .system,
            enabled: true,
            language: "zh-CN",
            autoStartTask: autoStartTask
        )
        return s
    }

    private func fastConfiguration(readyTimeout: TimeInterval = 0.5) -> ICTRLServiceLauncher.Configuration {
        ICTRLServiceLauncher.Configuration(pollInterval: 0.01, readyTimeout: readyTimeout)
    }

    // MARK: - startTask 前确保 iCTRL 就绪

    func testStartTaskAutoLaunchesICTRLShowsStartingStateThenRunsBrain() async {
        let llm = FakeLlm(fastResponses: ["say \"好了\"\n"])
        let gate = AsyncGate()
        let opener = FakeURLOpener()
        opener.openGate = gate
        let harness = AppTestHarness(
            settings: settings(autoLaunch: true),
            llm: llm,
            urlOpener: opener,
            launcherConfiguration: fastConfiguration(readyTimeout: 1.0)
        )
        let client = harness.client
        client.connectionStatusResult = .runnerNotRunning("connection refused")
        client.pairingStatusResult = ICTRLPairingStatus(isPaired: true, deviceID: pairedDevice.deviceID, clientName: "MiniSkydive")
        harness.urlOpener.onOpen = { _ in
            client.connectionStatusResult = .paired(
                ICTRLDeviceInfo(deviceID: "dev-1234567890", protocolVersion: "1", serverVersion: "0.1"),
                expiresAt: nil
            )
        }
        let model = harness.model

        model.taskInput = "测试自动拉起"
        model.startTask()
        let preparing = await waitUntil(timeout: 3) {
            harness.urlOpener.openedURLs.count == 1 && model.isStartingICTRL
        }
        XCTAssertTrue(preparing, "应打开 ictrl://start 并显示启动中")
        XCTAssertEqual(model.voiceOrbPresentation.phase, .starting)
        XCTAssertEqual(model.voiceOrbPresentation.title, "正在启动 iCTRL…")
        XCTAssertEqual(model.connectionStatusText, "启动中")
        XCTAssertEqual(llm.fastCallCount, 0, "iCTRL 就绪前不应启动 brain/截图")
        XCTAssertEqual(harness.screenshotSource.captureCount, 0)
        XCTAssertEqual(harness.urlOpener.openedURLs.first?.absoluteString, "ictrl://start?callback=miniskydive://ictrl")

        gate.open()
        let done = await waitUntil(timeout: 5) {
            model.phase == .completed(summary: "好了") && !model.isRunning
        }
        XCTAssertTrue(done, "就绪后应启动 brain 并完成，实际阶段：\(model.phase)，错误：\(model.statusMessage ?? "nil")")
        XCTAssertFalse(model.isStartingICTRL)
        XCTAssertEqual(llm.fastCallCount, 1)
        XCTAssertEqual(harness.screenshotSource.captureCount, 1, "截图应只在 iCTRL 就绪后发生")
        XCTAssertEqual(model.ictrlStatus, pairedStatus)
        XCTAssertNil(model.statusMessage)
        let events = model.taskHistory.first?.auditEvents ?? []
        XCTAssertTrue(events.contains {
            $0.type == TaskAuditEventType.ictrlReady && $0.payload?["launched"]?.boolValue == true
        })
        XCTAssertTrue(events.contains { $0.type == TaskAuditEventType.taskStart })
    }

    func testStartTaskLaunchNotInstalledFailsClearlyBeforeBrainAndRecordsFailedHistory() async {
        let llm = FakeLlm(fastResponses: ["done \"不应运行\"\n"])
        let harness = AppTestHarness(
            settings: settings(autoLaunch: true),
            llm: llm,
            launcherConfiguration: fastConfiguration()
        )
        harness.client.connectionStatusResult = .runnerNotRunning("connection refused")
        harness.urlOpener.canOpenResult = false
        let model = harness.model

        model.taskInput = "测试拉起失败"
        model.startTask()
        let failed = await waitUntil(timeout: 4) {
            if case .failed = model.phase { return !model.isRunning && model.activeHistoryRecordID == nil }
            return false
        }
        XCTAssertTrue(failed, "拉起失败应清晰失败，实际阶段：\(model.phase)")

        XCTAssertEqual(llm.fastCallCount, 0, "iCTRL 拉起失败不应启动 brain（避免 0.04s 截图失败）")
        XCTAssertEqual(harness.screenshotSource.captureCount, 0)
        XCTAssertTrue(harness.executor.executed.isEmpty)
        XCTAssertEqual(model.statusMessageStyle, .error)
        let message = model.statusMessage ?? ""
        XCTAssertTrue(message.contains("iCTRL"), "实际：\(message)")
        XCTAssertTrue(message.contains("安装"), "实际：\(message)")
        XCTAssertTrue(message.contains("开发者镜像"), "实际：\(message)")
        XCTAssertTrue(model.caption.contains("iCTRL"))
        guard let record = model.taskHistory.first else { return XCTFail("应有失败历史") }
        if case .failed(let failureMessage) = record.outcome {
            XCTAssertTrue(failureMessage.contains("iCTRL"), "实际：\(failureMessage)")
        } else {
            XCTFail("历史应为 failed，实际：\(record.outcome)")
        }
        XCTAssertTrue(record.steps.contains { $0.kind == .error && $0.text.contains("任务未能开始") })
        let events = record.auditEvents ?? []
        XCTAssertTrue(events.contains {
            $0.type == TaskAuditEventType.ictrlLaunchFailed && $0.payload?["failure"]?.stringValue == "notInstalled"
        })
        XCTAssertFalse(events.contains { $0.type == TaskAuditEventType.ictrlReady })
    }

    func testStartTaskLaunchTimeoutFailsWithGuidanceBeforeBrain() async {
        let llm = FakeLlm(fastResponses: ["done \"不应运行\"\n"])
        let harness = AppTestHarness(
            settings: settings(autoLaunch: true),
            llm: llm,
            launcherConfiguration: fastConfiguration(readyTimeout: 0.12)
        )
        harness.client.connectionStatusResult = .runnerNotRunning("connection refused")
        harness.client.pairingStatusResult = ICTRLPairingStatus(isPaired: true, deviceID: pairedDevice.deviceID, clientName: "MiniSkydive")
        let model = harness.model

        model.taskInput = "测试拉起超时"
        model.startTask()
        let failed = await waitUntil(timeout: 4) {
            if case .failed = model.phase { return !model.isRunning && model.activeHistoryRecordID == nil }
            return false
        }
        XCTAssertTrue(failed, "超时应清晰失败，实际阶段：\(model.phase)")
        XCTAssertEqual(harness.urlOpener.openedURLs.count, 1)
        XCTAssertEqual(llm.fastCallCount, 0)
        XCTAssertEqual(harness.screenshotSource.captureCount, 0)
        let message = model.statusMessage ?? ""
        XCTAssertTrue(message.contains("超时"), "实际：\(message)")
        XCTAssertTrue(message.contains("开发者镜像"), "实际：\(message)")
        guard let record = model.taskHistory.first else { return XCTFail("应有失败历史") }
        if case .failed = record.outcome {} else { XCTFail("历史应为 failed，实际：\(record.outcome)") }
        XCTAssertTrue((record.auditEvents ?? []).contains {
            $0.type == TaskAuditEventType.ictrlLaunchFailed && $0.payload?["failure"]?.stringValue == "timedOut"
        })
    }

    func testStopTaskDuringICTRLPreparationCancelsLaunchAndNeverStartsBrain() async {
        let llm = FakeLlm(fastResponses: ["done \"不应运行\"\n"])
        let gate = AsyncGate()
        let opener = FakeURLOpener()
        opener.openGate = gate
        let harness = AppTestHarness(
            settings: settings(autoLaunch: true),
            llm: llm,
            urlOpener: opener,
            launcherConfiguration: fastConfiguration(readyTimeout: 1.0)
        )
        harness.client.connectionStatusResult = .runnerNotRunning("connection refused")
        let model = harness.model

        model.taskInput = "准备中停止"
        model.startTask()
        let opening = await waitUntil(timeout: 3) { harness.urlOpener.openedURLs.count == 1 }
        XCTAssertTrue(opening)
        XCTAssertTrue(model.isStartingICTRL)

        model.stopTask()
        XCTAssertFalse(model.isRunning)
        XCTAssertEqual(model.phase, .stopped)
        XCTAssertFalse(model.isStartingICTRL)
        let stopped = await waitUntil(timeout: 2) {
            model.activeHistoryRecordID == nil && model.taskHistory.count == 1
        }
        XCTAssertTrue(stopped)
        XCTAssertEqual(model.taskHistory.first?.outcome, .stopped)
        XCTAssertEqual(model.taskHistory.first?.finalMessage, "已停止")

        gate.open()
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(llm.fastCallCount, 0, "准备阶段停止后不得启动 brain")
        XCTAssertEqual(harness.screenshotSource.captureCount, 0)
        XCTAssertEqual(model.taskHistory.count, 1)
        XCTAssertFalse(model.isRunning)
        XCTAssertFalse(model.isStartingICTRL)
    }

    func testNewTaskDuringPreparationSupersedesOldAndOnlyRunsNewGoal() async {
        let llm = FakeLlm(fastResponses: ["done \"好了\"\n"])
        let gate = AsyncGate()
        let opener = FakeURLOpener()
        opener.openGate = gate
        let harness = AppTestHarness(
            settings: settings(autoLaunch: true),
            llm: llm,
            urlOpener: opener,
            launcherConfiguration: fastConfiguration(readyTimeout: 1.0)
        )
        let client = harness.client
        client.connectionStatusResult = .runnerNotRunning("connection refused")
        client.pairingStatusResult = ICTRLPairingStatus(isPaired: true, deviceID: pairedDevice.deviceID, clientName: "MiniSkydive")
        harness.urlOpener.onOpen = { _ in
            client.connectionStatusResult = .paired(
                ICTRLDeviceInfo(deviceID: "dev-1234567890", protocolVersion: "1", serverVersion: "0.1"),
                expiresAt: nil
            )
        }
        let model = harness.model

        model.taskInput = "任务一"
        model.startTask()
        let firstOpening = await waitUntil(timeout: 3) { harness.urlOpener.openedURLs.count == 1 }
        XCTAssertTrue(firstOpening)

        model.taskInput = "任务二"
        model.startTask()
        let secondOpening = await waitUntil(timeout: 3) { harness.urlOpener.openedURLs.count == 2 }
        XCTAssertTrue(secondOpening, "新任务应取消旧准备并开启自己的拉起等待")
        XCTAssertEqual(llm.fastCallCount, 0)

        gate.open()
        let done = await waitUntil(timeout: 5) {
            model.phase == .completed(summary: "好了") && !model.isRunning && model.activeHistoryRecordID == nil
        }
        XCTAssertTrue(done, "新任务就绪后应完成，实际阶段：\(model.phase)")
        XCTAssertEqual(llm.fastCallCount, 1, "只应为新任务启动一次 brain")
        XCTAssertEqual(harness.screenshotSource.captureCount, 1, "旧任务不得进入截图/brain")
        XCTAssertEqual(model.taskHistory.map(\.goal), ["任务二", "任务一"])
        XCTAssertEqual(model.taskHistory[0].outcome, .completed(summary: "好了"))
        XCTAssertEqual(model.taskHistory[1].outcome, .stopped)
        XCTAssertEqual(model.taskHistory[1].finalMessage, "被新指令中断")
    }

    // MARK: - 语音启停防抖 / 合并

    func testVoiceStopDebounceCoalescesAndReEnablingVoiceCancelsPendingStop() async {
        let harness = AppTestHarness(
            settings: settings(autoLaunch: true),
            llm: FakeLlm()
        )
        configurePaired(harness.client)
        let model = harness.model

        model.toggleVoiceOrb()
        let listening = await waitUntil(timeout: 3) {
            model.isLiveListening && model.isRecordingVoice
        }
        XCTAssertTrue(listening, "实际：\(model.statusMessage ?? "nil")")

        model.toggleVoiceOrb()
        XCTAssertNotNil(model.ictrlStopTask, "关闭语音后应先进入防抖等待，不立即停服")
        XCTAssertEqual(harness.client.callCount, 0)
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(harness.client.callCount, 0, "防抖窗口内不应发送 stop_server")

        // 防抖窗口内重新开语音：取消待停服
        model.toggleVoiceOrb()
        let relistening = await waitUntil(timeout: 3) {
            model.isLiveListening && model.isRecordingVoice
        }
        XCTAssertTrue(relistening, "实际：\(model.statusMessage ?? "nil")")
        XCTAssertNil(model.ictrlStopTask)
        try? await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(harness.client.callCount, 0, "重新开启语音后旧的停服排期应取消")
        XCTAssertFalse(harness.client.requestedStopServer)
        XCTAssertEqual(model.ictrlStatus, pairedStatus)

        // 再次关闭语音：防抖结束后才真正停服
        model.toggleVoiceOrb()
        XCTAssertEqual(harness.client.callCount, 0)
        await model.ictrlStopTask?.value
        XCTAssertEqual(harness.client.callCount, 1)
        XCTAssertTrue(harness.client.requestedStopServer)
        XCTAssertEqual(harness.client.lastCallMethod, "config")
        if case .runnerNotRunning = model.ictrlStatus {} else {
            XCTFail("实际：\(model.ictrlStatus)")
        }
    }

    func testStartTaskCancelsPendingVoiceStop() async {
        let llm = FakeLlm(fastResponses: ["done \"好了\"\n"])
        let harness = AppTestHarness(
            settings: settings(autoLaunch: true),
            llm: llm
        )
        configurePaired(harness.client)
        let model = harness.model

        model.toggleVoiceOrb()
        let listening = await waitUntil(timeout: 3) {
            model.isLiveListening && model.isRecordingVoice
        }
        XCTAssertTrue(listening)
        model.toggleVoiceOrb()
        XCTAssertNotNil(model.ictrlStopTask)
        XCTAssertEqual(harness.client.callCount, 0)

        model.taskInput = "取消待停服的新任务"
        model.startTask()
        XCTAssertNil(model.ictrlStopTask, "新任务开始应取消排队的停服")
        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "好了") && !model.isRunning
        }
        XCTAssertTrue(done, "实际阶段：\(model.phase)")
        try? await Task.sleep(nanoseconds: 650_000_000)
        XCTAssertEqual(harness.client.callCount, 0, "新任务取消后旧停服排期不得再生效")
        XCTAssertFalse(harness.client.requestedStopServer)
    }

    // MARK: - 在途动作取消与审计

    func testStopTaskAuditsInFlightActionCancellationAndLateResultNotWrittenToNewTask() async {
        let gate = AsyncGate()
        let llm = FakeLlm(fastResponses: ["click 200 400\n", "done \"新任务完成\"\n"])
        let harness = AppTestHarness(settings: settings(autoLaunch: false), llm: llm)
        let model = harness.model
        harness.executor.startGate = gate

        model.taskInput = "先点一下"
        model.startTask()
        let started = await waitUntil(timeout: 4) {
            harness.executor.startCount == 1 && model.isRunning
        }
        XCTAssertTrue(started, "应开始执行点击并停在闸门")
        guard let oldRecordID = model.activeHistoryRecordID else { return XCTFail("应有运行中记录") }
        XCTAssertEqual(harness.executor.inFlightAction?.description, "click 200 400")

        model.stopTask()
        let stopped = await waitUntil(timeout: 3) {
            model.phase == .stopped && !model.isRunning && model.activeHistoryRecordID == nil
        }
        XCTAssertTrue(stopped, "实际阶段：\(model.phase)")
        let old = model.taskHistory.first { $0.id == oldRecordID }
        XCTAssertEqual(old?.outcome, .stopped)
        XCTAssertTrue(old?.steps.contains {
            $0.text.contains("取消/丢弃在途动作") && $0.text.contains("click 200 400")
        } ?? false, "步骤应显式记录丢弃在途动作")
        XCTAssertTrue(old?.auditEvents?.contains {
            $0.type == TaskAuditEventType.actionCancelled
                && $0.payload?["reason"]?.stringValue == "user_stop"
                && $0.payload?["action"]?.stringValue == "click 200 400"
                && $0.payload?["discarded"]?.boolValue == true
        } ?? false, "应记录 action.cancelled 审计")

        // 旧动作仍在途时启动新任务；新任务不得等待/写入旧动作结果
        model.taskInput = "新任务"
        model.startTask()
        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "新任务完成") && !model.isRunning && model.activeHistoryRecordID == nil
        }
        XCTAssertTrue(done, "新任务应完成，实际阶段：\(model.phase)")

        // 旧动作迟到完成：不得写入新任务
        gate.open()
        try? await Task.sleep(nanoseconds: 150_000_000)
        let newRecord = model.taskHistory.first { $0.goal == "新任务" }
        XCTAssertNotNil(newRecord)
        XCTAssertEqual(newRecord?.outcome, .completed(summary: "新任务完成"))
        XCTAssertFalse(newRecord?.steps.contains { $0.text.contains("click 200 400") || $0.text.contains("tap (") } ?? false,
                       "迟到旧动作结果不得写入新任务")
        XCTAssertFalse(newRecord?.auditEvents?.contains { $0.type == TaskAuditEventType.actionCancelled } ?? false)
        XCTAssertEqual(model.taskHistory.filter { $0.goal == "新任务" }.count, 1)
    }

    func testBargeInNewTaskAuditsInFlightActionAndDiscardsLateResult() async {
        let gate = AsyncGate()
        let llm = FakeLlm(fastResponses: ["click 200 400\n", "done \"新任务完成\"\n"])
        let harness = AppTestHarness(settings: settings(autoLaunch: false), llm: llm)
        let model = harness.model
        harness.executor.startGate = gate

        model.taskInput = "旧任务"
        model.startTask()
        let started = await waitUntil(timeout: 4) {
            harness.executor.startCount == 1 && model.isRunning
        }
        XCTAssertTrue(started)
        guard let oldRecordID = model.activeHistoryRecordID else { return XCTFail("应有运行中记录") }

        model.taskInput = "新任务"
        model.startTask()
        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "新任务完成") && !model.isRunning && model.activeHistoryRecordID == nil
        }
        XCTAssertTrue(done, "barge-in 新任务应完成，实际阶段：\(model.phase)")

        let old = model.taskHistory.first { $0.id == oldRecordID }
        XCTAssertEqual(old?.outcome, .stopped)
        XCTAssertEqual(old?.finalMessage, "被新指令中断")
        XCTAssertTrue(old?.auditEvents?.contains {
            $0.type == TaskAuditEventType.taskBargeIn
                && $0.name == "new_task_started"
                && $0.payload?["in_flight_action"]?.stringValue == "click 200 400"
                && $0.payload?["discarded"]?.boolValue == true
        } ?? false, "barge-in 应记录旧任务在途动作")
        XCTAssertTrue(old?.auditEvents?.contains {
            $0.type == TaskAuditEventType.actionCancelled
                && $0.payload?["reason"]?.stringValue == "barge_in"
                && $0.payload?["action"]?.stringValue == "click 200 400"
        } ?? false)
        XCTAssertTrue(old?.auditEvents?.contains { $0.type == TaskAuditEventType.taskStart } ?? false)

        gate.open()
        try? await Task.sleep(nanoseconds: 150_000_000)
        let newRecord = model.taskHistory.first { $0.goal == "新任务" }
        XCTAssertEqual(newRecord?.outcome, .completed(summary: "新任务完成"))
        XCTAssertFalse(newRecord?.steps.contains { $0.text.contains("click 200 400") || $0.text.contains("tap (") } ?? false,
                       "旧任务迟到的动作结果不得写入新任务")
    }

    // MARK: - 停服前等待在途动作完成（有上限）

    func testManualStopICTRLWaitsForInFlightActionBeforeStopServer() async {
        let gate = AsyncGate()
        let llm = FakeLlm(fastResponses: ["click 200 400\n", "done \"完成\"\n"])
        let harness = AppTestHarness(settings: settings(autoLaunch: false), llm: llm)
        configurePaired(harness.client)
        let model = harness.model
        await model.refreshStatus()
        XCTAssertEqual(model.ictrlStatus, pairedStatus)
        harness.executor.startGate = gate
        harness.executor.settle = ActionSettleFeedback(stable: true, screenChanged: true, waitedMs: 60)

        model.taskInput = "点一下"
        model.startTask()
        let started = await waitUntil(timeout: 4) {
            harness.executor.startCount == 1 && model.isRunning
        }
        XCTAssertTrue(started)

        let manualStop = Task { await model.stopICTRLManually() }
        let waiting = await waitUntil(timeout: 2) {
            model.isStoppingICTRL && harness.executor.waitForInFlightCount >= 1
        }
        XCTAssertTrue(waiting, "停服前应等待在途动作结束")
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(harness.client.callCount, 0, "在途动作结束前不得发送 stop_server")

        gate.open()
        await manualStop.value
        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "完成") && !model.isRunning && model.activeHistoryRecordID == nil
        }
        XCTAssertTrue(done, "实际阶段：\(model.phase)")
        XCTAssertEqual(harness.client.callCount, 1)
        XCTAssertTrue(harness.client.requestedStopServer)
        XCTAssertEqual(harness.client.lastCallMethod, "config")
        let record = model.taskHistory.first
        let events = record?.auditEvents ?? []
        XCTAssertTrue(events.contains {
            $0.type == TaskAuditEventType.ictrlWaitAction && $0.payload?["idle"]?.boolValue == true
        }, "应记录等待结果 idle=true")
        XCTAssertTrue(events.contains {
            $0.type == TaskAuditEventType.ictrlStop && $0.payload?["reason"]?.stringValue == "manual"
        })
    }

    func testManualStopICTRLProceedsAfterWaitTimeoutWithInFlightAction() async {
        let previous = AppModel.ictrlStopWaitActionTimeoutMs
        AppModel.ictrlStopWaitActionTimeoutMs = 80
        defer { AppModel.ictrlStopWaitActionTimeoutMs = previous }

        let gate = AsyncGate()
        let llm = FakeLlm(fastResponses: ["click 200 400\n", "done \"完成\"\n"])
        let harness = AppTestHarness(settings: settings(autoLaunch: false), llm: llm)
        configurePaired(harness.client)
        let model = harness.model
        await model.refreshStatus()
        harness.executor.startGate = gate
        harness.executor.settle = ActionSettleFeedback(stable: true, screenChanged: true, waitedMs: 60)

        model.taskInput = "点一下"
        model.startTask()
        let started = await waitUntil(timeout: 4) {
            harness.executor.startCount == 1 && model.isRunning
        }
        XCTAssertTrue(started)

        await model.stopICTRLManually()
        XCTAssertEqual(harness.client.callCount, 1, "等待超时后仍应发送 stop_server，避免卡死")
        XCTAssertTrue(harness.client.requestedStopServer)
        XCTAssertEqual(harness.executor.waitForInFlightCount, 1)
        XCTAssertTrue(harness.executor.isActionInFlight, "测试前提：超时时动作仍在途")
        let events = model.taskHistory.first?.auditEvents ?? []
        XCTAssertTrue(events.contains {
            $0.type == TaskAuditEventType.ictrlWaitAction && $0.payload?["idle"]?.boolValue == false
        })

        gate.open()
        let done = await waitUntil(timeout: 4) {
            model.phase == .completed(summary: "完成") && !model.isRunning
        }
        XCTAssertTrue(done, "实际阶段：\(model.phase)")
    }
}
