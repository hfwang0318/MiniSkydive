import XCTest
import UIKit
@testable import MiniSkydiveIOS

/// 侧边栏状态与设置编辑草稿（从 AppModel 读取、编辑、提交并持久化）。
@MainActor
final class SidebarAndSettingsTests: XCTestCase {

    // MARK: - SidebarState

    func testSidebarStateOpenCloseToggleAndTabs() {
        var state = SidebarState()
        XCTAssertFalse(state.isOpen, "默认关闭")
        XCTAssertEqual(state.selectedTab, .records, "默认打开排在第一位的「历史」分组")

        state.open()
        XCTAssertTrue(state.isOpen)
        XCTAssertEqual(state.selectedTab, .records)

        state.open(tab: .settings)
        XCTAssertTrue(state.isOpen)
        XCTAssertEqual(state.selectedTab, .settings)

        state.select(.about)
        XCTAssertTrue(state.isOpen)
        XCTAssertEqual(state.selectedTab, .about)

        state.close()
        XCTAssertFalse(state.isOpen)
        XCTAssertEqual(state.selectedTab, .about, "关闭后保留上次分组")

        state.toggle()
        XCTAssertTrue(state.isOpen)
        state.toggle()
        XCTAssertFalse(state.isOpen)

        XCTAssertEqual(SidebarTab.allCases, [.records, .settings, .about], "历史固定在第一个 tab")
        XCTAssertEqual(SidebarTab.records.title, "历史")
        XCTAssertEqual(SidebarTab.settings.title, "设置")
        XCTAssertEqual(SidebarTab.about.title, "关于")
        XCTAssertFalse(SidebarTab.settings.systemImage.isEmpty)
    }

    // MARK: - 侧边栏左滑关闭手势：垂直滚动不误触

    func testDrawerDragTrackerIgnoresVerticalScroll() {
        var tracker = SidebarDrawerDragTracker()
        // 在列表里向下滑：垂直位移大，带一点向左偏移也不能判定为关闭拖动
        tracker.update(translation: CGSize(width: -8, height: 42))
        XCTAssertFalse(tracker.isEngaged, "垂直下滑不应触发左滑关闭")
        XCTAssertTrue(tracker.isRejected)
        XCTAssertEqual(tracker.offset(translation: CGSize(width: -40, height: 120), drawerWidth: 360), 0)
        XCTAssertFalse(
            tracker.shouldClose(
                translation: CGSize(width: -40, height: 120),
                predictedEndTranslation: CGSize(width: -220, height: 260),
                drawerWidth: 360
            ),
            "一旦被判定为垂直滚动，本次手势保持忽略"
        )
    }

    func testDrawerDragTrackerRejectsDiagonalAndRightwardDrags() {
        var diagonal = SidebarDrawerDragTracker()
        diagonal.update(translation: CGSize(width: -22, height: 18))
        XCTAssertFalse(diagonal.isEngaged, "斜向拖动（水平不足垂直的 1.8 倍）不触发关闭")
        XCTAssertTrue(diagonal.isRejected)

        var rightward = SidebarDrawerDragTracker()
        rightward.update(translation: CGSize(width: 30, height: 2))
        XCTAssertFalse(rightward.isEngaged)
        XCTAssertTrue(rightward.isRejected)

        var small = SidebarDrawerDragTracker()
        small.update(translation: CGSize(width: -10, height: 2))
        XCTAssertFalse(small.isEngaged)
        XCTAssertFalse(small.isRejected, "未超过最小距离时继续等待方向判定")
    }

    func testDrawerDragTrackerHorizontalLeftEngagesAndCloses() {
        var tracker = SidebarDrawerDragTracker()
        tracker.update(translation: CGSize(width: -26, height: 6))
        XCTAssertTrue(tracker.isEngaged, "明显向左的水平拖动应跟手")
        XCTAssertFalse(tracker.isRejected)
        XCTAssertEqual(tracker.offset(translation: CGSize(width: -80, height: 12), drawerWidth: 360), -80)
        XCTAssertEqual(tracker.offset(translation: CGSize(width: -500, height: 0), drawerWidth: 360), -360, "偏移不超过侧边栏宽度")

        // 拖动超过宽度 28%：关闭
        XCTAssertTrue(
            tracker.shouldClose(
                translation: CGSize(width: -110, height: 10),
                predictedEndTranslation: CGSize(width: -140, height: 10),
                drawerWidth: 360
            )
        )
        // 仅轻微拖动：回弹不关闭
        XCTAssertFalse(
            tracker.shouldClose(
                translation: CGSize(width: -30, height: 4),
                predictedEndTranslation: CGSize(width: -40, height: 6),
                drawerWidth: 360
            )
        )
        // 快速水平甩动：预测终点超过一半且仍为水平方向
        XCTAssertTrue(
            tracker.shouldClose(
                translation: CGSize(width: -60, height: 6),
                predictedEndTranslation: CGSize(width: -240, height: 20),
                drawerWidth: 360
            )
        )
        // 结束位移突然变成垂直为主：不关闭
        XCTAssertFalse(
            tracker.shouldClose(
                translation: CGSize(width: -60, height: 90),
                predictedEndTranslation: CGSize(width: -260, height: 300),
                drawerWidth: 360
            )
        )
    }

