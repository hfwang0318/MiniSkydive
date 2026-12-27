import XCTest
@testable import MiniSkydiveIOS

final class ICTRLClientTests: XCTestCase {

    private var store: InMemoryTokenStore!
    private var client: ICTRLClient!

    private let baseURL = ICTRLTestSupport.baseURL
    private let deviceID = ICTRLTestSupport.deviceID
    private let key = ICTRLTestSupport.testKey

    override func setUp() {
        super.setUp()
        MockURLProtocol.clear()
        store = InMemoryTokenStore()
        client = ICTRLClient(tokenStore: store,
                             session: ICTRLTestSupport.makeMockSession(),
                             clientName: "MiniSkydive")
    }

    override func tearDown() {
        MockURLProtocol.clear()
        store = nil
        client = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func whoamiResponse(deviceID: String? = nil, protocolVersion: Any = 1) -> MockURLProtocol.MockResponse {
        MockURLProtocol.MockResponse(json: [
            "device_id": deviceID ?? self.deviceID,
            "protocol_version": protocolVersion,
            "server_version": "1.5.0",
        ])
    }

    private func record(deviceID: String? = nil) {
        store.save(ICTRLTestSupport.makeRecord(deviceID: deviceID ?? self.deviceID))
    }

    /// Builds a POST /rpc handler that seals `rpcResult` (or error) under the request nonce.
    private func sealedRPCResponse(_ makeResponse: @escaping ([String: Any]) -> [String: Any]) -> MockURLProtocol.Handler {
        let key = self.key
        return { request, body in
            let opened = try ICTRLTestSupport.openRPCRequest(body, key: key)
            let id = opened.request["id"] ?? 1
            var response = makeResponse(opened.request)
            response["jsonrpc"] = "2.0"
            response["id"] = id
            let data = ICTRLTestSupport.sealedResponseData(response, key: key, nonce: opened.nonce)
            return MockURLProtocol.MockResponse(status: 200, body: data)
        }
    }

    // MARK: - Loopback session

    func testMakeLoopbackSessionClearsProxyAndTimeouts() {
        let session = ICTRLClient.makeLoopbackSession()
        let config = session.configuration
        let proxy = config.connectionProxyDictionary
        XCTAssertTrue(proxy == nil || proxy?.isEmpty == true,
                      "connectionProxyDictionary 必须为空（显式清空），避免系统代理吞掉回环请求")
        XCTAssertEqual((proxy ?? [:]).count, 0)
        XCTAssertEqual(config.timeoutIntervalForRequest, 35, accuracy: 0.01)
        XCTAssertEqual(config.timeoutIntervalForResource, 180, accuracy: 0.01)
        XCTAssertEqual(config.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertFalse(config.waitsForConnectivity)
        XCTAssertTrue(config.urlCache == nil)
        XCTAssertFalse(config.protocolClasses?.contains(where: { ObjectIdentifier($0) == ObjectIdentifier(MockURLProtocol.self) }) ?? false)
    }

    // MARK: - whoAmI

    func testWhoAmIParsesDeviceInfo() async throws {
        MockURLProtocol.reset { [deviceID] request, _ in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/whoami")
            return MockURLProtocol.MockResponse(json: [
                "device_id": deviceID,
                "protocol_version": 1,
                "server_version": "1.5.0",
            ])
        }
        let info = try await client.whoAmI(baseURL: baseURL)
        XCTAssertEqual(info, ICTRLDeviceInfo(deviceID: deviceID, protocolVersion: "1", serverVersion: "1.5.0"))
        let req = try XCTUnwrap(MockURLProtocol.requests(method: "GET", path: "/whoami").first)
        XCTAssertEqual(req.timeoutInterval, 5, accuracy: 0.01, "/whoami 请求超时应为 5 秒")
    }

    func testWhoAmIAcceptsStringProtocolVersionAndNormalizesBaseURL() async throws {
        MockURLProtocol.reset { _, _ in
            MockURLProtocol.MockResponse(json: [
                "device_id": "dev-2",
                "protocol_version": "v1",
                "server_version": "2.0.0",
            ])
        }
        let info = try await client.whoAmI(baseURL: "  http://127.0.0.1:8200///  ")
        XCTAssertEqual(info.deviceID, "dev-2")
        XCTAssertEqual(info.protocolVersion, "v1")
        XCTAssertEqual(info.serverVersion, "2.0.0")
        let req = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(req.path, "/whoami")
        XCTAssertEqual(req.url, "http://127.0.0.1:8200/whoami")
    }

    func testWhoAmIConnectionRefusedMapsToRunnerUnreachable() async {
        MockURLProtocol.reset { _, _ in throw URLError(.cannotConnectToHost) }
        let error = await ICTRLTestSupport.captureError { try await self.client.whoAmI(baseURL: self.baseURL) }
        guard let error, case .runnerUnreachable = error else {
            return XCTFail("连接拒绝应映射为 runnerUnreachable，实际：\(String(describing: error))")
        }
    }

    func testWhoAmITimeoutMapsToRunnerUnreachable() async {
        MockURLProtocol.reset { _, _ in throw URLError(.timedOut) }
        let error = await ICTRLTestSupport.captureError { try await self.client.whoAmI(baseURL: self.baseURL) }
        guard let error, case .runnerUnreachable = error else {
            return XCTFail("超时应映射为 runnerUnreachable，实际：\(String(describing: error))")
        }
    }

    func testWhoAmINetworkLostMapsToRunnerUnreachable() async {
        MockURLProtocol.reset { _, _ in throw URLError(.networkConnectionLost) }
        let error = await ICTRLTestSupport.captureError { try await self.client.whoAmI(baseURL: self.baseURL) }
        guard let error, case .runnerUnreachable = error else {
            return XCTFail("连接中断应映射为 runnerUnreachable，实际：\(String(describing: error))")
        }
    }

    func testWhoAmINon200MapsToRPCError() async {
        MockURLProtocol.reset { _, _ in
            MockURLProtocol.MockResponse(status: 500, body: ICTRLTestSupport.errorBody("internal", "boom"))
        }
        let error = await ICTRLTestSupport.captureError { try await self.client.whoAmI(baseURL: self.baseURL) }
        guard let error, case .rpcError(let code, let message) = error else {
            return XCTFail("非 200 应映射为 rpcError，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "internal")
        XCTAssertEqual(message, "boom")
    }

    // MARK: - Pair

    func testPairPlainStoresTokenRecord() async throws {
        let keyHex = ICTRLTestSupport.testKeyHex
        let deviceID = self.deviceID
        MockURLProtocol.reset { request, body in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: [
                    "device_id": deviceID,
                    "protocol_version": 1,
                    "server_version": "1.5.0",
                ])
            }
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/pair")
            let obj = ICTRLTestSupport.jsonObject(body)
            XCTAssertEqual(obj["client_name"] as? String, "MiniSkydive", "pair 请求体 client_name 应正确")
            XCTAssertEqual(obj["plain"] as? Bool, true, "pair 请求体应带 plain:true")
            XCTAssertNil(obj["pub"])
            return MockURLProtocol.MockResponse(json: [
                "tok": "session-id-not-key",
                "client_name": "MiniSkydive",
                "expires": 1_800_000_000,
                "token": keyHex,
            ])
        }

        let info = try await client.pair(baseURL: "  \(baseURL)/ ", clientName: "MiniSkydive")
        XCTAssertEqual(info.deviceID, deviceID)
        XCTAssertEqual(info.serverVersion, "1.5.0")

        let saved = try XCTUnwrap(store.load(deviceID: deviceID), "配对成功后应保存 token 记录")
        XCTAssertEqual(saved.keyHex, keyHex)
        XCTAssertEqual(saved.tokenID, ICTRLTestSupport.testTokenID)
        XCTAssertEqual(saved.deviceID, deviceID)
        XCTAssertEqual(saved.clientName, "MiniSkydive")
        XCTAssertEqual(saved.expiresAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(saved.baseURL, baseURL, "baseURL 应去除首尾空白与末尾斜杠")
        XCTAssertEqual(saved.pairedAt.timeIntervalSinceNow, 0, accuracy: 5)

        let pairReq = try XCTUnwrap(MockURLProtocol.requests(method: "POST", path: "/pair").first)
        XCTAssertEqual(pairReq.timeoutInterval, 100, accuracy: 0.01, "pair 请求超时应为 100 秒，等待机主点允许")
    }

    func testPairDenied403MapsToPairingDenied() async {
        MockURLProtocol.reset { request, _ in
            if request.url?.path == "/whoami" { return self.whoamiResponse() }
            return MockURLProtocol.MockResponse(status: 403,
                                                body: ICTRLTestSupport.errorBody("pair_denied", "User rejected or approval timed out"))
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.pair(baseURL: self.baseURL, clientName: "MiniSkydive")
        }
        guard let error, case .pairingDenied = error else {
            return XCTFail("403 pair_denied 应映射为 pairingDenied，实际：\(String(describing: error))")
        }
        XCTAssertNil(store.load(deviceID: deviceID), "配对被拒绝不应保存密钥")
    }

    func testPairPlainForbidden403MapsToRPCError() async {
        MockURLProtocol.reset { request, _ in
            if request.url?.path == "/whoami" { return self.whoamiResponse() }
            return MockURLProtocol.MockResponse(status: 403,
                                                body: ICTRLTestSupport.errorBody("plain_forbidden", "Plain grant is localhost/USB only"))
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.pair(baseURL: self.baseURL, clientName: "MiniSkydive")
        }
        guard let error, case .rpcError(let code, _) = error else {
            return XCTFail("403 plain_forbidden 应映射为 rpcError，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "plain_forbidden")
    }

    func testPairBusy429MapsToPairingBusyWithRetryAfter() async {
        MockURLProtocol.reset { request, _ in
            if request.url?.path == "/whoami" { return self.whoamiResponse() }
            return MockURLProtocol.MockResponse(status: 429,
                                                body: ICTRLTestSupport.errorBody("pair_busy", "Another pairing request is waiting", retryAfter: 12))
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.pair(baseURL: self.baseURL, clientName: "MiniSkydive")
        }
        guard let error, case .pairingBusy(let detail) = error else {
            return XCTFail("429 应映射为 pairingBusy，实际：\(String(describing: error))")
        }
        XCTAssertTrue(detail.contains("12"), "pairingBusy 详情应包含 retry_after，实际：\(detail)")
    }

    func testPairCooldown429MapsToPairingBusy() async {
        MockURLProtocol.reset { request, _ in
            if request.url?.path == "/whoami" { return self.whoamiResponse() }
            return MockURLProtocol.MockResponse(status: 429,
                                                body: ICTRLTestSupport.errorBody("pair_cooldown", "A pairing request was just refused", retryAfter: 30))
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.pair(baseURL: self.baseURL, clientName: "MiniSkydive")
        }
        guard let error, case .pairingBusy(let detail) = error else {
            return XCTFail("429 pair_cooldown 应映射为 pairingBusy，实际：\(String(describing: error))")
        }
        XCTAssertTrue(detail.contains("30"))
    }

    func testPairBadRequest400MapsToRPCError() async {
        MockURLProtocol.reset { request, _ in
            if request.url?.path == "/whoami" { return self.whoamiResponse() }
            return MockURLProtocol.MockResponse(status: 400,
                                                body: ICTRLTestSupport.errorBody("bad_request", "client_name is required"))
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.pair(baseURL: self.baseURL, clientName: "MiniSkydive")
        }
        guard let error, case .rpcError(let code, _) = error else {
            return XCTFail("400 应映射为 rpcError，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "bad_request")
    }

    func testPairUnreachableMapsToRunnerUnreachable() async {
        MockURLProtocol.reset { request, _ in
            if request.url?.path == "/whoami" { return self.whoamiResponse() }
            throw URLError(.cannotConnectToHost)
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.pair(baseURL: self.baseURL, clientName: "MiniSkydive")
        }
        guard let error, case .runnerUnreachable = error else {
            return XCTFail("连接失败应映射为 runnerUnreachable，实际：\(String(describing: error))")
        }
    }

    func testPairTimeoutMapsToPairingDenied() async {
        MockURLProtocol.reset { request, _ in
            if request.url?.path == "/whoami" { return self.whoamiResponse() }
            throw URLError(.timedOut)
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.pair(baseURL: self.baseURL, clientName: "MiniSkydive")
        }
        guard let error, case .pairingDenied(let detail) = error else {
            return XCTFail("pair 超时应映射为 pairingDenied，实际：\(String(describing: error))")
        }
        XCTAssertTrue(detail.contains("超时"), "超时提示应可读，实际：\(detail)")
    }

    func testPairWhoAmIFailurePropagates() async {
        MockURLProtocol.reset { _, _ in throw URLError(.cannotConnectToHost) }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.pair(baseURL: self.baseURL, clientName: "MiniSkydive")
        }
        guard let error, case .runnerUnreachable = error else {
            return XCTFail("whoami 失败应映射为 runnerUnreachable，实际：\(String(describing: error))")
        }
        XCTAssertTrue(MockURLProtocol.requests(method: "POST", path: "/pair").isEmpty, "whoami 失败不应再尝试 /pair")
    }

    func testPairInvalidTokenMapsToDecoding() async {
        MockURLProtocol.reset { request, _ in
            if request.url?.path == "/whoami" { return self.whoamiResponse() }
            return MockURLProtocol.MockResponse(json: ["token": "zzzz-not-hex", "client_name": "MiniSkydive", "expires": 1_800_000_000])
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.pair(baseURL: self.baseURL, clientName: "MiniSkydive")
        }
        guard let error, case .decoding = error else {
            return XCTFail("非法 token 应映射为 decoding，实际：\(String(describing: error))")
        }
        XCTAssertNil(store.load(deviceID: deviceID))
    }

    func testPairWrongKeyLengthMapsToDecoding() async {
        MockURLProtocol.reset { request, _ in
            if request.url?.path == "/whoami" { return self.whoamiResponse() }
            return MockURLProtocol.MockResponse(json: ["token": "00112233", "client_name": "MiniSkydive", "expires": 1_800_000_000])
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.pair(baseURL: self.baseURL, clientName: "MiniSkydive")
        }
        guard let error, case .decoding = error else {
            return XCTFail("密钥长度不对应映射为 decoding，实际：\(String(describing: error))")
        }
    }

    // MARK: - call

    func testCallSealsRequestAndOpensSealedResponse() async throws {
        record()
        let key = self.key
        let expectedTokenID = ICTRLTestSupport.testTokenID
        let deviceID = self.deviceID
        var seenIDs: [Int] = []
        MockURLProtocol.reset { request, body in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": deviceID, "protocol_version": 1, "server_version": "1.5.0"])
            }
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/rpc")
            let rawEnvelope = ICTRLTestSupport.jsonObject(body)
            XCTAssertEqual(rawEnvelope["v"] as? Int, 1, "请求体必须是 v1 信封")
            XCTAssertEqual(rawEnvelope["tok"] as? String, expectedTokenID, "tok 应为 SHA256(K) 前 4 字节 hex")
            let ts = try XCTUnwrap(rawEnvelope["ts"] as? Int)
            XCTAssertEqual(Double(ts), Date().timeIntervalSince1970, accuracy: 5, "ts 应接近当前时间")
            let nonceHex = try XCTUnwrap(rawEnvelope["nonce"] as? String)
            XCTAssertEqual(nonceHex.count, 32, "nonce 应为 16 字节（32 hex）")
            XCTAssertEqual((rawEnvelope["tag"] as? String)?.count, 64, "tag 应为 32 字节（64 hex）")

            let opened = try ICTRLTestSupport.openRPCRequest(body, key: key)
            let rpc = opened.request
            XCTAssertEqual(rpc["jsonrpc"] as? String, "2.0")
            XCTAssertEqual(rpc["method"] as? String, "tap")
            let params = try XCTUnwrap(rpc["params"] as? [String: Any])
            XCTAssertEqual((params["x"] as? NSNumber)?.doubleValue, 201.0)
            XCTAssertEqual((params["y"] as? NSNumber)?.doubleValue, 215.0)
            let id = try XCTUnwrap(rpc["id"] as? Int)
            seenIDs.append(id)

            let response: [String: Any] = [
                "jsonrpc": "2.0",
                "id": id,
                "result": ["message": "Tapped at (201, 215)", "ok": true],
            ]
            let sealed = ICTRLTestSupport.sealedResponseData(response, key: key, nonce: opened.nonce)
            return MockURLProtocol.MockResponse(status: 200, body: sealed)
        }

        let result = try await client.call(baseURL: baseURL, method: "tap", params: ["x": 201.0, "y": 215.0])
        XCTAssertEqual(result["message"] as? String, "Tapped at (201, 215)")
        XCTAssertEqual(result["ok"] as? Bool, true)

        let rpcReq = try XCTUnwrap(MockURLProtocol.requests(method: "POST", path: "/rpc").first)
        XCTAssertEqual(rpcReq.timeoutInterval, 35, accuracy: 0.01, "/rpc 请求超时应为 35 秒")
        XCTAssertEqual(rpcReq.headers["Content-Type"], "application/json")

        // Second call increments the JSON-RPC id.
        _ = try await client.call(baseURL: baseURL, method: "tap", params: ["x": 201.0, "y": 215.0])
        XCTAssertEqual(seenIDs, [1, 2], "JSON-RPC id 应递增")
        // Device id was cached by the first whoami; only one GET /whoami total.
        XCTAssertEqual(MockURLProtocol.requests(method: "GET", path: "/whoami").count, 1)
    }

    func testCallWrapsNonObjectResult() async throws {
        record()
        MockURLProtocol.reset { request, body in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": self.deviceID, "protocol_version": 1, "server_version": "1.5.0"])
            }
            let opened = try ICTRLTestSupport.openRPCRequest(body, key: self.key)
            let id = opened.request["id"] ?? 1
            let response: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": true]
            let sealed = ICTRLTestSupport.sealedResponseData(response, key: self.key, nonce: opened.nonce)
            return MockURLProtocol.MockResponse(status: 200, body: sealed)
        }
        let result = try await client.call(baseURL: baseURL, method: "is_locked", params: [:])
        XCTAssertEqual(result["value"] as? Bool, true, "非对象 result 应包装为 [\"value\": result]")
    }

    func testCallSealedUnauthorizedCodeMapsToUnauthorized() async {
        record()
        MockURLProtocol.reset { request, body in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": self.deviceID, "protocol_version": 1, "server_version": "1.5.0"])
            }
            let opened = try ICTRLTestSupport.openRPCRequest(body, key: self.key)
            let response: [String: Any] = [
                "jsonrpc": "2.0",
                "id": opened.request["id"] ?? 1,
                "error": ["code": -32099, "message": "Unauthorized: valid auth token required"],
            ]
            let sealed = ICTRLTestSupport.sealedResponseData(response, key: self.key, nonce: opened.nonce)
            return MockURLProtocol.MockResponse(status: 200, body: sealed)
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.call(baseURL: self.baseURL, method: "device_info", params: [:])
        }
        guard let error, case .unauthorized = error else {
            return XCTFail("-32099 应映射为 unauthorized，实际：\(String(describing: error))")
        }
    }

    func testCallSealedGenericRPCErrorMapsToRPCError() async {
        record()
        let key = self.key
        let deviceID = self.deviceID
        MockURLProtocol.reset { request, body in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": deviceID, "protocol_version": 1, "server_version": "1.5.0"])
            }
            let opened = try ICTRLTestSupport.openRPCRequest(body, key: key)
            let response: [String: Any] = [
                "jsonrpc": "2.0",
                "id": opened.request["id"] ?? 1,
                "error": ["code": -32602, "message": "Invalid params: missing text"],
            ]
            let sealed = ICTRLTestSupport.sealedResponseData(response, key: key, nonce: opened.nonce)
            return MockURLProtocol.MockResponse(status: 200, body: sealed)
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.call(baseURL: self.baseURL, method: "type", params: [:])
        }
        guard let error, case .rpcError(let code, let message) = error else {
            return XCTFail("其它 JSON-RPC 错误应映射为 rpcError，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "-32602")
        XCTAssertEqual(message, "Invalid params: missing text")
    }

    func testCallSealedQueuedErrorMapsToQueuedRPCError() async {
        record()
        let key = self.key
        let deviceID = self.deviceID
        MockURLProtocol.reset { request, body in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": deviceID, "protocol_version": 1, "server_version": "1.5.0"])
            }
            let opened = try ICTRLTestSupport.openRPCRequest(body, key: key)
            let response: [String: Any] = [
                "jsonrpc": "2.0",
                "id": opened.request["id"] ?? 1,
                "error": ["code": -32000, "message": "tap has NOT run yet: it is queued behind tap, which is stuck and can't be cancelled."],
            ]
            let sealed = ICTRLTestSupport.sealedResponseData(response, key: key, nonce: opened.nonce)
            return MockURLProtocol.MockResponse(status: 200, body: sealed)
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.call(baseURL: self.baseURL, method: "tap", params: ["x": 1.0, "y": 2.0])
        }
        guard let error, case .rpcError(let code, let message) = error else {
            return XCTFail("排队错误应映射为 rpcError(code: queued)，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "queued")
        XCTAssertTrue(message.contains("has NOT run yet"))
    }

    func testCallSealedServerTimeoutMapsToServerTimeout() async {
        record()
        let key = self.key
        let deviceID = self.deviceID
        MockURLProtocol.reset { request, body in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": deviceID, "protocol_version": 1, "server_version": "1.5.0"])
            }
            let opened = try ICTRLTestSupport.openRPCRequest(body, key: key)
            let response: [String: Any] = [
                "jsonrpc": "2.0",
                "id": opened.request["id"] ?? 1,
                "error": ["code": -32000, "message": "tap exceeded 6s and may still be running on the device. Do NOT blindly retry"],
            ]
            let sealed = ICTRLTestSupport.sealedResponseData(response, key: key, nonce: opened.nonce)
            return MockURLProtocol.MockResponse(status: 200, body: sealed)
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.call(baseURL: self.baseURL, method: "tap", params: ["x": 1.0, "y": 2.0])
        }
        guard let error, case .serverTimeout = error else {
            return XCTFail("服务端超时应映射为 serverTimeout，实际：\(String(describing: error))")
        }
    }

    func testCallPlain401AuthFailedMapsToUnauthorizedAndClearsCache() async {
        record()
        let deviceID = self.deviceID
        MockURLProtocol.reset { request, _ in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": deviceID, "protocol_version": 1, "server_version": "1.5.0"])
            }
            return MockURLProtocol.MockResponse(status: 401,
                                                body: ICTRLTestSupport.errorBody("auth_failed", "Authentication failed — this key is not usable"))
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.call(baseURL: self.baseURL, method: "device_info", params: [:])
        }
        guard let error, case .unauthorized = error else {
            return XCTFail("明文 401 auth_failed 应映射为 unauthorized，实际：\(String(describing: error))")
        }
        XCTAssertEqual(MockURLProtocol.requests(method: "GET", path: "/whoami").count, 1)

        // Cache was cleared: the next call resolves the device id again via /whoami.
        _ = await ICTRLTestSupport.captureError {
            try await self.client.call(baseURL: self.baseURL, method: "device_info", params: [:])
        }
        XCTAssertEqual(MockURLProtocol.requests(method: "GET", path: "/whoami").count, 2, "401 后应清除内存缓存")
    }

    func testCallTsSkewMapsToReadableRPCError() async {
        record()
        let deviceID = self.deviceID
        MockURLProtocol.reset { request, _ in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": deviceID, "protocol_version": 1, "server_version": "1.5.0"])
            }
            return MockURLProtocol.MockResponse(status: 401,
                                                body: ICTRLTestSupport.errorBody("ts_skew", "Timestamp outside ±120s window"))
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.call(baseURL: self.baseURL, method: "device_info", params: [:])
        }
        guard let error, case .rpcError(let code, let message) = error else {
            return XCTFail("ts_skew 应映射为 rpcError(ts_skew)，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "ts_skew")
        XCTAssertTrue(message.contains("120"), "提示应说明 120 秒时钟偏差，实际：\(message)")
    }

    func testCallBadEnvelope400MapsToRPCError() async {
        record()
        let deviceID = self.deviceID
        MockURLProtocol.reset { request, _ in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": deviceID, "protocol_version": 1, "server_version": "1.5.0"])
            }
            return MockURLProtocol.MockResponse(status: 400,
                                                body: ICTRLTestSupport.errorBody("bad_envelope", "Body must be a v1 encrypted envelope"))
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.call(baseURL: self.baseURL, method: "device_info", params: [:])
        }
        guard let error, case .rpcError(let code, _) = error else {
            return XCTFail("400 bad_envelope 应映射为 rpcError，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "bad_envelope")
    }

    func testCallNotPairedWhenNoRecord() async {
        MockURLProtocol.reset { request, _ in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": "other-device", "protocol_version": 1, "server_version": "1.5.0"])
            }
            XCTFail("未配对时不应发送 /rpc 请求")
            return MockURLProtocol.MockResponse(status: 500)
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.call(baseURL: self.baseURL, method: "device_info", params: [:])
        }
        guard let error, case .notPaired = error else {
            return XCTFail("无密钥记录应抛 notPaired，实际：\(String(describing: error))")
        }
        XCTAssertTrue(MockURLProtocol.requests(method: "POST", path: "/rpc").isEmpty)
    }

    func testCallResponseNonceMismatchMapsToDecoding() async {
        record()
        let key = self.key
        let deviceID = self.deviceID
        MockURLProtocol.reset { request, body in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": deviceID, "protocol_version": 1, "server_version": "1.5.0"])
            }
            let opened = try ICTRLTestSupport.openRPCRequest(body, key: key)
            let response: [String: Any] = ["jsonrpc": "2.0", "id": opened.request["id"] ?? 1, "result": ["ok": true]]
            let otherNonce = Data(repeating: 0x5A, count: 16)
            let sealed = ICTRLTestSupport.sealedResponseData(response, key: key, nonce: otherNonce)
            return MockURLProtocol.MockResponse(status: 200, body: sealed)
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.call(baseURL: self.baseURL, method: "device_info", params: [:])
        }
        guard let error, case .decoding = error else {
            return XCTFail("响应 nonce 不一致应映射为 decoding，实际：\(String(describing: error))")
        }
    }

    func testCallResponseBadTagMapsToDecoding() async {
        record()
        let key = self.key
        let deviceID = self.deviceID
        MockURLProtocol.reset { request, body in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": deviceID, "protocol_version": 1, "server_version": "1.5.0"])
            }
            let opened = try ICTRLTestSupport.openRPCRequest(body, key: key)
            let response: [String: Any] = ["jsonrpc": "2.0", "id": opened.request["id"] ?? 1, "result": ["ok": true]]
            let json = ICTRLTestSupport.jsonData(response)
            var envelope = SecureEnvelope.sealResponse(jsonBody: json, key: key, nonce: opened.nonce,
                                                      nonceHex: SecureEnvelope.hexString(opened.nonce))
            var tag = SecureEnvelope.data(hexString: envelope["tag"] as! String)!
            tag[0] ^= 0x01
            envelope["tag"] = SecureEnvelope.hexString(tag)
            return MockURLProtocol.MockResponse(status: 200, body: ICTRLTestSupport.jsonData(envelope))
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.call(baseURL: self.baseURL, method: "device_info", params: [:])
        }
        guard let error, case .decoding = error else {
            return XCTFail("响应 tag 校验失败应映射为 decoding，实际：\(String(describing: error))")
        }
    }

    func testCallMissingResultAndErrorMapsToDecoding() async {
        record()
        let key = self.key
        let deviceID = self.deviceID
        MockURLProtocol.reset { request, body in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": deviceID, "protocol_version": 1, "server_version": "1.5.0"])
            }
            let opened = try ICTRLTestSupport.openRPCRequest(body, key: key)
            let response: [String: Any] = ["jsonrpc": "2.0", "id": opened.request["id"] ?? 1]
            let sealed = ICTRLTestSupport.sealedResponseData(response, key: key, nonce: opened.nonce)
            return MockURLProtocol.MockResponse(status: 200, body: sealed)
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.call(baseURL: self.baseURL, method: "device_info", params: [:])
        }
        guard let error, case .decoding = error else {
            return XCTFail("缺少 result/error 应映射为 decoding，实际：\(String(describing: error))")
        }
    }

    func testCallNetworkErrorMapsToRunnerUnreachable() async {
        record()
        let deviceID = self.deviceID
        MockURLProtocol.reset { request, _ in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": deviceID, "protocol_version": 1, "server_version": "1.5.0"])
            }
            throw URLError(.networkConnectionLost)
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.client.call(baseURL: self.baseURL, method: "device_info", params: [:])
        }
        guard let error, case .runnerUnreachable = error else {
            return XCTFail("/rpc 网络错误应映射为 runnerUnreachable，实际：\(String(describing: error))")
        }
    }

