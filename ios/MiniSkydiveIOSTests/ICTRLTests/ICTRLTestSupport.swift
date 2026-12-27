import Foundation
import XCTest
@testable import MiniSkydiveIOS

/// URLProtocol mock: installs a per-test handler and records every request.
/// No real network is touched.
final class MockURLProtocol: URLProtocol {

    struct RecordedRequest {
        let method: String
        let path: String
        let url: String
        let headers: [String: String]
        let body: Data?
        let timeoutInterval: TimeInterval
    }

    struct MockResponse {
        let status: Int
        let body: Data
        let headers: [String: String]

        init(status: Int = 200, body: Data = Data(), headers: [String: String] = ["Content-Type": "application/json"]) {
            self.status = status
            self.body = body
            self.headers = headers
        }

        init(status: Int = 200, json: [String: Any]) {
            let data = (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
            self.init(status: status, body: data)
        }
    }

    typealias Handler = (URLRequest, Data?) throws -> MockResponse

    private static let lock = NSLock()
    private static var handler: Handler?
    private static var recorded: [RecordedRequest] = []

    static func reset(handler: @escaping Handler) {
        lock.lock()
        self.handler = handler
        self.recorded = []
        lock.unlock()
    }

    static func clear() {
        lock.lock()
        handler = nil
        recorded = []
        lock.unlock()
    }

    static var requests: [RecordedRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    static func requests(method: String, path: String) -> [RecordedRequest] {
        requests.filter { $0.method == method && $0.path == path }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? Self.readStream(request.httpBodyStream)
        let record = RecordedRequest(
            method: request.httpMethod ?? "GET",
            path: request.url?.path ?? "",
            url: request.url?.absoluteString ?? "",
            headers: request.allHTTPHeaderFields ?? [:],
            body: body,
            timeoutInterval: request.timeoutInterval
        )
        Self.lock.lock()
        Self.recorded.append(record)
        let handler = Self.handler
        Self.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        do {
            let mock = try handler(request, body)
            guard let url = request.url,
                  let response = HTTPURLResponse(url: url,
                                                 statusCode: mock.status,
                                                 httpVersion: "HTTP/1.1",
                                                 headerFields: mock.headers) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: mock.body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private static func readStream(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

enum ICTRLTestSupport {

    static let testKeyHex = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
    static let testKey = SecureEnvelope.data(hexString: testKeyHex)!
    static let testTokenID = "630dcd29"
    static let baseURL = "http://127.0.0.1:8200"
    static let deviceID = "device-test-1"

    static func makeMockSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        configuration.connectionProxyDictionary = [:]
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    static func jsonData(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    }

    static func jsonObject(_ data: Data?) -> [String: Any] {
        guard let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    static func errorBody(_ code: String, _ message: String, retryAfter: Int? = nil, serverTS: Int? = 1_767_225_600) -> Data {
        var error: [String: Any] = ["code": code, "message": message]
        if let retryAfter { error["retry_after"] = retryAfter }
        if let serverTS { error["server_ts"] = serverTS }
        return jsonData(["error": error])
    }

    static func makeRecord(deviceID: String = ICTRLTestSupport.deviceID,
                           key: Data = ICTRLTestSupport.testKey,
                           baseURL: String = ICTRLTestSupport.baseURL,
                           expiresAt: Date? = Date(timeIntervalSince1970: 1_800_000_000),
                           clientName: String = "MiniSkydive",
                           pairedAt: Date = Date(timeIntervalSince1970: 1_767_225_600)) -> ICTRLTokenRecord {
        ICTRLTokenRecord(deviceID: deviceID,
                         tokenID: SecureEnvelope.tokenID(for: key),
                         keyHex: SecureEnvelope.hexString(key),
                         clientName: clientName,
                         expiresAt: expiresAt,
                         baseURL: baseURL,
                         pairedAt: pairedAt)
    }

    /// Seal a JSON-RPC response object with the response-direction key under `nonce`.
    static func sealedResponseData(_ rpcObject: [String: Any], key: Data, nonce: Data) -> Data {
        let json = jsonData(rpcObject)
        let envelope = SecureEnvelope.sealResponse(jsonBody: json,
                                                   key: key,
                                                   nonce: nonce,
                                                   nonceHex: SecureEnvelope.hexString(nonce))
        return jsonData(envelope)
    }

    /// Extract nonce + decrypted JSON-RPC request from a POST /rpc body.
    static func openRPCRequest(_ body: Data?, key: Data) throws -> (nonce: Data, request: [String: Any]) {
        guard let body, let envelope = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "request body is not a JSON object"])
        }
        let plaintext = try SecureEnvelope.openRequest(envelope, key: key)
        guard let request = (try? JSONSerialization.jsonObject(with: plaintext)) as? [String: Any] else {
            throw NSError(domain: "test", code: 2, userInfo: [NSLocalizedDescriptionKey: "decrypted body is not JSON"])
        }
        guard let nonceHex = envelope["nonce"] as? String, let nonce = SecureEnvelope.data(hexString: nonceHex) else {
            throw NSError(domain: "test", code: 3, userInfo: [NSLocalizedDescriptionKey: "missing nonce"])
        }
        return (nonce, request)
    }

    /// Runs `body`, returning the thrown `AutomationError` (fails the test on success or other error).
    static func captureError(file: StaticString = #filePath,
                             line: UInt = #line,
                             _ body: () async throws -> Any) async -> AutomationError? {
        do {
            _ = try await body()
            XCTFail("预期抛出 AutomationError，但调用成功返回", file: file, line: line)
            return nil
        } catch let error as AutomationError {
            return error
        } catch {
            XCTFail("预期抛出 AutomationError，实际抛出：\(error)", file: file, line: line)
            return nil
        }
    }
}
