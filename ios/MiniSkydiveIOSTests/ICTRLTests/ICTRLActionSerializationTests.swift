import XCTest
@testable import MiniSkydiveIOS

/// 可对指定 RPC 方法加闸门的假 iCTRL 客户端，并统计动作 RPC 并发数。
final class GatedICTRLClient: ICTRLClientProtocol, @unchecked Sendable {
    private static let actionMethods: Set<String> = [
        "tap", "double_tap", "long_press", "drag", "swipe", "type",
        "home", "lock", "unlock", "open_url", "wait", "launch_app", "resolve_app"
    ]

    private let lock = NSLock()
    private var _methods: [String] = []
    private var _gates: [String: AsyncGate] = [:]
    private var activeActionCalls = 0
    private var _maxConcurrentActionCalls = 0

    var gates: [String: AsyncGate] {
        get { lock.lock(); defer { lock.unlock() }; return _gates }
        set { lock.lock(); _gates = newValue; lock.unlock() }
    }

    var methods: [String] {
        lock.lock(); defer { lock.unlock() }; return _methods
    }

    var maxConcurrentActionCalls: Int {
        lock.lock(); defer { lock.unlock() }; return _maxConcurrentActionCalls
    }

    func call(baseURL: String, method: String, params: [String: Any]) async throws -> [String: Any] {
        let isAction = Self.actionMethods.contains(method)
        lock.lock()
        _methods.append(method)
        if isAction {
            activeActionCalls += 1
            _maxConcurrentActionCalls = max(_maxConcurrentActionCalls, activeActionCalls)
        }
        let gate = _gates[method]
        lock.unlock()

        if let gate {
            await gate.wait()
        }
        if isAction {
            lock.lock()
            activeActionCalls -= 1
            lock.unlock()
        }
        if method == "screenshot" {
            let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
            return [
                "data": jpeg.base64EncodedString(),
                "pixel_width": 780,
                "pixel_height": 1688,
                "scale": 2,
                "point_width": 390,
                "point_height": 844
            ]
        }
        if method == "page_source" {
            return ["source": "Window, label: '主屏', {{0, 0}, {390, 844}}"]
        }
        return [:]
    }

    func whoAmI(baseURL: String) async throws -> ICTRLDeviceInfo { ICTRLDeviceInfo() }
    @discardableResult func pair(baseURL: String, clientName: String) async throws -> ICTRLDeviceInfo { ICTRLDeviceInfo() }
    func pairingStatus(baseURL: String) async -> ICTRLPairingStatus { ICTRLPairingStatus() }
    func connectionStatus(baseURL: String) async -> ICTRLConnectionStatus { .notPaired(ICTRLDeviceInfo()) }
    func clearPairing(baseURL: String) async {}
}

/// C 项：ICTRLExecutorBridge 在途动作串行化、截图等待、超时 action_busy、取消后门锁保持、停服等待。
final class ICTRLActionSerializationTests: XCTestCase {

    private var client: GatedICTRLClient!
    private let baseURL = "http://127.0.0.1:8200"

    override func setUp() {
        super.setUp()
        client = GatedICTRLClient()
    }

    override func tearDown() {
        client = nil
        super.tearDown()
    }

    private func makeBridge(screenshotWaitMs: Int = 2_500,
                            actionWaitMs: Int = 4_000,
                            pollMs: Int = 5) -> ICTRLExecutorBridge {
        ICTRLExecutorBridge(
            client: client,
            baseURLProvider: { [baseURL] in baseURL },
            defaultScale: 2,
            serialization: ActionSerializationConfiguration(
                actionWaitForPreviousTimeoutMs: actionWaitMs,
                screenshotWaitForActionTimeoutMs: screenshotWaitMs,
                pollIntervalMs: pollMs
            )
        )
    }

    private func openURLCommand(_ url: String = "https://example.com") -> ActionCommand {
        var cmd = ActionCommand(verb: .open_url, raw: "open_url \"\(url)\"")
        cmd.text = url
        return cmd
    }

    private func homeCommand() -> ActionCommand {
        var cmd = ActionCommand(verb: .press, raw: "press home")
        cmd.keys = ["home"]
        return cmd
    }

