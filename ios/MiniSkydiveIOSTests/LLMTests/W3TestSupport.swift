import Foundation
import XCTest
@testable import MiniSkydiveIOS

// W3 测试公共设施：离线 URLProtocol mock、请求捕获、流式收集辅助。
// 所有类型加 W3 前缀，避免与 W1/W2/W4 的测试辅助类型在同一测试 module 内重名。

struct W3StubResponse {
    var statusCode: Int = 200
    var headers: [String: String] = ["Content-Type": "application/json"]
    var chunks: [Data] = []
    var responseDelay: TimeInterval = 0
    var chunkDelay: TimeInterval = 0
    var error: Error?
    var hang: Bool = false
}

struct W3CapturedRequest {
    let url: URL?
    let method: String?
    let headers: [String: String]
    let body: Data?

    func header(_ name: String) -> String? {
        headers.first { $0.key.lowercased() == name.lowercased() }?.value
    }
}

final class W3URLProtocol: URLProtocol {
    private static let staticLock = NSLock()
    private static var stub: ((URLRequest) -> W3StubResponse)?
    private static var captured: [W3CapturedRequest] = []
    private static var stopCountValue = 0

    static func reset() {
        staticLock.lock()
        stub = nil
        captured = []
        stopCountValue = 0
        staticLock.unlock()
    }

    static func configure(_ stub: @escaping (URLRequest) -> W3StubResponse) {
        staticLock.lock()
        self.stub = stub
        captured = []
        stopCountValue = 0
        staticLock.unlock()
    }

    static var capturedRequests: [W3CapturedRequest] {
        staticLock.lock()
        defer { staticLock.unlock() }
        return captured
    }

    static var stopCount: Int {
        staticLock.lock()
        defer { staticLock.unlock() }
        return stopCountValue
    }

    private static func record(_ request: URLRequest) -> W3StubResponse {
        staticLock.lock()
        let currentStub = stub
        captured.append(
            W3CapturedRequest(
                url: request.url,
                method: request.httpMethod,
                headers: request.allHTTPHeaderFields ?? [:],
                body: request.w3BodyData()
            )
        )
        staticLock.unlock()
        return currentStub?(request) ?? W3StubResponse(
            statusCode: 500,
            headers: ["Content-Type": "text/plain"],
            chunks: [Data("W3URLProtocol: no stub configured".utf8)]
        )
    }

    private let stateLock = NSLock()
    private var stopped = false

    private func isStopped() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopped
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let stub = Self.record(request)
        let work: () -> Void = { [weak self] in
            guard let self, !self.isStopped() else { return }
            if stub.hang { return }
            if let error = stub.error {
                self.client?.urlProtocol(self, didFailWithError: error)
                return
            }
            guard let url = self.request.url else {
                self.client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: stub.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: stub.headers
            ) else {
                self.client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for (index, chunk) in stub.chunks.enumerated() {
                if self.isStopped() { return }
                if index > 0 && stub.chunkDelay > 0 {
                    Thread.sleep(forTimeInterval: stub.chunkDelay)
                }
                if self.isStopped() { return }
                self.client?.urlProtocol(self, didLoad: chunk)
            }
            if !self.isStopped() {
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }
        if stub.responseDelay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + stub.responseDelay, execute: work)
        } else {
            work()
        }
    }

    override func stopLoading() {
        stateLock.lock()
        stopped = true
        stateLock.unlock()
        Self.staticLock.lock()
        Self.stopCountValue += 1
        Self.staticLock.unlock()
    }
}

extension URLRequest {
    /// URLSession 转交给 URLProtocol 时请求体通常在 `httpBodyStream` 里，这里统一读出。
    func w3BodyData() -> Data? {
        if let httpBody {
            return httpBody
        }
        guard let stream = httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

func w3MakeTestSession(timeout: TimeInterval = 5) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [W3URLProtocol.self]
    config.timeoutIntervalForRequest = timeout
    config.timeoutIntervalForResource = 10
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: config)
}

struct W3StreamOutcome: Sendable {
    var chunks: [String]
    var llmError: LlmError?
    var rawError: String?
    var wasCancellation: Bool

    var joined: String { chunks.joined() }
}

func w3Collect(_ stream: AsyncThrowingStream<String, Error>) async -> W3StreamOutcome {
    var chunks: [String] = []
    do {
        for try await chunk in stream {
            chunks.append(chunk)
        }
        return W3StreamOutcome(chunks: chunks, llmError: nil, rawError: nil, wasCancellation: false)
    } catch let error as LlmError {
        return W3StreamOutcome(
            chunks: chunks,
            llmError: error,
            rawError: nil,
            wasCancellation: error == .cancelled
        )
    } catch is CancellationError {
        return W3StreamOutcome(chunks: chunks, llmError: nil, rawError: "CancellationError", wasCancellation: true)
    } catch {
        let nsError = error as NSError
        let isCancelled = (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled)
            || (error as? URLError)?.code == .cancelled
        return W3StreamOutcome(
            chunks: chunks,
            llmError: nil,
            rawError: String(describing: error),
            wasCancellation: isCancelled
        )
    }
}

/// 在指定秒数内等待操作完成；超时返回 nil（用 TaskGroup 避免测试永远挂起）。
func w3WithTimeout<T: Sendable>(_ seconds: Double, operation: @escaping @Sendable () async -> T) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask { await operation() }
        group.addTask {
            try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

func w3WaitUntil(timeout: TimeInterval = 1.0, _ condition: @escaping () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}
