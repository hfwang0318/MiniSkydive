import XCTest
@testable import MiniSkydiveIOS

final class ActionParserTests: XCTestCase {

    // MARK: - click / tap

    func testClickPixelCoordinates() {
        let cmd = ActionParser.parseLine("click 100 200")
        XCTAssertEqual(cmd?.verb, .click, "click 应解析为 click")
        XCTAssertEqual(cmd?.x, 100, "x 应为 100")
        XCTAssertEqual(cmd?.y, 200, "y 应为 200")
        XCTAssertEqual(cmd?.button, "left", "默认应为左键")
        XCTAssertFalse(cmd?.isOverlay ?? true, "click 不是覆盖层指令")
        XCTAssertEqual(cmd?.raw, "click 100 200", "raw 应保留原始行")
    }

    func testClickWithRightButtonIsRightClick() {
        let cmd = ActionParser.parseLine("tap 300 400 right")
        XCTAssertEqual(cmd?.verb, .right_click, "tap 带 right 应解析为 right_click")
        XCTAssertEqual(cmd?.x, 300)
        XCTAssertEqual(cmd?.y, 400)
        XCTAssertEqual(cmd?.button, "right")
    }

    func testClickDecimalCoordinates() {
        let cmd = ActionParser.parseLine("click 12.5 99.25")
        XCTAssertEqual(cmd?.x, 12.5)
        XCTAssertEqual(cmd?.y, 99.25)
    }

    // MARK: - double / right / long press

    func testDoubleClickAliases() {
        for line in ["double_click 10 20", "double 11 22", "double_tap 12 23"] {
            let cmd = ActionParser.parseLine(line)
            XCTAssertEqual(cmd?.verb, .double_click, "\(line) 应解析为 double_click")
            XCTAssertEqual(cmd?.x, Double(line.split(separator: " ")[1]))
            XCTAssertEqual(cmd?.y, Double(line.split(separator: " ")[2]))
        }
    }

    func testRightClickAliases() {
        for line in ["right_click 10 20", "long_press 10 20", "longpress 10 20"] {
            let cmd = ActionParser.parseLine(line)
            XCTAssertEqual(cmd?.verb, .right_click, "\(line) 应解析为 right_click")
            XCTAssertEqual(cmd?.button, "right")
            XCTAssertEqual(cmd?.x, 10)
            XCTAssertEqual(cmd?.y, 20)
        }
    }

    // MARK: - drag / swipe / scroll

    func testDragAndSwipe() {
        for line in ["drag 1 2 3 4", "swipe 5 6 7 8"] {
            let cmd = ActionParser.parseLine(line)
            XCTAssertEqual(cmd?.verb, .drag, "\(line) 应解析为 drag")
            let nums = line.split(separator: " ").dropFirst().compactMap { Double($0) }
            XCTAssertEqual(cmd?.x, nums[0])
            XCTAssertEqual(cmd?.y, nums[1])
            XCTAssertEqual(cmd?.x2, nums[2])
            XCTAssertEqual(cmd?.y2, nums[3])
        }
    }

    func testScrollDxDy() {
        let cmd = ActionParser.parseLine("scroll 500 800 -300 120")
        XCTAssertEqual(cmd?.verb, .scroll)
        XCTAssertEqual(cmd?.x, 500)
        XCTAssertEqual(cmd?.y, 800)
        XCTAssertEqual(cmd?.dx, -300)
        XCTAssertEqual(cmd?.dy, 120)

        let rounded = ActionParser.parseLine("scroll 10 20 3.6 -4.4")
        XCTAssertEqual(rounded?.dx, 4, "dx 应四舍五入")
        XCTAssertEqual(rounded?.dy, -4, "dy 应四舍五入")
    }

    // MARK: - type / input

    func testTypeWithQuotesChineseAndEscapes() {
        let cmd = ActionParser.parseLine("type \"你好 \\\"世界\\\"\\n第二行\\tend\"")
        XCTAssertEqual(cmd?.verb, .type)
        XCTAssertEqual(cmd?.text, "你好 \"世界\"\n第二行\tend", "引号内转义应解码为实际字符")
    }

