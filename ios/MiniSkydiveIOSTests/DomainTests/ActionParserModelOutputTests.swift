import XCTest
@testable import MiniSkydiveIOS

final class ActionParserModelOutputTests: XCTestCase {

    // MARK: - open_app 容错写法

    func testOpenAppCurlyQuotesAndFunctionCallForms() {
        let curly = ActionParser.parseLine("open_app “微信”")
        XCTAssertEqual(curly?.verb, .open_app)
        XCTAssertEqual(curly?.text, "微信", "中文弯引号包裹的应用名应去掉引号")

        let fnCall = ActionParser.parseLine("open_app(\"微信\")")
        XCTAssertEqual(fnCall?.verb, .open_app)
        XCTAssertEqual(fnCall?.text, "微信")

        let fullWidth = ActionParser.parseLine("open_app（\"备忘录\"）")
        XCTAssertEqual(fullWidth?.verb, .open_app)
        XCTAssertEqual(fullWidth?.text, "备忘录")

        let colon = ActionParser.parseLine("open_app: \"微信\"")
        XCTAssertEqual(colon?.verb, .open_app)
        XCTAssertEqual(colon?.text, "微信")

        let spaced = ActionParser.parseLine("open app \"微信\"")
        XCTAssertEqual(spaced?.verb, .open_app)
        XCTAssertEqual(spaced?.text, "微信")

        let wrapped = ActionParser.parseLine("`open_app \"微信\"`")
        XCTAssertEqual(wrapped?.verb, .open_app)
        XCTAssertEqual(wrapped?.text, "微信")

        let bold = ActionParser.parseLine("**open_app \"微信\"**")
        XCTAssertEqual(bold?.verb, .open_app)
        XCTAssertEqual(bold?.text, "微信")

        let bulletFn = ActionParser.parseLine("- open_app(\"抖音\")")
        XCTAssertEqual(bulletFn?.verb, .open_app)
        XCTAssertEqual(bulletFn?.text, "抖音")
    }

    func testOpenAppVerbAliases() {
        let launchApp = ActionParser.parseLine("launch_app \"QQ\"")
        XCTAssertEqual(launchApp?.verb, .open_app)
        XCTAssertEqual(launchApp?.text, "QQ")

        let openApp = ActionParser.parseLine("openapp \"淘宝\"")
        XCTAssertEqual(openApp?.verb, .open_app)
        XCTAssertEqual(openApp?.text, "淘宝")

        let url = ActionParser.parseLine("open url \"https://example.com\"")
        XCTAssertEqual(url?.verb, .open_url)
        XCTAssertEqual(url?.text, "https://example.com")

        let openURL = ActionParser.parseLine("open_url(\"weixin://\")")
        XCTAssertEqual(openURL?.verb, .open_url)
        XCTAssertEqual(openURL?.text, "weixin://")
    }

    func testOpenAppStillRejectsEmptyPayload() {
        XCTAssertNil(ActionParser.parseLine("open_app"))
        XCTAssertNil(ActionParser.parseLine("open_app \"\""))
        XCTAssertNil(ActionParser.parseLine("open_app()"))
    }

    // MARK: - 单行 JSON 容错

    func testSingleLineJSONCommands() {
        let open = ActionParser.parseLine("{\"action\":\"open_app\",\"app\":\"微信\"}")
        XCTAssertEqual(open?.verb, .open_app)
        XCTAssertEqual(open?.text, "微信")

        let typeVerb = ActionParser.parseLine("{\"verb\":\"open_app\",\"text\":\"备忘录\"}")
        XCTAssertEqual(typeVerb?.verb, .open_app)
        XCTAssertEqual(typeVerb?.text, "备忘录")

        let url = ActionParser.parseLine("{\"action\":\"open_url\",\"url\":\"https://example.com\"}")
        XCTAssertEqual(url?.verb, .open_url)
        XCTAssertEqual(url?.text, "https://example.com")

        let say = ActionParser.parseLine("{\"action\":\"say\",\"text\":\"你好\"}")
        XCTAssertEqual(say?.verb, .say)
        XCTAssertEqual(say?.text, "你好")

        let done = ActionParser.parseLine("{\"action\":\"done\",\"text\":\"完成\"}")
        XCTAssertEqual(done?.verb, .done)
        XCTAssertEqual(done?.text, "完成")

        let press = ActionParser.parseLine("{\"action\":\"press\",\"key\":\"home\"}")
        XCTAssertEqual(press?.verb, .press)
        XCTAssertEqual(press?.keys, ["home"])

        let wait = ActionParser.parseLine("{\"action\":\"wait\",\"ms\":500}")
        XCTAssertEqual(wait?.verb, .wait)
        XCTAssertEqual(wait?.ms, 500)

        let click = ActionParser.parseLine("{\"action\":\"click\",\"x\":100,\"y\":200}")
        XCTAssertEqual(click?.verb, .click)
        XCTAssertEqual(click?.x, 100)
        XCTAssertEqual(click?.y, 200)
    }

    func testNonCommandJSONReturnsNil() {
        XCTAssertNil(ActionParser.parseLine("{\"hello\":\"world\"}"))
    }

    // MARK: - 提示词约定

    func testSystemPromptGuidesSimpleOpenAppFormat() {
        let prompt = MobilePrompts.systemPrompt
        XCTAssertTrue(prompt.contains("Prefer `open_app`"), "提示词应鼓励优先用 open_app 而不是在主屏找图标")
        XCTAssertTrue(prompt.contains("do NOT add `done`"), "提示词应要求简单打开 App 时本轮只输出 open_app，不要同轮附带 done")
        XCTAssertTrue(prompt.contains("NO JSON"), "提示词应明确不要输出 JSON")
        XCTAssertTrue(prompt.contains("curly quotes"), "提示词应要求使用直双引号")
        XCTAssertTrue(prompt.contains("备忘录=Notes"), "提示词应列出 iOS 自带 App 的中英文名")
        XCTAssertFalse(prompt.contains("Android"), "不应残留 Android 字样")
    }
}
