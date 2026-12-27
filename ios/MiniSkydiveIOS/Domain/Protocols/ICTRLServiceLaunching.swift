import Foundation

/// 自动拉起 iCTRL 失败的原因。
enum ICTRLLaunchFailure: Equatable, Sendable {
    /// 未安装 iCTRL（无法打开 `ictrl://` 链接，例如未在 LSApplicationQueriesSchemes 声明或未安装）。
    case notInstalled
    /// 系统拒绝打开 `ictrl://start`。
    case launchFailed(String)
    /// 已打开 `ictrl://start`，但在超时时间内 `/whoami` 仍不可达
    /// （常见原因：未挂载开发者镜像 DDI、设备未解锁或首次启动较慢）。
    case timedOut
}

/// 确保 iCTRL 服务可用的一次性结果。
enum ICTRLLaunchOutcome: Equatable, Sendable {
    /// 可访问（原本就在运行 `launched == false`，或刚被拉起后就绪 `launched == true`）。
    case ready(ICTRLConnectionStatus, launched: Bool)
    /// 不可用：失败原因与最近一次探测状态。
    case failed(ICTRLConnectionStatus, ICTRLLaunchFailure)
    /// 只做了探测、未尝试拉起（自动拉起关闭或调用方要求仅探测）。
    case notAttempted(ICTRLConnectionStatus)

    /// 最近一次连接探测状态。
    var status: ICTRLConnectionStatus {
        switch self {
        case .ready(let status, _), .failed(let status, _), .notAttempted(let status):
            return status
        }
    }

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    var launched: Bool {
        if case .ready(_, let launched) = self { return launched }
        return false
    }

    var failure: ICTRLLaunchFailure? {
        if case .failed(_, let failure) = self { return failure }
        return nil
    }
}

/// 探测 iCTRL 服务是否在运行（生产实现走 `GET /whoami`，测试可注入假实现）。
protocol ICTRLServiceProbing: Sendable {
    func probeICTRL(baseURL: String) async -> ICTRLConnectionStatus
}

/// 打开外部 URL 的能力抽象：生产实现为 `UIApplication.open`，测试注入假实现。
@MainActor
protocol ICTRLURLOpening: AnyObject {
    /// 是否能打开该 URL（对应 `UIApplication.canOpenURL`，需要 Info.plist 声明 scheme）。
    func canOpen(url: URL) -> Bool
    /// 打开 URL；返回系统是否接受（对应 `UIApplication.open` 的完成回调）。
    func open(url: URL) async -> Bool
}

/// iCTRL 服务自动拉起器抽象：探测 → 必要时打开 `ictrl://start` → 轮询 `/whoami` 等待就绪。
@MainActor
protocol ICTRLServiceLaunching: AnyObject {
    /// 是否正处在「已打开 ictrl://start，轮询等待就绪」阶段（UI 据此显示「正在启动 iCTRL…」）。
    var isLaunching: Bool { get }
    /// 拉起阶段开始 / 结束时回调（主线程）。
    var onLaunchingChanged: ((Bool) -> Void)? { get set }
    /// 确保 iCTRL 可用；`autoLaunch == false` 时只探测不拉起。
    func ensureRunning(baseURL: String, autoLaunch: Bool) async -> ICTRLLaunchOutcome
}
