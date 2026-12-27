import Foundation

/// iCTRL 服务自动拉起服务（纯逻辑，不依赖 UIKit）。
///
/// 流程：
/// 1. 探测 `GET /whoami`（由注入的 `ICTRLServiceProbing` 完成）；可达则直接返回 `.ready(..., launched: false)`；
/// 2. 不可达且允许拉起：先确认 `ictrl://` 链接可打开（未安装 → `.notInstalled`），
///    再打开 `ictrl://start?callback=miniskydive://ictrl`（由注入的 `ICTRLURLOpening` 在前台执行）；
/// 3. 轮询探测直到就绪（`.ready(..., launched: true)`）或超过 `readyTimeout`（`.timedOut`）。
///
/// 语音球开启语音前调用本服务；App 启动 / 回前台只做 `/whoami` 探测，不会自动拉起。
/// 等待期间若调用方 Task 被取消（用户再次点击语音球关闭），立即停止轮询并返回 `.notAttempted`。
/// 时间与休眠可注入（`sleeper` / `now`），单元测试无需真实等待。
/// 备注：`ictrl://` 由侧载的 iCTRLUITests runner 注册；`callback` 让 runner 拉起后跳回 MiniSkydive
/// （`miniskydive://ictrl`，见 Info.plist 的 `CFBundleURLTypes`），App 在 `onOpenURL` 中刷新状态。
@MainActor
final class ICTRLServiceLauncher: ICTRLServiceLaunching {

    struct Configuration: Equatable, Sendable {
        /// `ictrl://start` 深链，带回调把控制权交还本 App。
        var launchURL: URL
        /// 每次轮询 `/whoami` 的间隔（秒）。
        var pollInterval: TimeInterval
        /// 打开链接后等待服务就绪的总超时（秒）。
        var readyTimeout: TimeInterval

        init(launchURL: URL = URL(string: "ictrl://start?callback=miniskydive://ictrl")!,
             pollInterval: TimeInterval = 0.5,
             readyTimeout: TimeInterval = 12) {
            self.launchURL = launchURL
            self.pollInterval = pollInterval
            self.readyTimeout = readyTimeout
        }

        static let `default` = Configuration()
    }

    typealias Sleeper = @Sendable (TimeInterval) async -> Void
    typealias Now = @Sendable () -> Date

    private let probe: ICTRLServiceProbing
    private let opener: ICTRLURLOpening
    let configuration: Configuration
    private let sleeper: Sleeper
    private let now: Now

    /// 进行中的拉起会话（single-flight）：并发调用共享同一次拉起与结果；
    /// 单个调用方取消只让它立即拿到 `.notAttempted`，最后一个未取消的等待者离开时才中止共享拉起。
    private final class LaunchSession {
        let lock = NSLock()
        var outcome: ICTRLLaunchOutcome?
        var task: Task<Void, Never>?
        var activeWaiters: Set<UUID> = []
        var cancelledWaiters: Set<UUID> = []
    }
    private var activeSession: LaunchSession?

    private(set) var isLaunching: Bool = false {
        didSet {
            if oldValue != isLaunching {
                onLaunchingChanged?(isLaunching)
            }
        }
    }

    var onLaunchingChanged: ((Bool) -> Void)?

