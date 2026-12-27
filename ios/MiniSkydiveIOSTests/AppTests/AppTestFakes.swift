import Foundation
import UIKit
import XCTest
@testable import MiniSkydiveIOS

// MARK: - 测试数据

enum AppTestImage {
    /// 生成一张真实可解码的 JPEG 数据。
    @MainActor
    static func jpeg(width: Int = 36, height: Int = 72, color: UIColor = .systemTeal) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        let image = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return image.jpegData(compressionQuality: 0.8) ?? Data()
    }
}

/// 测试用设置：默认模型已配置、后台保活开启。
func appTestSettings(llmConfigured: Bool = true,
                     keepAliveEnabled: Bool = true,
                     ictrlBaseURL: String = "http://127.0.0.1:8200") -> AppSettings {
    AppSettings(
        llm: LlmSettings(
            baseURL: "https://llm.test/v1",
            apiKey: "test-key",
            model: llmConfigured ? "test-model" : "",
            maxSteps: 6
        ),
        asr: ASRSettings(provider: .openAICompatible, enabled: false, baseURL: "https://asr.test/v1", apiKey: "", model: "whisper-1", language: "zh"),
        ictrl: ICTRLSettings(baseURL: ictrlBaseURL),
        keepAliveEnabled: keepAliveEnabled
    )
}

// MARK: - 异步闸门

