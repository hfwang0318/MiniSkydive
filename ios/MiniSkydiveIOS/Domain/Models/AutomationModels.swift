import Foundation

struct ActionOutcome: Equatable, Sendable {
    enum Status: String, Equatable, Sendable { case executed, ignored, unsupported }
    var status: Status
    var detail: String    // 给步骤日志看的中文短句，如 "tap (201, 430)"、"已忽略：iOS 不支持 pen"

    init(status: Status, detail: String) {
        self.status = status
        self.detail = detail
    }
}

enum AutomationError: Error, LocalizedError, Equatable, Sendable {
    case notPaired
    case runnerUnreachable(String)     // 连不上（未启动/地址错/连接被拒/无网络）
    case pairingDenied(String)         // 403 pair_denied
    case pairingBusy(String)           // 429 pair_busy / pair_cooldown
    case unauthorized(String)          // 401，密钥失效/过期，需要重新配对
    case rpcError(code: String, message: String)
    case serverTimeout(String)         // 服务端超时/排队超时
    case decoding(String)
    case unsupported(String)
    case network(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .notPaired:
            return "尚未与 iCTRL 配对，请先在 iCTRL 中完成配对"
        case .runnerUnreachable(let detail):
            return "无法连接 iCTRL 服务（请确认 iCTRL 已启动且地址正确）：\(detail)"
        case .pairingDenied(let detail):
            return "配对请求被拒绝：\(detail)"
        case .pairingBusy(let detail):
            return "配对请求排队中或过于频繁，请稍后再试：\(detail)"
        case .unauthorized(let detail):
            return "配对密钥已失效，请重新配对：\(detail)"
        case .rpcError(let code, let message):
            return "执行失败（\(code)）：\(message)"
        case .serverTimeout(let detail):
            return "操作超时：\(detail)"
        case .decoding(let detail):
            return "解析服务端响应失败：\(detail)"
        case .unsupported(let detail):
            return "不支持的操作：\(detail)"
        case .network(let detail):
            return "网络错误：\(detail)"
        case .cancelled:
            return "已取消"
        }
    }
}

struct ICTRLDeviceInfo: Equatable, Sendable {
    var deviceID: String
    var protocolVersion: String
    var serverVersion: String

    init(deviceID: String = "", protocolVersion: String = "", serverVersion: String = "") {
        self.deviceID = deviceID
        self.protocolVersion = protocolVersion
        self.serverVersion = serverVersion
    }
}

struct ICTRLPairingStatus: Equatable, Sendable {
    var isPaired: Bool
    var deviceID: String?
    var clientName: String?
    var expiresAt: Date?

    init(isPaired: Bool = false,
         deviceID: String? = nil,
         clientName: String? = nil,
         expiresAt: Date? = nil) {
        self.isPaired = isPaired
        self.deviceID = deviceID
        self.clientName = clientName
        self.expiresAt = expiresAt
    }
}

enum ICTRLConnectionStatus: Equatable, Sendable {
    case runnerNotRunning(String)                 // 无法连接：runner 未启动或地址不对
    case notPaired(ICTRLDeviceInfo)               // runner 可达但未配对 / 密钥失效需重新配对
    case paired(ICTRLDeviceInfo, expiresAt: Date?)
    // 中文展示文本由 W4 负责
}