    // MARK: - SettingsEditor：读取

    func testEditorLoadsCurrentSettingsFromModel() {
        var settings = appTestSettings(llmConfigured: true, keepAliveEnabled: false, ictrlBaseURL: "http://127.0.0.1:9333")
        settings.llm.model = "vision-model"
        settings.asr = ASRSettings(provider: .system, enabled: true, language: "zh-CN", autoStartTask: false)
        let harness = AppTestHarness(settings: settings)
        let editor = SettingsEditor(model: harness.model)

        XCTAssertEqual(editor.draft, settings, "编辑器初始草稿应来自 AppModel.settings")
        XCTAssertEqual(editor.draft.ictrl.baseURL, "http://127.0.0.1:9333")
        XCTAssertEqual(editor.draft.llm.model, "vision-model")
        XCTAssertEqual(editor.draft.asr.language, "zh-CN")
        XCTAssertFalse(editor.draft.keepAliveEnabled)
    }

    // MARK: - SettingsEditor：文本草稿提交（清洗 + 持久化 + 同步）

    func testEditorCommitSanitizesPersistsAndUpdatesModel() {
        let harness = AppTestHarness(settings: appTestSettings(llmConfigured: false, keepAliveEnabled: false))
        let model = harness.model
        let editor = SettingsEditor(model: model)

        editor.draft.ictrl.baseURL = "  http://10.0.0.8:8200  "
        editor.draft.llm.baseURL = "  https://api.example.com/v1  "
        editor.draft.llm.model = "  gpt-4o-mini  "
        editor.draft.llm.apiKey = "  sk-test  "
        editor.draft.llm.maxSteps = 99
        editor.draft.asr.language = "  en-US  "
        XCTAssertFalse(model.llmConfigured, "未 commit 前模型仍未配置")

        editor.commit()

        XCTAssertTrue(model.llmConfigured, "commit 后模型配置生效")
        XCTAssertEqual(model.settings.ictrl.baseURL, "http://10.0.0.8:8200")
        XCTAssertEqual(model.settings.llm.baseURL, "https://api.example.com/v1")
        XCTAssertEqual(model.settings.llm.model, "gpt-4o-mini")
        XCTAssertEqual(model.settings.llm.apiKey, "sk-test")
        XCTAssertEqual(model.settings.llm.maxSteps, 48, "最大步数应钳制到 2…48")
        XCTAssertEqual(model.settings.asr.language, "en-US")
        XCTAssertEqual(harness.store.stored, model.settings, "commit 应写入设置存储")
        XCTAssertEqual(harness.container.settingsBox.value, model.settings, "commit 应同步到容器设置盒")

        // 下一次检查连接使用新地址
        harness.client.connectionStatusResult = .runnerNotRunning("timeout")
        let exp = expectation(description: "refreshStatus")
        Task { @MainActor in
            await model.refreshStatus()
            exp.fulfill()
        }
        wait(for: [exp], timeout: 2)
        XCTAssertEqual(harness.client.lastBaseURL, "http://10.0.0.8:8200")
    }

    // MARK: - SettingsEditor：开关 / 步进器 / 识别方式即时生效