/// 让假客户端/假服务在测试需要时停住，便于断言中间状态。
final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false

    func wait() async {
        await withCheckedContinuation { cont in
            lock.lock()
            if opened {
                lock.unlock()
                cont.resume()
            } else {
                continuation = cont
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        opened = true
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume()
    }
}

// MARK: - 假 iCTRL 客户端

final class FakeICTRLClient: ICTRLClientProtocol, @unchecked Sendable {
    private let lock = NSLock()

    private var _connectionStatusResult: ICTRLConnectionStatus = .runnerNotRunning("connection refused")
    private var _pairingStatusResult = ICTRLPairingStatus(isPaired: false)
    private var _pairResult: Result<ICTRLDeviceInfo, Error> = .success(
        ICTRLDeviceInfo(deviceID: "dev-1234567890", protocolVersion: "1", serverVersion: "0.1")
    )
    private var _pairGate: AsyncGate?

    private var _connectionStatusCallCount = 0
    private var _pairCallCount = 0
    private var _pairingStatusCallCount = 0
    private var _clearPairingCallCount = 0
    private var _lastBaseURL: String?
    private var _lastClientName: String?

    var connectionStatusResult: ICTRLConnectionStatus {
        get { lock.lock(); defer { lock.unlock() }; return _connectionStatusResult }
        set { lock.lock(); _connectionStatusResult = newValue; lock.unlock() }
    }

    var pairingStatusResult: ICTRLPairingStatus {
        get { lock.lock(); defer { lock.unlock() }; return _pairingStatusResult }
        set { lock.lock(); _pairingStatusResult = newValue; lock.unlock() }
    }

    var pairResult: Result<ICTRLDeviceInfo, Error> {
        get { lock.lock(); defer { lock.unlock() }; return _pairResult }
        set { lock.lock(); _pairResult = newValue; lock.unlock() }
    }

    var pairGate: AsyncGate? {
        get { lock.lock(); defer { lock.unlock() }; return _pairGate }
        set { lock.lock(); _pairGate = newValue; lock.unlock() }
    }

    var connectionStatusCallCount: Int {
        lock.lock(); defer { lock.unlock() }; return _connectionStatusCallCount
    }

    var pairCallCount: Int {
        lock.lock(); defer { lock.unlock() }; return _pairCallCount
    }

    var pairingStatusCallCount: Int {
        lock.lock(); defer { lock.unlock() }; return _pairingStatusCallCount
    }

    var clearPairingCallCount: Int {
        lock.lock(); defer { lock.unlock() }; return _clearPairingCallCount
    }

    var lastBaseURL: String? {
        lock.lock(); defer { lock.unlock() }; return _lastBaseURL
    }

    var lastClientName: String? {
        lock.lock(); defer { lock.unlock() }; return _lastClientName
    }

    func whoAmI(baseURL: String) async throws -> ICTRLDeviceInfo {
        lock.lock()
        _lastBaseURL = baseURL
        let result = _pairResult
        lock.unlock()
        return try result.get()
    }

    func pair(baseURL: String, clientName: String) async throws -> ICTRLDeviceInfo {
        lock.lock()
        _pairCallCount += 1
        _lastBaseURL = baseURL
        _lastClientName = clientName
        let gate = _pairGate
        let result = _pairResult
        lock.unlock()
        if let gate {
            await gate.wait()
        }
        return try result.get()
    }

    func pairingStatus(baseURL: String) async -> ICTRLPairingStatus {
        lock.lock()
        _pairingStatusCallCount += 1
        _lastBaseURL = baseURL
        let result = _pairingStatusResult
        lock.unlock()
        return result
    }

    func connectionStatus(baseURL: String) async -> ICTRLConnectionStatus {
        lock.lock()
        _connectionStatusCallCount += 1
        _lastBaseURL = baseURL
        let result = _connectionStatusResult
        lock.unlock()
        return result
    }

    func call(baseURL: String, method: String, params: [String: Any]) async throws -> [String: Any] {
        lock.lock()
        _lastBaseURL = baseURL
        lock.unlock()
        return [:]
    }

    func clearPairing(baseURL: String) async {
        lock.lock()
        _clearPairingCallCount += 1
        _lastBaseURL = baseURL
        _pairingStatusResult = ICTRLPairingStatus(isPaired: false)
        _connectionStatusResult = .notPaired(ICTRLDeviceInfo(deviceID: "dev-1234567890"))
        lock.unlock()
    }
}

// MARK: - 假 LLM

final class FakeLlm: LlmService, @unchecked Sendable {
    struct SampleError: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    private let lock = NSLock()
    private let fastResponses: [String]
    private let fastError: Error?
    private let reflectResponses: [ReflectionDecision]
    private let blockingFast: Bool

    private var _fastCallCount = 0
    private var _reflectCallCount = 0
    private var _cancelCount = 0
    private var _fastMessages: [[ChatMessage]] = []
    private var activeContinuations: [UUID: AsyncThrowingStream<String, Error>.Continuation] = [:]

    init(fastResponses: [String] = [],
         fastError: Error? = nil,
         reflectResponses: [ReflectionDecision] = [],
         blockingFast: Bool = false) {
        self.fastResponses = fastResponses
        self.fastError = fastError
        self.reflectResponses = reflectResponses
        self.blockingFast = blockingFast
    }

    func streamFastAction(settings: LlmSettings, messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        lock.lock()
        let index = _fastCallCount
        _fastCallCount += 1
        _fastMessages.append(messages)
        let error = fastError
        let blocking = blockingFast
        let response = index < fastResponses.count ? fastResponses[index] : (fastResponses.last ?? "")
        lock.unlock()

        if let error {
            return AsyncThrowingStream { continuation in
                continuation.finish(throwing: error)
            }
        }
        if blocking {
            let id = UUID()
            return AsyncThrowingStream { [weak self] continuation in
                guard let self else {
                    continuation.finish()
                    return
                }
                self.lock.lock()
                self.activeContinuations[id] = continuation
                self.lock.unlock()
                continuation.onTermination = { [weak self] _ in
                    guard let self else { return }
                    self.lock.lock()
                    self.activeContinuations.removeValue(forKey: id)
                    self.lock.unlock()
                }
            }
        }
        return AsyncThrowingStream { continuation in
            continuation.yield(response)
            continuation.finish()
        }
    }

    func reflect(settings: LlmSettings, messages: [ChatMessage]) async throws -> ReflectionDecision {
        lock.lock()
        let index = _reflectCallCount
        _reflectCallCount += 1
        let decision = index < reflectResponses.count ? reflectResponses[index] : ReflectionDecision()
        lock.unlock()
        return decision
    }

    func cancelActiveCall() {
        lock.lock()
        _cancelCount += 1
        let continuations = Array(activeContinuations.values)
        activeContinuations.removeAll()
        lock.unlock()
        for continuation in continuations {
            continuation.finish(throwing: CancellationError())
        }
    }

    var fastCallCount: Int {
        lock.lock(); defer { lock.unlock() }; return _fastCallCount
    }

    var reflectCallCount: Int {
        lock.lock(); defer { lock.unlock() }; return _reflectCallCount
    }

    var cancelCount: Int {
        lock.lock(); defer { lock.unlock() }; return _cancelCount
    }

    var fastMessages: [[ChatMessage]] {
        lock.lock(); defer { lock.unlock() }; return _fastMessages
    }
}

// MARK: - 假截图源 / 执行器 / ASR

final class FakeScreenshotSource: ScreenshotSource, @unchecked Sendable {
    private let lock = NSLock()
    private var _captureCount = 0
    private let result: Result<ScreenSnapshot, Error>
    private let pixelWidth: Int
    private let pixelHeight: Int
    private let jpegData: Data

    @MainActor
    init(pixelWidth: Int = 36, pixelHeight: Int = 72) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.jpegData = AppTestImage.jpeg(width: pixelWidth, height: pixelHeight)
        self.result = .success(ScreenSnapshot(
            jpegData: jpegData,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            scale: 2,
            sequence: 1
        ))
    }

    init(error: Error) {
        self.result = .failure(error)
        self.pixelWidth = 0
        self.pixelHeight = 0
        self.jpegData = Data()
    }

    func captureScreenshot() async throws -> ScreenSnapshot {
        lock.lock()
        _captureCount += 1
        let seq = _captureCount
        lock.unlock()
        switch result {
        case .success(let snapshot):
            return ScreenSnapshot(
                jpegData: snapshot.jpegData,
                pixelWidth: snapshot.pixelWidth,
                pixelHeight: snapshot.pixelHeight,
                scale: snapshot.scale,
                sequence: seq
            )
        case .failure(let error):
            throw error
        }
    }

    var captureCount: Int {
        lock.lock(); defer { lock.unlock() }; return _captureCount
    }
}

