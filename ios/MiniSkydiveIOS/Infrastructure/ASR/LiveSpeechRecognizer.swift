import AVFoundation
import Foundation
import os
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
/// - **任务期间持续监听**：任务运行时不停止识别，AppModel 忽略中间结果，新收尾的一句作为新指令
///   中止当前任务（barge-in）——这样任务在后台跑完也能继续听下一轮，无需重新开启麦克风会话。
@MainActor
final class LiveSpeechRecognizer: LiveSpeechRecognizing {
    typealias RecognizerFactory = (Locale) -> SFSpeechRecognizer?
    typealias SpeechAuthorizationRequester = (@escaping (SFSpeechRecognizerAuthorizationStatus) -> Void) -> Void
    typealias MicrophonePermissionRequester = (@escaping (Bool) -> Void) -> Void
    typealias AudioEngineFactory = () -> AVAudioEngine

    /// 内置 `contextualStrings`：高频 App 名、支付/下单敏感词、报告中的商品词与常见购物词。
    /// 注意：`contextualStrings` 在设备端识别与服务器识别上的命中效果不同（设备端通常收益更明显，
    /// 服务器端可能受模型与配额影响），需真机验证。
    static let defaultContextualStrings: [String] = [
        // 高频 App 名
        "美团", "美团外卖", "美团买菜", "美图秀秀", "微信", "企业微信", "微信支付",
        "支付宝", "备忘录", "设置", "系统设置", "相机", "相册", "淘宝", "天猫",
        "京东", "拼多多", "小红书", "抖音", "哔哩哔哩", "高德地图", "百度地图",
        "百度网盘", "腾讯会议", "钉钉", "飞书", "QQ", "微博", "知乎", "网易云音乐",
        "饿了么", "浏览器", "Safari", "闹钟", "日历", "时钟", "计算器", "音乐",
        "电话", "信息", "提醒事项", "健康", "App Store", "地图", "邮件", "文件",
        // 支付 / 下单 / 结算
        "支付", "付款", "极速支付", "立即支付", "确认支付", "去支付", "确认付款",
        "转账", "下单", "提交订单", "结算", "去结算", "确认下单", "立即付款",
        "支付密码", "免密支付", "确认支付并下单", "找人付", "立即购买",
        "加入购物车", "提交", "确认",
        // 商品词（报告中的 ASR 误识别案例）与常见购物词
        "粑粑柑", "粑粑蛋", "宝宝柑", "粑粑单", "粑粑粑粑柑", "购物车", "商品",
        "数量", "规格", "斤装", "包邮", "优惠券", "满减", "运费", "收货地址",
        "默认地址", "新增地址", "查看物流", "退款", "售后"
    ]

