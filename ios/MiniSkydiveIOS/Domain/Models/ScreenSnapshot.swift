import Foundation

struct ScreenSnapshot: Equatable, Sendable {
    let jpegData: Data
    let pixelWidth: Int       // 截图 JPEG 的像素宽
    let pixelHeight: Int
    let scale: Double         // 每 point 多少像素（iCTRL screenshot 响应里的 scale，默认 2）
    let sequence: Int
    let capturedAt: Date

    init(jpegData: Data,
         pixelWidth: Int,
         pixelHeight: Int,
         scale: Double = 2,
         sequence: Int = 0,
         capturedAt: Date = Date()) {
        self.jpegData = jpegData
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.scale = scale
        self.sequence = sequence
        self.capturedAt = capturedAt
    }

    var pointWidth: Double { Double(pixelWidth) / scale }
    var pointHeight: Double { Double(pixelHeight) / scale }
}
