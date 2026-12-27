import SwiftUI

// MARK: - 语音球色板

/// 语音球各阶段的液态渐变调色板：柔和主渐变（高光 → 中间色 → 深色）+ 两团同色系液态光斑 + 外晕。
/// 以柔和的蓝紫色为主；完成 / 失败 / 停止使用同一明度层次的单一色系变体，保持克制统一。
struct VoiceOrbPalette {
    /// 主渐变高光色（左上）。
    let highlight: Color
    /// 主渐变中间色。
    let mid: Color
    /// 主渐变深色（右下）。
    let deep: Color
    /// 液态光斑 A（柔和紫 / 粉紫）。
    let blobA: Color
    /// 液态光斑 B（柔和天蓝）。
    let blobB: Color
    /// 外晕 / 柔化波纹强调色。
    let aura: Color
    /// 中心图标 / 波形颜色。
    let glyph: Color
    /// 液态流动速度倍率。
    let flowSpeed: Double
    /// 缓慢呼吸幅度。
    let breatheAmplitude: Double
    /// 边界液态形变幅度（随音量叠加）。
    let warpAmplitude: Double
    /// 外圈柔化波纹强度（静止阶段为 0）。
    let rippleOpacity: Double
}

extension VoiceOrbPhase {
    /// 阶段色板（浅色 / 深色自适应）。
    var orbPalette: VoiceOrbPalette {
        switch self {
        case .standby:
            return VoiceOrbPalette(
                highlight: Color(lightHex: 0xDCE5FF, darkHex: 0xAEBFFF),
                mid: Color(lightHex: 0x8EA0FF, darkHex: 0x5A6AE0),
                deep: Color(lightHex: 0x5A5FD6, darkHex: 0x2D2F82),
                blobA: Color(lightHex: 0xC7B8FF, darkHex: 0xA78BFA),
                blobB: Color(lightHex: 0x93C5FD, darkHex: 0x60A5FA),
                aura: Color(lightHex: 0x7C86F2, darkHex: 0x5B67E8),
                glyph: .white,
                flowSpeed: 0.32,
                breatheAmplitude: 0.018,
                warpAmplitude: 0.008,
                rippleOpacity: 0
            )
        case .starting:
            return VoiceOrbPalette(
                highlight: Color(lightHex: 0xE8F0FF, darkHex: 0xC2D2FF),
                mid: Color(lightHex: 0x7C90FF, darkHex: 0x5E72F2),
                deep: Color(lightHex: 0x514FE0, darkHex: 0x272A82),
                blobA: Color(lightHex: 0xC4B5FD, darkHex: 0xB79CFF),
                blobB: Color(lightHex: 0x7DD3FC, darkHex: 0x64D2FF),
                aura: Color(lightHex: 0x6366F1, darkHex: 0x6C7CFF),
                glyph: .white,
                flowSpeed: 0.65,
                breatheAmplitude: 0.020,
                warpAmplitude: 0.012,
                rippleOpacity: 0.14
            )
        case .listening:
            return VoiceOrbPalette(
                highlight: Color(lightHex: 0xE4EEFF, darkHex: 0xC2D4FF),
                mid: Color(lightHex: 0x7890FF, darkHex: 0x5E74F5),
                deep: Color(lightHex: 0x4F4BE2, darkHex: 0x252A88),
                blobA: Color(lightHex: 0xC4B5FD, darkHex: 0xB79CFF),
                blobB: Color(lightHex: 0x7DD3FC, darkHex: 0x64D2FF),
                aura: Color(lightHex: 0x6366F1, darkHex: 0x6C7CFF),
                glyph: .white,
                flowSpeed: 1.0,
                breatheAmplitude: 0.024,
                warpAmplitude: 0.026,
                rippleOpacity: 0.22
            )
        case .thinking:
            return VoiceOrbPalette(
                highlight: Color(lightHex: 0xE9E0FF, darkHex: 0xC9BCFF),
                mid: Color(lightHex: 0x8C7CFF, darkHex: 0x6D60EC),
                deep: Color(lightHex: 0x5344C6, darkHex: 0x2C2384),
                blobA: Color(lightHex: 0xC4B5FD, darkHex: 0xA78BFA),
                blobB: Color(lightHex: 0x93C5FD, darkHex: 0x60A5FA),
                aura: Color(lightHex: 0x7C6DF2, darkHex: 0x7C6DF2),
                glyph: .white,
                flowSpeed: 0.72,
                breatheAmplitude: 0.022,
                warpAmplitude: 0.013,
                rippleOpacity: 0.12
            )
        case .acting:
            return VoiceOrbPalette(
                highlight: Color(lightHex: 0xF8E8FF, darkHex: 0xD8C4FF),
                mid: Color(lightHex: 0xA47CFF, darkHex: 0x8066F0),
                deep: Color(lightHex: 0x5B3FD1, darkHex: 0x33228C),
                blobA: Color(lightHex: 0xF0ABFC, darkHex: 0xE879F9),
                blobB: Color(lightHex: 0x93C5FD, darkHex: 0x60A5FA),
                aura: Color(lightHex: 0x8B5CF6, darkHex: 0x9B7CFF),
                glyph: .white,
                flowSpeed: 1.12,
                breatheAmplitude: 0.026,
                warpAmplitude: 0.024,
                rippleOpacity: 0.16
            )
        case .completed:
            return VoiceOrbPalette(
                highlight: Color(lightHex: 0xDFFBEF, darkHex: 0xB8F5DE),
                mid: Color(lightHex: 0x4CD9A6, darkHex: 0x2EBE95),
                deep: Color(lightHex: 0x0E8A68, darkHex: 0x0A614C),
                blobA: Color(lightHex: 0xA7F3D0, darkHex: 0x6EE7B7),
                blobB: Color(lightHex: 0x7DD3FC, darkHex: 0x67E8F9),
                aura: Color(lightHex: 0x10B981, darkHex: 0x34D399),
                glyph: .white,
                flowSpeed: 0.30,
                breatheAmplitude: 0.010,
                warpAmplitude: 0.004,
                rippleOpacity: 0
            )
        case .failed:
            return VoiceOrbPalette(
                highlight: Color(lightHex: 0xFFE4EA, darkHex: 0xFFC9D4),
                mid: Color(lightHex: 0xFF7E96, darkHex: 0xF25F7E),
                deep: Color(lightHex: 0xC0294B, darkHex: 0x7E1732),
                blobA: Color(lightHex: 0xFDA4AF, darkHex: 0xFB7185),
                blobB: Color(lightHex: 0xC4B5FD, darkHex: 0xA78BFA),
                aura: Color(lightHex: 0xF43F5E, darkHex: 0xFB7185),
                glyph: .white,
                flowSpeed: 0.30,
                breatheAmplitude: 0.010,
                warpAmplitude: 0.004,
                rippleOpacity: 0
            )
        case .stopped:
            return VoiceOrbPalette(
                highlight: Color(lightHex: 0xEDEBF7, darkHex: 0xD9D6EA),
                mid: Color(lightHex: 0xA8A3C7, darkHex: 0x7F7B9E),
                deep: Color(lightHex: 0x5F5A7E, darkHex: 0x39364E),
                blobA: Color(lightHex: 0xC4B5FD, darkHex: 0xA78BFA),
                blobB: Color(lightHex: 0x93C5FD, darkHex: 0x7DD3FC),
                aura: Color(lightHex: 0x8E8E93, darkHex: 0x98989F),
                glyph: .white,
                flowSpeed: 0.25,
                breatheAmplitude: 0.008,
                warpAmplitude: 0.004,
                rippleOpacity: 0
            )
        }
    }
}

