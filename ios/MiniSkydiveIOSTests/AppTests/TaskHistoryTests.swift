import XCTest
@testable import MiniSkydiveIOS

/// 任务历史持久化与详情数据：完成/失败/停止/中断、重启恢复、barge-in、清空会话、删除与清空、截图保留上限。
@MainActor
final class TaskHistoryTests: XCTestCase {

    private func liveSettings(autoStartTask: Bool = true) -> AppSettings {
        var settings = appTestSettings(keepAliveEnabled: false)
        settings.asr = ASRSettings(provider: .system, enabled: true, language: "zh-CN", autoStartTask: autoStartTask)
        return settings
    }

    // MARK: - 完成的任务：记录指令、步骤、截图与耗时

    func testCompletedTaskIsPersistedWithStepsScreenshotsAndDuration() async {
        let llm = FakeLlm(fastResponses: ["click 10 20\n", "done \"完成\"\n"])
        let harness = AppTestHarness(settings: appTestSettings(keepAliveEnabled: false), llm: llm)
        let model = harness.model

        model.taskInput = "打开设置并查看 Wi-Fi"
        model.startTask()
        let finished = await waitUntil(timeout: 5) { model.phase == .completed(summary: "完成") && !model.isRunning }
        XCTAssertTrue(finished, "实际阶段：\(String(describing: model.phase))")

        XCTAssertNil(model.activeHistoryRecordID, "任务结束后不再有运行中的历史记录")
        XCTAssertEqual(model.taskHistory.count, 1)
        guard let record = model.taskHistory.first else { return XCTFail("应生成一条历史记录") }

        XCTAssertEqual(record.goal, "打开设置并查看 Wi-Fi")
        XCTAssertEqual(record.outcome, .completed(summary: "完成"))
        XCTAssertEqual(record.finalMessage, "完成")
        XCTAssertEqual(record.statusTitle, "已完成")
        XCTAssertFalse(record.isRunning)
        XCTAssertNotNil(record.endedAt, "终态应写入结束时间")
        XCTAssertNotNil(record.duration, "应可计算耗时")
        XCTAssertGreaterThanOrEqual(record.duration ?? -1, 0)
        XCTAssertNil(record.errorMessage)

        // 步骤明细：用户目标、模型指令、执行动作、执行结果
        XCTAssertTrue(record.steps.contains { $0.kind == .user && $0.text == "打开设置并查看 Wi-Fi" })
        XCTAssertTrue(record.steps.contains { $0.kind == .model && $0.text.contains("click 10 20") })
        XCTAssertTrue(record.steps.contains { $0.kind == .action && $0.text == "click 10 20" })
        XCTAssertTrue(record.steps.contains { $0.kind == .result })
        XCTAssertEqual(record.steps.first?.kind, .user, "第一条应为用户指令")

        // 截图引用与文件数据
        XCTAssertFalse(record.screenshots.isEmpty, "任务截图应随历史保存")
        XCTAssertLessThanOrEqual(record.screenshots.count, TaskHistoryRecord.maxScreenshotsPerTask)
        if let latest = record.latestScreenshot {
            XCTAssertGreaterThan(latest.pixelWidth, 0)
            XCTAssertFalse(latest.reference.isEmpty)
            XCTAssertNotNil(model.historyScreenshotData(for: latest.reference), "截图引用应能读回数据")
        }

        // 已写入历史存储
        XCTAssertEqual(harness.historyStore.load().count, 1)
        XCTAssertEqual(harness.historyStore.load().first?.id, record.id)
        XCTAssertEqual(harness.historyStore.storedScreenshotReferences.count, record.screenshots.count)

        // 按 id 取记录
        XCTAssertEqual(model.historyRecord(id: record.id), record)
        XCTAssertNil(model.historyRecord(id: UUID()))
    }

    // MARK: - App 重启后历史仍在

