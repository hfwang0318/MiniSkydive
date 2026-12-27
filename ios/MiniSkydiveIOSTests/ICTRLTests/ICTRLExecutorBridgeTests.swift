import XCTest
@testable import MiniSkydiveIOS

/// Mock ICTRLClientProtocol for executor-bridge tests (no URLSession involved).
final class MockICTRLClient: ICTRLClientProtocol, @unchecked Sendable {
    struct Call {
        let baseURL: String
        let method: String
        let params: [String: Any]
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    private var _handler: ((String, [String: Any]) throws -> [String: Any])?

    var handler: ((String, [String: Any]) throws -> [String: Any])? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _handler
        }
        set {
            lock.lock()
            _handler = newValue
            lock.unlock()
        }
    }

    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return _calls
    }

    var methods: [String] { calls.map(\.method) }

    func call(baseURL: String, method: String, params: [String: Any]) async throws -> [String: Any] {
        lock.lock()
        _calls.append(Call(baseURL: baseURL, method: method, params: params))
        let handler = _handler
        lock.unlock()
        guard let handler else { return [:] }
        return try handler(method, params)
    }

    func whoAmI(baseURL: String) async throws -> ICTRLDeviceInfo { ICTRLDeviceInfo() }
    @discardableResult func pair(baseURL: String, clientName: String) async throws -> ICTRLDeviceInfo { ICTRLDeviceInfo() }
    func pairingStatus(baseURL: String) async -> ICTRLPairingStatus { ICTRLPairingStatus() }
    func connectionStatus(baseURL: String) async -> ICTRLConnectionStatus { .notPaired(ICTRLDeviceInfo()) }
    func clearPairing(baseURL: String) async {}
}

final class ICTRLExecutorBridgeTests: XCTestCase {

    private var mock: MockICTRLClient!
    private var bridge: ICTRLExecutorBridge!
    private let baseURL = "http://127.0.0.1:8200"

    override func setUp() {
        super.setUp()
        mock = MockICTRLClient()
        bridge = ICTRLExecutorBridge(client: mock,
                                     baseURLProvider: { "http://127.0.0.1:8200" },
                                     defaultScale: 2)
    }

    override func tearDown() {
        mock = nil
        bridge = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeSnapshot(scale: Double = 2, pixelWidth: Int = 780, pixelHeight: Int = 1688) -> ScreenSnapshot {
        ScreenSnapshot(jpegData: Data([0xff, 0xd8, 0xff, 0xd9]),
                       pixelWidth: pixelWidth,
                       pixelHeight: pixelHeight,
                       scale: scale,
                       sequence: 1,
                       capturedAt: Date(timeIntervalSince1970: 1_767_225_600))
    }

    private func makeCommand(_ verb: ActionCommand.Verb,
                             raw: String? = nil,
                             _ configure: (inout ActionCommand) -> Void = { _ in }) -> ActionCommand {
        var command = ActionCommand(verb: verb, raw: raw ?? verb.rawValue)
        configure(&command)
        return command
    }

    private func number(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        return nil
    }

    private func lastCall(file: StaticString = #filePath, line: UInt = #line) throws -> MockICTRLClient.Call {
        try XCTUnwrap(mock.calls.last, "应有 RPC 调用", file: file, line: line)
    }

    // MARK: - captureScreenshot

    func testCaptureScreenshotParsesResponse() async throws {
        let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0xff, 0xd9])
        mock.handler = { method, params in
            XCTAssertEqual(method, "screenshot")
            XCTAssertEqual(self.number(params["scale"]), 2.0, "默认请求 scale=2")
            XCTAssertEqual(params["format"] as? String, "jpeg")
            return [
                "format": "jpeg",
                "encoding": "base64",
                "data": jpeg.base64EncodedString(),
                "bytes": Double(jpeg.count),
                "pixel_width": 780.0,
                "pixel_height": 1688.0,
                "point_width": 390.0,
                "point_height": 844.0,
                "scale": 2.0,
            ]
        }

