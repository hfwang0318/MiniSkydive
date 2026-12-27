import SwiftUI
import XCTest
@testable import MiniSkydiveIOS

@MainActor
final class AppModelStatusTests: XCTestCase {

    private let device = ICTRLDeviceInfo(deviceID: "abcdef1234567890", protocolVersion: "1", serverVersion: "0.1")

    // MARK: - 连接状态映射

    func testRefreshStatusMapsRunnerNotRunning() async {
        let harness = AppTestHarness()
        let model = harness.model
        harness.client.connectionStatusResult = .runnerNotRunning("connection refused")

        await model.refreshStatus()

        XCTAssertEqual(model.ictrlStatus, .runnerNotRunning("connection refused"), "应映射为引擎未启动")
        XCTAssertFalse(model.isCheckingConnection, "刷新结束后必须复位 isCheckingConnection")
        XCTAssertEqual(model.connectionStatusText, "未启动")
        XCTAssertEqual(model.connectionStatusPillState, .notReady)
        XCTAssertNil(model.pairingStatus, "未配对时不应有配对详情")
        XCTAssertEqual(harness.client.connectionStatusCallCount, 1)
        XCTAssertEqual(harness.client.lastBaseURL, "http://127.0.0.1:8200", "应使用设置里的 iCTRL 地址")
        XCTAssertEqual(harness.client.pairingStatusCallCount, 0, "未配对时无需拉取配对详情")
    }

    func testRefreshStatusMapsNotPaired() async {
        let harness = AppTestHarness()
        let model = harness.model
        harness.client.connectionStatusResult = .notPaired(device)

        await model.refreshStatus()

        XCTAssertEqual(model.ictrlStatus, .notPaired(device), "应映射为未配对")
        XCTAssertEqual(model.connectionStatusText, "未配对")
        XCTAssertEqual(model.connectionStatusPillState, .waiting)
        XCTAssertFalse(model.isCheckingConnection)
        XCTAssertNil(model.pairingStatus)
        XCTAssertTrue(model.connectionStatusDetail.contains("配对"), "未配对提示应引导用户去配对")
    }

    func testRefreshStatusMapsPaired() async {
        let harness = AppTestHarness()
        let model = harness.model
        let expires = Date(timeIntervalSince1970: 1_800_000_000)
        harness.client.connectionStatusResult = .paired(device, expiresAt: expires)
        harness.client.pairingStatusResult = ICTRLPairingStatus(
            isPaired: true,
            deviceID: device.deviceID,
            clientName: "MiniSkydive",
            expiresAt: expires
        )

        await model.refreshStatus()

        XCTAssertEqual(model.ictrlStatus, .paired(device, expiresAt: expires), "应映射为已就绪")
        XCTAssertEqual(model.connectionStatusText, "已就绪")
        XCTAssertEqual(model.connectionStatusPillState, .ready)
        XCTAssertFalse(model.isCheckingConnection)
        XCTAssertEqual(model.pairingStatus?.clientName, "MiniSkydive")
        XCTAssertEqual(harness.client.pairingStatusCallCount, 1, "已配对时应拉取配对详情")

        let summary = model.pairingStatusText
        XCTAssertTrue(summary.contains("已配对"), "配对状态应显示已配对，实际：\(summary)")
        XCTAssertTrue(summary.contains("abcdef12"), "应显示 deviceID 前 8 位，实际：\(summary)")
        XCTAssertTrue(summary.contains("MiniSkydive"), "应显示 clientName，实际：\(summary)")
        XCTAssertTrue(summary.contains("到期"), "应显示到期时间，实际：\(summary)")
    }