    func testCallUsesCachedDeviceIDAfterPair() async throws {
        MockURLProtocol.reset { request, body in
            if request.url?.path == "/whoami" {
                return self.whoamiResponse()
            }
            if request.url?.path == "/pair" {
                return MockURLProtocol.MockResponse(json: [
                    "tok": "session", "client_name": "MiniSkydive",
                    "expires": 1_800_000_000, "token": ICTRLTestSupport.testKeyHex,
                ])
            }
            let opened = try ICTRLTestSupport.openRPCRequest(body, key: self.key)
            let response: [String: Any] = ["jsonrpc": "2.0", "id": opened.request["id"] ?? 1, "result": ["ok": true]]
            let sealed = ICTRLTestSupport.sealedResponseData(response, key: self.key, nonce: opened.nonce)
            return MockURLProtocol.MockResponse(status: 200, body: sealed)
        }
        _ = try await client.pair(baseURL: baseURL, clientName: "MiniSkydive")
        XCTAssertEqual(MockURLProtocol.requests(method: "GET", path: "/whoami").count, 1)

        _ = try await client.call(baseURL: baseURL, method: "device_info", params: [:])
        XCTAssertEqual(MockURLProtocol.requests(method: "GET", path: "/whoami").count, 1, "配对后应复用内存缓存的 deviceID")
        XCTAssertEqual(MockURLProtocol.requests(method: "POST", path: "/pair").count, 1)
    }

