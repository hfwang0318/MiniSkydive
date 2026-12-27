import Foundation
import Observation
import SwiftUI

/// 全局视图模型：持有界面状态，串联 iCTRL 客户端、SkydiveBrain、设置存储与静音音频保活。
///
/// 所有界面可见状态（连接状态、任务阶段、步骤日志、字幕、截图、错误横幅、保活状态）都在这里，
/// 视图只读这里的数据并把用户动作转发回来。错误一律可见：不会静默吞掉任何失败。
@MainActor
@Observable
final class AppModel {

    // MARK: - 常量

    /// 步骤流最多保留的条数，防止长任务内存膨胀。
    static let maxStepCount = 200
    /// 配对时展示给 iCTRL 的客户端名。
    static let defaultClientName = "MiniSkydive"

    private static let expiryFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    // MARK: - 依赖（不参与界面观察）

    @ObservationIgnored let container: AppContainer
    @ObservationIgnored private let settingsStore: SettingsRepository
    @ObservationIgnored private let ictrlClient: ICTRLClientProtocol
    @ObservationIgnored private let brain: SkydiveBrain
    @ObservationIgnored private let audioKeeper: SilentAudioKeeper
    @ObservationIgnored private let asrService: ASRService
    @ObservationIgnored private let liveSpeech: LiveSpeechRecognizing
    @ObservationIgnored private let voiceRecorder: VoiceRecording
    @ObservationIgnored private let liveActivity: LiveActivityControlling
    @ObservationIgnored private let historyStore: TaskHistoryStoring
    @ObservationIgnored private let ictrlLauncher: ICTRLServiceLaunching

    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var currentRunID = UUID()
    /// 录音期间暂停了保活时，转写结束后按开关恢复。
    @ObservationIgnored private var resumeKeepAliveAfterRecording = false
    /// 实时监听会话标识：取消/重启后让旧回调失效。
    @ObservationIgnored private var liveSessionID = UUID()
    /// 实时监听音量采样任务（驱动语音球随音量形变与脉动）。
    @ObservationIgnored private var voiceLevelTask: Task<Void, Never>?
    /// 本轮实时监听开始前输入框里已有的文本。
    @ObservationIgnored private var liveBaseInput = ""
    /// 本轮实时监听中已经确认的文本（多句用空格拼接）。
    @ObservationIgnored private var liveCommittedText = ""
    /// 当前任务来源（手动 / 最终句 / partial 即时抢先执行）。
    @ObservationIgnored private var currentTaskOrigin: TaskOrigin = .manual
    /// 本句 partial 已触发零模型即时抢先执行的签名、目标与完成时间，用于去重最终句。
    @ObservationIgnored private var livePartialPreemptSignature: String?
    @ObservationIgnored private var livePartialPreemptGoal: String?
    @ObservationIgnored private var livePartialPreemptCompletedAt: Date?
    @ObservationIgnored private var livePartialPreemptSummary: String?
    /// partial 即时抢先执行在本次任务里是否失败并回落到了模型流程（失败后最终句应允许重新开始任务）。
    @ObservationIgnored private var livePartialPreemptInstantFailed = false
    /// partial 即时抢先执行的稳定窗口等待任务（候选变化会重计时；final 到达则取消）。
    @ObservationIgnored private var livePartialInstantPendingTask: Task<Void, Never>?
    @ObservationIgnored private var livePartialInstantPendingToken = UUID()
    @ObservationIgnored private var livePartialInstantPendingGoal: String?
    @ObservationIgnored private var livePartialInstantPendingSignature: String?
    /// partial 即时抢先执行的稳定窗口（秒）：候选在此时间内未变化/未继续增长才触发。
    static var partialInstantStabilityWindow: TimeInterval = 0.4
    /// 本句 partial 快模型安全试探的节流状态（对齐 macOS early_action 阈值）。
    @ObservationIgnored private var livePartialEarlyAttempts = 0
    @ObservationIgnored private var livePartialLastAttemptLength = 0
    @ObservationIgnored private var livePartialSpecTask: Task<Void, Never>?
    @ObservationIgnored private var livePartialSpecToken = UUID()
    @ObservationIgnored private var livePartialSpecInFlight = false
    @ObservationIgnored private var livePartialSpecPendingCandidate: String?
    @ObservationIgnored private var livePartialSpecPendingRaw: String?
    /// 快模型试探进行中收到最终句：等它最多 0.6s 落地后再启动完整任务。
    @ObservationIgnored private var pendingLiveFinalGoal: String?
    @ObservationIgnored private var pendingLiveFinalConfirmedPayment = false
    /// 当前进行中的 partial 快模型试探序号与开始时间（审计用）。
    @ObservationIgnored private var livePartialSpecInFlightAttempt = 0
    @ObservationIgnored private var livePartialSpecStartedAt: Date?
    /// 用户手动暂停或启动失败后暂停自动监听，避免反复弹窗/报错；点麦克风或重新保存设置后恢复。
    @ObservationIgnored private var liveAutoPaused = false
    /// App 是否处于后台：iOS 不允许在后台新开麦克风会话（已在监听的可以继续），
    /// 后台期间不自动重启监听，回到前台由 ensureAutoLiveListening 恢复。
    @ObservationIgnored private var isAppBackgrounded = false
    /// 当前任务目标（开始任务时写入，用于灵动岛/锁屏展示；清空会话时重置）。
    @ObservationIgnored private var currentGoal = ""
    /// 灵动岛在任务终态（已完成/失败/已停止）停留到该时间点后再切回聆听，给用户结果反馈。
    @ObservationIgnored private var liveActivityHoldUntil: Date?
    @ObservationIgnored private var liveActivityHoldTask: Task<Void, Never>?
    /// 聆听时向灵动岛低频推送语音音量（分档），避免高频刷新触发系统限流。
    @ObservationIgnored private var lastLiveActivityLevelPush: TimeInterval = 0
    /// 终态展示保持时长（秒）；测试可缩短。
    static var liveActivityTerminalHold: TimeInterval = 1.2
    /// 当前场景阶段（用于判断是否允许/需要展示灵动岛实时活动）。
    @ObservationIgnored private var currentScenePhase: ScenePhase = .active
    /// 正在记录到本地的任务历史（对应 `activeTaskRecordID`）。
    @ObservationIgnored private var activeTaskRecordID: UUID?
    /// 任务历史最多保留的条数（超出时由历史存储自动清理最旧记录）。
    static let maxHistoryCount = 40
    /// 开启语音前检测/拉起 iCTRL 的任务与令牌（关闭语音或重新点击时失效）。
    @ObservationIgnored private var voiceStartTask: Task<Void, Never>?
    @ObservationIgnored private var voiceStartToken = UUID()
    /// 关闭语音时触发的 iCTRL 停止任务（测试可等待其完成）。
    @ObservationIgnored var ictrlStopTask: Task<Void, Never>?
    /// 语音关闭时若任务仍在运行：先停止任务，任务停止后再关闭 iCTRL 服务。
    @ObservationIgnored private var pendingICTRLStopAfterTask = false
    /// iCTRL 启停意图代次：新语音/新任务开始时递增，令旧的防抖停服任务失效。
    @ObservationIgnored private var ictrlIntentToken = UUID()
    /// 语音关闭后停服防抖延迟（秒）：期间重新开语音/开始任务则取消，合并多次启停意图。
    static var ictrlStopDebounce: TimeInterval = 0.45
    /// 停服前等待在途动作结束的上限（毫秒）。
    static var ictrlStopWaitActionTimeoutMs: Int = 4_000
    /// 任务启动前确保 iCTRL 就绪的准备任务与令牌（stop/新任务可取消，旧任务不得继续启动）。
    @ObservationIgnored private var taskPreparationTask: Task<Void, Never>?
    @ObservationIgnored private var taskPreparationToken = UUID()
    @ObservationIgnored private var isPreparingTaskICTRL = false
    /// 任务开始前写入历史的未归属审计事件（如触发任务的那句 ASR 与 partial 试探），开始任务时一并归档。
    @ObservationIgnored private var pendingAuditEvents: [TaskAuditEvent] = []
    @ObservationIgnored private var pendingVerificationRefs: [Int: String] = [:]
    static let maxPendingAuditEvents = 80
    /// 上一轮助手是否在询问支付/结算确认（用于裸确认复述确认）。
    @ObservationIgnored private var pendingPaymentConfirmationPrompt = false
    @ObservationIgnored private var pendingPaymentPromptText: String?
    /// 上一句 partial 的时间（无诊断事件时估算句子耗时）。
    @ObservationIgnored private var lastPartialEventAt: Date?
    /// 云端单次录音是否由语音球发起（转写结束即关闭语音，需要同步关闭 iCTRL）。
    @ObservationIgnored private var cloudVoiceStartedFromOrb = false
    /// 上一次自动拉起失败写入的错误横幅文案（恢复正常时自动清除，不影响其它错误）。
    @ObservationIgnored private var autoLaunchStatusMessage: String?

    /// 当前任务由哪条入口启动：用于区分「partial 即时抢先执行」与普通任务。
    private enum TaskOrigin {
        case manual
        case liveFinal
        case partialInstant
    }

    /// 对齐 macOS early_action 阈值：首次至少 5 字，后续增量至少 4 字，每句最多 3 次安全试探。
    private static let earlyPartialFirstMinChars = 5
    private static let earlyPartialNextMinChars = 3
    private static let earlyPartialIncrementChars = 4
    private static let earlyPartialMaxAttempts = 3
    /// 最终句到达时等待正在进行的 partial 快模型试探落地的上限（对齐 macOS 0.6s）。
    private static let partialSpecFinalWaitNanos: UInt64 = 600_000_000
    /// partial 即时抢先执行完成后，多快到达的相同最终句算作同一句（不重复启动）。
    private static let partialPreemptFinalMatchWindow: TimeInterval = 8
    /// 自动监听首次启动失败（冷启动/切换 App 瞬间音频会话未就绪）后延迟重试一次。
    private static let autoLiveStartRetryDelayNanos: UInt64 = 500_000_000

    // MARK: - 界面状态

    /// 当前设置（启动时从 SettingsRepository 读取，修改后经 `saveSettings` 持久化）。
    var settings: AppSettings

    /// iCTRL 连接状态；初始为「尚未检查」。
    var ictrlStatus: ICTRLConnectionStatus = .runnerNotRunning("尚未检查连接")
    var isCheckingConnection: Bool = false
    /// 是否至少完成过一次连接检查（首次检查前界面显示「检查中」而不是误报未启动）。
    var hasCheckedConnection: Bool = false
    /// 是否正在自动拉起 iCTRL 并等待就绪（UI 显示「正在启动 iCTRL…」）。
    var isLaunchingICTRL: Bool = false
    /// 点击语音球开启语音后、正在检测并拉起 iCTRL 的阶段（拉起完成前不启动监听）。
    var isStartingVoice: Bool = false
    /// 侧边栏手动「启动 iCTRL / 重新连接」进行中。
    var isStartingICTRLManually: Bool = false
    /// 侧边栏手动「停止 iCTRL」进行中。
    var isStoppingICTRL: Bool = false
    /// 最近一次自动拉起失败时给用户的引导文案（恢复正常后清除）。
    var ictrlLaunchGuidance: String?
    /// 已配对详情（deviceID / clientName / 到期时间），仅在已配对时拉取。
    var pairingStatus: ICTRLPairingStatus?

    var isPairing: Bool = false
    var pairingMessage: String?

    /// 顶部可见的错误 / 提示横幅文本。
    var statusMessage: String?
    var statusMessageStyle: ErrorBanner.Style = .error

    /// 持续语音识别累积的指令文本（仅内部使用；App 只支持语音交互，主页不再提供文字输入框）。
    var taskInput: String = ""

    var phase: BrainPhase = .idle
    var isRunning: Bool = false
    var steps: [StepLogEntry] = []
    var caption: String = ""
    var latestScreenshot: ScreenSnapshot?

    /// 语音输入：正在请求权限/启动录音。
    var isStartingRecording: Bool = false
    /// 语音输入：正在采集（实时监听中，或云端模式录音中）。
    var isRecordingVoice: Bool = false
    /// 语音输入：正在结束录音并调用 ASR 转写。
    var isTranscribing: Bool = false
    /// 实时语音输入：正在持续监听（iOS 自带识别，随时说话、自动续听）。
    var isLiveListening: Bool = false
    /// 实时语音输入音量（0…1，平滑后的数值）；聆听时驱动语音球形变、脉动与波形起伏。
    var voiceInputLevel: Double = 0
    /// 语音球开关：用户是否开启了持续语音监听。
    /// 只有开启时，任务结束 / 回到前台 / 清空会话后才自动恢复聆听；停止语音（再点语音球）后关闭。
    var isVoiceEnabled: Bool = false
    /// 本地持久化的任务历史（最新在前）。包含正在运行的任务记录。
    var taskHistory: [TaskHistoryRecord] = []

    // MARK: - 初始化