    func testInputAliasAndSingleQuotes() {
        let cmd = ActionParser.parseLine("input 'a\\'b\\\\c'")
        XCTAssertEqual(cmd?.verb, .type)
        XCTAssertEqual(cmd?.text, "a'b\\c")
    }

    func testTypeUnquoted() {
        let cmd = ActionParser.parseLine("type hello world")
        XCTAssertEqual(cmd?.verb, .type)
        XCTAssertEqual(cmd?.text, "hello world")
    }

    // MARK: - press

    func testPressSingleKey() {
        let cmd = ActionParser.parseLine("press enter")
        XCTAssertEqual(cmd?.verb, .press)
        XCTAssertEqual(cmd?.keys, ["enter"])
    }

    func testPressCombinedKeysSplitsPlus() {
        let cmd = ActionParser.parseLine("press power+volume_up")
        XCTAssertEqual(cmd?.verb, .press)
        XCTAssertEqual(cmd?.keys, ["power", "volume_up"])

        let multi = ActionParser.parseLine("press ctrl + shift + P")
        XCTAssertEqual(multi?.keys, ["ctrl", "shift", "p"], "keys 应拆 +、trim 并转小写")

        let keyAlias = ActionParser.parseLine("hotkey cmd+Space")
        XCTAssertEqual(keyAlias?.verb, .press)
        XCTAssertEqual(keyAlias?.keys, ["cmd", "space"])
    }

    // MARK: - open_app / open_url

    func testOpenAppQuotedAndUnquoted() {
        let quoted = ActionParser.parseLine("open_app \"微信\"")
        XCTAssertEqual(quoted?.verb, .open_app)
        XCTAssertEqual(quoted?.text, "微信")

        let unquoted = ActionParser.parseLine("launch 小红书")
        XCTAssertEqual(unquoted?.verb, .open_app)
        XCTAssertEqual(unquoted?.text, "小红书")
    }

    func testOpenUrlQuotedAndUnquoted() {
        let quoted = ActionParser.parseLine("open_url \"https://example.com/a?b=1\"")
        XCTAssertEqual(quoted?.verb, .open_url)
        XCTAssertEqual(quoted?.text, "https://example.com/a?b=1")

        let unquoted = ActionParser.parseLine("browse https://example.com")
        XCTAssertEqual(unquoted?.verb, .open_url)
        XCTAssertEqual(unquoted?.text, "https://example.com")
    }

    // MARK: - wait / sleep

    func testWaitAndSleepClamp() {
        XCTAssertEqual(ActionParser.parseLine("wait 500")?.verb, .wait)
        XCTAssertEqual(ActionParser.parseLine("wait 500")?.ms, 500)
        XCTAssertEqual(ActionParser.parseLine("sleep 9999")?.ms, 5000, "超过上限应钳制到 5000")
        XCTAssertEqual(ActionParser.parseLine("wait -10")?.ms, 0, "负数应钳制到 0")
        XCTAssertEqual(ActionParser.parseLine("wait")?.ms, 350, "缺省应为 350")
        XCTAssertEqual(ActionParser.parseLine("wait abc")?.ms, 350, "非数字应回退 350")
        XCTAssertEqual(ActionParser.parseLine("sleep 350.6")?.ms, 351, "小数应四舍五入")
    }

    // MARK: - say / done

    func testSayAndSpeak() {
        let quoted = ActionParser.parseLine("say \"你好世界\"")
        XCTAssertEqual(quoted?.verb, .say)
        XCTAssertEqual(quoted?.text, "你好世界")

        let unquoted = ActionParser.parseLine("speak 我看到主屏幕")
        XCTAssertEqual(unquoted?.verb, .say)
        XCTAssertEqual(unquoted?.text, "我看到主屏幕")
    }

    func testDoneAndFinish() {
        let done = ActionParser.parseLine("done \"完成了\"")
        XCTAssertEqual(done?.verb, .done)
        XCTAssertEqual(done?.text, "完成了")

        let finish = ActionParser.parseLine("finish 搞定了")
        XCTAssertEqual(finish?.verb, .done)
        XCTAssertEqual(finish?.text, "搞定了")

        let bare = ActionParser.parseLine("done")
        XCTAssertEqual(bare?.verb, .done)
        XCTAssertEqual(bare?.text, "")
    }

