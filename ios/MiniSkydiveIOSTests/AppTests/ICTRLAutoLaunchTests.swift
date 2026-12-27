import XCTest
@testable import MiniSkydiveIOS

// MARK: - 测试替身

/// 可随时切换返回值的探测假实现。
private final class StubICTRLProbe: ICTRLServiceProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var status: ICTRLConnectionStatus
    private var _probeCount = 0

    init(status: ICTRLConnectionStatus) {
        self.status = status
    }

    func set(_ status: ICTRLConnectionStatus) {
        lock.lock()
        self.status = status
        lock.unlock()
    }

    func probeICTRL(baseURL: String) async -> ICTRLConnectionStatus {
        lock.lock()
        _probeCount += 1
        let status = self.status
        lock.unlock()
        return status
    }

    var probeCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _probeCount
    }
}

/// 可推进的假时钟（配合假 sleeper，让超时测试无需真实等待）。
private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    private var slept: TimeInterval = 0

    init(start: Date = Date(timeIntervalSince1970: 1_000)) {
        self.current = start
    }

    var now: Date {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    var totalSlept: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return slept
    }

    func advance(_ interval: TimeInterval) {
        lock.lock()
        slept += interval
        current = current.addingTimeInterval(interval)
        lock.unlock()
    }
}

// MARK: - 测试

/// iCTRL 自动检测/拉起服务，以及语音球 ↔ iCTRL 启停联动（成功 / 超时 / 未安装 / 关闭失败 / 无输入框主页）。
@MainActor
final class ICTRLAutoLaunchTests: XCTestCase {

    private let pairedDevice = ICTRLDeviceInfo(deviceID: "dev-1234567890", protocolVersion: "1", serverVersion: "0.1")
    private var pairedStatus: ICTRLConnectionStatus {
        .paired(pairedDevice, expiresAt: nil)
    }

    private func linkedSettings(enabled: Bool = true,
                                autoStartTask: Bool = false,
                                autoLaunch: Bool = true,
                                keepAliveEnabled: Bool = true) -> AppSettings {
        var settings = appTestSettings(keepAliveEnabled: keepAliveEnabled, autoLaunchICTRLEnabled: autoLaunch)
        settings.asr = ASRSettings(
            provider: .system,
            enabled: enabled,
            language: "zh-CN",
            autoStartTask: autoStartTask
        )
        return settings
    }

    private func configurePaired(_ client: FakeICTRLClient) {
        client.connectionStatusResult = pairedStatus
        client.pairingStatusResult = ICTRLPairingStatus(
            isPaired: true,
            deviceID: pairedDevice.deviceID,
            clientName: "MiniSkydive"
        )
    }

    private func fastConfiguration(readyTimeout: TimeInterval = 0.5) -> ICTRLServiceLauncher.Configuration {
        ICTRLServiceLauncher.Configuration(pollInterval: 0.01, readyTimeout: readyTimeout)
    }

    // MARK: - 独立服务：ICTRLServiceLauncher

    func testLauncherReadyDirectlyWhenAlreadyRunning() async {
        let probe = StubICTRLProbe(status: pairedStatus)
        let opener = FakeURLOpener()
        let launcher = ICTRLServiceLauncher(probe: probe, opener: opener)
        var launchingChanges: [Bool] = []
        launcher.onLaunchingChanged = { launchingChanges.append($0) }

        let outcome = await launcher.ensureRunning(baseURL: "http://127.0.0.1:8200", autoLaunch: true)

        XCTAssertEqual(outcome, .ready(pairedStatus, launched: false))
        XCTAssertTrue(opener.canOpenURLs.isEmpty, "已运行时不检查 ictrl:// scheme")
        XCTAssertTrue(opener.openedURLs.isEmpty, "已运行时不打开 ictrl://start")
        XCTAssertTrue(launchingChanges.isEmpty)
        XCTAssertFalse(launcher.isLaunching)
        XCTAssertEqual(probe.probeCount, 1)
    }

    func testLauncherNotAttemptedWhenAutoLaunchDisabled() async {
        let initial = ICTRLConnectionStatus.runnerNotRunning("未启动")
        let probe = StubICTRLProbe(status: initial)
        let opener = FakeURLOpener()
        let launcher = ICTRLServiceLauncher(probe: probe, opener: opener)

        let outcome = await launcher.ensureRunning(baseURL: "http://127.0.0.1:8200", autoLaunch: false)

        XCTAssertEqual(outcome, .notAttempted(initial))
        XCTAssertTrue(opener.canOpenURLs.isEmpty)
        XCTAssertTrue(opener.openedURLs.isEmpty)
    }

