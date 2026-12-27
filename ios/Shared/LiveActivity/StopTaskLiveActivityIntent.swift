import AppIntents
import Foundation

/// 灵动岛「停止任务」按钮与 App 进程之间的信号桥。
///
/// `StopTaskLiveActivityIntent` 遵循 `LiveActivityIntent`：点按后系统在 **App 进程内**（不切到前台、
/// 不离开当前正在操作的 App）执行 `perform()`，因此 App 与 Widget 扩展共享这份静态状态即可：
/// - `NotificationCenter` 负责即时唤醒正在运行的 `AppModel`；
/// - `pendingStop` 标记兜底：万一 App 恰好在重启、`AppModel` 尚未注册观察者时请求先到，
///   `AppModel` 初始化时会消费一次。
enum LiveActivityStopSignal {
    static let notificationName = Notification.Name("ai.miniskydive.ios.liveActivity.stopTask")

    private static let lock = NSLock()
    private static var pendingStop = false

    /// 请求停止当前任务（由灵动岛按钮 intent 调用）。
    static func requestStop() {
        lock.lock()
        pendingStop = true
        lock.unlock()
        NotificationCenter.default.post(name: notificationName, object: nil)
    }

    /// 消费一次待处理的停止请求；没有请求时返回 false（多次消费只生效一次）。
    static func consumePendingStop() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard pendingStop else { return false }
        pendingStop = false
        return true
    }

    /// 清除待处理标记（测试隔离用）。
    static func reset() {
        lock.lock()
        pendingStop = false
        lock.unlock()
    }
}

/// 灵动岛展开态的「停止任务」按钮：在 App 进程内后台执行，点按直接停止当前任务，不把 App 切到前台。
struct StopTaskLiveActivityIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "停止任务" }

    func perform() async throws -> some IntentResult {
        LiveActivityStopSignal.requestStop()
        return .result()
    }
}
