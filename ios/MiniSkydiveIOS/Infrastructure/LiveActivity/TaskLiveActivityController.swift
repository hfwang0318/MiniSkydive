import ActivityKit
import Foundation
import os

/// 基于 ActivityKit 的灵动岛 / 锁屏实时状态控制器。
///
/// - 离开前台时由 `AppModel` 调用 `start(status:)` 请求一条 Live Activity；
/// - 后台期间状态变化调用 `update(status:)` 原地刷新内容；
/// - 回到前台调用 `end()` 立即移除（灵动岛只在 App 退到后台时出现，类似 macOS 端底部悬浮窗）。
///
/// 关键约束：
/// - `Activity.request` 只能在 App 仍处于前台（`inactive` 过渡态）时发起，进入后台后再发会被系统拒绝
///   （`ActivityAuthorizationError.visibility`），因此 App 在 `scenePhase == .inactive` 就开始请求；
/// - 用户关闭了「实时活动」或系统不允许时静默忽略（只在 `lastError` 与日志里留痕），不影响主功能；
/// - 活动更新按调用顺序串行执行，避免并发 `update` 乱序导致灵动岛显示旧状态。
@MainActor
final class TaskLiveActivityController: LiveActivityControlling {

    private static let logger = Logger(subsystem: "ai.miniskydive.ios", category: "LiveActivity")

    private var activity: Activity<TaskActivityAttributes>?
    /// 串行化更新：新更新等待上一次完成后再执行。
    private var updateTask: Task<Void, Never>?
    /// 启动时清理上一次运行残留的活动（App 被强退/挂起后活动可能仍然留在灵动岛）。
    private var cleanupTask: Task<Void, Never>?
    /// 最近一次请求/更新失败原因（仅诊断用，不弹界面横幅）。
    private(set) var lastError: String?

    var isActive: Bool { activity != nil }

    init() {
        let leftover = Activity<TaskActivityAttributes>.activities
        if !leftover.isEmpty {
            Self.logger.info("清理上次残留的实时活动：\(leftover.count) 条")
            cleanupTask = Task {
                for item in leftover {
                    await item.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
    }

    func start(status: LiveActivityStatus) {
        let content = Self.content(from: status)
        if let activity {
            enqueueUpdate(content, for: activity)
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            lastError = "系统已关闭实时活动"
            Self.logger.info("未开始实时活动：系统已关闭实时活动")
            return
        }
        let pendingCleanup = cleanupTask
        cleanupTask = nil
        let attributes = TaskActivityAttributes(startedAt: Date())
        do {
            let requested = try Activity.request(attributes: attributes, content: content, pushType: nil)
            activity = requested
            lastError = nil
            Self.logger.info("已开始实时活动 id=\(requested.id, privacy: .public) phase=\(status.phase.rawValue, privacy: .public)")
            if let pendingCleanup {
                // 残留清理只针对旧活动（按 id），排在新活动之后执行，互不影响。
                Task { _ = await pendingCleanup.value }
            }
        } catch {
            let description = Self.describe(error)
            lastError = description
            Self.logger.error("开始实时活动失败：\(description, privacy: .public)")
        }
    }

    func update(status: LiveActivityStatus) {
        guard let activity else { return }
        enqueueUpdate(Self.content(from: status), for: activity)
    }

    func end() {
        guard let current = activity else { return }
        activity = nil
        let pending = updateTask
        updateTask = nil
        Self.logger.info("结束实时活动 id=\(current.id, privacy: .public)")
        Task {
            _ = await pending?.value
            await current.end(nil, dismissalPolicy: .immediate)
        }
    }

    // MARK: - 内部

    private func enqueueUpdate(_ content: ActivityContent<TaskActivityAttributes.ContentState>, for activity: Activity<TaskActivityAttributes>) {
        let previous = updateTask
        updateTask = Task {
            _ = await previous?.value
            await activity.update(content)
        }
    }

    private static func describe(_ error: Error) -> String {
        if let localized = (error as? LocalizedError)?.errorDescription, !localized.isEmpty {
            return localized
        }
        return error.localizedDescription
    }

    /// 把 Domain 层状态快照映射为 ActivityKit 内容。
    static func content(from status: LiveActivityStatus) -> ActivityContent<TaskActivityAttributes.ContentState> {
        let state = TaskActivityAttributes.ContentState(
            phase: map(status.phase),
            headline: status.headline,
            detail: status.detail,
            goal: status.goal,
            step: status.step,
            canStop: status.canStop,
            updatedAt: Date(),
            audioLevel: status.audioLevel
        )
        return ActivityContent(state: state, staleDate: nil)
    }

    private static func map(_ phase: LiveActivityStatus.Phase) -> TaskActivityAttributes.ContentState.Phase {
        switch phase {
        case .idle: return .idle
        case .listening: return .listening
        case .thinking: return .thinking
        case .acting: return .acting
        case .completed: return .completed
        case .failed: return .failed
        case .stopped: return .stopped
        }
    }
}