    init(container: AppContainer) {
        self.container = container
        self.settingsStore = container.settingsStore
        self.ictrlClient = container.ictrlClient
        self.brain = container.brain
        self.audioKeeper = container.audioKeeper
        self.asrService = container.asr
        self.liveSpeech = container.liveSpeech
        self.voiceRecorder = container.voiceRecorder
        self.liveActivity = container.liveActivity
        self.historyStore = container.historyStore
        self.ictrlLauncher = container.ictrlLauncher
        let loaded = container.settingsStore.load()
        self.settings = loaded
        container.settingsBox.value = loaded
        self.taskHistory = Self.loadRecoveredHistory(from: container.historyStore)
        self.liveSpeech.updateContextualStrings(loaded.asr.extraContextualStrings)

        // iCTRL 自动拉起阶段变化 → 同步界面上的「正在启动 iCTRL…」状态。
        container.ictrlLauncher.onLaunchingChanged = { [weak self] launching in
            guard let self else { return }
            self.isLaunchingICTRL = launching
            if launching, self.isRunning {
                self.caption = "正在启动 iCTRL…"
            }
        }

        // 灵动岛「停止任务」按钮：LiveActivityIntent 在 App 进程内执行，经共享信号桥通知到这里。
        NotificationCenter.default.addObserver(
            forName: LiveActivityStopSignal.notificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleLiveActivityStopRequest()
            }
        }
        // App 启动/重建时清掉遗留的停止信号（此刻没有在跑的任务，直接丢弃）。
        _ = LiveActivityStopSignal.consumePendingStop()
    }

    // MARK: - 计算属性

    /// 模型（OpenAI 兼容）是否已配置（Base URL 与 Model 非空）。
    var llmConfigured: Bool { settings.llm.isConfigured }

    /// 语音识别（ASR）是否已配置。
    var asrConfigured: Bool { settings.asr.isConfigured }

    /// 是否使用 iOS 自带实时语音识别（可连续监听）。
    var isLiveVoiceMode: Bool { settings.asr.provider == .system }

    /// 静音音频保活是否在运行。
    var keepAliveRunning: Bool { audioKeeper.isRunning }

    /// 最近一次保活失败原因（若有）。
    var keepAliveError: String? { audioKeeper.lastError }

    /// 是否正在检测/拉起 iCTRL（语音开启前自动拉起或侧边栏手动启动）。
    var isStartingICTRL: Bool {
        isLaunchingICTRL || isStartingVoice || isStartingICTRLManually || isPreparingTaskICTRL
    }

    /// iCTRL 状态胶囊文案：已就绪 / 未启动 / 未配对 / 启动中 / 检查中。
    var connectionStatusText: String {
        if isStartingICTRL { return "启动中" }
        if isCheckingConnection || !hasCheckedConnection { return "检查中" }
        switch ictrlStatus {
        case .runnerNotRunning: return "未启动"
        case .notPaired: return "未配对"
        case .paired: return "已就绪"
        }
    }

    /// iCTRL 状态胶囊的语义状态。
    var connectionStatusPillState: StatusPillState {
        if isStartingICTRL { return .checking }
        if isCheckingConnection || !hasCheckedConnection { return .checking }
        switch ictrlStatus {
        case .runnerNotRunning: return .notReady
        case .notPaired: return .waiting
        case .paired: return .ready
        }
    }

    /// iCTRL 连接状态的一句话说明（用于卡片与设置页）。
    var connectionStatusDetail: String {
        if isStartingICTRL { return "正在启动 iCTRL…（等待服务就绪）" }
        if isCheckingConnection || !hasCheckedConnection { return "正在检查 iCTRL 引擎连接…" }
        switch ictrlStatus {
        case .runnerNotRunning(let detail):
            if let guidance = ictrlLaunchGuidance, !guidance.isEmpty {
                return guidance
            }
            return detail.isEmpty ? "未检测到 iCTRL 引擎，请先在 iPhone 上启动 iCTRL。" : "iCTRL 引擎未启动：\(detail)"
        case .notPaired:
            return "已连接 iCTRL，但尚未配对。请在设置中点击「配对」。"
        case .paired(let device, _):
            let shortID = String(device.deviceID.prefix(8))
            return shortID.isEmpty ? "iCTRL 已配对，可以开始任务。" : "iCTRL 已配对（设备 \(shortID)）。"
        }
    }

    /// 主页在 iCTRL 启动期间展示的进度文案（nil 表示空闲）。
    var ictrlServiceActivityText: String? {
        if isStartingICTRL { return "正在启动 iCTRL…" }
        return nil
    }

    /// 模型配置状态胶囊文案。
    var modelStatusText: String { llmConfigured ? "模型已配置" : "模型未配置" }

    /// 模型配置状态胶囊语义。
    var modelStatusPillState: StatusPillState { llmConfigured ? .ready : .notReady }

    /// 设置页的配对状态说明。
    var pairingStatusText: String {
        if isStartingICTRL {
            return "正在启动 iCTRL…"
        }
        if isPairing {
            return pairingMessage ?? "等待在 iPhone 的 iCTRL 通知中点击允许…"
        }
        switch ictrlStatus {
        case .paired(let device, let expiresAt):
            var parts: [String] = ["已配对"]
            let shortID = String(device.deviceID.prefix(8))
            if !shortID.isEmpty { parts.append("设备 \(shortID)") }
            if let clientName = pairingStatus?.clientName, !clientName.isEmpty {
                parts.append("客户端 \(clientName)")
            }
            let expiry = expiresAt ?? pairingStatus?.expiresAt
            if let expiry {
                parts.append("到期 \(Self.expiryFormatter.string(from: expiry))")
            }
            return parts.joined(separator: " · ")
        case .notPaired:
            return "未配对"
        case .runnerNotRunning:
            return "未连接 iCTRL 引擎"
        }
    }

    /// 当前阶段标题（用于字幕条）。
    var phaseHeadline: String { phase.headline }

    /// 当前阶段对应的强调色。
    var phaseColor: Color { phase.tintColor }

    /// 是否有可清空的内容（步骤 / 字幕 / 截图 / 输入 / 运行中 / 录音中）。
    var canClearSession: Bool {
        isRunning || isRecordingVoice || isStartingRecording || !steps.isEmpty || !caption.isEmpty
            || latestScreenshot != nil || !taskInput.isEmpty || phase != .idle
    }

    /// 是否正在进行语音相关操作（录音启动 / 录音中 / 转写中）。
    var isVoiceBusy: Bool {
        isStartingRecording || isRecordingVoice || isTranscribing
    }

    // MARK: - 主页语音球状态

    /// 语音会话是否实际处于活动状态（开启中 / 聆听中 / 录音中 / 转写收尾中）。
    /// 用于判断灵动岛实时活动是否需要展示：语音关闭且不在执行任务时不展示任何内容。
    var isVoiceSessionActive: Bool {
        isLiveListening || isRecordingVoice || isStartingRecording || isTranscribing
    }

    /// 当前是否应展示灵动岛 / 锁屏实时活动：
    /// - 任务运行中：始终展示（语音关闭时也会按任务状态展示，并在终态短暂停留后结束）；
    /// - 语音监听开启（实际处于启动/聆听/录音/转写）：展示；
    /// - 语音关闭且无运行中的任务：不展示（若已有活动立即结束，避免灵动岛残留）。
    var shouldPresentLiveActivity: Bool {
        if isRunning { return true }
        if isVoiceSessionActive { return true }
        if liveActivityHoldUntil != nil, terminalLiveActivityStatus(goal: currentGoal, stepNumber: activityStepNumber) != nil {
            return true
        }
        return false
    }

    /// 主页语音球的展示状态（阶段 + 标题 + 说明），由语音开关、任务阶段与终态保持期派生。
    var voiceOrbPresentation: VoiceOrbPresentation {
        // 0. 点击语音球开启语音前的 iCTRL 检测 / 拉起阶段
        if isStartingVoice {
            return VoiceOrbPresentation(
                phase: .starting,
                title: "正在启动 iCTRL…",
                detail: "正在拉起 iCTRL 服务，请稍候"
            )
        }

        // 0.5 任务启动前正在检测/拉起 iCTRL（可见准备中状态）
        if isLaunchingICTRL || isPreparingTaskICTRL {
            return VoiceOrbPresentation(
                phase: .starting,
                title: "正在启动 iCTRL…",
                detail: "正在准备 iCTRL 服务，请稍候"
            )
        }

        // 1. 任务运行中：区分思考 / 执行（与灵动岛阶段映射保持一致）
        if isRunning {
            if caption == "正在停止…" {
                return VoiceOrbPresentation(phase: .thinking, title: "正在停止…", detail: currentGoal)
            }
            if case .reflecting = phase {
                return VoiceOrbPresentation(
                    phase: .thinking,
                    title: "正在验证结果…",
                    detail: caption.isEmpty ? currentGoal : caption
                )
            }
            if let action = pendingActionText {
                return VoiceOrbPresentation(phase: .acting, title: "正在执行", detail: action)
            }
            return VoiceOrbPresentation(
                phase: .thinking,
                title: "正在思考…",
                detail: currentGoal.isEmpty ? caption : currentGoal
            )
        }

        // 2. 终态短暂保持（有正在展示的灵动岛或会恢复的语音监听）：先显示结果再切回聆听/结束活动
        if liveActivityHoldUntil != nil, let terminal = terminalOrbPresentation() {
            return terminal
        }

        // 3. 语音开启时的识别 / 结束收尾
        if isTranscribing && isVoiceEnabled {
            return VoiceOrbPresentation(phase: .thinking, title: "正在识别语音…", detail: caption)
        }

        // 4. 正在启动监听 / 录音
        if isStartingRecording {
            return VoiceOrbPresentation(
                phase: .starting,
                title: isLiveVoiceMode ? "正在开启语音监听…" : "正在开启录音…",
                detail: "请允许麦克风与语音识别权限"
            )
        }

        // 5. 持续聆听 / 录音中
        if isLiveListening {
            return VoiceOrbPresentation(phase: .listening, title: "正在聆听", detail: listeningOrbDetail())
        }
        if isRecordingVoice {
            return VoiceOrbPresentation(phase: .listening, title: "正在录音…", detail: "再次点按语音球结束并识别")
        }

        // 6. 任务终态（语音关闭时持久显示，直到下一个任务 / 清空会话 / 开启语音）
        if let terminal = terminalOrbPresentation() {
            if let message = statusMessage, statusMessageStyle == .error, !message.isEmpty, !phase.isFailed {
                return VoiceOrbPresentation(phase: .failed, title: "出错了", detail: message)
            }
            return terminal
        }

        // 7. 可见错误（权限被拒、启动失败、开始任务校验失败等），不静默失败
        if let message = statusMessage, statusMessageStyle == .error, !message.isEmpty {
            return VoiceOrbPresentation(phase: .failed, title: "出错了", detail: message)
        }

        // 8. 语音开关已打开、等待自动恢复监听
        if isVoiceEnabled && isLiveVoiceMode && settings.asr.enabled {
            return VoiceOrbPresentation(phase: .starting, title: "正在开启语音监听…", detail: "回到前台后自动继续聆听")
        }

        // 9. 待命
        let standbyDetail = settings.asr.enabled
            ? "轻点语音球，开始语音对话"
            : "轻点语音球开始聆听，将自动开启语音识别"
        return VoiceOrbPresentation(phase: .standby, title: "待命", detail: standbyDetail)
    }

    /// 聆听中的说明文案：优先实时识别文本，其次输入框已有文本，最后按自动开始开关给提示。
    private func listeningOrbDetail() -> String {
        let preview = Self.listeningPreviewText(from: caption)
        if !preview.isEmpty { return preview }
        let input = taskInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !input.isEmpty { return input }
        if settings.asr.autoStartTask {
            return "说完自动开始任务 · 轻点语音球停止"
        }
        return "说完显示识别文本 · 轻点语音球停止"
    }

    /// 任务终态对应的语音球展示（已完成 / 失败 / 已停止）；非终态返回 nil。
    private func terminalOrbPresentation() -> VoiceOrbPresentation? {
        switch phase {
        case .completed(let summary):
            let detail = Self.completedDetail(summary: summary, caption: caption, goal: currentGoal)
            return VoiceOrbPresentation(phase: .completed, title: "已完成", detail: detail)
        case .failed(let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail: String
            if !trimmed.isEmpty {
                detail = trimmed
            } else if !caption.isEmpty {
                detail = caption
            } else {
                detail = "任务执行失败"
            }
            return VoiceOrbPresentation(phase: .failed, title: "任务失败", detail: detail)
        case .stopped:
            let detail: String
            if !caption.isEmpty && caption != "已停止" && caption != "正在停止…" {
                detail = caption
            } else {
                detail = currentGoal.isEmpty ? "任务已停止" : currentGoal
            }
            return VoiceOrbPresentation(phase: .stopped, title: "已停止", detail: detail)
        case .idle, .working, .reflecting:
            return nil
        }
    }

    /// 完成摘要的展示优先级：模型总结 > 最新字幕 > 任务目标。
    private static func completedDetail(summary: String, caption: String, goal: String) -> String {
        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCaption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSummary.isEmpty && trimmedSummary != "已完成" {
            return trimmedSummary
        }
        if !trimmedCaption.isEmpty && trimmedCaption != "已完成" {
            return trimmedCaption
        }
        return goal
    }

    // MARK: - 任务历史（本地持久化）

    /// 正在运行的任务在历史里的记录 id（无运行中任务时为 nil）。
    var activeHistoryRecordID: UUID? { activeTaskRecordID }

    /// 按 id 取历史记录（找不到返回 nil）。
    func historyRecord(id: UUID) -> TaskHistoryRecord? {
        taskHistory.first { $0.id == id }
    }

    /// 按截图引用读取历史截图数据（供详情页预览）。
    func historyScreenshotData(for reference: String) -> Data? {
        historyStore.screenshotData(for: reference)
    }

    /// 删除单条历史记录（运行中的记录不允许删除）。
    func deleteHistoryRecord(id: UUID) {
        guard id != activeTaskRecordID else { return }
        taskHistory.removeAll { $0.id == id }
        historyStore.delete(id: id)
    }

    /// 清空历史记录（若当前有任务运行，保留其正在写入的记录）。
    func clearTaskHistory() {
        let removable = taskHistory.filter { $0.id != activeTaskRecordID }
        guard !removable.isEmpty else { return }
        for record in removable {
            historyStore.delete(id: record.id)
        }
        taskHistory.removeAll { $0.id != activeTaskRecordID }
    }

    /// 启动时读取历史：上次未正常结束（仍为 running）的记录恢复为「已中断」并写回。
    private static func loadRecoveredHistory(from store: TaskHistoryStoring) -> [TaskHistoryRecord] {
        var records = store.load().sorted { $0.startedAt > $1.startedAt }
        for index in records.indices where records[index].isRunning {
            let lastActivity = records[index].steps.last?.timestamp ?? records[index].startedAt
            records[index].outcome = .interrupted
            records[index].endedAt = lastActivity
            records[index].finalMessage = "任务未正常结束（App 已退出或被系统终止）"
            store.save(records[index])
        }
        return records
    }

    /// 开始记录一次新任务到历史（插到最前并落盘），写入配置快照并归档开始前缓冲的审计事件。
    private func beginHistoryRecord(goal: String) {
        var record = TaskHistoryRecord(
            goal: goal,
            startedAt: Date(),
            configSnapshot: TaskConfigSnapshot(settings: settings)
        )
        if !pendingAuditEvents.isEmpty {
            record.auditEvents = pendingAuditEvents
            pendingAuditEvents.removeAll()
        }
        activeTaskRecordID = record.id
        taskHistory.insert(record, at: 0)
        if taskHistory.count > Self.maxHistoryCount {
            let overflow = taskHistory[Self.maxHistoryCount...]
            taskHistory.removeSubrange(Self.maxHistoryCount...)
            for item in overflow {
                historyStore.delete(id: item.id)
            }
        }
        historyStore.save(record)
    }

    /// 结束当前正在记录的任务（写入终态、起止耗时、最终文案并落盘）。
    private func finishHistoryRecord(outcome: TaskOutcome, message: String, endedAt: Date = Date()) {
        guard let id = activeTaskRecordID,
              let index = taskHistory.firstIndex(where: { $0.id == id }) else {
            activeTaskRecordID = nil
            return
        }
        taskHistory[index].outcome = outcome
        taskHistory[index].endedAt = max(taskHistory[index].startedAt, endedAt)
        taskHistory[index].finalMessage = message
        taskHistory[index].appendAuditEvent(TaskAuditEvent(
            type: TaskAuditEventType.taskStop,
            payload: [
                "outcome": .string(outcome.statusTitle),
                "message": .string(String(message.prefix(200)))
            ]
        ))
        historyStore.save(taskHistory[index])
        activeTaskRecordID = nil
    }

    /// 追加一条步骤到当前任务历史并落盘。
    private func recordHistoryStep(_ entry: StepLogEntry) {
        guard let id = activeTaskRecordID,
              let index = taskHistory.firstIndex(where: { $0.id == id }) else { return }
        taskHistory[index].steps.append(TaskHistoryStep(entry))
        historyStore.save(taskHistory[index])
    }

    /// 把一张截图存入任务历史（新存储接口：记录实际存档/原图尺寸、角色与原图证据；保留策略交给存储）。
    @discardableResult
    private func recordHistoryScreenshot(_ snapshot: ScreenSnapshot,
                                         role: TaskScreenshotRole = .decision) -> StoredScreenshotInfo? {
        guard let id = activeTaskRecordID,
              let index = taskHistory.firstIndex(where: { $0.id == id }) else { return nil }
        guard let info = historyStore.storeScreenshot(
            snapshot.jpegData,
            taskID: id,
            sequence: snapshot.sequence,
            role: role,
            preserveOriginal: nil
        ) else {
            return nil
        }
        let item = info.makeHistoryScreenshot(
            sequence: snapshot.sequence,
            capturedAt: snapshot.capturedAt,
            fallbackOriginalWidth: snapshot.pixelWidth,
            fallbackOriginalHeight: snapshot.pixelHeight
        )
        taskHistory[index].screenshots.append(item)
        if role == .verification {
            pendingVerificationRefs[snapshot.sequence] = info.reference
        }
        taskHistory[index] = historyStore.applyRetention(to: taskHistory[index])
        historyStore.save(taskHistory[index])
        return info
    }

    /// 追加/合并一轮指标到当前任务历史，并派发 model.call / reflect.decision 审计事件。
    private func recordTurnMetric(_ metric: TaskTurnMetric) {
        guard let id = activeTaskRecordID,
              let index = taskHistory.firstIndex(where: { $0.id == id }) else { return }
        var merged = metric
        if merged.callMode == LlmCallMode.slowReflect.rawValue,
           merged.verifyScreenshotRef == nil,
           let seq = merged.screenshotSequence,
           let ref = pendingVerificationRefs[seq] {
            merged.verifyScreenshotRef = ref
        }
        taskHistory[index].appendTurnMetric(merged)

        if merged.callMode == LlmCallMode.slowReflect.rawValue
            && (merged.reflectDecision != nil || merged.reflectMs != nil || merged.error != nil) {
            var payload: [String: JSONValue] = [:]
            if let decision = merged.reflectDecision { payload["decision"] = .string(decision) }
            if let plan = merged.reflectNextActionPlan { payload["nextActionPlan"] = .string(String(plan.prefix(200))) }
            if let trigger = merged.reflectTrigger { payload["trigger"] = .string(trigger) }
            if let ms = merged.reflectMs { payload["ms"] = .double(ms) }
            if let error = merged.error { payload["error"] = .string(error) }
            if let ref = merged.verifyScreenshotRef { payload["verifyScreenshotRef"] = .string(ref) }
            if let seq = merged.screenshotSequence { payload["verifyScreenshotSeq"] = .int(seq) }
            if let total = merged.usageTotalTokens { payload["usageTotalTokens"] = .int(total) }
            taskHistory[index].appendAuditEvent(TaskAuditEvent(
                type: TaskAuditEventType.reflect,
                payload: payload
            ))
        } else if merged.model != nil || merged.callMode == LlmCallMode.fastAction.rawValue {
            var payload: [String: JSONValue] = [:]
            if let model = merged.model { payload["model"] = .string(model) }
            if let mode = merged.callMode { payload["mode"] = .string(mode) }
            if let step = merged.step { payload["step"] = .int(step) }
            if let total = merged.totalMs { payload["totalMs"] = .double(total) }
            if let firstToken = merged.firstTokenAt, let start = merged.requestStartAt {
                payload["ttftMs"] = .double(max(0, firstToken.timeIntervalSince(start) * 1000))
            }
            if let payloadBytes = merged.payloadBytes { payload["payloadBytes"] = .int(payloadBytes) }
            if let images = merged.imageCount { payload["imageCount"] = .int(images) }
            if let messages = merged.messageCount { payload["messageCount"] = .int(messages) }
            if let prompt = merged.usagePromptTokens { payload["promptTokens"] = .int(prompt) }
            if let completion = merged.usageCompletionTokens { payload["completionTokens"] = .int(completion) }
            if let error = merged.error { payload["error"] = .string(error) }
            taskHistory[index].appendAuditEvent(TaskAuditEvent(
                type: TaskAuditEventType.modelCall,
                payload: payload
            ))
        }
        historyStore.save(taskHistory[index])
    }

    /// 记录一条任务级审计事件：任务运行中直接写入当前记录；空闲时先缓冲，下次任务开始时归档。
    private func recordAuditEvent(_ event: TaskAuditEvent) {
        if let id = activeTaskRecordID,
           let index = taskHistory.firstIndex(where: { $0.id == id }) {
            taskHistory[index].appendAuditEvent(event)
            historyStore.save(taskHistory[index])
            return
        }
        pendingAuditEvents.append(event)
        if pendingAuditEvents.count > Self.maxPendingAuditEvents {
            pendingAuditEvents.removeFirst(pendingAuditEvents.count - Self.maxPendingAuditEvents)
        }
    }

    /// 向指定记录追加审计事件（例如阻止新任务时给刚结束的旧任务补记 barge-in/取消在途动作）。
    private func recordAuditEvent(forRecordID id: UUID, event: TaskAuditEvent) {
        guard let index = taskHistory.firstIndex(where: { $0.id == id }) else { return }
        taskHistory[index].appendAuditEvent(event)
        historyStore.save(taskHistory[index])
    }

    // MARK: - 灵动岛 / 锁屏实时状态（Live Activity）

    /// 当前灵动岛 / 锁屏实时状态快照（供 Live Activity 展示）。
    ///
    /// 状态映射：任务运行中按「是否有待响应的动作」区分执行（acting）与思考/验证（thinking）；
    /// 空闲时优先展示语音监听（listening），其次终态结果（已完成/失败/已停止），最后待命（idle）。
    var liveActivityStatus: LiveActivityStatus {
        let goal = currentGoal
        let stepNumber = activityStepNumber
        if isRunning {
            if caption == "正在停止…" {
                return LiveActivityStatus(
                    phase: .thinking, headline: "正在停止…", detail: goal, goal: goal, step: stepNumber, canStop: true
                )
            }
            if case .reflecting = phase {
                return LiveActivityStatus(
                    phase: .thinking,
                    headline: "正在验证结果…",
                    detail: caption.isEmpty ? goal : caption,
                    goal: goal,
                    step: stepNumber,
                    canStop: true
                )
            }
            if let action = pendingActionText {
                return LiveActivityStatus(
                    phase: .acting, headline: "正在执行动作", detail: action, goal: goal, step: stepNumber, canStop: true
                )
            }
            return LiveActivityStatus(
                phase: .thinking, headline: "正在思考…", detail: goal, goal: goal, step: stepNumber, canStop: true
            )
        }

        // 终态先短暂停留（liveActivityHoldUntil 内），让灵动岛显示「完成/失败/已停止」再切回聆听；
        // 若用户在保持期内继续说话，handleLiveSpeechEvent 会提前结束保持。
        if liveActivityHoldUntil != nil, let terminal = terminalLiveActivityStatus(goal: goal, stepNumber: stepNumber) {
            return terminal
        }

        if isTranscribing {
            return LiveActivityStatus(phase: .thinking, headline: "正在识别语音…", detail: caption, goal: "", step: 0)
        }
        if isStartingRecording {
            let headline = isLiveVoiceMode ? "正在开启语音监听…" : "正在开启录音…"
            return LiveActivityStatus(phase: .listening, headline: headline, detail: "", goal: "", step: 0)
        }
        if isLiveListening {
            let partial = Self.listeningPreviewText(from: caption)
            let detail: String
            if !partial.isEmpty {
                detail = partial
            } else if !taskInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                detail = taskInput
            } else {
                detail = settings.asr.autoStartTask ? "说完自动开始任务" : "说完显示识别文本"
            }
            return LiveActivityStatus(
                phase: .listening,
                headline: "正在聆听…",
                detail: detail,
                goal: "",
                step: 0,
                audioLevel: Self.quantizedAudioLevel(voiceInputLevel)
            )
        }
        if isRecordingVoice {
            return LiveActivityStatus(phase: .listening, headline: "正在录音…", detail: "再次点按麦克风结束并识别", goal: "", step: 0)
        }
        if let terminal = terminalLiveActivityStatus(goal: goal, stepNumber: stepNumber) {
            return terminal
        }
        return LiveActivityStatus(phase: .idle, headline: "待命中", detail: "MiniSkydive 在后台运行", goal: "", step: 0)
    }

    /// 任务终态对应的实时状态（已完成 / 失败 / 已停止）；非终态返回 nil。
    private func terminalLiveActivityStatus(goal: String, stepNumber: Int) -> LiveActivityStatus? {
        switch phase {
        case .completed(let summary):
            let detail = Self.completedDetail(summary: summary, caption: caption, goal: goal)
            return LiveActivityStatus(phase: .completed, headline: "已完成", detail: detail, goal: goal, step: stepNumber)
        case .failed(let message):
            let detail = message.isEmpty ? caption : message
            return LiveActivityStatus(phase: .failed, headline: "任务失败", detail: detail, goal: goal, step: stepNumber)
        case .stopped:
            return LiveActivityStatus(phase: .stopped, headline: "已停止", detail: caption.isEmpty ? goal : caption, goal: goal, step: stepNumber)
        case .idle, .working, .reflecting:
            return nil
        }
    }

    /// 最近一轮模型指令对应、尚未进入下一轮思考的动作原文：用于区分「执行动作」与「思考」。
    private var pendingActionText: String? {
        for entry in steps.reversed() {
            switch entry.kind {
            case .model:
                return nil
            case .action:
                return entry.text
            case .info, .result, .warning, .error, .user:
                continue
            }
        }
        return nil
    }

    /// 当前步骤序号（从 1 开始；尚无模型/动作步骤时为 0）。
    private var activityStepNumber: Int {
        guard let last = steps.last(where: { $0.kind == .model || $0.kind == .action }) else { return 0 }
        return last.step + 1
    }

    /// 实时监听字幕里可展示给灵动岛的识别文本：
    /// 「正在聆听：xxx」取 xxx，「已识别：xxx」原样返回；任务摘要等非语音字幕返回空串（回落到输入框/提示文案）。
    private static func listeningPreviewText(from caption: String) -> String {
        let prefix = "正在聆听："
        if caption.hasPrefix(prefix) {
            return String(caption.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if caption.hasPrefix("正在聆听") {
            return ""
        }
        if caption.hasPrefix("已识别：") {
            return caption.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    /// 同步灵动岛 / 锁屏实时状态：
    /// - 应展示（任务运行中或语音会话活跃 / 终态保持期）：已存在则原地刷新；不在前台且尚未创建时创建；
    /// - 不应展示（语音关闭且没有运行中的任务）：结束并清除已有活动，确保灵动岛不残留；
    /// - 前台（`.active`）期间只刷新已有活动，不会新开。
    private func syncLiveActivity() {
        if shouldPresentLiveActivity {
            if liveActivity.isActive {
                liveActivity.update(status: liveActivityStatus)
            } else if currentScenePhase != .active {
                liveActivity.start(status: liveActivityStatus)
            }
        } else if liveActivity.isActive {
            liveActivity.end()
        }
    }

    /// 任务进入终态时：先显示「已完成/失败/已停止」一小段时间（灵动岛在展示，或语音监听会继续）。
    /// - 语音继续监听：保持结束后切回聆听；
    /// - 语音关闭但灵动岛正在展示：保持结束后由 `syncLiveActivity` 结束活动；
    /// - 前台且语音关闭：不设保持期，语音球与界面持久显示终态结果。
    private func beginLiveActivityTerminalHold() {
        let hasVoiceToResume = isLiveListening || isRecordingVoice || (isStartingRecording && isLiveVoiceMode)
        guard liveActivity.isActive || hasVoiceToResume else {
            clearLiveActivityTerminalHold()
            return
        }
        let duration = Self.liveActivityTerminalHold
        guard duration > 0 else {
            clearLiveActivityTerminalHold()
            syncLiveActivity()
            return
        }
        liveActivityHoldUntil = Date().addingTimeInterval(duration)
        liveActivityHoldTask?.cancel()
        liveActivityHoldTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.liveActivityHoldUntil = nil
            self.liveActivityHoldTask = nil
            self.syncLiveActivity()
        }
    }

    /// 立即结束终态保持（用户继续说话 / 开始新任务 / 清空会话 / 回到前台）。
    private func clearLiveActivityTerminalHold() {
        liveActivityHoldTask?.cancel()
        liveActivityHoldTask = nil
        liveActivityHoldUntil = nil
    }

    // MARK: - 连接与配对

    /// 查询 iCTRL 连接状态（仅探测 `/whoami`，不会自动拉起；App 启动 / 回前台 / 手动检查使用）。
    func refreshStatus() async {
        guard !isCheckingConnection else { return }
        isCheckingConnection = true
        await loadStatus()
        isCheckingConnection = false
    }

    /// 实际拉取连接状态与配对详情（不触碰 `isCheckingConnection`）。
    private func loadStatus() async {
        let baseURL = settings.ictrl.baseURL
        let status = await ictrlClient.connectionStatus(baseURL: baseURL)
        await applyConnectionStatus(status)
    }

    /// 应用一次连接探测结果：更新状态并在已配对时拉取配对详情。
    private func applyConnectionStatus(_ status: ICTRLConnectionStatus) async {
        ictrlStatus = status
        hasCheckedConnection = true
        switch status {
        case .paired:
            pairingStatus = await ictrlClient.pairingStatus(baseURL: settings.ictrl.baseURL)
        case .notPaired, .runnerNotRunning:
            pairingStatus = nil
        }
    }

    /// 应用一次「确保 iCTRL 可用」的结果：
    /// - `.ready`：清除之前的自动拉起失败引导；
    /// - `.failed`：写入清晰的中文引导并同步到可见错误横幅（不静默失败）；
    /// - `.notAttempted`：只更新探测状态。
    private func applyLaunchOutcome(_ outcome: ICTRLLaunchOutcome) async {
        switch outcome {
        case .ready(let status, _):
            ictrlLaunchGuidance = nil
            if let previous = autoLaunchStatusMessage, statusMessage == previous {
                statusMessage = nil
            }
            autoLaunchStatusMessage = nil
            await applyConnectionStatus(status)
        case .failed(let status, let failure):
            let guidance = Self.guidance(for: failure)
            ictrlLaunchGuidance = guidance
            autoLaunchStatusMessage = guidance
            setStatusMessage(guidance, style: .error)
            await applyConnectionStatus(status)
        case .notAttempted(let status):
            await applyConnectionStatus(status)
        }
    }

    /// 自动拉起失败时的中文引导文案（覆盖未安装、打开失败、超时/未挂载 DDI 等情形）。
    private static func guidance(for failure: ICTRLLaunchFailure) -> String {
        switch failure {
        case .notInstalled:
            return "未能拉起 iCTRL：未安装 iCTRL 或系统无法打开 ictrl:// 链接。请先安装并打开 iCTRL、挂载开发者镜像后重试，或在侧边栏手动启动。"
        case .launchFailed(let detail):
            return "拉起 iCTRL 失败：\(detail)。请手动打开 iCTRL 并启动服务后重试。"
        case .timedOut:
            return "已尝试启动 iCTRL，但等待服务就绪超时。请打开 iCTRL 挂载开发者镜像（DDI）并确认服务已启动、设备保持解锁，然后点击语音球或侧边栏「启动 iCTRL」重试。"
        }
    }

    /// 侧边栏手动「启动 iCTRL / 重新连接」：
    /// 已运行则刷新状态；未运行则在前台打开 `ictrl://start` 并轮询等待就绪，失败给出可见引导。
    func startOrReconnectICTRL() async {
        guard !isStartingICTRL, !isStoppingICTRL else { return }
        cancelScheduledICTRLStop()
        isStartingICTRLManually = true
        defer { isStartingICTRLManually = false }
        let outcome = await ictrlLauncher.ensureRunning(baseURL: settings.ictrl.baseURL, autoLaunch: true)
        await applyLaunchOutcome(outcome)
        if outcome.isReady, outcome.launched {
            pairingMessage = nil
        }
    }

    /// 侧边栏手动「停止 iCTRL / 重新连接」中的停止：已配对时通过 RPC `config{stop_server:true}` 优雅停止。
    /// 停服前等待在途动作结束（有上限），避免停服窗口打断/吞掉动作。
    func stopICTRLManually() async {
        guard !isStoppingICTRL else { return }
        cancelScheduledICTRLStop()
        let baseURL = settings.ictrl.baseURL
        guard case .paired = ictrlStatus else {
            let message: String
            switch ictrlStatus {
            case .runnerNotRunning:
                message = "iCTRL 服务当前未运行。"
            case .notPaired:
                message = "iCTRL 未配对，无法远程停止服务；请先在 iCTRL App 中停止，或完成配对后再试。"
            default:
                message = "请先连接并配对 iCTRL 后再停止服务。"
            }
            pairingMessage = message
            setStatusMessage(message, style: .warning)
            return
        }
        isStoppingICTRL = true
        defer { isStoppingICTRL = false }
        if let reporter = container.executor as? InFlightActionReporting, reporter.isActionInFlight {
            let detail = reporter.inFlightAction?.description ?? "上一动作"
            recordAuditEvent(TaskAuditEvent(type: TaskAuditEventType.ictrlWaitAction, payload: [
                "reason": .string("manual_stop"),
                "action": .string(detail),
                "timeoutMs": .int(Self.ictrlStopWaitActionTimeoutMs)
            ]))
            let idle = await reporter.waitForInFlightAction(timeoutMs: Self.ictrlStopWaitActionTimeoutMs)
            recordAuditEvent(TaskAuditEvent(type: TaskAuditEventType.ictrlWaitAction, payload: [
                "reason": .string("manual_stop"),
                "idle": .bool(idle)
            ]))
        }
        do {
            _ = try await ictrlClient.call(baseURL: baseURL, method: "config", params: ["stop_server": true])
            markICTRLStopped(message: "已停止 iCTRL 服务")
            pairingMessage = "已停止 iCTRL 服务"
            recordAuditEvent(TaskAuditEvent(type: TaskAuditEventType.ictrlStop, payload: ["reason": .string("manual")]))
        } catch {
            let message = "停止 iCTRL 服务失败：\(Self.describeVoiceError(error))"
            pairingMessage = message
            setStatusMessage(message, style: .error)
        }
    }

    /// 标记 iCTRL 服务已停止（本地状态同步；下一次探测以服务端为准）。
    private func markICTRLStopped(message: String) {
        ictrlStatus = .runnerNotRunning(message)
        hasCheckedConnection = true
        pairingStatus = nil
        ictrlLaunchGuidance = nil
        if let previous = autoLaunchStatusMessage, statusMessage == previous {
            statusMessage = nil
        }
        autoLaunchStatusMessage = nil
        syncLiveActivity()
    }

    /// 取消已排队的语音关闭停服（新任务/重新开启语音/手动启动时撤销最后一次停服意图）。
    private func cancelScheduledICTRLStop() {
        pendingICTRLStopAfterTask = false
        ictrlStopTask?.cancel()
        ictrlStopTask = nil
        ictrlIntentToken = UUID()
    }

    /// 关闭语音后停服：防抖（默认 0.45s）合并多次启停；期间重新开语音/开始任务/仍有任务在跑则取消；
    /// 发 stop_server 前等待在途动作结束（有上限）；失败仍只给非阻塞提示。
    private func scheduleStopICTRLAfterVoiceStop() {
        ictrlStopTask?.cancel()
        ictrlStopTask = nil
        let baseURL = settings.ictrl.baseURL
        guard case .paired = ictrlStatus else {
            // 未配对无法通过 RPC 停止服务：忽略，不阻塞语音关闭。
            return
        }
        if isRunning || taskPreparationTask != nil {
            pendingICTRLStopAfterTask = true
            return
        }
        let intentToken = ictrlIntentToken
        let debounce = max(0, Self.ictrlStopDebounce)
        ictrlStopTask = Task { [weak self] in
            guard let self else { return }
            if debounce > 0 {
                do {
                    try await Task.sleep(nanoseconds: UInt64(debounce * 1_000_000_000))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }
            guard self.ictrlIntentToken == intentToken,
                  !self.isRunning,
                  self.taskPreparationTask == nil,
                  !self.isVoiceSessionBeingEnabledForICTRL else { return }

            if let reporter = self.container.executor as? InFlightActionReporting,
               reporter.isActionInFlight {
                let detail = reporter.inFlightAction?.description ?? "上一动作"
                self.recordAuditEvent(TaskAuditEvent(type: TaskAuditEventType.ictrlWaitAction, payload: [
                    "reason": .string("voice_stop"),
                    "action": .string(detail),
                    "timeoutMs": .int(Self.ictrlStopWaitActionTimeoutMs)
                ]))
                let idle = await reporter.waitForInFlightAction(timeoutMs: Self.ictrlStopWaitActionTimeoutMs)
                self.recordAuditEvent(TaskAuditEvent(type: TaskAuditEventType.ictrlWaitAction, payload: [
                    "reason": .string("voice_stop"),
                    "idle": .bool(idle)
                ]))
                guard !Task.isCancelled else { return }
                guard self.ictrlIntentToken == intentToken,
                      !self.isRunning,
                      self.taskPreparationTask == nil,
                      !self.isVoiceSessionBeingEnabledForICTRL else { return }
            }
            do {
                _ = try await self.ictrlClient.call(baseURL: baseURL, method: "config", params: ["stop_server": true])
                guard !Task.isCancelled, self.ictrlIntentToken == intentToken else { return }
                self.markICTRLStopped(message: "已停止 iCTRL 服务")
                self.recordAuditEvent(TaskAuditEvent(type: TaskAuditEventType.ictrlStop, payload: [
                    "reason": .string("voice_stop")
                ]))
            } catch {
                guard !Task.isCancelled else { return }
                // 关闭语音已经完成：失败仅以非阻塞提示说明，不切换语音球失败态。
                let detail = Self.describeVoiceError(error)
                self.setStatusMessage(
                    "已关闭语音，但停止 iCTRL 服务失败：\(detail)（可在侧边栏手动停止）",
                    style: .warning
                )
            }
        }
    }

    /// 是否正在开启语音（开启过程会取消排队中的停服）。
    private var isVoiceSessionBeingEnabledForICTRL: Bool {
        isVoiceEnabled && (isStartingVoice || isLiveListening || isRecordingVoice || isTranscribing)
    }

    /// 若关闭语音时任务正在运行：等任务停止事件收尾后再关闭 iCTRL 服务。
    private func flushPendingICTRLStopIfNeeded() {
        guard pendingICTRLStopAfterTask else { return }
        guard !isRunning, taskPreparationTask == nil else { return }
        pendingICTRLStopAfterTask = false
        guard settings.autoLaunchICTRLEnabled else { return }
        scheduleStopICTRLAfterVoiceStop()
    }

    /// 发起 iCTRL 配对：等待用户在 iPhone 的 iCTRL 通知中点击允许。
    func pairDevice() async {
        guard !isPairing else { return }
        isPairing = true
        pairingMessage = "等待在 iPhone 的 iCTRL 通知中点击允许…"
        let baseURL = settings.ictrl.baseURL
        do {
            _ = try await ictrlClient.pair(baseURL: baseURL, clientName: Self.defaultClientName)
            pairingMessage = "配对成功"
            statusMessage = nil
            isCheckingConnection = false
            await loadStatus()
        } catch let error as AutomationError {
            let message = error.errorDescription ?? "配对失败"
            pairingMessage = message
            statusMessage = message
            statusMessageStyle = .error
        } catch {
            let message = "配对失败：\(error.localizedDescription)"
            pairingMessage = message
            statusMessage = message
            statusMessageStyle = .error
        }
        isPairing = false
    }

    /// 解除配对（本地密钥清除），随后刷新状态。
    func unpairDevice() async {
        let baseURL = settings.ictrl.baseURL
        await ictrlClient.clearPairing(baseURL: baseURL)
        pairingMessage = "已解除配对"
        isCheckingConnection = false
        await loadStatus()
    }

    /// 关闭顶部横幅。
    func dismissStatusMessage() {
        statusMessage = nil
    }

    // MARK: - 任务

    /// 开始任务：校验输入与模型配置 → 清空上一轮 → 确保保活 → 确保 iCTRL 就绪后启动 brain 并消费事件流。
    func startTask() {
        let goal = taskInput.trimmingCharacters(in: .whitespacesAndNewlines)
        startTask(goal: goal, origin: .manual)
    }

    private func startTask(goal: String, origin: TaskOrigin, confirmedPayment: Bool = false) {
        let isPartialInstant = origin == .partialInstant
        guard !goal.isEmpty else {
            if !isPartialInstant {
                setStatusMessage("请输入任务内容", style: .warning)
            }
            return
        }
        guard settings.llm.isConfigured else {
            if !isPartialInstant {
                setStatusMessage("请先在设置中配置模型 Base URL 与 Model", style: .error)
            }
            return
        }
        if isTranscribing || isStartingRecording {
            if !isPartialInstant {
                setStatusMessage("正在识别语音，请稍候再开始任务", style: .warning)
            }
            return
        }
        // 新任务需要 iCTRL 运行：取消排队中的停服，并递增意图代次使旧的防抖停服失效。
        cancelScheduledICTRLStop()
        // 上一轮任务仍在运行（如语音 barge-in 新指令、或运行中再次开始）：旧记录按「已停止」收尾到历史。
        if let oldRecordID = activeTaskRecordID {
            if let inFlight = inFlightActionDescriptionForAudit() {
                recordAuditEvent(forRecordID: oldRecordID, event: TaskAuditEvent(
                    type: TaskAuditEventType.taskBargeIn,
                    name: "new_task_started",
                    payload: [
                        "in_flight_action": .string(inFlight),
                        "discarded": .bool(true)
                    ]
                ))
                recordAuditEvent(forRecordID: oldRecordID, event: TaskAuditEvent(
                    type: TaskAuditEventType.actionCancelled,
                    payload: [
                        "reason": .string("barge_in"),
                        "action": .string(inFlight),
                        "discarded": .bool(true)
                    ]
                ))
            } else {
                recordAuditEvent(forRecordID: oldRecordID, event: TaskAuditEvent(
                    type: TaskAuditEventType.taskBargeIn,
                    name: "new_task_started"
                ))
            }
            finishHistoryRecord(outcome: .stopped, message: "被新指令中断")
        }
        // 实时监听中开始任务：保持识别继续运行（不关麦克风会话、也不新开）：
        // 任务期间只静默识别——中间结果不写入界面，新收尾的一句作为新指令中止当前任务（barge-in，
        // 见 handleLiveSpeechEvent）；任务结束后（即使 App 在后台）无需重新开麦即可继续听下一轮。
        if isLiveListening, isRecordingVoice, isLiveVoiceMode, settings.asr.enabled, !liveAutoPaused {
            liveBaseInput = ""
            liveCommittedText = ""
        } else if isPartialInstant {
            // partial 抢先执行只在持续监听的空闲态触发。
            return
        } else {
            cancelRecordingIfNeeded()
        }
        if !isPartialInstant {
            // 新任务会取代正在进行的 partial 快模型试探与上一句的抢先执行记录。
            cancelPartialSpeculation()
            resetLivePartialUtteranceState(clearPreempt: true)
        } else {
            cancelPendingPartialInstantPreempt(recordAudit: false, reason: "triggered")
        }
        // 取消上一任务的 iCTRL 准备（旧任务不得继续启动）。
        cancelTaskPreparation()
        clearLiveActivityTerminalHold()

        // 丢弃旧任务的事件消费。
        eventTask?.cancel()
        eventTask = nil

        steps.removeAll()
        caption = ""
        latestScreenshot = nil
        statusMessage = nil
        currentGoal = goal
        phase = .working(detail: String(goal.prefix(32)))
        isRunning = true
        currentTaskOrigin = origin
        if isPartialInstant {
            livePartialPreemptInstantFailed = false
        }
        taskInput = ""
        pendingVerificationRefs.removeAll()
        // 跨任务记忆边界：新任务不沿用上一任务的截图与结算页上下文（保留跨任务文本供延续）。
        brain.memory.beginNewTask(goal: goal)
        beginHistoryRecord(goal: goal)
        appendStep(StepLogEntry(step: 0, kind: .user, text: goal))
        recordAuditEvent(TaskAuditEvent(
            type: TaskAuditEventType.taskStart,
            payload: [
                "origin": .string(Self.originName(origin)),
                "confirmedPayment": .bool(confirmedPayment),
                "goalChars": .int(goal.count)
            ]
        ))
        // 新任务开始：之前助手询问支付确认的上下文不再延续（除非本任务本身就是明确确认句）。
        pendingPaymentConfirmationPrompt = false
        pendingPaymentPromptText = nil

        if isLiveListening || isRecordingVoice {
            // 实时监听/录音占用音频会话并负责后台存活，不启动静音保活（避免切走音频会话）。
        } else if settings.keepAliveEnabled {
            ensureKeepAlive()
        } else if audioKeeper.isRunning {
            audioKeeper.stop()
        }

        let shouldAutoLaunchICTRL = settings.autoLaunchICTRLEnabled
            && currentScenePhase == .active
            && !isAppBackgrounded
        let cachedPaired: Bool = {
            if hasCheckedConnection, case .paired = ictrlStatus { return true }
            return false
        }()
        isPreparingTaskICTRL = shouldAutoLaunchICTRL && !cachedPaired

        // 仅探测模式（自动拉起关闭/后台）：保持旧行为，已在缓存中确认不可达/未配对时给可见提示，
        // 但仍允许 brain 运行（截图错误会反馈到界面）；首次探测不主动打断旧测试的静默语义。
        if !shouldAutoLaunchICTRL, hasCheckedConnection {
            switch ictrlStatus {
            case .runnerNotRunning:
                setStatusMessage("提示：iCTRL 引擎未启动，任务可能无法截图或执行动作，请检查设置。", style: .warning)
            case .notPaired:
                setStatusMessage("提示：iCTRL 尚未配对，任务可能无法截图或执行动作，请先到设置配对。", style: .warning)
            case .paired:
                break
            }
        }

        let runID = UUID()
        currentRunID = runID
        let preparationToken = UUID()
        taskPreparationToken = preparationToken
        let baseURL = settings.ictrl.baseURL
        taskPreparationTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.ictrlLauncher.ensureRunning(baseURL: baseURL, autoLaunch: shouldAutoLaunchICTRL)
            await self.finishTaskPreparation(
                token: preparationToken,
                runID: runID,
                outcome: outcome,
                goal: goal,
                confirmedPayment: confirmedPayment,
                shouldAutoLaunch: shouldAutoLaunchICTRL
            )
        }
        syncLiveActivity()
    }

    private static func originName(_ origin: TaskOrigin) -> String {
        switch origin {
        case .manual: return "manual"
        case .liveFinal: return "liveFinal"
        case .partialInstant: return "partialInstant"
        }
    }

    private static func connectionStatusKind(_ status: ICTRLConnectionStatus) -> String {
        switch status {
        case .paired: return "paired"
        case .notPaired: return "notPaired"
        case .runnerNotRunning: return "runnerNotRunning"
        }
    }

    /// 取消正在进行的任务启动前 iCTRL 准备（stop / 新任务 / 清空会话）。
    private func cancelTaskPreparation() {
        taskPreparationTask?.cancel()
        taskPreparationTask = nil
        taskPreparationToken = UUID()
        isPreparingTaskICTRL = false
    }

    /// iCTRL 准备结束：就绪后启动 brain；失败/超时给出清晰引导并收尾为 failed，不进入 0.04s 截图失败。
    private func finishTaskPreparation(token: UUID,
                                       runID: UUID,
                                       outcome: ICTRLLaunchOutcome,
                                       goal: String,
                                       confirmedPayment: Bool,
                                       shouldAutoLaunch: Bool) async {
        guard taskPreparationToken == token, currentRunID == runID else { return }
        taskPreparationTask = nil
        isPreparingTaskICTRL = false
        guard isRunning else { return }
        await applyLaunchOutcome(outcome)
        guard taskPreparationToken == token, currentRunID == runID, isRunning else { return }
        switch outcome {
        case .ready(let status, let launched):
            recordAuditEvent(TaskAuditEvent(type: TaskAuditEventType.ictrlReady, payload: [
                "launched": .bool(launched),
                "status": .string(Self.connectionStatusKind(status))
            ]))
            startBrainRun(goal: goal, runID: runID, confirmedPayment: confirmedPayment)
        case .failed(let status, let failure):
            let guidance = Self.guidance(for: failure)
            recordAuditEvent(TaskAuditEvent(type: TaskAuditEventType.ictrlLaunchFailed, payload: [
                "failure": .string(Self.launchFailureName(failure)),
                "status": .string(Self.connectionStatusKind(status))
            ]))
            failTaskBeforeBrainStart(message: guidance)
        case .notAttempted(let status):
            if shouldAutoLaunch {
                let guidance = Self.guidance(for: .timedOut)
                ictrlLaunchGuidance = guidance
                autoLaunchStatusMessage = guidance
                setStatusMessage(guidance, style: .error)
                recordAuditEvent(TaskAuditEvent(type: TaskAuditEventType.ictrlLaunchFailed, payload: [
                    "failure": .string("notAttempted"),
                    "status": .string(Self.connectionStatusKind(status))
                ]))
                failTaskBeforeBrainStart(message: guidance)
            } else {
                // 自动拉起关闭：探测结果只更新状态，继续由 brain 反馈真实错误（保持旧行为）。
                startBrainRun(goal: goal, runID: runID, confirmedPayment: confirmedPayment)
            }
        }
    }

    private static func launchFailureName(_ failure: ICTRLLaunchFailure) -> String {
        switch failure {
        case .notInstalled: return "notInstalled"
        case .launchFailed: return "launchFailed"
        case .timedOut: return "timedOut"
        }
    }

    /// 任务在启动 brain 前确定失败（如 iCTRL 无法拉起/超时）：清晰报错并收尾历史，环境就绪后可重试。
    private func failTaskBeforeBrainStart(message: String) {
        guard isRunning else { return }
        isRunning = false
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalMessage = trimmed.isEmpty ? "任务未能开始：iCTRL 服务不可用" : trimmed
        appendStep(StepLogEntry(step: steps.last?.step ?? 0, kind: .error, text: "任务未能开始：\(finalMessage)"))
        caption = finalMessage
        phase = .failed(message: finalMessage)
        finishHistoryRecord(outcome: .failed(message: finalMessage), message: finalMessage)
        beginLiveActivityTerminalHold()
        finishKeepAliveIfNeeded()
        resumeLiveListeningIfVoiceEnabled()
        flushPendingICTRLStopIfNeeded()
        syncLiveActivity()
    }

    /// 真正启动 brain 并消费事件流（iCTRL 就绪后调用）。
    private func startBrainRun(goal: String, runID: UUID, confirmedPayment: Bool) {
        guard currentRunID == runID, isRunning else { return }
        if caption == "正在启动 iCTRL…" { caption = "" }
        let stream = brain.startTask(goal: goal, confirmedPayment: confirmedPayment)
        eventTask?.cancel()
        eventTask = Task { [weak self] in
            for await event in stream {
                if Task.isCancelled { break }
                guard let self, self.currentRunID == runID else { continue }
                self.handle(event)
            }
            guard let self, self.currentRunID == runID else { return }
            self.handleStreamEnded(runID: runID)
        }
    }

    /// 用于审计/步骤记录的当前在途动作描述（优先执行桥真实在途 RPC，其次 brain 正在执行的动作）。
    private func inFlightActionDescriptionForAudit() -> String? {
        if let reporter = container.executor as? InFlightActionReporting,
           let info = reporter.inFlightAction {
            return info.description
        }
        if let raw = brain.inFlightActionDescription, !raw.isEmpty {
            return raw
        }
        return nil
    }

    /// 停止当前任务。立即在字幕显示「正在停止…」，随后由 `.stopped` 事件收尾为「已停止」；
    /// 在途动作显式记录为取消/丢弃结果（iCTRL 端动作不可取消，结果不再被消费）。
    func stopTask() {
        let wasPreparing = taskPreparationTask != nil
        let inFlightAction = inFlightActionDescriptionForAudit()
        let wasRunning = isRunning
        cancelTaskPreparation()
        cancelPartialSpeculation()
        cancelPendingPartialInstantPreempt(recordAudit: false, reason: "stopped")
        pendingLiveFinalGoal = nil
        pendingLiveFinalConfirmedPayment = false
        brain.stop()
        if wasRunning {
            caption = "正在停止…"
            if let inFlightAction {
                appendStep(StepLogEntry(
                    step: steps.last?.step ?? 0,
                    kind: .info,
                    text: "取消/丢弃在途动作：\(inFlightAction)（iCTRL 端动作不可取消，结果不再被消费）"
                ))
                recordAuditEvent(TaskAuditEvent(
                    type: TaskAuditEventType.actionCancelled,
                    payload: [
                        "reason": .string("user_stop"),
                        "action": .string(inFlightAction),
                        "discarded": .bool(true)
                    ]
                ))
            }
            appendStep(StepLogEntry(step: steps.last?.step ?? 0, kind: .info, text: "已请求停止任务"))
        }
        // 兜底：若事件流已结束（例如流在 stop 前自然结束），及时复位界面运行状态。
        if !brain.isRunning {
            if wasPreparing {
                currentRunID = UUID()
                finalizeStoppedTaskWithoutBrain()
            } else {
                scheduleStopFallback()
            }
        }
        syncLiveActivity()
    }

    /// 任务在 iCTRL 准备阶段被停止（brain 尚未启动）：直接收尾为已停止。
    private func finalizeStoppedTaskWithoutBrain() {
        isRunning = false
        phase = .stopped
        if caption.isEmpty || caption == "正在停止…" || caption == "正在启动 iCTRL…" {
            caption = "已停止"
        }
        if activeTaskRecordID != nil {
            finishHistoryRecord(outcome: .stopped, message: "已停止")
        }
        beginLiveActivityTerminalHold()
        finishKeepAliveIfNeeded()
        resumeLiveListeningIfVoiceEnabled()
        flushPendingICTRLStopIfNeeded()
        syncLiveActivity()
    }

    /// 清空会话：停止任务并清空记忆与界面上的步骤 / 字幕 / 截图 / 提示（历史记录保留）。
    func clearSession() {
        if activeTaskRecordID != nil {
            finishHistoryRecord(outcome: .stopped, message: "会话已清空")
        }
        cancelTaskPreparation()
        cancelRecordingIfNeeded()
        cancelPartialSpeculation()
        resetLivePartialUtteranceState(clearPreempt: true)
        cancelPendingPartialInstantPreempt(recordAudit: false, reason: "cleared")
        eventTask?.cancel()
        eventTask = nil
        currentRunID = UUID()
        brain.clearSession()
        pendingAuditEvents.removeAll()
        pendingVerificationRefs.removeAll()
        pendingPaymentConfirmationPrompt = false
        pendingPaymentPromptText = nil
        lastPartialEventAt = nil
        steps.removeAll()
        caption = ""
        latestScreenshot = nil
        statusMessage = nil
        taskInput = ""
        phase = .idle
        isRunning = false
        currentGoal = ""
        clearLiveActivityTerminalHold()
        syncLiveActivity()
        resumeLiveListeningIfVoiceEnabled()
    }

    /// 处理灵动岛「停止任务」按钮请求：仅在任务运行中生效。
    /// 同一进程里可能存在多个 `AppModel`（例如单测宿主），未在跑任务的实例不消费信号，留给真正在跑任务的实例。
    private func handleLiveActivityStopRequest() {
        guard isRunning else { return }
        guard LiveActivityStopSignal.consumePendingStop() else { return }
        stopTask()
    }

    /// 任务执行期间实时监听识别到新的一句（barge-in）：
    /// - 开启「识别到后立即开始任务」（默认）时：立即中止当前任务（停止旧循环、取消在途模型请求，
    ///   旧任务后续事件全部丢弃），以新文本为目标开始新任务；
    /// - 关闭时：只把新文本追加到任务输入框，等当前任务结束后手动开始。
    private func handleLiveInstructionWhileRunning(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if settings.asr.autoStartTask && !isTranscribing && !isStartingRecording {
            let verdict = evaluateVoiceIntentForExecution(text: trimmed)
            switch verdict {
            case .requireExplicitPaymentConfirmation(let prompt):
                presentPaymentConfirmationReprompt(prompt, textForInput: trimmed)
                return
            case .start(let confirmPayment):
                liveBaseInput = ""
                liveCommittedText = ""
                taskInput = trimmed
                statusMessage = nil
                startTask(goal: trimmed, origin: .liveFinal, confirmedPayment: confirmPayment)
            }
        } else {
            appendTranscriptToInput(trimmed)
            liveBaseInput = taskInput.trimmingCharacters(in: .whitespacesAndNewlines)
            liveCommittedText = ""
        }
    }

    // MARK: - 语音输入（实时监听 / 录音 → ASR → 任务输入框）

    /// 主页语音球点击：切换语音开关。
    /// - 关闭 → 开启：先探测 iCTRL（开启自动启停时未运行则在前台打开 `ictrl://start` 并等待就绪，
    ///   期间显示「正在启动 iCTRL…」）；就绪后开启持续语音监听（iOS 自带识别）或云端录音；
    ///   若语音识别尚未启用会自动启用；任务运行中点击则开启监听以支持新指令打断（barge-in）。
    /// - 开启 → 关闭：立即停止监听/录音，若任务仍在运行先停止任务，再同步关闭 iCTRL 服务
    ///   （已配对时 RPC `config{stop_server:true}`，失败/未配对不阻塞 UI）；球体回到静止待命。
    func toggleVoiceOrb() {
        if isVoiceEnabled || isStartingVoice || isStartingRecording || isRecordingVoice || isLiveListening || isTranscribing {
            stopVoiceFromOrb()
        } else {
            startVoiceFromOrb()
        }
    }

    /// 语音球开启语音（语音关闭时触发）：先检测并拉起 iCTRL，再开始聆听/录音。
    func startVoiceFromOrb() {
        guard !isTranscribing, !isStartingRecording, !isRecordingVoice, !isLiveListening, !isStartingVoice else { return }
        if isRunning && !isLiveVoiceMode {
            setStatusMessage("任务运行中仅支持 iOS 自带实时语音监听，请先在侧边栏切换识别方式", style: .warning)
            return
        }
        liveAutoPaused = false
        // 用户重新开启语音：取消之前排队中的关闭 iCTRL 请求并递增意图代次。
        cancelScheduledICTRLStop()
        isVoiceEnabled = true
        statusMessage = nil
        let shouldAutoLaunch = settings.autoLaunchICTRLEnabled && currentScenePhase == .active && !isAppBackgrounded
        if shouldAutoLaunch {
            // 在自动启用 ASR / saveSettings 之前标记，避免触发自动恢复监听绕过 iCTRL 启动流程。
            isStartingVoice = true
        }
        // 用户明确点了语音球：语音识别尚未启用时自动开启，避免还要先去侧边栏打开。
        if !settings.asr.enabled {
            var updated = settings
            updated.asr.enabled = true
            if !isLiveVoiceMode,
               updated.asr.language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                updated.asr.language = "zh-CN"
            }
            saveSettings(updated)
        }
        if shouldAutoLaunch {
            beginVoiceICTRLPreparation()
        } else {
            beginVoiceListeningOrRecording()
        }
    }

    /// 检测并拉起 iCTRL；就绪后开始聆听/录音，失败则显示引导并保持语音关闭。
    private func beginVoiceICTRLPreparation() {
        isStartingVoice = true
        voiceStartTask?.cancel()
        let token = UUID()
        voiceStartToken = token
        let baseURL = settings.ictrl.baseURL
        voiceStartTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.ictrlLauncher.ensureRunning(baseURL: baseURL, autoLaunch: true)
            guard !Task.isCancelled, self.voiceStartToken == token else { return }
            self.isStartingVoice = false
            self.voiceStartTask = nil
            await self.applyLaunchOutcome(outcome)
            guard self.voiceStartToken == token, self.isVoiceEnabled else { return }
            switch outcome {
            case .ready:
                self.beginVoiceListeningOrRecording()
            case .failed, .notAttempted:
                // 拉起失败 / 超时 / 未安装：引导已写入可见错误，不启动监听。
                self.isVoiceEnabled = false
                self.liveAutoPaused = true
                self.syncLiveActivity()
            }
        }
    }

    /// 取消进行中的 iCTRL 启动（用户再次点击语音球关闭）。
    private func cancelVoiceICTRLPreparation() {
        voiceStartTask?.cancel()
        voiceStartTask = nil
        voiceStartToken = UUID()
        isStartingVoice = false
    }

    /// iCTRL 已就绪后启动实际语音采集。
    private func beginVoiceListeningOrRecording() {
        guard isVoiceEnabled, !isStartingVoice else { return }
        if isLiveVoiceMode {
            Task { [weak self] in
                await self?.startLiveListening(auto: false, allowDuringTask: true)
            }
        } else {
            guard !isRunning else { return }
            cloudVoiceStartedFromOrb = true
            Task { [weak self] in
                await self?.startRecording()
            }
        }
    }

    /// 语音球关闭语音：取消启动/监听/录音，语音开关关闭；
    /// 若任务仍在运行，先停止任务（任务停止后再关闭 iCTRL 服务）；否则立即同步关闭 iCTRL。
    /// 任务已正常完成/停止时，关闭语音后语音球回到静止待命；任务失败保留失败状态直至下一次操作（错误可见）。
    func stopVoiceFromOrb() {
        cancelVoiceICTRLPreparation()
        isVoiceEnabled = false
        liveAutoPaused = true
        cloudVoiceStartedFromOrb = false
        if isRunning {
            // 按现有停止任务逻辑先停止任务；iCTRL 关闭等 `.stopped` 事件收尾后由 flushPendingICTRLStopIfNeeded 触发。
            pendingICTRLStopAfterTask = settings.autoLaunchICTRLEnabled
            stopTask()
        }
        if isLiveListening || (isStartingRecording && isLiveVoiceMode) || (isTranscribing && isLiveVoiceMode && !isRecordingVoice) {
            cancelLiveListening(revertPartial: false)
        }
        if isRecordingVoice || (isStartingRecording && !isLiveVoiceMode) {
            cancelRecordingIfNeeded()
        }
        if !isLiveVoiceMode && isTranscribing {
            // 云端转写无法中途取消：等结果写回内部识别缓冲，语音开关保持关闭。
        }
        if !isRunning {
            clearLiveActivityTerminalHold()
            switch phase {
            case .completed, .stopped:
                phase = .idle
            case .idle, .working, .reflecting, .failed:
                break
            }
            if settings.autoLaunchICTRLEnabled && !pendingICTRLStopAfterTask {
                scheduleStopICTRLAfterVoiceStop()
            }
        }
        syncLiveActivity()
    }

    /// 麦克风按钮动作（兼容旧入口）：
    /// - iOS 自带识别：点一下开始实时监听（持续监听、说完自动续听），再点一下结束当前这句并暂停监听；
    /// - OpenAI 兼容服务：点一下开始录音，再点一下结束并转写。
    func toggleRecording() {
        guard !isTranscribing, !isStartingRecording, !isRunning else { return }
        if isRecordingVoice {
            isVoiceEnabled = false
            if isLiveListening {
                finishLiveListening()
            } else {
                Task { [weak self] in
                    await self?.stopRecordingAndTranscribe()
                }
            }
        } else {
            liveAutoPaused = false
            isVoiceEnabled = true
            if isLiveVoiceMode {
                Task { [weak self] in
                    await self?.startLiveListening(auto: false)
                }
            } else {
                Task { [weak self] in
                    await self?.startRecording()
                }
            }
        }
    }

    /// 应用回到前台 / 设置变更 / 任务结束 / 清空会话后调用：
    /// 仅当语音球开关处于开启状态时，才在空闲、前台、已启用 iOS 自带识别的情况下自动恢复持续监听。
    private func resumeLiveListeningIfVoiceEnabled() {
        guard isVoiceEnabled, !isStartingVoice else { return }
        ensureAutoLiveListening()
    }

    /// 若已启用「语音识别」且识别方式为 iOS 自带，并且当前空闲、语音球开关允许，则自动开启持续监听。
    /// 注意：App 启动时不会自动调用（初始语音球静止待命），由用户点语音球或显式调用（测试/旧入口）触发。
    /// App 在后台时不新开麦克风会话（iOS 限制），回到前台后自动恢复。
    func ensureAutoLiveListening() {
        guard settings.asr.enabled, isLiveVoiceMode, !liveAutoPaused else { return }
        guard !isRunning, !isVoiceBusy else { return }
        guard !isAppBackgrounded else { return }
        isVoiceEnabled = true
        Task { [weak self] in
            await self?.startLiveListening(auto: true)
        }
    }

    /// 开始实时监听（持续监听，每句结束自动续听）。
    /// `auto == true` 表示由自动恢复触发；`autoRetryCount` 用于冷启动音频会话未就绪时的单次延迟重试；
    /// `allowDuringTask == true` 允许任务运行中开启（语音球点击，支持 barge-in）。
    func startLiveListening(auto: Bool, autoRetryCount: Int = 0, allowDuringTask: Bool = false) async {
        guard !isRecordingVoice, !isStartingRecording, !isTranscribing else { return }
        if isRunning && !allowDuringTask { return }
        guard settings.asr.enabled else {
            if !auto { setStatusMessage("请先在设置中启用语音识别（ASR）", style: .warning) }
            return
        }
        guard settings.asr.isConfigured else {
            if !auto { setStatusMessage("请先在设置中配置语音识别（ASR）的 Base URL 与 Model", style: .error) }
            return
        }
        if auto && (liveAutoPaused || isAppBackgrounded) { return }
        if !auto { statusMessage = nil }
        isStartingRecording = true
        syncLiveActivity()
        // 聆听需要占用音频输入：先暂停静音保活，停止监听后按开关恢复。
        resumeKeepAliveAfterRecording = audioKeeper.isRunning
        if audioKeeper.isRunning {
            audioKeeper.stop()
        }
        let sessionID = UUID()
        liveSessionID = sessionID
        cancelPartialSpeculation()
        resetLivePartialUtteranceState(clearPreempt: true)
        liveBaseInput = taskInput.trimmingCharacters(in: .whitespacesAndNewlines)
        liveCommittedText = ""
        let language = settings.asr.language
        do {
            try await liveSpeech.start(language: language) { [weak self] event in
                guard let self, self.liveSessionID == sessionID else { return }
                self.handleLiveSpeechEvent(event)
            }
        } catch {
            guard liveSessionID == sessionID else { return }
            isStartingRecording = false
            isLiveListening = false
            isRecordingVoice = false
            isVoiceEnabled = false
            stopVoiceLevelMonitor()
            liveBaseInput = ""
            liveCommittedText = ""
            // 真机冷启动/从别的 App 切回瞬间，音频会话可能尚未就绪（CoreAudio 例如 2003329396）；
            // 自动监听时延迟 0.5s 重试一次，不急着弹错误并永久暂停。权限被拒等非瞬态错误不重试。
            if auto, autoRetryCount == 0, !Self.isNonRetryableLiveStartError(error) {
                restoreKeepAliveAfterRecording()
                syncLiveActivity()
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: Self.autoLiveStartRetryDelayNanos)
                    guard let self, self.liveSessionID == sessionID else { return }
                    guard self.settings.asr.enabled,
                          self.isLiveVoiceMode,
                          !self.liveAutoPaused,
                          !self.isAppBackgrounded,
                          !self.isRunning,
                          !self.isRecordingVoice,
                          !self.isStartingRecording,
                          !self.isTranscribing else { return }
                    await self.startLiveListening(auto: true, autoRetryCount: 1)
                }
                return
            }
            // 权限被拒/不可用等启动失败：暂停自动重试，避免反复弹窗；用户点语音球或重存设置后再试
            liveAutoPaused = true
            let message = "无法开始语音输入：\(Self.describeVoiceError(error))"
            setStatusMessage(message, style: .error)
            restoreKeepAliveAfterRecording()
            syncLiveActivity()
            return
        }
        guard liveSessionID == sessionID else {
            // 启动过程中被取消（切后台 / 清空会话 / 停止语音等）
            liveSpeech.cancel()
            stopVoiceLevelMonitor()
            return
        }
        isStartingRecording = false
        isRecordingVoice = true
        isLiveListening = true
        if audioKeeper.isRunning {
            audioKeeper.stop()
        }
        if !isRunning {
            caption = "正在聆听，随时说话（点麦克风暂停）…"
        }
        startVoiceLevelMonitor()
        syncLiveActivity()
    }

    /// 手动结束实时监听：等待当前这句话收尾成 final 后停止监听并恢复保活；用户手动暂停后不自动续听。
    func finishLiveListening() {
        guard isLiveListening, isRecordingVoice, !isTranscribing else { return }
        liveAutoPaused = true
        isVoiceEnabled = false
        isTranscribing = true
        // 用户手动暂停监听：放弃还没落地的 partial 试探，最终句只填入输入框。
        cancelPartialSpeculation()
        pendingLiveFinalGoal = nil
        caption = "正在结束语音输入…"
        stopVoiceLevelMonitor()
        syncLiveActivity()
        liveSpeech.finish()
    }

    private func handleLiveSpeechEvent(_ event: LiveSpeechEvent) {
        defer { syncLiveActivity() }
        switch event {
        case .partial(let text):
            guard isLiveListening else { return }
            recordASRAuditEvent(isFinal: false, text: text)
            // 任务执行中：识别保持运行但不把中间结果写进界面/灵动岛（避免打断任务字幕）；
            // 识别收尾的那一句（final）才作为新指令处理。
            if isRunning { return }
            // 用户继续说话了：立即结束「已完成」保持，灵动岛切回聆听并显示实时文本
            if liveActivityHoldUntil != nil { clearLiveActivityTerminalHold() }
            let candidate = Self.joinVoiceParts([liveBaseInput, liveCommittedText, text])
            taskInput = candidate
            caption = "正在聆听：\(text)"
            // 对齐 macOS：partial ASR 到达时就可抢先执行明确/安全的准备动作，不等最终句。
            maybePreemptOnPartial(candidate: candidate, rawPartial: text)
        case .final(let text):
            guard isLiveListening else { return }
            recordASRAuditEvent(isFinal: true, text: text)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if isRunning {
                // partial 即时抢先执行已覆盖同一句：不当作新指令重启，等它自己完成。
                if !trimmed.isEmpty, consumePartialPreemptForFinalIfMatches(trimmed) {
                    recordAuditEvent(TaskAuditEvent(
                        type: TaskAuditEventType.speculativePartial,
                        name: "preempt_deduped_by_final",
                        payload: ["context": .string("running_task")]
                    ))
                    return
                }
                // barge-in：任务执行中识别到新的一句 → 中止当前动作并开始新任务（或只填入输入框）
                handleLiveInstructionWhileRunning(text)
                return
            }
            if liveActivityHoldUntil != nil { clearLiveActivityTerminalHold() }
            if trimmed.isEmpty {
                taskInput = Self.joinVoiceParts([liveBaseInput, liveCommittedText])
                return
            }
            // partial 即时抢先执行已完成同一句：最终句只做去重，不重复启动/启动第二次。
            if consumePartialPreemptForFinalIfMatches(trimmed) {
                recordAuditEvent(TaskAuditEvent(
                    type: TaskAuditEventType.speculativePartial,
                    name: "preempt_deduped_by_final",
                    payload: ["context": .string("idle")]
                ))
                return
            }
            // 正在稳定窗口等待的 partial 即时抢先：final 到达直接走最终句（立即执行、只启动一次）。
            cancelPendingPartialInstantPreempt(recordAudit: true, reason: "final_arrived")
            // 新的一句：重置 partial 抢先执行/快模型试探计数（in-flight 试探单独等待落地）。
            resetLivePartialUtteranceState(clearPreempt: true)
            liveCommittedText = Self.joinVoiceParts([liveCommittedText, trimmed])
            taskInput = Self.joinVoiceParts([liveBaseInput, liveCommittedText])
            caption = "已识别：\(trimmed)"
            statusMessage = nil
            // 识别到一句就立即把它作为任务目标开始执行（像 macOS 端“说完就做”）；
            // 可在设置里关闭；手动点麦克风暂停监听（isTranscribing）时不触发。
            if settings.asr.autoStartTask && !isTranscribing {
                let goal = taskInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if !goal.isEmpty {
                    let verdict = evaluateVoiceIntentForExecution(text: trimmed)
                    switch verdict {
                    case .requireExplicitPaymentConfirmation(let prompt):
                        // 低置信度支付词 / 裸确认且上一轮在问支付：不直接开始敏感执行，先复述确认。
                        // 清空本轮被拦下的候选文本，避免用户下一句明确确认/新指令与之拼接。
                        cancelPartialSpeculation()
                        pendingLiveFinalGoal = nil
                        pendingLiveFinalConfirmedPayment = false
                        liveCommittedText = ""
                        taskInput = ""
                        presentPaymentConfirmationReprompt(prompt, textForInput: nil)
                        return
                    case .start(let confirmPayment):
                        if livePartialSpecInFlight {
                            // 正在进行的 partial 安全试探最多再等 0.6s 落地，再交给完整任务续上。
                            recordAuditEvent(TaskAuditEvent(
                                type: TaskAuditEventType.speculativePartial,
                                name: "final_wait",
                                payload: ["confirmPayment": .bool(confirmPayment)]
                            ))
                            pendingLiveFinalGoal = goal
                            pendingLiveFinalConfirmedPayment = confirmPayment
                            schedulePartialSpeculationTimeout()
                        } else {
                            startTask(goal: goal, origin: .liveFinal, confirmedPayment: confirmPayment)
                        }
                    }
                }
            }
        case .failed(let message):
            guard isLiveListening || isStartingRecording else { return }
            liveAutoPaused = true
            isVoiceEnabled = false
            cancelPartialSpeculation()
            resetLiveListeningState(revertPartial: false)
            setStatusMessage("语音识别失败：\(message)", style: .error)
            stopICTRLAfterVoiceStoppedUnexpectedly()
        case .ended:
            guard isLiveListening || isStartingRecording else { return }
            liveAutoPaused = true
            isVoiceEnabled = false
            cancelPartialSpeculation()
            resetLiveListeningState(revertPartial: false)
            stopICTRLAfterVoiceStoppedUnexpectedly()
        }
    }

    // MARK: - 语音审计 / 支付确认守卫

    /// 记录 ASR partial/final 审计事件：时间戳、脱敏文本摘要、字数、置信度、耗时/来源/触发原因。
    private func recordASRAuditEvent(isFinal: Bool, text: String) {
        let diag = liveSpeech.lastDiagnosticEvent
        let confidence = (isFinal ? liveSpeech.lastFinalConfidence : liveSpeech.lastPartialConfidence)
            ?? diag?.confidence?.average
        let summary = SpeechDiagnosticTracker.summarize(text, privacy: .default)
        var payload: [String: JSONValue] = [
            "textSummary": .string(summary),
            "textChars": .int(text.count),
            "source": .string(diag?.source ?? (isLiveVoiceMode ? "system" : "cloud")),
            "isFinal": .bool(isFinal)
        ]
        if let confidence { payload["confidence"] = .double(confidence) }
        if let diag {
            if let utteranceMs = diag.utteranceMs { payload["utteranceMs"] = .double(utteranceMs) }
            if let gapMs = diag.sincePreviousEventMs { payload["gapMs"] = .double(gapMs) }
            if let trigger = diag.trigger { payload["trigger"] = .string(trigger) }
            payload["onDevice"] = .bool(diag.requiresOnDeviceRecognition)
        } else if isFinal, let start = lastPartialEventAt {
            payload["utteranceMs"] = .double(max(0, Date().timeIntervalSince(start) * 1000))
        }
        if !isFinal {
            if lastPartialEventAt == nil { lastPartialEventAt = Date() }
        } else {
            lastPartialEventAt = nil
        }
        recordAuditEvent(TaskAuditEvent(
            type: isFinal ? TaskAuditEventType.asrFinal : TaskAuditEventType.asrPartial,
            payload: payload
        ))
    }

    private enum VoiceIntentVerdict {
        case start(confirmPayment: Bool)
        case requireExplicitPaymentConfirmation(prompt: String)
    }

    /// 结合 ASR 置信度与上一轮支付确认语境，判断该最终句能否直接开始执行：
    /// - 低置信度 + 支付/下单敏感词：先复述确认，不直接开始；
    /// - 裸确认（好/嗯/对/确认/去吧…）且上一轮在询问支付确认：即使置信度高也要求明确说「确认支付」；
    /// - 高置信度敏感词且是明确确认句：放行并标记一次性支付确认；
    /// - 普通高置信度指令（打开美团等）：正常放行。
    private func evaluateVoiceIntentForExecution(text: String) -> VoiceIntentVerdict {
        let diag = liveSpeech.lastDiagnosticEvent
        let confidence = liveSpeech.lastFinalConfidence ?? diag?.confidence?.average
        let decision = VoiceIntentGuard.evaluate(text: text, confidence: confidence, policy: .default)
        let isInstantNonPayment = InstantCommandMatcher.match(text) != nil
        let sensitive = decision.hasSensitiveKeyword && !isInstantNonPayment
        let lowConfidenceSensitive = sensitive && decision.isLowConfidence
        let bareInPaymentPrompt = decision.isBareConfirmation && pendingPaymentConfirmationPrompt
        let summary = SpeechDiagnosticTracker.summarize(text, privacy: .default)

        if lowConfidenceSensitive || bareInPaymentPrompt {
            let context: String
            if let existing = pendingPaymentPromptText, !existing.isEmpty {
                context = existing
            } else if let keyword = decision.matchedKeywords.first {
                context = "与「\(keyword)」相关的操作"
            } else {
                context = "刚才的「\(summary)」"
            }
            let prompt = "为避免误操作，请先确认：\(context)。如确实要执行，请完整说出「确认支付」或「立即支付」。"
            recordAuditEvent(TaskAuditEvent(
                type: TaskAuditEventType.paymentGuard,
                name: "requires_explicit_confirmation",
                payload: [
                    "textSummary": .string(summary),
                    "confidence": confidence.map { JSONValue.double($0) } ?? .null,
                    "reasons": .array(decision.reasons.map { .string($0.rawValue) }),
                    "matchedKeywords": .array(decision.matchedKeywords.map { .string($0) }),
                    "lowConfidenceSensitive": .bool(lowConfidenceSensitive),
                    "bareConfirmationInPaymentPrompt": .bool(bareInPaymentPrompt)
                ]
            ))
            return .requireExplicitPaymentConfirmation(prompt: prompt)
        }

        let explicitConfirmation = sensitive
            && !decision.isLowConfidence
            && PaymentGuard.goalExplicitlyConfirmsPayment(text)
        if explicitConfirmation {
            recordAuditEvent(TaskAuditEvent(
                type: TaskAuditEventType.paymentConfirm,
                name: "explicit_payment_confirmation",
                payload: [
                    "textSummary": .string(summary),
                    "confidence": confidence.map { JSONValue.double($0) } ?? .null,
                    "matchedKeywords": .array(decision.matchedKeywords.map { .string($0) })
                ]
            ))
        }
        return .start(confirmPayment: explicitConfirmation)
    }

    /// 需要明确确认时：展示复述确认文案（字幕 + 顶部提示），不开始任务、不把裸确认当支付授权。
    private func presentPaymentConfirmationReprompt(_ prompt: String, textForInput: String?) {
        if let textForInput { taskInput = textForInput }
        caption = prompt
        setStatusMessage(prompt, style: .warning)
        syncLiveActivity()
    }

    /// 根据助手输出更新「上一轮是否在询问支付/结算确认」语境（用于下一句裸确认复述）。
    private func updatePaymentPromptContext(fromAssistantText text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if Self.isPaymentConfirmationPrompt(trimmed) {
            pendingPaymentConfirmationPrompt = true
            pendingPaymentPromptText = String(trimmed.prefix(120))
        } else {
            pendingPaymentConfirmationPrompt = false
            pendingPaymentPromptText = nil
        }
    }

    /// 助手输出是否在向用户询问/要求确认支付或结算。
    private static func isPaymentConfirmationPrompt(_ text: String) -> Bool {
        let lowered = text.lowercased()
        let paymentWords = ["支付", "付款", "下单", "结算", "买单", "pay", "checkout", "order"]
        guard paymentWords.contains(where: { lowered.contains($0) }) else { return false }
        let confirmWords = ["确认", "是否", "要不要", "吗", "？", "?", "请确认", "明确"]
        return confirmWords.contains { lowered.contains($0) }
    }

    // MARK: - Partial 抢先执行（对齐 macOS early_action_on_partial）

    /// partial 文本到达时尝试抢先执行：
    /// 1) 明确的单步指令（打开 App / URL、回桌面、锁屏、等待）走零模型即时快路径，
    ///    但要求候选文本在稳定窗口内未变化/未继续增长（避免“打开美”→“打开美图秀秀”误启动）；
    /// 2) 其余文本达到字数阈值后，用快模型（关闭思考）输出一条安全、可逆的准备动作或 noop。
    private func maybePreemptOnPartial(candidate: String, rawPartial: String) {
        guard settings.asr.autoStartTask,
              settings.asr.earlyActionOnPartial,
              !isTranscribing,
              !isStartingRecording,
              settings.llm.isConfigured,
              brain.fastPathEnabled else { return }
        let goal = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else { return }

        let partialDiag = liveSpeech.lastDiagnosticEvent
        let partialConfidence = liveSpeech.lastPartialConfidence ?? partialDiag?.confidence?.average
        let intent = VoiceIntentGuard.evaluate(text: goal, confidence: partialConfidence, policy: .default)
        let instantCmd = InstantCommandMatcher.match(goal)

        if livePartialInstantPendingTask != nil {
            if let cmd = instantCmd {
                let signature = cmd.raw.lowercased()
                let normalizedGoal = Self.normalizeEarlyIntent(goal)
                let samePending = livePartialInstantPendingSignature == signature
                    && livePartialInstantPendingGoal.map(Self.normalizeEarlyIntent) == normalizedGoal
                if samePending {
                    // 同一候选重复到达：保持稳定计时，不重置也不重复排期。
                    return
                }
            }
            // 候选继续增长/改写：取消旧计时并按新候选重新评估。
            cancelPendingPartialInstantPreempt(recordAudit: true, reason: "candidate_changed")
            livePartialPreemptSignature = nil
            livePartialPreemptGoal = nil
        }

        // 1) 零模型即时快路径（同一句只触发一次；稳定窗口后触发）
        if livePartialPreemptSignature == nil, let cmd = instantCmd {
            if intent.hasSensitiveKeyword && intent.isLowConfidence {
                recordAuditEvent(TaskAuditEvent(
                    type: TaskAuditEventType.speculativePartial,
                    name: "skipped",
                    payload: [
                        "reason": .string("payment_low_confidence_partial"),
                        "candidateSummary": .string(SpeechDiagnosticTracker.summarize(goal, privacy: .default))
                    ]
                ))
                return
            }
            let signature = cmd.raw.lowercased()
            livePartialPreemptSignature = signature
            livePartialPreemptGoal = goal
            livePartialPreemptCompletedAt = nil
            livePartialPreemptSummary = nil
            cancelPartialSpeculation()
            resetLivePartialUtteranceState(clearPreempt: false)
            schedulePartialInstantPreempt(goal: goal, signature: signature)
            return
        }
        // 本句已抢先执行过（或正在执行/等待稳定）：等待最终句衔接，不再叠加其它猜测动作。
        guard livePartialPreemptSignature == nil, livePartialInstantPendingTask == nil else { return }

        if intent.hasSensitiveKeyword && intent.isLowConfidence {
            recordAuditEvent(TaskAuditEvent(
                type: TaskAuditEventType.speculativePartial,
                name: "skipped",
                payload: [
                    "reason": .string("payment_low_confidence_partial"),
                    "candidateSummary": .string(SpeechDiagnosticTracker.summarize(goal, privacy: .default))
                ]
            ))
            return
        }

        // 2) 快模型安全试探（一条安全动作 / noop）
        maybeStartPartialSpeculation(candidate: goal, rawPartial: rawPartial)
    }

    /// 稳定窗口计时：候选文本在 `partialInstantStabilityWindow` 内未变化/未继续增长才启动即时任务。
    private func schedulePartialInstantPreempt(goal: String, signature: String) {
        let token = UUID()
        livePartialInstantPendingToken = token
        livePartialInstantPendingGoal = goal
        livePartialInstantPendingSignature = signature
        let window = max(0, Self.partialInstantStabilityWindow)
        recordAuditEvent(TaskAuditEvent(
            type: TaskAuditEventType.speculativePartial,
            name: "partial_instant_scheduled",
            payload: [
                "candidateSummary": .string(SpeechDiagnosticTracker.summarize(goal, privacy: .default)),
                "signature": .string(signature),
                "windowMs": .double(window * 1000)
            ]
        ))
        livePartialInstantPendingTask = Task { [weak self] in
            guard let self else { return }
            if window > 0 {
                do {
                    try await Task.sleep(nanoseconds: UInt64(window * 1_000_000_000))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, self.livePartialInstantPendingToken == token else { return }
            self.livePartialInstantPendingTask = nil
            self.livePartialInstantPendingGoal = nil
            self.livePartialInstantPendingSignature = nil
            guard self.isLiveListening,
                  !self.isRunning,
                  !self.isTranscribing,
                  !self.isStartingRecording,
                  self.livePartialPreemptSignature == signature else { return }
            self.recordAuditEvent(TaskAuditEvent(
                type: TaskAuditEventType.speculativePartial,
                name: "partial_instant_triggered",
                payload: [
                    "candidateSummary": .string(SpeechDiagnosticTracker.summarize(goal, privacy: .default)),
                    "signature": .string(signature)
                ]
            ))
            self.startTask(goal: goal, origin: .partialInstant)
        }
    }

    /// 取消稳定窗口中待触发的 partial 即时抢先；`recordAudit` 为 true 时记录审计事件。
    private func cancelPendingPartialInstantPreempt(recordAudit: Bool, reason: String) {
        let hasPending = livePartialInstantPendingTask != nil || livePartialInstantPendingSignature != nil
        let pendingGoal = livePartialInstantPendingGoal
        let pendingSignature = livePartialInstantPendingSignature
        livePartialInstantPendingTask?.cancel()
        livePartialInstantPendingTask = nil
        livePartialInstantPendingToken = UUID()
        livePartialInstantPendingGoal = nil
        livePartialInstantPendingSignature = nil
        guard recordAudit, hasPending else { return }
        recordAuditEvent(TaskAuditEvent(
            type: TaskAuditEventType.speculativePartial,
            name: "partial_instant_cancelled",
            payload: [
                "reason": .string(reason),
                "candidateSummary": .string(SpeechDiagnosticTracker.summarize(pendingGoal ?? "", privacy: .default)),
                "signature": .string(pendingSignature ?? "")
            ]
        ))
    }

    private func maybeStartPartialSpeculation(candidate: String, rawPartial: String) {
        let compact = rawPartial.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimSet = CharacterSet(charactersIn: "。，！？,.!?…~～、 ")
        let cleaned = compact.trimmingCharacters(in: trimSet)
        guard !cleaned.isEmpty else { return }
        guard !Self.isIncompletePartialPrefix(compact) else { return }
        guard livePartialEarlyAttempts < Self.earlyPartialMaxAttempts else { return }
        let minChars = livePartialEarlyAttempts == 0
            ? Self.earlyPartialFirstMinChars
            : Self.earlyPartialNextMinChars
        guard cleaned.count >= minChars else { return }
        if livePartialEarlyAttempts > 0 {
            guard cleaned.count - livePartialLastAttemptLength >= Self.earlyPartialIncrementChars else { return }
        }
        if livePartialSpecInFlight {
            // 对齐 macOS：上一次试探还在跑时不阻塞中间结果，等它结束后处理最新 partial。
            livePartialSpecPendingCandidate = candidate
            livePartialSpecPendingRaw = rawPartial
            return
        }

        livePartialEarlyAttempts += 1
        livePartialLastAttemptLength = cleaned.count
        livePartialSpecInFlightAttempt = livePartialEarlyAttempts
        livePartialSpecStartedAt = Date()
        recordAuditEvent(TaskAuditEvent(
            type: TaskAuditEventType.speculativePartial,
            name: "attempt",
            payload: [
                "attempt": .int(livePartialEarlyAttempts),
                "candidateSummary": .string(SpeechDiagnosticTracker.summarize(candidate, privacy: .default)),
                "candidateChars": .int(candidate.count),
                "rawPartialChars": .int(rawPartial.count)
            ]
        ))
        let token = UUID()
        livePartialSpecToken = token
        livePartialSpecInFlight = true
        livePartialSpecTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.brain.speculativePartialStep(goal: candidate)
            guard !Task.isCancelled else { return }
            self.finishPartialSpeculation(token: token, outcome: outcome)
        }
    }

    private func finishPartialSpeculation(token: UUID, outcome: PartialSpeculativeOutcome) {
        guard token == livePartialSpecToken else { return }
        livePartialSpecInFlight = false
        livePartialSpecTask = nil
        let attempt = livePartialSpecInFlightAttempt
        let startedAt = livePartialSpecStartedAt
        livePartialSpecStartedAt = nil
        livePartialSpecInFlightAttempt = 0

        let elapsedMs = outcome.durationMs ?? startedAt.map { max(0, Date().timeIntervalSince($0) * 1000) }
        let decisionText: String
        if outcome.acted, let command = outcome.command {
            decisionText = command.verb.rawValue
        } else if outcome.errorMessage != nil {
            decisionText = "error"
        } else if let command = outcome.command {
            decisionText = "\(command.verb.rawValue)_not_executed"
        } else {
            let trimmed = outcome.raw.trimmingCharacters(in: .whitespacesAndNewlines)
            decisionText = trimmed.isEmpty ? "empty" : "none"
        }
        var payload: [String: JSONValue] = [
            "attempt": .int(attempt),
            "decision": .string(decisionText),
            "acted": .bool(outcome.acted),
            "committed": .bool(outcome.acted),
            "cancelledByFinal": .bool(false),
            "finalArrivedDuringSpeculation": .bool(pendingLiveFinalGoal != nil)
        ]
        if let elapsedMs { payload["durationMs"] = .double(elapsedMs) }
        if let seq = outcome.screenshotSequence { payload["screenshotSequence"] = .int(seq) }
        if let rpc = outcome.screenshotRpcMs { payload["screenshotRpcMs"] = .double(rpc) }
        if let decode = outcome.screenshotDecodeMs { payload["screenshotDecodeMs"] = .double(decode) }
        if let actionMs = outcome.actionRpcMs { payload["actionRpcMs"] = .double(actionMs) }
        let trimmedRaw = outcome.raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRaw.isEmpty { payload["rawSummary"] = .string(String(trimmedRaw.prefix(120))) }
        if let message = outcome.errorMessage { payload["error"] = .string(String(message.prefix(160))) }
        if let metrics = outcome.metrics {
            payload["model"] = .string(metrics.model)
            payload["payloadBytes"] = .int(metrics.payloadBytes)
            payload["imageCount"] = .int(metrics.imageCount)
            payload["messageCount"] = .int(metrics.messageCount)
            if let ttft = metrics.timeToFirstTokenMs { payload["ttftMs"] = .double(ttft) }
            if let total = metrics.totalMs { payload["totalMs"] = .double(total) }
            if let err = metrics.error { payload["metricError"] = .string(err) }
        }
        recordAuditEvent(TaskAuditEvent(
            type: TaskAuditEventType.speculativePartial,
            name: "outcome",
            payload: payload
        ))

        if outcome.acted, let command = outcome.command {
            applySpeculativeOutcome(outcome, command: command)
        } else if let command = outcome.command, let message = outcome.errorMessage, !message.isEmpty {
            let stepNo = steps.last?.step ?? 0
            appendStep(StepLogEntry(
                step: stepNo,
                kind: .warning,
                text: "partial 预执行失败：\(command.raw) → \(message)"
            ))
        }

        let pendingFinal = pendingLiveFinalGoal
        let pendingConfirmPayment = pendingLiveFinalConfirmedPayment
        pendingLiveFinalGoal = nil
        pendingLiveFinalConfirmedPayment = false
        let pendingCandidate = livePartialSpecPendingCandidate
        let pendingRaw = livePartialSpecPendingRaw
        livePartialSpecPendingCandidate = nil
        livePartialSpecPendingRaw = nil

        if let pendingFinal {
            guard isLiveListening, !isRunning, !isTranscribing else { return }
            let goal = pendingFinal.trimmingCharacters(in: .whitespacesAndNewlines)
            if !goal.isEmpty {
                startTask(goal: goal, origin: .liveFinal, confirmedPayment: pendingConfirmPayment)
            }
            return
        }
        if let pendingCandidate, isLiveListening, !isRunning, !isTranscribing {
            maybePreemptOnPartial(candidate: pendingCandidate, rawPartial: pendingRaw ?? "")
        }
    }

    /// 最终句到达且 partial 安全试探仍在跑：最多等 0.6s；超时则放弃试探、直接启动完整任务。
    private func schedulePartialSpeculationTimeout() {
        let token = livePartialSpecToken
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.partialSpecFinalWaitNanos)
            guard let self,
                  self.livePartialSpecToken == token,
                  self.livePartialSpecInFlight else { return }
            self.livePartialSpecToken = UUID()
            self.livePartialSpecTask?.cancel()
            self.livePartialSpecTask = nil
            self.livePartialSpecInFlight = false
            self.livePartialSpecPendingCandidate = nil
            self.livePartialSpecPendingRaw = nil
            let attempt = self.livePartialSpecInFlightAttempt
            self.livePartialSpecInFlightAttempt = 0
            self.livePartialSpecStartedAt = nil
            self.recordAuditEvent(TaskAuditEvent(
                type: TaskAuditEventType.speculativePartial,
                name: "timeout_cancelled",
                payload: [
                    "attempt": .int(attempt),
                    "cancelledByFinal": .bool(true)
                ]
            ))
            let goal = self.pendingLiveFinalGoal
            let confirmPayment = self.pendingLiveFinalConfirmedPayment
            self.pendingLiveFinalGoal = nil
            self.pendingLiveFinalConfirmedPayment = false
            guard let goal,
                  !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  self.isLiveListening,
                  !self.isRunning,
                  !self.isTranscribing else { return }
            self.startTask(goal: goal, origin: .liveFinal, confirmedPayment: confirmPayment)
        }
    }

    private func applySpeculativeOutcome(_ outcome: PartialSpeculativeOutcome, command: ActionCommand) {
        let stepNo = steps.last?.step ?? 0
        appendStep(StepLogEntry(
            step: stepNo,
            kind: .info,
            text: "语音未结束时抢先执行（partial 预执行）"
        ))
        if command.verb == .say, let spoken = outcome.spokenText, !spoken.isEmpty {
            appendStep(StepLogEntry(step: stepNo, kind: .model, text: command.raw))
            caption = spoken
            updatePaymentPromptContext(fromAssistantText: spoken)
        } else {
            appendStep(StepLogEntry(step: stepNo, kind: .action, text: command.raw))
            appendStep(StepLogEntry(step: stepNo, kind: .result, text: outcome.detail))
        }
    }

    /// 若最终句与已抢先执行的 partial 指令是同一意图（允许句末语气词差异），消费掉最终句不重复启动。
    private func consumePartialPreemptForFinalIfMatches(_ trimmed: String) -> Bool {
        guard let goal = livePartialPreemptGoal,
              livePartialPreemptSignature != nil else { return false }
        guard Self.isSameEarlyIntent(goal, trimmed) else { return false }
        let runningPreempt = isRunning && currentTaskOrigin == .partialInstant
        let completedRecently: Bool
        if let completedAt = livePartialPreemptCompletedAt {
            completedRecently = Date().timeIntervalSince(completedAt)
                <= Self.partialPreemptFinalMatchWindow
        } else {
            completedRecently = false
        }
        guard runningPreempt || completedRecently else { return false }

        let summary = livePartialPreemptSummary
        resetLivePartialUtteranceState(clearPreempt: true)
        taskInput = ""
        liveCommittedText = ""
        if let summary, !summary.isEmpty {
            caption = summary
        }
        return true
    }

    private func cancelPartialSpeculation() {
        livePartialSpecToken = UUID()
        livePartialSpecTask?.cancel()
        livePartialSpecTask = nil
        livePartialSpecInFlight = false
        livePartialSpecPendingCandidate = nil
        livePartialSpecPendingRaw = nil
        livePartialSpecInFlightAttempt = 0
        livePartialSpecStartedAt = nil
    }

    private func resetLivePartialUtteranceState(clearPreempt: Bool) {
        livePartialEarlyAttempts = 0
        livePartialLastAttemptLength = 0
        livePartialSpecPendingCandidate = nil
        livePartialSpecPendingRaw = nil
        pendingLiveFinalGoal = nil
        pendingLiveFinalConfirmedPayment = false
        if clearPreempt {
            cancelPendingPartialInstantPreempt(recordAudit: false, reason: "reset")
            livePartialPreemptSignature = nil
            livePartialPreemptGoal = nil
            livePartialPreemptCompletedAt = nil
            livePartialPreemptSummary = nil
            livePartialPreemptInstantFailed = false
        }
    }

    private static func normalizeEarlyIntent(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let drop = CharacterSet.punctuationCharacters
            .union(.whitespacesAndNewlines)
            .union(.symbols)
        value = value.components(separatedBy: drop).joined()
        let particles = ["please", "吧", "啊", "呢", "呀", "哦", "呗", "吗"]
        var changed = true
        while changed {
            changed = false
            for particle in particles where value.hasSuffix(particle) && value.count > particle.count {
                value.removeLast(particle.count)
                changed = true
            }
        }
        return value
    }

    private static func isSameEarlyIntent(_ lhs: String, _ rhs: String) -> Bool {
        let a = normalizeEarlyIntent(lhs)
        let b = normalizeEarlyIntent(rhs)
        return !a.isEmpty && a == b
    }

    private static func isIncompletePartialPrefix(_ text: String) -> Bool {
        let drop = CharacterSet(charactersIn: " 。，！？,.!?…~～、")
        let compact = text.components(separatedBy: drop).joined()
        let prefixes: Set<String> = [
            "你好", "你好帮", "你好帮我", "你好帮我把", "你好请", "你好请帮我",
            "帮我", "帮我把", "帮我看", "帮我看看", "请帮我", "请帮我把", "请问",
            "我说的是", "我说", "我想", "那个", "就是", "请", "麻烦",
            "打开", "打开一下", "启动", "切换到", "搜索", "查一下", "点击", "把", "然后"
        ]
        return prefixes.contains(compact)
    }

    /// 取消实时监听（不等待收尾结果）。
    private func cancelLiveListening(revertPartial: Bool) {
        let wasActive = isLiveListening || isRecordingVoice || isStartingRecording || isTranscribing
        liveSpeech.cancel()
        guard wasActive else {
            liveSessionID = UUID()
            return
        }
        resetLiveListeningState(revertPartial: revertPartial)
    }

    private func resetLiveListeningState(revertPartial: Bool) {
        liveSessionID = UUID()
        cancelPartialSpeculation()
        resetLivePartialUtteranceState(clearPreempt: true)
        stopVoiceLevelMonitor()
        if revertPartial {
            taskInput = Self.joinVoiceParts([liveBaseInput, liveCommittedText])
        }
        liveBaseInput = ""
        liveCommittedText = ""
        isStartingRecording = false
        isRecordingVoice = false
        isLiveListening = false
        isTranscribing = false
        if caption.hasPrefix("正在聆听") || caption.hasPrefix("正在结束语音") {
            caption = ""
        }
        restoreKeepAliveAfterRecording()
        syncLiveActivity()
    }

    /// 开始以约 20 Hz 采样实时输入音量并平滑，供语音球随音量做形变与脉动；
    /// 后台灵动岛展示聆听状态时，另以约 1–3 Hz 低频（分 4 档）推送音量驱动波形反馈。
    private func startVoiceLevelMonitor() {
        voiceLevelTask?.cancel()
        lastLiveActivityLevelPush = 0
        voiceLevelTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled, let self else { return }
                guard self.isLiveListening else {
                    self.voiceInputLevel = 0
                    return
                }
                let target = min(max(self.liveSpeech.audioLevel, 0), 1)
                let current = self.voiceInputLevel
                // 上升快、回落稍慢，接近人声包络的自然起伏。
                let factor = target > current ? 0.60 : 0.28
                self.voiceInputLevel = current + (target - current) * factor
                self.pushVoiceLevelToLiveActivityIfNeeded()
            }
        }
    }

    /// 停止音量采样并复位。
    private func stopVoiceLevelMonitor() {
        voiceLevelTask?.cancel()
        voiceLevelTask = nil
        lastLiveActivityLevelPush = 0
        if voiceInputLevel != 0 { voiceInputLevel = 0 }
    }

    /// 把 0…1 音量量化成 4 档（0、1/3、2/3、1），降低灵动岛刷新频率与抖动。
    static func quantizedAudioLevel(_ level: Double) -> Double {
        let clamped = min(max(level, 0), 1)
        return (clamped * 3.0).rounded() / 3.0
    }

    /// 聆听状态且灵动岛正在后台展示时，按音量档位低频推送新状态：
    /// 有声音约 2.5 次/秒，安静时约 1 次/秒做轻微波形起伏（系统对 Live Activity 更新有限流，避免高频）。
    private func pushVoiceLevelToLiveActivityIfNeeded() {
        guard liveActivity.isActive,
              isLiveListening,
              !isRunning,
              liveActivityHoldUntil == nil else { return }
        let bucket = Self.quantizedAudioLevel(voiceInputLevel)
        let now = ProcessInfo.processInfo.systemUptime
        let interval: TimeInterval = bucket > 0 ? 0.4 : 0.9
        guard now - lastLiveActivityLevelPush >= interval else { return }
        lastLiveActivityLevelPush = now
        liveActivity.update(status: liveActivityStatus)
    }

    private static func joinVoiceParts(_ parts: [String]) -> String {
        parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// 开始录音（OpenAI 兼容云端 ASR 路径）：校验 ASR 配置 → 暂停静音保活 → 启动录音器。
    func startRecording() async {
        guard !isRecordingVoice, !isStartingRecording, !isTranscribing, !isRunning else { return }
        guard settings.asr.enabled else {
            setStatusMessage("请先在设置中启用语音识别（ASR）", style: .warning)
            return
        }
        guard settings.asr.isConfigured else {
            setStatusMessage("请先在设置中配置语音识别（ASR）的 Base URL 与 Model", style: .error)
            return
        }
        statusMessage = nil
        isStartingRecording = true
        syncLiveActivity()
        // 录音需要占用音频输入：先暂停静音保活，转写结束后按开关恢复。
        resumeKeepAliveAfterRecording = audioKeeper.isRunning
        if audioKeeper.isRunning {
            audioKeeper.stop()
        }
        do {
            try await voiceRecorder.startRecording()
            isStartingRecording = false
            isRecordingVoice = true
            caption = "正在录音，再次点击麦克风结束并识别…"
            syncLiveActivity()
        } catch {
            isStartingRecording = false
            isVoiceEnabled = false
            liveAutoPaused = true
            let message = "无法开始录音：\(Self.describeVoiceError(error))"
            setStatusMessage(message, style: .error)
            restoreKeepAliveAfterRecording()
            syncLiveActivity()
        }
    }

    /// 结束录音 → 调用 ASR 转写 → 把识别文本写入内部语音识别缓冲；任何失败都显示可见错误。
    func stopRecordingAndTranscribe() async {
        guard isRecordingVoice else { return }
        isRecordingVoice = false
        isTranscribing = true
        caption = "正在识别语音…"
        syncLiveActivity()
        defer {
            isTranscribing = false
            isVoiceEnabled = false
            let shouldStopICTRL = cloudVoiceStartedFromOrb && !isRunning
            cloudVoiceStartedFromOrb = false
            restoreKeepAliveAfterRecording()
            syncLiveActivity()
            if shouldStopICTRL && settings.autoLaunchICTRLEnabled {
                scheduleStopICTRLAfterVoiceStop()
            }
        }
        do {
            let (audio, filename) = try await voiceRecorder.stopRecording()
            let transcript = try await asrService.transcribe(
                audio: audio,
                filename: filename,
                settings: settings.asr
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if transcript.isEmpty {
                setStatusMessage("未识别到语音内容，请重试", style: .warning)
                if caption == "正在识别语音…" { caption = "" }
            } else {
                appendTranscriptToInput(transcript)
                caption = "已识别：\(transcript)"
                statusMessage = nil
            }
        } catch {
            let message = "语音识别失败：\(Self.describeVoiceError(error))"
            setStatusMessage(message, style: .error)
            if caption == "正在识别语音…" { caption = "" }
        }
    }

    /// 取消正在进行的录音 / 实时监听（清空会话或开始任务时调用），并恢复保活。
    func cancelRecordingIfNeeded() {
        if isLiveListening || (isStartingRecording && isLiveVoiceMode) {
            cancelLiveListening(revertPartial: true)
            return
        }
        guard isRecordingVoice else { return }
        voiceRecorder.cancelRecording()
        isRecordingVoice = false
        if caption.hasPrefix("正在录音") { caption = "" }
        restoreKeepAliveAfterRecording()
        syncLiveActivity()
    }

    private func appendTranscriptToInput(_ transcript: String) {
        let existing = taskInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if existing.isEmpty {
            taskInput = transcript
        } else {
            taskInput = existing + " " + transcript
        }
    }

    /// 语音因识别失败 / 系统结束而非用户点击而关闭时：任务未运行则同步关闭 iCTRL。
    private func stopICTRLAfterVoiceStoppedUnexpectedly() {
        guard !isRunning, settings.autoLaunchICTRLEnabled else { return }
        scheduleStopICTRLAfterVoiceStop()
    }

    private func restoreKeepAliveAfterRecording() {
        guard resumeKeepAliveAfterRecording else { return }
        resumeKeepAliveAfterRecording = false
        if settings.keepAliveEnabled, !audioKeeper.isRunning, !isVoiceBusy {
            audioKeeper.start()
        }
    }

    /// 权限被拒、明确取消等错误重试没有意义；其余（音频会话/引擎瞬时未就绪）自动监听允许重试一次。
    private static func isNonRetryableLiveStartError(_ error: Error) -> Bool {
        guard let asrError = error as? ASRError else { return false }
        switch asrError {
        case .permissionDenied, .microphoneDenied, .cancelled:
            return true
        case .notConfigured, .invalidURL, .http, .emptyResponse, .network, .decoding, .unavailable:
            return false
        }
    }

    private static func describeVoiceError(_ error: Error) -> String {
        if let localized = (error as? LocalizedError)?.errorDescription, !localized.isEmpty {
            return localized
        }
        let message = error.localizedDescription
        return message.isEmpty ? "未知错误" : message
    }

    // MARK: - 设置与保活

    /// 保存设置：清洗输入 → 持久化 → 同步到容器与 brain → 按 `keepAliveEnabled` 启停保活。
    func saveSettings(_ newSettings: AppSettings) {
        var sanitized = newSettings
        sanitized.ictrl.baseURL = newSettings.ictrl.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        sanitized.llm.baseURL = newSettings.llm.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        sanitized.llm.apiKey = newSettings.llm.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        sanitized.llm.model = newSettings.llm.model.trimmingCharacters(in: .whitespacesAndNewlines)
        sanitized.llm.maxSteps = min(max(newSettings.llm.maxSteps, 2), 48)
        sanitized.asr.baseURL = newSettings.asr.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        sanitized.asr.apiKey = newSettings.asr.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        sanitized.asr.model = newSettings.asr.model.trimmingCharacters(in: .whitespacesAndNewlines)
        sanitized.asr.language = newSettings.asr.language.trimmingCharacters(in: .whitespacesAndNewlines)

        let previousASR = settings.asr
        settingsStore.save(sanitized)
        settings = sanitized
        container.settingsBox.value = sanitized
        liveSpeech.updateContextualStrings(sanitized.asr.extraContextualStrings)
        applyKeepAliveSetting()

        // 语音识别设置变化：重新评估实时监听（仅在语音球开关开启时自动恢复；关闭 ASR/切到云端则停止并关闭语音）。
        if previousASR != sanitized.asr {
            liveAutoPaused = false
            if !sanitized.asr.enabled || sanitized.asr.provider != .system {
                isVoiceEnabled = false
            }
        }
        if settings.asr.enabled && isLiveVoiceMode {
            resumeLiveListeningIfVoiceEnabled()
        } else if isLiveListening || isRecordingVoice || (isStartingRecording && isLiveVoiceMode) {
            cancelLiveListening(revertPartial: false)
            applyKeepAliveSetting()
        }
    }

    /// 手动开启保活（会重试上次失败）。
    func startKeepAlive() {
        audioKeeper.start()
    }

    /// 手动停止保活。
    func stopKeepAlive() {
        audioKeeper.stop()
    }

    /// 场景生命周期变化：
    /// - 前台：刷新状态、移除灵动岛实时活动，语音开关开启时恢复监听；
    /// - 退后台（inactive 过渡态 / background）：仅当任务运行中或语音会话活跃时展示灵动岛实时活动，
    ///   否则结束/不创建活动（语音关闭后灵动岛不残留）；实时监听继续识别，否则由静音保活接管音频。
    func onScenePhaseChange(_ newPhase: ScenePhase) {
        currentScenePhase = newPhase
        switch newPhase {
        case .active:
            isAppBackgrounded = false
            clearLiveActivityTerminalHold()
            // 回到 App 前台：移除灵动岛/锁屏实时活动（App 内界面本身就是完整状态）。
            if liveActivity.isActive {
                liveActivity.end()
            }
            Task { [weak self] in
                await self?.refreshStatus()
            }
            resumeLiveListeningIfVoiceEnabled()
        case .background:
            isAppBackgrounded = true
            // 灵动岛/锁屏实时活动：inactive 过渡态未能启动时在后台再尝试一次（系统可能拒绝，静默忽略）；
            // 语音关闭且无任务运行时结束已有活动，确保灵动岛不显示任何内容。
            syncLiveActivity()
            // 实时监听依赖 UIBackgroundModes: audio + 活跃的录音音频会话在后台继续识别，
            // 这里不取消已有监听；若未在监听（例如用户手动暂停或云端模式），则按开关启动静音保活。
            if isLiveListening || (isStartingRecording && isLiveVoiceMode) {
                return
            }
            if settings.keepAliveEnabled, !audioKeeper.isRunning, !isVoiceBusy {
                audioKeeper.start()
            }
        case .inactive:
            // App 正在切到后台（回到主屏 / 锁屏 / 任务切换到别的 App）：此刻仍处前台过渡态，
            // 是 ActivityKit 允许发起 Live Activity 的时机；按当前是否应展示来开启或结束。
            syncLiveActivity()
        @unknown default:
            break
        }
    }

    // MARK: - 事件处理（内部）

    private func ensureKeepAlive() {
        // 实时监听/录音占用音频会话并负责后台存活：不启动静音保活（避免切走音频会话分类）。
        guard settings.keepAliveEnabled, !isLiveListening, !isRecordingVoice else { return }
        if !audioKeeper.isRunning {
            audioKeeper.start()
        }
    }

    private func applyKeepAliveSetting() {
        if settings.keepAliveEnabled {
            // 录音期间音频会话归录音器所有，结束后由 restoreKeepAliveAfterRecording 恢复。
            if !audioKeeper.isRunning, !isRecordingVoice, !isStartingRecording {
                audioKeeper.start()
            }
        } else if !isRecordingVoice, !isStartingRecording {
            audioKeeper.stop()
        }
    }

    private func handle(_ event: BrainEvent) {
        switch event {
        case .phase(let newPhase):
            phase = newPhase
            switch newPhase {
            case .idle:
                if !brain.isRunning { isRunning = false }
            case .working, .reflecting:
                isRunning = true
            case .completed(let summary):
                isRunning = false
                if currentTaskOrigin == .partialInstant, livePartialPreemptGoal != nil {
                    if livePartialPreemptInstantFailed {
                        // 即时执行失败后由模型兜底完成：最终句应允许重新开始完整任务。
                        clearPartialInstantPreemptIfNeeded()
                    } else {
                        livePartialPreemptCompletedAt = Date()
                        livePartialPreemptSummary = summary
                    }
                }
                updatePaymentPromptContext(fromAssistantText: summary)
                let message = Self.completedDetail(summary: summary, caption: caption, goal: currentGoal)
                finishHistoryRecord(outcome: .completed(summary: summary), message: message)
                beginLiveActivityTerminalHold()
                finishKeepAliveIfNeeded()
                resumeLiveListeningIfVoiceEnabled()
                flushPendingICTRLStopIfNeeded()
            case .failed(let message):
                isRunning = false
                clearPartialInstantPreemptIfNeeded()
                if !message.isEmpty {
                    setStatusMessage(message, style: .error)
                }
                if Self.isPaymentConfirmationPrompt(message) {
                    updatePaymentPromptContext(fromAssistantText: message)
                }
                let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                let finalMessage = !trimmed.isEmpty ? trimmed : (caption.isEmpty ? "任务执行失败" : caption)
                finishHistoryRecord(outcome: .failed(message: finalMessage), message: finalMessage)
                beginLiveActivityTerminalHold()
                finishKeepAliveIfNeeded()
                resumeLiveListeningIfVoiceEnabled()
                flushPendingICTRLStopIfNeeded()
            case .stopped:
                isRunning = false
                clearPartialInstantPreemptIfNeeded()
                if caption.isEmpty || caption == "正在停止…" {
                    caption = "已停止"
                }
                finishHistoryRecord(outcome: .stopped, message: "已停止")
                beginLiveActivityTerminalHold()
                finishKeepAliveIfNeeded()
                resumeLiveListeningIfVoiceEnabled()
                flushPendingICTRLStopIfNeeded()
            }

        case .step(let entry):
            if currentTaskOrigin == .partialInstant,
               entry.kind == .warning,
               entry.text.contains("即时执行失败") || entry.text.contains("即时快路径未完成") {
                livePartialPreemptInstantFailed = true
            }
            appendStep(entry)

        case .caption(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            caption = trimmed
            updatePaymentPromptContext(fromAssistantText: trimmed)
            if Self.looksLikeErrorCaption(trimmed) {
                setStatusMessage(trimmed, style: .error)
            }

        case .screenshot(let snapshot):
            latestScreenshot = snapshot
            recordHistoryScreenshot(snapshot, role: .decision)

        case .verificationScreenshot(let snapshot):
            // 慢校验/反思帧：role=verification，独立保留且默认保存原分辨率证据，不替换决策帧预览。
            recordHistoryScreenshot(snapshot, role: .verification)

        case .turnMetric(let metric):
            recordTurnMetric(metric)
        }
        syncLiveActivity()
    }

    /// partial 即时抢先执行失败/被停止：清掉去重标记，让后续最终句可以走完整模型流程重试。
    private func clearPartialInstantPreemptIfNeeded() {
        guard currentTaskOrigin == .partialInstant else { return }
        livePartialPreemptSignature = nil
        livePartialPreemptGoal = nil
        livePartialPreemptCompletedAt = nil
        livePartialPreemptSummary = nil
        livePartialPreemptInstantFailed = false
    }

    private func handleStreamEnded(runID: UUID) {
        guard currentRunID == runID else { return }
        eventTask = nil
        defer { syncLiveActivity() }
        guard isRunning else { return }
        // 事件流在没有终态事件的情况下结束：按当前阶段收尾，避免「运行中」卡死。
        switch phase {
        case .completed, .failed, .stopped:
            isRunning = false
            if activeTaskRecordID != nil {
                switch phase {
                case .completed(let summary):
                    finishHistoryRecord(
                        outcome: .completed(summary: summary),
                        message: Self.completedDetail(summary: summary, caption: caption, goal: currentGoal)
                    )
                case .failed(let message):
                    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                    finishHistoryRecord(outcome: .failed(message: trimmed), message: trimmed.isEmpty ? caption : trimmed)
                default:
                    finishHistoryRecord(outcome: .stopped, message: "已停止")
                }
            }
            flushPendingICTRLStopIfNeeded()
        default:
            phase = .stopped
            isRunning = false
            if caption.isEmpty || caption == "正在停止…" {
                caption = "已停止"
            }
            finishHistoryRecord(outcome: .stopped, message: "已停止")
            beginLiveActivityTerminalHold()
            finishKeepAliveIfNeeded()
            resumeLiveListeningIfVoiceEnabled()
            flushPendingICTRLStopIfNeeded()
        }
    }

    private func scheduleStopFallback() {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self else { return }
            guard !self.brain.isRunning, self.isRunning else { return }
            self.isRunning = false
            if case .stopped = self.phase {
                // .stopped 事件已处理。
            } else if self.phase.isTerminal {
                // 终态已处理。
            } else {
                self.phase = .stopped
            }
            if self.caption.isEmpty || self.caption == "正在停止…" {
                self.caption = "已停止"
            }
            if self.activeTaskRecordID != nil {
                self.finishHistoryRecord(outcome: .stopped, message: "已停止")
            }
            self.beginLiveActivityTerminalHold()
            self.syncLiveActivity()
            self.resumeLiveListeningIfVoiceEnabled()
            self.flushPendingICTRLStopIfNeeded()
        }
    }

    private func appendStep(_ entry: StepLogEntry) {
        steps.append(entry)
        if steps.count > Self.maxStepCount {
            steps.removeFirst(steps.count - Self.maxStepCount)
        }
        recordHistoryStep(entry)
    }

    private func setStatusMessage(_ message: String, style: ErrorBanner.Style) {
        statusMessage = message
        statusMessageStyle = style
    }

    /// 任务到达终态后：保活开关开启时继续运行（后台不被挂起），关闭时确保停止。
    private func finishKeepAliveIfNeeded() {
        if !settings.keepAliveEnabled, audioKeeper.isRunning {
            audioKeeper.stop()
        }
    }

    /// 粗略判断字幕是否为错误类文本，用于在顶部横幅同步展示（不静默失败）。
    static func looksLikeErrorCaption(_ text: String) -> Bool {
        let keywords = [
            "出错", "失败", "无法截取", "请先在设置", "未配对", "无法连接", "错误",
            "被拒绝", "已失效", "超时", "不支持",
        ]
        return keywords.contains { text.contains($0) }
    }
}

// MARK: - BrainPhase 的界面展示辅助

extension BrainPhase {
    var isTerminal: Bool {
        switch self {
        case .completed, .failed, .stopped: return true
        case .idle, .working, .reflecting: return false
        }
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    var isActive: Bool {
        switch self {
        case .working, .reflecting: return true
        default: return false
        }
    }

    /// 字幕条顶部的阶段标题。
    var headline: String {
        switch self {
        case .idle: return "空闲"
        case .working: return "工作中"
        case .reflecting: return "正在验证结果…"
        case .completed: return "已完成"
        case .failed(let message):
            return message.isEmpty ? "出错" : "出错：\(message)"
        case .stopped: return "已停止"
        }
    }

    /// 阶段对应的强调色。
    var tintColor: Color {
        switch self {
        case .idle: return SkydiveTheme.Accent.neutral
        case .working: return SkydiveTheme.Accent.coral
        case .reflecting: return SkydiveTheme.Accent.indigo
        case .completed: return SkydiveTheme.Accent.emerald
        case .failed: return SkydiveTheme.Accent.rose
        case .stopped: return SkydiveTheme.Accent.amber
        }
    }
}
