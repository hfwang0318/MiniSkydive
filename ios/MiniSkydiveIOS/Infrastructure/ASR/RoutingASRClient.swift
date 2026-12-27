import Foundation

/// 按设置里的 `ASRProvider` 选择具体语音识别实现：
/// - `.system` → iOS 自带 Speech 框架（`SystemSpeechASRClient`，无需配置）
/// - `.openAICompatible` → OpenAI 兼容云端服务（`OpenAICompatibleASRClient`）
final class RoutingASRClient: ASRService, @unchecked Sendable {
    private let system: ASRService
    private let openAICompatible: ASRService

    init(system: ASRService = SystemSpeechASRClient(),
         openAICompatible: ASRService = OpenAICompatibleASRClient()) {
        self.system = system
        self.openAICompatible = openAICompatible
    }

    func transcribe(audio: Data, filename: String, settings: ASRSettings) async throws -> String {
        switch settings.provider {
        case .system:
            return try await system.transcribe(audio: audio, filename: filename, settings: settings)
        case .openAICompatible:
            return try await openAICompatible.transcribe(audio: audio, filename: filename, settings: settings)
        }
    }
}