    // MARK: - pairingStatus / connectionStatus

    func testPairingStatusPaired() async {
        record()
        MockURLProtocol.reset { _, _ in self.whoamiResponse() }
        let status = await client.pairingStatus(baseURL: baseURL)
        XCTAssertTrue(status.isPaired)
        XCTAssertEqual(status.deviceID, deviceID)
        XCTAssertEqual(status.clientName, "MiniSkydive")
        XCTAssertEqual(status.expiresAt, Date(timeIntervalSince1970: 1_800_000_000))
    }

    func testPairingStatusNotPaired() async {
        MockURLProtocol.reset { _, _ in self.whoamiResponse() }
        let status = await client.pairingStatus(baseURL: baseURL)
        XCTAssertFalse(status.isPaired)
        XCTAssertEqual(status.deviceID, deviceID)
        XCTAssertNil(status.clientName)
        XCTAssertNil(status.expiresAt)
    }

    func testPairingStatusWhoAmIFailed() async {
        MockURLProtocol.reset { _, _ in throw URLError(.cannotConnectToHost) }
        let status = await client.pairingStatus(baseURL: baseURL)
        XCTAssertFalse(status.isPaired)
        XCTAssertNil(status.deviceID)
    }

    func testConnectionStatusRunnerNotRunning() async {
        MockURLProtocol.reset { _, _ in throw URLError(.cannotConnectToHost) }
        let status = await client.connectionStatus(baseURL: baseURL)
        guard case .runnerNotRunning(let reason) = status else {
            return XCTFail("whoami 失败应返回 runnerNotRunning，实际：\(status)")
        }
        XCTAssertFalse(reason.isEmpty)
    }

