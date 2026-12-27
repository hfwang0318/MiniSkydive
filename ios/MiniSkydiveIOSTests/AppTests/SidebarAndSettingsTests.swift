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
        XCTAssertEqual(state.selectedTab, .settings, "默认打开设置分组")

        state.open()
        XCTAssertTrue(state.isOpen)
        XCTAssertEqual(state.selectedTab, .settings)

        state.open(tab: .records)
        XCTAssertTrue(state.isOpen)
        XCTAssertEqual(state.selectedTab, .records)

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

        XCTAssertEqual(SidebarTab.allCases, [.settings, .records, .about])
        XCTAssertEqual(SidebarTab.settings.title, "设置")
        XCTAssertEqual(SidebarTab.records.title, "记录")
        XCTAssertEqual(SidebarTab.about.title, "关于")
        XCTAssertFalse(SidebarTab.settings.systemImage.isEmpty)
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
