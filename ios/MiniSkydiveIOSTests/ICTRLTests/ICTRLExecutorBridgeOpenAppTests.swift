import XCTest
@testable import MiniSkydiveIOS

/// `open_app` 在 iOS 上的解析边界：自带 App 直接按 bundle id 启动、
/// 中文/别名精确匹配优先、模糊 App Store 结果不误启动、启动失败给出清晰错误。
final class ICTRLExecutorBridgeOpenAppTests: XCTestCase {

    private var mock: MockICTRLClient!
    private var bridge: ICTRLExecutorBridge!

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

    private func snapshot() -> ScreenSnapshot {
        ScreenSnapshot(jpegData: Data([0xff, 0xd8, 0xff, 0xd9]),
                       pixelWidth: 780,
                       pixelHeight: 1688,
                       scale: 2,
                       sequence: 1,
                       capturedAt: Date(timeIntervalSince1970: 1_767_225_600))
    }

    private func openApp(_ name: String) -> ActionCommand {
        var cmd = ActionCommand(verb: .open_app, raw: "open_app \"\(name)\"")
        cmd.text = name
        return cmd
    }

    private func launchBundleID() -> String? {
        mock.calls.last(where: { $0.method == "launch_app" })?.params["bundle_id"] as? String
    }

    // MARK: - iOS 自带 App

