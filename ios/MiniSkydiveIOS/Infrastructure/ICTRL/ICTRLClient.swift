import Foundation

/// iCTRL protocol v1 client: /whoami, /pair (plain, loopback only), and sealed /rpc.
/// All mutable state (device-id cache, RPC id counter) is guarded by `stateLock`,
/// so UI status checks and the brain may call concurrently.
final class ICTRLClient: ICTRLClientProtocol, @unchecked Sendable {

    static let whoAmITimeout: TimeInterval = 5
    static let pairTimeout: TimeInterval = 100
    static let rpcTimeout: TimeInterval = 35

    /// `JSONRPCError.unauthorizedCode` in the iCTRL server (-32099).
    static let rpcUnauthorizedCode = -32099
    /// `JSONRPCError.serverError` in the iCTRL server (-32000).
    static let rpcServerErrorCode = -32000

    private let tokenStore: ICTRLTokenStore
    private let session: URLSession
    private let clientName: String

    private let stateLock = NSLock()
    private var deviceIDCache: [String: String] = [:]
    private var nextRPCID = 1

    init(tokenStore: ICTRLTokenStore = KeychainTokenStore(),
         session: URLSession = ICTRLClient.makeLoopbackSession(),
         clientName: String = "MiniSkydive") {
        self.tokenStore = tokenStore
        self.session = session
        self.clientName = clientName
    }

