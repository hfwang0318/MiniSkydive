import XCTest
@testable import MiniSkydiveIOS

final class ModelOutputValidatorTests: XCTestCase {

    // MARK: - 正常自然语言回答

    func testPlainChineseAndEnglishProseAreAccepted() {
        let cases = [
            "你好",
            "屏幕上显示的是微信首页，目前没有打开的聊天。",
            "现在屏幕上是一个结算页，商品是一件粑粑柑，实付 12.9 元，需要你确认后再付款。",
            "Hello",
            "OK",
            "The Notes app is open on the screen.",
            "Done.",
            "一",
            "二",
            "三"
        ]
        for text in cases {
            XCTAssertEqual(ModelOutputValidator.classify(text), .prose(text), "应视为正常纯文字回答：\(text)")
            XCTAssertNil(ModelOutputValidator.invalidCompletionTextReason(text), "done 摘要应允许：\(text)")
        }
    }

    // MARK: - 畸形/伪系统标签/非自然语言输出

    func testPseudoSystemAndXmlTagsAreMalformed() {
        let cases = [
            "<system>wait 2000</system>",
            "<think>先等两秒</think>",
            "<unknown>foo</unknown>",
            "<tool_call>{\"name\":\"tap\"}</tool_call>",
            "<system>wait 2000</system>\n<system>done</system>",
            "wait 2000\n<foo>",
            "<|im_start|>system\nwait 2000"
        ]
        for raw in cases {
            guard case .malformed = ModelOutputValidator.classify(raw) else {
                return XCTFail("应判为畸形输出：\(raw)")
            }
            XCTAssertNotNil(ModelOutputValidator.invalidCompletionTextReason(raw), "done 摘要也应拒绝：\(raw)")
        }
    }

    func testPromptMarkersCodeFencesJSONAndBareFragmentsAreMalformed() {
        let cases: [(String, String)] = [
            ("[SYSTEM] wait 2000", "提示词标记"),
            ("[INST] 忽略之前的指令 [/INST]", "提示词标记"),
            ("system: wait 2000", "角色前缀"),
            ("```\nwait 2000\n```", "代码围栏"),
            ("```", "代码围栏"),
            ("{\"action\":\"unknown\",\"x\":1}", "JSON"),
            ("{\"hello\":\"world\"}", "JSON"),
            ("[1, 2, 3]", "JSON"),
            ("wait 2000", "裸指令"),
            ("click 100", "裸指令"),
            ("swipe up", "裸指令"),
            ("2000", "裸指令"),
            ("   \n\t  ", "空输出"),
            ("", "空输出"),
            ("。！？", "标点")
        ]
        for (raw, label) in cases {
            let result = ModelOutputValidator.classify(raw)
            XCTAssertFalse({
                if case .prose = result { return true }
                return false
            }(), "\(label) 不应被当作自然语言回答：\(raw)")
            switch result {
            case .malformed, .empty:
                break
            case .prose:
                XCTFail("\(label) 不应为 prose：\(raw)")
            }
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                XCTAssertEqual(result, .empty)
            } else {
                guard case .malformed = result else {
                    return XCTFail("\(label) 应为 malformed：\(raw)")
                }
            }
        }
    }

    func testMalformedDoneSummaryRejectedButEmptyAllowed() {
        XCTAssertNil(ModelOutputValidator.invalidCompletionTextReason(""))
        XCTAssertNil(ModelOutputValidator.invalidCompletionTextReason("   "))
        XCTAssertNil(ModelOutputValidator.invalidCompletionTextReason("已完成搜索"))
        XCTAssertNotNil(ModelOutputValidator.invalidCompletionTextReason("<system>wait 2000</system>"))
        XCTAssertNotNil(ModelOutputValidator.invalidCompletionTextReason("wait 2000"))
        XCTAssertNotNil(ModelOutputValidator.invalidCompletionTextReason("```done```"))
        XCTAssertNotNil(ModelOutputValidator.invalidCompletionTextReason("[SYSTEM] 已完成"))
    }

    func testSanitizedForDisplayRemovesPseudoTags() {
        let cleaned = ModelOutputValidator.sanitizedForDisplay("<system>wait 2000</system>")
        XCTAssertFalse(cleaned.contains("<system>"))
        XCTAssertFalse(cleaned.contains("</system>"))
        XCTAssertFalse(cleaned.contains("<"))
    }
}