    func testEditorImmediateControlsCommitAndPersist() {
        let harness = AppTestHarness(settings: appTestSettings(keepAliveEnabled: false))
        let model = harness.model
        let editor = SettingsEditor(model: model)

        editor.setMaxSteps(12)
        XCTAssertEqual(model.settings.llm.maxSteps, 12)
        XCTAssertEqual(harness.store.stored.llm.maxSteps, 12)

        editor.setMaxSteps(100)
        XCTAssertEqual(model.settings.llm.maxSteps, 48, "超出范围应钳制到 48")
        editor.setMaxSteps(1)
        XCTAssertEqual(model.settings.llm.maxSteps, 2, "低于范围应钳制到 2")

        editor.setASREnabled(true)
        XCTAssertTrue(model.settings.asr.enabled)
        XCTAssertTrue(harness.store.stored.asr.enabled)
        XCTAssertEqual(harness.liveSpeech.startCallCount, 0, "仅打开 ASR 开关不自动开麦，由语音球控制")

        editor.setAutoStartTask(false)
        XCTAssertFalse(model.settings.asr.autoStartTask)
        XCTAssertFalse(harness.store.stored.asr.autoStartTask)

        editor.setKeepAliveEnabled(true)
        XCTAssertTrue(model.keepAliveRunning, "打开保活开关应立即启动静音保活")
        XCTAssertTrue(harness.store.stored.keepAliveEnabled)
        editor.setKeepAliveEnabled(false)
        XCTAssertFalse(model.keepAliveRunning, "关闭保活开关应立即停止静音保活")
        XCTAssertFalse(harness.store.stored.keepAliveEnabled)

        harness.keeper.stop()
    }

    func testEditorSwitchesASRProviderAndFillsDefaultLanguage() {
        var settings = appTestSettings(keepAliveEnabled: false)
        settings.asr = ASRSettings(provider: .openAICompatible, enabled: true, baseURL: "https://asr.test/v1", model: "whisper-1", language: "")
        let harness = AppTestHarness(settings: settings)
        let model = harness.model
        let editor = SettingsEditor(model: model)

        editor.setASRProvider(.system)
        XCTAssertEqual(model.settings.asr.provider, .system)
        XCTAssertEqual(model.settings.asr.language, "zh-CN", "切到 iOS 自带且语言为空时补默认 zh-CN")
        XCTAssertEqual(harness.store.stored.asr.provider, .system)
        XCTAssertEqual(harness.store.stored.asr.language, "zh-CN")

        editor.setASRProvider(.openAICompatible)
        XCTAssertEqual(model.settings.asr.provider, .openAICompatible)
        XCTAssertEqual(harness.store.stored.asr.provider, .openAICompatible)
    }

    func testEditorReloadPicksUpExternalSettingsChange() {
        let harness = AppTestHarness(settings: appTestSettings(keepAliveEnabled: false))
        let model = harness.model
        let editor = SettingsEditor(model: model)

        editor.draft.llm.model = "未提交的草稿"
        var updated = model.settings
        updated.llm.model = "外部更新"
        model.saveSettings(updated)

        editor.reload()
        XCTAssertEqual(editor.draft.llm.model, "外部更新", "重新打开侧边栏应载入最新设置，丢弃旧草稿")
    }

    func testEditorCommitAfterASRDisabledDoesNotStartListening() async {
        var settings = appTestSettings(keepAliveEnabled: false)
        settings.asr = ASRSettings(provider: .system, enabled: true, language: "zh-CN", autoStartTask: true)
        let harness = AppTestHarness(settings: settings)
        let model = harness.model
        let editor = SettingsEditor(model: model)

        editor.setASREnabled(false)
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertFalse(model.settings.asr.enabled)
        XCTAssertFalse(model.isLiveListening)
        XCTAssertEqual(harness.liveSpeech.startCallCount, 0)
    }

    // MARK: - 历史详情辅助格式

    func testTaskHistoryFormattingAndOutcomeStyles() {
        XCTAssertEqual(TaskHistoryFormat.durationText(0.42), "420 毫秒")
        XCTAssertEqual(TaskHistoryFormat.durationText(3.26), "3.3 秒")
        XCTAssertEqual(TaskHistoryFormat.durationText(65), "1 分 05 秒")

        let record = TaskHistoryRecord(
            goal: "打开设置",
            startedAt: Date(timeIntervalSince1970: 100),
            endedAt: Date(timeIntervalSince1970: 102.5),
            outcome: .completed(summary: "好了"),
            finalMessage: "好了"
        )
        XCTAssertEqual(record.duration ?? 0, 2.5, accuracy: 0.0001)
        XCTAssertEqual(TaskHistoryFormat.durationText(for: record), "2.5 秒")

        XCTAssertEqual(TaskOutcome.running.statusTitle, "运行中")
        XCTAssertEqual(TaskOutcome.stopped.statusTitle, "已停止")
        XCTAssertEqual(TaskOutcome.interrupted.statusTitle, "已中断")
        XCTAssertNil(TaskOutcome.completed(summary: "").errorMessage)
        XCTAssertEqual(TaskOutcome.failed(message: "  ").errorMessage, nil, "空白失败原因不产生错误说明")
        XCTAssertNotNil(TaskOutcome.failed(message: "网络超时").errorMessage)
        XCTAssertEqual(TaskOutcome.interrupted.errorMessage, "任务未正常结束")
    }
}