    /// Ephemeral configuration for loopback/LAN iCTRL traffic:
    /// no proxy (explicitly cleared so system proxy settings never swallow
    /// 127.0.0.1 requests), 35s request timeout / 180s resource timeout,
    /// no caching, fail fast when unreachable.
    static func makeLoopbackSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = rpcTimeout
        configuration.timeoutIntervalForResource = 180
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        return URLSession(configuration: configuration)
    }

    // MARK: - URL helpers

    /// Trim whitespace and trailing slashes (but keep the scheme/host intact).
    static func normalizeBaseURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    private static func endpointURL(baseURL: String, path: String) throws -> URL {
        let base = normalizeBaseURL(baseURL)
        guard !base.isEmpty, let url = URL(string: base + path), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw AutomationError.rpcError(code: "bad_url", message: "无效的 iCTRL 地址：\(rawBaseForMessage(baseURL))")
        }
        return url
    }

    private static func rawBaseForMessage(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "(空)" : trimmed
    }

    // MARK: - ICTRLClientProtocol

    func whoAmI(baseURL: String) async throws -> ICTRLDeviceInfo {
        let url = try Self.endpointURL(baseURL: baseURL, path: "/whoami")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = Self.whoAmITimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (status, data) = try await send(request)
        guard status == 200 else {
            let err = Self.parseErrorBody(data)
            throw AutomationError.rpcError(code: err.code ?? "http_\(status)",
                                           message: err.message ?? "HTTP \(status)")
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let deviceID = obj["device_id"] as? String, !deviceID.isEmpty else {
            throw AutomationError.decoding("无法解析 /whoami 响应")
        }
        let info = ICTRLDeviceInfo(
            deviceID: deviceID,
            protocolVersion: Self.stringValue(obj["protocol_version"]) ?? "",
            serverVersion: Self.stringValue(obj["server_version"]) ?? ""
        )
        setCachedDeviceID(info.deviceID, for: baseURL)
        return info
    }

    @discardableResult
    func pair(baseURL: String, clientName: String) async throws -> ICTRLDeviceInfo {
        let info = try await whoAmI(baseURL: baseURL)
        let base = Self.normalizeBaseURL(baseURL)
        let url = try Self.endpointURL(baseURL: base, path: "/pair")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // Overrides the session's 35s request timeout: the server blocks until the
        // device owner taps Allow on the pairing prompt (client waits >= 60s).
        request.timeoutInterval = Self.pairTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let payload: [String: Any] = ["client_name": clientName, "plain": true]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            throw AutomationError.decoding("无法编码配对请求")
        }
        request.httpBody = body

        let (status, data) = try await send(request, pair: true)

        guard status == 200 else {
            let err = Self.parseErrorBody(data)
            let code = err.code ?? ""
            let message = err.message ?? "HTTP \(status)"
            switch status {
            case 400:
                throw AutomationError.rpcError(code: "bad_request", message: message)
            case 403:
                if code == "pair_denied" {
                    throw AutomationError.pairingDenied("设备上的配对请求被拒绝或超时")
                }
                throw AutomationError.rpcError(code: code.isEmpty ? "http_403" : code, message: message)
            case 429:
                if let retryAfter = err.retryAfter {
                    throw AutomationError.pairingBusy("\(message)，请 \(retryAfter) 秒后重试")
                }
                throw AutomationError.pairingBusy(message)
            case 500:
                throw AutomationError.rpcError(code: "internal", message: message)
            default:
                throw AutomationError.rpcError(code: code.isEmpty ? "http_\(status)" : code, message: message)
            }
        }

        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw AutomationError.decoding("无法解析 /pair 响应")
        }
        guard let tokenHex = obj["token"] as? String,
              let key = SecureEnvelope.data(hexString: tokenHex),
              key.count == SecureEnvelope.keyLength else {
            throw AutomationError.decoding("配对响应缺少有效的 32 字节密钥")
        }
        let responseClientName: String
        if let name = obj["client_name"] as? String, !name.isEmpty {
            responseClientName = name
        } else {
            responseClientName = clientName
        }
        let expiresAt = Self.intValue(obj["expires"]).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let record = ICTRLTokenRecord(
            deviceID: info.deviceID,
            tokenID: SecureEnvelope.tokenID(for: key),
            keyHex: SecureEnvelope.hexString(key),
            clientName: responseClientName,
            expiresAt: expiresAt,
            baseURL: base,
            pairedAt: Date()
        )
        tokenStore.save(record)
        setCachedDeviceID(info.deviceID, for: base)
        return info
    }

    func pairingStatus(baseURL: String) async -> ICTRLPairingStatus {
        do {
            let info = try await whoAmI(baseURL: baseURL)
            let record = tokenStore.load(deviceID: info.deviceID)
            return ICTRLPairingStatus(isPaired: record != nil,
                                      deviceID: info.deviceID,
                                      clientName: record?.clientName,
                                      expiresAt: record?.expiresAt)
        } catch {
            return ICTRLPairingStatus(isPaired: false, deviceID: nil, clientName: nil, expiresAt: nil)
        }
    }

    func connectionStatus(baseURL: String) async -> ICTRLConnectionStatus {
        let info: ICTRLDeviceInfo
        do {
            info = try await whoAmI(baseURL: baseURL)
        } catch let error as AutomationError {
            return .runnerNotRunning(error.errorDescription ?? "无法连接 iCTRL 服务")
        } catch {
            return .runnerNotRunning(error.localizedDescription)
        }
        guard let record = tokenStore.load(deviceID: info.deviceID) else {
            return .notPaired(info)
        }
        do {
            _ = try await call(baseURL: baseURL, method: "device_info", params: [:])
            return .paired(info, expiresAt: record.expiresAt)
        } catch let error as AutomationError {
            if case .unauthorized = error {
                clearCachedDeviceID(for: baseURL)
                return .notPaired(info)
            }
            if case .notPaired = error {
                return .notPaired(info)
            }
            // Timeout / queued / other transient errors: the key is still there, do not
            // falsely report "not paired" just because the device is busy.
            return .paired(info, expiresAt: record.expiresAt)
        } catch {
            return .paired(info, expiresAt: record.expiresAt)
        }
    }

    func call(baseURL: String, method: String, params: [String: Any]) async throws -> [String: Any] {
        let base = Self.normalizeBaseURL(baseURL)
        let record = try await tokenRecord(for: base)
        guard let key = SecureEnvelope.data(hexString: record.keyHex),
              key.count == SecureEnvelope.keyLength else {
            throw AutomationError.decoding("已保存的配对密钥格式无效，请重新配对")
        }

        let rpcID = nextRPCIdentifier()
        let requestObject: [String: Any] = [
            "jsonrpc": "2.0",
            "method": method,
            "params": params,
            "id": rpcID,
        ]
        guard JSONSerialization.isValidJSONObject(requestObject),
              let jsonBody = try? JSONSerialization.data(withJSONObject: requestObject, options: [.sortedKeys]) else {
            throw AutomationError.decoding("无法编码 RPC 请求（method=\(method)）")
        }
        guard let nonce = SecureEnvelope.randomNonce() else {
            throw AutomationError.decoding("无法生成请求随机数")
        }
        let ts = Int(Date().timeIntervalSince1970)
        let envelope = SecureEnvelope.sealRequest(jsonBody: jsonBody, key: key, nonce: nonce, ts: ts)
        guard let envelopeBody = try? JSONSerialization.data(withJSONObject: envelope) else {
            throw AutomationError.decoding("无法编码请求信封")
        }

        let url = try Self.endpointURL(baseURL: base, path: "/rpc")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = Self.rpcTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = envelopeBody

        let (status, responseData) = try await send(request)

        guard status == 200 else {
            let err = Self.parseErrorBody(responseData)
            let code = err.code ?? ""
            let message = err.message ?? "HTTP \(status)"
            if status == 401 || (status == 400 && ["bad_envelope", "auth_required", "auth_failed", "bad_tag"].contains(code)) {
                clearCachedDeviceID(for: base)
            }
            if code == "ts_skew" {
                throw AutomationError.rpcError(code: "ts_skew", message: "手机与设备时钟偏差超过 120 秒，请校准时间")
            }
            if status == 401 || code == "auth_failed" || code == "unauthorized" || code == "bad_tag" {
                throw AutomationError.unauthorized(message.isEmpty ? "配对密钥已失效，请重新配对" : message)
            }
            throw AutomationError.rpcError(code: code.isEmpty ? "http_\(status)" : code, message: message)
        }

        guard let responseObj = (try? JSONSerialization.jsonObject(with: responseData)) as? [String: Any] else {
            throw AutomationError.decoding("无法解析响应信封")
        }
        let expectedNonceHex = SecureEnvelope.hexString(nonce)
        if let envNonce = responseObj["nonce"] as? String, envNonce.lowercased() != expectedNonceHex {
            throw AutomationError.decoding("响应 nonce 与请求不一致")
        }
        let plaintext: Data
        do {
            plaintext = try SecureEnvelope.openResponse(responseObj, key: key, nonce: nonce)
        } catch let error as SecureEnvelopeError {
            switch error {
            case .badEnvelope(let detail) where detail.contains("nonce"):
                throw AutomationError.decoding("响应 nonce 与请求不一致")
            case .notUTF8(let detail):
                throw AutomationError.decoding(detail)
            default:
                throw AutomationError.decoding("响应校验失败")
            }
        }
        guard let rpcObj = (try? JSONSerialization.jsonObject(with: plaintext)) as? [String: Any] else {
            throw AutomationError.decoding("无法解析 RPC 响应")
        }

        if let errorObj = rpcObj["error"] as? [String: Any] {
            let codeInt = Self.intValue(errorObj["code"])
            let codeString = Self.stringValue(errorObj["code"]) ?? "unknown"
            let message = (errorObj["message"] as? String) ?? "未知错误"
            if codeInt == Self.rpcUnauthorizedCode {
                clearCachedDeviceID(for: base)
                throw AutomationError.unauthorized(message)
            }
            if message.contains("has NOT run yet") {
                throw AutomationError.rpcError(code: "queued", message: message)
            }
            let lower = message.lowercased()
            let looksLikeTimeout = lower.contains("timeout") || lower.contains("timed out")
                || lower.contains("exceeded") || lower.contains("queued")
                || message.contains("超时")
            if codeInt == Self.rpcServerErrorCode && looksLikeTimeout {
                throw AutomationError.serverTimeout(message)
            }
            throw AutomationError.rpcError(code: codeString, message: message)
        }
        if let result = rpcObj["result"] {
            if let dict = result as? [String: Any] { return dict }
            return ["value": result]
        }
        throw AutomationError.decoding("RPC 响应缺少 result/error")
    }

    func clearPairing(baseURL: String) async {
        let base = Self.normalizeBaseURL(baseURL)
        var deviceID = cachedDeviceID(for: base)
        do {
            let info = try await whoAmI(baseURL: baseURL)
            deviceID = info.deviceID
        } catch {
            // Best effort: fall back to the cached device id (if any).
        }
        if let deviceID {
            tokenStore.delete(deviceID: deviceID)
        }
        clearCachedDeviceID(for: base)
    }

    // MARK: - Pairing lookup

    private func tokenRecord(for baseURL: String) async throws -> ICTRLTokenRecord {
        var deviceID = cachedDeviceID(for: baseURL)
        if deviceID == nil {
            let info = try await whoAmI(baseURL: baseURL)
            deviceID = info.deviceID
        }
        guard let id = deviceID, let record = tokenStore.load(deviceID: id) else {
            throw AutomationError.notPaired
        }
        return record
    }

    // MARK: - Transport

    private func send(_ request: URLRequest, pair: Bool = false) async throws -> (status: Int, data: Data) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AutomationError.network("服务端返回了无效的 HTTP 响应")
            }
            return (http.statusCode, data)
        } catch let error as URLError {
            throw Self.mapURLError(error, pair: pair)
        } catch let error as AutomationError {
            throw error
        } catch is CancellationError {
            throw AutomationError.cancelled
        } catch {
            throw AutomationError.network(error.localizedDescription)
        }
    }

    private static func mapURLError(_ error: URLError, pair: Bool) -> AutomationError {
        if error.code == .cancelled { return .cancelled }
        if pair && error.code == .timedOut {
            return .pairingDenied("等待设备确认超时")
        }
        switch error.code {
        case .timedOut:
            return .runnerUnreachable("连接超时，请确认设备上的 iCTRL 服务已启动")
        case .cannotConnectToHost:
            return .runnerUnreachable("连接被拒绝，请确认设备上的 iCTRL 服务已启动")
        case .cannotFindHost, .dnsLookupFailed:
            return .runnerUnreachable("找不到设备地址，请检查 iCTRL 地址配置")
        case .networkConnectionLost, .notConnectedToInternet:
            return .runnerUnreachable("网络连接不可用，请确认设备上的 iCTRL 服务已启动")
        default:
            return .runnerUnreachable(error.localizedDescription)
        }
    }

    // MARK: - State (lock-protected)

    private func cachedDeviceID(for baseURL: String) -> String? {
        let key = Self.normalizeBaseURL(baseURL)
        stateLock.lock()
        defer { stateLock.unlock() }
        return deviceIDCache[key]
    }

    private func setCachedDeviceID(_ deviceID: String, for baseURL: String) {
        let key = Self.normalizeBaseURL(baseURL)
        stateLock.lock()
        deviceIDCache[key] = deviceID
        stateLock.unlock()
    }

    private func clearCachedDeviceID(for baseURL: String) {
        let key = Self.normalizeBaseURL(baseURL)
        stateLock.lock()
        deviceIDCache.removeValue(forKey: key)
        stateLock.unlock()
    }

    private func nextRPCIdentifier() -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        let id = nextRPCID
        nextRPCID += 1
        return id
    }

    // MARK: - JSON helpers

    private struct PlainError {
        var code: String?
        var message: String?
        var retryAfter: Int?
    }

    /// Parse the server's plaintext error body: `{"error":{"code","message","retry_after"?}}`.
    private static func parseErrorBody(_ data: Data) -> PlainError {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return PlainError(code: nil, message: raw.isEmpty ? nil : String(raw.prefix(160)), retryAfter: nil)
        }
        if let err = obj["error"] as? [String: Any] {
            return PlainError(code: err["code"] as? String,
                              message: err["message"] as? String,
                              retryAfter: intValue(err["retry_after"]) ?? intValue(err["retryAfter"]))
        }
        if let msg = obj["error"] as? String {
            return PlainError(code: nil, message: msg, retryAfter: nil)
        }
        return PlainError(code: obj["code"] as? String, message: obj["message"] as? String, retryAfter: nil)
    }

    private static func stringValue(_ any: Any?) -> String? {
        if let s = any as? String { return s }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            return n.stringValue
        }
        if let i = any as? Int { return String(i) }
        return nil
    }

    private static func intValue(_ any: Any?) -> Int? {
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            let d = n.doubleValue
            guard d.isFinite, d == d.rounded() else { return nil }
            return n.intValue
        }
        if let i = any as? Int { return i }
        if let s = any as? String { return Int(s) }
        return nil
    }
}