final class FakeExecutor: AutomationExecutor, @unchecked Sendable {
    private let lock = NSLock()
    private var _executed: [ActionCommand] = []
    private var _startCount = 0
    private var _startGate: AsyncGate?
    private let error: Error?

    init(error: Error? = nil) {
        self.error = error
    }

    /// 设置后，动作开始执行时会停在门口等闸门打开（用于模拟“动作执行中”）。
    var startGate: AsyncGate? {
        get { lock.lock(); defer { lock.unlock() }; return _startGate }
        set { lock.lock(); _startGate = newValue; lock.unlock() }
    }

    var startCount: Int {
        lock.lock(); defer { lock.unlock() }; return _startCount
    }

    func execute(_ command: ActionCommand, snapshot: ScreenSnapshot?) async throws -> ActionOutcome {
        lock.lock()
        _startCount += 1
        let gate = _startGate
        lock.unlock()
        if let gate { await gate.wait() }
        if let error { throw error }
        lock.lock()
        _executed.append(command)
        lock.unlock()
        return ActionOutcome(status: .executed, detail: "tap (\(Int(command.x)), \(Int(command.y)))")
    }

    var executed: [ActionCommand] {
        lock.lock(); defer { lock.unlock() }; return _executed
    }
}

final class FakeASRService: ASRService, @unchecked Sendable {
    private let lock = NSLock()
    private let text: String
    private let error: Error?
    private var _callCount = 0
    private var _lastAudio: Data?
    private var _lastFilename: String?
    private var _lastSettings: ASRSettings?
    var gate: AsyncGate?

    init(text: String = "打开设置", error: Error? = nil) {
        self.text = text
        self.error = error
    }