    func testRefreshStatusUsesUpdatedICTRLBaseURL() async {
        let harness = AppTestHarness(settings: appTestSettings(ictrlBaseURL: "http://127.0.0.1:8200"))
        let model = harness.model
        var updated = model.settings
        updated.ictrl.baseURL = "  http://10.0.0.2:9000  "
        model.saveSettings(updated)
        harness.client.connectionStatusResult = .runnerNotRunning("timeout")

        await model.refreshStatus()

        XCTAssertEqual(harness.client.lastBaseURL, "http://10.0.0.2:9000", "保存设置时地址应去空白并生效")
        XCTAssertEqual(model.ictrlStatus, .runnerNotRunning("timeout"))
        XCTAssertFalse(model.isCheckingConnection)
    }

    // MARK: - 配对

    func testPairDeviceShowsWaitingThenSucceeds() async {
        let harness = AppTestHarness()
        let model = harness.model
        let gate = AsyncGate()
        harness.client.pairGate = gate
        harness.client.pairResult = .success(device)
        harness.client.connectionStatusResult = .paired(device, expiresAt: nil)
        harness.client.pairingStatusResult = ICTRLPairingStatus(isPaired: true, deviceID: device.deviceID, clientName: "MiniSkydive")

        let task = Task { await model.pairDevice() }

        let enteredPairing = await waitUntil { model.isPairing }
        XCTAssertTrue(enteredPairing, "配对请求期间 isPairing 应为 true")
        XCTAssertTrue(
            model.pairingMessage?.contains("等待在 iPhone 的 iCTRL 通知中点击允许") ?? false,
            "配对应提示等待允许，实际：\(model.pairingMessage ?? "nil")"
        )
        XCTAssertEqual(harness.client.lastClientName, "MiniSkydive")
        XCTAssertEqual(harness.client.lastBaseURL, "http://127.0.0.1:8200")

        gate.open()
        await task.value

        XCTAssertFalse(model.isPairing, "配对结束后 isPairing 应复位")
        XCTAssertEqual(model.pairingMessage, "配对成功")
        XCTAssertNil(model.statusMessage, "配对成功不应留下错误横幅")
        XCTAssertEqual(model.ictrlStatus, .paired(device, expiresAt: nil), "配对成功后应刷新为已就绪")
        XCTAssertEqual(model.connectionStatusText, "已就绪")
        XCTAssertEqual(harness.client.pairCallCount, 1)
    }

    func testPairDeviceFailurePairingDenied() async {
        let harness = AppTestHarness()
        let model = harness.model
        harness.client.pairResult = .failure(AutomationError.pairingDenied("用户拒绝"))

        await model.pairDevice()

        let expected = AutomationError.pairingDenied("用户拒绝").errorDescription
        XCTAssertFalse(model.isPairing, "失败后 isPairing 必须复位")
        XCTAssertEqual(model.pairingMessage, expected, "设置页应显示失败原因")
        XCTAssertEqual(model.statusMessage, expected, "主界面横幅应可见错误")
        XCTAssertEqual(model.statusMessageStyle, .error)
        XCTAssertNotNil(model.statusMessage, "配对失败禁止静默")
        XCTAssertEqual(harness.client.pairCallCount, 1)
        XCTAssertEqual(model.ictrlStatus, .runnerNotRunning("尚未检查连接"), "失败后不应伪造已配对状态")
    }

    func testPairDeviceFailureBusy() async {
        let harness = AppTestHarness()
        let model = harness.model
        harness.client.pairResult = .failure(AutomationError.pairingBusy("pair_cooldown"))

        await model.pairDevice()

        XCTAssertFalse(model.isPairing)
        XCTAssertNotNil(model.pairingMessage)
        XCTAssertEqual(model.statusMessage, AutomationError.pairingBusy("pair_cooldown").errorDescription)
    }

