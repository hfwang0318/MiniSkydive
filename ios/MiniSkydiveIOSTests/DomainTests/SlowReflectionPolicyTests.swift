import XCTest
@testable import MiniSkydiveIOS

final class SlowReflectionPolicyTests: XCTestCase {

    func testTriggersAreCollectedAndOrderedStably() {
        XCTAssertEqual(
            SlowReflectionPolicy.triggers(escalateCommand: false, duplicateBlocked: false,
                                          doneWithUIChange: false, burstSteps: 5, maxFastBurst: 6),
            []
        )
        XCTAssertEqual(
            SlowReflectionPolicy.triggers(escalateCommand: false, duplicateBlocked: false,
                                          doneWithUIChange: false, burstSteps: 6, maxFastBurst: 6),
            [.burstSteps]
        )
        let all = SlowReflectionPolicy.triggers(
            escalateCommand: true, duplicateBlocked: true, doneWithUIChange: true,
            burstSteps: 6, maxFastBurst: 6
        )
        XCTAssertEqual(all, [.escalateCommand, .duplicateAction, .doneWithUIChange, .burstSteps],
                       "多个原因合并为一次，顺序稳定便于日志断言")
    }

    func testDuplicateTriggerRunsOnceThenSuppressesWhenNoNewUIChange() {
        let first = SlowReflectionPolicy.plan(
            triggers: [.duplicateAction],
            hasRunReflectionBefore: false,
            hasNewSuccessfulUIChangeSinceLastReflection: true
        )
        XCTAssertEqual(first, .run(triggers: [.duplicateAction]))

        let second = SlowReflectionPolicy.plan(
            triggers: [.duplicateAction],
            hasRunReflectionBefore: true,
            hasNewSuccessfulUIChangeSinceLastReflection: false
        )
        guard case .suppressAndStop(let reason) = second else {
            return XCTFail("重复动作且无新 UI 变更应跳过慢校验并止损，实际：\(second)")
        }
        XCTAssertTrue(reason.contains("没有新的成功变化"))
        XCTAssertTrue(reason.contains("已停止任务"))
    }

    func testDuplicateTriggerRunsAgainAfterNewSuccessfulUIChange() {
        let plan = SlowReflectionPolicy.plan(
            triggers: [.duplicateAction],
            hasRunReflectionBefore: true,
            hasNewSuccessfulUIChangeSinceLastReflection: true
        )
        XCTAssertEqual(plan, .run(triggers: [.duplicateAction]))
    }

    func testBurstOrDoneStillRunsReflectionEvenWithoutNewUI() {
        XCTAssertEqual(
            SlowReflectionPolicy.plan(
                triggers: [.burstSteps],
                hasRunReflectionBefore: true,
                hasNewSuccessfulUIChangeSinceLastReflection: false
            ),
            .run(triggers: [.burstSteps])
        )
        XCTAssertEqual(
            SlowReflectionPolicy.plan(
                triggers: [.doneWithUIChange, .burstSteps],
                hasRunReflectionBefore: true,
                hasNewSuccessfulUIChangeSinceLastReflection: true
            ),
            .run(triggers: [.doneWithUIChange, .burstSteps])
        )
        XCTAssertEqual(
            SlowReflectionPolicy.plan(
                triggers: [.duplicateAction, .burstSteps],
                hasRunReflectionBefore: true,
                hasNewSuccessfulUIChangeSinceLastReflection: false
            ),
            .run(triggers: [.duplicateAction, .burstSteps]),
            "合并触发里含 burst，正常跑一次而不是止损"
        )
    }

    func testLogSummaryContainsTriggerAndDecision() {
        let decision = ReflectionDecision(taskCompleted: false, shouldContinue: true, nextActionPlan: "先返回上一页再选规格")
        let summary = SlowReflectionPolicy.logSummary(
            triggers: [.burstSteps, .duplicateAction],
            decision: decision
        )
        XCTAssertTrue(summary.contains("[SLOW_REFLECT]"))
        XCTAssertTrue(summary.contains("trigger=burst_steps,duplicate_action"), "实际：\(summary)")
        XCTAssertTrue(summary.contains("task_completed=false"))
        XCTAssertTrue(summary.contains("should_continue=true"))
        XCTAssertTrue(summary.contains("next_action_plan=先返回上一页再选规格"))
    }

    func testPromptTriggerLineUsesRawValues() {
        let line = SlowReflectionPolicy.promptTriggerLine(triggers: [.doneWithUIChange, .escalateCommand])
        XCTAssertEqual(line, "Trigger: done_with_ui_change, escalate_command")
    }
}