    func testHistorySurvivesRelaunchFromSameStore() async {
        let store = InMemoryTaskHistoryStore()
        let llm = FakeLlm(fastResponses: ["done \"重启前完成\"\n"])
        let first = AppTestHarness(settings: appTestSettings(keepAliveEnabled: false), llm: llm, historyStore: store)
        first.model.taskInput = "重启前的任务"
        first.model.startTask()
        let finished = await waitUntil(timeout: 4) { first.model.phase == .completed(summary: "重启前完成") && !first.model.isRunning }
        XCTAssertTrue(finished)
        guard let original = first.model.taskHistory.first else { return XCTFail("应生成历史记录") }
        XCTAssertFalse(original.screenshots.isEmpty)

        // 模拟 App 重启：用同一存储创建新的 AppModel
        let second = AppTestHarness(settings: appTestSettings(keepAliveEnabled: false), historyStore: store)
        let restored = second.model.taskHistory
        XCTAssertEqual(restored.count, 1, "App 重启后历史任务仍在")
        guard let record = restored.first else { return XCTFail("应恢复历史记录") }
        XCTAssertEqual(record.id, original.id)
        XCTAssertEqual(record.goal, "重启前的任务")
        XCTAssertEqual(record.outcome, .completed(summary: "重启前完成"))
        XCTAssertEqual(record.finalMessage, "重启前完成")
        XCTAssertEqual(record.steps.map(\.text), original.steps.map(\.text), "步骤明细应完整恢复")
        XCTAssertEqual(record.screenshots.map(\.reference), original.screenshots.map(\.reference))
        XCTAssertNotNil(second.model.historyScreenshotData(for: original.screenshots[0].reference), "重启后截图仍可读取")
        XCTAssertEqual(record.duration ?? -1, original.duration ?? -2, accuracy: 0.0001)
    }

    // MARK: - 失败 / 停止

    func testFailedTaskRecordCapturesFailureMessage() async {
        let llm = FakeLlm(fastError: FakeLlm.SampleError(message: "HTTP 500：服务端错误"))
        let harness = AppTestHarness(settings: appTestSettings(keepAliveEnabled: false), llm: llm)
        let model = harness.model

        model.taskInput = "打开设置"
        model.startTask()
        let failed = await waitUntil(timeout: 4) { model.phase.isFailed && !model.isRunning }
        XCTAssertTrue(failed)

        guard let record = model.taskHistory.first else { return XCTFail("失败任务也应写入历史") }
        XCTAssertEqual(record.statusTitle, "失败")
        guard case .failed(let message) = record.outcome else {
            return XCTFail("失败任务终态应为 failed，实际：\(record.outcome)")
        }
        XCTAssertTrue(message.contains("调用模型出错"), "实际：\(message)")
        XCTAssertTrue(message.contains("HTTP 500"), "实际：\(message)")
        XCTAssertEqual(record.finalMessage, message)
        XCTAssertEqual(record.errorMessage, message)
        XCTAssertNotNil(record.endedAt)
        XCTAssertTrue(record.steps.contains { $0.kind == .error }, "失败步骤应记录在历史里")
        XCTAssertEqual(harness.store.stored.llm.model, model.settings.llm.model)
    }

    func testStoppedTaskRecordOutcomeStopped() async {
        let llm = FakeLlm(blockingFast: true)
        let harness = AppTestHarness(settings: appTestSettings(keepAliveEnabled: false), llm: llm)
        let model = harness.model

        model.taskInput = "打开设置"
        model.startTask()
        let started = await waitUntil { llm.fastCallCount >= 1 }
        XCTAssertTrue(started)
        XCTAssertNotNil(model.activeHistoryRecordID, "运行中应有活动历史记录")
        XCTAssertEqual(model.taskHistory.first?.isRunning, true)

        model.stopTask()
        let stopped = await waitUntil(timeout: 3) { model.phase == .stopped && !model.isRunning }
        XCTAssertTrue(stopped)

        guard let record = model.taskHistory.first else { return XCTFail("应有历史记录") }
        XCTAssertEqual(record.outcome, .stopped)
        XCTAssertEqual(record.finalMessage, "已停止")
        XCTAssertEqual(record.statusTitle, "已停止")
        XCTAssertNotNil(record.endedAt)
        XCTAssertTrue(record.steps.contains { $0.text == "已请求停止任务" }, "停止请求步骤应保存")
        XCTAssertNil(model.activeHistoryRecordID)
    }

