import Foundation

protocol LlmService: Sendable {
    /// FAST_ACTION 流式文本 chunk。
    func streamFastAction(settings: LlmSettings, messages: [ChatMessage]) -> AsyncThrowingStream<String, Error>
    /// SLOW_REFLECT 非流式校验。
    func reflect(settings: LlmSettings, messages: [ChatMessage]) async throws -> ReflectionDecision
    /// 打断/停止时取消进行中的请求（线程安全、可从任意上下文调用）。
    func cancelActiveCall()

    // 以下为带指标的可观测接口：声明为协议要求，确保通过 `LlmService` 存在类型（SkydiveBrain）
    // 调用时真正分派到具体客户端/测试替身的实现；未实现的 conformer 由扩展默认实现兜底。
    /// 最近一次调用的指标（成功或失败都会更新；测试替身等默认返回 nil）。
    var lastCallMetrics: LlmCallMetrics? { get }
    /// 带指标的流式快决策。
    func streamFastActionMeasured(
        settings: LlmSettings,
        messages: [ChatMessage]
    ) -> AsyncThrowingStream<LlmStreamEvent, Error>
    /// 带指标的慢校验。
    func reflectMeasured(
        settings: LlmSettings,
        messages: [ChatMessage]
    ) async throws -> (ReflectionDecision, LlmCallMetrics)
}

extension LlmService {
    /// 最近一次调用的指标（成功或失败都会更新；测试替身等默认返回 nil）。
    var lastCallMetrics: LlmCallMetrics? { nil }

    /// 带指标的流式快决策。默认实现包裹旧 `streamFastAction`：正常结束补一条仅含基础字段的 `.completed`；
    /// 错误路径直接抛出（不产生 `.completed`，可改用带 `onMetrics` 的重载拿到 error 指标）。
    func streamFastActionMeasured(
        settings: LlmSettings,
        messages: [ChatMessage]
    ) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        let legacy = streamFastAction(settings: settings, messages: messages)
        return AsyncThrowingStream { continuation in
            let task = Task {
                let startedAt = Date()
                do {
                    for try await chunk in legacy {
                        continuation.yield(.chunk(chunk))
                    }
                    let endedAt = Date()
                    var metrics = llmDefaultMetrics(
                        mode: .fastAction,
                        settings: settings,
                        messages: messages,
                        maxTokens: LlmRequestDefaults.fastActionMaxTokens,
                        temperature: LlmRequestDefaults.fastTemperature,
                        requestStartAt: startedAt,
                        endAt: endedAt
                    )
                    metrics.firstTokenAt = endedAt
                    metrics.firstLineAt = endedAt
                    continuation.yield(.completed(metrics))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// 兼容旧 chunk 流并回调一次指标（成功 / 失败都会调用 `onMetrics`）。
    /// 默认实现包裹旧 `streamFastAction`，指标为基础字段（payloadBytes 等为 0）。
    func streamFastAction(
        settings: LlmSettings,
        messages: [ChatMessage],
        onMetrics: (@Sendable (LlmCallMetrics) -> Void)?
    ) -> AsyncThrowingStream<String, Error> {
        let legacy = streamFastAction(settings: settings, messages: messages)
        return AsyncThrowingStream { continuation in
            let task = Task {
                let startedAt = Date()
                do {
                    for try await chunk in legacy {
                        continuation.yield(chunk)
                    }
                    let endedAt = Date()
                    var metrics = llmDefaultMetrics(
                        mode: .fastAction,
                        settings: settings,
                        messages: messages,
                        maxTokens: LlmRequestDefaults.fastActionMaxTokens,
                        temperature: LlmRequestDefaults.fastTemperature,
                        requestStartAt: startedAt,
                        endAt: endedAt
                    )
                    metrics.firstTokenAt = endedAt
                    metrics.firstLineAt = endedAt
                    onMetrics?(metrics)
                    continuation.finish()
                } catch {
                    let endedAt = Date()
                    var metrics = llmDefaultMetrics(
                        mode: .fastAction,
                        settings: settings,
                        messages: messages,
                        maxTokens: LlmRequestDefaults.fastActionMaxTokens,
                        temperature: LlmRequestDefaults.fastTemperature,
                        requestStartAt: startedAt,
                        endAt: endedAt
                    )
                    metrics.error = llmErrorDescription(error)
                    onMetrics?(metrics)
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// 带指标的慢校验。默认实现包裹旧 `reflect`；失败时直接抛出（客户端实现会同步更新 `lastCallMetrics`）。
    func reflectMeasured(
        settings: LlmSettings,
        messages: [ChatMessage]
    ) async throws -> (ReflectionDecision, LlmCallMetrics) {
        let startedAt = Date()
        let decision = try await reflect(settings: settings, messages: messages)
        let endedAt = Date()
        var metrics = llmDefaultMetrics(
            mode: .slowReflect,
            settings: settings,
            messages: messages,
            maxTokens: LlmRequestDefaults.slowReflectMaxTokens,
            temperature: LlmRequestDefaults.slowTemperature,
            requestStartAt: startedAt,
            endAt: endedAt
        )
        metrics.firstTokenAt = endedAt
        metrics.firstLineAt = endedAt
        return (decision, metrics)
    }
}

/// 协议默认实现共用的指标基线与错误文案。
func llmDefaultMetrics(
    mode: LlmCallMode,
    settings: LlmSettings,
    messages: [ChatMessage],
    maxTokens: Int,
    temperature: Double,
    requestStartAt: Date,
    endAt: Date? = nil
) -> LlmCallMetrics {
    LlmCallMetrics(
        mode: mode,
        model: settings.model.trimmingCharacters(in: .whitespacesAndNewlines),
        requestStartAt: requestStartAt,
        streamEndAt: endAt,
        payloadBytes: 0,
        imageCount: messages.filter { $0.imageJPEGBase64 != nil }.count,
        messageCount: messages.count,
        maxTokens: maxTokens,
        temperature: temperature
    )
}

func llmErrorDescription(_ error: Error) -> String {
    if let llm = error as? LlmError {
        return llm.errorDescription ?? "\(llm)"
    }
    if error is CancellationError {
        return "请求已取消"
    }
    return error.localizedDescription
}
