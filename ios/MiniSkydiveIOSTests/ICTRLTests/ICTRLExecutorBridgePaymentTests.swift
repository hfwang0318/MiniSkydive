import XCTest
@testable import MiniSkydiveIOS

/// 执行层支付/下单二次确认闸门：page_source 检查、拦截、显式确认放行、缓存与降级。
final class ICTRLExecutorBridgePaymentTests: XCTestCase {

    private var mock: MockICTRLClient!
    private var bridge: ICTRLExecutorBridge!

    override func setUp() {
        super.setUp()
        mock = MockICTRLClient()
        bridge = ICTRLExecutorBridge(client: mock, baseURLProvider: { "http://127.0.0.1:8200" }, defaultScale: 2)
    }

    override func tearDown() {
        mock = nil
        bridge = nil
        super.tearDown()
    }

    private func snapshot(byte: UInt8 = 0x01) -> ScreenSnapshot {
        ScreenSnapshot(jpegData: Data([0xff, 0xd8, byte, 0xff, 0xd9]),
                       pixelWidth: 780, pixelHeight: 1688, scale: 2, sequence: 1,
                       capturedAt: Date(timeIntervalSince1970: 1_767_225_600))
    }

    private func click(_ pixelX: Double, _ pixelY: Double, confirmed: Bool = false, riskContext: Bool = false) -> ActionCommand {
        var cmd = ActionCommand(verb: .click, raw: "click \(pixelX) \(pixelY)")
        cmd.x = pixelX
        cmd.y = pixelY
        cmd.paymentConfirmed = confirmed
        cmd.paymentRiskContext = riskContext
        return cmd
    }

    private let checkoutSource: [String: Any] = [
        "source": """
        Application, label: '美团', {{0, 0}, {390, 844}}
          Button, label: '加入购物车', {{20, 800}, {120, 44}}
          Button, label: '极速支付', {{300, 800}, {70, 44}}
          Button, label: '支付设置', {{300, 600}, {70, 44}}
        """,
        "coordinate_space": "points"
    ]

    /// pixel (676, 1605) → point (338, 802.5) 落在「极速支付」；
    /// pixel (160, 1644) → point (80, 822) 落在「加入购物车」；
    /// pixel (670, 1244) → point (335, 622) 落在「支付设置」。
    private func installCheckoutHandler(tapLog: @escaping (String, [String: Any]) -> [String: Any] = { _, _ in ["message": "Tapped"] }) {
        mock.handler = { method, params in
            if method == "page_source" { return self.checkoutSource }
            return tapLog(method, params)
        }
    }

