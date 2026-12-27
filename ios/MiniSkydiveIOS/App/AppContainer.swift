import Foundation

/// 线程安全的设置容器：在主线程（AppModel）与后台上下文（iCTRL 执行桥读取 baseURL）之间共享当前设置。
///
/// `ICTRLExecutorBridge` 的 `baseURLProvider` 是 `@Sendable`，可能在非主线程被调用；
/// 用 `NSLock` 包一层，保证读写不会产生数据竞争。
final class SettingsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: AppSettings

    init(_ settings: AppSettings) {
        self.stored = settings
    }

    var value: AppSettings {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}

/// 依赖装配（DI）：集中创建所有具体实现，并组装 `SkydiveBrain`。
///
/// Presentation 层只通过 Domain 协议与这里产出的大脑交互；替换执行器 / LLM / ASR / 存储
/// 只需在 `init` 默认参数或测试注入点换一行。
@MainActor
final class AppContainer {
    let settingsStore: SettingsRepository
    let ictrlClient: ICTRLClientProtocol
    let llm: LlmService
    let asr: ASRService
    /// 实时语音输入（持续监听，iOS 自带识别）；`ASRSettings.provider == .system` 时使用。
    let liveSpeech: LiveSpeechRecognizing
    let audioKeeper: SilentAudioKeeper
    /// 灵动岛 / 锁屏实时状态（Live Activity）控制器。
    let liveActivity: LiveActivityControlling
    /// 语音输入录音器（主界面麦克风按钮使用）。
    let voiceRecorder: VoiceRecording
    /// 任务历史本地持久化（侧边栏历史列表与任务详情页）。
    let historyStore: TaskHistoryStoring
    /// iCTRL 自动检测 / 拉起服务（探测 /whoami，必要时打开 ictrl://start 并轮询等待就绪）。
    let ictrlLauncher: ICTRLServiceLaunching
    let screenshotSource: ScreenshotSource
    let executor: AutomationExecutor
    let brain: SkydiveBrain

    /// 当前设置的线程安全共享盒；`AppModel.saveSettings` 会同步更新它。
    let settingsBox: SettingsBox

    init(settingsStore: SettingsRepository = KeychainSettingsStore(),
         ictrlClient: ICTRLClientProtocol = ICTRLClient(),
         llm: LlmService = OpenAICompatibleClient(),
         asr: ASRService = RoutingASRClient(),
         liveSpeech: LiveSpeechRecognizing? = nil,
         audioKeeper: SilentAudioKeeper? = nil,
         liveActivity: LiveActivityControlling? = nil,
         voiceRecorder: VoiceRecording? = nil,
         historyStore: TaskHistoryStoring? = nil,
         ictrlLauncher: ICTRLServiceLaunching? = nil,
         screenshotSource: ScreenshotSource? = nil,
         executor: AutomationExecutor? = nil,
         settingsProvider: (() -> LlmSettings)? = nil,
         instantCommandsEnabled: Bool = true) {
        let box = SettingsBox(settingsStore.load())
        self.settingsBox = box
        self.settingsStore = settingsStore
        self.ictrlClient = ictrlClient
        self.llm = llm
        self.asr = asr
        self.liveSpeech = liveSpeech ?? LiveSpeechRecognizer()
        self.audioKeeper = audioKeeper ?? SilentAudioKeeper()
        self.liveActivity = liveActivity ?? TaskLiveActivityController()
        self.voiceRecorder = voiceRecorder ?? VoiceRecorder()
        self.historyStore = historyStore ?? FileTaskHistoryStore()
        self.ictrlLauncher = ictrlLauncher ?? ICTRLServiceLauncher(
            probe: ICTRLClientProbeAdapter(client: ictrlClient),
            opener: SystemICTRLURLOpener()
        )

        // 默认由同一个 ICTRLExecutorBridge 同时充当截图源与执行器，
        // 其 baseURL 实时读取设置盒，设置页改地址后无需重建。
        let resolvedScreenshot: ScreenshotSource
        let resolvedExecutor: AutomationExecutor
        if screenshotSource == nil || executor == nil {
            let bridge = ICTRLExecutorBridge(
                client: ictrlClient,
                baseURLProvider: { box.value.ictrl.baseURL }
            )
            resolvedScreenshot = screenshotSource ?? bridge
            resolvedExecutor = executor ?? bridge
        } else {
            resolvedScreenshot = screenshotSource!
            resolvedExecutor = executor!
        }
        self.screenshotSource = resolvedScreenshot
        self.executor = resolvedExecutor

        let provider: () -> LlmSettings = settingsProvider ?? { box.value.llm }
        self.brain = SkydiveBrain(
            screenshotSource: resolvedScreenshot,
            executor: resolvedExecutor,
            llm: llm,
            settingsProvider: provider,
            instantCommandsEnabled: instantCommandsEnabled
        )
    }

    /// 生产环境默认装配。
    static func live() -> AppContainer {
        AppContainer()
    }
}