    init(probe: ICTRLServiceProbing,
         opener: ICTRLURLOpening,
         configuration: Configuration = .default,
         sleeper: @escaping Sleeper = { interval in
             let clamped = max(0, interval)
             guard clamped > 0 else { return }
             try? await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000_000))
         },
         now: @escaping Now = { Date() }) {
        self.probe = probe
        self.opener = opener
        self.configuration = configuration
        self.sleeper = sleeper
        self.now = now
    }

    // MARK: - ICTRLServiceLaunching

    func ensureRunning(baseURL: String, autoLaunch: Bool) async -> ICTRLLaunchOutcome {
        let initial = await probe.probeICTRL(baseURL: baseURL)
        if !Self.isNotRunning(initial) {
            return .ready(initial, launched: false)
        }
        if Task.isCancelled {
            return .notAttempted(initial)
        }
        guard autoLaunch else {
            return .notAttempted(initial)
        }

        // 已有拉起在途：加入并共享同一次结果（不重复打开 ictrl://start，也不再误报未就绪）。
        if let session = joinableSession() {
            return await waitForSession(session, fallback: initial)
        }

        guard opener.canOpen(url: configuration.launchURL) else {
            return .failed(initial, .notInstalled)
        }

        let session = LaunchSession()
        session.task = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.performLaunch(baseURL: baseURL, initial: initial)
            self.finishSession(session, outcome: outcome)
        }
        activeSession = session
        return await waitForSession(session, fallback: initial)
    }

    /// 可加入的共享拉起会话（仍有未取消等待者且尚未出结果）；已废弃的会话不再复用。
    private func joinableSession() -> LaunchSession? {
        guard let session = activeSession else { return nil }
        session.lock.lock()
        let hasLiveWaiter = !session.activeWaiters.subtracting(session.cancelledWaiters).isEmpty
        let inFlight = session.outcome == nil
        if !inFlight || !hasLiveWaiter {
            // 没有活跃等待者（例如最后一个等待者已取消）：取消旧任务，准备新建会话。
            if inFlight { session.task?.cancel() }
            activeSession = nil
        }
        session.lock.unlock()
        return activeSession
    }

    /// 等待共享拉起会话的结果；调用方取消时立即返回 `.notAttempted`，不影响其它等待者；
    /// 仅当所有等待者都取消时同步取消共享拉起任务（避免已取消的调用方触发更多启动/等待状态）。
    private func waitForSession(_ session: LaunchSession, fallback: ICTRLConnectionStatus) async -> ICTRLLaunchOutcome {
        let waiterID = UUID()
        session.lock.lock()
        session.activeWaiters.insert(waiterID)
        session.lock.unlock()

        return await withTaskCancellationHandler(operation: {
            defer { removeWaiter(waiterID, in: session) }
            while true {
                session.lock.lock()
                if let outcome = session.outcome {
                    session.lock.unlock()
                    return outcome
                }
                let cancelled = session.cancelledWaiters.contains(waiterID)
                session.lock.unlock()
                if cancelled || Task.isCancelled {
                    Self.cancelWaiter(waiterID, in: session)
                    return .notAttempted(fallback)
                }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }, onCancel: {
            Self.cancelWaiter(waiterID, in: session)
        })
    }

    nonisolated private static func cancelWaiter(_ waiterID: UUID, in session: LaunchSession) {
        session.lock.lock()
        defer { session.lock.unlock() }
        session.cancelledWaiters.insert(waiterID)
        let liveWaiters = session.activeWaiters.subtracting(session.cancelledWaiters)
        if liveWaiters.isEmpty, session.outcome == nil {
            session.task?.cancel()
        }
    }

    private func removeWaiter(_ waiterID: UUID, in session: LaunchSession) {
        session.lock.lock()
        session.activeWaiters.remove(waiterID)
        session.cancelledWaiters.remove(waiterID)
        let liveWaiters = session.activeWaiters.subtracting(session.cancelledWaiters)
        if liveWaiters.isEmpty, session.outcome == nil {
            session.task?.cancel()
        }
        session.lock.unlock()
    }

    private func finishSession(_ session: LaunchSession, outcome: ICTRLLaunchOutcome) {
        session.lock.lock()
        session.outcome = outcome
        session.lock.unlock()
        if activeSession === session {
            activeSession = nil
        }
    }

    private func performLaunch(baseURL: String, initial: ICTRLConnectionStatus) async -> ICTRLLaunchOutcome {
        if Task.isCancelled {
            return .notAttempted(initial)
        }
        let opened = await opener.open(url: configuration.launchURL)
        if Task.isCancelled {
            return .notAttempted(initial)
        }
        guard opened else {
            return .failed(initial, .launchFailed("系统未能打开 iCTRL 启动链接"))
        }

        isLaunching = true
        defer { isLaunching = false }

        let timeout = max(0, configuration.readyTimeout)
        let interval = max(0, configuration.pollInterval)
        let deadline = now().addingTimeInterval(timeout)

        // 立即快查一次：若 runner 已经就绪（或正快速启动）无需等待一个轮询间隔。
        var latest = await probe.probeICTRL(baseURL: baseURL)
        if Task.isCancelled {
            return .notAttempted(latest)
        }
        if !Self.isNotRunning(latest) {
            return .ready(latest, launched: true)
        }

        while true {
            let remaining = deadline.timeIntervalSince(now())
            guard remaining > 0 else {
                return .failed(latest, .timedOut)
            }
            await sleeper(min(interval, remaining))
            if Task.isCancelled {
                return .notAttempted(latest)
            }
            latest = await probe.probeICTRL(baseURL: baseURL)
            if Task.isCancelled {
                return .notAttempted(latest)
            }
            if !Self.isNotRunning(latest) {
                return .ready(latest, launched: true)
            }
            if now() >= deadline {
                return .failed(latest, .timedOut)
            }
        }
    }

    private static func isNotRunning(_ status: ICTRLConnectionStatus) -> Bool {
        if case .runnerNotRunning = status { return true }
        return false
    }
}
