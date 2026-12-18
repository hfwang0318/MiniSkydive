import AppKit
import ApplicationServices
import AVFoundation
import Combine
import CoreGraphics
import Foundation
import MiniSkydiveKit
import SwiftUI

/// Central `@MainActor` state store driving the Floating Bar, Menu Bar, Settings, History,
/// OverlayController, BrainLauncher, and SkydiveSessionClient.
@MainActor
final class MiniSkydiveViewModel: ObservableObject {
    private let defaults = UserDefaults.standard
    private let llmKeyAccount = "vision_llm_api_key"
    private let asrKeyAccount = "remote_asr_api_key"

    let brainLauncher = BrainLauncher()
    let session: SkydiveSessionClient
    let overlay = OverlayController()
    let hotkeys = GlobalHotkeyMonitor()

    // Connection & live runtime state
    @Published var connection: ConnectionStatus = .offline
    @Published var connectionNote: String? = nil
    @Published var phase: AgentPhase = .idle
    @Published var phaseLabel: String = "Listening"
    @Published var phaseDetail: String? = nil
    @Published var liveEnabled: Bool = true
    @Published var isSpeaking: Bool = false
    @Published var micLevel: Float = 0
    @Published var draftText: String = ""
    @Published var bubble: LiveBubble? = nil
    @Published var tasks: [TaskRecord] = []
    @Published var activeTask: TaskRecord? = nil

    // Persisted configuration
    @Published var brainWSURL: String {
        didSet { defaults.set(brainWSURL, forKey: "ms.brainWSURL") }
    }
    @Published var driveMode: Bool {
        didSet {
            defaults.set(driveMode, forKey: "ms.driveMode")
            session.setDriveMode(driveMode)
        }
    }
    @Published var letModelSeeOwnWindow: Bool {
        didSet {
            defaults.set(letModelSeeOwnWindow, forKey: "ms.seeOwnWindow")
            session.setIncludeOwnWindows(letModelSeeOwnWindow)
            overlay.setVisibleToCapture(letModelSeeOwnWindow)
        }
    }
    @Published var routeRepliesToCaptions: Bool {
        didSet {
            defaults.set(routeRepliesToCaptions, forKey: "ms.routeCaptions")
            overlay.model.routeRepliesToCaptions = routeRepliesToCaptions
        }
    }

    // Vision LLM + ASR API config
    @Published var llmBaseURL: String = ""
    @Published var llmModel: String = ""
    @Published var llmTokenInput: String = ""
    @Published var hasSavedLLMToken: Bool = false

    @Published var asrMode: String = "local" // "local" | "http"
    @Published var asrEndpoint: String = "https://api.siliconflow.cn/v1/audio/transcriptions"
    @Published var asrModel: String = "FunAudioLLM/SenseVoiceSmall"
    @Published var asrTokenInput: String = ""
    @Published var hasSavedASRToken: Bool = false

    @Published var configBanner: String? = nil
    @Published var isSavingConfig: Bool = false

    // macOS Permissions snapshot
    @Published var hasScreenPermission: Bool = false
    @Published var hasAccessibilityPermission: Bool = false
    @Published var hasMicPermission: Bool = false

    private var bubbleDismissWork: DispatchWorkItem?
    private var cancellables = Set<AnyCancellable>()
    var onToggleBarRequested: (() -> Void)?

    init() {
        let savedWS = defaults.string(forKey: "ms.brainWSURL") ?? MiniSkydiveConstants.defaultBrainWSURL
        self.brainWSURL = savedWS
        self.driveMode = defaults.object(forKey: "ms.driveMode") == nil ? true : defaults.bool(forKey: "ms.driveMode")
        self.letModelSeeOwnWindow = defaults.bool(forKey: "ms.seeOwnWindow")
        self.routeRepliesToCaptions = defaults.bool(forKey: "ms.routeCaptions")
        self.llmBaseURL = defaults.string(forKey: "ms.saved.llmBaseURL") ?? ""
        self.llmModel = defaults.string(forKey: "ms.saved.llmModel") ?? ""
        self.asrMode = defaults.string(forKey: "ms.saved.asrMode") ?? "local"
        self.asrEndpoint = defaults.string(forKey: "ms.saved.asrEndpoint") ?? "https://api.siliconflow.cn/v1/audio/transcriptions"
        self.asrModel = defaults.string(forKey: "ms.saved.asrModel") ?? "FunAudioLLM/SenseVoiceSmall"
        self.hasSavedLLMToken = KeychainStore.load(account: llmKeyAccount) != nil
        self.hasSavedASRToken = KeychainStore.load(account: asrKeyAccount) != nil

        let url = URL(string: savedWS) ?? URL(string: MiniSkydiveConstants.defaultBrainWSURL)!
        self.session = SkydiveSessionClient(wsURL: url)
        self.session.delegate = self

        overlay.model.routeRepliesToCaptions = routeRepliesToCaptions
        overlay.model.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        wireHotkeys()
        refreshPermissions()
    }

