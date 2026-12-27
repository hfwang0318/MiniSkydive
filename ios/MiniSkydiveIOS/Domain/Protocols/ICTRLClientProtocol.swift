import Foundation

protocol ICTRLClientProtocol: AnyObject, Sendable {
    func whoAmI(baseURL: String) async throws -> ICTRLDeviceInfo
    @discardableResult func pair(baseURL: String, clientName: String) async throws -> ICTRLDeviceInfo
    func pairingStatus(baseURL: String) async -> ICTRLPairingStatus
    func connectionStatus(baseURL: String) async -> ICTRLConnectionStatus
    /// 已配对调用：返回 JSON-RPC 的 result；若 result 不是 JSON 对象（如 bool），包装成 ["value": result]。
    func call(baseURL: String, method: String, params: [String: Any]) async throws -> [String: Any]
    func clearPairing(baseURL: String) async
}