    /// 合并内置与追加词表并去重（保持顺序、去空白）。
    static func mergedContextualStrings(base: [String] = defaultContextualStrings,
                                        extra: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for word in base + extra {
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private static let logger = Logger(subsystem: "ai.miniskydive.ios", category: "asr")

    private let recognizerFactory: RecognizerFactory
    private let speechAuthorizationRequester: SpeechAuthorizationRequester
    private let microphonePermissionRequester: MicrophonePermissionRequester
    private let audioEngineFactory: AudioEngineFactory
    private let maxUtteranceDuration: TimeInterval
    private let finalizeGrace: TimeInterval
    /// 检测到人声后连续静音多久就收尾当前这句（像语音助手的断句停顿）。
    private let silenceTimeout: TimeInterval
    private let baseContextualStrings: [String]
    private let textLogPrivacy: SpeechTextLogPrivacy
    private let diagnosticHandler: ((SpeechDiagnosticEvent) -> Void)?
    private var extraContextualStrings: [String] = []

    private var recognizer: SFSpeechRecognizer?
    private var audioEngine: AVAudioEngine?
    private let requestBox = BufferRequestBox()
    private var currentTask: SFSpeechRecognitionTask?
    private var onEvent: (@MainActor (LiveSpeechEvent) -> Void)?
    private var tracker: SpeechDiagnosticTracker
    private var lastPartialConfidenceValue: Double?
    private var lastFinalConfidenceValue: Double?
    private(set) var lastDiagnosticEvent: SpeechDiagnosticEvent?

    private var isActive = false
    private var isStopping = false
    private var isSessionEnded = false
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

    var isListening: Bool { isActive && !isStopping && !isSessionEnded }

    /// 当前麦克风输入音量（0…1，来自每帧 RMS 的对数映射），用于语音球随音量形变与脉动。
    var audioLevel: Double { Double(requestBox.currentLevel()) }

    /// 把音频帧 RMS 映射为 0…1 的可见音量：以 dB 计，约 -52 dB 为 0、-14 dB 为 1。
    /// 相比线性 `rms * k`，正常说话（RMS 约 0.01–0.15）也能覆盖足够宽的可见幅度。
    nonisolated static func normalizedAudioLevel(rms: Float) -> Float {
        guard rms > 0 else { return 0 }
        let db = Float(20.0 * log10(Double(max(rms, 1e-5))))
        let normalized = (db + 52.0) / 38.0
        return min(max(normalized, 0), 1)
    }

    init(maxUtteranceDuration: TimeInterval = 50,
         finalizeGrace: TimeInterval = 0.9,
         silenceTimeout: TimeInterval = 1.5,
         contextualStrings: [String] = LiveSpeechRecognizer.defaultContextualStrings,
         textLogPrivacy: SpeechTextLogPrivacy = .default,
         diagnosticHandler: ((SpeechDiagnosticEvent) -> Void)? = nil,
         recognizerFactory: @escaping RecognizerFactory = { SFSpeechRecognizer(locale: $0) },
         speechAuthorizationRequester: @escaping SpeechAuthorizationRequester = { SFSpeechRecognizer.requestAuthorization($0) },
         microphonePermissionRequester: @escaping MicrophonePermissionRequester = { AVAudioApplication.requestRecordPermission(completionHandler: $0) },
         audioEngineFactory: @escaping AudioEngineFactory = { AVAudioEngine() }) {
        self.maxUtteranceDuration = maxUtteranceDuration
        self.finalizeGrace = finalizeGrace
        self.silenceTimeout = silenceTimeout
        self.baseContextualStrings = contextualStrings
        self.textLogPrivacy = textLogPrivacy
        self.diagnosticHandler = diagnosticHandler
        self.recognizerFactory = recognizerFactory
        self.speechAuthorizationRequester = speechAuthorizationRequester
        self.microphonePermissionRequester = microphonePermissionRequester
        self.audioEngineFactory = audioEngineFactory
        self.tracker = SpeechDiagnosticTracker(
            privacy: textLogPrivacy,
            silenceTimeout: silenceTimeout,
            finalizeGrace: finalizeGrace
        )
    }

    // MARK: - Diagnostics / contextualStrings

    /// 当前生效的识别偏置词（内置 + 追加）。
    var contextualStrings: [String] {
        Self.mergedContextualStrings(base: baseContextualStrings, extra: extraContextualStrings)
    }

    var lastPartialConfidence: Double? { lastPartialConfidenceValue }
    var lastFinalConfidence: Double? { lastFinalConfidenceValue }

    /// 追加识别偏置词，在下一次创建识别请求时生效。
    func updateContextualStrings(_ extra: [String]) {
        extraContextualStrings = extra
    }

    private func emitDiagnostic(_ event: SpeechDiagnosticEvent) {
        lastDiagnosticEvent = event
        Self.logger.info("\(event.logMetadata, privacy: .public) text=\"\(event.textSummary, privacy: .private)\"")
        diagnosticHandler?(event)
    }

    /// 记录一次识别文本的诊断事件并更新 `lastPartialConfidence` / `lastFinalConfidence`。
    /// 真实回调（`handleRecognition`）与单元测试共用此入口，保证日志钩子、隐私摘要与置信度暴露一致。
    @discardableResult
    func recordRecognitionDiagnostic(text: String,
                                     isFinal: Bool,
                                     segmentConfidences: [Double],
                                     generation: Int? = nil,
                                     at date: Date = Date()) -> SpeechDiagnosticEvent {
        let gen = generation ?? utteranceGeneration
        let event: SpeechDiagnosticEvent
        if isFinal {
            event = tracker.recordFinal(
                text: text,
                confidences: segmentConfidences,
                at: date,
                generation: gen,
                trigger: "systemFinal"
            )
            lastFinalConfidenceValue = tracker.lastFinalConfidence?.average
        } else {
            event = tracker.recordPartial(
                text: text,
                confidences: segmentConfidences,
                at: date,
                generation: gen
            )
            lastPartialConfidenceValue = tracker.lastPartialConfidence?.average
        }
        emitDiagnostic(event)
        return event
    }

    private func makeTracker(for recognizer: SFSpeechRecognizer) -> SpeechDiagnosticTracker {
        let onDevice = recognizer.supportsOnDeviceRecognition
        return SpeechDiagnosticTracker(
            privacy: textLogPrivacy,
            silenceTimeout: silenceTimeout,
            finalizeGrace: finalizeGrace,
            source: SpeechDiagnosticTracker.sourceName(requiresOnDeviceRecognition: onDevice),
            requiresOnDeviceRecognition: onDevice
        )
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
        utteranceOpen = false
        utteranceEnding = false
        utteranceText = ""
        utteranceGeneration += 1
        tracker = makeTracker(for: recognizer)
        lastPartialConfidenceValue = nil
        lastFinalConfidenceValue = nil
        emitDiagnostic(tracker.marker(
            kind: .sessionStarted,
            at: Date(),
            generation: utteranceGeneration,
            trigger: "start",
            detail: language
        ))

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
        if !utteranceOpen {
            // 两句之间的空档：当前没有在识别的话，直接结束
            endSession()
            return
        }
        endCurrentUtterance(restartNext: false, trigger: "finish")
    }

    func cancel() {
        silentReset()
    }

    // MARK: - Utterance lifecycle

    private func beginUtterance() {
        guard isActive, !isStopping, !isSessionEnded, let recognizer else { return }
        utteranceGeneration += 1
        let generation = utteranceGeneration
        utteranceOpen = true
        utteranceEnding = false
        utteranceText = ""
        maxUtteranceTask?.cancel()
        finalizeTask?.cancel()
        finalizeTask = nil

        let request = Self.makeRecognitionRequest(
            recognizer: recognizer,
            contextualStrings: contextualStrings
        )
        _ = requestBox.swap(request)
        tracker.beginUtterance(at: Date(), generation: generation)
        lastPartialConfidenceValue = nil

        currentTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                self?.handleRecognition(result: result, error: error, generation: generation)
            }
        }

        let duration = maxUtteranceDuration
        maxUtteranceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(duration, 1) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.endCurrentUtterance(restartNext: true, trigger: "maxDuration")
        }
    }

    /// 主动结束当前这句话：`endAudio()` 让识别器尽快吐出 final；若宽限期内没有 final，则用已有文本兜底收尾。
    private func endCurrentUtterance(restartNext: Bool, trigger: String = "finish") {
        guard isActive, !isSessionEnded, utteranceOpen, !utteranceEnding else { return }
        utteranceEnding = true
        maxUtteranceTask?.cancel()
        maxUtteranceTask = nil
        requestBox.endCurrentRequest()

        if trigger == "silenceTimeout" || trigger == "maxDuration" {
            let kind: SpeechDiagnosticEvent.Kind = trigger == "silenceTimeout" ? .silenceTimeout : .maxDuration
            emitDiagnostic(tracker.marker(
                kind: kind,
                at: Date(),
                generation: utteranceGeneration,
                trigger: trigger
            ))
        }

        let grace = finalizeGrace
        finalizeTask?.cancel()
        finalizeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(grace, 0.05) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            guard let self, self.isActive, !self.isSessionEnded else { return }
            let finalTrigger = (trigger == "silenceTimeout" || trigger == "maxDuration") ? "finalizeGrace" : trigger
            self.completeCurrentUtterance(
                finalText: self.utteranceText,
                restartNext: restartNext,
                trigger: finalTrigger
            )
        }
    }

    private func completeCurrentUtterance(finalText: String,
                                          restartNext: Bool,
                                          trigger: String,
                                          confidences: [Double] = []) {
        guard isActive, !isSessionEnded, utteranceOpen else { return }
        utteranceOpen = false
        utteranceEnding = false
        let completedGeneration = utteranceGeneration
        utteranceGeneration += 1
        maxUtteranceTask?.cancel()
        maxUtteranceTask = nil
        finalizeTask?.cancel()
        finalizeTask = nil
        requestBox.endCurrentRequest()
        currentTask?.cancel()
        currentTask = nil

        let trimmed = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalEvent = tracker.recordFinal(
            text: trimmed,
            confidences: confidences,
            at: Date(),
            generation: completedGeneration,
            trigger: trigger
        )
        lastFinalConfidenceValue = tracker.lastFinalConfidence?.average
        emitDiagnostic(finalEvent)
        utteranceText = ""
        if !trimmed.isEmpty {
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
            let transcription = result.bestTranscription
            let text = transcription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            let confidences = transcription.segments.map { Double($0.confidence) }
            if !text.isEmpty {
                utteranceText = text
            }
            if result.isFinal {
                completeCurrentUtterance(
                    finalText: text.isEmpty ? utteranceText : text,
                    restartNext: !isStopping,
                    trigger: "systemFinal",
                    confidences: confidences
                )
                return
            }
            if !isStopping && !utteranceEnding && !text.isEmpty {
                recordRecognitionDiagnostic(
                    text: text,
                    isFinal: false,
                    segmentConfidences: confidences,
                    generation: generation
                )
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
            completeCurrentUtterance(finalText: utteranceText, restartNext: false, trigger: "finish")
            return
        }
        if isNoSpeech {
            // 静音/无语音：保留已识别文本并开始听下一句
            completeCurrentUtterance(finalText: utteranceText, restartNext: true, trigger: "noSpeech")
            return
        }
        if isCancelled {
            // 非主动取消（例如系统重置了识别任务）：重启下一句
            if utteranceEnding {
                completeCurrentUtterance(finalText: utteranceText, restartNext: true, trigger: "cancelledDuringFinalize")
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
        emitDiagnostic(tracker.marker(
            kind: .ended,
            at: Date(),
            generation: utteranceGeneration,
            trigger: "ended"
        ))
        let handler = onEvent
        onEvent = nil
        teardown()
        handler?(.ended)
    }

    private func failSession(_ message: String) {
        guard !isSessionEnded else { return }
        isSessionEnded = true
        isActive = false
        emitDiagnostic(tracker.marker(
            kind: .failed,
            at: Date(),
            generation: utteranceGeneration,
            trigger: "failed",
            detail: message
        ))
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
        onEvent = nil
        teardown()
        isStopping = false
        isSessionEnded = false
    }

    private func teardown() {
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
        requestBox.resetLevel()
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
        guard isActive, !isSessionEnded, !isStopping, utteranceOpen, !utteranceEnding else { return }
        guard let info = requestBox.silenceSinceLastSpeech(), info.detectedSpeech else { return }
        if info.silence >= silenceTimeout {
            endCurrentUtterance(restartNext: true, trigger: "silenceTimeout")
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
        beginUtterance()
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

    /// 创建识别请求（internal 供单测验证 contextualStrings / 设备端配置是否进入请求）。
    static func makeRecognitionRequest(
        recognizer: SFSpeechRecognizer,
        contextualStrings: [String] = LiveSpeechRecognizer.defaultContextualStrings
    ) -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if #available(iOS 16.0, *) {
            request.addsPunctuation = true
        }
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        if !contextualStrings.isEmpty {
            request.contextualStrings = contextualStrings
        }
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
    /// 最近一帧的归一化音量（0…1），供语音球做随音量形变。
    private var level: Float = 0
    /// 人声能量阈值（Float32 采样 RMS，约 -40 dBFS）：低于它视为静音。
    private let loudThreshold: Float = 0.01

    /// 替换当前识别请求并重置每句的语音检测状态（音量电平保持连续，不在换句瞬间归零）。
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
        let rms = Self.rms(of: buffer)
        let target = LiveSpeechRecognizer.normalizedAudioLevel(rms: rms)
        let now = Self.now()
        lock.lock()
        // 音量电平与识别请求无关：两句空档期间麦克风仍在采集，语音球也能持续跟随声音大小。
        // 起音快、释放稍慢，模拟人声包络，避免抖动。
        let smoothing: Float = target > level ? 0.62 : 0.30
        level = level + (target - level) * smoothing
        if let request {
            request.append(buffer)
            if rms >= loudThreshold {
                lastLoudTime = now
                detectedSpeech = true
            }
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

    /// 整段会话结束时归零音量（避免停止监听后仍残留旧电平）。
    func resetLevel() {
        lock.lock()
        level = 0
        lock.unlock()
    }

    /// 当前输入音量（0…1）。
    func currentLevel() -> Float {
        lock.lock()
        defer { lock.unlock() }
        return level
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
