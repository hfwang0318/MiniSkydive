import XCTest
@testable import MiniSkydiveIOS

final class ActionWaitPolicyTests: XCTestCase {

    private func settled(stable: Bool? = true,
                         changed: Bool? = true,
                         waitedMs: Int? = 500,
                         touchDropped: Bool? = nil) -> ActionOutcome {
        ActionOutcome(
            status: .executed,
            detail: "tap",
            settle: ActionSettleFeedback(stable: stable, screenChanged: changed, waitedMs: waitedMs),
            touchMayBeDropped: touchDropped
        )
    }

    private func command(_ verb: ActionCommand.Verb, keys: [String] = []) -> ActionCommand {
        var cmd = ActionCommand(verb: verb, raw: verb.rawValue)
        cmd.keys = keys
        return cmd
    }

    private func decision(_ verb: ActionCommand.Verb,
                          next: ActionCommand? = nil,
                          outcome: ActionOutcome? = nil,
                          success: Bool = true) -> ActionWaitPolicy.Decision {
        ActionWaitPolicy.decision(verb: verb, followedBy: next, outcome: outcome, didSucceed: success)
    }

    // MARK: - 稳定反馈 → 短等待

    func testSettledOutcomesUseShortWaitsForEachAction() {
        let ok = settled()
        XCTAssertEqual(decision(.click, outcome: ok), .init(ms: 120, reason: .settledFast))
        XCTAssertEqual(decision(.click, next: command(.type), outcome: ok), .init(ms: 120, reason: .settledFast))
        XCTAssertEqual(decision(.double_click, outcome: ok), .init(ms: 120, reason: .settledFast))
        XCTAssertEqual(decision(.right_click, outcome: ok), .init(ms: 120, reason: .settledFast))
        XCTAssertEqual(decision(.type, outcome: ok), .init(ms: 100, reason: .settledFast))
        XCTAssertEqual(decision(.type, next: command(.press, keys: ["enter"]), outcome: ok),
                       .init(ms: 80, reason: .settledFast))
        XCTAssertEqual(decision(.type, next: command(.press, keys: ["search"]), outcome: ok),
                       .init(ms: 80, reason: .settledFast))
        XCTAssertEqual(decision(.press, next: command(.press, keys: ["home"]), outcome: ok),
                       .init(ms: 130, reason: .settledFast), "type 后非提交类的 press 不影响 type；press 自身用 130ms")
        XCTAssertEqual(decision(.drag, outcome: ok), .init(ms: 130, reason: .settledFast))
        XCTAssertEqual(decision(.scroll, outcome: ok), .init(ms: 130, reason: .settledFast))
        XCTAssertEqual(decision(.press, outcome: ok), .init(ms: 130, reason: .settledFast))
        XCTAssertEqual(decision(.open_app, outcome: ok), .init(ms: 250, reason: .settledFast))
        XCTAssertEqual(decision(.open_url, outcome: ok), .init(ms: 250, reason: .settledFast))
        XCTAssertEqual(decision(.wait, outcome: ok), .init(ms: 0, reason: .noWait))
    }

    func testSettledWithUnknownScreenChangedStillUsesShortWait() {
        let outcome = settled(stable: true, changed: nil)
        XCTAssertEqual(decision(.click, outcome: outcome), .init(ms: 120, reason: .settledFast))
    }

    // MARK: - 保守回退到旧等待

