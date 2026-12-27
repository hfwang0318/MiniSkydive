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
    private var ensureInFlight = false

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
        guard !ensureInFlight else {
            return .notAttempted(initial)
        }
        guard opener.canOpen(url: configuration.launchURL) else {
            return .failed(initial, .notInstalled)
        }

        ensureInFlight = true
        defer { ensureInFlight = false }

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
