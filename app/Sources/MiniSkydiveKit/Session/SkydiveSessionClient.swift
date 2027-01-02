import AppKit
import CoreGraphics
import Foundation

/// Callbacks delivered on the main queue from `SkydiveSessionClient`.
public protocol SkydiveSessionDelegate: AnyObject {
    func sessionDidChangeConnection(_ status: ConnectionStatus, detail: String?)
    func sessionDidUpdatePhase(_ phase: AgentPhase, label: String, detail: String?)
    func sessionDidChangeLiveState(_ on: Bool, provider: String?)
    func sessionDidUpdateVoiceActivity(speaking: Bool)
    func sessionDidReceiveTranscript(_ text: String, final: Bool)
    func sessionDidReceiveReply(_ text: String)
    func sessionDidReceiveInk(_ instruction: InkDrawInstruction)
    func sessionDidUpdateTask(_ task: TaskRecord)
    func sessionDidExecuteClick(atDisplayPoint point: CGPoint)
    func sessionDidMoveVirtualCursor(atDisplayPoint point: CGPoint, verb: String)
    func sessionDidChangeActiveDisplay(_ displayId: CGDirectDisplayID)
    func sessionDidUpdateMicLevel(_ level: Float)
    func sessionDidReceiveError(code: String, message: String)
}

public extension SkydiveSessionDelegate {
    func sessionDidMoveVirtualCursor(atDisplayPoint point: CGPoint, verb: String) {}
    func sessionDidChangeActiveDisplay(_ displayId: CGDirectDisplayID) {}
}

/// A batch may outlive an off/on cycle, so the current toggle alone isn't enough.
struct SessionDriveMode {
    private(set) var enabled = true
    private(set) var revision = 0
    var wireValue: String { enabled ? "drive" : "dry-run" }

    // Explicit, because a memberwise initializer takes the private access of the setters.
    init(enabled: Bool = true) {
        self.enabled = enabled
    }

    mutating func update(_ enabled: Bool) -> [String: Any]? {
        guard self.enabled != enabled else { return nil }
        self.enabled = enabled
        revision += 1
        return ["mode": wireValue, "drive_consent": enabled]
    }

    func allows(_ mode: String, receivedAt revision: Int) -> Bool {
        mode == "dry-run" || (enabled && self.revision == revision)
    }
}

/// Clean-room WebSocket + HTTP client connecting MiniSkydive macOS UI, ScreenCaptureEngine,
/// MicCaptureEngine, SpeechOutputEngine, and QuartzActionExecutor to the Python `skydive-agent` backend.
public final class SkydiveSessionClient: NSObject, URLSessionWebSocketDelegate {
    public weak var delegate: SkydiveSessionDelegate?

    public let screenCapture = ScreenCaptureEngine()
    public let micCapture = MicCaptureEngine()
    public let speechOutput = SpeechOutputEngine()
    public let executor = QuartzActionExecutor()

    private var urlSession: URLSession!
    private var webSocket: URLSessionWebSocketTask?
    private var wsURL: URL
    // Socket lifecycle runs on main. Media callbacks can send from other queues.
    // Serialize socket replacement, capability updates and packet sequence assignment.
    private let socketLock = NSRecursiveLock()
    private var driveMode = SessionDriveMode()
    private var handshakeSent = false
    private var wantLive: Bool = true
    private var includeOwnWindows: Bool = false
    private var isStopped: Bool = true
    private var reconnectAttempt: Int = 0
    private var reconnectTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var sessionId: String = ""
    private var sessionStartTime: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var audioSeq: UInt32 = 0
    private var lastLevelReportTime: CFAbsoluteTime = 0

    public init(wsURL: URL = URL(string: MiniSkydiveConstants.defaultBrainWSURL)!) {
        self.wsURL = wsURL
        super.init()
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        self.urlSession = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        wireMediaCallbacks()
    }

    public func updateEndpoint(_ url: URL) {
        wsURL = url
    }

