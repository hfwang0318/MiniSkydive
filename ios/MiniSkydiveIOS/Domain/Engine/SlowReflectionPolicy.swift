import Foundation

/// 慢校验（SLOW_REFLECT）触发原因：用于策略去重、步骤日志审计与测试断言。
enum SlowReflectionTrigger: String, Equatable, Sendable, CaseIterable {
    /// 连续执行满 6 步（burstSteps >= maxFastBurst）。
    case burstSteps = "burst_steps"
    /// 重复动作被守卫拦截（同坐标/同动作重复、或上一步无变化后的重复）。
    case duplicateAction = "duplicate_action"
    /// 模型给出 done 且本轮有普通 UI 变更，需要截图核验。
    case doneWithUIChange = "done_with_ui_change"
    /// 模型自己输出 `escalate`。
    case escalateCommand = "escalate_command"
}

enum SlowReflectionPolicy {
    /// 根据本轮状态计算触发原因（合并去重，按固定优先级排序，便于日志与测试稳定断言）。
    static func triggers(escalateCommand: Bool,
                         duplicateBlocked: Bool,
                         doneWithUIChange: Bool,
                         burstSteps: Int,
                         maxFastBurst: Int) -> [SlowReflectionTrigger] {
        var out: [SlowReflectionTrigger] = []
        if escalateCommand { out.append(.escalateCommand) }
        if duplicateBlocked { out.append(.duplicateAction) }
        if doneWithUIChange { out.append(.doneWithUIChange) }
        if burstSteps >= maxFastBurst { out.append(.burstSteps) }
        return out
    }

    enum Plan: Equatable, Sendable {
        /// 正常执行一次慢校验（多个触发原因合并为一次调用）。
        case run(triggers: [SlowReflectionTrigger])
        /// 仅由重复动作/无变化触发、且自上次慢校验后没有新的成功 UI 变更：
        /// 不再重复慢校验，直接止损并明确失败（给出清晰原因）。
        case suppressAndStop(reason: String)
    }

    /// - Parameters:
    ///   - triggers: 本次触发原因集合
    ///   - hasRunReflectionBefore: 本任务是否已经执行过慢校验
    ///   - hasNewSuccessfulUIChangeSinceLastReflection: 上次慢校验之后是否又有成功的 UI 动作
    static func plan(triggers: [SlowReflectionTrigger],
                     hasRunReflectionBefore: Bool,
                     hasNewSuccessfulUIChangeSinceLastReflection: Bool) -> Plan {
        guard !triggers.isEmpty else { return .run(triggers: []) }
        let onlyDuplicate = triggers.allSatisfy { $0 == .duplicateAction }
        if onlyDuplicate, hasRunReflectionBefore, !hasNewSuccessfulUIChangeSinceLastReflection {
            return .suppressAndStop(reason: "重复动作且画面自上次慢校验后没有新的成功变化，已停止任务（未执行重复操作）")
        }
        return .run(triggers: triggers)
    }

    /// 步骤日志里的结构化摘要：包含触发原因与慢校验决策（plan 截断，避免单行过长）。
    static func logSummary(triggers: [SlowReflectionTrigger], decision: ReflectionDecision) -> String {
        let triggerText = triggers.map(\.rawValue).joined(separator: ",")
        let plan = decision.nextActionPlan
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let planText = plan.isEmpty ? "-" : String(plan.prefix(160))
        return "[SLOW_REFLECT] trigger=\(triggerText) task_completed=\(decision.taskCompleted) " +
            "should_continue=\(decision.shouldContinue) next_action_plan=\(planText)"
    }

    /// 慢校验请求提示里的触发原因行。
    static func promptTriggerLine(triggers: [SlowReflectionTrigger]) -> String {
        "Trigger: \(triggers.map(\.rawValue).joined(separator: ", "))"
    }
}
