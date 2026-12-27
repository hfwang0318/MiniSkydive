import XCTest
@testable import MiniSkydiveIOS

final class ReflectionDecisionTests: XCTestCase {

    func testPureJSON() {
        let raw = #"{"task_completed": true, "should_continue": false, "next_action_plan": "任务完成"}"#
        let d = ReflectionDecision.parse(raw)
        XCTAssertTrue(d.taskCompleted)
        XCTAssertFalse(d.shouldContinue)
        XCTAssertEqual(d.nextActionPlan, "任务完成")
    }

    func testPureJSONContinue() {
        let raw = #"{"task_completed": false, "should_continue": true, "next_action_plan": "点击搜索按钮"}"#
        let d = ReflectionDecision.parse(raw)
        XCTAssertFalse(d.taskCompleted)
        XCTAssertTrue(d.shouldContinue)
        XCTAssertEqual(d.nextActionPlan, "点击搜索按钮")
    }

    func testFencedJSON() {
        let raw = "```json\n{\"task_completed\": true, \"should_continue\": false, \"next_action_plan\": \"\"}\n```"
        let d = ReflectionDecision.parse(raw)
        XCTAssertTrue(d.taskCompleted)
        XCTAssertFalse(d.shouldContinue)
        XCTAssertEqual(d.nextActionPlan, "")

        let bareFence = "```\n{\"task_completed\": false, \"should_continue\": true, \"next_action_plan\": \"下一步\"}\n```"
        let d2 = ReflectionDecision.parse(bareFence)
        XCTAssertFalse(d2.taskCompleted)
        XCTAssertTrue(d2.shouldContinue)
        XCTAssertEqual(d2.nextActionPlan, "下一步")
    }

    func testSurroundingProse() {
        let raw = "Here is my verification result:\n{\"task_completed\": true, \"should_continue\": false, \"next_action_plan\": \"done\"}\nThanks for watching."
        let d = ReflectionDecision.parse(raw)
        XCTAssertTrue(d.taskCompleted)
        XCTAssertFalse(d.shouldContinue)
        XCTAssertEqual(d.nextActionPlan, "done")
    }

    func testMissingFieldsDefaultToFalseAndEmpty() {
        let onlyCompleted = ReflectionDecision.parse(#"{"task_completed": true}"#)
        XCTAssertTrue(onlyCompleted.taskCompleted)
        XCTAssertFalse(onlyCompleted.shouldContinue)
        XCTAssertEqual(onlyCompleted.nextActionPlan, "")

        let empty = ReflectionDecision.parse("{}")
        XCTAssertFalse(empty.taskCompleted)
        XCTAssertFalse(empty.shouldContinue)
        XCTAssertEqual(empty.nextActionPlan, "")

        let onlyContinue = ReflectionDecision.parse(#"{"should_continue": true, "next_action_plan": "继续"}"#)
        XCTAssertFalse(onlyContinue.taskCompleted)
        XCTAssertTrue(onlyContinue.shouldContinue)
        XCTAssertEqual(onlyContinue.nextActionPlan, "继续")
    }

    func testCompletedTakesPrecedenceOverShouldContinue() {
        let raw = #"{"task_completed": true, "should_continue": true, "next_action_plan": "x"}"#
        let d = ReflectionDecision.parse(raw)
        XCTAssertTrue(d.taskCompleted)
        XCTAssertFalse(d.shouldContinue, "task_completed=true 时 should_continue 应为 false")
        XCTAssertEqual(d.nextActionPlan, "x")
    }

    func testPlanIsTrimmed() {
        let raw = #"{"task_completed": false, "should_continue": true, "next_action_plan": "  next step  "}"#
        XCTAssertEqual(ReflectionDecision.parse(raw).nextActionPlan, "next step")
    }

    func testNonJSONReturnsFallback() {
        for raw in ["", "   ", "not json at all", "{broken json", "null", "[]", "{\"task_completed\": true"] {
            let d = ReflectionDecision.parse(raw)
            XCTAssertFalse(d.taskCompleted, "非 JSON 应返回 fallback：\(raw)")
            XCTAssertFalse(d.shouldContinue, "非 JSON 应返回 fallback：\(raw)")
            XCTAssertEqual(d.nextActionPlan, "", "非 JSON 应返回 fallback：\(raw)")
        }
    }
}
