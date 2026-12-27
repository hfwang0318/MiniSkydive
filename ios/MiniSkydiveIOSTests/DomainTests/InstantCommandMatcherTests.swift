import XCTest
@testable import MiniSkydiveIOS

final class InstantCommandMatcherTests: XCTestCase {

    // MARK: - 打开 App

    func testOpenChineseAppNames() {
        for (utterance, expected) in [
            ("打开备忘录", "备忘录"),
            ("打开微信", "微信"),
            ("请帮我打开“小红书”", "小红书"),
            ("打开美团app。", "美团"),
            ("帮我打开一下淘宝吧", "淘宝"),
            ("启动相机", "相机"),
        ] {
            let cmd = InstantCommandMatcher.match(utterance)
            XCTAssertEqual(cmd?.verb, .open_app, "\(utterance) 应识别为 open_app，实际：\(String(describing: cmd))")
            XCTAssertEqual(cmd?.text, expected, "\(utterance) 应提取应用名 \(expected)")
        }
    }

    func testOpenEnglishAppNames() {
        for (utterance, expected) in [
            ("Open Notes", "Notes"),
            ("open the Safari app", "Safari"),
            ("Please open Visual Studio Code", "Visual Studio Code"),
        ] {
            let cmd = InstantCommandMatcher.match(utterance)
            XCTAssertEqual(cmd?.verb, .open_app, "\(utterance) 应识别为 open_app，实际：\(String(describing: cmd))")
            XCTAssertEqual(cmd?.text, expected, "\(utterance) 应提取应用名 \(expected)")
        }
    }

    func testOpenSettingsMapsToAppPrefsURL() {
        for utterance in ["打开设置", "打开系统设置", "open Settings", "open the Settings app"] {
            let cmd = InstantCommandMatcher.match(utterance)
            XCTAssertEqual(cmd?.verb, .open_url, "\(utterance) 应走 open_url App-Prefs:root")
            XCTAssertEqual(cmd?.text, "App-Prefs:root")
            XCTAssertEqual(cmd?.raw, "open_url \"App-Prefs:root\"")
        }
    }

    // MARK: - 打开网址

    func testOpenURLCommands() {
        XCTAssertEqual(InstantCommandMatcher.match("打开 https://example.com/a?b=1")?.text, "https://example.com/a?b=1")
        XCTAssertEqual(InstantCommandMatcher.match("打开 https://example.com/a?b=1")?.verb, .open_url)
        XCTAssertEqual(InstantCommandMatcher.match("打开 github.com")?.text, "https://github.com")
        XCTAssertEqual(InstantCommandMatcher.match("访问 www.baidu.com")?.text, "https://www.baidu.com")
        XCTAssertEqual(InstantCommandMatcher.match("open weixin://")?.text, "weixin://")
        XCTAssertEqual(InstantCommandMatcher.match("open weixin://")?.verb, .open_url)
    }

    // MARK: - 回桌面 / 锁屏 / 等待

    func testHomeCommands() {
        for utterance in ["回到桌面", "返回桌面", "回桌面", "请帮我回到主屏幕", "go home", "Home"] {
            let cmd = InstantCommandMatcher.match(utterance)
            XCTAssertEqual(cmd?.verb, .press, "\(utterance) 应识别为 press，实际：\(String(describing: cmd))")
            XCTAssertEqual(cmd?.keys, ["home"], "\(utterance) 应为 press home")
            XCTAssertEqual(cmd?.raw, "press home")
        }
    }

    func testLockCommands() {
        for utterance in ["锁屏", "锁定屏幕", "lock screen"] {
            let cmd = InstantCommandMatcher.match(utterance)
            XCTAssertEqual(cmd?.verb, .press, "\(utterance) 应识别为 press")
            XCTAssertEqual(cmd?.keys, ["lock"], "\(utterance) 应为 press lock")
        }
    }

    func testWaitCommands() {
        XCTAssertEqual(InstantCommandMatcher.match("等待2秒")?.verb, .wait)
        XCTAssertEqual(InstantCommandMatcher.match("等待2秒")?.ms, 2000)
        XCTAssertEqual(InstantCommandMatcher.match("等500毫秒")?.ms, 500)
        XCTAssertEqual(InstantCommandMatcher.match("wait 500ms")?.ms, 500)
        XCTAssertEqual(InstantCommandMatcher.match("wait 2 seconds")?.ms, 2000)
        XCTAssertEqual(InstantCommandMatcher.match("等一下")?.ms, 800)
        XCTAssertEqual(InstantCommandMatcher.match("等待999秒")?.ms, 5000, "等待上限应钳制到 5000ms")
    }

