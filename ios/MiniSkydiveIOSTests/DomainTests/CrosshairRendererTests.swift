import XCTest
import UIKit
@testable import MiniSkydiveIOS

@MainActor
final class CrosshairRendererTests: XCTestCase {

    func testDrawCrosshairReturnsDecodableJPEG() {
        let jpeg = TestImage.jpeg(width: 60, height: 80, color: .systemBlue)
        let input = ScreenSnapshot(jpegData: jpeg, pixelWidth: 60, pixelHeight: 80, scale: 2, sequence: 7,
                                   capturedAt: Date(timeIntervalSince1970: 1234))
        let output = CrosshairRenderer.drawCrosshair(on: input, x: 20, y: 30)

        XCTAssertNotEqual(output.jpegData, jpeg, "重编码后的数据不应与输入相同")
        XCTAssertEqual(output.pixelWidth, 60)
        XCTAssertEqual(output.pixelHeight, 80)
        XCTAssertEqual(output.scale, 2)
        XCTAssertEqual(output.sequence, 7)
        XCTAssertEqual(output.capturedAt, input.capturedAt)

        let decoded = UIImage(data: output.jpegData)
        XCTAssertNotNil(decoded, "输出的 jpegData 应能被 UIImage 解码")
        XCTAssertEqual(decoded?.size.width ?? 0, 60, accuracy: 1)
        XCTAssertEqual(decoded?.size.height ?? 0, 80, accuracy: 1)
    }

    func testDrawCrosshairWithOutOfBoundsPointStillReturnsValidJPEG() {
        let jpeg = TestImage.jpeg(width: 40, height: 40)
        let input = ScreenSnapshot(jpegData: jpeg, pixelWidth: 40, pixelHeight: 40, scale: 2, sequence: 3)
        let output = CrosshairRenderer.drawCrosshair(on: input, x: 500, y: -100)
        XCTAssertNotNil(UIImage(data: output.jpegData), "越界坐标不应导致解码失败")
        XCTAssertEqual(output.sequence, 3)
    }

    func testInvalidJPEGDataReturnsInputUnchanged() {
        let garbage = Data([0x00, 0x01, 0x02, 0x03])
        let input = ScreenSnapshot(jpegData: garbage, pixelWidth: 10, pixelHeight: 10, scale: 2, sequence: 9,
                                   capturedAt: Date(timeIntervalSince1970: 55))
        let output = CrosshairRenderer.drawCrosshair(on: input, x: 5, y: 5)
        XCTAssertEqual(output, input, "解码失败时应原样返回输入")
    }
}
