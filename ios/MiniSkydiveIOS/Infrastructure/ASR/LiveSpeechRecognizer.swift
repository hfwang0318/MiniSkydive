import AVFoundation
import Foundation
import Speech

/// 基于 `AVAudioEngine` + `SFSpeechRecognizer`（`SFSpeechAudioBufferRecognitionRequest`）的实时语音识别。
///
/// - **持续监听**：每句话结束（`isFinal` / 静音 / 达到单句时长上限）后自动为下一句创建新的识别请求，
///   麦克风引擎保持运行，实现「开启后随时听」；每句话通过 `.final` 回调，中间结果通过 `.partial` 实时回调。
/// - **设备端优先**：`requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition`，
///   可用时离线识别、不经过 Apple 服务器，也不依赖任何 API Key。
/// - **自动恢复**：处理音频中断（来电 / Siri）与路由变化（耳机插拔等）后的重新采集。
/// - **时长上限**：`SFSpeechRecognizer` 单次请求约 1 分钟上限，达到 `maxUtteranceDuration`（默认 50s）后
///   自动收尾当前句并续听下一句。
/// - **任务期间暂停/恢复**：`suspend()` 只停止识别、保留音频引擎与已激活的音频会话（音频丢弃），
///   任务结束后 `resume()` 直接续听——App 在后台时 iOS 不允许新开麦克风会话，靠这种方式无缝接续下一轮。
@MainActor
final class LiveSpeechRecognizer: LiveSpeechRecognizing {
    typealias RecognizerFactory = (Locale) -> SFSpeechRecognizer?
    typealias SpeechAuthorizationRequester = (@escaping (SFSpeechRecognizerAuthorizationStatus) -> Void) -> Void
    typealias MicrophonePermissionRequester = (@escaping (Bool) -> Void) -> Void
    typealias AudioEngineFactory = () -> AVAudioEngine

    private let recognizerFactory: RecognizerFactory
    private let speechAuthorizationRequester: SpeechAuthorizationRequester
    private let microphonePermissionRequester: MicrophonePermissionRequester
    private let audioEngineFactory: AudioEngineFactory
    private let maxUtteranceDuration: TimeInterval
    private let finalizeGrace: TimeInterval
    /// 检测到人声后连续静音多久就收尾当前这句（像语音助手的断句停顿）。
    private let silenceTimeout: TimeInterval

    private var recognizer: SFSpeechRecognizer?
    private var audioEngine: AVAudioEngine?
    private let requestBox = BufferRequestBox()
    private var currentTask: SFSpeechRecognitionTask?
    private var onEvent: (@MainActor (LiveSpeechEvent) -> Void)?

    private var isActive = false
    private var isStopping = false
    private var isSessionEnded = false
    /// 任务执行期间暂停识别但保留音频引擎/会话（见 `suspend()` / `resume()`）。
    private var isSuspended = false
    private var utteranceOpen = false
    private var utteranceEnding = false
    private var utteranceGeneration = 0
    private var utteranceText = ""
    private var tapInstalled = false
    private var observers: [NSObjectProtocol] = []
    private var maxUtteranceTask: Task<Void, Never>?
    private var finalizeTask: Task<Void, Never>?
    private var restartTask: Task<Void, Never>?
    private var silenceTask: Task<Void, Never>?

    var isListening: Bool { isActive && !isStopping && !isSessionEnded && !isSuspended }

    init(maxUtteranceDuration: TimeInterval = 50,
         finalizeGrace: TimeInterval = 0.9,
         silenceTimeout: TimeInterval = 1.5,
         recognizerFactory: @escaping RecognizerFactory = { SFSpeechRecognizer(locale: $0) },
         speechAuthorizationRequester: @escaping SpeechAuthorizationRequester = { SFSpeechRecognizer.requestAuthorization($0) },
         microphonePermissionRequester: @escaping MicrophonePermissionRequester = { AVAudioApplication.requestRecordPermission(completionHandler: $0) },
         audioEngineFactory: @escaping AudioEngineFactory = { AVAudioEngine() }) {
        self.maxUtteranceDuration = maxUtteranceDuration
        self.finalizeGrace = finalizeGrace
        self.silenceTimeout = silenceTimeout
        self.recognizerFactory = recognizerFactory
        self.speechAuthorizationRequester = speechAuthorizationRequester
        self.microphonePermissionRequester = microphonePermissionRequester
        self.audioEngineFactory = audioEngineFactory
    }

