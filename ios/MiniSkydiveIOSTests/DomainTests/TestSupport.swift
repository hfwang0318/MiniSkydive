import Foundation
import UIKit
@testable import MiniSkydiveIOS

enum TestImage {
    /// 用 UIKit 生成一张纯色 JPEG，供 Domain 测试做真实的 JPEG 编解码。
    @MainActor
    static func jpeg(width: Int = 64, height: Int = 64, color: UIColor = .systemBlue) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        let image = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return image.jpegData(compressionQuality: 0.85) ?? Data()
    }
}

func testSettings(maxSteps: Int = 10) -> LlmSettings {
    LlmSettings(baseURL: "https://llm.test/v1", apiKey: "test-key", model: "test-model", maxSteps: maxSteps)
}

final class MockScreenshotSource: ScreenshotSource, @unchecked Sendable {
    private let lock = NSLock()
    private let result: Result<ScreenSnapshot, Error>
    private var _captureCount = 0

    init(snapshot: ScreenSnapshot) {
        self.result = .success(snapshot)
    }

    init(error: Error) {
        self.result = .failure(error)
    }

    func captureScreenshot() async throws -> ScreenSnapshot {
        lock.lock()
        _captureCount += 1
        lock.unlock()
        return try result.get()
    }

    var captureCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _captureCount
    }
}

final class MockExecutor: AutomationExecutor, @unchecked Sendable {
    private let lock = NSLock()
    private var _executed: [ActionCommand] = []
    private let handler: (@Sendable (ActionCommand) -> ActionOutcome)?

    init(outcomeHandler: (@Sendable (ActionCommand) -> ActionOutcome)? = nil) {
        self.handler = outcomeHandler
    }

    func execute(_ command: ActionCommand, snapshot: ScreenSnapshot?) async throws -> ActionOutcome {
        lock.lock()
        _executed.append(command)
        lock.unlock()
        if let handler {
            return handler(command)
        }
        return ActionOutcome(status: .executed, detail: "已执行 \(command.verb.rawValue)")
    }

    var executed: [ActionCommand] {
        lock.lock()
        defer { lock.unlock() }
        return _executed
    }

    var executedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _executed.count
    }
}

final class MockLlm: LlmService, @unchecked Sendable {
    struct SampleError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private let lock = NSLock()
    private let fastResponses: [String]
    private let reflectResponses: [Result<ReflectionDecision, Error>]
    private let fastError: Error?
    private let reflectError: Error?
    private let blockingFast: Bool

    private var _fastCallCount = 0
    private var _reflectCallCount = 0
    private var _fastMessages: [[ChatMessage]] = []
    private var _reflectMessages: [[ChatMessage]] = []
    private var _cancelCount = 0
    private var activeContinuations: [UUID: AsyncThrowingStream<String, Error>.Continuation] = [:]

    init(fastResponses: [String] = [],
         reflectResponses: [ReflectionDecision] = [],
         fastError: Error? = nil,
         reflectError: Error? = nil,
         blockingFast: Bool = false) {
        self.fastResponses = fastResponses
        self.reflectResponses = reflectResponses.map { .success($0) }
        self.fastError = fastError
        self.reflectError = reflectError
        self.blockingFast = blockingFast
    }

    func streamFastAction(settings: LlmSettings, messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        lock.lock()
        let idx = _fastCallCount
        _fastCallCount += 1
        _fastMessages.append(messages)
        let err = fastError
        let blocking = blockingFast
        let response = idx < fastResponses.count ? fastResponses[idx] : (fastResponses.last ?? "")
        lock.unlock()

        if let err {
            return AsyncThrowingStream { cont in
                cont.finish(throwing: err)
            }
        }
        if blocking {
            let id = UUID()
            return AsyncThrowingStream { [weak self] cont in
                if let self {
                    self.lock.lock()
                    self.activeContinuations[id] = cont
                    self.lock.unlock()
                    cont.onTermination = { [weak self] _ in
                        guard let self else { return }
                        self.lock.lock()
                        self.activeContinuations.removeValue(forKey: id)
                        self.lock.unlock()
                    }
                }
            }
        }
        return AsyncThrowingStream { cont in
            cont.yield(response)
            cont.finish()
        }
    }

    func reflect(settings: LlmSettings, messages: [ChatMessage]) async throws -> ReflectionDecision {
        lock.lock()
        let idx = _reflectCallCount
        _reflectCallCount += 1
        _reflectMessages.append(messages)
        let err = reflectError
        let result: Result<ReflectionDecision, Error> = idx < reflectResponses.count
            ? reflectResponses[idx]
            : .success(ReflectionDecision())
        lock.unlock()
        if let err { throw err }
        return try result.get()
    }

    func cancelActiveCall() {
        lock.lock()
        _cancelCount += 1
        let conts = Array(activeContinuations.values)
        activeContinuations.removeAll()
        lock.unlock()
        for cont in conts {
            cont.finish(throwing: CancellationError())
        }
    }

    var fastCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _fastCallCount
    }

    var reflectCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _reflectCallCount
    }

    var fastMessages: [[ChatMessage]] {
        lock.lock()
        defer { lock.unlock() }
        return _fastMessages
    }

    var reflectMessages: [[ChatMessage]] {
        lock.lock()
        defer { lock.unlock() }
        return _reflectMessages
    }

    var cancelCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _cancelCount
    }
}

@MainActor
func collectEvents(_ stream: AsyncStream<BrainEvent>) async -> [BrainEvent] {
    var events: [BrainEvent] = []
    for await event in stream {
        events.append(event)
    }
    return events
}

extension Array where Element == BrainEvent {
    var phases: [BrainPhase] {
        compactMap { event in
            if case .phase(let phase) = event { return phase }
            return nil
        }
    }

    var captions: [String] {
        compactMap { event in
            if case .caption(let text) = event { return text }
            return nil
        }
    }

    var steps: [StepLogEntry] {
        compactMap { event in
            if case .step(let entry) = event { return entry }
            return nil
        }
    }

    var screenshots: [ScreenSnapshot] {
        compactMap { event in
            if case .screenshot(let snap) = event { return snap }
            return nil
        }
    }
}