    func testSensitiveTapIsBlockedWithoutConfirmationAndNoTapRPC() async {
        installCheckoutHandler()
        let error = await ICTRLTestSupport.captureError {
            try await self.bridge.execute(self.click(676, 1605), snapshot: self.snapshot())
        }
        guard let error, case .rpcError(let code, let message) = error else {
            return XCTFail("应抛 payment_confirmation_required，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "payment_confirmation_required")
        XCTAssertTrue(message.contains("极速支付"), "实际：\(message)")
        XCTAssertTrue(message.contains("已拦截"))
        XCTAssertEqual(mock.methods, ["page_source"], "被拦截时绝不能发送 tap RPC")
    }

    func testSensitiveTapAllowedWhenPaymentConfirmedWithoutPageSource() async throws {
        installCheckoutHandler()
        let outcome = try await bridge.execute(click(676, 1605, confirmed: true), snapshot: snapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertEqual(mock.methods, ["tap"], "用户已确认时直接放行，不额外查 page_source")
        XCTAssertEqual(mock.calls.last?.params["x"] as? Double, 338.0)
    }

    func testNonSensitiveTapRunsAfterInspection() async throws {
        installCheckoutHandler(tapLog: { method, _ in
            XCTAssertEqual(method, "tap")
            return ["message": "Tapped"]
        })
        let outcome = try await bridge.execute(click(160, 1644), snapshot: snapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertEqual(mock.methods, ["page_source", "tap"], "加入购物车不是敏感按钮，正常点击")
    }

    func testExcludedSettingsLabelIsNotBlocked() async throws {
        installCheckoutHandler()
        let outcome = try await bridge.execute(click(670, 1244), snapshot: snapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertEqual(mock.methods, ["page_source", "tap"], "支付设置不是提交类按钮，不应误拦")
    }

    func testThinTreeWithOCRFallbackDetectsSensitiveControl() async {
        mock.handler = { method, _ in
            if method == "page_source" {
                return [
                    "source": "",
                    "ocr_items": [
                        ["label": "极速支付", "x": 300.0, "y": 800.0, "width": 70.0, "height": 44.0,
                         "center_x": 335.0, "center_y": 822.0, "source": "ocr"]
                    ]
                ]
            }
            XCTFail("被拦截时不应调用 \(method)")
            return [:]
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.bridge.execute(self.click(676, 1605), snapshot: self.snapshot())
        }
        guard let error, case .rpcError(let code, _) = error else {
            return XCTFail("OCR 回退节点也应触发拦截，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "payment_confirmation_required")
    }

    func testPageSourceFailureBlocksOnlyWithRiskContext() async throws {
        // 有支付风险线索 → 无法确认时保守拦截
        mock.handler = { method, _ in
            if method == "page_source" { throw AutomationError.serverTimeout("page_source timeout") }
            XCTFail("风险上下文下 page_source 失败应直接拦截，不应调用 \(method)")
            return [:]
        }
        let riskError = await ICTRLTestSupport.captureError {
            try await self.bridge.execute(self.click(676, 1605, riskContext: true), snapshot: self.snapshot(byte: 0x02))
        }
        guard let riskError, case .rpcError(let code, let message) = riskError else {
            return XCTFail("应抛 payment_check_unavailable，实际：\(String(describing: riskError))")
        }
        XCTAssertEqual(code, "payment_check_unavailable")
        XCTAssertTrue(message.contains("无法确认点击目标是否为支付/下单按钮"), "实际：\(message)")
        XCTAssertEqual(mock.methods, ["page_source"])

        // 无风险线索的普通画面 → page_source 失败不阻塞点击
        mock = MockICTRLClient()
        bridge = ICTRLExecutorBridge(client: mock, baseURLProvider: { "http://127.0.0.1:8200" }, defaultScale: 2)
        mock.handler = { method, _ in
            if method == "page_source" { throw AutomationError.serverTimeout("page_source timeout") }
            if method == "tap" { return ["message": "Tapped"] }
            return [:]
        }
        let ok = try await bridge.execute(click(160, 1644), snapshot: snapshot(byte: 0x03))
        XCTAssertEqual(ok.status, .executed, "普通画面 page_source 失败不应阻塞点击")
        XCTAssertEqual(mock.methods, ["page_source", "tap"])
    }

    func testEmptyPageSourcePayloadBlocksOnlyWithRiskContext() async {
        mock.handler = { method, _ in
            if method == "page_source" { return ["source": ""] }
            XCTFail("风险上下文下空节点应拦截，不应调用 \(method)")
            return [:]
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.bridge.execute(self.click(676, 1605, riskContext: true), snapshot: self.snapshot())
        }
        guard let error, case .rpcError(let code, _) = error else {
            return XCTFail("应抛 payment_check_unavailable，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "payment_check_unavailable")
        XCTAssertEqual(mock.methods, ["page_source"])
    }

    func testSameScreenSnapshotQueriesPageSourceOnlyOnce() async throws {
        var pageSourceCalls = 0
        var tapCalls = 0
        mock.handler = { method, _ in
            if method == "page_source" {
                pageSourceCalls += 1
                return self.checkoutSource
            }
            if method == "tap" {
                tapCalls += 1
                return ["message": "Tapped"]
            }
            return [:]
        }
        let snap = snapshot(byte: 0x01)
        _ = try await bridge.execute(click(160, 1644), snapshot: snap)
        _ = try await bridge.execute(click(200, 1644), snapshot: snap)
        XCTAssertEqual(pageSourceCalls, 1, "同一画面多次点击只查一次 page_source")
        XCTAssertEqual(tapCalls, 2)
        XCTAssertEqual(mock.methods, ["page_source", "tap", "tap"])

        _ = try await bridge.execute(click(160, 1644), snapshot: snapshot(byte: 0x02))
        XCTAssertEqual(pageSourceCalls, 2, "画面变化（新截图内容）后应重新查询")
        XCTAssertEqual(tapCalls, 3)
    }

    func testPrefetchAndInspectShareCache() async throws {
        var pageSourceCalls = 0
        var tapCalls = 0
        installCheckoutHandler { method, _ in
            if method == "tap" { tapCalls += 1 }
            return ["message": "Tapped"]
        }
        let counting = MockICTRLClient()
        mock = counting
        bridge = ICTRLExecutorBridge(client: mock, baseURLProvider: { "http://127.0.0.1:8200" }, defaultScale: 2)
        mock.handler = { method, _ in
            if method == "page_source" {
                pageSourceCalls += 1
                return self.checkoutSource
            }
            if method == "tap" {
                tapCalls += 1
                return ["message": "Tapped"]
            }
            return [:]
        }
        let snap = snapshot(byte: 0x05)
        await bridge.prefetchPaymentRisk(for: snap)
        let inspection = await bridge.inspectPaymentRisk(atPixelX: 676, pixelY: 1605, snapshot: snap)
        XCTAssertEqual(inspection.underPoint?.label, "极速支付")
        XCTAssertEqual(inspection.visibleSensitiveLabels, ["极速支付"])
        _ = try await bridge.execute(click(160, 1644), snapshot: snap)
        XCTAssertEqual(pageSourceCalls, 1, "预取 + 检查 + 点击共用同一份缓存")
        XCTAssertEqual(tapCalls, 1)
    }
}
