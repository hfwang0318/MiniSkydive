import Foundation

protocol ASRService: Sendable {
    /// audio: 录音文件数据（m4a）；filename 例如 "task.m4a"。
    func transcribe(audio: Data, filename: String, settings: ASRSettings) async throws -> String
}
