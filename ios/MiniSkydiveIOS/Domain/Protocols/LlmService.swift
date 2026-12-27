import Foundation

protocol LlmService: Sendable {
    /// FAST_ACTION 流式文本 chunk。
    func streamFastAction(settings: LlmSettings, messages: [ChatMessage]) -> AsyncThrowingStream<String, Error>
    /// SLOW_REFLECT 非流式校验。
    func reflect(settings: LlmSettings, messages: [ChatMessage]) async throws -> ReflectionDecision
    /// 打断/停止时取消进行中的请求（线程安全、可从任意上下文调用）。
    func cancelActiveCall()
}
