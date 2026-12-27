import Foundation
import UIKit

/// 生产环境 URL 打开器：通过 `UIApplication.canOpenURL / open` 打开 `ictrl://start`。
///
/// 需要 `Config/Info.plist` 的 `LSApplicationQueriesSchemes` 包含 `ictrl`，否则系统会静默拒绝
/// `canOpenURL` / `open`。仅应在 App 处于前台活跃状态时调用（后台不能弹外部 URL）。
@MainActor
final class SystemICTRLURLOpener: ICTRLURLOpening {
    func canOpen(url: URL) -> Bool {
        UIApplication.shared.canOpenURL(url)
    }

    func open(url: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            UIApplication.shared.open(url, options: [:]) { success in
                continuation.resume(returning: success)
            }
        }
    }
}

/// 把现有 iCTRL 客户端适配为自动拉起服务的探测实现（`connectionStatus` 即 `GET /whoami`）。
final class ICTRLClientProbeAdapter: ICTRLServiceProbing, @unchecked Sendable {
    private let client: ICTRLClientProtocol

    init(client: ICTRLClientProtocol) {
        self.client = client
    }

    func probeICTRL(baseURL: String) async -> ICTRLConnectionStatus {
        await client.connectionStatus(baseURL: baseURL)
    }
}