    private func waitForMethod(_ method: String, timeout: TimeInterval = 2) async -> Bool {
        await waitUntil(timeout: timeout, interval: 5_000_000) { self.client.methods.contains(method) }
    }

    func testCaptureScreenshotWaitsForInFlightActionBeforeSendingRPC() async throws {
        let gate = AsyncGate()
        client.gates = ["open_url": gate]
        let bridge = makeBridge(screenshotWaitMs: 2_000, pollMs: 5)

        let actionTask = Task { try await bridge.execute(openURLCommand(), snapshot: nil) }
        let sent = await waitForMethod("open_url")
        XCTAssertTrue(sent)
        XCTAssertTrue(bridge.isActionInFlight)
        XCTAssertEqual(bridge.inFlightAction?.description, "open_url \"https://example.com\"")

        let shotTask = Task { try await bridge.captureScreenshot() }
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(client.methods, ["open_url"], "在途动作结束前不应发起新截图 RPC")
        XCTAssertFalse(client.methods.contains("screenshot"))

        gate.open()
        let outcome = try await actionTask.value
        XCTAssertEqual(outcome.status, .executed)
        let shot = try await shotTask.value
        XCTAssertEqual(shot.pixelWidth, 780)
        XCTAssertEqual(shot.sequence, 1)
        XCTAssertNotNil(shot.rpcCompletedAt)
        XCTAssertEqual(client.methods, ["open_url", "screenshot"])
        XCTAssertEqual(client.maxConcurrentActionCalls, 1)
        XCTAssertFalse(bridge.isActionInFlight)
    }

