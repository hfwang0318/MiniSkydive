import XCTest
@testable import MiniSkydiveIOS

/// iCTRL 动作结果里的 settle / page_check / hint / touch_may_be_dropped / app_switched_to
/// 透传到 ActionOutcome 结构化字段并写入可读 detail。
final class ICTRLExecutorBridgeFeedbackTests: XCTestCase {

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

    private func makeCommand(_ verb: ActionCommand.Verb, _ configure: (inout ActionCommand) -> Void = { _ in }) -> ActionCommand {
        var cmd = ActionCommand(verb: verb, raw: verb.rawValue)
        configure(&cmd)
        return cmd
    }

    private let safePageSource: [String: Any] = [
        "source": "Application, label: '美团', {{0, 0}, {390, 844}}\n  Button, label: '加入购物车', {{20, 800}, {120, 44}}",
        "coordinate_space": "points"
    ]

    func testTapSettlePageCheckHintTouchAndAppSwitchAreParsed() async throws {
        let longHint = String(repeating: "H", count: 300)
        mock.handler = { method, _ in
            if method == "page_source" { return self.safePageSource }
            return [
                "message": "Tapped",
                "settle": [
                    "stable": true,
                    "screen_changed": false,
                    "waited_ms": 734.0,
                    "samples": 3.0,
                    "first_change_ms": 32.0
                ],
                "page_check": [
                    "same_page": false,
                    "changed_pct": 41.5,
                    "app_changed": false,
                    "seen_ms_ago": 1200.0
                ],
                "hint": longHint,
                "touch_may_be_dropped": true,
                "app_switched_to": "com.apple.Preferences"
            ]
        }
        let outcome = try await bridge.execute(makeCommand(.click) { $0.x = 676; $0.y = 1605 }, snapshot: snapshot())

        XCTAssertEqual(outcome.status, .executed)
        XCTAssertEqual(outcome.settle?.stable, true)
        XCTAssertEqual(outcome.settle?.screenChanged, false)
        XCTAssertEqual(outcome.settle?.waitedMs, 734)
        XCTAssertEqual(outcome.settle?.samples, 3)
        XCTAssertEqual(outcome.settle?.firstChangeMs, 32)
        XCTAssertEqual(outcome.pageCheck?.samePage, false)
        XCTAssertEqual(outcome.pageCheck?.changedPct, 41.5)
        XCTAssertEqual(outcome.pageCheck?.seenMsAgo, 1200)
        XCTAssertEqual(outcome.touchMayBeDropped, true)
        XCTAssertEqual(outcome.appSwitchedTo, "com.apple.Preferences")
        XCTAssertNotNil(outcome.hint)
        XCTAssertLessThanOrEqual(outcome.hint?.count ?? 0, 241, "hint 应截断到上限（240+…）")

        XCTAssertTrue(outcome.detail.hasPrefix("tap (338.0, 802.5)"), "实际：\(outcome.detail)")
        XCTAssertTrue(outcome.detail.contains("Tapped"))
        XCTAssertTrue(outcome.detail.contains("画面无变化（已稳定 734ms）"), "实际：\(outcome.detail)")
        XCTAssertTrue(outcome.detail.contains("页面已变（same_page=false）"), "实际：\(outcome.detail)")
        XCTAssertTrue(outcome.detail.contains("touch_may_be_dropped=true"))
        XCTAssertTrue(outcome.detail.contains("已切换到 com.apple.Preferences"))
        XCTAssertTrue(outcome.detail.contains("提示："), "hint 应截断写入 detail")
    }

