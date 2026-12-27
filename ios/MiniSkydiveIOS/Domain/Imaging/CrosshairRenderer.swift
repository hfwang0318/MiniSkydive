import Foundation
import CoreGraphics
import ImageIO

enum CrosshairRenderer {
    /// 在 JPEG 截图上 (x, y) 像素坐标处画红色十字（线宽/半径按图宽自适应），返回新的 ScreenSnapshot（jpegData 已重编码，sequence/scale 等不变）。
    /// 解码/绘制失败时原样返回输入，不抛错。
    static func drawCrosshair(on snapshot: ScreenSnapshot, x: Double, y: Double) -> ScreenSnapshot {
        let data = snapshot.jpegData as CFData
        guard let source = CGImageSourceCreateWithData(data, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return snapshot
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return snapshot }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data: nil,
                                  width: width,
                                  height: height,
                                  bitsPerComponent: 8,
                                  bytesPerRow: 0,
                                  space: colorSpace,
                                  bitmapInfo: bitmapInfo) else {
            return snapshot
        }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.draw(image, in: rect)

        // CGContext 原点在左下角，而截图坐标 (x, y) 原点在左上角
        let cx = CGFloat(x)
        let cy = CGFloat(height) - CGFloat(y)
        let radius = max(18.0, CGFloat(width) * 0.028)
        let lineWidth = max(3.0, CGFloat(width) * 0.006)

        // 白色描边打底，再画红色十字，保证深浅背景都清晰
        ctx.setLineCap(.round)
        ctx.setLineWidth(lineWidth + max(2.0, lineWidth * 0.6))
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
        strokeCrosshair(ctx, cx: cx, cy: cy, radius: radius)

        ctx.setLineWidth(lineWidth)
        ctx.setStrokeColor(CGColor(red: 1, green: 0.15, blue: 0.15, alpha: 0.95))
        strokeCrosshair(ctx, cx: cx, cy: cy, radius: radius)
        ctx.strokeEllipse(in: CGRect(x: cx - radius * 0.38, y: cy - radius * 0.38,
                                     width: radius * 0.76, height: radius * 0.76))

        guard let output = ctx.makeImage() else { return snapshot }
        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, "public.jpeg" as CFString, 1, nil) else {
            return snapshot
        }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
        CGImageDestinationAddImage(dest, output, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return snapshot }

        return ScreenSnapshot(jpegData: outData as Data,
                              pixelWidth: snapshot.pixelWidth,
                              pixelHeight: snapshot.pixelHeight,
                              scale: snapshot.scale,
                              sequence: snapshot.sequence,
                              capturedAt: snapshot.capturedAt)
    }

    private static func strokeCrosshair(_ ctx: CGContext, cx: CGFloat, cy: CGFloat, radius: CGFloat) {
        ctx.beginPath()
        ctx.move(to: CGPoint(x: cx - radius, y: cy))
        ctx.addLine(to: CGPoint(x: cx + radius, y: cy))
        ctx.move(to: CGPoint(x: cx, y: cy - radius))
        ctx.addLine(to: CGPoint(x: cx, y: cy + radius))
        ctx.strokePath()
    }
}