    func testPairDeviceUnexpectedErrorIsVisible() async {
        let harness = AppTestHarness()
        let model = harness.model
        let nsError = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "网络不可达"])
        harness.client.pairResult = .failure(nsError)

        await model.pairDevice()

        XCTAssertFalse(model.isPairing)
        XCTAssertTrue(model.pairingMessage?.contains("配对失败") ?? false, "应提示配对失败，实际：\(model.pairingMessage ?? "nil")")
        XCTAssertTrue(model.pairingMessage?.contains("网络不可达") ?? false)
        XCTAssertNotNil(model.statusMessage)
        XCTAssertEqual(model.statusMessageStyle, .error)
    }

    func testUnpairDeviceClearsPairingAndRefreshes() async {
        let harness = AppTestHarness()
        let model = harness.model
        harness.client.connectionStatusResult = .paired(device, expiresAt: nil)
        harness.client.pairingStatusResult = ICTRLPairingStatus(isPaired: true, deviceID: device.deviceID, clientName: "MiniSkydive")
        await model.refreshStatus()
        XCTAssertEqual(model.connectionStatusText, "已就绪")

        await model.unpairDevice()

        XCTAssertEqual(harness.client.clearPairingCallCount, 1)
        XCTAssertEqual(model.pairingMessage, "已解除配对")
        XCTAssertEqual(model.connectionStatusText, "未配对", "解除配对后应刷新为未配对")
        XCTAssertNil(model.pairingStatus)
    }

    // MARK: - 设置持久化

    func testLlmConfiguredReflectsSettingsSaveAndPersists() {
        let harness = AppTestHarness(settings: appTestSettings(llmConfigured: false, keepAliveEnabled: false))
        let model = harness.model

        XCTAssertFalse(model.llmConfigured, "初始模型未配置")
        XCTAssertEqual(model.modelStatusPillState, .notReady)

        var draft = model.settings
        draft.llm.baseURL = "  https://api.example.com/v1  "
        draft.llm.model = "  gpt-4o-mini  "
        draft.llm.apiKey = "  sk-abc  "
        draft.llm.maxSteps = 99
        model.saveSettings(draft)

        XCTAssertTrue(model.llmConfigured, "保存 Base URL 与 Model 后应变为已配置")
        XCTAssertEqual(model.modelStatusPillState, .ready)
        XCTAssertEqual(model.settings.llm.baseURL, "https://api.example.com/v1", "保存时应去空白")
        XCTAssertEqual(model.settings.llm.model, "gpt-4o-mini")
        XCTAssertEqual(model.settings.llm.apiKey, "sk-abc")
        XCTAssertEqual(model.settings.llm.maxSteps, 48, "最大步数应钳制到 2...48")
        XCTAssertEqual(harness.store.stored, model.settings, "保存后必须写入 SettingsRepository")
        XCTAssertEqual(harness.container.settingsBox.value, model.settings, "容器设置盒应与模型同步")

        var cleared = model.settings
        cleared.llm.model = "   "
        model.saveSettings(cleared)

        XCTAssertFalse(model.llmConfigured, "清空 Model 后应回到未配置")
        XCTAssertEqual(harness.store.stored.llm.model, "", "存储里应保存去空白后的值")
        XCTAssertEqual(harness.container.settingsBox.value.llm.model, "")
    }

    func testSaveSettingsClampsMaxStepsLowerBound() {
        let harness = AppTestHarness(settings: appTestSettings(keepAliveEnabled: false))
        let model = harness.model
        var draft = model.settings
        draft.llm.maxSteps = 1
        model.saveSettings(draft)
        XCTAssertEqual(model.settings.llm.maxSteps, 2, "最大步数最小为 2")
    }

    func testSaveSettingsStartsAndStopsKeepAlive() {
        let harness = AppTestHarness(settings: appTestSettings(keepAliveEnabled: false))
        let model = harness.model

        XCTAssertFalse(model.keepAliveRunning, "初始未开启保活")
        XCTAssertEqual(harness.driver.activateCount, 0, "未开启保活不应触碰音频会话")

        var enabled = model.settings
        enabled.keepAliveEnabled = true
        model.saveSettings(enabled)

        XCTAssertTrue(model.keepAliveRunning, "开启保活开关后应启动静音音频")
        XCTAssertTrue(harness.keeper.isRunning)
        XCTAssertEqual(harness.driver.startSuccessCount, 1)
        XCTAssertEqual(harness.store.stored.keepAliveEnabled, true)

        var disabled = model.settings
        disabled.keepAliveEnabled = false
        model.saveSettings(disabled)

        XCTAssertFalse(model.keepAliveRunning, "关闭保活开关后应停止静音音频")
        XCTAssertFalse(harness.keeper.isRunning)
        XCTAssertEqual(harness.driver.deactivateCount, 1)
        XCTAssertEqual(harness.store.stored.keepAliveEnabled, false)
    }

    // MARK: - 场景生命周期

    func testScenePhaseBackgroundStartsKeepAliveWhenEnabled() {
        let harness = AppTestHarness(settings: appTestSettings(keepAliveEnabled: true))
        let model = harness.model

        XCTAssertFalse(model.keepAliveRunning, "进入后台前尚未启动")
        model.onScenePhaseChange(.background)
        XCTAssertTrue(model.keepAliveRunning, "退到后台且开关开启时应启动保活")
        XCTAssertEqual(harness.driver.startSuccessCount, 1)

        // 已在运行时再次进入后台不应重复启动
        model.onScenePhaseChange(.background)
        XCTAssertEqual(harness.driver.activateCount, 1)

        // 回到前台不强制停止（由开关控制）
        model.onScenePhaseChange(.inactive)
        model.onScenePhaseChange(.active)
        XCTAssertTrue(model.keepAliveRunning, "回前台不应强制停止保活")

        harness.keeper.stop()
    }

    func testScenePhaseBackgroundDoesNotStartKeepAliveWhenDisabled() {
        let harness = AppTestHarness(settings: appTestSettings(keepAliveEnabled: false))
        let model = harness.model

        model.onScenePhaseChange(.background)

        XCTAssertFalse(model.keepAliveRunning, "开关关闭时退后台不应启动保活")
        XCTAssertEqual(harness.driver.activateCount, 0)
    }

    func testScenePhaseActiveRefreshesStatus() async {
        let harness = AppTestHarness()
        let model = harness.model
        harness.client.connectionStatusResult = .paired(device, expiresAt: nil)

        model.onScenePhaseChange(.active)

        let refreshed = await waitUntil { model.connectionStatusText == "已就绪" }
        XCTAssertTrue(refreshed, "回到前台应刷新连接状态")
        XCTAssertEqual(harness.client.connectionStatusCallCount, 1)
        XCTAssertFalse(model.isCheckingConnection)
    }

    func testManualKeepAliveControls() {
        let harness = AppTestHarness(settings: appTestSettings(keepAliveEnabled: false))
        let model = harness.model

        model.startKeepAlive()
        XCTAssertTrue(model.keepAliveRunning, "手动测试开启应启动保活")

        model.stopKeepAlive()
        XCTAssertFalse(model.keepAliveRunning, "手动停止应停止保活")
    }

    func testKeepAliveFailureIsExposedToUI() {
        let failingDriver = FakeAudioDriver(startError: FakeAudioDriver.SimulatedError(message: "模拟无音频设备"))
        let harness = AppTestHarness(settings: appTestSettings(keepAliveEnabled: true), driver: failingDriver)
        let model = harness.model

        model.startKeepAlive()

        XCTAssertFalse(model.keepAliveRunning, "驱动失败时保活不在运行")
        XCTAssertNotNil(model.keepAliveError, "保活失败原因应暴露给设置页")
        XCTAssertTrue(model.keepAliveError?.contains("模拟无音频设备") ?? false)
    }

    func testDismissStatusMessage() async {
        let harness = AppTestHarness()
        let model = harness.model
        harness.client.pairResult = .failure(AutomationError.pairingDenied("拒绝"))
        await model.pairDevice()
        XCTAssertNotNil(model.statusMessage)

        model.dismissStatusMessage()
        XCTAssertNil(model.statusMessage, "关闭横幅后应清空 statusMessage")
    }
}