        let snapshot = try await bridge.captureScreenshot()
        XCTAssertEqual(snapshot.jpegData, jpeg)
        XCTAssertEqual(snapshot.pixelWidth, 780)
        XCTAssertEqual(snapshot.pixelHeight, 1688)
        XCTAssertEqual(snapshot.scale, 2.0)
        XCTAssertEqual(snapshot.pointWidth, 390.0)
        XCTAssertEqual(snapshot.pointHeight, 844.0)
        XCTAssertEqual(snapshot.sequence, 1)
        XCTAssertEqual(mock.calls.count, 1)
        XCTAssertEqual(mock.calls[0].baseURL, baseURL)

        let second = try await bridge.captureScreenshot()
        XCTAssertEqual(second.sequence, 2, "截图 sequence 应自增")
    }

    func testCaptureScreenshotUsesResponseScale() async throws {
        let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
        mock.handler = { _, params in
            XCTAssertEqual(self.number(params["scale"]), 3.0, "请求应使用 defaultScale")
            return [
                "data": jpeg.base64EncodedString(),
                "pixel_width": 1170.0,
                "pixel_height": 2532.0,
                "scale": 3.0,
            ]
        }
        let customBridge = ICTRLExecutorBridge(client: mock, baseURLProvider: { self.baseURL }, defaultScale: 3)
        let snapshot = try await customBridge.captureScreenshot()
        XCTAssertEqual(snapshot.scale, 3.0, "应使用响应里的 scale")
        XCTAssertEqual(snapshot.pixelWidth, 1170)
        XCTAssertEqual(snapshot.pixelHeight, 2532)
        XCTAssertEqual(snapshot.pointWidth, 390.0)
    }

    func testCaptureScreenshotMissingDataThrowsDecoding() async {
        mock.handler = { _, _ in ["pixel_width": 780.0, "pixel_height": 1688.0, "scale": 2.0] }
        let error = await ICTRLTestSupport.captureError { try await self.bridge.captureScreenshot() }
        guard let error, case .decoding = error else {
            return XCTFail("缺少 data 应抛 decoding，实际：\(String(describing: error))")
        }
    }

    func testCaptureScreenshotInvalidBase64ThrowsDecoding() async {
        mock.handler = { _, _ in [
            "data": "!!!not-base64!!!",
            "pixel_width": 780.0,
            "pixel_height": 1688.0,
            "scale": 2.0,
        ] }
        let error = await ICTRLTestSupport.captureError { try await self.bridge.captureScreenshot() }
        guard let error, case .decoding = error else {
            return XCTFail("base64 损坏应抛 decoding，实际：\(String(describing: error))")
        }
    }

    func testCaptureScreenshotMissingPixelSizeThrowsDecoding() async {
        let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
        mock.handler = { _, _ in ["data": jpeg.base64EncodedString(), "scale": 2.0] }
        let error = await ICTRLTestSupport.captureError { try await self.bridge.captureScreenshot() }
        guard let error, case .decoding = error else {
            return XCTFail("缺少像素尺寸应抛 decoding，实际：\(String(describing: error))")
        }
    }

    // MARK: - Coordinate mapping: click family

    func testClickMapsToTapInPoints() async throws {
        let snapshot = makeSnapshot(scale: 2)
        let outcome = try await bridge.execute(makeCommand(.click) { $0.x = 402; $0.y = 430 }, snapshot: snapshot)
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertTrue(outcome.detail.hasPrefix("tap (201.0, 215.0)"), "detail 应为 tap (201.0, 215.0)，实际：\(outcome.detail)")

        let call = try lastCall()
        XCTAssertEqual(call.method, "tap")
        XCTAssertEqual(number(call.params["x"]), 201.0)
        XCTAssertEqual(number(call.params["y"]), 215.0)
        XCTAssertEqual(call.baseURL, baseURL)
    }

    func testClickRightButtonMapsToLongPress() async throws {
        let outcome = try await bridge.execute(
            makeCommand(.click) { $0.x = 402; $0.y = 430; $0.button = "right" },
            snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertTrue(outcome.detail.hasPrefix("long_press (201.0, 215.0)"))
        let call = try lastCall()
        XCTAssertEqual(call.method, "long_press")
        XCTAssertEqual(number(call.params["x"]), 201.0)
        XCTAssertEqual(number(call.params["y"]), 215.0)
    }

    func testDoubleClickMapsToDoubleTap() async throws {
        let outcome = try await bridge.execute(
            makeCommand(.double_click) { $0.x = 402; $0.y = 430 },
            snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertTrue(outcome.detail.hasPrefix("double_tap (201.0, 215.0)"))
        let call = try lastCall()
        XCTAssertEqual(call.method, "double_tap")
        XCTAssertEqual(number(call.params["x"]), 201.0)
        XCTAssertEqual(number(call.params["y"]), 215.0)
    }

    func testRightClickMapsToLongPress() async throws {
        let outcome = try await bridge.execute(
            makeCommand(.right_click) { $0.x = 600; $0.y = 800 },
            snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertTrue(outcome.detail.hasPrefix("long_press (300.0, 400.0)"))
        let call = try lastCall()
        XCTAssertEqual(call.method, "long_press")
        XCTAssertEqual(number(call.params["x"]), 300.0)
        XCTAssertEqual(number(call.params["y"]), 400.0)
    }

    // MARK: - Drag

    func testDragConvertsEndpointsToPoints() async throws {
        let outcome = try await bridge.execute(
            makeCommand(.drag) { $0.x = 100; $0.y = 200; $0.x2 = 300; $0.y2 = 400 },
            snapshot: makeSnapshot(scale: 2))
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertTrue(outcome.detail.contains("(50.0, 100.0)"), "detail：\(outcome.detail)")
        XCTAssertTrue(outcome.detail.contains("(150.0, 200.0)"), "detail：\(outcome.detail)")
        let call = try lastCall()
        XCTAssertEqual(call.method, "drag")
        XCTAssertEqual(number(call.params["from_x"]), 50.0)
        XCTAssertEqual(number(call.params["from_y"]), 100.0)
        XCTAssertEqual(number(call.params["to_x"]), 150.0)
        XCTAssertEqual(number(call.params["to_y"]), 200.0)
        XCTAssertNil(call.params["points"])
    }

    func testDragPointsFallback() async throws {
        let outcome = try await bridge.execute(
            makeCommand(.drag) { $0.points = [ActionPoint(x: 100, y: 200), ActionPoint(x: 300, y: 400)] },
            snapshot: makeSnapshot(scale: 2))
        XCTAssertEqual(outcome.status, .executed)
        let call = try lastCall()
        XCTAssertEqual(call.method, "drag")
        let points = try XCTUnwrap(call.params["points"] as? [[String: Any]])
        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(number(points[0]["x"]), 50.0)
        XCTAssertEqual(number(points[0]["y"]), 100.0)
        XCTAssertEqual(number(points[1]["x"]), 150.0)
        XCTAssertEqual(number(points[1]["y"]), 200.0)
    }

    // MARK: - Scroll

    func testScrollDirectionsAndDistance() async throws {
        let snapshot = makeSnapshot(scale: 2) // 390 x 844 pt
        // dy < 0 -> finger up (reveals content below)
        try await assertScroll(dx: 0, dy: -400, snapshot: snapshot, expectedDirection: "up", expectedDistance: 200.0)
        // dy > 0 -> finger down
        try await assertScroll(dx: 0, dy: 400, snapshot: snapshot, expectedDirection: "down", expectedDistance: 200.0)
        // dx < 0 -> finger left
        try await assertScroll(dx: -300, dy: 0, snapshot: snapshot, expectedDirection: "left", expectedDistance: 150.0)
        // dx > 0 -> finger right
        try await assertScroll(dx: 300, dy: 0, snapshot: snapshot, expectedDirection: "right", expectedDistance: 150.0)
        // Dominant axis wins.
        try await assertScroll(dx: 100, dy: -600, snapshot: snapshot, expectedDirection: "up", expectedDistance: 300.0)
        try await assertScroll(dx: -500, dy: 100, snapshot: snapshot, expectedDirection: "left", expectedDistance: 250.0)
    }

    func testScrollDistanceClamping() async throws {
        let snapshot = makeSnapshot(scale: 2) // pointHeight 844 -> upper 675.2
        // Lower clamp: 20px / 2 = 10pt -> 30pt
        try await assertScroll(dx: 0, dy: -20, snapshot: snapshot, expectedDirection: "up", expectedDistance: 30.0)
        // Upper clamp: 3000px / 2 = 1500pt -> 844 * 0.8 = 675.2pt
        try await assertScroll(dx: 0, dy: -3000, snapshot: snapshot, expectedDirection: "up", expectedDistance: 675.2)
        // Without snapshot: upper bound is 600.
        mock.handler = nil
        let outcome = try await bridge.execute(makeCommand(.scroll) { $0.x = 0; $0.y = 0; $0.dx = 0; $0.dy = -4000 }, snapshot: nil)
        XCTAssertEqual(outcome.status, .executed)
        let call = try lastCall()
        XCTAssertEqual(call.method, "swipe")
        XCTAssertEqual(call.params["direction"] as? String, "up")
        XCTAssertEqual(number(call.params["distance"]), 600.0, "无 snapshot 时距离上限为 600pt")
        XCTAssertNil(call.params["x"], "起点为 (0,0) 时应省略 x 让服务端用屏幕中心")
        XCTAssertNil(call.params["y"], "起点为 (0,0) 时应省略 y 让服务端用屏幕中心")
    }

    func testScrollStartPointConvertedAndDefaultScale() async throws {
        let outcome = try await bridge.execute(
            makeCommand(.scroll) { $0.x = 200; $0.y = 400; $0.dx = 0; $0.dy = -400 },
            snapshot: nil) // defaultScale = 2
        XCTAssertEqual(outcome.status, .executed)
        let call = try lastCall()
        XCTAssertEqual(call.method, "swipe")
        XCTAssertEqual(call.params["direction"] as? String, "up")
        XCTAssertEqual(number(call.params["distance"]), 200.0, "无 snapshot 时使用 defaultScale 换算")
        XCTAssertEqual(number(call.params["x"]), 100.0)
        XCTAssertEqual(number(call.params["y"]), 200.0)
    }

    func testScrollZeroDeltaIgnoredWithoutRPC() async throws {
        let outcome = try await bridge.execute(
            makeCommand(.scroll) { $0.x = 200; $0.y = 400; $0.dx = 0; $0.dy = 0 },
            snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .ignored)
        XCTAssertTrue(mock.calls.isEmpty, "位移为 0 不应调用 RPC")
    }

    private func assertScroll(dx: Int, dy: Int,
                              snapshot: ScreenSnapshot?,
                              expectedDirection: String,
                              expectedDistance: Double,
                              file: StaticString = #filePath, line: UInt = #line) async throws {
        let outcome = try await bridge.execute(
            makeCommand(.scroll) { $0.x = 100; $0.y = 200; $0.dx = dx; $0.dy = dy },
            snapshot: snapshot)
        XCTAssertEqual(outcome.status, .executed, file: file, line: line)
        let call = try lastCall(file: file, line: line)
        XCTAssertEqual(call.method, "swipe", file: file, line: line)
        XCTAssertEqual(call.params["direction"] as? String, expectedDirection, file: file, line: line)
        XCTAssertEqual(number(call.params["distance"]) ?? -1, expectedDistance, accuracy: 0.01, file: file, line: line)
        if snapshot != nil {
            XCTAssertEqual(number(call.params["x"]), 50.0, file: file, line: line)
            XCTAssertEqual(number(call.params["y"]), 100.0, file: file, line: line)
        }
    }

    // MARK: - Type / press

    func testTypeMapsToTypeRPC() async throws {
        let outcome = try await bridge.execute(
            makeCommand(.type) { $0.text = "hello 世界" },
            snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertTrue(outcome.detail.contains("hello 世界"))
        let call = try lastCall()
        XCTAssertEqual(call.method, "type")
        XCTAssertEqual(call.params["text"] as? String, "hello 世界")
        XCTAssertNil(call.params["clear"])
        XCTAssertNil(call.params["submit"])
    }

    func testTypeEmptyTextIgnoredWithoutRPC() async throws {
        let outcome = try await bridge.execute(makeCommand(.type) { $0.text = "" }, snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .ignored)
        XCTAssertTrue(mock.calls.isEmpty)
    }

    func testPressEnterReturnSearchMapToTypeSubmit() async throws {
        for key in ["enter", "return", "search"] {
            mock.handler = nil
            let outcome = try await bridge.execute(makeCommand(.press) { $0.keys = [key] }, snapshot: makeSnapshot())
            XCTAssertEqual(outcome.status, .executed, "\(key) 应执行")
            let call = try XCTUnwrap(mock.calls.last)
            XCTAssertEqual(call.method, "type", "\(key) 应映射为 type{submit:true}")
            XCTAssertEqual(call.params["text"] as? String, "", "空 text 合法（ActionHandler 允许 submit + empty text）")
            XCTAssertEqual(call.params["submit"] as? Bool, true)
        }
    }

    func testPressHomeLockUnlock() async throws {
        mock.handler = nil
        var outcome = try await bridge.execute(makeCommand(.press) { $0.keys = ["home"] }, snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertEqual(try lastCall().method, "home")

        outcome = try await bridge.execute(makeCommand(.press) { $0.keys = ["lock"] }, snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertEqual(try lastCall().method, "lock")

        outcome = try await bridge.execute(makeCommand(.press) { $0.keys = ["unlock"] }, snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertEqual(try lastCall().method, "unlock")
    }

    func testPressUnsupportedKeysReturnUnsupportedWithoutRPC() async throws {
        for key in ["back", "recent", "escape", "volume_up"] {
            let outcome = try await bridge.execute(makeCommand(.press) { $0.keys = [key] }, snapshot: makeSnapshot())
            XCTAssertEqual(outcome.status, .unsupported, "\(key) 应返回 unsupported")
            XCTAssertTrue(outcome.detail.contains(key), "detail 应包含按键名：\(outcome.detail)")
            XCTAssertTrue(outcome.detail.contains("不支持"))
        }
        XCTAssertTrue(mock.calls.isEmpty, "不支持的按键不应调用 RPC")
    }

    // MARK: - open_app / open_url / wait

    func testOpenAppResolvesAndLaunches() async throws {
        mock.handler = { method, params in
            if method == "resolve_app" {
                XCTAssertEqual(params["text"] as? String, "微信")
                XCTAssertEqual(self.number(params["distance"]), 3.0)
                return [
                    "count": 2,
                    "apps": [
                        ["name": "其他应用", "bundle_id": "com.example.other", "source": "built-in"],
                        ["name": "微信", "bundle_id": "com.tencent.xin", "source": "opened_here", "installed_here": true],
                    ],
                ]
            }
            if method == "launch_app" {
                XCTAssertEqual(params["bundle_id"] as? String, "com.tencent.xin")
                return ["message": "Launched 微信"]
            }
            return [:]
        }
        let outcome = try await bridge.execute(makeCommand(.open_app) { $0.text = "微信" }, snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertTrue(outcome.detail.contains("微信"), "detail 应包含应用名：\(outcome.detail)")
        XCTAssertTrue(outcome.detail.contains("com.tencent.xin"), "detail 应包含 bundle id：\(outcome.detail)")
        XCTAssertEqual(mock.methods, ["resolve_app", "launch_app"])
    }

    func testOpenAppPrefersInstalledHereEntry() async throws {
        mock.handler = { method, _ in
            if method == "resolve_app" {
                return [
                    "apps": [
                        ["name": "Draft", "bundle_id": "com.example.draft"],
                        ["name": "Real", "bundle_id": "com.example.real", "installed_here": true],
                    ],
                ]
            }
            return [:]
        }
        _ = try await bridge.execute(makeCommand(.open_app) { $0.text = "Real" }, snapshot: makeSnapshot())
        let launch = try XCTUnwrap(mock.calls.last)
        XCTAssertEqual(launch.method, "launch_app")
        XCTAssertEqual(launch.params["bundle_id"] as? String, "com.example.real")
    }

    func testOpenAppFallsBackToFirstEntry() async throws {
        mock.handler = { method, _ in
            if method == "resolve_app" {
                return ["apps": [["name": "地图", "bundle_id": "com.apple.Maps"]]]
            }
            return [:]
        }
        let outcome = try await bridge.execute(makeCommand(.open_app) { $0.text = "地图" }, snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertTrue(outcome.detail.contains("com.apple.Maps"))
    }

    func testOpenAppNotFoundThrowsAppNotResolved() async throws {
        mock.handler = { method, _ in
            if method == "resolve_app" { return ["count": 0, "apps": []] }
            XCTFail("未解析到应用不应调用 \(method)")
            return [:]
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.bridge.execute(self.makeCommand(.open_app) { $0.text = "不存在的应用" }, snapshot: self.makeSnapshot())
        }
        guard let error, case .rpcError(let code, let message) = error else {
            return XCTFail("找不到应用应抛 rpcError(app_not_resolved)，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "app_not_resolved")
        XCTAssertTrue(message.contains("找不到应用"))
        XCTAssertEqual(mock.methods, ["resolve_app"])
    }

    func testOpenUrlMapsToOpenURLRPC() async throws {
        let outcome = try await bridge.execute(
            makeCommand(.open_url) { $0.text = "weixin://" },
            snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .executed)
        let call = try lastCall()
        XCTAssertEqual(call.method, "open_url")
        XCTAssertEqual(call.params["url"] as? String, "weixin://")
    }

    func testWaitMapsToWaitRPCWithClampedDuration() async throws {
        var outcome = try await bridge.execute(makeCommand(.wait) { $0.ms = 250 }, snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .executed)
        var call = try lastCall()
        XCTAssertEqual(call.method, "wait")
        XCTAssertEqual(number(call.params["duration"]), 0.25)

        outcome = try await bridge.execute(makeCommand(.wait) { $0.ms = 10 }, snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .executed)
        call = try lastCall()
        XCTAssertEqual(number(call.params["duration"]), 0.05, "等待下限 0.05 秒")

        outcome = try await bridge.execute(makeCommand(.wait) { $0.ms = 60_000 }, snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .executed)
        call = try lastCall()
        XCTAssertEqual(number(call.params["duration"]), 10.0, "等待上限 10 秒")
    }

    // MARK: - Unsupported / overlay

    func testUnsupportedVerbsReturnUnsupportedWithoutRPC() async throws {
        let verbs: [ActionCommand.Verb] = [.pen, .marker, .stroke, .circle, .ellipse, .caption, .label, .move, .escalate]
        for verb in verbs {
            let outcome = try await bridge.execute(makeCommand(verb) { $0.x = 100; $0.y = 100 }, snapshot: makeSnapshot())
            XCTAssertEqual(outcome.status, .unsupported, "\(verb.rawValue) 应返回 unsupported")
            XCTAssertTrue(outcome.detail.contains(verb.rawValue), "detail：\(outcome.detail)")
        }
        XCTAssertTrue(mock.calls.isEmpty, "不支持的指令不应调用 RPC")
    }

    func testClearIsIgnoredWithoutRPC() async throws {
        let outcome = try await bridge.execute(makeCommand(.clear) { $0.isOverlay = true }, snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .ignored)
        XCTAssertTrue(outcome.detail.contains("清屏"))
        XCTAssertTrue(mock.calls.isEmpty)
    }

    func testOverlayClickIsUnsupportedWithoutRPC() async throws {
        let outcome = try await bridge.execute(
            makeCommand(.click) { $0.x = 402; $0.y = 430; $0.isOverlay = true },
            snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .unsupported)
        XCTAssertTrue(mock.calls.isEmpty, "覆盖层指令不应调用 RPC")
    }

    // MARK: - Coordinate clamping & default scale

    func testCoordinatesAreClampedToSnapshotBounds() async throws {
        let snapshot = makeSnapshot(scale: 2) // 390 x 844 pt
        _ = try await bridge.execute(makeCommand(.click) { $0.x = 1000; $0.y = 2000 }, snapshot: snapshot)
        var call = try lastCall()
        XCTAssertEqual(number(call.params["x"]), 390.0, "x 应钳制到 pointWidth")
        XCTAssertEqual(number(call.params["y"]), 844.0, "y 应钳制到 pointHeight")

        _ = try await bridge.execute(makeCommand(.click) { $0.x = -100; $0.y = -50 }, snapshot: snapshot)
        call = try lastCall()
        XCTAssertEqual(number(call.params["x"]), 0.0)
        XCTAssertEqual(number(call.params["y"]), 0.0)
    }

    func testSnapshotNilUsesDefaultScale() async throws {
        let customBridge = ICTRLExecutorBridge(client: mock,
                                               baseURLProvider: { self.baseURL },
                                               defaultScale: 3)
        _ = try await customBridge.execute(makeCommand(.click) { $0.x = 600; $0.y = 900 }, snapshot: nil)
        let call = try lastCall()
        XCTAssertEqual(number(call.params["x"]), 200.0, "snapshot==nil 时应使用 defaultScale=3")
        XCTAssertEqual(number(call.params["y"]), 300.0)
    }

    func testSnapshotNilUsesLastScreenshotScaleAndBounds() async throws {
        // Last screenshot at scale 3: 1170x2532 px -> 390x844 pt.
        let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
        mock.handler = { _, _ in [
            "data": jpeg.base64EncodedString(),
            "pixel_width": 1170.0,
            "pixel_height": 2532.0,
            "scale": 3.0,
        ] }
        let customBridge = ICTRLExecutorBridge(client: mock, baseURLProvider: { self.baseURL }, defaultScale: 2)
        _ = try await customBridge.captureScreenshot()
        mock.handler = nil
        _ = try await customBridge.execute(makeCommand(.click) { $0.x = 600; $0.y = 900 }, snapshot: nil)
        let call = try lastCall()
        XCTAssertEqual(number(call.params["x"]), 200.0, "应沿用最近一次截图的 scale=3")
        XCTAssertEqual(number(call.params["y"]), 300.0)

        _ = try await customBridge.execute(makeCommand(.click) { $0.x = 5000; $0.y = 5000 }, snapshot: nil)
        let clamped = try lastCall()
        XCTAssertEqual(number(clamped.params["x"]), 390.0, "应钳制到最近一次截图的 pointWidth")
        XCTAssertEqual(number(clamped.params["y"]), 844.0)
    }

    // MARK: - Errors & details

    func testServerErrorsPropagateUnchanged() async {
        let snapshot = makeSnapshot()
        let cases: [AutomationError] = [
            .notPaired,
            .unauthorized("key expired"),
            .rpcError(code: "-32602", message: "Invalid params"),
            .serverTimeout("tap exceeded 6s"),
            .runnerUnreachable("refused"),
        ]
        for expected in cases {
            mock.handler = { _, _ in throw expected }
            let error = await ICTRLTestSupport.captureError {
                try await self.bridge.execute(self.makeCommand(.click) { $0.x = 402; $0.y = 430 }, snapshot: snapshot)
            }
            XCTAssertEqual(error, expected, "服务端错误应原样透传")
        }
    }

    func testCaptureScreenshotErrorPropagates() async {
        mock.handler = { _, _ in throw AutomationError.notPaired }
        let error = await ICTRLTestSupport.captureError { try await self.bridge.captureScreenshot() }
        XCTAssertEqual(error, .notPaired)
    }

    func testOpenAppErrorFromResolveAppPropagates() async {
        mock.handler = { _, _ in throw AutomationError.unauthorized("expired") }
        let error = await ICTRLTestSupport.captureError {
            try await self.bridge.execute(self.makeCommand(.open_app) { $0.text = "微信" }, snapshot: self.makeSnapshot())
        }
        XCTAssertEqual(error, .unauthorized("expired"))
    }

    func testDetailIncludesTruncatedServerMessage() async throws {
        let longMessage = String(repeating: "A", count: 200)
        mock.handler = { _, _ in ["message": longMessage] }
        let outcome = try await bridge.execute(makeCommand(.click) { $0.x = 402; $0.y = 430 }, snapshot: makeSnapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertTrue(outcome.detail.hasPrefix("tap (201.0, 215.0)"))
        XCTAssertTrue(outcome.detail.contains("…"), "过长 message 应截短")
        XCTAssertLessThanOrEqual(outcome.detail.count, 120)
    }

    func testBaseURLProviderIsUsedForEveryCall() async throws {
        let custom = ICTRLExecutorBridge(client: mock,
                                         baseURLProvider: { "http://127.0.0.1:9000" },
                                         defaultScale: 2)
        _ = try await custom.execute(makeCommand(.click) { $0.x = 402; $0.y = 430 }, snapshot: makeSnapshot())
        _ = try await custom.execute(makeCommand(.open_url) { $0.text = "https://example.com" }, snapshot: makeSnapshot())
        XCTAssertEqual(mock.calls.map(\.baseURL), ["http://127.0.0.1:9000", "http://127.0.0.1:9000", "http://127.0.0.1:9000"],
                       "点击前的支付安全检查 page_source、tap 与 open_url 都应使用同一个 baseURL")
        XCTAssertEqual(mock.methods, ["page_source", "tap", "open_url"])
    }
}
