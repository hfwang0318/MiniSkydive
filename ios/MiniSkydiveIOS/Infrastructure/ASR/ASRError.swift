import Foundation

/// OpenAI 兼容云端语音识别（ASR）客户端的错误类型，中文可读文案。
enum ASRError: Error, LocalizedError, Equatable, Sendable {
    case notConfigured
    case invalidURL(String)
    case http(status: Int, message: String)
    case emptyResponse(String)
    case network(String)
    case decoding(String)
    case cancelled
    case permissionDenied
    case microphoneDenied
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "尚未配置语音识别：请先在设置中填写地址和模型"
        case .invalidURL(let raw):
            return "语音识别地址无效：\(raw)"
        case .http(let status, let message):
            return "语音识别返回错误（\(status)）：\(message)"
        case .emptyResponse(let reason):
            return reason.isEmpty ? "语音识别未返回文本" : "未识别到语音：\(reason)"
        case .network(let message):
            return "网络错误：\(message)"
        case .decoding(let message):
            return "语音识别响应解析失败：\(message)"
        case .cancelled:
            return "请求已取消"
        case .permissionDenied:
            return "未获得语音识别权限，请到系统设置中允许 MiniSkydive 使用语音识别与麦克风"
        case .microphoneDenied:
            return "未获得麦克风权限，请到系统设置中允许 MiniSkydive 使用麦克风"
        case .unavailable(let reason):
            return reason.isEmpty ? "系统语音识别暂不可用" : "系统语音识别不可用：\(reason)"
        }
    }
}
