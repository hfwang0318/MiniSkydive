import Foundation

protocol AutomationExecutor: Sendable {
    /// 执行一条非覆盖层动作；不支持的动作返回 .unsupported/.ignored 结果而不是抛错。
    /// 抛错只用于真实失败（未配对、runner 不可达、RPC 错误、超时等 AutomationError）。
    func execute(_ command: ActionCommand, snapshot: ScreenSnapshot?) async throws -> ActionOutcome
}