    func testBuiltInAppLaunchesDirectlyByBundleIDWithoutResolve() async throws {
        mock.handler = { method, params in
            XCTAssertEqual(method, "launch_app")
            XCTAssertEqual(params["bundle_id"] as? String, "com.apple.mobilenotes")
            return ["message": "Launched 备忘录"]
        }
        let outcome = try await bridge.execute(openApp("备忘录"), snapshot: snapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertTrue(outcome.detail.contains("备忘录"), "detail 应包含应用名：\(outcome.detail)")
        XCTAssertTrue(outcome.detail.contains("com.apple.mobilenotes"), "detail 应包含 bundle id：\(outcome.detail)")
        XCTAssertEqual(mock.methods, ["launch_app"], "自带 App 不应再去 resolve_app 搜 App Store")
    }

    func testBuiltInEnglishAliasesResolveToSameBundleID() async throws {
        for (name, bundleID) in [
            ("Notes", "com.apple.mobilenotes"),
            ("Safari", "com.apple.mobilesafari"),
            ("相机", "com.apple.camera"),
            ("Settings", "com.apple.Preferences")
        ] {
            mock = MockICTRLClient()
            bridge = ICTRLExecutorBridge(client: mock, baseURLProvider: { "http://127.0.0.1:8200" }, defaultScale: 2)
            let outcome = try await bridge.execute(openApp(name), snapshot: snapshot())
            XCTAssertEqual(outcome.status, .executed)
            XCTAssertEqual(launchBundleID(), bundleID, "\(name) 应映射到 \(bundleID)")
            XCTAssertEqual(mock.methods, ["launch_app"], "\(name) 不应调用 resolve_app")
        }
    }

    // MARK: - resolve_app 结果选择

    func testResolvePrefersExactChineseNameOverSubstringEntry() async throws {
        mock.handler = { method, _ in
            if method == "resolve_app" {
                return [
                    "apps": [
                        ["name": "企业微信", "bundle_id": "com.tencent.ww", "source": "built-in"],
                        ["name": "微信", "bundle_id": "com.tencent.xin", "source": "built-in"]
                    ]
                ]
            }
            return [:]
        }
        let outcome = try await bridge.execute(openApp("微信"), snapshot: snapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertEqual(launchBundleID(), "com.tencent.xin", "“微信”应选精确匹配的微信，而不是包含“微信”二字的企微")
        XCTAssertEqual(mock.methods, ["resolve_app", "launch_app"])
    }

    func testResolveWeChatWhenCatalogUsesEnglishName() async throws {
        // 真机实测：iCTRL 对“微信”的离线候选依次是 企业微信(com.tencent.ww) 与 WeChat(com.tencent.xin)。
        mock.handler = { method, _ in
            if method == "resolve_app" {
                return [
                    "apps": [
                        ["name": "企业微信", "bundle_id": "com.tencent.ww", "source": "built-in"],
                        ["name": "WeChat", "bundle_id": "com.tencent.xin", "source": "built-in"]
                    ]
                ]
            }
            return [:]
        }
        let outcome = try await bridge.execute(openApp("微信"), snapshot: snapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertEqual(launchBundleID(), "com.tencent.xin", "“微信”应通过别名匹配英文名 WeChat，而不是误选企业微信")
        XCTAssertEqual(mock.methods, ["resolve_app", "launch_app"])
    }

    func testResolveWeComWhenCatalogUsesEnglishName() async throws {
        mock.handler = { method, _ in
            if method == "resolve_app" {
                return [
                    "apps": [
                        ["name": "WeChat", "bundle_id": "com.tencent.xin", "source": "built-in"],
                        ["name": "WeCom", "bundle_id": "com.tencent.ww", "source": "built-in"]
                    ]
                ]
            }
            return [:]
        }
        let outcome = try await bridge.execute(openApp("企业微信"), snapshot: snapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertEqual(launchBundleID(), "com.tencent.ww")
    }

    func testResolveAcceptsOfflineCatalogPrefixShorthand() async throws {
        mock.handler = { method, _ in
            if method == "resolve_app" {
                return [
                    "apps": [
                        ["name": "携程旅行-订酒店机票火车票", "bundle_id": "ctrip.com", "source": "built-in"]
                    ]
                ]
            }
            return [:]
        }
        let outcome = try await bridge.execute(openApp("携程"), snapshot: snapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertEqual(launchBundleID(), "ctrip.com", "离线目录里“携程旅行”应可被“携程”前缀命中")
    }

    func testResolveAcceptsVerifiedInstalledEntry() async throws {
        mock.handler = { method, _ in
            if method == "resolve_app" {
                return [
                    "apps": [
                        ["name": "WeChat 国际版", "bundle_id": "com.tencent.xin", "source": "app_store", "installed_here": true]
                    ]
                ]
            }
            return [:]
        }
        let outcome = try await bridge.execute(openApp("WeChat"), snapshot: snapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertEqual(launchBundleID(), "com.tencent.xin")
    }

    func testFuzzyAppStoreResultIsRejectedInsteadOfLaunchingWrongApp() async {
        mock.handler = { method, _ in
            if method == "resolve_app" {
                return [
                    "apps": [
                        ["name": "蓝牙助手", "bundle_id": "com.example.bt", "source": "app_store"]
                    ]
                ]
            }
            XCTFail("模糊的 App Store 结果不应调用 \(method)")
            return [:]
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.bridge.execute(self.openApp("蓝牙"), snapshot: self.snapshot())
        }
        guard let error, case .rpcError(let code, let message) = error else {
            return XCTFail("模糊结果应抛 app_not_resolved，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "app_not_resolved")
        XCTAssertTrue(message.contains("找不到应用：蓝牙"))
        XCTAssertEqual(mock.methods, ["resolve_app"])
    }

    func testLaunchFailureGivesReadableError() async {
        mock.handler = { method, _ in
            if method == "resolve_app" {
                return [
                    "apps": [
                        ["name": "MapTest", "bundle_id": "com.example.map", "source": "app_store"]
                    ]
                ]
            }
            if method == "launch_app" {
                throw AutomationError.rpcError(code: "-32000", message: "Could not activate 'com.example.map' (not installed)")
            }
            return [:]
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.bridge.execute(self.openApp("MapTest"), snapshot: self.snapshot())
        }
        guard let error, case .rpcError(let code, let message) = error else {
            return XCTFail("启动失败应抛可读 rpcError，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "app_launch_failed")
        XCTAssertTrue(message.contains("无法启动应用 MapTest"), "实际：\(message)")
        XCTAssertTrue(message.contains("Could not activate"), "应保留底层原因：\(message)")
    }

    // MARK: - 微信/企业微信精确优先、单字查询与候选摘要

    func testResolveWeChatPrefersWeChatOverInstalledWeComCandidate() async throws {
        mock.handler = { method, _ in
            if method == "resolve_app" {
                return [
                    "apps": [
                        ["name": "企业微信", "bundle_id": "com.tencent.ww", "source": "built-in", "installed_here": true],
                        ["name": "WeChat", "bundle_id": "com.tencent.xin", "source": "built-in"]
                    ]
                ]
            }
            return [:]
        }
        let outcome = try await bridge.execute(openApp("微信"), snapshot: snapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertEqual(launchBundleID(), "com.tencent.xin",
                       "精确/别名精确命中的 WeChat 必须胜过靠前且 installed_here 的“企业微信”")
    }

    func testResolveWeChatRejectsWhenOnlyWeComCandidateExists() async {
        mock.handler = { method, _ in
            if method == "resolve_app" {
                return [
                    "apps": [
                        ["name": "企业微信", "bundle_id": "com.tencent.ww", "source": "built-in", "installed_here": true],
                        ["name": "微信键盘", "bundle_id": "com.tencent.wetype", "source": "app_store"]
                    ]
                ]
            }
            XCTFail("候选中没有“微信”的精确匹配，不应调用 \(method)")
            return [:]
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.bridge.execute(self.openApp("微信"), snapshot: self.snapshot())
        }
        guard let error, case .rpcError(let code, let message) = error else {
            return XCTFail("应抛 app_not_resolved 并带候选摘要，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "app_not_resolved")
        XCTAssertTrue(message.contains("找不到应用：微信"), "实际：\(message)")
        XCTAssertTrue(message.contains("企业微信"), "候选摘要应列出企业微信：\(message)")
        XCTAssertTrue(message.contains("com.tencent.ww"), "候选摘要应带 bundle_id：\(message)")
        XCTAssertTrue(message.contains("installed_here=true"), "候选摘要应带 installed_here：\(message)")
        XCTAssertTrue(message.contains("source=built-in"), "候选摘要应带 source：\(message)")
        XCTAssertEqual(mock.methods, ["resolve_app"], "不得退而启动近似候选")
    }

    func testResolveMeituanSelectsInstalledExactEntry() async throws {
        mock.handler = { method, _ in
            if method == "resolve_app" {
                return [
                    "apps": [
                        ["name": "美团外卖", "bundle_id": "com.sankuai.meituan.takeoutnew", "source": "built-in"],
                        ["name": "美团", "bundle_id": "com.sankuai.meituan", "source": "built-in", "installed_here": true]
                    ]
                ]
            }
            return [:]
        }
        let outcome = try await bridge.execute(openApp("美团"), snapshot: snapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertEqual(launchBundleID(), "com.sankuai.meituan")
    }

    func testSingleCharacterQueryDoesNotUseFuzzyOrInstalledFallback() async {
        mock.handler = { method, _ in
            if method == "resolve_app" {
                return [
                    "apps": [
                        ["name": "浏览器", "bundle_id": "com.example.browser", "source": "built-in"],
                        ["name": "谷歌浏览器", "bundle_id": "com.google.chrome.ios", "source": "app_store", "installed_here": true],
                        ["name": "哔哩哔哩", "bundle_id": "tv.danmaku.bili", "source": "app_store"]
                    ]
                ]
            }
            XCTFail("单字查询只有模糊候选时不应调用 \(method)")
            return [:]
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.bridge.execute(self.openApp("浏"), snapshot: self.snapshot())
        }
        guard let error, case .rpcError(let code, let message) = error else {
            return XCTFail("应抛 app_not_resolved，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "app_not_resolved")
        XCTAssertTrue(message.contains("找不到应用：浏"), "实际：\(message)")
        XCTAssertTrue(message.contains("单字名称仅接受精确匹配"), "应提示单字限制：\(message)")
        XCTAssertTrue(message.contains("浏览器") && message.contains("com.example.browser"),
                      "错误应包含候选摘要：\(message)")
        XCTAssertEqual(mock.methods, ["resolve_app"])
    }

    func testSingleCharacterQueryAcceptsExactCandidate() async throws {
        mock.handler = { method, _ in
            if method == "resolve_app" {
                return [
                    "apps": [
                        ["name": "浏", "bundle_id": "com.example.liu", "source": "built-in"]
                    ]
                ]
            }
            return [:]
        }
        let outcome = try await bridge.execute(openApp("浏"), snapshot: snapshot())
        XCTAssertEqual(outcome.status, .executed)
        XCTAssertEqual(launchBundleID(), "com.example.liu", "单字精确候选仍可选中")
    }

    func testResolveEmptyCandidateListReportsNoCandidates() async {
        mock.handler = { method, _ in
            if method == "resolve_app" { return ["count": 0, "apps": []] }
            XCTFail("不应调用 \(method)")
            return [:]
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.bridge.execute(self.openApp("不存在的应用"), snapshot: self.snapshot())
        }
        guard let error, case .rpcError(let code, let message) = error else {
            return XCTFail("应抛 app_not_resolved，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "app_not_resolved")
        XCTAssertTrue(message.contains("找不到应用：不存在的应用"), "实际：\(message)")
        XCTAssertTrue(message.contains("无候选"), "空结果应写明无候选：\(message)")
        XCTAssertEqual(mock.methods, ["resolve_app"])
    }

    func testLaunchFailureIdentifiesResolvedAppAndPossibleMissingInstall() async {
        mock.handler = { method, _ in
            if method == "resolve_app" {
                return [
                    "apps": [
                        ["name": "WeChat", "bundle_id": "com.tencent.xin", "source": "built-in"]
                    ]
                ]
            }
            if method == "launch_app" {
                throw AutomationError.rpcError(code: "-32000", message: "Could not activate 'com.tencent.xin'")
            }
            return [:]
        }
        let error = await ICTRLTestSupport.captureError {
            try await self.bridge.execute(self.openApp("微信"), snapshot: self.snapshot())
        }
        guard let error, case .rpcError(let code, let message) = error else {
            return XCTFail("启动失败应抛 app_launch_failed，实际：\(String(describing: error))")
        }
        XCTAssertEqual(code, "app_launch_failed")
        XCTAssertTrue(message.contains("无法启动应用 WeChat"), "实际：\(message)")
        XCTAssertTrue(message.contains("com.tencent.xin"), "应带已解析到的 bundle id：\(message)")
        XCTAssertTrue(message.contains("已解析到该 App 但启动失败，可能未安装"), "实际：\(message)")
        XCTAssertTrue(message.contains("Could not activate"), "应保留底层原因：\(message)")
    }
}