    func testNSNumberBooleansAndUnstableSettleParse() async throws {
        mock.handler = { method, _ in
            if method == "page_source" { return self.safePageSource }
            return [
                "message": "Tapped",
                "settle": [
                    "stable": NSNumber(value: false),
                    "screen_changed": NSNumber(value: true),
                    "waited_ms": NSNumber(value: 2000),
                    "continuous_motion": NSNumber(value: true)
                ],
                "page_check": ["same_page": NSNumber(value: true)]
            ]
        }
        let outcome = try await bridge.execute(makeCommand(.click) { $0.x = 100; $0.y = 200 }, snapshot: snapshot())
        XCTAssertEqual(outcome.settle?.stable, false)
        XCTAssertEqual(outcome.settle?.screenChanged, true)
        XCTAssertEqual(outcome.settle?.waitedMs, 2000)
        XCTAssertEqual(outcome.pageCheck?.samePage, true)
        XCTAssertTrue(outcome.detail.contains("画面仍在变化"), "实际：\(outcome.detail)")
        XCTAssertFalse(outcome.detail.contains("页面已变"))
        XCTAssertFalse(outcome.detail.contains("画面无变化"))
    }

    func testAllExecutedActionsPassSettleFeedbackThrough() async throws {
        let cases: [(ActionCommand, String)] = [
            (makeCommand(.double_click) { $0.x = 100; $0.y = 200 }, "double_tap"),
            (makeCommand(.right_click) { $0.x = 100; $0.y = 200 }, "long_press"),
            (makeCommand(.scroll) { $0.x = 100; $0.y = 200; $0.dx = 0; $0.dy = -300 }, "swipe"),
            (makeCommand(.type) { $0.text = "hello" }, "type"),
            (makeCommand(.open_url) { $0.text = "https://example.com" }, "open_url"),
            (makeCommand(.open_app) { $0.text = "备忘录" }, "launch_app")
        ]
        mock.handler = { method, _ in
            if method == "page_source" { return self.safePageSource }
            if method == "home" || method == "type" || method == "swipe" || method == "open_url"
                || method == "double_tap" || method == "long_press" || method == "launch_app" {
                return [
                    "message": method,
                    "settle": ["stable": true, "screen_changed": true, "waited_ms": 300],
                    "page_check": ["same_page": true]
                ]
            }
            return [:]
        }
        for (cmd, expectedMethod) in cases {
            let outcome = try await bridge.execute(cmd, snapshot: snapshot())
            XCTAssertEqual(outcome.status, .executed, "\(expectedMethod)")
            XCTAssertEqual(outcome.settle?.stable, true, "\(expectedMethod) 应透传 settle")
            XCTAssertEqual(outcome.settle?.screenChanged, true, "\(expectedMethod)")
            XCTAssertTrue(outcome.detail.contains("\(expectedMethod)"), "实际：\(outcome.detail)")
            XCTAssertFalse(outcome.detail.contains("画面无变化"), "\(expectedMethod) 普通成功不应带异常后缀")
        }
    }

    func testLaunchAppSkippedSettleKeepsStableNilAndForegroundApp() async throws {
        mock.handler = { method, _ in
            if method == "launch_app" {
                return [
                    "message": "Opened com.apple.mobilenotes.",
                    "settle": ["skipped": "screen captures are slow right now (500ms)"],
                    "foreground_app": "com.apple.mobilenotes"
                ]
            }
            return [:]
        }
        let outcome = try await bridge.execute(makeCommand(.open_app) { $0.text = "备忘录" }, snapshot: snapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertNil(outcome.settle?.stable, "skipped settle 没有稳定结论，等待策略应回退 1300ms")
        XCTAssertTrue(outcome.settle?.skippedReason?.contains("screen captures are slow") ?? false)
        XCTAssertEqual(outcome.foregroundApp, "com.apple.mobilenotes")
        XCTAssertFalse(outcome.detail.contains("画面无变化"))
        XCTAssertTrue(outcome.detail.contains("launch_app 备忘录 (com.apple.mobilenotes)"))
    }

    func testNoFeedbackFieldsKeepsLegacyDetailFormat() async throws {
        mock.handler = { method, _ in
            if method == "page_source" { return self.safePageSource }
            return ["message": "Tapped"]
        }
        let outcome = try await bridge.execute(makeCommand(.click) { $0.x = 402; $0.y = 430 }, snapshot: snapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertNil(outcome.settle)
        XCTAssertNil(outcome.pageCheck)
        XCTAssertNil(outcome.hint)
        XCTAssertEqual(outcome.detail, "tap (201.0, 215.0) · Tapped")
    }
}