    // MARK: - 语音 barge-in：旧任务停止、新任务开始，各留一条历史

    func testBargeInFinalizesOldTaskAsStoppedAndRecordsNewTask() async {
        let llm = FakeLlm(fastResponses: ["click 10 20\n", "click 30 40\n", "done \"新任务完成\"\n"])
        let executor = FakeExecutor()
        let gate = AsyncGate()
        executor.startGate = gate
        let harness = AppTestHarness(settings: liveSettings(autoStartTask: true), llm: llm, executor: executor)
        let live = harness.liveSpeech
        let model = harness.model

        model.toggleVoiceOrb()
        let listening = await waitUntil { model.isLiveListening }
        XCTAssertTrue(listening)

        // 第一条语音指令开始任务并停在执行动作
        live.emit(.final("打开设置"))
        let inAction = await waitUntil(timeout: 4) { executor.startCount == 1 }
        XCTAssertTrue(inAction)
        XCTAssertEqual(model.taskHistory.count, 1)
        XCTAssertEqual(model.taskHistory.first?.goal, "打开设置")
        XCTAssertEqual(model.taskHistory.first?.isRunning, true)
        let oldID = model.taskHistory.first?.id

        // 新语音指令打断旧任务（新任务停在第二个动作上，保持运行中便于断言）
        live.emit(.final("打开微信"))
        let switched = await waitUntil(timeout: 4) {
            llm.fastCallCount == 2
                && model.steps.contains { $0.kind == .user && $0.text == "打开微信" }
                && model.steps.contains { $0.kind == .action && $0.text == "click 30 40" }
        }
        XCTAssertTrue(switched, "新语音指令应中止旧任务并开始新任务")
        XCTAssertEqual(model.taskHistory.count, 2, "旧任务与新任务各保留一条历史")
        guard let oldRecord = model.taskHistory.first(where: { $0.id == oldID }),
              let newRecord = model.taskHistory.first(where: { $0.goal == "打开微信" }) else {
            return XCTFail("应能找到新旧两条历史记录")
        }
        XCTAssertEqual(oldRecord.outcome, .stopped)
        XCTAssertEqual(oldRecord.finalMessage, "被新指令中断")
        XCTAssertNotNil(oldRecord.endedAt)
        XCTAssertTrue(oldRecord.steps.contains { $0.kind == .user && $0.text == "打开设置" })
        XCTAssertEqual(newRecord.goal, "打开微信")
        XCTAssertTrue(newRecord.isRunning)
        XCTAssertEqual(model.activeHistoryRecordID, newRecord.id)
        XCTAssertEqual(model.taskHistory.first?.id, newRecord.id, "最新任务排在最前")

        gate.open()
        let finished = await waitUntil(timeout: 4) { model.phase == .completed(summary: "新任务完成") && !model.isRunning }
        XCTAssertTrue(finished)
        XCTAssertEqual(model.taskHistory.count, 2)
        XCTAssertEqual(model.taskHistory.first?.outcome, .completed(summary: "新任务完成"))
        XCTAssertNil(model.activeHistoryRecordID)
        harness.keeper.stop()
    }

    // MARK: - 清空会话保留历史

    func testClearSessionFinalizesRunningRecordAsStoppedAndKeepsHistory() async {
        let llm = FakeLlm(blockingFast: true)
        let harness = AppTestHarness(settings: appTestSettings(keepAliveEnabled: false), llm: llm)
        let model = harness.model

        model.taskInput = "打开设置"
        model.startTask()
        let started = await waitUntil { llm.fastCallCount >= 1 }
        XCTAssertTrue(started)
        let recordID = model.activeHistoryRecordID
        XCTAssertNotNil(recordID)

        model.clearSession()

        XCTAssertTrue(model.steps.isEmpty)
        XCTAssertNil(model.activeHistoryRecordID)
        XCTAssertEqual(model.taskHistory.count, 1, "清空会话不应删除历史任务")
        let record = model.taskHistory[0]
        XCTAssertEqual(record.id, recordID)
        XCTAssertEqual(record.outcome, .stopped)
        XCTAssertEqual(record.finalMessage, "会话已清空")
        XCTAssertNotNil(record.endedAt)
        XCTAssertEqual(harness.historyStore.load().first?.outcome, .stopped)
    }