    // MARK: - 不完整 App 名不触发即时 open_app（报告 Top 2）

    func testIncompleteAppNamesDoNotTriggerInstantOpenApp() {
        let incomplete = [
            "打开美", "打开备", "打开浏", "打开 美", "打开微", "打开淘",
            "open a", "Open X", "open 微", "打开美 app", "请帮我打开美", "打开美吧"
        ]
        for utterance in incomplete {
            XCTAssertNil(InstantCommandMatcher.match(utterance),
                         "不完整 App 名不应走即时 open_app：\(utterance) → \(String(describing: InstantCommandMatcher.match(utterance)))")
        }
    }

    func testCompleteAppNamesStillOpenApp() {
        for (utterance, expected) in [
            ("打开美团", "美团"),
            ("打开备忘录", "备忘录"),
            ("打开美图秀秀", "美图秀秀"),
            ("打开微信", "微信"),
            ("打开美图秀秀app", "美图秀秀"),
            ("请帮我打开美团吧", "美团"),
        ] {
            let cmd = InstantCommandMatcher.match(utterance)
            XCTAssertEqual(cmd?.verb, .open_app, "\(utterance) 应为 open_app，实际：\(String(describing: cmd))")
            XCTAssertEqual(cmd?.text, expected, "\(utterance) 应提取完整应用名 \(expected)")
        }
    }

    func testMeituXiuxiuIsNotPreemptedBySingleCharMei() {
        // 单字“美”不是完整 App 名；整句“打开美图秀秀”必须返回完整目标，不被“美”抢先。
        XCTAssertNil(InstantCommandMatcher.match("打开美"))
        let cmd = InstantCommandMatcher.match("打开美图秀秀")
        XCTAssertEqual(cmd?.verb, .open_app)
        XCTAssertEqual(cmd?.text, "美图秀秀")
        XCTAssertEqual(cmd?.raw, "open_app \"美图秀秀\"")
    }

    func testCompleteAppNameEntryPoint() {
        XCTAssertFalse(InstantCommandMatcher.isCompleteAppName("美"))
        XCTAssertFalse(InstantCommandMatcher.isCompleteAppName("浏"))
        XCTAssertFalse(InstantCommandMatcher.isCompleteAppName("a"))
        XCTAssertFalse(InstantCommandMatcher.isCompleteAppName("美 app"))
        XCTAssertFalse(InstantCommandMatcher.isCompleteAppName(""))
        XCTAssertFalse(InstantCommandMatcher.isCompleteAppName("设置并打开蓝牙"))
        XCTAssertTrue(InstantCommandMatcher.isCompleteAppName("美团"))
        XCTAssertTrue(InstantCommandMatcher.isCompleteAppName("美图秀秀"))
        XCTAssertTrue(InstantCommandMatcher.isCompleteAppName("微信"))
        XCTAssertTrue(InstantCommandMatcher.isCompleteAppName("备忘录"))
        XCTAssertTrue(InstantCommandMatcher.isCompleteAppName("Notes"))
    }

    func testSingleCharEnglishAppNameIsRejected() {
        XCTAssertNil(InstantCommandMatcher.match("open a"))
        XCTAssertNil(InstantCommandMatcher.match("launch X"))
        // 两字符英文名保留
        XCTAssertEqual(InstantCommandMatcher.match("open Notes")?.text, "Notes")
    }

    // MARK: - 不应误触发的复杂指令

    func testComplexInstructionsAreNotInstant() {
        let notInstant = [
            "打开设置并查看 Wi-Fi",
            "打开微信给张三发消息",
            "打开设置里的蓝牙",
            "打开备忘录新建一篇笔记",
            "打开微信，搜索天气",
            "打开浏览器然后搜索新闻",
            "把微信打开",
            "打开 app",
            "打开蓝牙",
            "打开Wi-Fi",
            "你好",
            "屏幕上有什么",
            "返回上一页",
            "点击发送按钮",
            "wait for the app to load"
        ]
        for utterance in notInstant {
            XCTAssertNil(InstantCommandMatcher.match(utterance), "复杂/非单步指令不应走即时快路径：\(utterance)")
        }
    }
}
