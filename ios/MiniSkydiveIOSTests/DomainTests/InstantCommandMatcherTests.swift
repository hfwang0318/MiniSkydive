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