// MARK: - 语音球

/// 主页核心语音球：柔和的蓝紫色液态渐变球体，SwiftUI + `Canvas` 绘制。
///
/// - **待命**：缓慢呼吸（约 7 秒一个周期）+ 极慢的液态光斑流动；
/// - **聆听 / 开启**：自然唤醒 —— 光斑流动加快、边界随输入音量产生细腻形变、波形随音量起伏，外圈带柔化波纹；
/// - **思考 / 执行**：思考点 / 执行图标；执行阶段光斑更活跃；
/// - **完成 / 失败 / 停止**：静止的单色系液态球与状态图标；
/// - 开启「减弱动态效果」时所有动画停用，仅保留静态球体与图标。
///
/// 所有动效都来自多频正弦叠加的慢速形变与呼吸，避免机械缩放 / 旋转或夸张跳动。
/// 点击整个球体切换语音开关；尺寸由父视图按可用空间计算传入。
struct VoiceOrbView: View {
    let presentation: VoiceOrbPresentation
    var isVoiceOn: Bool
    var diameter: CGFloat
    /// 实时输入音量（0…1）：驱动边界液态形变、脉动与外晕强度。
    var speechLevel: Double = 0
    var onTap: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var palette: VoiceOrbPalette { presentation.phase.orbPalette }
    private var level: Double { min(max(speechLevel, 0), 1) }
    private var isActivePhase: Bool { presentation.phase.isActive }