    // MARK: - 上次运行中退出：启动恢复为已中断

    func testRunningRecordRecoveredAsInterruptedOnRelaunch() {
        let startedAt = Date().addingTimeInterval(-10)
        let step = TaskHistoryStep(step: 0, kind: .user, text: "打开设置", timestamp: startedAt.addingTimeInterval(1))
        let running = TaskHistoryRecord(
            goal: "打开设置",
            startedAt: startedAt,
            outcome: .running,
            steps: [step],
            screenshots: []
        )
        let store = InMemoryTaskHistoryStore(records: [running])
        let harness = AppTestHarness(settings: appTestSettings(keepAliveEnabled: false), historyStore: store)
        let model = harness.model

        XCTAssertEqual(model.taskHistory.count, 1)
        let record = model.taskHistory[0]
        XCTAssertEqual(record.outcome, .interrupted, "上次运行中退出的任务应恢复为已中断")
        XCTAssertEqual(record.statusTitle, "已中断")
        XCTAssertEqual(record.finalMessage, "任务未正常结束（App 已退出或被系统终止）")
        XCTAssertNotNil(record.endedAt)
        XCTAssertEqual(record.endedAt, step.timestamp, "结束时间取最后一次活动时间")
        XCTAssertFalse(record.isRunning)
        XCTAssertEqual(record.errorMessage, record.finalMessage)
        XCTAssertEqual(store.load().first?.outcome, .interrupted, "恢复结果应写回存储")
        XCTAssertNil(model.activeHistoryRecordID)
        XCTAssertEqual(model.voiceOrbPresentation.phase, .standby)
    }

    // MARK: - 删除单条 / 清空全部（运行中的记录不可删除）

    func testDeleteSingleRecordAndClearHistory() async {
        let llm = FakeLlm(fastResponses: ["done \"一\"\n", "done \"二\"\n"])
        let harness = AppTestHarness(settings: appTestSettings(keepAliveEnabled: false), llm: llm)
        let model = harness.model

        model.taskInput = "任务一"
        model.startTask()
        _ = await waitUntil(timeout: 4) { model.phase == .completed(summary: "一") && !model.isRunning }
        model.taskInput = "任务二"
        model.startTask()
        let secondDone = await waitUntil(timeout: 4) { model.phase == .completed(summary: "二") && !model.isRunning }
        XCTAssertTrue(secondDone)

        XCTAssertEqual(model.taskHistory.map(\.goal), ["任务二", "任务一"], "最新任务在前")
        XCTAssertEqual(harness.historyStore.load().count, 2)

        let olderID = model.taskHistory[1].id
        model.deleteHistoryRecord(id: olderID)
        XCTAssertEqual(model.taskHistory.map(\.goal), ["任务二"])
        XCTAssertEqual(harness.historyStore.load().map(\.goal), ["任务二"], "删除应同步到存储")

        model.clearTaskHistory()
        XCTAssertTrue(model.taskHistory.isEmpty)
        XCTAssertTrue(harness.historyStore.load().isEmpty, "清空历史应同步到存储")
        XCTAssertEqual(harness.historyStore.storedScreenshotReferences, [], "清空历史应清理截图文件")
    }

    func testRunningRecordCannotBeDeletedOrCleared() async {
        let llm = FakeLlm(blockingFast: true)
        let harness = AppTestHarness(settings: appTestSettings(keepAliveEnabled: false), llm: llm)
        let model = harness.model

        model.taskInput = "运行中的任务"
        model.startTask()
        let started = await waitUntil { llm.fastCallCount >= 1 }
        XCTAssertTrue(started)
        guard let runningID = model.activeHistoryRecordID else { return XCTFail("应有运行中记录") }

        model.deleteHistoryRecord(id: runningID)
        XCTAssertEqual(model.taskHistory.count, 1, "运行中的记录不允许删除")
        model.clearTaskHistory()
        XCTAssertEqual(model.taskHistory.count, 1, "清空历史时保留正在写入的运行中记录")
        XCTAssertEqual(model.taskHistory.first?.id, runningID)

        model.stopTask()
        _ = await waitUntil(timeout: 3) { model.phase == .stopped && !model.isRunning }
        XCTAssertNil(model.activeHistoryRecordID)
        model.deleteHistoryRecord(id: runningID)
        XCTAssertTrue(model.taskHistory.isEmpty, "任务结束后可删除")
    }