    var parsedWSURL: URL {
        URL(string: brainWSURL.trimmingCharacters(in: .whitespacesAndNewlines))
            ?? URL(string: MiniSkydiveConstants.defaultBrainWSURL)!
    }

    func startApp() {
        overlay.install()
        overlay.setVisibleToCapture(letModelSeeOwnWindow)
        hotkeys.start()
        refreshPermissions()
        bootAndConnect()
    }

    func shutdown() {
        hotkeys.stop()
        session.disconnect()
        brainLauncher.stopIfOwned()
    }

    func bootAndConnect() {
        let wsURL = parsedWSURL
        session.updateEndpoint(wsURL)
        connection = .connecting
        connectionNote = "Starting local runtime..."

        var env: [String: String] = [:]
        if let savedURL = defaults.string(forKey: "ms.saved.llmBaseURL"), !savedURL.isEmpty {
            env["SKYDIVE_API_BASE_URL"] = savedURL
        }
        if let savedModel = defaults.string(forKey: "ms.saved.llmModel"), !savedModel.isEmpty {
            env["SKYDIVE_MODEL"] = savedModel
        }
        if let savedASRMode = defaults.string(forKey: "ms.saved.asrMode"), !savedASRMode.isEmpty {
            env["SKYDIVE_ASR_MODE"] = savedASRMode
        }
        if let savedASREndpoint = defaults.string(forKey: "ms.saved.asrEndpoint"), !savedASREndpoint.isEmpty {
            env["SKYDIVE_ASR_URL"] = savedASREndpoint
        }
        if let savedASRModel = defaults.string(forKey: "ms.saved.asrModel"), !savedASRModel.isEmpty {
            env["SKYDIVE_ASR_MODEL"] = savedASRModel
        }
        if let llmTok = KeychainStore.load(account: llmKeyAccount) {
            env["SKYDIVE_API_TOKEN"] = llmTok
        }
        if let asrTok = KeychainStore.load(account: asrKeyAccount) {
            env["SKYDIVE_ASR_TOKEN"] = asrTok
        }

        Task {
            let outcome = await brainLauncher.ensureRunning(
                wsURL: wsURL,
                extraEnv: env,
                onProgress: { [weak self] msg in
                    Task { @MainActor in self?.connectionNote = msg }
                }
            )
            switch outcome {
            case .alreadyRunning, .started:
                self.connectionNote = nil
                await self.syncConfigFromBackend()
                self.session.connect(
                    liveOn: self.liveEnabled,
                    driveMode: self.driveMode,
                    includeOwnWindows: self.letModelSeeOwnWindow
                )
            case .failed(let msg):
                self.connection = .unreachable
                self.connectionNote = msg
            }
        }
    }

    func syncConfigFromBackend() async {
        guard let cfg = await SkydiveSessionClient.fetchRuntimeConfig(wsURL: parsedWSURL) else { return }
        llmBaseURL = cfg.llmBaseURL
        llmModel = cfg.llmModel
        hasSavedLLMToken = cfg.llmHasToken || (KeychainStore.load(account: llmKeyAccount) != nil)
        asrMode = cfg.asrMode
        asrEndpoint = cfg.asrEndpoint
        asrModel = cfg.asrModel
        hasSavedASRToken = cfg.asrHasToken || (KeychainStore.load(account: asrKeyAccount) != nil)
    }

    func applyConfig(clearLLMToken: Bool = false, clearASRToken: Bool = false) {
        let newLLMTok = llmTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let newASRTok = asrTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)

        if clearLLMToken {
            KeychainStore.delete(account: llmKeyAccount)
            llmTokenInput = ""
            hasSavedLLMToken = false
        } else if !newLLMTok.isEmpty {
            KeychainStore.save(account: llmKeyAccount, secret: newLLMTok)
            llmTokenInput = ""
            hasSavedLLMToken = true
        }

        if clearASRToken {
            KeychainStore.delete(account: asrKeyAccount)
            asrTokenInput = ""
            hasSavedASRToken = false
        } else if !newASRTok.isEmpty {
            KeychainStore.save(account: asrKeyAccount, secret: newASRTok)
            asrTokenInput = ""
            hasSavedASRToken = true
        }