    func transcribe(audio: Data, filename: String, settings: ASRSettings) async throws -> String {
        lock.lock()
        _callCount += 1
        _lastAudio = audio
        _lastFilename = filename
        _lastSettings = settings
        let gate = gate
        lock.unlock()
        if let gate {
            await gate.wait()
        }
        if let error { throw error }
        return text
    }

    var callCount: Int {
        lock.lock(); defer { lock.unlock() }; return _callCount
    }

    var lastAudio: Data? {
        lock.lock(); defer { lock.unlock() }; return _lastAudio
    }

    var lastFilename: String? {
        lock.lock(); defer { lock.unlock() }; return _lastFilename
    }

    var lastSettings: ASRSettings? {
        lock.lock(); defer { lock.unlock() }; return _lastSettings
    }
}

// MARK: - 假实时语音识别器

@MainActor
final class FakeLiveSpeechRecognizer: LiveSpeechRecognizing {
    private(set) var isListening: Bool = false
    var startError: Error?
    /// 按顺序消耗的前 N 次启动错误（用于模拟冷启动首次失败、下一次成功）。
    var queuedStartErrors: [Error] = []
    var startGate: AsyncGate?
    private(set) var startCallCount = 0
    private(set) var finishCallCount = 0
    private(set) var cancelCallCount = 0
    private(set) var lastLanguage: String?
    private var onEvent: (@MainActor (LiveSpeechEvent) -> Void)?

    func start(language: String, onEvent: @escaping @MainActor (LiveSpeechEvent) -> Void) async throws {
        startCallCount += 1
        lastLanguage = language
        if let startGate {
            await startGate.wait()
        }
        if !queuedStartErrors.isEmpty {
            throw queuedStartErrors.removeFirst()
        }
        if let startError { throw startError }
        self.onEvent = onEvent
        isListening = true
    }

    func finish() {
        finishCallCount += 1
    }

    func cancel() {
        cancelCallCount += 1
        isListening = false
        onEvent = nil
    }

    /// 测试驱动：模拟识别器回调事件。
    func emit(_ event: LiveSpeechEvent) {
        onEvent?(event)
    }
}

// MARK: - 假灵动岛 / 锁屏实时状态控制器

/// 记录 AppModel 对 Live Activity 的启停与每次状态更新，便于断言阶段映射与前台/后台生命周期。
@MainActor
final class FakeLiveActivityController: LiveActivityControlling {
    private(set) var isActive = false
    private(set) var startStatuses: [LiveActivityStatus] = []
    private(set) var updateStatuses: [LiveActivityStatus] = []
    private(set) var endCallCount = 0

    /// 所有出现过的状态（按时间顺序：首次启动 + 后续更新）。
    var allStatuses: [LiveActivityStatus] { startStatuses + updateStatuses }
    var lastStatus: LiveActivityStatus? { updateStatuses.last ?? startStatuses.last }

    func start(status: LiveActivityStatus) {
        if isActive {
            // 与真实实现一致：已有活动时 start 等价于原地更新。
            updateStatuses.append(status)
            return
        }
        isActive = true
        startStatuses.append(status)
    }

    func update(status: LiveActivityStatus) {
        guard isActive else { return }
        updateStatuses.append(status)
    }

    func end() {
        isActive = false
        endCallCount += 1
    }
}

// MARK: - 假语音录音器

@MainActor
final class FakeVoiceRecorder: VoiceRecording {
    private(set) var isRecording: Bool = false
    var startError: Error?
    var stopError: Error?
    var audioData = Data([0x01, 0x02, 0x03])
    var filename = "task.m4a"
    var startGate: AsyncGate?

    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0
    private(set) var cancelCallCount = 0

    func startRecording() async throws {
        startCallCount += 1
        if let gate = startGate {
            await gate.wait()
        }
        if let startError { throw startError }
        isRecording = true
    }

    func stopRecording() async throws -> (data: Data, filename: String) {
        stopCallCount += 1
        isRecording = false
        if let stopError { throw stopError }
        return (audioData, filename)
    }

    func cancelRecording() {
        cancelCallCount += 1
        isRecording = false
    }
}

// MARK: - 假静音音频驱动

