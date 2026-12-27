import SwiftUI

/// App 全局背景：浅色 / 深色自适应的柔和渐变 + 缓慢漂浮的光斑。
///
/// 光斑用 `TimelineView` 以低频（约 15fps）驱动 `Canvas` 绘制径向渐变，视觉上缓慢呼吸漂移，
/// 但每帧只画 4 个渐变圆，不产生大量视图更新；开启「减弱动态效果」时完全静止。
struct SkydiveBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct OrbSpec {
        let color: Color
        let x: CGFloat
        let y: CGFloat
        let radiusFraction: CGFloat
        let speed: Double
        let phase: Double
        let opacity: Double
    }

    private var orbs: [OrbSpec] {
        let dark = colorScheme == .dark
        return [
            OrbSpec(
                color: SkydiveTheme.Backdrop.orbIndigo,
                x: 0.16, y: 0.14, radiusFraction: 0.66, speed: 0.11, phase: 0.0,
                opacity: dark ? 0.42 : 0.34
            ),
            OrbSpec(
                color: SkydiveTheme.Backdrop.orbCoral,
                x: 0.88, y: 0.30, radiusFraction: 0.56, speed: 0.08, phase: 2.1,
                opacity: dark ? 0.26 : 0.30
            ),
            OrbSpec(
                color: SkydiveTheme.Backdrop.orbAmber,
                x: 0.74, y: 0.86, radiusFraction: 0.60, speed: 0.09, phase: 4.2,
                opacity: dark ? 0.22 : 0.26
            ),
            OrbSpec(
                color: SkydiveTheme.Backdrop.orbSky,
                x: 0.10, y: 0.78, radiusFraction: 0.52, speed: 0.13, phase: 1.3,
                opacity: dark ? 0.24 : 0.22
            ),
        ]
    }

    var body: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: SkydiveTheme.Backdrop.top, location: 0),
                    .init(color: SkydiveTheme.Backdrop.mid, location: 0.46),
                    .init(color: SkydiveTheme.Backdrop.bottom, location: 1),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if reduceMotion {
                orbCanvas(time: 0)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { context in
                    orbCanvas(time: context.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func orbCanvas(time: TimeInterval) -> some View {
        let specs = orbs
        return Canvas { context, size in
            let minSide = min(size.width, size.height)
            for orb in specs {
                let t = time * orb.speed + orb.phase
                let center = CGPoint(
                    x: size.width * (orb.x + 0.09 * CGFloat(sin(t))),
                    y: size.height * (orb.y + 0.06 * CGFloat(cos(t * 0.8)))
                )
                let radius = minSide * orb.radiusFraction * CGFloat(1.0 + 0.06 * sin(t * 0.7))
                guard radius > 0 else { continue }
                let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                let gradient = Gradient(stops: [
                    .init(color: orb.color.opacity(orb.opacity), location: 0),
                    .init(color: orb.color.opacity(orb.opacity * 0.45), location: 0.42),
                    .init(color: orb.color.opacity(0), location: 1),
                ])
                context.fill(
                    Path(ellipseIn: rect),
                    with: .radialGradient(gradient, center: center, startRadius: 0, endRadius: radius)
                )
            }
        }
    }
}

#Preview {
    SkydiveBackdrop()
}