        isSavingConfig = true
        configBanner = nil

        let effectiveLLMTok: String? = clearLLMToken ? nil : (newLLMTok.isEmpty ? nil : newLLMTok)
        let effectiveASRTok: String? = clearASRToken ? nil : (newASRTok.isEmpty ? nil : newASRTok)

        Task {
            let result = await SkydiveSessionClient.postRuntimeConfig(
                wsURL: parsedWSURL,
                llmBaseURL: llmBaseURL,
                llmModel: llmModel,
                llmToken: effectiveLLMTok,
                clearLLMToken: clearLLMToken,
                asrMode: asrMode,
                asrEndpoint: asrEndpoint,
                asrModel: asrModel,
                asrToken: effectiveASRTok,
                clearASRToken: clearASRToken
            )
            self.isSavingConfig = false
            switch result {
            case .success(let updated):
                self.llmBaseURL = updated.llmBaseURL
                self.llmModel = updated.llmModel
                self.asrMode = updated.asrMode
                self.asrEndpoint = updated.asrEndpoint
                self.asrModel = updated.asrModel
                self.hasSavedLLMToken = updated.llmHasToken
                self.hasSavedASRToken = updated.asrHasToken
                self.defaults.set(updated.llmBaseURL, forKey: "ms.saved.llmBaseURL")
                self.defaults.set(updated.llmModel, forKey: "ms.saved.llmModel")
                self.defaults.set(updated.asrMode, forKey: "ms.saved.asrMode")
                self.defaults.set(updated.asrEndpoint, forKey: "ms.saved.asrEndpoint")
                self.defaults.set(updated.asrModel, forKey: "ms.saved.asrModel")
                self.configBanner = "Saved & applied"
            case .failure(let err):
                self.configBanner = "Save failed: \(err.localizedDescription)"
            }
        }
    }

    func toggleLive() {
        setLive(!liveEnabled)
    }

    func setLive(_ enabled: Bool) {
        liveEnabled = enabled
        session.setLive(enabled)
        if !enabled {
            isSpeaking = false
            micLevel = 0
        }
    }

    func submitDraft() {
        let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draftText = ""
        session.sendText(text)
    }

    func stopCurrentTask(scope: String = "user") {
        session.sendStop(scope: scope)
        if scope == "escape" {
            liveEnabled = false
            isSpeaking = false
        }
    }

    func dismissBubble() {
        bubbleDismissWork?.cancel()
        bubble = nil
    }

    func rerunTask(_ task: TaskRecord) {
        session.sendTaskAction("task.activate", taskId: task.id)
    }

    func dismissTask(_ task: TaskRecord) {
        session.sendTaskAction("task.dismiss", taskId: task.id)
        if activeTask?.id == task.id {
            activeTask = nil
        }
    }

    func clearCompletedTasks() {
        tasks.removeAll { !$0.isActive }
    }

    func refreshPermissions() {
        hasScreenPermission = CGPreflightScreenCaptureAccess()
        hasAccessibilityPermission = AXIsProcessTrusted()
        hasMicPermission = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    func requestScreenPermission() {
        CGRequestScreenCaptureAccess()
        openPrivacyPane("Privacy_ScreenCapture")
    }

    func requestAccessibilityPermission() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        openPrivacyPane("Privacy_Accessibility")
    }

    func requestMicPermission() {
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
            DispatchQueue.main.async { self?.refreshPermissions() }
        }
    }

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func wireHotkeys() {
        hotkeys.onToggleVoiceMute = { [weak self] in
            Task { @MainActor in self?.toggleLive() }
        }
        hotkeys.onToggleFloatingBar = { [weak self] in
            Task { @MainActor in self?.onToggleBarRequested?() }
        }
        hotkeys.onToggleDrawMode = { [weak self] in
            Task { @MainActor in self?.overlay.toggleDrawMode() }
        }
        hotkeys.onEscapePressed = { [weak self] isDouble in
            Task { @MainActor in
                guard let self else { return }
                if self.overlay.handlesEscape && !isDouble {
                    self.overlay.clearInk()
                }
                if self.activeTask != nil || self.phase == .working || isDouble {
                    self.stopCurrentTask(scope: isDouble ? "escape" : "user")
                }
            }
        }
    }

    private func presentBubble(_ newBubble: LiveBubble, autoDismissAfter seconds: Double?) {
        bubbleDismissWork?.cancel()
        bubble = newBubble
        if let seconds {
            let work = DispatchWorkItem { [weak self] in
                if self?.bubble?.id == newBubble.id {
                    self?.bubble = nil
                }
            }
            bubbleDismissWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }

    /// Backend disconnect/restart kills the remote session, so local active tasks must close visibly instead of spinning forever.
    private func closeTasksAfterDisconnect() {
        var hadActiveTask = activeTask != nil
        if TaskRecovery.stopActiveTasksAfterDisconnect(&tasks) {
            hadActiveTask = true
        }
        activeTask = nil
        if phase == .working {
            phase = liveEnabled ? .listening : .idle
            phaseLabel = liveEnabled ? "Listening" : "Idle"
            phaseDetail = nil
        }
        if hadActiveTask {
            presentBubble(
                LiveBubble(
                    text: "与后端的连接已断开，当前任务已停止。",
                    isTranscript: false,
                    isFinal: true,
                    usesScreenCaption: false
                ),
                autoDismissAfter: 12.0
            )
        }
    }
}