    func testSecondActionWaitsForInFlightActionAndTheyNeverOverlap() async throws {
        let gate = AsyncGate()
        client.gates = ["open_url": gate]
        let bridge = makeBridge(actionWaitMs: 2_000, pollMs: 5)

        let first = Task { try await bridge.execute(openURLCommand(), snapshot: nil) }
        let sent = await waitForMethod("open_url")
        XCTAssertTrue(sent)

        let second = Task { try await bridge.execute(homeCommand(), snapshot: nil) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(client.methods, ["open_url"], "第二个动作必须等待上一个动作结束，不得并行发出 RPC")
        XCTAssertEqual(client.maxConcurrentActionCalls, 1)
        XCTAssertTrue(bridge.isActionInFlight)

        gate.open()
        let o1 = try await first.value
        let o2 = try await second.value
        XCTAssertEqual(o1.status, .executed)
        XCTAssertEqual(o2.status, .executed)
        XCTAssertEqual(client.methods, ["open_url", "home"])
        XCTAssertEqual(client.maxConcurrentActionCalls, 1, "同一时刻只允许一个动作 RPC 在途")
        XCTAssertFalse(bridge.isActionInFlight)
        XCTAssertNil(bridge.inFlightAction)
    }

    func testActionWaitTimeoutFailsWithActionBusyClearMessage() async throws {
        let gate = AsyncGate()
        client.gates = ["open_url": gate]
        let bridge = makeBridge(actionWaitMs: 60, pollMs: 5)

        let first = Task { try await bridge.execute(openURLCommand(), snapshot: nil) }
        let sent = await waitForMethod("open_url")
        XCTAssertTrue(sent)

        do {
            _ = try await bridge.execute(homeCommand(), snapshot: nil)
            XCTFail("等待上一动作超时应抛 action_busy")
        } catch let error as AutomationError {
            guard case .rpcError(let code, let message) = error else {
                return XCTFail("应为 rpcError，实际：\(error)")
            }
            XCTAssertEqual(code, "action_busy")
            XCTAssertTrue(message.contains("等待上一动作结束"), "提示应明确等待上一动作结束，实际：\(message)")
            XCTAssertTrue(message.contains("press home"), "应说明未执行的指令，实际：\(message)")
            XCTAssertTrue(message.contains("open_url"), "应说明仍在执行的上一动作，实际：\(message)")
        }
        XCTAssertFalse(client.methods.contains("home"), "超时未取得门锁不应发送第二个动作 RPC")
        XCTAssertEqual(client.maxConcurrentActionCalls, 1)

        gate.open()
        _ = try await first.value
        XCTAssertFalse(bridge.isActionInFlight)
    }

    func testCaptureScreenshotTimeoutProceedsWhileActionStillInFlight() async throws {
        let gate = AsyncGate()
        client.gates = ["open_url": gate]
        let bridge = makeBridge(screenshotWaitMs: 50, pollMs: 5)

        let action = Task { try await bridge.execute(openURLCommand(), snapshot: nil) }
        let sent = await waitForMethod("open_url")
        XCTAssertTrue(sent)

        let shot = try await bridge.captureScreenshot()
        XCTAssertEqual(shot.sequence, 1)
        XCTAssertTrue(client.methods.contains("screenshot"), "等待超时后仍应发出截图（由服务端排队）")
        XCTAssertTrue(bridge.isActionInFlight, "原动作仍在途，门锁不应提前释放")
        XCTAssertEqual(client.maxConcurrentActionCalls, 1)

        gate.open()
        _ = try await action.value
        XCTAssertFalse(bridge.isActionInFlight)
    }

    func testCallerCancellationKeepsActionSlotUntilRPCEndsAndDiscardsLateOverlap() async throws {
        let gate = AsyncGate()
        client.gates = ["open_url": gate]
        let bridge = makeBridge(actionWaitMs: 2_000, pollMs: 5)

        let first = Task { try await bridge.execute(openURLCommand(), snapshot: nil) }
        let sent = await waitForMethod("open_url")
        XCTAssertTrue(sent)

        first.cancel()
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertTrue(bridge.isActionInFlight, "调用方取消后动作 RPC 仍应在途，门锁保持到真正结束")
        XCTAssertTrue(bridge.inFlightAction?.description.contains("open_url") ?? false)

        let second = Task { try await bridge.execute(homeCommand(), snapshot: nil) }
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(client.methods, ["open_url"], "旧任务取消后，新动作不得与在途动作并行")
        XCTAssertEqual(client.maxConcurrentActionCalls, 1)

        gate.open()
        _ = try? await first.value
        let o2 = try await second.value
        XCTAssertEqual(o2.status, .executed)
        XCTAssertEqual(client.methods, ["open_url", "home"])
        XCTAssertEqual(client.maxConcurrentActionCalls, 1)
        XCTAssertFalse(bridge.isActionInFlight)
    }

    func testWaitForInFlightActionTimesOutAndReturnsTrueAfterCompletion() async throws {
        let gate = AsyncGate()
        client.gates = ["open_url": gate]
        let bridge = makeBridge(actionWaitMs: 2_000, pollMs: 5)

        let action = Task { try await bridge.execute(openURLCommand(), snapshot: nil) }
        let sent = await waitForMethod("open_url")
        XCTAssertTrue(sent)

        let timedOut = await bridge.waitForInFlightAction(timeoutMs: 40)
        XCTAssertFalse(timedOut, "在途动作未结束时应按上限返回 false")
        XCTAssertTrue(bridge.isActionInFlight)

        let waiter = Task { await bridge.waitForInFlightAction(timeoutMs: 2_000) }
        try? await Task.sleep(nanoseconds: 30_000_000)
        gate.open()
        let idle = await waiter.value
        XCTAssertTrue(idle, "动作结束后等待应返回 true")
        _ = try await action.value
        XCTAssertFalse(bridge.isActionInFlight)
        XCTAssertNil(bridge.inFlightAction)
    }

    func testScreenshotRPCTimeAndDecodeAreSeparatedOnSnapshot() async throws {
        let bridge = makeBridge()
        let started = Date()
        let snapshot = try await bridge.captureScreenshot()
        let rpcCompleted = try XCTUnwrap(snapshot.rpcCompletedAt)
        XCTAssertGreaterThanOrEqual(rpcCompleted.timeIntervalSince(started), 0)
        XCTAssertGreaterThanOrEqual(snapshot.capturedAt.timeIntervalSince(rpcCompleted), 0)
        XCTAssertEqual(client.methods, ["screenshot"])
    }
}