    /// 待命也保持极慢呼吸；终态静止；开启「减弱动态效果」全部停用。
    private var motionEnabled: Bool {
        guard !reduceMotion else { return false }
        switch presentation.phase {
        case .standby, .starting, .listening, .thinking, .acting:
            return true
        case .completed, .failed, .stopped:
            return false
        }
    }

    var body: some View {
        Button(action: onTap) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !motionEnabled)) { timeline in
                let time = motionEnabled ? timeline.date.timeIntervalSinceReferenceDate : 0
                ZStack {
                    Canvas { context, size in
                        drawLiquidOrb(&context, size: size, time: time)
                    }
                    .frame(width: diameter * 1.50, height: diameter * 1.50)
                    .allowsHitTesting(false)

                    glyph
                }
                .frame(width: diameter, height: diameter)
                .scaleEffect(breathScale(at: time))
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .buttonStyle(OrbPressButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("语音球")
        .accessibilityValue("\(presentation.phase.shortLabel)，\(presentation.title)")
        .accessibilityHint(isVoiceOn ? "轻点停止语音监听" : "轻点开启语音监听")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onTap() }
        .animation(SkydiveTheme.Motion.standard, value: presentation.phase)
    }

    // MARK: 呼吸

    /// 多频叠加的缓慢呼吸（非单一正弦机械缩放）：待命极慢，活跃阶段稍快并随音量放大。
    private func breathScale(at time: TimeInterval) -> CGFloat {
        guard motionEnabled else { return 1 }
        let speed = isActivePhase ? 1.35 : 0.85
        let slow = sin(time * speed) * 0.62
        let harmonic = sin(time * speed * 0.53 + 1.2) * 0.38
        let amplitude = palette.breatheAmplitude + (isActivePhase ? level * 0.020 : 0)
        return CGFloat(1 + amplitude * (slow + harmonic))
    }

    // MARK: 中心图标（静态阶段）

    @ViewBuilder
    private var glyph: some View {
        switch presentation.phase {
        case .listening, .starting, .thinking:
            // 波形条 / 思考点直接绘制在 Canvas 里，与液态球保持同一动画时间轴。
            EmptyView()
        case .standby:
            glyphIcon("waveform", size: diameter * 0.23, weight: .semibold)
        case .acting:
            glyphIcon("hand.tap.fill", size: diameter * 0.19, weight: .semibold)
                .symbolEffect(.pulse, isActive: motionEnabled)
        case .completed:
            glyphIcon("checkmark", size: diameter * 0.22, weight: .bold)
        case .failed:
            glyphIcon("exclamationmark", size: diameter * 0.22, weight: .bold)
        case .stopped:
            glyphIcon("stop.fill", size: diameter * 0.16, weight: .bold)
        }
    }

    private func glyphIcon(_ name: String, size: CGFloat, weight: Font.Weight) -> some View {
        Image(systemName: name)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(palette.glyph)
            .shadow(color: Color.black.opacity(0.16), radius: 6, x: 0, y: 2)
            .accessibilityHidden(true)
    }

    // MARK: Canvas 绘制

    private func drawLiquidOrb(_ context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = min(size.width, size.height) / 3.0  // Canvas 是球体直径的 1.5 倍
        let flowTime = time * palette.flowSpeed
        let breath = motionEnabled ? sin(time * (isActivePhase ? 1.35 : 0.85)) : 0
        let activeBoost = isActivePhase ? level : 0

        // 1. 柔和外晕（随呼吸与音量轻微起伏）
        drawAura(&context, center: center, radius: radius, breath: breath, level: activeBoost)

        // 2. 柔化扩散波纹（仅活跃阶段，高斯模糊避免机械圆环感）
        if motionEnabled, palette.rippleOpacity > 0 {
            drawRipples(&context, center: center, radius: radius, time: time, level: activeBoost)
        }

        // 3. 液态边界：多频正弦扰动圆半径，形成自然的缓慢形变
        let warpBase = palette.warpAmplitude * (isActivePhase ? (0.72 + 0.55 * activeBoost) : 1.0)
        let warp = motionEnabled ? warpBase : 0
        let blob = liquidPath(
            center: center,
            radius: radius,
            warp: warp,
            flowTime: flowTime,
            time: time
        )

        // 4. 主渐变填充：左上柔和亮色 → 中间蓝紫 → 右下深蓝紫
        let gradient = Gradient(stops: [
            .init(color: palette.highlight, location: 0.0),
            .init(color: palette.mid, location: 0.48),
            .init(color: palette.deep, location: 1.0),
        ])
        context.fill(
            blob,
            with: .linearGradient(
                gradient,
                startPoint: CGPoint(x: center.x - radius * 0.72, y: center.y - radius * 0.80),
                endPoint: CGPoint(x: center.x + radius * 0.72, y: center.y + radius * 0.82)
            )
        )

        // 5. 球内液态光斑与光影（裁剪在液态边界内）
        var inner = context
        inner.clip(to: blob)
        drawInternalLight(&inner, center: center, radius: radius, flowTime: flowTime, time: time, level: activeBoost)

        // 6. 玻璃边缘高光描边
        let rimGradient = Gradient(colors: [
            Color.white.opacity(0.58),
            Color.white.opacity(0.10),
            Color.white.opacity(0.26),
        ])
        context.stroke(
            blob,
            with: .linearGradient(
                rimGradient,
                startPoint: CGPoint(x: center.x - radius, y: center.y - radius),
                endPoint: CGPoint(x: center.x + radius, y: center.y + radius)
            ),
            lineWidth: 1.2
        )

        // 7. 中心动态图形（与主球共用时间轴）
        switch presentation.phase {
        case .listening, .starting:
            drawWaveform(&context, center: center, radius: radius, time: time, level: activeBoost)
        case .thinking:
            drawThinkingDots(&context, center: center, radius: radius, time: time)
        default:
            break
        }
    }

    /// 外晕：中心透明、贴近球体边缘处略微发光、向外渐隐。
    private func drawAura(_ context: inout GraphicsContext, center: CGPoint, radius: CGFloat, breath: Double, level: Double) {
        let baseOpacity: Double
        switch presentation.phase {
        case .standby: baseOpacity = 0.15
        case .starting, .listening, .thinking, .acting: baseOpacity = 0.22
        default: baseOpacity = 0.10
        }
        let opacity = baseOpacity + breath * 0.025 + level * 0.10
        let auraRadius = radius * CGFloat(1.52 + 0.05 * breath + 0.06 * level)
        let rect = CGRect(
            x: center.x - auraRadius,
            y: center.y - auraRadius,
            width: auraRadius * 2,
            height: auraRadius * 2
        )
        let gradient = Gradient(stops: [
            .init(color: palette.aura.opacity(0), location: 0.0),
            .init(color: palette.aura.opacity(0), location: 0.62),
            .init(color: palette.aura.opacity(max(0, opacity)), location: 0.84),
            .init(color: palette.aura.opacity(0), location: 1.0),
        ])
        var soft = context
        soft.addFilter(.blur(radius: radius * 0.10))
        soft.fill(
            Path(ellipseIn: rect),
            with: .radialGradient(gradient, center: center, startRadius: 0, endRadius: auraRadius)
        )
    }

    private func drawRipples(_ context: inout GraphicsContext, center: CGPoint, radius: CGFloat, time: TimeInterval, level: Double) {
        let ringCount = 2
        var soft = context
        soft.addFilter(.blur(radius: max(1.5, radius * 0.018)))
        for index in 0..<ringCount {
            let progress = (time * 0.20 + Double(index) / Double(ringCount))
                .truncatingRemainder(dividingBy: 1.0)
            let ringRadius = radius * CGFloat(1.03 + 0.30 * progress)
            let rect = CGRect(
                x: center.x - ringRadius,
                y: center.y - ringRadius,
                width: ringRadius * 2,
                height: ringRadius * 2
            )
            let fade = (1.0 - progress) * (1.0 - progress)
            let opacity = fade * (palette.rippleOpacity + level * 0.10)
            soft.stroke(Path(ellipseIn: rect), with: .color(palette.aura.opacity(opacity)), lineWidth: 1.8)
        }
    }

    /// 液态边界路径：以圆为基底，叠加 3/5/2 次谐波的低频径向扰动。
    private func liquidPath(center: CGPoint, radius: CGFloat, warp: Double, flowTime: Double, time: TimeInterval) -> Path {
        let samples = 80
        var path = Path()
        for index in 0...samples {
            let theta = Double(index) / Double(samples) * 2 * .pi
            let harmonic1 = sin(theta * 3 + flowTime * 0.85) * 0.55
            let harmonic2 = sin(theta * 5 - flowTime * 0.58 + 1.1) * 0.28
            let harmonic3 = sin(theta * 2 + flowTime * 0.38 + 2.3) * 0.17
            let local = 1 + warp * (harmonic1 + harmonic2 + harmonic3)
            let r = radius * CGFloat(local)
            let point = CGPoint(
                x: center.x + cos(theta) * Double(r),
                y: center.y + sin(theta) * Double(r)
            )
            if index == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        path.closeSubpath()
        return path
    }

    /// 球内光影：两团缓慢漂移的同色系液态光斑 + 左上柔和高光 + 右下内阴影。
    private func drawInternalLight(_ context: inout GraphicsContext,
                                   center: CGPoint,
                                   radius: CGFloat,
                                   flowTime: Double,
                                   time: TimeInterval,
                                   level: Double) {
        // 光斑 A：柔和紫 / 粉紫，沿缓慢轨迹漂移
        let ax = center.x + CGFloat(cos(flowTime * 0.62 + 0.4)) * radius * 0.30
        let ay = center.y + CGFloat(sin(flowTime * 0.48 + 1.2)) * radius * 0.26
        let ar = radius * CGFloat(0.74 + 0.05 * sin(flowTime * 0.70))
        let aCenter = CGPoint(x: ax, y: ay)
        let aGradient = Gradient(stops: [
            .init(color: palette.blobA.opacity(0.72 + level * 0.10), location: 0.0),
            .init(color: palette.blobA.opacity(0.28), location: 0.52),
            .init(color: palette.blobA.opacity(0), location: 1.0),
        ])
        context.fill(
            Path(ellipseIn: CGRect(x: ax - ar, y: ay - ar, width: ar * 2, height: ar * 2)),
            with: .radialGradient(aGradient, center: aCenter, startRadius: 0, endRadius: ar)
        )

        // 光斑 B：柔和天蓝，与 A 反向缓慢游走
        let bx = center.x + CGFloat(cos(flowTime * 0.54 + 2.6)) * radius * 0.34
        let by = center.y + CGFloat(sin(flowTime * 0.43 + 0.7)) * radius * 0.30
        let br = radius * CGFloat(0.70 + 0.05 * cos(flowTime * 0.62))
        let bCenter = CGPoint(x: bx, y: by)
        let bGradient = Gradient(stops: [
            .init(color: palette.blobB.opacity(0.52 + level * 0.08), location: 0.0),
            .init(color: palette.blobB.opacity(0.20), location: 0.55),
            .init(color: palette.blobB.opacity(0), location: 1.0),
        ])
        context.fill(
            Path(ellipseIn: CGRect(x: bx - br, y: by - br, width: br * 2, height: br * 2)),
            with: .radialGradient(bGradient, center: bCenter, startRadius: 0, endRadius: br)
        )

        // 左上玻璃反光：柔和椭圆高光，轻微漂移
        let sx = center.x - radius * 0.30 + CGFloat(sin(time * 0.42)) * radius * 0.045
        let sy = center.y - radius * 0.37 + CGFloat(cos(time * 0.36)) * radius * 0.035
        let sw = radius * 0.56
        let sh = radius * 0.38
        let specRect = CGRect(x: sx - sw, y: sy - sh, width: sw * 2, height: sh * 2)
        let specGradient = Gradient(stops: [
            .init(color: Color.white.opacity(0.40 + level * 0.08), location: 0.0),
            .init(color: Color.white.opacity(0.12), location: 0.50),
            .init(color: Color.white.opacity(0), location: 1.0),
        ])
        context.fill(
            Path(ellipseIn: specRect),
            with: .radialGradient(specGradient, center: CGPoint(x: sx, y: sy), startRadius: 0, endRadius: sw)
        )

        // 右下内阴影：增加球体厚度与通透层次
        let shadeCenter = CGPoint(x: center.x + radius * 0.22, y: center.y + radius * 0.62)
        let shadeRadius = radius * 0.92
        let shadeGradient = Gradient(colors: [palette.deep.opacity(0.36), palette.deep.opacity(0)])
        context.fill(
            Path(ellipseIn: CGRect(x: shadeCenter.x - shadeRadius, y: shadeCenter.y - shadeRadius, width: shadeRadius * 2, height: shadeRadius * 2)),
            with: .radialGradient(shadeGradient, center: shadeCenter, startRadius: 0, endRadius: shadeRadius)
        )

        // 贴边内高光细环（仅活跃阶段轻微可见）
        let innerRadius = radius * 0.90
        let innerRect = CGRect(
            x: center.x - innerRadius,
            y: center.y - innerRadius,
            width: innerRadius * 2,
            height: innerRadius * 2
        )
        context.stroke(
            Path(ellipseIn: innerRect),
            with: .color(Color.white.opacity(isActivePhase ? 0.10 : 0.06)),
            lineWidth: 1
        )
    }

    /// 聆听波形：5 根圆角竖条，高度随多频波形与实时音量柔和起伏。
    private func drawWaveform(_ context: inout GraphicsContext,
                              center: CGPoint,
                              radius: CGFloat,
                              time: TimeInterval,
                              level: Double) {
        let count = 5
        let barWidth = max(4.5, radius * 0.078)
        let gap = max(4.0, radius * 0.072)
        let totalWidth = CGFloat(count) * barWidth + CGFloat(count - 1) * gap
        let startX = center.x - totalWidth / 2
        let maxHeight = radius * 0.46
        let mid = Double(count - 1) / 2.0
        let speed = presentation.phase == .starting ? 1.9 : 3.0
        let staticMode = !motionEnabled

        for index in 0..<count {
            let x = startX + CGFloat(index) * (barWidth + gap)
            let envelope = 1.0 - abs(Double(index) - mid) / mid * 0.52
            let heightRatio: Double
            if staticMode {
                heightRatio = 0.36 + 0.64 * envelope
            } else {
                let phase = time * speed - Double(index) * 0.82
                let primary = 0.5 + 0.5 * sin(phase)
                let secondary = 0.5 + 0.5 * sin(phase * 0.47 + 1.25)
                let organic = 0.62 * primary + 0.38 * secondary
                // 音量越大整体越舒展，但始终保留柔和起伏（避免变成机械拉高）。
                let voiceLift = level * (0.16 + 0.28 * (0.5 + 0.5 * sin(phase * 0.7 + 1.1)))
                heightRatio = min(
                    1.0,
                    0.22 + 0.24 * envelope + 0.42 * organic * envelope + voiceLift
                )
            }
            let height = max(barWidth, maxHeight * CGFloat(heightRatio))
            let barRect = CGRect(x: x, y: center.y - height / 2, width: barWidth, height: height)
            context.fill(
                Path(roundedRect: barRect, cornerRadius: barWidth / 2),
                with: .color(palette.glyph.opacity(0.96))
            )
        }
    }

    /// 思考：三颗沿轨道缓慢旋转、明暗呼吸的小点。
    private func drawThinkingDots(_ context: inout GraphicsContext,
                                  center: CGPoint,
                                  radius: CGFloat,
                                  time: TimeInterval) {
        let orbit = radius * 0.20
        let dotRadius = max(3.8, radius * 0.055)
        for index in 0..<3 {
            let angle = motionEnabled
                ? time * 1.9 + Double(index) * (2 * .pi / 3)
                : Double(index) * (2 * .pi / 3) + .pi / 2
            let cx = center.x + CGFloat(cos(angle)) * orbit
            let cy = center.y + CGFloat(sin(angle)) * orbit
            let opacity: Double = motionEnabled
                ? 0.45 + 0.55 * (0.5 + 0.5 * sin(angle + Double(index) * 1.3))
                : 0.90
            let rect = CGRect(x: cx - dotRadius, y: cy - dotRadius, width: dotRadius * 2, height: dotRadius * 2)
            context.fill(Path(ellipseIn: rect), with: .color(palette.glyph.opacity(opacity)))
        }
    }
}

// MARK: - 按压反馈

private struct OrbPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(SkydiveTheme.Motion.press, value: configuration.isPressed)
    }
}

// MARK: - 预览

#Preview("语音球状态") {
    ZStack {
        SkydiveBackdrop()
        ScrollView {
            VStack(spacing: 24) {
                ForEach(VoiceOrbPhase.allCases, id: \.self) { phase in
                    VStack(spacing: 8) {
                        VoiceOrbView(
                            presentation: VoiceOrbPresentation(phase: phase, title: phase.shortLabel, detail: ""),
                            isVoiceOn: phase.isVoicePhase,
                            diameter: 120,
                            speechLevel: phase == .listening ? 0.5 : 0,
                            onTap: {}
                        )
                        Text(phase.shortLabel)
                            .font(SkydiveTheme.Typography.captionBold)
                            .foregroundStyle(SkydiveTheme.Text.secondary)
                    }
                }
            }
            .padding(24)
        }
    }
}