// MARK: - SkydiveSessionDelegate

extension MiniSkydiveViewModel: SkydiveSessionDelegate {
    nonisolated func sessionDidChangeConnection(_ status: ConnectionStatus, detail: String?) {
        Task { @MainActor in
            let wasConnected = self.connection == .connected
            self.connection = status
            self.connectionNote = (status == .connected) ? nil : detail
            if status == .connected {
                await self.syncConfigFromBackend()
            } else if status == .unreachable && wasConnected {
                self.closeTasksAfterDisconnect()
            }
        }
    }

    nonisolated func sessionDidUpdatePhase(_ phase: AgentPhase, label: String, detail: String?) {
        Task { @MainActor in
            self.phase = phase
            self.phaseLabel = detail?.isEmpty == false ? detail! : label
            self.phaseDetail = detail
        }
    }

    nonisolated func sessionDidChangeLiveState(_ on: Bool, provider: String?) {
        Task { @MainActor in
            self.liveEnabled = on
            if !on {
                self.isSpeaking = false
                self.micLevel = 0
            }
        }
    }

    nonisolated func sessionDidUpdateVoiceActivity(speaking: Bool) {
        Task { @MainActor in
            self.isSpeaking = speaking
        }
    }

    nonisolated func sessionDidReceiveTranscript(_ text: String, final: Bool) {
        Task { @MainActor in
            let useCaption = self.routeRepliesToCaptions && text.count <= 140
            if useCaption {
                self.overlay.showCaption(text, ttlMs: final ? 4500 : nil, isTranscript: true)
            }
            self.presentBubble(
                LiveBubble(text: text, isTranscript: true, isFinal: final, usesScreenCaption: useCaption),
                autoDismissAfter: final ? 5.0 : nil
            )
        }
    }

    nonisolated func sessionDidReceiveReply(_ text: String) {
        Task { @MainActor in
            let useCaption = self.routeRepliesToCaptions && text.count <= 180
            if useCaption {
                self.overlay.showCaption(text, ttlMs: 8000, isTranscript: false)
            }
            self.presentBubble(
                LiveBubble(text: text, isTranscript: false, isFinal: true, usesScreenCaption: useCaption),
                autoDismissAfter: text.count > 160 ? nil : 12.0
            )
        }
    }

    nonisolated func sessionDidReceiveInk(_ instruction: InkDrawInstruction) {
        Task { @MainActor in
            self.overlay.applyInk(instruction)
        }
    }

    nonisolated func sessionDidUpdateTask(_ task: TaskRecord) {
        Task { @MainActor in
            if let idx = self.tasks.firstIndex(where: { $0.id == task.id }) {
                self.tasks[idx] = task
            } else {
                self.tasks.insert(task, at: 0)
                if self.tasks.count > 60 {
                    self.tasks.removeLast(self.tasks.count - 60)
                }
            }
            if task.isActive {
                self.activeTask = task
            } else if self.activeTask?.id == task.id {
                self.activeTask = nil
            }
        }
    }

    nonisolated func sessionDidExecuteClick(atDisplayPoint point: CGPoint) {
        Task { @MainActor in
            self.overlay.showClickRipple(atDisplayPoint: point)
        }
    }

    nonisolated func sessionDidUpdateMicLevel(_ level: Float) {
        Task { @MainActor in
            self.micLevel = level
        }
    }

    nonisolated func sessionDidReceiveError(code: String, message: String) {
        Task { @MainActor in
            self.presentBubble(
                LiveBubble(text: "[\(code)] \(message)", isTranscript: false, isFinal: true, usesScreenCaption: false),
                autoDismissAfter: 9.0
            )
        }
    }
}
