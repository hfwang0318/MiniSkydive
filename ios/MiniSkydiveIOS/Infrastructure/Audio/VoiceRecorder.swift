import AVFoundation
import Foundation

/// 语音输入录音器抽象：把 `AVAudioRecorder` 与权限/音频会话细节和 ViewModel 解耦，方便测试注入。
@MainActor
protocol VoiceRecording: AnyObject {
    var isRecording: Bool { get }
    /// 请求麦克风权限、配置录音会话并开始录制 m4a 到临时文件。
    func startRecording() async throws
    /// 结束录音，读取临时文件并返回 (m4a 数据, 文件名)；随后清理临时文件并释放录音会话。
    func stopRecording() async throws -> (data: Data, filename: String)
    /// 放弃当前录音并清理临时文件。
    func cancelRecording()
}

enum VoiceRecorderError: Error, LocalizedError, Equatable {
    case permissionDenied
    case sessionFailed(String)
    case recordingFailed(String)
    case noRecording
    case emptyAudio

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得麦克风权限，请到系统设置中允许 MiniSkydive 使用麦克风"
        case .sessionFailed(let detail):
            return "无法启动录音会话：\(detail)"
        case .recordingFailed(let detail):
            return "录音失败：\(detail)"
        case .noRecording:
            return "当前没有正在进行的录音"
        case .emptyAudio:
            return "没有录到声音，请重试"
        }
    }
}

/// 基于 `AVAudioRecorder` 的语音输入录音器：录制 AAC 编码的 m4a 到临时目录。
///
/// 录音会独占音频输入：调用方（`AppModel`）应在开始录音前暂停 `SilentAudioKeeper`，
/// 并在转写结束后按后台保活开关恢复它；`stopRecording` 会释放录音会话，避免与会话保活争抢。
@MainActor
final class VoiceRecorder: VoiceRecording {
    private(set) var isRecording: Bool = false
    private var recorder: AVAudioRecorder?
    private var fileURL: URL?

    func startRecording() async throws {
        guard !isRecording else { return }

        let granted = await Self.requestRecordPermission()
        guard granted else { throw VoiceRecorderError.permissionDenied }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker])
            try session.setActive(true)
        } catch {
            throw VoiceRecorderError.sessionFailed(error.localizedDescription)
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("miniskydive-voice-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]

        do {
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.prepareToRecord()
            guard recorder.record() else {
                try? FileManager.default.removeItem(at: url)
                throw VoiceRecorderError.recordingFailed("录音器未能开始录制")
            }
            self.recorder = recorder
            self.fileURL = url
            self.isRecording = true
        } catch let error as VoiceRecorderError {
            throw error
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw VoiceRecorderError.recordingFailed(error.localizedDescription)
        }
    }

    func stopRecording() async throws -> (data: Data, filename: String) {
        guard isRecording, let url = fileURL else {
            throw VoiceRecorderError.noRecording
        }
        recorder?.stop()
        recorder = nil
        isRecording = false
        fileURL = nil
        defer {
            // 清理临时文件并释放录音会话；之后由 AppModel 视开关重新启动静音保活。
            try? FileManager.default.removeItem(at: url)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw VoiceRecorderError.recordingFailed(error.localizedDescription)
        }
        guard !data.isEmpty else {
            throw VoiceRecorderError.emptyAudio
        }
        return (data, "task.m4a")
    }

    func cancelRecording() {
        recorder?.stop()
        recorder = nil
        isRecording = false
        if let url = fileURL {
            try? FileManager.default.removeItem(at: url)
        }
        fileURL = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// 请求麦克风录音权限（iOS 17+ `AVAudioApplication`）。
    static func requestRecordPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }
}
