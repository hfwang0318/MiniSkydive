import Foundation

/// LLM 请求默认参数（对齐 macOS `src/skydive_agent/llm/client.py`）。
/// 单独放在 Domain 层，供 LLM 协议默认实现、客户端与历史配置快照共同引用，避免分层反向依赖。
enum LlmRequestDefaults {
    static let fastActionMaxTokens = 768
    static let slowReflectMaxTokens = 6144
    static let rescueMaxTokens = 512
    static let fastTemperature = 0.1
    static let slowTemperature = 0.2
    static let slowReasoningEffort = "low"
}