    // MARK: - LiveSpeechRecognizing

    func start(language: String, onEvent: @escaping @MainActor (LiveSpeechEvent) -> Void) async throws {
        silentReset()

        let localeID = SystemSpeechASRClient.normalizedLocale(language)
        guard let recognizer = recognizerFactory(Locale(identifier: localeID)) else {
            throw ASRError.unavailable("不支持的语言：\(localeID)")
        }
        let speechStatus = await requestSpeechAuthorization()
        guard speechStatus == .authorized else {
            throw ASRError.permissionDenied
        }
        let micGranted = await requestMicrophonePermission()
        guard micGranted else {
            throw ASRError.microphoneDenied
        }
        guard recognizer.isAvailable else {
            throw ASRError.unavailable("当前语言（\(localeID)）暂不可用")
        }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker])
            try session.setActive(true)
        } catch {
            throw ASRError.unavailable("无法启动音频会话：\(error.localizedDescription)")
        }

        let engine = audioEngineFactory()
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw ASRError.unavailable("没有可用的麦克风输入")
        }

        self.recognizer = recognizer
        self.audioEngine = engine
        self.onEvent = onEvent
        isActive = true
        isStopping = false
        isSessionEnded = false
        isSuspended = false
        utteranceOpen = false
        utteranceEnding = false
        utteranceText = ""
        utteranceGeneration += 1

        installTap(on: engine, format: format)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            silentReset()
            throw ASRError.unavailable("无法启动麦克风：\(error.localizedDescription)")
        }

        installObservers(for: engine)
        beginUtterance()
        startSilenceMonitor()
    }

    func finish() {
        guard isActive, !isSessionEnded, !isStopping else { return }
        isStopping = true
        restartTask?.cancel()
        restartTask = nil
        if isSuspended || !utteranceOpen {
            // 两句之间的空档：当前没有在识别的话，直接结束
            endSession()
            return
        }
        endCurrentUtterance(restartNext: false)
    }

    func cancel() {
        silentReset()
    }

    /// 暂停识别但保留音频引擎与音频会话（任务执行期间调用）：
    /// 丢弃当前未收尾的识别请求并停止产出事件，tap 继续运行（音频被丢弃），会话保持活跃；
    /// 这样任务结束调用 `resume()` 时不必在后台重新激活麦克风（iOS 不允许后台新开会话）。
    func suspend() {
        guard isActive, !isSessionEnded, !isStopping, !isSuspended else { return }
        isSuspended = true
        restartTask?.cancel()
        restartTask = nil
        maxUtteranceTask?.cancel()
        maxUtteranceTask = nil
        finalizeTask?.cancel()
        finalizeTask = nil
        utteranceGeneration += 1
        utteranceOpen = false
        utteranceEnding = false
        utteranceText = ""
        requestBox.endCurrentRequest()
        currentTask?.cancel()
        currentTask = nil
    }

    @discardableResult
    func resume() -> Bool {
        guard isActive, !isSessionEnded, !isStopping, isSuspended else { return false }
        isSuspended = false
        if let engine = audioEngine, engine.isRunning, tapInstalled {
            beginUtterance()
            return utteranceOpen
        }
        // 暂停期间音频引擎可能因中断/路由变化被停掉：走恢复流程重建采集并开始识别。
        recoverAudioCapture()
        return isActive && !isSessionEnded && utteranceOpen
    }

    // MARK: - Utterance lifecycle

    private func beginUtterance() {
        guard isActive, !isStopping, !isSessionEnded, !isSuspended, let recognizer else { return }
        utteranceGeneration += 1
        let generation = utteranceGeneration
        utteranceOpen = true
        utteranceEnding = false
        utteranceText = ""
        maxUtteranceTask?.cancel()
        finalizeTask?.cancel()
        finalizeTask = nil

        let request = Self.makeRecognitionRequest(recognizer: recognizer)
        _ = requestBox.swap(request)

        currentTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                self?.handleRecognition(result: result, error: error, generation: generation)
            }
        }

        let duration = maxUtteranceDuration
        maxUtteranceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(duration, 1) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.endCurrentUtterance(restartNext: true)
        }
    }

    /// 主动结束当前这句话：`endAudio()` 让识别器尽快吐出 final；若宽限期内没有 final，则用已有文本兜底收尾。
    private func endCurrentUtterance(restartNext: Bool) {
        guard isActive, !isSessionEnded, utteranceOpen, !utteranceEnding else { return }
        utteranceEnding = true
        maxUtteranceTask?.cancel()
        maxUtteranceTask = nil
        requestBox.endCurrentRequest()

        let grace = finalizeGrace
        finalizeTask?.cancel()
        finalizeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(grace, 0.05) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            guard let self, self.isActive, !self.isSessionEnded else { return }
            self.completeCurrentUtterance(finalText: self.utteranceText, restartNext: restartNext)
        }
    }

    private func completeCurrentUtterance(finalText: String, restartNext: Bool) {
        guard isActive, !isSessionEnded, utteranceOpen else { return }
        utteranceOpen = false
        utteranceEnding = false
        utteranceGeneration += 1
        maxUtteranceTask?.cancel()
        maxUtteranceTask = nil
        finalizeTask?.cancel()
        finalizeTask = nil
        requestBox.endCurrentRequest()
        currentTask?.cancel()
        currentTask = nil

        let trimmed = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            utteranceText = ""
            onEvent?(.final(trimmed))
        }
        // 回调里可能已经取消/停止了监听（例如“识别到后立即开始任务”触发了 cancel）
        guard isActive, !isSessionEnded else { return }

        if restartNext && !isStopping {
            // 留一点间隔再创建下一条识别任务，避免与刚取消的任务重叠
            restartTask?.cancel()
            restartTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled, let self else { return }
                guard self.isActive, !self.isSessionEnded, !self.isStopping, !self.utteranceOpen else { return }
                self.beginUtterance()
            }
        } else if isStopping {
            endSession()
        }
    }

    // MARK: - Recognition callbacks

    private func handleRecognition(result: SFSpeechRecognitionResult?, error: Error?, generation: Int) {
        guard isActive, !isSessionEnded, generation == utteranceGeneration, utteranceOpen else { return }

        if let result {
            let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                utteranceText = text
            }
            if result.isFinal {
                completeCurrentUtterance(finalText: text.isEmpty ? utteranceText : text, restartNext: !isStopping)
                return
            }
            if !isStopping && !utteranceEnding && !text.isEmpty {
                onEvent?(.partial(text))
            }
            return
        }

        if let error {
            handleRecognitionError(error)
        }
    }

    private func handleRecognitionError(_ error: Error) {
        let ns = error as NSError
        let isNoSpeech = ns.domain == "kAFAssistantErrorDomain" && ns.code == 1110
        let isCancelled = (ns.domain == "kAFAssistantErrorDomain" && ns.code == 216)
            || (ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled)

        if isStopping {
            completeCurrentUtterance(finalText: utteranceText, restartNext: false)
            return
        }
        if isNoSpeech {
            // 静音/无语音：保留已识别文本并开始听下一句
            completeCurrentUtterance(finalText: utteranceText, restartNext: true)
            return
        }
        if isCancelled {
            // 非主动取消（例如系统重置了识别任务）：重启下一句
            if utteranceEnding {
                completeCurrentUtterance(finalText: utteranceText, restartNext: true)
            } else {
                utteranceOpen = false
                utteranceGeneration += 1
                requestBox.endCurrentRequest()
                currentTask?.cancel()
                currentTask = nil
                restartTask?.cancel()
                restartTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard !Task.isCancelled, let self else { return }
                    guard self.isActive, !self.isSessionEnded, !self.isStopping, !self.utteranceOpen else { return }
                    self.beginUtterance()
                }
            }
            return
        }
        failSession(ASRError.unavailable(error.localizedDescription).localizedDescription)
    }

    // MARK: - Session end

    private func endSession() {
        guard !isSessionEnded else { return }
        isSessionEnded = true
        isActive = false
        let handler = onEvent
        onEvent = nil
        teardown()
        handler?(.ended)
    }

    private func failSession(_ message: String) {
        guard !isSessionEnded else { return }
        isSessionEnded = true
        isActive = false
        let handler = onEvent
        onEvent = nil
        teardown()
        handler?(.failed(message))
        handler?(.ended)
    }

    /// 无事件清理（取消 / 重新开始前）。
    private func silentReset() {
        isActive = false
        isStopping = true
        isSessionEnded = true
        isSuspended = false
        onEvent = nil
        teardown()
        isStopping = false
        isSessionEnded = false
    }

    private func teardown() {
        isSuspended = false
        maxUtteranceTask?.cancel()
        maxUtteranceTask = nil
        finalizeTask?.cancel()
        finalizeTask = nil
        restartTask?.cancel()
        restartTask = nil
        silenceTask?.cancel()
        silenceTask = nil
        utteranceOpen = false
        utteranceEnding = false
        utteranceGeneration += 1
        utteranceText = ""
        requestBox.endCurrentRequest()
        currentTask?.cancel()
        currentTask = nil
        if let engine = audioEngine {
            if tapInstalled {
                engine.inputNode.removeTap(onBus: 0)
                tapInstalled = false
            }
            if engine.isRunning {
                engine.stop()
            }
        }
        audioEngine = nil
        recognizer = nil
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Audio capture & recovery

    private func installTap(on engine: AVAudioEngine, format: AVAudioFormat) {
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        let box = requestBox
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            box.append(buffer)
        }
        tapInstalled = true
    }

    /// 简易静音断句：设备端 `SFSpeechRecognizer` 在安静后往往迟迟不吐 `isFinal`，
    /// 这里用音频能量检测“有人声后连续静音”，到点主动 `endAudio()` 收尾当前句并续听下一句。
    private func startSilenceMonitor() {
        silenceTask?.cancel()
        silenceTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled, let self else { return }
                self.checkSilence()
            }
        }
    }

    private func checkSilence() {
        guard isActive, !isSessionEnded, !isStopping, !isSuspended, utteranceOpen, !utteranceEnding else { return }
        guard let info = requestBox.silenceSinceLastSpeech(), info.detectedSpeech else { return }
        if info.silence >= silenceTimeout {
            endCurrentUtterance(restartNext: true)
        }
    }

    private func installObservers(for engine: AVAudioEngine) {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            Task { @MainActor [weak self] in
                self?.handleInterruption(note)
            }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleRecovery()
            }
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleRecovery()
            }
        })
    }

    private func handleInterruption(_ note: Notification) {
        guard isActive, !isSessionEnded, !isStopping,
              let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            // 系统占用音频（来电 / Siri 等）：暂停采集，保留监听状态，结束后恢复
            restartTask?.cancel()
            restartTask = nil
            utteranceGeneration += 1
            utteranceOpen = false
            utteranceEnding = false
            utteranceText = ""
            maxUtteranceTask?.cancel()
            maxUtteranceTask = nil
            finalizeTask?.cancel()
            finalizeTask = nil
            requestBox.endCurrentRequest()
            currentTask?.cancel()
            currentTask = nil
            if let engine = audioEngine {
                if tapInstalled {
                    engine.inputNode.removeTap(onBus: 0)
                    tapInstalled = false
                }
                if engine.isRunning {
                    engine.stop()
                }
            }
        case .ended:
            scheduleRecovery()
        @unknown default:
            break
        }
    }

    private func scheduleRecovery() {
        guard isActive, !isSessionEnded, !isStopping else { return }
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            self?.recoverAudioCapture()
        }
    }

    private func recoverAudioCapture() {
        guard isActive, !isSessionEnded, !isStopping, let engine = audioEngine else { return }
        utteranceGeneration += 1
        utteranceOpen = false
        utteranceEnding = false
        utteranceText = ""
        maxUtteranceTask?.cancel()
        maxUtteranceTask = nil
        finalizeTask?.cancel()
        finalizeTask = nil
        requestBox.endCurrentRequest()
        currentTask?.cancel()
        currentTask = nil
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if engine.isRunning {
            engine.stop()
        }
        try? AVAudioSession.sharedInstance().setActive(true)

        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            failSession(ASRError.unavailable("没有可用的麦克风输入").localizedDescription)
            return
        }
        installTap(on: engine, format: format)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            failSession(ASRError.unavailable("无法恢复麦克风：\(error.localizedDescription)").localizedDescription)
            return
        }
        // 任务期间暂停识别（suspend）时只恢复音频采集，不开始识别；等任务结束 resume() 再续听。
        if !isSuspended {
            beginUtterance()
        }
    }

    // MARK: - Permissions & request

    private func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            speechAuthorizationRequester { status in
                continuation.resume(returning: status)
            }
        }
    }

    private func requestMicrophonePermission() async -> Bool {
        await withCheckedContinuation { continuation in
            microphonePermissionRequester { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    private static func makeRecognitionRequest(recognizer: SFSpeechRecognizer) -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if #available(iOS 16.0, *) {
            request.addsPunctuation = true
        }
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        return request
    }
}