    public func setDriveMode(_ enabled: Bool) {
        socketLock.withLock {
            guard let change = driveMode.update(enabled), handshakeSent else { return }
            sendJSON(type: "client.state", data: change)
        }
    }

    public func setIncludeOwnWindows(_ include: Bool) {
        guard includeOwnWindows != include else { return }
        includeOwnWindows = include
        if !isStopped {
            Task { await screenCapture.start(includeOwnWindows: include) }
        }
    }

    public func connect(liveOn: Bool, driveMode: Bool, includeOwnWindows: Bool) {
        self.wantLive = liveOn
        socketLock.withLock { self.driveMode = SessionDriveMode(enabled: driveMode) }
        self.includeOwnWindows = includeOwnWindows
        self.isStopped = false
        self.reconnectAttempt = 0
        reconnectTask?.cancel()
        openSocket()
    }

    public func disconnect() {
        isStopped = true
        reconnectTask?.cancel()
        reconnectTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        closeSocket()
        micCapture.stop()
        speechOutput.stop()
        Task { await screenCapture.stop() }
        notifyMain { $0.sessionDidChangeConnection(.offline, detail: nil) }
    }

    public func setLive(_ enabled: Bool) {
        wantLive = enabled
        micCapture.isMuted = !enabled
        if enabled && !isStopped {
            startMic()
            sendJSON(type: "live.start", data: [:])
        } else {
            micCapture.stop()
            speechOutput.stop()
            sendJSON(type: "live.stop", data: [:])
        }
    }