    // MARK: - overlay commands

    func testCaptionOverlayWithOptions() {
        let cmd = ActionParser.parseLine("caption \"完成啦\" color=amber ttl=5000")
        XCTAssertEqual(cmd?.verb, .caption)
        XCTAssertTrue(cmd?.isOverlay ?? false)
        XCTAssertEqual(cmd?.text, "完成啦")
        XCTAssertEqual(cmd?.color, "amber")
        XCTAssertEqual(cmd?.ttlMs, 5000)
    }

    func testLabelOverlay() {
        let cmd = ActionParser.parseLine("label 10 20 \"目标位置\" color=blue ttl=3000 bg=dark")
        XCTAssertEqual(cmd?.verb, .label)
        XCTAssertTrue(cmd?.isOverlay ?? false)
        XCTAssertEqual(cmd?.x, 10)
        XCTAssertEqual(cmd?.y, 20)
        XCTAssertEqual(cmd?.text, "目标位置")
        XCTAssertEqual(cmd?.color, "blue")
        XCTAssertEqual(cmd?.ttlMs, 3000)
    }

    func testPenOverlayWithOptionsAndClamping() {
        let cmd = ActionParser.parseLine("pen 10 10 20 20 30 10 color=amber width=10 ttl=3000")
        XCTAssertEqual(cmd?.verb, .pen)
        XCTAssertTrue(cmd?.isOverlay ?? false)
        XCTAssertEqual(cmd?.points, [ActionPoint(x: 10, y: 10), ActionPoint(x: 20, y: 20), ActionPoint(x: 30, y: 10)])
        XCTAssertEqual(cmd?.color, "amber")
        XCTAssertEqual(cmd?.width, 10)
        XCTAssertEqual(cmd?.ttlMs, 3000)

        let widthHigh = ActionParser.parseLine("pen 1 1 2 2 width=100 ttl=99999")
        XCTAssertEqual(widthHigh?.width, 32, "width 上限应为 32")
        XCTAssertEqual(widthHigh?.ttlMs, 20000, "ttl 上限应为 20000")

        let widthLow = ActionParser.parseLine("pen 1 1 2 2 width=0.1 ttl=10")
        XCTAssertEqual(widthLow?.width, 1.5, "width 下限应为 1.5")
        XCTAssertEqual(widthLow?.ttlMs, 800, "ttl 下限应为 800")
    }

    func testMarkerOverlayAndStrokeNonOverlay() {
        let marker = ActionParser.parseLine("marker 1 1 2 2")
        XCTAssertEqual(marker?.verb, .marker)
        XCTAssertTrue(marker?.isOverlay ?? false)

        let stroke = ActionParser.parseLine("stroke 1 1 2 2 3 3")
        XCTAssertEqual(stroke?.verb, .stroke)
        XCTAssertFalse(stroke?.isOverlay ?? true, "无样式选项的 stroke 不是覆盖层指令")
        XCTAssertEqual(stroke?.points.count, 3)

        let curveStyled = ActionParser.parseLine("curve 1 1 2 2 color=red")
        XCTAssertEqual(curveStyled?.verb, .pen, "带覆盖层样式的 curve 应变成 pen overlay")
        XCTAssertTrue(curveStyled?.isOverlay ?? false)

        let curvePlain = ActionParser.parseLine("curve 1 1 2 2")
        XCTAssertEqual(curvePlain?.verb, .stroke, "无样式 curve 应解析为 stroke")
        XCTAssertFalse(curvePlain?.isOverlay ?? true)
    }

