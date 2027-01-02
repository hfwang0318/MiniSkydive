import CoreGraphics

public enum FloatingBarPlacement {
    /// Restore on the display with the most overlap; fall back when that display is gone.
    public static func origin(
        for savedOrigin: CGPoint?, size: CGSize, primary: CGRect, displays: [CGRect], anchorSize: CGSize? = nil
    ) -> CGPoint {
        guard let savedOrigin, savedOrigin.x.isFinite, savedOrigin.y.isFinite else {
            return defaultOrigin(size: size, in: primary)
        }
        let bar = CGRect(origin: savedOrigin, size: anchorSize ?? size)
        let display = displays.compactMap { bounds -> (bounds: CGRect, area: CGFloat)? in
            let overlap = bounds.intersection(bar)
            guard !overlap.isNull, !overlap.isEmpty else { return nil }
            return (bounds, overlap.width * overlap.height)
        }.max { $0.area < $1.area }?.bounds
        guard let display else { return defaultOrigin(size: size, in: primary) }

        return CGPoint(
            x: min(max(savedOrigin.x, display.minX), max(display.minX, display.maxX - size.width)),
            y: min(max(savedOrigin.y, display.minY), max(display.minY, display.maxY - size.height))
        )
    }

    private static func defaultOrigin(size: CGSize, in display: CGRect) -> CGPoint {
        CGPoint(x: max(display.minX, display.midX - size.width / 2), y: display.minY + 18)
    }
}