// MARK: - Request box

/// 音频 tap 在音频线程回调、识别请求在主线程切换：用锁保护当前请求，保证 append / endAudio 串行；
/// 同时在音频线程计算一帧能量，用于静音断句。
private final class BufferRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var lastLoudTime: TimeInterval = 0
    private var detectedSpeech = false
    /// 人声能量阈值（Float32 采样 RMS，约 -40 dBFS）：低于它视为静音。
    private let loudThreshold: Float = 0.01

    /// 替换当前识别请求并重置每句的语音检测状态。
    func swap(_ newRequest: SFSpeechAudioBufferRecognitionRequest?) -> SFSpeechAudioBufferRecognitionRequest? {
        lock.lock()
        let old = request
        request = newRequest
        lastLoudTime = Self.now()
        detectedSpeech = false
        lock.unlock()
        return old
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        // 暂停识别（suspend）期间没有活动请求：直接丢弃音频，不做能量计算。
        guard let request else {
            lock.unlock()
            return
        }
        let rms = Self.rms(of: buffer)
        request.append(buffer)
        if rms >= loudThreshold {
            lastLoudTime = Self.now()
            detectedSpeech = true
        }
        lock.unlock()
    }

    /// 结束并清空当前识别请求（在锁内调用 endAudio，避免与 append 并发）。
    func endCurrentRequest() {
        lock.lock()
        let old = request
        request = nil
        old?.endAudio()
        lock.unlock()
    }

    /// 返回（距最近一次人声的静音时长，本句是否检测到过人声）；当前没有识别请求时返回 nil。
    func silenceSinceLastSpeech() -> (silence: TimeInterval, detectedSpeech: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        guard request != nil else { return nil }
        return (Self.now() - lastLoudTime, detectedSpeech)
    }

    private static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    private static func rms(of buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        if let channels = buffer.floatChannelData {
            let data = channels[0]
            var sum: Float = 0
            for i in 0..<frames {
                let value = data[i]
                sum += value * value
            }
            return (sum / Float(frames)).squareRoot()
        }
        if let channels = buffer.int16ChannelData {
            let data = channels[0]
            var sum: Float = 0
            for i in 0..<frames {
                let value = Float(data[i]) / 32768.0
                sum += value * value
            }
            return (sum / Float(frames)).squareRoot()
        }
        return 0
    }
}