    func testNoSettleOrNilOutcomeFallsBackToLegacyWaits() {
        let noSettle = ActionOutcome(status: .executed, detail: "tap")
        for outcome in [noSettle, nil] as [ActionOutcome?] {
            let reason: ActionWaitPolicy.Reason = outcome == nil ? .legacyNoOutcome : .legacyNoSettle
            XCTAssertEqual(decision(.click, outcome: outcome), .init(ms: 320, reason: reason))
            XCTAssertEqual(decision(.click, next: command(.type), outcome: outcome),
                           .init(ms: 300, reason: reason))
            XCTAssertEqual(decision(.type, outcome: outcome), .init(ms: 240, reason: reason))
            XCTAssertEqual(decision(.type, next: command(.press, keys: ["enter"]), outcome: outcome),
                           .init(ms: 160, reason: reason))
            XCTAssertEqual(decision(.drag, outcome: outcome), .init(ms: 420, reason: reason))
            XCTAssertEqual(decision(.scroll, outcome: outcome), .init(ms: 420, reason: reason))
            XCTAssertEqual(decision(.press, outcome: outcome), .init(ms: 420, reason: reason))
            XCTAssertEqual(decision(.open_app, outcome: outcome), .init(ms: 1300, reason: reason))
            XCTAssertEqual(decision(.open_url, outcome: outcome), .init(ms: 1300, reason: reason))
        }
    }

    func testUnstableSettleFallsBackToLegacyWaits() {
        let unstable = settled(stable: false, changed: true, waitedMs: 2000)
        XCTAssertEqual(decision(.click, outcome: unstable), .init(ms: 320, reason: .legacyUnstable))
        XCTAssertEqual(decision(.open_app, outcome: unstable), .init(ms: 1300, reason: .legacyUnstable))
    }

    func testSkippedSettleFallsBackToLegacyWaits() {
        let skipped = ActionOutcome(status: .executed,
                                    detail: "launch",
                                    settle: ActionSettleFeedback(skippedReason: "screen captures are slow"))
        XCTAssertEqual(decision(.open_app, outcome: skipped), .init(ms: 1300, reason: .legacySettleSkipped))
    }

    func testNoScreenChangeAddsGraceToLegacyWait() {
        let noChange = settled(stable: true, changed: false, waitedMs: 734)
        XCTAssertEqual(decision(.click, outcome: noChange), .init(ms: 520, reason: .legacyNoScreenChange))
        XCTAssertEqual(decision(.click, next: command(.type), outcome: noChange),
                       .init(ms: 500, reason: .legacyNoScreenChange))
        XCTAssertEqual(decision(.type, outcome: noChange), .init(ms: 440, reason: .legacyNoScreenChange))
        XCTAssertEqual(decision(.type, next: command(.press, keys: ["enter"]), outcome: noChange),
                       .init(ms: 360, reason: .legacyNoScreenChange))
        XCTAssertEqual(decision(.scroll, outcome: noChange), .init(ms: 620, reason: .legacyNoScreenChange))
        XCTAssertEqual(decision(.open_url, outcome: noChange), .init(ms: 1500, reason: .legacyNoScreenChange))
        XCTAssertFalse(decision(.click, outcome: noChange).isFastPath)
    }

    func testTouchMayBeDroppedFallsBackToLegacy() {
        let dropped = settled(stable: true, changed: true, touchDropped: true)
        XCTAssertEqual(decision(.click, outcome: dropped), .init(ms: 320, reason: .legacyTouchDropped))
    }

    func testFailedExecutionOrExceptionUsesLegacyWait() {
        let ok = settled()
        XCTAssertEqual(decision(.click, outcome: ok, success: false), .init(ms: 320, reason: .legacyNotExecuted))
    }

    // MARK: - partial 预执行等待

    func testPartialWaitUsesSettleFeedbackOrKeepsLegacy250ms() {
        XCTAssertEqual(ActionWaitPolicy.partialDecision(outcome: settled()),
                       .init(ms: 120, reason: .settledFast))
        XCTAssertEqual(ActionWaitPolicy.partialDecision(outcome: nil),
                       .init(ms: 250, reason: .legacyNotExecuted))
        XCTAssertEqual(ActionWaitPolicy.partialDecision(outcome: ActionOutcome(status: .executed, detail: "ok")),
                       .init(ms: 250, reason: .legacyNoSettle))
        XCTAssertEqual(ActionWaitPolicy.partialDecision(outcome: settled(stable: false)),
                       .init(ms: 250, reason: .legacyUnstable))
        XCTAssertEqual(ActionWaitPolicy.partialDecision(outcome: settled(changed: false)),
                       .init(ms: 250, reason: .legacyNoScreenChange))
    }
}