    func testCircleSamplingAndClamping() {
        let circle = ActionParser.parseLine("circle 100 100 50")
        XCTAssertEqual(circle?.verb, .circle)
        XCTAssertFalse(circle?.isOverlay ?? true)
        XCTAssertEqual(circle?.x, 100)
        XCTAssertEqual(circle?.y, 100)
        XCTAssertEqual(circle?.rx, 50)
        XCTAssertEqual(circle?.ry, 50)
        XCTAssertEqual(circle?.points.count, 29, "默认 28 段应采样 29 个点（闭合）")
        XCTAssertEqual(circle?.points.first, ActionPoint(x: 150, y: 100), "起点应在 (cx+r, cy)")
        XCTAssertEqual(circle?.points.last?.x ?? 0, 150, accuracy: 0.0001, "终点应闭合")
        XCTAssertEqual(circle?.points.last?.y ?? 1, 100, accuracy: 0.0001, "终点应闭合")

        let clamped = ActionParser.parseLine("circle 100 100 1 8")
        XCTAssertEqual(clamped?.rx, 2, "半径下限应为 2")
        XCTAssertEqual(clamped?.points.count, 13, "段数下限应为 12 → 13 个点")
        XCTAssertEqual(clamped?.points.first, ActionPoint(x: 102, y: 100))

        let overlayCircle = ActionParser.parseLine("circle 100 100 50 color=amber width=5")
        XCTAssertEqual(overlayCircle?.verb, .pen, "带样式选项的 circle 应变成 pen overlay")
        XCTAssertTrue(overlayCircle?.isOverlay ?? false)
        XCTAssertEqual(overlayCircle?.points.count, 29)
    }

    func testEllipseSamplingAndRotation() {
        let ellipse = ActionParser.parseLine("ellipse 100 100 50 30 0")
        XCTAssertEqual(ellipse?.verb, .ellipse)
        XCTAssertFalse(ellipse?.isOverlay ?? true)
        XCTAssertEqual(ellipse?.rx, 50)
        XCTAssertEqual(ellipse?.ry, 30)
        XCTAssertEqual(ellipse?.points.count, 33, "椭圆应采样 33 个点（32 段闭合）")

        let rotated = ActionParser.parseLine("ellipse 100 100 50 30 90 color=red")
        XCTAssertEqual(rotated?.verb, .pen)
        XCTAssertTrue(rotated?.isOverlay ?? false)
        XCTAssertEqual(rotated?.angle, 90)
        let top = rotated?.points[8]
        XCTAssertEqual(top?.x ?? 0, 70, accuracy: 0.001, "旋转 90° 后 y 半径方向指向左侧")
        XCTAssertEqual(top?.y ?? 0, 100, accuracy: 0.001)
    }

    // MARK: - noop / escalate / clear

    func testNoopEscalateClear() {
        let noop = ActionParser.parseLine("noop")
        XCTAssertEqual(noop?.verb, .noop)
        XCTAssertFalse(noop?.isOverlay ?? true)

        let escalate = ActionParser.parseLine("escalate 画面太复杂 需要人工")
        XCTAssertEqual(escalate?.verb, .escalate)
        XCTAssertEqual(escalate?.text, "画面太复杂 需要人工")

        let clear = ActionParser.parseLine("clear")
        XCTAssertEqual(clear?.verb, .clear)
        XCTAssertTrue(clear?.isOverlay ?? false)
    }

    // MARK: - invalid lines

    func testInvalidLinesReturnNil() {
        let invalid = [
            "",
            "   ",
            "unknown 1 2",
            "click 1",
            "click abc 2",
            "click 12x 20",
            "double_click 1",
            "right_click 1",
            "drag 1 2 3",
            "swipe 1 2 3",
            "scroll 1 2 3",
            "press",
            "press +",
            "say",
            "say \"\"",
            "type",
            "type \"\"",
            "open_app",
            "open_app \"\"",
            "open_url",
            "caption",
            "label 1 2",
            "label a b text",
            "pen 1 1 2",
            "circle 1 1",
            "ellipse 1 1 2",
            "move 1",
            "open_app_x 1 2"
        ]
        for line in invalid {
            XCTAssertNil(ActionParser.parseLine(line), "非法行应返回 nil：\(line)")
        }
    }

    // MARK: - bullets / fences / comments

    func testLeadingBulletsAreStripped() {
        let dash = ActionParser.parseLine("- click 1 2")
        XCTAssertEqual(dash?.verb, .click)
        XCTAssertEqual(dash?.x, 1)

        let star = ActionParser.parseLine("* click 3 4")
        XCTAssertEqual(star?.verb, .click)
        XCTAssertEqual(star?.x, 3)

        let bullet = ActionParser.parseLine("• wait 100")
        XCTAssertEqual(bullet?.verb, .wait)
        XCTAssertEqual(bullet?.ms, 100)

        let numbered = ActionParser.parseLine("1. click 5 6")
        XCTAssertEqual(numbered?.verb, .click)
        XCTAssertEqual(numbered?.y, 6)

        let numberedParen = ActionParser.parseLine("2) drag 1 2 3 4")
        XCTAssertEqual(numberedParen?.verb, .drag)
    }

