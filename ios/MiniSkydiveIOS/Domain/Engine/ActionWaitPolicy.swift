import Foundation

/// 动作 RPC 返回后、下一轮抓帧前的等待策略。
///
/// 旧实现对所有动作使用固定等待（click 320ms / type 240ms / drag·scroll·press 420ms /
/// open_app·open_url 1300ms）。iCTRL 的 `tap`/`type`/`swipe`/`open_url`/`launch_app` 自身
/// 已经等待画面稳定并返回 `settle:{stable, screen_changed, waited_ms}`：当 `stable == true`
/// 且画面确有变化时，额外等待可大幅缩短；否则保守回退到旧值（不回退到更短）。
///
/// 顺序不变：动作 RPC 返回 → 按本策略 sleep → 下一轮循环开头再发起新的 screenshot RPC，
/// 保证动作后截图永远在动作完成之后（不抢跑、不并行）。
enum ActionWaitPolicy {
    /// 总开关：如需回滚到旧固定等待，把这里改为 false（所有分支立即走 legacy 值）。
    static let adaptiveEnabled = true

    // 旧固定等待（毫秒）
    static let legacyClick = 320
    static let legacyClickBeforeType = 300
    static let legacyType = 240
    static let legacyTypeBeforeSubmit = 160
    static let legacyDragScrollPress = 420
    static let legacyLaunch = 1300
    static let legacyPartial = 250

    // 自适应短等待（毫秒）
    static let fastClick = 120
    static let fastClickBeforeType = 120
    static let fastType = 100
    static let fastTypeBeforeSubmit = 80
    static let fastDragScrollPress = 130
    static let fastLaunch = 250
    static let fastPartial = 120

    /// screen_changed == false 时在旧安全等待上额外增加的宽限，给晚响应页面留机会。
    static let noChangeGrace = 200

    enum Reason: String, Equatable, Sendable {
        case noWait
        case settledFast = "settled_fast"
        case legacyAdaptiveDisabled = "legacy_adaptive_disabled"
        case legacyNoOutcome = "legacy_no_outcome"
        case legacyNotExecuted = "legacy_not_executed"
        case legacyNoSettle = "legacy_no_settle"
        case legacySettleSkipped = "legacy_settle_skipped"
        case legacyUnstable = "legacy_unstable"
        case legacyTouchDropped = "legacy_touch_dropped"
        case legacyNoScreenChange = "legacy_no_screen_change"
    }

    struct Decision: Equatable, Sendable {
        let ms: Int
        let reason: Reason
        var isFastPath: Bool { reason == .settledFast }
    }

    /// 动作执行成功后的等待决策。
    /// - Parameters:
    ///   - verb: 刚执行成功的动作
    ///   - next: 同轮紧随其后的指令（用于 click→type、type→press enter 的旧特殊值）
    ///   - outcome: 执行桥返回的 ActionOutcome；nil 表示异常/无结果
    ///   - didSucceed: 动作是否真的执行成功（非 executed 一律走旧安全等待）
    static func decision(verb: ActionCommand.Verb,
                         followedBy next: ActionCommand?,
                         outcome: ActionOutcome?,
                         didSucceed: Bool) -> Decision {
        let isClickBeforeType = next?.verb == .type
        let isTypeBeforeSubmit: Bool = {
            guard verb == .type, let next, next.verb == .press else { return false }
            return next.keys.contains(where: { $0 == "enter" || $0 == "return" || $0 == "search" })
        }()

        func legacyMs() -> Int {
            switch verb {
            case .click, .double_click, .right_click:
                return isClickBeforeType ? legacyClickBeforeType : legacyClick
            case .type:
                return isTypeBeforeSubmit ? legacyTypeBeforeSubmit : legacyType
            case .drag, .scroll, .press:
                return legacyDragScrollPress
            case .open_app, .open_url:
                return legacyLaunch
            case .wait:
                return 0
            default:
                return legacyDragScrollPress
            }
        }

        func fastMs() -> Int {
            switch verb {
            case .click, .double_click, .right_click:
                return isClickBeforeType ? fastClickBeforeType : fastClick
            case .type:
                return isTypeBeforeSubmit ? fastTypeBeforeSubmit : fastType
            case .drag, .scroll, .press:
                return fastDragScrollPress
            case .open_app, .open_url:
                return fastLaunch
            case .wait:
                return 0
            default:
                return fastDragScrollPress
            }
        }

        if verb == .wait {
            return Decision(ms: 0, reason: .noWait)
        }
        guard adaptiveEnabled else {
            return Decision(ms: legacyMs(), reason: .legacyAdaptiveDisabled)
        }
        guard didSucceed else {
            return Decision(ms: legacyMs(), reason: .legacyNotExecuted)
        }
        guard let outcome else {
            return Decision(ms: legacyMs(), reason: .legacyNoOutcome)
        }
        guard let settle = outcome.settle, !settle.isEmpty else {
            return Decision(ms: legacyMs(), reason: .legacyNoSettle)
        }
        if outcome.touchMayBeDropped == true {
            return Decision(ms: legacyMs(), reason: .legacyTouchDropped)
        }
        if settle.screenChanged == false {
            return Decision(ms: legacyMs() + noChangeGrace, reason: .legacyNoScreenChange)
        }
        if settle.stable == false {
            return Decision(ms: legacyMs(), reason: .legacyUnstable)
        }
        guard settle.stable == true else {
            // 例如 launch_app 的 settle:{skipped:"..."}：没有稳定结论 → 回退旧等待
            return Decision(ms: legacyMs(), reason: .legacySettleSkipped)
        }
        return Decision(ms: fastMs(), reason: .settledFast)
    }

    /// partial 语音试探动作执行成功后的等待：有稳定反馈可缩短，否则保持 250ms。
    static func partialDecision(outcome: ActionOutcome?) -> Decision {
        guard adaptiveEnabled else {
            return Decision(ms: legacyPartial, reason: .legacyAdaptiveDisabled)
        }
        guard let outcome, outcome.status == .executed else {
            return Decision(ms: legacyPartial, reason: .legacyNotExecuted)
        }
        guard let settle = outcome.settle, !settle.isEmpty else {
            return Decision(ms: legacyPartial, reason: .legacyNoSettle)
        }
        if outcome.touchMayBeDropped == true {
            return Decision(ms: legacyPartial, reason: .legacyTouchDropped)
        }
        if settle.screenChanged == false {
            return Decision(ms: legacyPartial, reason: .legacyNoScreenChange)
        }
        if settle.stable == false {
            return Decision(ms: legacyPartial, reason: .legacyUnstable)
        }
        guard settle.stable == true else {
            return Decision(ms: legacyPartial, reason: .legacySettleSkipped)
        }
        return Decision(ms: fastPartial, reason: .settledFast)
    }
}
