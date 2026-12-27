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

    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var currentRunID = UUID()
    /// 录音期间暂停了保活时，转写结束后按开关恢复。
    @ObservationIgnored private var resumeKeepAliveAfterRecording = false
    /// 实时监听会话标识：取消/重启后让旧回调失效。
    @ObservationIgnored private var liveSessionID = UUID()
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
    /// 终态展示保持时长（秒）；测试可缩短。
    static var liveActivityTerminalHold: TimeInterval = 1.2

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
    /// 已配对详情（deviceID / clientName / 到期时间），仅在已配对时拉取。
    var pairingStatus: ICTRLPairingStatus?

    var isPairing: Bool = false
    var pairingMessage: String?

    /// 顶部可见的错误 / 提示横幅文本。
    var statusMessage: String?
    var statusMessageStyle: ErrorBanner.Style = .error

    /// 底部任务输入框内容。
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
        let loaded = container.settingsStore.load()
        self.settings = loaded
        container.settingsBox.value = loaded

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

    /// iCTRL 状态胶囊文案：已就绪 / 未启动 / 未配对 / 检查中。
    var connectionStatusText: String {
        if isCheckingConnection || !hasCheckedConnection { return "检查中" }
        switch ictrlStatus {
        case .runnerNotRunning: return "未启动"
        case .notPaired: return "未配对"
        case .paired: return "已就绪"
        }
    }

    /// iCTRL 状态胶囊的语义状态。
    var connectionStatusPillState: StatusPillState {
        if isCheckingConnection || !hasCheckedConnection { return .checking }
        switch ictrlStatus {
        case .runnerNotRunning: return .notReady
        case .notPaired: return .waiting
        case .paired: return .ready
        }
    }

    /// iCTRL 连接状态的一句话说明（用于卡片与设置页）。
    var connectionStatusDetail: String {
        if isCheckingConnection || !hasCheckedConnection { return "正在检查 iCTRL 引擎连接…" }
        switch ictrlStatus {
        case .runnerNotRunning(let detail):
            return detail.isEmpty ? "未检测到 iCTRL 引擎，请先在 iPhone 上启动 iCTRL。" : "iCTRL 引擎未启动：\(detail)"
        case .notPaired:
            return "已连接 iCTRL，但尚未配对。请在设置中点击「配对」。"
        case .paired(let device, _):
            let shortID = String(device.deviceID.prefix(8))
            return shortID.isEmpty ? "iCTRL 已配对，可以开始任务。" : "iCTRL 已配对（设备 \(shortID)）。"
        }
    }

    /// 模型配置状态胶囊文案。
    var modelStatusText: String { llmConfigured ? "模型已配置" : "模型未配置" }

    /// 模型配置状态胶囊语义。
    var modelStatusPillState: StatusPillState { llmConfigured ? .ready : .notReady }

    /// 设置页的配对状态说明。
    var pairingStatusText: String {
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
                detail = settings.asr.autoStartTask ? "说完自动开始任务" : "说完填入输入框"
            }
            return LiveActivityStatus(phase: .listening, headline: "正在聆听…", detail: detail, goal: "", step: 0)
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
            let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedCaption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail: String
            if !trimmedSummary.isEmpty && trimmedSummary != "已完成" {
                detail = trimmedSummary
            } else if !trimmedCaption.isEmpty && trimmedCaption != "已完成" {
                detail = trimmedCaption
            } else {
                detail = goal
            }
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

    /// 后台状态变化时刷新灵动岛/锁屏内容；当前没有活动时不做任何事（不在前台擅自开启）。
    private func syncLiveActivity() {
        guard liveActivity.isActive else { return }
        liveActivity.update(status: liveActivityStatus)
    }

    /// 任务进入终态且灵动岛正在展示时：先显示「已完成/失败/已停止」一小段时间，再切回聆听状态。
    private func beginLiveActivityTerminalHold() {
        guard liveActivity.isActive else { return }
        let duration = Self.liveActivityTerminalHold
        guard duration > 0 else {
            clearLiveActivityTerminalHold()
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

    /// 查询 iCTRL 连接状态（可多次调用，失败不崩溃）。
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
        ictrlStatus = status
        hasCheckedConnection = true
        switch status {
        case .paired:
            pairingStatus = await ictrlClient.pairingStatus(baseURL: baseURL)
        case .notPaired, .runnerNotRunning:
            pairingStatus = nil
        }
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

    /// 开始任务：校验输入与模型配置 → 清空上一轮 → 确保保活 → 启动 brain 并消费事件流。
    func startTask() {
        let goal = taskInput.trimmingCharacters(in: .whitespacesAndNewlines)
        startTask(goal: goal, origin: .manual)
    }

    private func startTask(goal: String, origin: TaskOrigin) {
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
        }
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
        appendStep(StepLogEntry(step: 0, kind: .user, text: goal))

        if isLiveListening || isRecordingVoice {
            // 实时监听/录音占用音频会话并负责后台存活，不启动静音保活（避免切走音频会话）。
        } else if settings.keepAliveEnabled {
            ensureKeepAlive()
        } else if audioKeeper.isRunning {
            audioKeeper.stop()
        }

        // 已检查过且引擎不可达 / 未配对时给出可见提示，但仍允许 brain 运行，让其截图错误反馈到界面。
        if hasCheckedConnection {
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
        let stream = brain.startTask(goal: goal)
        eventTask = Task { [weak self] in
            for await event in stream {
                if Task.isCancelled { break }
                guard let self, self.currentRunID == runID else { continue }
                self.handle(event)
            }
            guard let self, self.currentRunID == runID else { return }
            self.handleStreamEnded(runID: runID)
        }
        syncLiveActivity()
    }

    /// 停止当前任务。立即在字幕显示「正在停止…」，随后由 `.stopped` 事件收尾为「已停止」。
    func stopTask() {
        let wasRunning = isRunning
        cancelPartialSpeculation()
        pendingLiveFinalGoal = nil
        brain.stop()
        if wasRunning {
            caption = "正在停止…"
            appendStep(StepLogEntry(step: steps.last?.step ?? 0, kind: .info, text: "已请求停止任务"))
        }
        // 兜底：若事件流已结束（例如流在 stop 前自然结束），及时复位界面运行状态。
        if !brain.isRunning {
            scheduleStopFallback()
        }
        syncLiveActivity()
    }

    /// 清空会话：停止任务并清空记忆与界面上的步骤 / 字幕 / 截图 / 提示。
    func clearSession() {
        cancelRecordingIfNeeded()
        cancelPartialSpeculation()
        resetLivePartialUtteranceState(clearPreempt: true)
        eventTask?.cancel()
        eventTask = nil
        currentRunID = UUID()
        brain.clearSession()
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
        ensureAutoLiveListening()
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
            liveBaseInput = ""
            liveCommittedText = ""
            taskInput = trimmed
            statusMessage = nil
            startTask()
        } else {
            appendTranscriptToInput(trimmed)
            liveBaseInput = taskInput.trimmingCharacters(in: .whitespacesAndNewlines)
            liveCommittedText = ""
        }
    }

    // MARK: - 语音输入（实时监听 / 录音 → ASR → 任务输入框）

    /// 麦克风按钮动作：
    /// - iOS 自带识别：点一下开始实时监听（持续监听、说完自动续听），再点一下结束当前这句并暂停监听；
    /// - OpenAI 兼容服务：点一下开始录音，再点一下结束并转写。
    func toggleRecording() {
        guard !isTranscribing, !isStartingRecording, !isRunning else { return }
        if isRecordingVoice {
            if isLiveListening {
                finishLiveListening()
            } else {
                Task { [weak self] in
                    await self?.stopRecordingAndTranscribe()
                }
            }
        } else {
            liveAutoPaused = false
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

    /// 应用启动 / 回到前台 / 设置变更 / 任务结束 / 清空会话后调用：
    /// 若已启用「语音识别」且识别方式为 iOS 自带，并且当前空闲，则自动开启持续监听（像 macOS 端一样随时听）。
    /// App 在后台时不新开麦克风会话（iOS 限制），回到前台后自动恢复。
    func ensureAutoLiveListening() {
        guard settings.asr.enabled, isLiveVoiceMode, !liveAutoPaused else { return }
        guard !isRunning, !isVoiceBusy else { return }
        guard !isAppBackgrounded else { return }
        Task { [weak self] in
            await self?.startLiveListening(auto: true)
        }
    }

    /// 开始实时监听（持续监听，每句结束自动续听）。`auto == true` 表示由自动监听触发。
    func startLiveListening(auto: Bool, autoRetryCount: Int = 0) async {
        guard !isRecordingVoice, !isStartingRecording, !isTranscribing, !isRunning else { return }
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
            // 权限被拒/不可用等启动失败：暂停自动重试，避免反复弹窗；用户点麦克风或重存设置后再试
            liveAutoPaused = true
            let message = "无法开始语音输入：\(Self.describeVoiceError(error))"
            setStatusMessage(message, style: .error)
            restoreKeepAliveAfterRecording()
            syncLiveActivity()
            return
        }
        guard liveSessionID == sessionID else {
            // 启动过程中被取消（切后台 / 清空会话 / 开始任务等）
            liveSpeech.cancel()
            return
        }
        isStartingRecording = false
        isRecordingVoice = true
        isLiveListening = true
        if audioKeeper.isRunning {
            audioKeeper.stop()
        }
        caption = "正在聆听，随时说话（点麦克风暂停）…"
        syncLiveActivity()
    }

    /// 手动结束实时监听：等待当前这句话收尾成 final 后停止监听并恢复保活；用户手动暂停后不自动续听。
    func finishLiveListening() {
        guard isLiveListening, isRecordingVoice, !isTranscribing else { return }
        liveAutoPaused = true
        isTranscribing = true
        // 用户手动暂停监听：放弃还没落地的 partial 试探，最终句只填入输入框。
        cancelPartialSpeculation()
        pendingLiveFinalGoal = nil
        caption = "正在结束语音输入…"
        syncLiveActivity()
        liveSpeech.finish()
    }

    private func handleLiveSpeechEvent(_ event: LiveSpeechEvent) {
        defer { syncLiveActivity() }
        switch event {
        case .partial(let text):
            guard isLiveListening else { return }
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
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if isRunning {
                // partial 即时抢先执行已覆盖同一句：不当作新指令重启，等它自己完成。
                if !trimmed.isEmpty, consumePartialPreemptForFinalIfMatches(trimmed) {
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
                return
            }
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
                    if livePartialSpecInFlight {
                        // 正在进行的 partial 安全试探最多再等 0.6s 落地，再交给完整任务续上。
                        pendingLiveFinalGoal = goal
                        schedulePartialSpeculationTimeout()
                    } else {
                        startTask(goal: goal, origin: .liveFinal)
                    }
                }
            }
        case .failed(let message):
            guard isLiveListening || isStartingRecording else { return }
            liveAutoPaused = true
            cancelPartialSpeculation()
            resetLiveListeningState(revertPartial: false)
            setStatusMessage("语音识别失败：\(message)", style: .error)
        case .ended:
            guard isLiveListening || isStartingRecording else { return }
            cancelPartialSpeculation()
            resetLiveListeningState(revertPartial: false)
        }
    }

    // MARK: - Partial 抢先执行（对齐 macOS early_action_on_partial）

    /// partial 文本到达时尝试抢先执行：
    /// 1) 明确的单步指令（打开 App / URL、回桌面、锁屏、等待）走零模型即时快路径，不等最终句；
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

        // 1) 零模型即时快路径（同一句只触发一次）
        if livePartialPreemptSignature == nil, let cmd = InstantCommandMatcher.match(goal) {
            livePartialPreemptSignature = cmd.raw.lowercased()
            livePartialPreemptGoal = goal
            livePartialPreemptCompletedAt = nil
            livePartialPreemptSummary = nil
            cancelPartialSpeculation()
            resetLivePartialUtteranceState(clearPreempt: false)
            startTask(goal: goal, origin: .partialInstant)
            return
        }
        // 本句已抢先执行过（或正在执行）：等待最终句衔接，不再叠加其它猜测动作。
        guard livePartialPreemptSignature == nil else { return }

        // 2) 快模型安全试探（一条安全动作 / noop）
        maybeStartPartialSpeculation(candidate: goal, rawPartial: rawPartial)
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
        pendingLiveFinalGoal = nil
        let pendingCandidate = livePartialSpecPendingCandidate
        let pendingRaw = livePartialSpecPendingRaw
        livePartialSpecPendingCandidate = nil
        livePartialSpecPendingRaw = nil

        if let pendingFinal {
            guard isLiveListening, !isRunning, !isTranscribing else { return }
            let goal = pendingFinal.trimmingCharacters(in: .whitespacesAndNewlines)
            if !goal.isEmpty {
                startTask(goal: goal, origin: .liveFinal)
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
            let goal = self.pendingLiveFinalGoal
            self.pendingLiveFinalGoal = nil
            guard let goal,
                  !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  self.isLiveListening,
                  !self.isRunning,
                  !self.isTranscribing else { return }
            self.startTask(goal: goal, origin: .liveFinal)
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
    }

    private func resetLivePartialUtteranceState(clearPreempt: Bool) {
        livePartialEarlyAttempts = 0
        livePartialLastAttemptLength = 0
        livePartialSpecPendingCandidate = nil
        livePartialSpecPendingRaw = nil
        pendingLiveFinalGoal = nil
        if clearPreempt {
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
        let wasActive = isLiveListening || isRecordingVoice || isStartingRecording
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
            let message = "无法开始录音：\(Self.describeVoiceError(error))"
            setStatusMessage(message, style: .error)
            restoreKeepAliveAfterRecording()
            syncLiveActivity()
        }
    }

    /// 结束录音 → 调用 ASR 转写 → 把识别文本填入任务输入框；任何失败都显示可见错误。
    func stopRecordingAndTranscribe() async {
        guard isRecordingVoice else { return }
        isRecordingVoice = false
        isTranscribing = true
        caption = "正在识别语音…"
        syncLiveActivity()
        defer {
            isTranscribing = false
            restoreKeepAliveAfterRecording()
            syncLiveActivity()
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
        applyKeepAliveSetting()

        // 语音识别设置变化：重新评估实时监听（开启/切换 provider 时自动开始或停止）。
        if previousASR != sanitized.asr {
            liveAutoPaused = false
        }
        if settings.asr.enabled && isLiveVoiceMode {
            ensureAutoLiveListening()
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

    /// 场景生命周期变化：前台刷新状态并恢复实时监听；退后台时实时监听继续识别（不交出麦克风），
    /// 只有未在实时监听时才由静音保活接管音频。
    func onScenePhaseChange(_ newPhase: ScenePhase) {
        switch newPhase {
        case .active:
            isAppBackgrounded = false
            clearLiveActivityTerminalHold()
            // 回到 App 前台：移除灵动岛/锁屏实时活动（App 内界面本身就是完整状态）。
            liveActivity.end()
            Task { [weak self] in
                await self?.refreshStatus()
            }
            ensureAutoLiveListening()
        case .background:
            isAppBackgrounded = true
            // 灵动岛/锁屏实时活动：inactive 过渡态未能启动时在后台再尝试一次（系统可能拒绝，静默忽略）。
            if liveActivity.isActive {
                liveActivity.update(status: liveActivityStatus)
            } else {
                liveActivity.start(status: liveActivityStatus)
            }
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
            // 是 ActivityKit 允许发起 Live Activity 的时机；灵动岛/锁屏开始展示当前状态。
            liveActivity.start(status: liveActivityStatus)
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
                beginLiveActivityTerminalHold()
                finishKeepAliveIfNeeded()
                ensureAutoLiveListening()
            case .failed(let message):
                isRunning = false
                clearPartialInstantPreemptIfNeeded()
                if !message.isEmpty {
                    setStatusMessage(message, style: .error)
                }
                beginLiveActivityTerminalHold()
                finishKeepAliveIfNeeded()
                ensureAutoLiveListening()
            case .stopped:
                isRunning = false
                clearPartialInstantPreemptIfNeeded()
                if caption.isEmpty || caption == "正在停止…" {
                    caption = "已停止"
                }
                beginLiveActivityTerminalHold()
                finishKeepAliveIfNeeded()
                ensureAutoLiveListening()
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
            if Self.looksLikeErrorCaption(trimmed) {
                setStatusMessage(trimmed, style: .error)
            }

        case .screenshot(let snapshot):
            latestScreenshot = snapshot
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
        default:
            phase = .stopped
            isRunning = false
            if caption.isEmpty || caption == "正在停止…" {
                caption = "已停止"
            }
            beginLiveActivityTerminalHold()
            finishKeepAliveIfNeeded()
            ensureAutoLiveListening()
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
            self.beginLiveActivityTerminalHold()
            self.syncLiveActivity()
            self.ensureAutoLiveListening()
        }
    }

    private func appendStep(_ entry: StepLogEntry) {
        steps.append(entry)
        if steps.count > Self.maxStepCount {
            steps.removeFirst(steps.count - Self.maxStepCount)
        }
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