    public func sendText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        speechOutput.stop()
        sendJSON(type: "input.text.append", data: ["text": trimmed])
    }

    public func sendStop(scope: String = "user") {
        speechOutput.stop()
        sendJSON(type: "computer.input.nack", data: ["scope": scope])
    }

    public func sendTaskAction(_ type: String, taskId: String) {
        sendJSON(type: type, data: ["task_id": taskId])
    }

    // MARK: - HTTP Runtime Config (/v1/config)

    public static func httpBaseURL(from wsURL: URL) -> URL {
        var comps = URLComponents(url: wsURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        comps.scheme = (comps.scheme == "wss") ? "https" : "http"
        comps.path = ""
        comps.query = nil
        return comps.url ?? URL(string: MiniSkydiveConstants.defaultBrainHTTPURL)!
    }

    public static func fetchRuntimeConfig(wsURL: URL) async -> BackendRuntimeConfig? {
        let url = httpBaseURL(from: wsURL).appendingPathComponent("v1/config")
        var req = URLRequest(url: url)
        req.timeoutInterval = 3.0
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            let llm = obj["llm"] as? [String: Any] ?? [:]
            let asr = obj["asr"] as? [String: Any] ?? [:]
            let tts = obj["tts"] as? [String: Any] ?? [:]
            let cap = obj["capture"] as? [String: Any] ?? [:]
            return BackendRuntimeConfig(
                llmDialect: (llm["dialect"] as? String) ?? "deepseek",
                llmBaseURL: (llm["base_url"] as? String) ?? (obj["url"] as? String) ?? "",
                llmModel: (llm["model"] as? String) ?? (obj["model"] as? String) ?? "",
                llmHasToken: (llm["has_api_key"] as? Bool) ?? (obj["has_token"] as? Bool) ?? false,
                virtualCursor: (obj["virtual_cursor"] as? Bool) ?? true,
                displayTarget: (cap["display_target"] as? String) ?? (obj["display_target"] as? String) ?? "auto",
                asrMode: (asr["mode"] as? String) ?? "local",
                asrLocalProfile: (asr["local_profile"] as? String) ?? "sensevoice-small",
                asrEndpoint: (asr["endpoint"] as? String) ?? "",
                asrModel: (asr["model"] as? String) ?? "",
                asrHasToken: (asr["has_api_key"] as? Bool) ?? (obj["asr_has_token"] as? Bool) ?? false,
                ttsEnabled: (tts["enabled"] as? Bool) ?? false,
                ttsMode: (tts["mode"] as? String) ?? "native",
                ttsEndpoint: (tts["endpoint"] as? String) ?? "",
                ttsModel: (tts["model"] as? String) ?? "",
                ttsVoice: (tts["voice"] as? String) ?? "",
                ttsRate: (tts["rate"] as? NSNumber)?.doubleValue ?? 1.0,
                ttsHasToken: (tts["has_api_key"] as? Bool) ?? false,
                captureMaxEdge: (cap["max_edge"] as? Int) ?? 1280,
                captureJpegQuality: (cap["jpeg_quality"] as? Int) ?? 58
            )
        } catch {
            return nil
        }
    }

    public static func postRuntimeConfig(
        wsURL: URL,
        llmDialect: String = "deepseek",
        llmBaseURL: String,
        llmModel: String,
        llmToken: String?,
        clearLLMToken: Bool,
        virtualCursor: Bool = true,
        displayTarget: String = "auto",
        asrMode: String,
        asrLocalProfile: String = "sensevoice-small",
        asrEndpoint: String,
        asrModel: String,
        asrToken: String?,
        clearASRToken: Bool,
        ttsEnabled: Bool = false,
        ttsMode: String = "native",
        ttsEndpoint: String = "",
        ttsModel: String = "",
        ttsVoice: String = "",
        ttsRate: Double = 1.0,
        ttsToken: String? = nil,
        clearTTSToken: Bool = false
    ) async -> Result<BackendRuntimeConfig, Error> {
        let url = httpBaseURL(from: wsURL).appendingPathComponent("v1/config")
        var payload: [String: Any] = [
            "dialect": llmDialect.trimmingCharacters(in: .whitespacesAndNewlines),
            "url": llmBaseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            "model": llmModel.trimmingCharacters(in: .whitespacesAndNewlines),
            "virtual_cursor": virtualCursor,
            "display_target": displayTarget,
        ]
        if clearLLMToken {
            payload["token"] = ""
        } else if let tok = llmToken?.trimmingCharacters(in: .whitespacesAndNewlines), !tok.isEmpty {
            payload["token"] = tok
        }

        var asrPayload: [String: Any] = [
            "mode": asrMode,
            "local_profile": asrLocalProfile,
            "endpoint": asrEndpoint.trimmingCharacters(in: .whitespacesAndNewlines),
            "model": asrModel.trimmingCharacters(in: .whitespacesAndNewlines),
        ]
        if clearASRToken {
            asrPayload["token"] = ""
        } else if let atok = asrToken?.trimmingCharacters(in: .whitespacesAndNewlines), !atok.isEmpty {
            asrPayload["token"] = atok
        }
        payload["asr"] = asrPayload

        var ttsPayload: [String: Any] = [
            "enabled": ttsEnabled,
            "mode": ttsMode,
            "endpoint": ttsEndpoint.trimmingCharacters(in: .whitespacesAndNewlines),
            "model": ttsModel.trimmingCharacters(in: .whitespacesAndNewlines),
            "voice": ttsVoice.trimmingCharacters(in: .whitespacesAndNewlines),
            "rate": ttsRate,
        ]
        if clearTTSToken {
            ttsPayload["token"] = ""
        } else if let ttok = ttsToken?.trimmingCharacters(in: .whitespacesAndNewlines), !ttok.isEmpty {
            ttsPayload["token"] = ttok
        }
        payload["tts"] = ttsPayload

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 6.0
        do {
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let msg = String(data: data, encoding: .utf8) ?? "HTTP error"
                return .failure(NSError(domain: "MiniSkydive", code: 10, userInfo: [NSLocalizedDescriptionKey: msg]))
            }
            if let fetched = await fetchRuntimeConfig(wsURL: wsURL) {
                return .success(fetched)
            }
            return .success(BackendRuntimeConfig(
                llmDialect: llmDialect,
                llmBaseURL: llmBaseURL,
                llmModel: llmModel,
                llmHasToken: !clearLLMToken && !(llmToken ?? "").isEmpty,
                virtualCursor: virtualCursor,
                displayTarget: displayTarget,
                asrMode: asrMode,
                asrLocalProfile: asrLocalProfile,
                asrEndpoint: asrEndpoint,
                asrModel: asrModel,
                asrHasToken: !clearASRToken && !(asrToken ?? "").isEmpty,
                ttsEnabled: ttsEnabled,
                ttsMode: ttsMode,
                ttsEndpoint: ttsEndpoint,
                ttsModel: ttsModel,
                ttsVoice: ttsVoice,
                ttsRate: ttsRate,
                ttsHasToken: !clearTTSToken && !(ttsToken ?? "").isEmpty
            ))
        } catch {
            return .failure(error)
        }
    }

    public static func fetchLocalASRProfiles(wsURL: URL) async -> [LocalASRProfileInfo] {
        let url = httpBaseURL(from: wsURL).appendingPathComponent("v1/asr/models")
        var req = URLRequest(url: url)
        req.timeoutInterval = 3.0
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = obj["local_profiles"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { item in
            guard let id = item["id"] as? String, let title = item["title"] as? String else { return nil }
            return LocalASRProfileInfo(
                id: id,
                title: title,
                description: (item["description"] as? String) ?? "",
                approxMB: (item["approx_mb"] as? Int) ?? 220,
                installed: (item["installed"] as? Bool) ?? false,
                downloading: (item["downloading"] as? Bool) ?? false,
                progress: (item["progress"] as? NSNumber)?.doubleValue ?? 0.0
            )
        }
    }

    public static func selectLocalASRProfile(wsURL: URL, profileId: String) async -> [LocalASRProfileInfo] {
        let url = httpBaseURL(from: wsURL).appendingPathComponent("v1/asr/models/select")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 5.0
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["profile": profileId, "download_async": true])
        _ = try? await URLSession.shared.data(for: req)
        return await fetchLocalASRProfiles(wsURL: wsURL)
    }

    // MARK: - Internal Socket Management

    private func closeSocket() {
        socketLock.withLock {
            webSocket?.cancel(with: .goingAway, reason: nil)
            webSocket = nil
            handshakeSent = false
            sessionId = ""
        }
    }

    private func openSocket() {
        guard !isStopped else { return }
        receiveTask?.cancel()
        closeSocket()
        micCapture.stop()

        notifyMain { $0.sessionDidChangeConnection(.connecting, detail: "Connecting to \(self.wsURL.host ?? "127.0.0.1")") }

        let task = urlSession.webSocketTask(with: wsURL)
        task.maximumMessageSize = 32 * 1024 * 1024
        socketLock.withLock {
            sessionStartTime = CFAbsoluteTimeGetCurrent()
            audioSeq = 0
            self.webSocket = task
        }
        task.resume()
    }

    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        guard webSocketTask === self.webSocket else { return }
        reconnectAttempt = 0
        sendHandshake()
        startReceiving(on: webSocketTask)
    }

    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        guard webSocketTask === self.webSocket else { return }
        scheduleReconnect(reason: "Connection closed")
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.webSocket else { return }
        if let error, !isStopped {
            scheduleReconnect(reason: error.localizedDescription)
        }
    }

    private func sendHandshake() {
        let displays = screenCapture.currentDisplays().map { d -> [String: Any] in
            ["id": d.id, "width": d.width, "height": d.height, "scale": d.scale]
        }
        var caps = ["fresh_frame", "virtual_cursor", "tts"]
        if micCapture.voiceProcessingActive {
            caps.append("hardware_aec")
        }
        socketLock.withLock {
            sendJSON(type: "session.create", data: [
                "client": MiniSkydiveConstants.clientName,
                "mode": driveMode.wireValue,
                "modes": ["drive", "dry-run"],
                "displays": displays,
                "capabilities": caps,
            ])
            handshakeSent = true
        }
    }

    private func startReceiving(on task: URLSessionWebSocketTask) {
        receiveTask?.cancel()
        receiveTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, !self.isStopped {
                do {
                    let message = try await task.receive()
                    guard !Task.isCancelled, task === self.webSocket else { return }
                    switch message {
                    case .string(let text):
                        self.handleIncomingJSON(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8), text.first == "{" {
                            self.handleIncomingJSON(text)
                        }
                    @unknown default:
                        break
                    }
                } catch {
                    if task === self.webSocket && !self.isStopped && !Task.isCancelled {
                        self.scheduleReconnect(reason: error.localizedDescription)
                    }
                    break
                }
            }
        }
    }

    private func scheduleReconnect(reason: String) {
        guard !isStopped else { return }
        closeSocket()
        receiveTask?.cancel()
        micCapture.stop()
        Task { await screenCapture.stop() }

        reconnectAttempt += 1
        let delay = min(6.0, pow(1.5, Double(min(reconnectAttempt, 5))) * 0.5)
        notifyMain { $0.sessionDidChangeConnection(.unreachable, detail: reason) }

        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, !self.isStopped else { return }
            self.openSocket()
        }
    }

    private func wireMediaCallbacks() {
        screenCapture.onFrame = { [weak self] jpegData, meta in
            guard let self else { return }
            self.socketLock.lock()
            defer { self.socketLock.unlock() }
            guard self.webSocket != nil else { return }
            let ts = max(0, CFAbsoluteTimeGetCurrent() - self.sessionStartTime)
            let packet = MediaPacketCodec.encode(
                channel: .jpegFrame,
                timestamp: ts,
                sequence: meta.sequence,
                payload: jpegData
            )
            self.sendBinary(packet)
            self.sendJSON(type: "media.frame.meta", data: [
                "seq": Int(meta.sequence),
                "display": meta.displayId,
                "display_bounds": meta.displayBounds,
                "width": meta.width,
                "height": meta.height,
                "changed_rect": meta.changedRect,
                "change_ratio": meta.changeRatio,
            ])
        }

        screenCapture.onActiveDisplayChanged = { [weak self] displayId in
            self?.notifyMain { $0.sessionDidChangeActiveDisplay(displayId) }
        }

        speechOutput.onSpeakingChanged = { [weak self] speaking in
            self?.sendJSON(type: "tts.state", data: ["speaking": speaking])
        }

        micCapture.onError = { [weak self] msg in
            self?.notifyMain { $0.sessionDidReceiveError(code: "mic", message: msg) }
        }

        screenCapture.onError = { [weak self] msg in
            guard let self else { return }
            NSLog("MiniSkydive ScreenCaptureKit warning (%@)", msg)
            if self.screenCapture.permissionDenied {
                self.notifyMain { $0.sessionDidReceiveError(code: "screen", message: msg) }
            }
        }
    }

    private func wireMicrophone(to task: URLSessionWebSocketTask) {
        micCapture.onVoiceProcessingChanged = { [weak self, weak task] active in
            guard let self, let task else { return }
            self.socketLock.withLock {
                guard task === self.webSocket else { return }
                self.sendJSON(type: "client.state", data: ["hardware_aec": active])
            }
        }
        micCapture.onPCMChunk = { [weak self, weak task] pcmData, level in
            guard let self, let task else { return }
            self.socketLock.lock()
            defer { self.socketLock.unlock() }
            guard task === self.webSocket else { return }
            let now = CFAbsoluteTimeGetCurrent()
            if (now - self.lastLevelReportTime) >= 0.05 {
                self.lastLevelReportTime = now
                self.notifyMain { $0.sessionDidUpdateMicLevel(level) }
            }
            guard !pcmData.isEmpty else { return }
            self.audioSeq &+= 1
            let ts = max(0, now - self.sessionStartTime)
            let packet = MediaPacketCodec.encode(
                channel: .pcm24kMono,
                timestamp: ts,
                sequence: self.audioSeq,
                payload: pcmData
            )
            self.sendBinary(packet)
        }
    }

    private func startMic() {
        guard !sessionId.isEmpty, wantLive else { return }
        micCapture.isMuted = false
        micCapture.start()
        socketLock.withLock {
            sendJSON(type: "client.state", data: ["hardware_aec": micCapture.voiceProcessingActive])
        }
    }

    public func retryScreenCaptureIfNeeded() async {
        guard !isStopped, !screenCapture.isCapturing else { return }
        await screenCapture.start(includeOwnWindows: includeOwnWindows)
    }

    // MARK: - Protocol Encoding & Decoding

    private func sendBinary(_ data: Data, completion: (() -> Void)? = nil) {
        socketLock.withLock { webSocket?.send(.data(data)) { _ in completion?() } }
    }

    private func sendJSON(type: String, data: [String: Any]) {
        socketLock.lock()
        defer { socketLock.unlock() }
        guard let ws = webSocket else { return }
        let envelope: [String: Any] = [
            "type": type,
            "id": "cli_\(UUID().uuidString.prefix(12))",
            "session": sessionId,
            "ts": max(0, CFAbsoluteTimeGetCurrent() - sessionStartTime),
            "data": data,
        ]
        guard let encoded = try? JSONSerialization.data(withJSONObject: envelope),
              let text = String(data: encoded, encoding: .utf8) else {
            return
        }
        ws.send(.string(text)) { _ in }
    }

    public static func parseInkInstruction(from data: [String: Any]) -> InkDrawInstruction? {
        guard let shape = data["shape"] as? String else { return nil }
        let params = data["params"] as? [String: Any] ?? [:]

        func parsePoints(_ raw: Any?) -> [[Double]] {
            guard let arr = raw as? [[Any]] else { return [] }
            return arr.compactMap { pair -> [Double]? in
                guard pair.count >= 2,
                      let x = toDouble(pair[0]),
                      let y = toDouble(pair[1]) else { return nil }
                return [x, y]
            }
        }

        return InkDrawInstruction(
            shape: shape.lowercased(),
            color: data["color"] as? String,
            ttlMs: (data["ttl_ms"] as? NSNumber)?.intValue,
            text: params["text"] as? String,
            points: parsePoints(params["points"]),
            normPoints: parsePoints(params["norm_points"]),
            frameWidth: toDouble(params["frame_w"]) ?? 0,
            frameHeight: toDouble(params["frame_h"]) ?? 0,
            width: toDouble(params["width"]),
            x: toDouble(params["x"]),
            y: toDouble(params["y"]),
            nx: toDouble(params["nx"]),
            ny: toDouble(params["ny"]),
            bg: (params["bg"] as? Bool) ?? true
        )
    }

    private static func toDouble(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }

    private func handleIncomingJSON(_ rawText: String) {
        guard let data = rawText.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else {
            return
        }
        let d = obj["data"] as? [String: Any] ?? [:]

        switch type {
        case "session.created":
            guard let task = webSocket else { return }
            socketLock.withLock { sessionId = (d["session"] as? String) ?? "" }
            wireMicrophone(to: task)
            notifyMain { $0.sessionDidChangeConnection(.connected, detail: d["provider"] as? String) }
            Task { await screenCapture.start(includeOwnWindows: includeOwnWindows) }
            if wantLive {
                startMic()
                sendJSON(type: "live.start", data: [:])
            }

        case "computer.label.updated":
            let label = (d["label"] as? String) ?? "Idle"
            let detail = d["detail"] as? String
            let phase: AgentPhase = {
                switch label.lowercased() {
                case "listening": return .listening
                case "working", "thinking", "acting": return .working
                case "paused": return .paused
                case "error": return .error
                default: return .idle
                }
            }()
            notifyMain { $0.sessionDidUpdatePhase(phase, label: label, detail: detail) }

        case "live.state":
            let on = (d["on"] as? Bool) ?? false
            wantLive = on
            micCapture.isMuted = !on
            if on { startMic() } else { micCapture.stop() }
            notifyMain { $0.sessionDidChangeLiveState(on, provider: d["provider"] as? String) }

        case "live.activity":
            let speaking = (d["active"] as? Bool) ?? false
            notifyMain { $0.sessionDidUpdateVoiceActivity(speaking: speaking) }

        case "live.transcript":
            let text = (d["text"] as? String) ?? ""
            let isFinal = (d["final"] as? Bool) ?? true
            if !text.isEmpty {
                notifyMain { $0.sessionDidReceiveTranscript(text, final: isFinal) }
            }

        case "say":
            let text = (d["text"] as? String) ?? ""
            if !text.isEmpty {
                notifyMain { $0.sessionDidReceiveReply(text) }
            }

        case "tts.speak":
            let mode = (d["mode"] as? String) ?? "native"
            let text = (d["text"] as? String) ?? ""
            let rate = (d["rate"] as? NSNumber)?.doubleValue ?? 1.0
            let voice = (d["voice"] as? String) ?? ""
            if mode == "http",
               let b64 = d["audio_base64"] as? String,
               let audioData = Data(base64Encoded: b64),
               !audioData.isEmpty {
                speechOutput.playAudioData(audioData)
            } else if !text.isEmpty {
                speechOutput.speakNative(text: text, rate: rate, preferredVoice: voice)
            }

        case "tts.stop":
            speechOutput.stop()

        case "display.target.updated":
            if let dt = d["display_target"] as? String {
                screenCapture.updateDisplayTarget(dt)
            }

        case "ink.draw":
            if let instruction = Self.parseInkInstruction(from: d) {
                notifyMain { $0.sessionDidReceiveInk(instruction) }
            }

        case "cursor.move":
            if let nx = (d["nx"] as? NSNumber)?.doubleValue,
               let ny = (d["ny"] as? NSNumber)?.doubleValue {
                let dispId = (d["display"] as? NSNumber).map { CGDirectDisplayID($0.intValue) } ?? screenCapture.activeDisplayId
                let bounds = CGDisplayBounds(dispId)
                let pt = CGPoint(
                    x: bounds.origin.x + CGFloat(min(max(0.0, nx), 1.0)) * bounds.width,
                    y: bounds.origin.y + CGFloat(min(max(0.0, ny), 1.0)) * bounds.height
                )
                let verb = (d["verb"] as? String) ?? "move"
                notifyMain { $0.sessionDidMoveVirtualCursor(atDisplayPoint: pt, verb: verb) }
            }

        case "task.updated":
            guard let tid = d["task_id"] as? String else { return }
            let record = TaskRecord(
                id: tid,
                title: (d["title"] as? String) ?? "Task",
                state: (d["state"] as? String) ?? "active",
                notes: (d["notes"] as? [String]) ?? []
            )
            notifyMain { $0.sessionDidUpdateTask(record) }

        case "media.frame.request":
            let requestId = (d["request_id"] as? String) ?? ""
            Task { [weak self] in
                guard let self else { return }
                guard let (data, meta) = await self.screenCapture.captureFreshFrame() else {
                    self.sendJSON(type: "media.frame.result", data: ["request_id": requestId, "ok": false])
                    return
                }
                let ts = self.socketLock.withLock { max(0, CFAbsoluteTimeGetCurrent() - self.sessionStartTime) }
                let packet = MediaPacketCodec.encode(
                    channel: .jpegFrame,
                    timestamp: ts,
                    sequence: meta.sequence,
                    payload: data
                )
                self.sendBinary(packet) { [weak self] in
                    self?.sendJSON(type: "media.frame.result", data: [
                        "request_id": requestId,
                        "ok": true,
                        "seq": Int(meta.sequence),
                        "display": meta.displayId,
                        "display_bounds": meta.displayBounds,
                    ])
                }
            }

        case "computer.commands":
            let receivedMode = socketLock.withLock { driveMode }
            let cmdsRaw = d["cmds"] as? [[String: Any]] ?? []
            let cmds: [IncomingCommand] = cmdsRaw.compactMap { item in
                guard let cmdId = item["cmd_id"] as? String,
                      let line = item["line"] as? String else { return nil }
                let seq = UInt32((item["frame_seq"] as? NSNumber)?.intValue ?? 0)
                let mode = (item["mode"] as? String) ?? receivedMode.wireValue
                let target = item["target"] as? [String: Any]
                let disp = (target?["display"] as? NSNumber)?.intValue
                return IncomingCommand(cmdId: cmdId, line: line, frameSeq: seq, mode: mode, displayId: disp)
            }
            guard !cmds.isEmpty else { return }
            Task { [weak self] in
                guard let self else { return }
                var results: [[String: Any]] = []
                for cmd in cmds {
                    let current = self.socketLock.withLock { self.driveMode }
                    guard current.allows(cmd.mode, receivedAt: receivedMode.revision) else {
                        results.append(["cmd_id": cmd.cmdId, "ok": false, "error": "drive_mode_changed"])
                        continue
                    }
                    let frameSz = self.screenCapture.latestFrameSize
                    let dispId = self.screenCapture.activeDisplayId
                    if let parsed = QuartzActionExecutor.parse(line: cmd.line) {
                        let bounds = CGDisplayBounds(cmd.displayId.map { CGDirectDisplayID($0) } ?? dispId)
                        let pointerInfo: (pt: CGPoint, isClick: Bool, verb: String)? = {
                            switch parsed {
                            case .move(let x, let y):
                                return (QuartzActionExecutor.mapToDisplayPoint(x: x, y: y, frameSize: frameSz, displayBounds: bounds), false, "move")
                            case .click(let x, let y, _, _):
                                return (QuartzActionExecutor.mapToDisplayPoint(x: x, y: y, frameSize: frameSz, displayBounds: bounds), true, "click")
                            case .drag(let x1, let y1, _, _):
                                return (QuartzActionExecutor.mapToDisplayPoint(x: x1, y: y1, frameSize: frameSz, displayBounds: bounds), true, "drag")
                            case .scroll(let x, let y, _, _):
                                return (QuartzActionExecutor.mapToDisplayPoint(x: x, y: y, frameSize: frameSz, displayBounds: bounds), false, "scroll")
                            default:
                                return nil
                            }
                        }()
                        if let info = pointerInfo {
                            self.notifyMain {
                                $0.sessionDidMoveVirtualCursor(atDisplayPoint: info.pt, verb: info.verb)
                                if info.isClick {
                                    $0.sessionDidExecuteClick(atDisplayPoint: info.pt)
                                }
                            }
                        }
                    }
                    let outcome = await self.executor.execute(
                        command: cmd,
                        frameSize: frameSz,
                        displayId: dispId
                    )
                    results.append(Self.commandResultEntry(for: outcome))
                }
                self.sendJSON(type: "computer.command.results", data: ["results": results])
            }

        case "error":
            let code = (d["code"] as? String) ?? "runtime"
            let message = (d["message"] as? String) ?? "Unknown error"
            notifyMain { $0.sessionDidReceiveError(code: code, message: message) }

        default:
            break
        }
    }

    /// Serialize one executed command outcome for `computer.command.results`.
    /// Pointer actions include `actual_point` with the global logical display point actually posted
    /// plus normalized `nx`/`ny` (0..1 within the captured frame) so the runtime can draw the
    /// confirmation crosshair at the real landing point rather than the requested coordinate.
    static func commandResultEntry(for outcome: CommandOutcome) -> [String: Any] {
        var entry: [String: Any] = ["cmd_id": outcome.cmdId, "ok": outcome.ok]
        if let err = outcome.error { entry["error"] = err }
        if let point = outcome.actualPoint {
            var payload: [String: Any] = [
                "x": Double(point.x),
                "y": Double(point.y),
            ]
            if let norm = outcome.actualNormalized {
                payload["nx"] = Double(norm.x)
                payload["ny"] = Double(norm.y)
            }
            if let display = outcome.actualDisplayId {
                payload["display"] = display
            }
            entry["actual_point"] = payload
        }
        return entry
    }

    private func notifyMain(_ block: @escaping (SkydiveSessionDelegate) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let delegate = self?.delegate else { return }
            block(delegate)
        }
    }
}