    func testConnectionStatusNotPairedWhenNoRecord() async {
        MockURLProtocol.reset { _, _ in self.whoamiResponse() }
        let status = await client.connectionStatus(baseURL: baseURL)
        guard case .notPaired(let info) = status else {
            return XCTFail("无 token 应返回 notPaired，实际：\(status)")
        }
        XCTAssertEqual(info.deviceID, deviceID)
    }

    func testConnectionStatusPairedWhenDeviceInfoSucceeds() async {
        record()
        let key = self.key
        let deviceID = self.deviceID
        MockURLProtocol.reset { request, body in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": deviceID, "protocol_version": 1, "server_version": "1.5.0"])
            }
            let opened = try ICTRLTestSupport.openRPCRequest(body, key: key)
            XCTAssertEqual(opened.request["method"] as? String, "device_info")
            let response: [String: Any] = ["jsonrpc": "2.0", "id": opened.request["id"] ?? 1, "result": ["device_name": "iPhone"]]
            let sealed = ICTRLTestSupport.sealedResponseData(response, key: key, nonce: opened.nonce)
            return MockURLProtocol.MockResponse(status: 200, body: sealed)
        }
        let status = await client.connectionStatus(baseURL: baseURL)
        guard case .paired(let info, let expiresAt) = status else {
            return XCTFail("device_info 成功应返回 paired，实际：\(status)")
        }
        XCTAssertEqual(info.deviceID, deviceID)
        XCTAssertEqual(expiresAt, Date(timeIntervalSince1970: 1_800_000_000))
    }

    func testConnectionStatusUnauthorizedReturnsNotPaired() async {
        record()
        let deviceID = self.deviceID
        MockURLProtocol.reset { request, _ in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": deviceID, "protocol_version": 1, "server_version": "1.5.0"])
            }
            return MockURLProtocol.MockResponse(status: 401,
                                                body: ICTRLTestSupport.errorBody("auth_failed", "key not usable"))
        }
        let status = await client.connectionStatus(baseURL: baseURL)
        guard case .notPaired(let info) = status else {
            return XCTFail("device_info 返回 401 应返回 notPaired，实际：\(status)")
        }
        XCTAssertEqual(info.deviceID, deviceID)
    }

    func testConnectionStatusTransientErrorStillPaired() async {
        record()
        let key = self.key
        let deviceID = self.deviceID
        MockURLProtocol.reset { request, body in
            if request.url?.path == "/whoami" {
                return MockURLProtocol.MockResponse(json: ["device_id": deviceID, "protocol_version": 1, "server_version": "1.5.0"])
            }
            let opened = try ICTRLTestSupport.openRPCRequest(body, key: key)
            let response: [String: Any] = [
                "jsonrpc": "2.0",
                "id": opened.request["id"] ?? 1,
                "error": ["code": -32000, "message": "device_info exceeded 6s and may still be running on the device."],
            ]
            let sealed = ICTRLTestSupport.sealedResponseData(response, key: key, nonce: opened.nonce)
            return MockURLProtocol.MockResponse(status: 200, body: sealed)
        }
        let status = await client.connectionStatus(baseURL: baseURL)
        guard case .paired(let info, let expiresAt) = status else {
            return XCTFail("超时/排队等临时错误不应误报未配对，实际：\(status)")
        }
        XCTAssertEqual(info.deviceID, deviceID)
        XCTAssertEqual(expiresAt, Date(timeIntervalSince1970: 1_800_000_000))
    }

    // MARK: - clearPairing

    func testClearPairingDeletesRecord() async {
        record()
        MockURLProtocol.reset { _, _ in self.whoamiResponse() }
        await client.clearPairing(baseURL: baseURL)
        XCTAssertNil(store.load(deviceID: deviceID), "clearPairing 应删除 token 记录")
    }

    func testClearPairingFallsBackToCachedDeviceIDWhenWhoAmIFails() async {
        record()
        MockURLProtocol.reset { _, _ in self.whoamiResponse() }
        _ = try? await client.whoAmI(baseURL: baseURL) // caches deviceID
        MockURLProtocol.reset { _, _ in throw URLError(.cannotConnectToHost) }
        await client.clearPairing(baseURL: baseURL)
        XCTAssertNil(store.load(deviceID: deviceID), "whoami 失败时也应使用缓存的 deviceID 删除记录")
    }
}
