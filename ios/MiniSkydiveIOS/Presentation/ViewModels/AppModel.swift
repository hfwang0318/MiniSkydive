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
    @ObservationIgnored private let voiceRecorder: VoiceRecording

    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var currentRunID = UUID()
    /// 录音期间暂停了保活时，转写结束后按开关恢复。
    @ObservationIgnored private var resumeKeepAliveAfterRecording = false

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
    /// 语音输入：正在录音（再次点按麦克风结束并转写）。
    var isRecordingVoice: Bool = false
    /// 语音输入：正在结束录音并调用 ASR 转写。
    var isTranscribing: Bool = false

    // MARK: - 初始化

    init(container: AppContainer) {
        self.container = container
        self.settingsStore = container.settingsStore
        self.ictrlClient = container.ictrlClient
        self.brain = container.brain
        self.audioKeeper = container.audioKeeper
        self.asrService = container.asr
        self.voiceRecorder = container.voiceRecorder
        let loaded = container.settingsStore.load()
        self.settings = loaded
        container.settingsBox.value = loaded
    }

    // MARK: - 计算属性

    /// 模型（OpenAI 兼容）是否已配置（Base URL 与 Model 非空）。
    var llmConfigured: Bool { settings.llm.isConfigured }

    /// 语音识别（ASR）是否已配置。
    var asrConfigured: Bool { settings.asr.isConfigured }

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
        guard !goal.isEmpty else {
            setStatusMessage("请输入任务内容", style: .warning)
            return
        }
        guard settings.llm.isConfigured else {
            setStatusMessage("请先在设置中配置模型 Base URL 与 Model", style: .error)
            return
        }
        if isTranscribing || isStartingRecording {
            setStatusMessage("正在识别语音，请稍候再开始任务", style: .warning)
            return
        }
        cancelRecordingIfNeeded()

        // 丢弃旧任务的事件消费。
        eventTask?.cancel()
        eventTask = nil

        steps.removeAll()
        caption = ""
        latestScreenshot = nil
        statusMessage = nil
        phase = .working(detail: String(goal.prefix(32)))
        isRunning = true
        taskInput = ""
        appendStep(StepLogEntry(step: 0, kind: .user, text: goal))

        if settings.keepAliveEnabled {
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
    }

    /// 停止当前任务。立即在字幕显示「正在停止…」，随后由 `.stopped` 事件收尾为「已停止」。
    func stopTask() {
        let wasRunning = isRunning
        brain.stop()
        if wasRunning {
            caption = "正在停止…"
            appendStep(StepLogEntry(step: steps.last?.step ?? 0, kind: .info, text: "已请求停止任务"))
        }
        // 兜底：若事件流已结束（例如流在 stop 前自然结束），及时复位界面运行状态。
        if !brain.isRunning {
            scheduleStopFallback()
        }
    }

    /// 清空会话：停止任务并清空记忆与界面上的步骤 / 字幕 / 截图 / 提示。
    func clearSession() {
        cancelRecordingIfNeeded()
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
    }

    // MARK: - 语音输入（麦克风 → ASR → 任务输入框）

    /// 麦克风按钮动作：未录音时开始录音，录音中则结束录音并转写。
    func toggleRecording() {
        guard !isTranscribing, !isStartingRecording, !isRunning else { return }
        if isRecordingVoice {
            Task { [weak self] in
                await self?.stopRecordingAndTranscribe()
            }
        } else {
            Task { [weak self] in
                await self?.startRecording()
            }
        }
    }

    /// 开始录音：校验 ASR 配置 → 暂停静音保活 → 启动录音器。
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
        } catch {
            isStartingRecording = false
            let message = "无法开始录音：\(Self.describeVoiceError(error))"
            setStatusMessage(message, style: .error)
            restoreKeepAliveAfterRecording()
        }
    }

    /// 结束录音 → 调用 ASR 转写 → 把识别文本填入任务输入框；任何失败都显示可见错误。
    func stopRecordingAndTranscribe() async {
        guard isRecordingVoice else { return }
        isRecordingVoice = false
        isTranscribing = true
        caption = "正在识别语音…"
        defer {
            isTranscribing = false
            restoreKeepAliveAfterRecording()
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

    /// 取消正在进行的录音（清空会话或开始任务时调用），并恢复保活。
    func cancelRecordingIfNeeded() {
        guard isRecordingVoice else { return }
        voiceRecorder.cancelRecording()
        isRecordingVoice = false
        if caption.hasPrefix("正在录音") { caption = "" }
        restoreKeepAliveAfterRecording()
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

        settingsStore.save(sanitized)
        settings = sanitized
        container.settingsBox.value = sanitized
        applyKeepAliveSetting()
    }

    /// 手动开启保活（会重试上次失败）。
    func startKeepAlive() {
        audioKeeper.start()
    }

    /// 手动停止保活。
    func stopKeepAlive() {
        audioKeeper.stop()
    }

    /// 场景生命周期变化：前台刷新状态；退后台且开启保活时确保静音音频在跑。
    func onScenePhaseChange(_ newPhase: ScenePhase) {
        switch newPhase {
        case .active:
            Task { [weak self] in
                await self?.refreshStatus()
            }
        case .background:
            if settings.keepAliveEnabled, !audioKeeper.isRunning, !isVoiceBusy {
                audioKeeper.start()
            }
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    // MARK: - 事件处理（内部）

    private func ensureKeepAlive() {
        guard settings.keepAliveEnabled else { return }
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
            case .completed:
                isRunning = false
                finishKeepAliveIfNeeded()
            case .failed(let message):
                isRunning = false
                if !message.isEmpty {
                    setStatusMessage(message, style: .error)
                }
                finishKeepAliveIfNeeded()
            case .stopped:
                isRunning = false
                if caption.isEmpty || caption == "正在停止…" {
                    caption = "已停止"
                }
                finishKeepAliveIfNeeded()
            }

        case .step(let entry):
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
    }

    private func handleStreamEnded(runID: UUID) {
        guard currentRunID == runID else { return }
        eventTask = nil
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
            finishKeepAliveIfNeeded()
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
