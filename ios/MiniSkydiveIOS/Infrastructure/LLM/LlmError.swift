import Foundation

/// OpenAI 兼容 LLM 客户端的错误类型。
/// 对齐 Android `OpenAICompatibleClient.kt` 的错误分类，并提供面向用户的中文文案。
enum LlmError: Error, LocalizedError, Equatable, Sendable {
    case notConfigured
    case invalidURL(String)
    case http(status: Int, message: String)
    case server(String)
    case emptyResponse
    case cancelled
    case network(String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "尚未配置模型：请先在设置中填写 Base URL 和 Model"
        case .invalidURL(let raw):
            return "模型地址无效：\(raw)"
        case .http(let status, let message):
            return "模型返回错误（\(status)）：\(message)"
        case .server(let message):
            return "模型服务返回错误：\(message)"
        case .emptyResponse:
            return "模型返回了空响应"
        case .cancelled:
            return "请求已取消"
        case .network(let message):
            return "网络错误：\(message)"
        case .decoding(let message):
            return "模型响应解析失败：\(message)"
        }
    }
}