    // MARK: - 截图数量上限：只保留最近 6 张

    func testScreenshotRetentionKeepsLatestSixAndDeletesEvicted() async {
        // 每次点击不同坐标，避免「同位置重复点击升级慢校验」提前结束任务；
        // 第 6 次点击后大脑会做一次慢校验，让假反思继续执行，再以 done 收尾，确保产生超过 6 张截图。
        let clicks = (0..<7).map { index in "click \(20 + index * 15) \(40 + index * 25)\n" }
        let llm = FakeLlm(
            fastResponses: clicks + ["done \"完成\"\n"],
            reflectResponses: [
                ReflectionDecision(taskCompleted: false, shouldContinue: true, nextActionPlan: "继续点击"),
                ReflectionDecision(taskCompleted: true, shouldContinue: false, nextActionPlan: ""),
            ]
        )
        var settings = appTestSettings(keepAliveEnabled: false)
        settings.llm.maxSteps = 16
        let harness = AppTestHarness(settings: settings, llm: llm)
        let model = harness.model

        model.taskInput = "连续点击"
        model.startTask()
        let finished = await waitUntil(timeout: 12) { model.phase == .completed(summary: "完成") && !model.isRunning }
        XCTAssertTrue(finished, "实际阶段：\(String(describing: model.phase))，截图数：\(harness.screenshotSource.captureCount)")

        guard let record = model.taskHistory.first else { return XCTFail("应有历史记录") }
        XCTAssertGreaterThan(harness.screenshotSource.captureCount, TaskHistoryRecord.maxScreenshotsPerTask,
                             "测试前提：截图数量应超过保留上限")
        // 保留策略：决策帧最多 6 张；慢校验帧（verification）独立保留，不占决策帧名额、不被决策帧淘汰。
        let decisionScreenshots = record.screenshots.filter { !$0.isVerification }
        let verificationScreenshots = record.screenshots.filter(\.isVerification)
        XCTAssertEqual(decisionScreenshots.count, TaskHistoryRecord.maxScreenshotsPerTask,
                       "决策帧每任务最多保留 6 张")
        XCTAssertFalse(verificationScreenshots.isEmpty, "慢校验帧应落盘并独立保留")
        XCTAssertEqual(record.screenshots.count, decisionScreenshots.count + verificationScreenshots.count)
        XCTAssertEqual(harness.historyStore.storedScreenshotReferences.count, record.screenshots.count,
                       "被淘汰的决策帧截图文件应删除，保留的决策帧与校验帧缩略图仍在")
        for shot in verificationScreenshots {
            XCTAssertNotNil(harness.historyStore.screenshotData(for: shot.reference), "校验帧缩略图不应被淘汰")
            XCTAssertEqual(shot.role, TaskScreenshotRole.verification.rawValue)
            if let originalRef = shot.originalReference {
                XCTAssertNotNil(harness.historyStore.originalData(for: originalRef), "校验帧原图应保留")
            }
        }
        // 保留的决策帧应是最近 6 张（序号递增），整体最新一张等于最后一张截图事件
        let decisionSequences = decisionScreenshots.map(\.sequence)
        XCTAssertEqual(decisionSequences, decisionSequences.sorted(), "保留的决策帧按时间顺序排列")
        XCTAssertGreaterThan(decisionSequences.first ?? 0, 1, "最早的决策帧应已被淘汰")
        XCTAssertEqual(record.screenshots.last?.sequence, model.latestScreenshot?.sequence, "最新一张必须保留")
    }
}