final class FakeAudioDriver: SilentAudioDriving {
    struct SimulatedError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    var activateError: Error?
    var startError: Error?
    /// 前 N 次 startPlayback 失败，之后成功（用于测试自动重试）。
    var failStartAttempts: Int = 0

    private(set) var activateCount = 0
    private(set) var startAttemptCount = 0
    private(set) var startSuccessCount = 0
    private(set) var stopCount = 0
    private(set) var deactivateCount = 0

    init(activateError: Error? = nil, startError: Error? = nil, failStartAttempts: Int = 0) {
        self.activateError = activateError
        self.startError = startError
        self.failStartAttempts = failStartAttempts
    }

    func activateSession() throws {
        activateCount += 1
        if let activateError { throw activateError }
    }

    func startPlayback() throws {
        startAttemptCount += 1
        if failStartAttempts > 0 {
            failStartAttempts -= 1
            throw SimulatedError(message: "模拟音频启动失败")
        }
        if let startError { throw startError }
        startSuccessCount += 1
    }

    func stopPlayback() {
        stopCount += 1
    }

    func deactivateSession() {
        deactivateCount += 1
    }
}

// MARK: - 测试装配

@MainActor
struct AppTestHarness {
    let store: InMemorySettingsStore
    let client: FakeICTRLClient
    let llm: FakeLlm
    let screenshotSource: FakeScreenshotSource
    let executor: FakeExecutor
    let asr: FakeASRService
    let liveSpeech: FakeLiveSpeechRecognizer
    let voiceRecorder: FakeVoiceRecorder
    let liveActivity: FakeLiveActivityController
    let driver: FakeAudioDriver
    let keeper: SilentAudioKeeper
    let container: AppContainer
    let model: AppModel

    init(settings: AppSettings = appTestSettings(),
         llm: FakeLlm = FakeLlm(),
         screenshotSource: FakeScreenshotSource? = nil,
         executor: FakeExecutor = FakeExecutor(),
         asr: FakeASRService = FakeASRService(),
         liveSpeech: FakeLiveSpeechRecognizer? = nil,
         voiceRecorder: FakeVoiceRecorder? = nil,
         liveActivity: FakeLiveActivityController? = nil,
         driver: FakeAudioDriver = FakeAudioDriver(),
         keeperRetryDelays: [TimeInterval] = [],
         instantCommandsEnabled: Bool = false) {
        let store = InMemorySettingsStore(settings: settings)
        let client = FakeICTRLClient()
        let liveSpeech = liveSpeech ?? FakeLiveSpeechRecognizer()
        let voiceRecorder = voiceRecorder ?? FakeVoiceRecorder()
        let liveActivity = liveActivity ?? FakeLiveActivityController()
        let source = screenshotSource ?? FakeScreenshotSource()
        let keeper = SilentAudioKeeper(factory: { driver }, retryDelays: keeperRetryDelays)
        let container = AppContainer(
            settingsStore: store,
            ictrlClient: client,
            llm: llm,
            asr: asr,
            liveSpeech: liveSpeech,
            audioKeeper: keeper,
            liveActivity: liveActivity,
            voiceRecorder: voiceRecorder,
            screenshotSource: source,
            executor: executor,
            settingsProvider: nil,
            instantCommandsEnabled: instantCommandsEnabled
        )
        let model = AppModel(container: container)
        self.store = store
        self.client = client
        self.llm = llm
        self.screenshotSource = source
        self.executor = executor
        self.asr = asr
        self.liveSpeech = liveSpeech
        self.voiceRecorder = voiceRecorder
        self.liveActivity = liveActivity
        self.driver = driver
        self.keeper = keeper
        self.container = container
        self.model = model
    }
}

// MARK: - 异步等待工具

/// 在超时时间内轮询条件是否成立（用于等待 MainActor 上的事件流处理完成）。
@MainActor
@discardableResult
func waitUntil(timeout: TimeInterval = 4,
               interval: UInt64 = 20_000_000,
               _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: interval)
    }
    return condition()
}
