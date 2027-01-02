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
    private let ttsKeyAccount = "remote_tts_api_key"
    private static let shortcutsKey = "ms.globalShortcuts"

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
    @Published private(set) var shortcuts: [GlobalHotkeyAction: GlobalShortcut] = [:]
    @Published var brainWSURL: String {
        didSet { defaults.set(brainWSURL, forKey: "ms.brainWSURL") }
    }
    @Published var driveMode: Bool {
        didSet {
            defaults.set(driveMode, forKey: "ms.driveMode")
            session.setDriveMode(driveMode)
            refreshPermissions()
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
    @Published var virtualCursorEnabled: Bool {
        didSet {
            defaults.set(virtualCursorEnabled, forKey: "ms.virtualCursor")
            overlay.virtualCursorEnabled = virtualCursorEnabled
            if !virtualCursorEnabled {
                overlay.hideVirtualCursor()
            }
        }
    }

    // Vision LLM / Realtime API + ASR API config
    @Published var llmDialect: String = "deepseek" // "deepseek" (HTTP VLM) | "openai_realtime" | "gemini_live"
    @Published var llmBaseURL: String = ""
    @Published var llmModel: String = ""
    @Published var llmTokenInput: String = ""
    @Published var hasSavedLLMToken: Bool = false

    @Published var asrMode: String = "local" // "local" | "http"
    @Published var asrLocalProfile: String = "sensevoice-small"
    @Published var asrLocalProfiles: [LocalASRProfileInfo] = []
    @Published var asrEndpoint: String = ""
    @Published var asrModel: String = ""
    @Published var asrTokenInput: String = ""
    @Published var hasSavedASRToken: Bool = false

    // Voice output (TTS) + Multi-monitor display target
    @Published var ttsEnabled: Bool = false
    @Published var ttsMode: String = "native" // "native" | "http"
    @Published var ttsEndpoint: String = ""
    @Published var ttsModel: String = ""
    @Published var ttsVoice: String = ""
    @Published var ttsRate: Double = 1.0
    @Published var ttsTokenInput: String = ""
    @Published var hasSavedTTSToken: Bool = false

    @Published var displayTarget: String = "auto"
    @Published var availableDisplays: [DisplayTargetChoice] = [
        DisplayTargetChoice(id: "auto", name: "Auto (Follow Active Mouse Screen)"),
    ]

    enum ConfigBanner {
        case saved
        case failed(String)
        case notice(String)

        var message: String {
            switch self {
            case .saved: return String(localized: "Saved & applied")
            case .failed(let detail): return String(localized: "Save failed: \(detail)")
            case .notice(let detail): return detail
            }
        }

        var succeeded: Bool {
            if case .saved = self { return true }
            return false
        }
    }

    @Published var configBanner: ConfigBanner? = nil
    @Published var isSavingConfig: Bool = false
    private var appliedVisionDestination: VisionCredentialDestination?

    // Multi-device target (macOS Desktop vs Android Phone via ADB)
    @Published var deviceTarget: String = "auto"
    @Published var adbSerial: String = ""
    @Published var adbDevices: [String] = []

    // macOS Permissions snapshot
    @Published var hasScreenPermission: Bool = false
    @Published var hasAccessibilityPermission: Bool = false
    @Published var hasMicPermission: Bool = false
    @Published var micAuthStatus: AVAuthorizationStatus = .notDetermined
    @Published var screenCaptureBlocked: Bool = false
    @Published var micCaptureBlocked: Bool = false
    @Published var micSilentWarning: Bool = false
    @Published var accessibilityBlocked: Bool = false
    @Published var permissionBannerDismissed: Bool = false

    private var bubbleDismissWork: DispatchWorkItem?
    private var permissionTimer: Timer?
    private var lastScreenRetryAt: Date = .distantPast
    private var cancellables = Set<AnyCancellable>()
    var onToggleBarRequested: (() -> Void)?

    init() {
        let savedWS = defaults.string(forKey: "ms.brainWSURL") ?? MiniSkydiveConstants.defaultBrainWSURL
        self.brainWSURL = savedWS
        self.driveMode = defaults.object(forKey: "ms.driveMode") == nil ? true : defaults.bool(forKey: "ms.driveMode")
        self.letModelSeeOwnWindow = defaults.bool(forKey: "ms.seeOwnWindow")
        self.routeRepliesToCaptions = defaults.bool(forKey: "ms.routeCaptions")
        self.virtualCursorEnabled = defaults.object(forKey: "ms.virtualCursor") == nil ? true : defaults.bool(forKey: "ms.virtualCursor")
        self.llmDialect = defaults.string(forKey: "ms.saved.llmDialect") ?? "deepseek"
        self.llmBaseURL = defaults.string(forKey: "ms.saved.llmBaseURL") ?? ""
        self.llmModel = defaults.string(forKey: "ms.saved.llmModel") ?? ""
        self.asrMode = defaults.string(forKey: "ms.saved.asrMode") ?? "local"
        self.asrLocalProfile = defaults.string(forKey: "ms.saved.asrLocalProfile") ?? "sensevoice-small"
        self.asrEndpoint = defaults.string(forKey: "ms.saved.asrEndpoint") ?? ""
        self.asrModel = defaults.string(forKey: "ms.saved.asrModel") ?? ""
        self.ttsEnabled = defaults.bool(forKey: "ms.saved.ttsEnabled")
        self.ttsMode = defaults.string(forKey: "ms.saved.ttsMode") ?? "native"
        self.ttsEndpoint = defaults.string(forKey: "ms.saved.ttsEndpoint") ?? ""
        self.ttsModel = defaults.string(forKey: "ms.saved.ttsModel") ?? ""
        self.ttsVoice = defaults.string(forKey: "ms.saved.ttsVoice") ?? ""
        self.ttsRate = defaults.object(forKey: "ms.saved.ttsRate") == nil ? 1.0 : defaults.double(forKey: "ms.saved.ttsRate")
        self.displayTarget = defaults.string(forKey: "ms.saved.displayTarget") ?? "auto"
        self.hasSavedLLMToken = KeychainStore.load(account: llmKeyAccount) != nil
        self.hasSavedASRToken = KeychainStore.load(account: asrKeyAccount) != nil
        self.hasSavedTTSToken = KeychainStore.load(account: ttsKeyAccount) != nil

        let url = URL(string: savedWS) ?? URL(string: MiniSkydiveConstants.defaultBrainWSURL)!
        self.session = SkydiveSessionClient(wsURL: url)
        self.session.delegate = self
        if let data = defaults.data(forKey: Self.shortcutsKey),
           let saved = try? JSONDecoder().decode([GlobalHotkeyAction: GlobalShortcut].self, from: data) {
            shortcuts = saved
        }

        overlay.model.routeRepliesToCaptions = routeRepliesToCaptions
        overlay.virtualCursorEnabled = virtualCursorEnabled
        overlay.model.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification))
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.pollPermissionsAndRecover()
                }
            }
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
        hotkeys.start(shortcuts: shortcuts)
        refreshPermissions()
        proactivelyRequestMicIfNeeded()
        proactivelyRequestAccessibilityIfNeeded()
        startPermissionWatchdog()
        bootAndConnect()
    }

    private func proactivelyRequestAccessibilityIfNeeded() {
        guard driveMode, !AXIsProcessTrusted(), !defaults.bool(forKey: "ms.promptedAccessibilityOnce") else { return }
        defaults.set(true, forKey: "ms.promptedAccessibilityOnce")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, self.driveMode, !AXIsProcessTrusted() else { return }
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            self.refreshPermissions()
        }
    }

    /// On fresh macOS installs (`LSUIElement = true`), proactively activate and trigger the native
    /// Microphone TCC prompt immediately instead of waiting for backend WebSocket handshake.
    private func proactivelyRequestMicIfNeeded() {
        guard liveEnabled, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else {
                self.refreshPermissions()
                return
            }
            NSApp.activate(ignoringOtherApps: true)
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.refreshPermissions()
                    if granted && self.liveEnabled && self.connection == .connected && !self.session.micCapture.isRunning {
                        self.session.micCapture.start()
                    }
                }
            }
        }
    }

    func shutdown() {
        permissionTimer?.invalidate()
        permissionTimer = nil
        hotkeys.stop()
        session.disconnect()
        brainLauncher.stopIfOwned()
    }

    func bootAndConnect() {
        let wsURL = parsedWSURL
        session.updateEndpoint(wsURL)
        connection = .connecting
        connectionNote = String(localized: "Starting local runtime...")

        var env: [String: String] = [:]
        if let savedDialect = defaults.string(forKey: "ms.saved.llmDialect"), !savedDialect.isEmpty {
            env["SKYDIVE_DS_DIALECT"] = savedDialect
        }
        if let savedURL = defaults.string(forKey: "ms.saved.llmBaseURL"), !savedURL.isEmpty {
            env["SKYDIVE_API_BASE_URL"] = savedURL
        }
        if let savedModel = defaults.string(forKey: "ms.saved.llmModel"), !savedModel.isEmpty {
            env["SKYDIVE_MODEL"] = savedModel
        }
        if let savedASRMode = defaults.string(forKey: "ms.saved.asrMode"), !savedASRMode.isEmpty {
            env["SKYDIVE_ASR_MODE"] = savedASRMode
        }
        if let savedASRProf = defaults.string(forKey: "ms.saved.asrLocalProfile"), !savedASRProf.isEmpty {
            env["SKYDIVE_ASR_PROFILE"] = savedASRProf
        }
        if defaults.bool(forKey: "ms.saved.ttsEnabled") {
            env["SKYDIVE_TTS_ENABLED"] = "1"
        }
        if let savedTTSMode = defaults.string(forKey: "ms.saved.ttsMode"), !savedTTSMode.isEmpty {
            env["SKYDIVE_TTS_MODE"] = savedTTSMode
        }
        if let savedTTSEndpoint = defaults.string(forKey: "ms.saved.ttsEndpoint"), !savedTTSEndpoint.isEmpty {
            env["SKYDIVE_TTS_URL"] = savedTTSEndpoint
        }
        if let savedTTSModel = defaults.string(forKey: "ms.saved.ttsModel"), !savedTTSModel.isEmpty {
            env["SKYDIVE_TTS_MODEL"] = savedTTSModel
        }
        if let savedTTSVoice = defaults.string(forKey: "ms.saved.ttsVoice"), !savedTTSVoice.isEmpty {
            env["SKYDIVE_TTS_VOICE"] = savedTTSVoice
        }
        if let savedDT = defaults.string(forKey: "ms.saved.displayTarget"), !savedDT.isEmpty {
            env["SKYDIVE_DISPLAY_TARGET"] = savedDT
        }
        if let savedASREndpoint = defaults.string(forKey: "ms.saved.asrEndpoint"), !savedASREndpoint.isEmpty {
            env["SKYDIVE_ASR_URL"] = savedASREndpoint
        }
        if let savedASRModel = defaults.string(forKey: "ms.saved.asrModel"), !savedASRModel.isEmpty {
            env["SKYDIVE_ASR_MODEL"] = savedASRModel
        }
        if let llmTok = KeychainStore.load(account: llmKeyAccount) {
            let cleanTok = Self.sanitizeASCIIIdentifier(llmTok)
            if !cleanTok.isEmpty {
                env["SKYDIVE_API_TOKEN"] = cleanTok
            }
        }
        if let asrTok = KeychainStore.load(account: asrKeyAccount) {
            let cleanAsrTok = Self.sanitizeASCIIIdentifier(asrTok)
            if !cleanAsrTok.isEmpty {
                env["SKYDIVE_ASR_TOKEN"] = cleanAsrTok
            }
        }
        if let ttsTok = KeychainStore.load(account: ttsKeyAccount) {
            let cleanTtsTok = Self.sanitizeASCIIIdentifier(ttsTok)
            if !cleanTtsTok.isEmpty {
                env["SKYDIVE_TTS_TOKEN"] = cleanTtsTok
            }
        }

        Task {
            let outcome = await brainLauncher.ensureRunning(
                wsURL: wsURL,
                extraEnv: env,
                onProgress: { [weak self] msg in
                    Task { @MainActor [weak self] in self?.connectionNote = msg }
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
        Task { await syncDeviceFromBackend(scanADB: false) }
        Task { await refreshAvailableDisplays() }
        Task { await refreshASRProfiles() }
        guard let cfg = await SkydiveSessionClient.fetchRuntimeConfig(wsURL: parsedWSURL) else { return }
        llmDialect = cfg.llmDialect
        llmBaseURL = cfg.llmBaseURL
        llmModel = cfg.llmModel
        appliedVisionDestination = .init(dialect: cfg.llmDialect, baseURL: cfg.llmBaseURL)
        hasSavedLLMToken = cfg.llmHasToken || (KeychainStore.load(account: llmKeyAccount) != nil)
        virtualCursorEnabled = cfg.virtualCursor
        displayTarget = cfg.displayTarget
        asrMode = cfg.asrMode
        asrLocalProfile = cfg.asrLocalProfile
        asrEndpoint = cfg.asrEndpoint
        asrModel = cfg.asrModel
        hasSavedASRToken = cfg.asrHasToken || (KeychainStore.load(account: asrKeyAccount) != nil)
        ttsEnabled = cfg.ttsEnabled
        ttsMode = cfg.ttsMode
        ttsEndpoint = cfg.ttsEndpoint
        ttsModel = cfg.ttsModel
        ttsVoice = cfg.ttsVoice
        ttsRate = cfg.ttsRate
        hasSavedTTSToken = cfg.ttsHasToken || (KeychainStore.load(account: ttsKeyAccount) != nil)
        session.screenCapture.updateCaptureQuality(maxEdge: cfg.captureMaxEdge, jpegQuality: cfg.captureJpegQuality)
        session.screenCapture.updateDisplayTarget(cfg.displayTarget)
    }

    func refreshAvailableDisplays() async {
        var choices: [DisplayTargetChoice] = [
            DisplayTargetChoice(id: "auto", name: "Auto (Follow Active Mouse Screen)"),
        ]
        let url = backendHTTPBase.appendingPathComponent("v1/displays")
        if let (data, resp) = try? await URLSession.shared.data(from: url),
           (resp as? HTTPURLResponse)?.statusCode == 200,
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let list = obj["displays"] as? [[String: Any]] {
            for item in list {
                let idStr = "\(item["id"] ?? "")"
                let name = (item["name"] as? String) ?? "Display \(idStr)"
                if !idStr.isEmpty {
                    choices.append(DisplayTargetChoice(id: idStr, name: name))
                }
            }
        } else {
            for (i, d) in session.screenCapture.currentDisplays().enumerated() {
                choices.append(DisplayTargetChoice(id: "\(d.id)", name: "Display \(i + 1) · \(d.width)×\(d.height)"))
            }
        }
        self.availableDisplays = choices
    }

    func applyDisplayTarget(_ newTarget: String) {
        displayTarget = newTarget
        defaults.set(newTarget, forKey: "ms.saved.displayTarget")
        session.screenCapture.updateDisplayTarget(newTarget)
        let url = backendHTTPBase.appendingPathComponent("v1/displays")
        Task {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["display_target": newTarget])
            _ = try? await URLSession.shared.data(for: req)
        }
    }

    func refreshASRProfiles() async {
        let profs = await SkydiveSessionClient.fetchLocalASRProfiles(wsURL: parsedWSURL)
        if !profs.isEmpty {
            self.asrLocalProfiles = profs
        }
    }

    func selectLocalASRProfile(_ profileId: String) {
        asrLocalProfile = profileId
        defaults.set(profileId, forKey: "ms.saved.asrLocalProfile")
        Task {
            let profs = await SkydiveSessionClient.selectLocalASRProfile(wsURL: parsedWSURL, profileId: profileId)
            if !profs.isEmpty {
                self.asrLocalProfiles = profs
            }
        }
    }

    func toggleTTS() {
        ttsEnabled.toggle()
        let enabledNow = ttsEnabled
        if !enabledNow {
            session.speechOutput.stop()
        }
        defaults.set(enabledNow, forKey: "ms.saved.ttsEnabled")
        let cfgURL = backendHTTPBase.appendingPathComponent("v1/config")
        let stopURL = backendHTTPBase.appendingPathComponent("v1/tts/stop")
        Task {
            var req = URLRequest(url: cfgURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["tts": ["enabled": enabledNow]])
            _ = try? await URLSession.shared.data(for: req)
            if !enabledNow {
                var stopReq = URLRequest(url: stopURL)
                stopReq.httpMethod = "POST"
                _ = try? await URLSession.shared.data(for: stopReq)
            }
        }
    }

    private var backendHTTPBase: URL {
        var comps = URLComponents(url: parsedWSURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        comps.scheme = (comps.scheme == "wss") ? "https" : "http"
        comps.path = ""
        comps.query = nil
        return comps.url ?? URL(string: "http://127.0.0.1:8790")!
    }

    func syncDeviceFromBackend(scanADB: Bool = false) async {
        var comps = URLComponents(url: backendHTTPBase.appendingPathComponent("v1/device"), resolvingAgainstBaseURL: false)
        if scanADB {
            comps?.queryItems = [URLQueryItem(name: "scan_adb", value: "1")]
        }
        guard let url = comps?.url,
              let (data, resp) = try? await URLSession.shared.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        let rawTarget = (obj["configured_target"] as? String) ?? "auto"
        self.deviceTarget = (rawTarget == "android") ? "android" : "auto"
        self.adbSerial = (obj["adb_serial"] as? String) ?? ""
        if let devs = obj["adb_devices"] as? [[String: Any]] {
            self.adbDevices = devs.compactMap { $0["serial"] as? String }
        }
    }

    func applyDeviceTarget(target: String? = nil, serial: String? = nil) {
        let chosenTarget = target ?? deviceTarget
        let chosenSerial = serial ?? adbSerial
        deviceTarget = chosenTarget
        adbSerial = chosenSerial
        let url = backendHTTPBase.appendingPathComponent("v1/device")
        Task {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body: [String: Any] = ["device_target": chosenTarget, "adb_serial": chosenSerial]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            _ = try? await URLSession.shared.data(for: req)
            await syncDeviceFromBackend(scanADB: chosenTarget == "android")
        }
    }

    func openPhoneConsole() {
        let url = backendHTTPBase.appendingPathComponent("console")
        NSWorkspace.shared.open(url)
    }

    private static func sanitizeASCIIIdentifier(_ raw: String) -> String {
        let dashChars: Set<Character> = ["\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{2015}", "\u{2212}", "\u{FE58}", "\u{FE63}", "\u{FF0D}"]
        var normalized = String(raw.map { dashChars.contains($0) ? "-" : $0 })
        normalized = normalized.replacingOccurrences(of: "：", with: ":").replacingOccurrences(of: "／", with: "/")
        // Strip whitespace, zero-width chars, and stray macOS Option-key characters (e.g. Option+S -> 'ß' \xdf)
        let scalars = normalized.unicodeScalars.filter { $0.value >= 0x21 && $0.value <= 0x7E }
        return String(String.UnicodeScalarView(scalars))
    }

    func selectHTTPVisionPreset(_ preset: HTTPVisionPreset) {
        let current = VisionCredentialDestination(dialect: llmDialect, baseURL: llmBaseURL)
        let selected = VisionCredentialDestination(dialect: "deepseek", baseURL: preset.baseURL)
        if current != selected { llmTokenInput = "" }
        llmDialect = "deepseek"
        llmBaseURL = preset.baseURL
        llmModel = preset.model
    }

    func applyConfig(clearLLMToken: Bool = false, clearASRToken: Bool = false, clearTTSToken: Bool = false) {
        guard !isSavingConfig else { return }
        llmBaseURL = Self.sanitizeASCIIIdentifier(llmBaseURL)
        llmModel = Self.sanitizeASCIIIdentifier(llmModel)
        asrEndpoint = Self.sanitizeASCIIIdentifier(asrEndpoint)
        asrModel = Self.sanitizeASCIIIdentifier(asrModel)
        ttsEndpoint = Self.sanitizeASCIIIdentifier(ttsEndpoint)
        ttsModel = Self.sanitizeASCIIIdentifier(ttsModel)
        let newLLMTok = Self.sanitizeASCIIIdentifier(llmTokenInput)
        let newASRTok = Self.sanitizeASCIIIdentifier(asrTokenInput)
        let newTTSTok = Self.sanitizeASCIIIdentifier(ttsTokenInput)

        let destination = VisionCredentialDestination(dialect: llmDialect, baseURL: llmBaseURL)
        // The backend ignores blank URLs rather than clearing the previous endpoint.
        if destination != appliedVisionDestination && llmBaseURL.isEmpty {
            configBanner = .notice(String(localized: "Enter an API address before switching connections."))
            return
        }
        if destination.requiresCredentialDecision(
            previous: appliedVisionDestination,
            hasSavedToken: appliedVisionDestination == nil || hasSavedLLMToken || KeychainStore.load(account: llmKeyAccount) != nil,
            hasReplacement: !newLLMTok.isEmpty,
            clearsToken: clearLLMToken
        ) {
            configBanner = .notice(String(localized: "Enter a key for the new API address or protocol, or clear the saved key before switching."))
            return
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

        if clearTTSToken {
            KeychainStore.delete(account: ttsKeyAccount)
            ttsTokenInput = ""
            hasSavedTTSToken = false
        } else if !newTTSTok.isEmpty {
            KeychainStore.save(account: ttsKeyAccount, secret: newTTSTok)
            ttsTokenInput = ""
            hasSavedTTSToken = true
        }

        isSavingConfig = true
        configBanner = nil

        let effectiveLLMTok: String? = clearLLMToken ? nil : (newLLMTok.isEmpty ? nil : newLLMTok)
        let effectiveASRTok: String? = clearASRToken ? nil : (newASRTok.isEmpty ? nil : newASRTok)
        let effectiveTTSTok: String? = clearTTSToken ? nil : (newTTSTok.isEmpty ? nil : newTTSTok)

        Task {
            let result = await SkydiveSessionClient.postRuntimeConfig(
                wsURL: parsedWSURL,
                llmDialect: llmDialect,
                llmBaseURL: llmBaseURL,
                llmModel: llmModel,
                llmToken: effectiveLLMTok,
                clearLLMToken: clearLLMToken,
                virtualCursor: virtualCursorEnabled,
                displayTarget: displayTarget,
                asrMode: asrMode,
                asrLocalProfile: asrLocalProfile,
                asrEndpoint: asrEndpoint,
                asrModel: asrModel,
                asrToken: effectiveASRTok,
                clearASRToken: clearASRToken,
                ttsEnabled: ttsEnabled,
                ttsMode: ttsMode,
                ttsEndpoint: ttsEndpoint,
                ttsModel: ttsModel,
                ttsVoice: ttsVoice,
                ttsRate: ttsRate,
                ttsToken: effectiveTTSTok,
                clearTTSToken: clearTTSToken
            )
            self.isSavingConfig = false
            switch result {
            case .success(let updated):
                if clearLLMToken {
                    KeychainStore.delete(account: llmKeyAccount)
                } else if let effectiveLLMTok {
                    KeychainStore.save(account: llmKeyAccount, secret: effectiveLLMTok)
                }
                if (clearLLMToken || effectiveLLMTok != nil),
                   Self.sanitizeASCIIIdentifier(self.llmTokenInput) == newLLMTok {
                    self.llmTokenInput = ""
                }
                self.appliedVisionDestination = .init(dialect: updated.llmDialect, baseURL: updated.llmBaseURL)
                self.llmDialect = updated.llmDialect
                self.llmBaseURL = updated.llmBaseURL
                self.llmModel = updated.llmModel
                self.virtualCursorEnabled = updated.virtualCursor
                self.displayTarget = updated.displayTarget
                self.asrMode = updated.asrMode
                self.asrLocalProfile = updated.asrLocalProfile
                self.asrEndpoint = updated.asrEndpoint
                self.asrModel = updated.asrModel
                self.ttsEnabled = updated.ttsEnabled
                self.ttsMode = updated.ttsMode
                self.ttsEndpoint = updated.ttsEndpoint
                self.ttsModel = updated.ttsModel
                self.ttsVoice = updated.ttsVoice
                self.ttsRate = updated.ttsRate
                self.hasSavedLLMToken = updated.llmHasToken
                self.hasSavedASRToken = updated.asrHasToken
                self.hasSavedTTSToken = updated.ttsHasToken
                self.defaults.set(updated.llmDialect, forKey: "ms.saved.llmDialect")
                self.defaults.set(updated.llmBaseURL, forKey: "ms.saved.llmBaseURL")
                self.defaults.set(updated.llmModel, forKey: "ms.saved.llmModel")
                self.defaults.set(updated.displayTarget, forKey: "ms.saved.displayTarget")
                self.defaults.set(updated.asrMode, forKey: "ms.saved.asrMode")
                self.defaults.set(updated.asrLocalProfile, forKey: "ms.saved.asrLocalProfile")
                self.defaults.set(updated.asrEndpoint, forKey: "ms.saved.asrEndpoint")
                self.defaults.set(updated.asrModel, forKey: "ms.saved.asrModel")
                self.defaults.set(updated.ttsEnabled, forKey: "ms.saved.ttsEnabled")
                self.defaults.set(updated.ttsMode, forKey: "ms.saved.ttsMode")
                self.defaults.set(updated.ttsEndpoint, forKey: "ms.saved.ttsEndpoint")
                self.defaults.set(updated.ttsModel, forKey: "ms.saved.ttsModel")
                self.defaults.set(updated.ttsVoice, forKey: "ms.saved.ttsVoice")
                self.defaults.set(updated.ttsRate, forKey: "ms.saved.ttsRate")
                self.session.screenCapture.updateDisplayTarget(updated.displayTarget)
                self.configBanner = .saved
            case .failure(let err):
                self.configBanner = .failed(err.localizedDescription)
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
        micAuthStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        hasMicPermission = (micAuthStatus == .authorized)
        screenCaptureBlocked = !hasScreenPermission || session.screenCapture.permissionDenied
        micCaptureBlocked = liveEnabled && !hasMicPermission
        micSilentWarning = liveEnabled && hasMicPermission && session.micCapture.isDeliveringZeroSilence
        accessibilityBlocked = driveMode && !hasAccessibilityPermission
        if !screenCaptureBlocked && !micCaptureBlocked && !micSilentWarning && !accessibilityBlocked {
            permissionBannerDismissed = false
        }
    }

    func dismissPermissionBanner() {
        permissionBannerDismissed = true
    }

    func retryMicCapture() {
        refreshPermissions()
        guard liveEnabled, hasMicPermission, connection == .connected else { return }
        session.micCapture.retry()
    }

    private func startPermissionWatchdog() {
        permissionTimer?.invalidate()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollPermissionsAndRecover()
            }
        }
    }

    private func pollPermissionsAndRecover() {
        refreshPermissions()
        guard connection == .connected else { return }

        // Only auto-start ScreenCaptureKit when preflight says authorized AND it did not already fail with TCC -3801,
        // so macOS never repeatedly pops the system Screen Recording modal while the user is opening System Settings.
        if hasScreenPermission && !session.screenCapture.permissionDenied && !session.screenCapture.isCapturing &&
            Date().timeIntervalSince(lastScreenRetryAt) >= 4.0 {
            lastScreenRetryAt = Date()
            Task {
                await session.retryScreenCaptureIfNeeded()
                await MainActor.run { self.refreshPermissions() }
            }
        }
        if liveEnabled && hasMicPermission {
            session.micCapture.ensureHealthy()
        }
    }

    func relaunchApp() {
        let bundlePath = Bundle.main.bundleURL.path
        shutdown()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "sleep 0.65 && /usr/bin/open -n \"$1\"", "--", bundlePath]
        try? proc.run()
        NSApp.terminate(nil)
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
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .notDetermined:
            // Activate first so macOS presents the native TCC prompt cleanly without System Settings covering it.
            NSApp.activate(ignoringOtherApps: true)
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.refreshPermissions()
                    if granted && self.liveEnabled && self.connection == .connected {
                        self.session.micCapture.start()
                    } else if !granted {
                        self.openPrivacyPane("Privacy_Microphone")
                    }
                }
            }
        case .denied, .restricted:
            openPrivacyPane("Privacy_Microphone")
        case .authorized:
            retryMicCapture()
        @unknown default:
            openPrivacyPane("Privacy_Microphone")
        }
    }

    func openSoundInputSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    func shortcut(for action: GlobalHotkeyAction) -> GlobalShortcut {
        shortcuts[action] ?? action.defaultShortcut
    }

    func applyShortcuts(_ updated: [GlobalHotkeyAction: GlobalShortcut]) -> Bool {
        guard hotkeys.applyShortcuts(updated) else { return false }
        if shortcuts != updated {
            shortcuts = updated
            if let data = try? JSONEncoder().encode(updated) {
                defaults.set(data, forKey: Self.shortcutsKey)
            }
        }
        return true
    }

    private func wireHotkeys() {
        hotkeys.onToggleVoiceMute = { [weak self] in
            Task { @MainActor [weak self] in self?.toggleLive() }
        }
        hotkeys.onToggleFloatingBar = { [weak self] in
            Task { @MainActor [weak self] in self?.onToggleBarRequested?() }
        }
        hotkeys.onToggleDrawMode = { [weak self] in
            Task { @MainActor [weak self] in self?.overlay.toggleDrawMode() }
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

    nonisolated func sessionDidMoveVirtualCursor(atDisplayPoint point: CGPoint, verb: String) {
        Task { @MainActor in
            self.overlay.showVirtualCursor(atDisplayPoint: point, verb: verb)
        }
    }

    nonisolated func sessionDidChangeActiveDisplay(_ displayId: CGDirectDisplayID) {
        Task { @MainActor in
            self.overlay.moveToDisplay(displayId)
        }
    }

    nonisolated func sessionDidUpdateMicLevel(_ level: Float) {
        Task { @MainActor in
            self.micLevel = level
        }
    }

    nonisolated func sessionDidReceiveError(code: String, message: String) {
        Task { @MainActor in
            self.refreshPermissions()
            if code == "screen" || code == "mic" {
                // Keep the compact permission strip visible rather than spamming transient toast bubbles
                return
            }
            let cleanMsg = message.trimmingCharacters(in: .whitespacesAndNewlines)
            self.presentBubble(
                LiveBubble(text: cleanMsg.isEmpty ? "Request failed" : cleanMsg, isTranscript: false, isFinal: true, usesScreenCaption: false),
                autoDismissAfter: 9.0
            )
        }
    }
}
