import AVFoundation
import Foundation
import Speech

/// iOS 自带语音识别（Speech 框架 `SFSpeechRecognizer`）：把录音文件（m4a）转写为文本。
///
/// - 优先设备端识别（`requiresOnDeviceRecognition = true`，离线、不经过 Apple 服务器）；
///   当前语言不支持设备端识别时自动回退到 Apple 服务器识别。
/// - 首次使用会触发系统「语音识别」权限弹窗（Info.plist 已配置 `NSSpeechRecognitionUsageDescription`）；
///   麦克风权限由 `VoiceRecorder` 在录音前申请。
/// - 无需 Base URL / API Key，不引入任何第三方依赖。
final class SystemSpeechASRClient: ASRService, @unchecked Sendable {
    typealias AuthorizationRequester = (@escaping (SFSpeechRecognizerAuthorizationStatus) -> Void) -> Void
    typealias RecognizerFactory = (Locale) -> SFSpeechRecognizer?

    private let recognizerFactory: RecognizerFactory
    private let authorizationRequester: AuthorizationRequester
    private let recognitionTimeout: TimeInterval

    init(timeout: TimeInterval = 20,
         recognizerFactory: @escaping RecognizerFactory = { SFSpeechRecognizer(locale: $0) },
         authorizationRequester: @escaping AuthorizationRequester = { SFSpeechRecognizer.requestAuthorization($0) }) {
        self.recognitionTimeout = timeout
        self.recognizerFactory = recognizerFactory
        self.authorizationRequester = authorizationRequester
    }

    /// 把设置里的简写语言代码补全为 `SFSpeechRecognizer` 可识别的 locale（如 `zh` → `zh-CN`）。
    static func normalizedLocale(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "zh-CN" }
        switch trimmed.lowercased() {
        case "zh", "zh-hans", "zh_cn", "zh-cn": return "zh-CN"
        case "zh-hant", "zh_tw", "zh-tw": return "zh-TW"
        case "zh-hk", "zh_hk": return "zh-HK"
        case "en", "en_us", "en-us": return "en-US"
        default: return trimmed.replacingOccurrences(of: "_", with: "-")
        }
    }

    // MARK: - ASRService

    func transcribe(audio: Data, filename: String, settings: ASRSettings) async throws -> String {
        guard !audio.isEmpty else {
            throw ASRError.emptyResponse("没有录到声音")
        }
        let localeID = Self.normalizedLocale(settings.language)
        guard let recognizer = recognizerFactory(Locale(identifier: localeID)) else {
            throw ASRError.unavailable("不支持的语言：\(localeID)")
        }

        let status = await requestAuthorization()
        guard status == .authorized else {
            throw ASRError.permissionDenied
        }
        guard recognizer.isAvailable else {
            throw ASRError.unavailable("当前语言（\(localeID)）暂不可用")
        }

        let ext = (filename as NSString).pathExtension
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("miniskydive-asr-\(UUID().uuidString).\(ext.isEmpty ? "m4a" : ext)")
        do {
            try audio.write(to: tempURL, options: .atomic)
        } catch {
            throw ASRError.network("无法写入临时音频：\(error.localizedDescription)")
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let request = SFSpeechURLRecognitionRequest(url: tempURL)
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        if #available(iOS 16.0, *) {
            request.addsPunctuation = true
        }
        // 设备端可用时优先离线识别；否则由系统回退到 Apple 服务器识别
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition

        let box = SessionBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let session = SpeechRecognitionSession(continuation: continuation, timeout: recognitionTimeout)
                box.set(session)
                session.start(recognizer: recognizer, request: request)
            }
        } onCancel: {
            box.cancel()
        }
    }

    private func requestAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        // 已授权/已拒绝时系统会直接回调当前状态，不会重复弹窗；首次使用时才弹系统授权框
        await withCheckedContinuation { continuation in
            authorizationRequester { status in
                continuation.resume(returning: status)
            }
        }
    }
}

// MARK: - Session plumbing

/// 保证 continuation 只 resume 一次，并处理超时、取消与识别任务清理。
private final class SpeechRecognitionSession: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Error>?
    private var task: SFSpeechRecognitionTask?
    private var timeoutWorkItem: DispatchWorkItem?
    private var finished = false
    private let timeout: TimeInterval

    init(continuation: CheckedContinuation<String, Error>, timeout: TimeInterval) {
        self.continuation = continuation
        self.timeout = timeout
    }

    func start(recognizer: SFSpeechRecognizer, request: SFSpeechURLRecognitionRequest) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.finish(.failure(ASRError.unavailable("识别超时，请重试")))
        }
        timeoutWorkItem = work
        lock.unlock()

        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout, execute: work)

        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let error {
                self.finish(.failure(Self.mapError(error)))
                return
            }
            guard let result, result.isFinal else { return }
            self.finish(.success(result.bestTranscription.formattedString))
        }

        lock.lock()
        if finished {
            lock.unlock()
            task.cancel()
        } else {
            self.task = task
            lock.unlock()
        }
    }

    func cancel() {
        finish(.failure(ASRError.cancelled))
    }

    func finish(_ result: Result<String, Error>) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let cont = continuation
        continuation = nil
        let recognitionTask = task
        task = nil
        let work = timeoutWorkItem
        timeoutWorkItem = nil
        lock.unlock()

        work?.cancel()
        recognitionTask?.cancel()
        cont?.resume(with: result)
    }

    private static func mapError(_ error: Error) -> ASRError {
        let ns = error as NSError
        // kAFAssistantErrorDomain: 1110 = No speech detected, 216 = Cancelled
        if ns.domain == "kAFAssistantErrorDomain" {
            switch ns.code {
            case 1110:
                return .emptyResponse("未识别到语音内容，请重试")
            case 216:
                return .cancelled
            default:
                break
            }
        }
        return .unavailable(error.localizedDescription)
    }
}

private final class SessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var session: SpeechRecognitionSession?

    func set(_ session: SpeechRecognitionSession) {
        lock.lock()
        self.session = session
        lock.unlock()
        if Task.isCancelled {
            session.cancel()
        }
    }

    func cancel() {
        lock.lock()
        let current = session
        lock.unlock()
        current?.cancel()
    }
}