    func testCodeFencesAndCommentsIgnored() {
        XCTAssertNil(ActionParser.parseLine("```"))
        XCTAssertNil(ActionParser.parseLine("```json"))
        XCTAssertNil(ActionParser.parseLine("```text"))
        XCTAssertNil(ActionParser.parseLine("# click 1 2"))
        XCTAssertNil(ActionParser.parseLine("// click 1 2"))
    }

    // MARK: - instant phrases

    func testMatchInstantStop() {
        for phrase in ["停", "停下", "停一下", "停止操作", "取消", "算了", "stop", "STOP!", " Cancel。 ",
                       "暂停", "结束任务", "halt", "abort", "pause", "end", "别点了", "退出操作"] {
            XCTAssertTrue(ActionParser.matchInstantStop(phrase), "应识别为停止：\(phrase)")
        }
        for phrase in ["", "停止播放", "你好", "opening", "click 1 2"] {
            XCTAssertFalse(ActionParser.matchInstantStop(phrase), "不应识别为停止：\(phrase)")
        }
    }

    func testMatchInstantExit() {
        for phrase in ["退出", "退出悬浮窗", "关闭悬浮窗", "关掉悬浮窗", "退出助手", "关闭助手", "关闭",
                       "exit", "quit", "QUIT!", "closeoverlay", "quitapp"] {
            XCTAssertTrue(ActionParser.matchInstantExit(phrase), "应识别为退出：\(phrase)")
        }
        for phrase in ["", "退出操作", "stop", "你好"] {
            XCTAssertFalse(ActionParser.matchInstantExit(phrase), "不应识别为退出：\(phrase)")
        }
    }

    func testMatchInstantClear() {
        let direct = ActionParser.matchInstantClear("clear")
        XCTAssertEqual(direct?.verb, .clear)
        XCTAssertEqual(direct?.raw, "clear")
        XCTAssertTrue(direct?.isOverlay ?? false)

        for phrase in ["清除画笔", "擦掉", "清除墨迹", "清屏", "把画擦掉", "clear ink", "clear screen", "erase ink",
                       "请帮我擦掉这些", "CLEAR SCREEN"] {
            XCTAssertNotNil(ActionParser.matchInstantClear(phrase), "应识别为清除：\(phrase)")
        }
        XCTAssertNil(ActionParser.matchInstantClear("你好"))
        XCTAssertNil(ActionParser.matchInstantClear("click 1 2"))
        XCTAssertNil(ActionParser.matchInstantClear(""))
    }

    // MARK: - LineActionParser

    func testLineActionParserChunkedFeedAndFlush() {
        var parser = LineActionParser()
        let first = parser.feed("click 10 20\ndou")
        XCTAssertEqual(first.count, 1, "完整行应产出 1 条，半行留在缓冲")
        XCTAssertEqual(first.first?.verb, .click)
        XCTAssertEqual(first.first?.x, 10)
        let batch = parser.feed("ble_click 30 40\nwait 5")
        XCTAssertEqual(batch.count, 1, "拼接后的完整行应产出 1 条")
        XCTAssertEqual(batch.first?.verb, .double_click)
        XCTAssertEqual(batch.first?.x, 30)
        XCTAssertEqual(batch.first?.y, 40)

        let flushed = parser.flush()
        XCTAssertEqual(flushed.count, 1, "flush 应产出剩余半行")
        XCTAssertEqual(flushed.first?.verb, .wait)
        XCTAssertEqual(flushed.first?.ms, 5)

        XCTAssertTrue(parser.flush().isEmpty, "flush 后缓冲应为空")
    }

    func testLineActionParserSkipsBlankAndCommentLines() {
        var parser = LineActionParser()
        let out = parser.feed("```json\n# note\n\nclick 1 2\n```\n")
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out.first?.verb, .click)
        XCTAssertTrue(parser.flush().isEmpty)
    }
}