    func testLauncherLaunchesICTRLAndPollsUntilReady() async {
        let initial = ICTRLConnectionStatus.runnerNotRunning("connection refused")
        let probe = StubICTRLProbe(status: initial)
        let opener = FakeURLOpener()
        opener.onOpen = { _ in
            // 模拟 iCTRL runner 被拉起后服务就绪（已配对）。
            probe.set(ICTRLConnectionStatus.paired(
                ICTRLDeviceInfo(deviceID: "dev-1234567890", protocolVersion: "1", serverVersion: "0.1"),
                expiresAt: nil
            ))
        }
        let launcher = ICTRLServiceLauncher(
            probe: probe,
            opener: opener,
            configuration: fastConfiguration()
        )
        var launchingChanges: [Bool] = []
        launcher.onLaunchingChanged = { launchingChanges.append($0) }

        let outcome = await launcher.ensureRunning(baseURL: "http://127.0.0.1:8200", autoLaunch: true)

        XCTAssertEqual(outcome, .ready(pairedStatus, launched: true))
        XCTAssertEqual(opener.canOpenURLs.map(\.absoluteString), ["ictrl://start?callback=miniskydive://ictrl"])
        XCTAssertEqual(opener.openedURLs.count, 1)
        let url = opener.openedURLs[0]
        XCTAssertEqual(url.scheme, "ictrl")
        XCTAssertEqual(url.host, "start")
        let callback = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "callback" })?.value
        XCTAssertEqual(callback, "miniskydive://ictrl")
        XCTAssertEqual(launchingChanges, [true, false], "拉起等待期间应通知 UI 显示正在启动，结束后复位")
        XCTAssertFalse(launcher.isLaunching)
        XCTAssertGreaterThanOrEqual(probe.probeCount, 2)
    }

    func testLauncherNotInstalledFailsWithoutOpeningURL() async {
        let initial = ICTRLConnectionStatus.runnerNotRunning("未启动")
        let probe = StubICTRLProbe(status: initial)
        let opener = FakeURLOpener()
        opener.canOpenResult = false
        let launcher = ICTRLServiceLauncher(probe: probe, opener: opener, configuration: fastConfiguration())
        var launchingChanges: [Bool] = []
        launcher.onLaunchingChanged = { launchingChanges.append($0) }

        let outcome = await launcher.ensureRunning(baseURL: "http://127.0.0.1:8200", autoLaunch: true)

        XCTAssertEqual(outcome, .failed(initial, .notInstalled))
        XCTAssertEqual(opener.canOpenURLs.count, 1)
        XCTAssertTrue(opener.openedURLs.isEmpty, "不可打开时不应调用 open")
        XCTAssertTrue(launchingChanges.isEmpty)
        XCTAssertFalse(launcher.isLaunching)
    }

    func testLauncherOpenRejectedFailsWithLaunchFailed() async {
        let initial = ICTRLConnectionStatus.runnerNotRunning("未启动")
        let probe = StubICTRLProbe(status: initial)
        let opener = FakeURLOpener()
        opener.openResult = false
        let launcher = ICTRLServiceLauncher(probe: probe, opener: opener, configuration: fastConfiguration())

        let outcome = await launcher.ensureRunning(baseURL: "http://127.0.0.1:8200", autoLaunch: true)

        guard case .failed(let status, .launchFailed(let detail)) = outcome else {
            return XCTFail("应返回 launchFailed，实际：\(outcome)")
        }
        XCTAssertEqual(status, initial)
        XCTAssertFalse(detail.isEmpty)
        XCTAssertEqual(opener.openedURLs.count, 1)
        XCTAssertFalse(launcher.isLaunching)
    }

    func testLauncherTimesOutWithFakeClockAndNotifiesLaunchingChanges() async {
        let initial = ICTRLConnectionStatus.runnerNotRunning("未就绪")
        let probe = StubICTRLProbe(status: initial)
        let opener = FakeURLOpener()
        let clock = FakeClock()
        let configuration = ICTRLServiceLauncher.Configuration(pollInterval: 0.5, readyTimeout: 1.0)
        let launcher = ICTRLServiceLauncher(
            probe: probe,
            opener: opener,
            configuration: configuration,
            sleeper: { interval in clock.advance(interval) },
            now: { clock.now }
        )
        var launchingChanges: [Bool] = []
        launcher.onLaunchingChanged = { launchingChanges.append($0) }

        let outcome = await launcher.ensureRunning(baseURL: "http://127.0.0.1:8200", autoLaunch: true)

        XCTAssertEqual(outcome, .failed(initial, .timedOut))
        XCTAssertEqual(clock.totalSlept, 1.0, accuracy: 0.0001, "总等待时间应等于超时时间")
        XCTAssertEqual(opener.openedURLs.count, 1)
        XCTAssertEqual(launchingChanges, [true, false])
        XCTAssertFalse(launcher.isLaunching)
    }

    func testLauncherCancellationStopsWaitAndClearsLaunching() async {
        let initial = ICTRLConnectionStatus.runnerNotRunning("未启动")
        let probe = StubICTRLProbe(status: initial)
        let opener = FakeURLOpener()
        let gate = AsyncGate()
        opener.openGate = gate
        let launcher = ICTRLServiceLauncher(
            probe: probe,
            opener: opener,
            configuration: ICTRLServiceLauncher.Configuration(pollInterval: 0.01, readyTimeout: 5)
        )
        var launchingChanges: [Bool] = []
        launcher.onLaunchingChanged = { launchingChanges.append($0) }

        let task = Task { @MainActor in
            await launcher.ensureRunning(baseURL: "http://127.0.0.1:8200", autoLaunch: true)
        }
        let opened = await waitUntil { opener.openedURLs.count == 1 }
        XCTAssertTrue(opened)
        task.cancel()
        gate.open()
        let outcome = await task.value

        XCTAssertEqual(outcome, .notAttempted(initial))
        XCTAssertTrue(launchingChanges.isEmpty, "尚未进入等待阶段即被取消，不应通知启动中")
        XCTAssertFalse(launcher.isLaunching)
    }

    // MARK: - single-flight：并发调用共享同一次拉起与结果

    func testConcurrentEnsureRunningSharesSingleLaunchAndResult() async {
        let initial = ICTRLConnectionStatus.runnerNotRunning("未启动")
        let probe = StubICTRLProbe(status: initial)
        let opener = FakeURLOpener()
        let gate = AsyncGate()
        opener.openGate = gate
        opener.onOpen = { _ in probe.set(ICTRLConnectionStatus.paired(
            ICTRLDeviceInfo(deviceID: "dev-1234567890", protocolVersion: "1", serverVersion: "0.1"),
            expiresAt: nil
        )) }
        let launcher = ICTRLServiceLauncher(
            probe: probe,
            opener: opener,
            configuration: fastConfiguration()
        )

        let first = Task { @MainActor in
            await launcher.ensureRunning(baseURL: "http://127.0.0.1:8200", autoLaunch: true)
        }
        let second = Task { @MainActor in
            await launcher.ensureRunning(baseURL: "http://127.0.0.1:8200", autoLaunch: true)
        }
        let opening = await waitUntil { opener.openedURLs.count == 1 }
        XCTAssertTrue(opening)
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(opener.openedURLs.count, 1, "并发调用只应打开一次 ictrl://start")
        gate.open()
        let o1 = await first.value
        let o2 = await second.value

        let expected = ICTRLLaunchOutcome.ready(
            .paired(ICTRLDeviceInfo(deviceID: "dev-1234567890", protocolVersion: "1", serverVersion: "0.1"), expiresAt: nil),
            launched: true
        )
        XCTAssertEqual(o1, expected)
        XCTAssertEqual(o2, expected, "并发调用应共享同一次拉起结果")
        XCTAssertEqual(opener.openedURLs.count, 1)
    }

    func testCancellingOneCallerDoesNotCancelSharedLaunchForOtherCaller() async {
        let initial = ICTRLConnectionStatus.runnerNotRunning("未启动")
        let probe = StubICTRLProbe(status: initial)
        let opener = FakeURLOpener()
        let gate = AsyncGate()
        opener.openGate = gate
        opener.onOpen = { _ in probe.set(ICTRLConnectionStatus.paired(
            ICTRLDeviceInfo(deviceID: "dev-1234567890", protocolVersion: "1", serverVersion: "0.1"),
            expiresAt: nil
        )) }
        let launcher = ICTRLServiceLauncher(
            probe: probe,
            opener: opener,
            configuration: fastConfiguration()
        )

        let first = Task { @MainActor in
            await launcher.ensureRunning(baseURL: "http://127.0.0.1:8200", autoLaunch: true)
        }
        let second = Task { @MainActor in
            await launcher.ensureRunning(baseURL: "http://127.0.0.1:8200", autoLaunch: true)
        }
        let opening = await waitUntil { opener.openedURLs.count == 1 }
        XCTAssertTrue(opening)
        try? await Task.sleep(nanoseconds: 60_000_000)

        first.cancel()
        let firstOutcome = await first.value
        XCTAssertEqual(firstOutcome, .notAttempted(initial), "被取消的调用方立即返回未尝试")
        XCTAssertEqual(opener.openedURLs.count, 1)

        gate.open()
        let secondOutcome = await second.value
        guard case .ready(_, let launched) = secondOutcome else {
            return XCTFail("其它调用方应正常拿到共享拉起结果，实际：\(secondOutcome)")
        }
        XCTAssertTrue(launched)
        XCTAssertEqual(opener.openedURLs.count, 1, "单个调用方取消不应重新拉起")
    }

    func testCancellingAllCallersCancelsSharedLaunchAndAllowsFreshRetry() async {
        let initial = ICTRLConnectionStatus.runnerNotRunning("未启动")
        let probe = StubICTRLProbe(status: initial)
        let opener = FakeURLOpener()
        let gate = AsyncGate()
        opener.openGate = gate
        let launcher = ICTRLServiceLauncher(
            probe: probe,
            opener: opener,
            configuration: fastConfiguration()
        )
        var launchingChanges: [Bool] = []
        launcher.onLaunchingChanged = { launchingChanges.append($0) }

        let first = Task { @MainActor in
            await launcher.ensureRunning(baseURL: "http://127.0.0.1:8200", autoLaunch: true)
        }
        let second = Task { @MainActor in
            await launcher.ensureRunning(baseURL: "http://127.0.0.1:8200", autoLaunch: true)
        }
        let opening = await waitUntil { opener.openedURLs.count == 1 }
        XCTAssertTrue(opening)
        try? await Task.sleep(nanoseconds: 60_000_000)

        first.cancel()
        second.cancel()
        let o1 = await first.value
        let o2 = await second.value
        XCTAssertEqual(o1, .notAttempted(initial))
        XCTAssertEqual(o2, .notAttempted(initial))
        XCTAssertTrue(launchingChanges.isEmpty, "所有调用方取消后共享拉起不应再进入等待状态")
        XCTAssertFalse(launcher.isLaunching)

        gate.open()
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(launchingChanges.isEmpty)

        // 旧会话已废弃：新调用应重新尝试一次拉起
        opener.openGate = nil
        opener.onOpen = { _ in probe.set(ICTRLConnectionStatus.paired(
            ICTRLDeviceInfo(deviceID: "dev-1234567890", protocolVersion: "1", serverVersion: "0.1"),
            expiresAt: nil
        )) }
        let retry = await launcher.ensureRunning(baseURL: "http://127.0.0.1:8200", autoLaunch: true)
        guard case .ready(_, let launched) = retry else {
            return XCTFail("取消后重新调用应可成功，实际：\(retry)")
        }
        XCTAssertTrue(launched)
        XCTAssertEqual(opener.openedURLs.count, 2, "取消旧会话后应重新拉起一次")
    }

    // MARK: - 设置默认值

    func testAutoLaunchSettingDefaultsOnAndLegacyJSONDecodesAsOn() throws {
        XCTAssertTrue(AppSettings.default.autoLaunchICTRLEnabled, "默认随语音球自动启停 iCTRL")
        let legacy = Data(#"{"keepAliveEnabled":false}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacy)
        XCTAssertTrue(decoded.autoLaunchICTRLEnabled, "旧版本设置 JSON 解码时自动启停默认开启")
        XCTAssertFalse(decoded.keepAliveEnabled)
    }

    func testEditorTogglesAutoLaunchICTRLAndPersists() {
        let harness = AppTestHarness(settings: appTestSettings(autoLaunchICTRLEnabled: false))
        let model = harness.model
        let editor = SettingsEditor(model: model)

        XCTAssertFalse(editor.draft.autoLaunchICTRLEnabled)
        editor.setAutoLaunchICTRLEnabled(true)
        XCTAssertTrue(editor.draft.autoLaunchICTRLEnabled)
        XCTAssertTrue(model.settings.autoLaunchICTRLEnabled)
        XCTAssertTrue(harness.store.stored.autoLaunchICTRLEnabled)

        editor.setAutoLaunchICTRLEnabled(false)
        XCTAssertFalse(editor.draft.autoLaunchICTRLEnabled)
        XCTAssertFalse(model.settings.autoLaunchICTRLEnabled)
        XCTAssertFalse(harness.store.stored.autoLaunchICTRLEnabled)
    }

    // MARK: - App 启动 / 回前台不自动拉起

    func testAppRefreshAndForegroundOnlyProbeWithoutLaunching() async {
        let harness = AppTestHarness(settings: linkedSettings(autoLaunch: true))
        harness.client.connectionStatusResult = .runnerNotRunning("尚未启动")
        let model = harness.model

        // 启动时 RootView 调用 refreshStatus：只探测 /whoami，不拉起 iCTRL
        await model.refreshStatus()
        XCTAssertEqual(model.ictrlStatus, .runnerNotRunning("尚未启动"))
        XCTAssertTrue(model.hasCheckedConnection)
        XCTAssertTrue(harness.urlOpener.openedURLs.isEmpty, "App 打开时不自动拉起 iCTRL")
        XCTAssertTrue(harness.urlOpener.canOpenURLs.isEmpty)
        XCTAssertNil(model.ictrlLaunchGuidance)

        // 回前台同样只探测，不弹 URL
        let before = harness.client.connectionStatusCallCount
        model.onScenePhaseChange(.active)
        let refreshed = await waitUntil { harness.client.connectionStatusCallCount > before }
        XCTAssertTrue(refreshed)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(harness.urlOpener.openedURLs.isEmpty, "回前台不自动拉起 iCTRL")
    }

    // MARK: - 语音球开启：先检测/拉起 iCTRL

    func testVoiceEnableWhenICTRLRunningShowsStartingThenListensWithoutLaunch() async {
        let harness = AppTestHarness(settings: linkedSettings(autoLaunch: true))
        configurePaired(harness.client)
        let gate = AsyncGate()
        harness.client.connectionStatusGate = gate
        let model = harness.model

        model.toggleVoiceOrb()
        XCTAssertTrue(model.isStartingVoice, "点击语音球后先进入检测/拉起阶段")
        XCTAssertTrue(model.isVoiceEnabled)
        XCTAssertEqual(model.voiceOrbPresentation.phase, .starting)
        XCTAssertEqual(model.voiceOrbPresentation.title, "正在启动 iCTRL…")
        XCTAssertEqual(model.ictrlServiceActivityText, "正在启动 iCTRL…")
        XCTAssertEqual(model.connectionStatusText, "启动中")
        XCTAssertEqual(harness.liveSpeech.startCallCount, 0, "iCTRL 探测完成前不启动麦克风监听")

        gate.open()
        let listening = await waitUntil { model.isLiveListening && model.isRecordingVoice }
        XCTAssertTrue(listening, "实际：\(model.statusMessage ?? "nil")")
        XCTAssertFalse(model.isStartingVoice)
        XCTAssertTrue(model.isVoiceEnabled)
        XCTAssertEqual(model.voiceOrbPresentation.phase, .listening)
        XCTAssertNil(model.ictrlServiceActivityText)
        XCTAssertEqual(model.ictrlStatus, pairedStatus)
        XCTAssertTrue(harness.urlOpener.openedURLs.isEmpty, "iCTRL 已运行时直接通过，不打开 ictrl://start")
        harness.keeper.stop()
    }

    func testVoiceEnableLaunchesICTRLThenStartsListening() async {
        let harness = AppTestHarness(settings: linkedSettings(autoLaunch: true))
        let client = harness.client
        client.connectionStatusResult = .runnerNotRunning("connection refused")
        client.pairingStatusResult = ICTRLPairingStatus(isPaired: true, deviceID: pairedDevice.deviceID, clientName: "MiniSkydive")
        let opener = harness.urlOpener
        opener.onOpen = { _ in
            client.connectionStatusResult = .paired(
                ICTRLDeviceInfo(deviceID: "dev-1234567890", protocolVersion: "1", serverVersion: "0.1"),
                expiresAt: nil
            )
        }
        let model = harness.model

        model.toggleVoiceOrb()
        let listening = await waitUntil { model.isLiveListening && model.isRecordingVoice }
        XCTAssertTrue(listening, "拉起就绪后应自动开始聆听，实际：\(model.statusMessage ?? "nil")")
        XCTAssertEqual(opener.openedURLs.count, 1, "未运行时应在开启语音前打开 ictrl://start")
        XCTAssertEqual(opener.openedURLs.first?.absoluteString, "ictrl://start?callback=miniskydive://ictrl")
        XCTAssertTrue(model.isVoiceEnabled)
        XCTAssertFalse(model.isStartingVoice)
        XCTAssertFalse(model.isLaunchingICTRL)
        XCTAssertNil(model.ictrlLaunchGuidance)
        XCTAssertNil(model.statusMessage)
        XCTAssertEqual(model.ictrlStatus, pairedStatus)
        XCTAssertEqual(model.voiceOrbPresentation.phase, .listening)
        XCTAssertEqual(harness.liveSpeech.startCallCount, 1)
        harness.keeper.stop()
    }

    func testVoiceEnableShowsLaunchingTitleWhileWaitingForReady() async {
        let harness = AppTestHarness(
            settings: linkedSettings(autoLaunch: true),
            launcherConfiguration: fastConfiguration(readyTimeout: 1.0)
        )
        let client = harness.client
        client.connectionStatusResult = .runnerNotRunning("connection refused")
        let model = harness.model

        model.toggleVoiceOrb()
        let launching = await waitUntil { model.isLaunchingICTRL }
        XCTAssertTrue(launching, "应进入轮询等待就绪阶段")
        XCTAssertTrue(model.isStartingVoice)
        XCTAssertEqual(model.voiceOrbPresentation.phase, .starting)
        XCTAssertEqual(model.voiceOrbPresentation.title, "正在启动 iCTRL…")
        XCTAssertEqual(model.ictrlServiceActivityText, "正在启动 iCTRL…")
        XCTAssertEqual(model.connectionStatusText, "启动中")
        XCTAssertEqual(model.pairingStatusText, "正在启动 iCTRL…")
        XCTAssertEqual(harness.liveSpeech.startCallCount, 0, "等待就绪期间不启动监听")
        XCTAssertEqual(harness.urlOpener.openedURLs.count, 1)

        // 服务就绪：下一次轮询通过，自动开始聆听并清除启动中状态
        client.connectionStatusResult = pairedStatus
        client.pairingStatusResult = ICTRLPairingStatus(isPaired: true, deviceID: pairedDevice.deviceID, clientName: "MiniSkydive")
        let listening = await waitUntil { model.isLiveListening && model.isRecordingVoice }
        XCTAssertTrue(listening, "实际：\(model.statusMessage ?? "nil")")
        XCTAssertFalse(model.isLaunchingICTRL)
        XCTAssertFalse(model.isStartingVoice)
        XCTAssertNil(model.ictrlServiceActivityText)
        XCTAssertEqual(model.voiceOrbPresentation.phase, .listening)
        harness.keeper.stop()
    }

    func testVoiceEnableFailsWithGuidanceWhenICTRLNotInstalled() async {
        let harness = AppTestHarness(settings: linkedSettings(autoLaunch: true))
        harness.client.connectionStatusResult = .runnerNotRunning("connection refused")
        harness.urlOpener.canOpenResult = false
        let model = harness.model

        model.toggleVoiceOrb()
        let failed = await waitUntil {
            model.statusMessage != nil && !model.isStartingVoice && !model.isLaunchingICTRL
        }
        XCTAssertTrue(failed, "未安装 iCTRL 不能静默失败")

        XCTAssertFalse(model.isVoiceEnabled, "拉起失败时语音保持关闭")
        XCTAssertFalse(model.isLiveListening)
        XCTAssertEqual(harness.liveSpeech.startCallCount, 0, "iCTRL 未成功拉起时不启动监听")
        XCTAssertTrue(harness.urlOpener.openedURLs.isEmpty)
        XCTAssertEqual(model.statusMessageStyle, .error)
        let guidance = model.ictrlLaunchGuidance ?? ""
        XCTAssertTrue(guidance.contains("iCTRL"), "实际：\(guidance)")
        XCTAssertTrue(guidance.contains("安装"), "应提示安装 iCTRL，实际：\(guidance)")
        XCTAssertTrue(guidance.contains("开发者镜像"), "应提示挂载开发者镜像，实际：\(guidance)")
        XCTAssertEqual(model.statusMessage, guidance, "错误横幅与引导一致可见")
        XCTAssertEqual(model.connectionStatusDetail, guidance)
        let orb = model.voiceOrbPresentation
        XCTAssertEqual(orb.phase, .failed)
        XCTAssertEqual(orb.title, "出错了")
        XCTAssertTrue(orb.detail.contains("安装"), "实际：\(orb.detail)")
        XCTAssertNil(model.ictrlServiceActivityText)
    }

    func testVoiceEnableTimesOutWithDDIGuidance() async {
        let harness = AppTestHarness(
            settings: linkedSettings(autoLaunch: true),
            launcherConfiguration: fastConfiguration(readyTimeout: 0.12)
        )
        harness.client.connectionStatusResult = .runnerNotRunning("connection refused")
        let opener = harness.urlOpener
        opener.openResult = true
        let model = harness.model

        model.toggleVoiceOrb()
        let failed = await waitUntil(timeout: 3) {
            model.statusMessage != nil && !model.isStartingVoice && !model.isLaunchingICTRL
        }
        XCTAssertTrue(failed, "拉起超时必须给出可见提示")

        XCTAssertEqual(opener.openedURLs.count, 1, "应已尝试打开 ictrl://start")
        XCTAssertFalse(model.isVoiceEnabled)
        XCTAssertFalse(model.isLiveListening)
        XCTAssertEqual(harness.liveSpeech.startCallCount, 0)
        XCTAssertEqual(model.statusMessageStyle, .error)
        let guidance = model.ictrlLaunchGuidance ?? ""
        XCTAssertTrue(guidance.contains("超时"), "实际：\(guidance)")
        XCTAssertTrue(guidance.contains("开发者镜像"), "应提示挂载开发者镜像（DDI），实际：\(guidance)")
        XCTAssertEqual(model.statusMessage, guidance)
        let orb = model.voiceOrbPresentation
        XCTAssertEqual(orb.phase, .failed)
        XCTAssertTrue(orb.detail.contains("超时"), "实际：\(orb.detail)")
        if case .runnerNotRunning = model.ictrlStatus {} else {
            XCTFail("超时后状态应为未运行，实际：\(model.ictrlStatus)")
        }
    }

    func testTapVoiceOffWhileICTRLStartingCancelsLaunchAndDoesNotListen() async {
        let harness = AppTestHarness(
            settings: linkedSettings(autoLaunch: true),
            launcherConfiguration: fastConfiguration(readyTimeout: 1.0)
        )
        harness.client.connectionStatusResult = .runnerNotRunning("connection refused")
        let gate = AsyncGate()
        harness.urlOpener.openGate = gate
        let model = harness.model

        model.toggleVoiceOrb()
        let opening = await waitUntil { harness.urlOpener.openedURLs.count == 1 }
        XCTAssertTrue(opening)
        XCTAssertTrue(model.isStartingVoice)
        XCTAssertEqual(model.voiceOrbPresentation.title, "正在启动 iCTRL…")

        // 拉起过程中再次点语音球：立即取消，不启动监听，也不报错
        model.toggleVoiceOrb()
        XCTAssertFalse(model.isStartingVoice)
        XCTAssertFalse(model.isVoiceEnabled)
        XCTAssertNil(model.statusMessage)
        XCTAssertEqual(model.voiceOrbPresentation.phase, .standby)

        gate.open()
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(harness.liveSpeech.startCallCount, 0, "取消后不再启动聆听")
        XCTAssertFalse(model.isLiveListening)
        XCTAssertFalse(model.isStartingVoice)
    }

    // MARK: - 语音球关闭：停止 iCTRL 服务

    func testVoiceOffStopsICTRLWhenPaired() async {
        let harness = AppTestHarness(settings: linkedSettings(autoLaunch: true))
        configurePaired(harness.client)
        let model = harness.model

        model.toggleVoiceOrb()
        let listening = await waitUntil { model.isLiveListening && model.isRecordingVoice }
        XCTAssertTrue(listening)

        model.toggleVoiceOrb()
        XCTAssertFalse(model.isVoiceEnabled)
        XCTAssertFalse(model.isLiveListening)
        await model.ictrlStopTask?.value

        XCTAssertEqual(harness.client.callCount, 1, "关闭语音应调用一次 iCTRL RPC")
        XCTAssertEqual(harness.client.lastCallMethod, "config")
        XCTAssertEqual(harness.client.lastCallParams?["stop_server"] as? Bool, true)
        XCTAssertTrue(harness.client.requestedStopServer)
        if case .runnerNotRunning = model.ictrlStatus {} else {
            XCTFail("停止 iCTRL 后状态应为未运行，实际：\(model.ictrlStatus)")
        }
        XCTAssertNil(model.ictrlLaunchGuidance)
        XCTAssertNil(model.statusMessage)
        let orb = model.voiceOrbPresentation
        XCTAssertEqual(orb.phase, .standby)
        XCTAssertFalse(orb.isAnimating)
        XCTAssertEqual(harness.liveSpeech.cancelCallCount, 1)
    }

    func testVoiceOffIgnoresStopWhenUnpaired() async {
        let harness = AppTestHarness(settings: linkedSettings(autoLaunch: true))
        harness.client.connectionStatusResult = .notPaired(pairedDevice)
        harness.client.pairingStatusResult = ICTRLPairingStatus(isPaired: false, deviceID: pairedDevice.deviceID)
        let model = harness.model

        model.toggleVoiceOrb()
        let listening = await waitUntil { model.isLiveListening && model.isRecordingVoice }
        XCTAssertTrue(listening)
        XCTAssertEqual(harness.urlOpener.openedURLs.count, 0, "未配对但服务可达时无需拉起")

        model.toggleVoiceOrb()
        XCTAssertFalse(model.isVoiceEnabled)
        XCTAssertNil(model.ictrlStopTask, "未配对时无法 RPC 停止服务，忽略即可")
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(harness.client.callCount, 0)
        XCTAssertNil(model.statusMessage, "未配对关闭语音不报错、不阻塞")
        XCTAssertEqual(model.voiceOrbPresentation.phase, .standby)
    }

    func testVoiceOffShowsNonBlockingHintWhenStopICTRLFails() async {
        let harness = AppTestHarness(settings: linkedSettings(autoLaunch: true))
        configurePaired(harness.client)
        harness.client.callError = NSError(domain: "ictrl.test", code: 1, userInfo: [NSLocalizedDescriptionKey: "连接超时"])
        let model = harness.model

        model.toggleVoiceOrb()
        let listening = await waitUntil { model.isLiveListening && model.isRecordingVoice }
        XCTAssertTrue(listening)

        model.toggleVoiceOrb()
        XCTAssertFalse(model.isVoiceEnabled, "停止 iCTRL 失败不阻塞语音关闭")
        XCTAssertFalse(model.isLiveListening)
        await model.ictrlStopTask?.value

        XCTAssertEqual(harness.client.callCount, 1)
        XCTAssertEqual(model.statusMessageStyle, .warning, "关闭已成功，只提示非阻塞警告")
        let message = model.statusMessage ?? ""
        XCTAssertTrue(message.contains("停止 iCTRL 服务失败"), "实际：\(message)")
        XCTAssertTrue(message.contains("连接超时"), "实际：\(message)")
        let orb = model.voiceOrbPresentation
        XCTAssertEqual(orb.phase, .standby, "警告不切换为失败语音球")
        XCTAssertFalse(orb.isAnimating)
    }

    func testVoiceOffDuringRunningTaskStopsTaskFirstThenStopsICTRL() async {
        let previousHold = AppModel.liveActivityTerminalHold
        AppModel.liveActivityTerminalHold = 0.2
        defer { AppModel.liveActivityTerminalHold = previousHold }

        let llm = FakeLlm(blockingFast: true)
        let harness = AppTestHarness(
            settings: linkedSettings(autoStartTask: true, autoLaunch: true),
            llm: llm
        )
        configurePaired(harness.client)
        let live = harness.liveSpeech
        let activity = harness.liveActivity
        let model = harness.model

        model.toggleVoiceOrb()
        let listening = await waitUntil { model.isLiveListening && model.isRecordingVoice }
        XCTAssertTrue(listening)
        live.emit(.final("打开设置"))
        let running = await waitUntil(timeout: 4) { llm.fastCallCount == 1 && model.isRunning }
        XCTAssertTrue(running)

        model.onScenePhaseChange(.inactive)
        XCTAssertTrue(activity.isActive, "任务运行中退后台展示灵动岛")

        // 关闭语音：先停止任务，任务停止后再关闭 iCTRL 服务
        model.toggleVoiceOrb()
        XCTAssertFalse(model.isVoiceEnabled)
        XCTAssertEqual(harness.client.callCount, 0, "任务尚未停止时不发送停止 iCTRL 的 RPC")
        XCTAssertNil(model.ictrlStopTask)

        let stopped = await waitUntil(timeout: 4) {
            model.phase == .stopped && !model.isRunning && harness.client.callCount == 1
        }
        XCTAssertTrue(stopped, "关闭语音应先停止任务，再调用 RPC 停止 iCTRL")
        await model.ictrlStopTask?.value
        XCTAssertTrue(harness.client.requestedStopServer)
        if case .runnerNotRunning = model.ictrlStatus {} else {
            XCTFail("实际：\(model.ictrlStatus)")
        }
        XCTAssertEqual(model.taskHistory.first?.outcome, .stopped)

        let ended = await waitUntil(timeout: 2) { !activity.isActive }
        XCTAssertTrue(ended, "语音停止后后台灵动岛不残留")
        XCTAssertEqual(activity.endCallCount, 1)
        XCTAssertFalse(model.isLiveListening, "语音关闭后不恢复聆听")
    }

    func testTaskCompletionKeepsICTRLRunningWhileResumingListening() async {
        let previousHold = AppModel.liveActivityTerminalHold
        AppModel.liveActivityTerminalHold = 0.15
        defer { AppModel.liveActivityTerminalHold = previousHold }

        let llm = FakeLlm(fastResponses: ["done \"好了\"\n"])
        let harness = AppTestHarness(
            settings: linkedSettings(autoStartTask: true, autoLaunch: true),
            llm: llm
        )
        configurePaired(harness.client)
        let live = harness.liveSpeech
        let model = harness.model

        model.toggleVoiceOrb()
        let listening = await waitUntil { model.isLiveListening && model.isRecordingVoice }
        XCTAssertTrue(listening)
        live.emit(.final("打开设置"))
        let completed = await waitUntil(timeout: 4) { model.phase == .completed(summary: "好了") && !model.isRunning }
        XCTAssertTrue(completed)

        let resumed = await waitUntil(timeout: 2) {
            model.isLiveListening && model.isRecordingVoice && model.voiceOrbPresentation.phase == .listening
        }
        XCTAssertTrue(resumed, "任务完成应回到聆听")
        XCTAssertEqual(harness.client.callCount, 0, "任务结束回到聆听时不应停止 iCTRL")
        XCTAssertEqual(model.ictrlStatus, pairedStatus)
        XCTAssertTrue(model.isVoiceEnabled)
        XCTAssertEqual(harness.urlOpener.openedURLs.count, 0)
        harness.keeper.stop()
    }

    func testAutoLaunchDisabledSkipsVoiceLinkedStartAndStop() async {
        let harness = AppTestHarness(settings: linkedSettings(autoLaunch: false))
        configurePaired(harness.client)
        let model = harness.model
        let initialStatus = model.ictrlStatus

        model.toggleVoiceOrb()
        let listening = await waitUntil { model.isLiveListening && model.isRecordingVoice }
        XCTAssertTrue(listening)
        XCTAssertTrue(harness.urlOpener.openedURLs.isEmpty, "关闭自动启停后开启语音不拉起 iCTRL")
        XCTAssertEqual(model.ictrlStatus, initialStatus, "关闭自动启停后不做自动探测")

        model.toggleVoiceOrb()
        XCTAssertFalse(model.isVoiceEnabled)
        XCTAssertNil(model.ictrlStopTask, "关闭自动启停后不发送停止 iCTRL 请求")
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(harness.client.callCount, 0)
        XCTAssertEqual(model.ictrlStatus, initialStatus)
        XCTAssertEqual(model.voiceOrbPresentation.phase, .standby)
    }

    // MARK: - 侧边栏手动启动 / 停止 / 重新连接

    func testManualStartReconnectLaunchesICTRLAndShowsStartingState() async {
        let harness = AppTestHarness(
            settings: linkedSettings(autoLaunch: false),
            launcherConfiguration: fastConfiguration(readyTimeout: 0.5)
        )
        let client = harness.client
        client.connectionStatusResult = .runnerNotRunning("connection refused")
        client.pairingStatusResult = ICTRLPairingStatus(isPaired: true, deviceID: pairedDevice.deviceID, clientName: "MiniSkydive")
        let gate = AsyncGate()
        harness.urlOpener.openGate = gate
        harness.urlOpener.onOpen = { _ in
            client.connectionStatusResult = .paired(
                ICTRLDeviceInfo(deviceID: "dev-1234567890", protocolVersion: "1", serverVersion: "0.1"),
                expiresAt: nil
            )
        }
        let model = harness.model

        let task = Task { await model.startOrReconnectICTRL() }
        let opening = await waitUntil { harness.urlOpener.openedURLs.count == 1 }
        XCTAssertTrue(opening)
        XCTAssertTrue(model.isStartingICTRLManually)
        XCTAssertTrue(model.isStartingICTRL)
        XCTAssertEqual(model.connectionStatusText, "启动中")
        XCTAssertEqual(model.pairingStatusText, "正在启动 iCTRL…")
        XCTAssertTrue(model.connectionStatusDetail.contains("正在启动 iCTRL"))
        XCTAssertEqual(model.ictrlServiceActivityText, "正在启动 iCTRL…")

        gate.open()
        await task.value
        XCTAssertFalse(model.isStartingICTRL)
        XCTAssertEqual(harness.urlOpener.openedURLs.count, 1)
        XCTAssertEqual(model.ictrlStatus, pairedStatus)
        XCTAssertNil(model.ictrlLaunchGuidance)
        XCTAssertNil(model.statusMessage)
    }

    func testManualStartAndStopICTRLSuccess() async {
        let harness = AppTestHarness(settings: linkedSettings(autoLaunch: false))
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

        await model.startOrReconnectICTRL()
        XCTAssertEqual(harness.urlOpener.openedURLs.count, 1)
        XCTAssertEqual(model.ictrlStatus, pairedStatus)
        XCTAssertNil(model.ictrlLaunchGuidance)
        XCTAssertNil(model.statusMessage)
        XCTAssertFalse(model.isStartingICTRL)

        await model.stopICTRLManually()
        XCTAssertTrue(harness.client.requestedStopServer)
        XCTAssertEqual(harness.client.callCount, 1)
        if case .runnerNotRunning = model.ictrlStatus {} else {
            XCTFail("实际：\(model.ictrlStatus)")
        }
        XCTAssertEqual(model.pairingMessage, "已停止 iCTRL 服务")
        XCTAssertFalse(model.isStoppingICTRL)
    }

    func testManualStartFailureShowsGuidance() async {
        let harness = AppTestHarness(settings: linkedSettings(autoLaunch: false))
        harness.client.connectionStatusResult = .runnerNotRunning("connection refused")
        harness.urlOpener.canOpenResult = false
        let model = harness.model

        await model.startOrReconnectICTRL()

        XCTAssertFalse(model.isStartingICTRL)
        XCTAssertTrue(harness.urlOpener.openedURLs.isEmpty)
        XCTAssertEqual(model.statusMessageStyle, .error)
        let guidance = model.ictrlLaunchGuidance ?? ""
        XCTAssertTrue(guidance.contains("安装"), "实际：\(guidance)")
        XCTAssertEqual(model.connectionStatusDetail, guidance)
        if case .runnerNotRunning = model.ictrlStatus {} else {
            XCTFail("实际：\(model.ictrlStatus)")
        }
    }

    func testManualStopWithoutPairingShowsHintWithoutRPC() async {
        let harness = AppTestHarness(settings: linkedSettings(autoLaunch: false))
        harness.client.connectionStatusResult = .notPaired(pairedDevice)
        let model = harness.model
        await model.refreshStatus()

        await model.stopICTRLManually()

        XCTAssertEqual(harness.client.callCount, 0, "未配对不应发送 RPC")
        XCTAssertEqual(model.statusMessageStyle, .warning)
        XCTAssertTrue(model.statusMessage?.contains("未配对") ?? false, "实际：\(model.statusMessage ?? "nil")")
        XCTAssertFalse(model.isStoppingICTRL)
    }

    // MARK: - 无输入框主页（仅语音交互）

    func testHomeAndSidebarHaveNoTextTaskInputEntry() throws {
        let iosDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // AppTests
            .deletingLastPathComponent() // MiniSkydiveIOSTests
            .deletingLastPathComponent() // ios
        let screensDir = iosDir.appendingPathComponent("MiniSkydiveIOS/Presentation/Screens")

        let home = try String(contentsOf: screensDir.appendingPathComponent("HomeScreen.swift"), encoding: .utf8)
        XCTAssertFalse(home.contains("TextField"), "主页不应有文字输入框")
        XCTAssertFalse(home.contains("SecureField"))
        XCTAssertFalse(home.contains("submitTask"), "主页不应有发送任务入口")
        XCTAssertFalse(home.contains("发送任务"))
        XCTAssertFalse(home.contains("任务输入框"))
        XCTAssertFalse(home.contains("model.taskInput"), "主页不展示或编辑 taskInput")
        XCTAssertFalse(home.contains("model.startTask"), "主页不提供文字开始任务入口")
        XCTAssertTrue(home.contains("VoiceOrbView"), "主页核心是语音球")
        XCTAssertTrue(home.contains("toggleVoiceOrb"), "语音球点击切换语音开关")
        XCTAssertTrue(home.contains("打开侧边栏"))

        for name in ["SidebarView.swift", "RecordsPanel.swift", "SettingsPanel.swift"] {
            let source = try String(contentsOf: screensDir.appendingPathComponent(name), encoding: .utf8)
            XCTAssertFalse(source.contains("model.startTask"), "\(name) 不应提供文字发送任务入口")
            XCTAssertFalse(source.contains("model.taskInput"), "\(name) 不应提供文字任务输入入口")
        }
    }
}
