import Foundation

struct ScreenSnapshot: Equatable, Sendable {
    let jpegData: Data
    let pixelWidth: Int       // 截图 JPEG 的像素宽
    let pixelHeight: Int
    let scale: Double         // 每 point 多少像素（iCTRL screenshot 响应里的 scale，默认 2）
    let sequence: Int
    /// 解码完成后生成快照的时刻。
    let capturedAt: Date
    /// 截图 RPC 返回（尚未解码）的时刻；用于拆分截图 RPC 耗时与解码耗时（测试替身可为 nil）。
    let rpcCompletedAt: Date?

    init(jpegData: Data,
         pixelWidth: Int,
         pixelHeight: Int,
         scale: Double = 2,
         sequence: Int = 0,
         capturedAt: Date = Date(),
         rpcCompletedAt: Date? = nil) {
        self.jpegData = jpegData
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.scale = scale
        self.sequence = sequence
        self.capturedAt = capturedAt
        self.rpcCompletedAt = rpcCompletedAt
    }

    var pointWidth: Double { Double(pixelWidth) / scale }
    var pointHeight: Double { Double(pixelHeight) / scale }
}
