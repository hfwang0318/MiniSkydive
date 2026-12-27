import SwiftUI

// MARK: - 语音球色板

/// 语音球各阶段的液态渐变调色板：天蓝色主体（高光 → 中间色 → 深色）+ 同色系液态光斑 + 白色高光 / 外晕。
/// 待命 / 启动 / 聆听 / 思考 / 执行为不同明度与偏向的天蓝色变体（配合白色高光）；
/// 完成 / 失败 / 停止使用同一明度层次的语义色系，保持克制统一。
struct VoiceOrbPalette {
    /// 主渐变高光色（左上）。
    let highlight: Color
    /// 主渐变中间色（天蓝）。
    let mid: Color
    /// 主渐变深色（右下）。
    let deep: Color
    /// 液态光斑 A（浅白蓝 / 冰白）。
    let blobA: Color
    /// 液态光斑 B（天蓝）。
    let blobB: Color
    /// 外晕 / 柔化声波强调色。
    let aura: Color
    /// 中心图标 / 波形颜色。
    let glyph: Color
    /// 液态流动速度倍率。
    let flowSpeed: Double
    /// 缓慢呼吸幅度。
    let breatheAmplitude: Double
    /// 边界液态形变幅度（随音量叠加）。
    let warpAmplitude: Double
    /// 外圈柔化波纹基础强度（静止阶段为 0）。
    let rippleOpacity: Double
}

extension VoiceOrbPhase {
    /// 阶段色板（浅色 / 深色自适应；主体天蓝 + 白色高光）。
    var orbPalette: VoiceOrbPalette {
        switch self {
        case .standby:
            return VoiceOrbPalette(
                highlight: Color(lightHex: 0xF4FBFF, darkHex: 0xDDF4FF),
                mid: Color(lightHex: 0x7FD0FF, darkHex: 0x5FC3FF),
                deep: Color(lightHex: 0x1B8FEC, darkHex: 0x0E6FD6),
                blobA: Color(lightHex: 0xDCF5FF, darkHex: 0xA8E6FF),
                blobB: Color(lightHex: 0x5BC0FF, darkHex: 0x40B0FF),
                aura: Color(lightHex: 0x4FC3FF, darkHex: 0x4FC3FF),
                glyph: .white,
                flowSpeed: 0.32,
                breatheAmplitude: 0.018,
                warpAmplitude: 0.008,
                rippleOpacity: 0
            )
        case .starting:
            return VoiceOrbPalette(
                highlight: Color(lightHex: 0xFFFFFF, darkHex: 0xEDF9FF),
                mid: Color(lightHex: 0x86DAFF, darkHex: 0x68CCFF),
                deep: Color(lightHex: 0x138FF0, darkHex: 0x0B74DC),
                blobA: Color(lightHex: 0xEBF9FF, darkHex: 0xC2F0FF),
                blobB: Color(lightHex: 0x63CBFF, darkHex: 0x45B8FF),
                aura: Color(lightHex: 0x4CC6FF, darkHex: 0x4CC6FF),
                glyph: .white,
                flowSpeed: 0.65,
                breatheAmplitude: 0.020,
                warpAmplitude: 0.012,
                rippleOpacity: 0.14
            )
        case .listening:
            return VoiceOrbPalette(
                highlight: Color(lightHex: 0xFFFFFF, darkHex: 0xF2FBFF),
                mid: Color(lightHex: 0x7DD4FF, darkHex: 0x63C8FF),
                deep: Color(lightHex: 0x0E86EC, darkHex: 0x0A70D8),
                blobA: Color(lightHex: 0xE8F9FF, darkHex: 0xBEEFFF),
                blobB: Color(lightHex: 0x4FBFFF, darkHex: 0x38ADFF),
                aura: Color(lightHex: 0x4CC6FF, darkHex: 0x4CC6FF),
                glyph: .white,
                flowSpeed: 1.0,
                breatheAmplitude: 0.024,
                warpAmplitude: 0.028,
                rippleOpacity: 0.24
            )
        case .thinking:
            return VoiceOrbPalette(
                highlight: Color(lightHex: 0xF1FAFF, darkHex: 0xE2F4FF),
                mid: Color(lightHex: 0x6FC8FF, darkHex: 0x57B6FF),
                deep: Color(lightHex: 0x1B6FD8, darkHex: 0x114FB0),
                blobA: Color(lightHex: 0xCDEFFF, darkHex: 0xA9E0FF),
                blobB: Color(lightHex: 0x45A9FF, darkHex: 0x3596F2),
                aura: Color(lightHex: 0x4FA4FF, darkHex: 0x4FA4FF),
                glyph: .white,
                flowSpeed: 0.72,
                breatheAmplitude: 0.022,
                warpAmplitude: 0.013,
                rippleOpacity: 0.12
            )
        case .acting:
            return VoiceOrbPalette(
                highlight: Color(lightHex: 0xF5FDFF, darkHex: 0xE8FAFF),
                mid: Color(lightHex: 0x6EDCFF, darkHex: 0x54CCFF),
                deep: Color(lightHex: 0x0E82D9, darkHex: 0x0A66B8),
                blobA: Color(lightHex: 0xD2F6FF, darkHex: 0xA9ECFF),
                blobB: Color(lightHex: 0x41C8FF, darkHex: 0x31B6F5),
                aura: Color(lightHex: 0x35C2E8, darkHex: 0x35C2E8),
                glyph: .white,
                flowSpeed: 1.12,
                breatheAmplitude: 0.026,
                warpAmplitude: 0.024,
                rippleOpacity: 0.16
            )
        case .completed:
            return VoiceOrbPalette(
                highlight: Color(lightHex: 0xEFFDF8, darkHex: 0xDDFBF0),
                mid: Color(lightHex: 0x4CD9A6, darkHex: 0x2EBE95),
                deep: Color(lightHex: 0x0E8A68, darkHex: 0x0A614C),
                blobA: Color(lightHex: 0xC8F8E4, darkHex: 0x9FF0D3),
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
                highlight: Color(lightHex: 0xFFF1F4, darkHex: 0xFFDCE3),
                mid: Color(lightHex: 0xFF7E96, darkHex: 0xF25F7E),
                deep: Color(lightHex: 0xC0294B, darkHex: 0x7E1732),
                blobA: Color(lightHex: 0xFFD0D8, darkHex: 0xFCA5B2),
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
                highlight: Color(lightHex: 0xF2F6FA, darkHex: 0xE1E8F0),
                mid: Color(lightHex: 0xA8A3C7, darkHex: 0x7F7B9E),
                deep: Color(lightHex: 0x5F5A7E, darkHex: 0x39364E),
                blobA: Color(lightHex: 0xD6E6F5, darkHex: 0x9DB8D2),
                blobB: Color(lightHex: 0xA9D8FF, darkHex: 0x6FA9DB),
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

/// 主页核心语音球：Metal 着色器（`VoiceOrbShader.metal`）渲染的天蓝色液态玻璃球体 + 白色高光与液态丝带。
///
/// - **待命**：缓慢呼吸（约 7 秒一个周期）+ 极慢的液态光斑流动；
/// - **聆听 / 开启**：自然唤醒 —— 光斑流动加快、液态边界随输入音量明显起伏、中心波形条随音量增高变亮、
///   外圈白色声波随音量扩散；
/// - **思考 / 执行**：思考点 / 执行图标；执行阶段光斑更活跃；
/// - **完成 / 失败 / 停止**：静止的语义色液态球与状态图标；
/// - 开启「减弱动态效果」时所有动画停用，仅保留静态球体与图标。
///
/// 点击整个球体切换语音开关；尺寸由父视图按可用空间计算传入。
struct VoiceOrbView: View {
    let presentation: VoiceOrbPresentation
    var isVoiceOn: Bool
    var diameter: CGFloat
    /// 实时输入音量（0…1）：驱动液态边界形变、球体脉动、内部声波、外圈声波与中心波形条。
    var speechLevel: Double = 0
    var onTap: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var palette: VoiceOrbPalette { presentation.phase.orbPalette }
    private var level: Double { min(max(speechLevel, 0), 1) }
    private var isActivePhase: Bool { presentation.phase.isActive }
    /// 着色器画布为球体直径的 1.5 倍（给外晕与声波环留出空间）。
    private var canvasSize: CGFloat { diameter * 1.5 }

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
                    Group {
                        if MetalOrbSupport.isAvailable {
                            MetalVoiceOrbView(
                                level: level,
                                isActivePhase: isActivePhase,
                                motionEnabled: motionEnabled,
                                palette: palette,
                                colorScheme: colorScheme
                            )
                        } else {
                            FallbackVoiceOrbView(palette: palette, diameter: diameter, level: level)
                        }
                    }
                    .frame(width: canvasSize, height: canvasSize)
                    .allowsHitTesting(false)

                    Canvas { context, size in
                        drawGlyphOverlay(&context, size: size, time: time)
                    }
                    .frame(width: canvasSize, height: canvasSize)
                    .allowsHitTesting(false)

                    glyph
                }
                .frame(width: diameter, height: diameter)
                .scaleEffect(orbScale(at: time))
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

    // MARK: 呼吸与音量脉动

    /// 多频叠加的缓慢呼吸（非单一正弦机械缩放）：待命极慢，活跃阶段稍快并随音量放大；
    /// 另外叠加一个随音量增强的轻微体积脉动，让「有声音」在球体轮廓上直接可见。
    private func orbScale(at time: TimeInterval) -> CGFloat {
        guard motionEnabled else { return 1 }
        let speed = isActivePhase ? 1.35 : 0.85
        let slow = sin(time * speed) * 0.62
        let harmonic = sin(time * speed * 0.53 + 1.2) * 0.38
        let amplitude = palette.breatheAmplitude + (isActivePhase ? level * 0.030 : 0)
        let breath = 1 + amplitude * (slow + harmonic)
        let voicePulse = isActivePhase ? level * 0.026 : 0
        return CGFloat(breath + voicePulse)
    }

    // MARK: 中心图标（静态阶段）

    @ViewBuilder
    private var glyph: some View {
        switch presentation.phase {
        case .listening, .starting, .thinking:
            // 波形条 / 思考点直接绘制在 Canvas 里，与球体共用同一动画时间轴。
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

    // MARK: Canvas 动态图形（波形 / 思考点）

    private func drawGlyphOverlay(_ context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = min(size.width, size.height) / 3.0  // Canvas 是球体直径的 1.5 倍
        switch presentation.phase {
        case .listening, .starting:
            drawWaveform(&context, center: center, radius: radius, time: time)
        case .thinking:
            drawThinkingDots(&context, center: center, radius: radius, time: time)
        default:
            break
        }
    }

    /// 聆听波形：5 根圆角竖条，高度与柔光强度直接跟随实时音量与多频波形。
    private func drawWaveform(_ context: inout GraphicsContext,
                              center: CGPoint,
                              radius: CGFloat,
                              time: TimeInterval) {
        let count = 5
        let barWidth = max(5.0, radius * 0.082)
        let gap = max(4.0, radius * 0.075)
        let totalWidth = CGFloat(count) * barWidth + CGFloat(count - 1) * gap
        let startX = center.x - totalWidth / 2
        let maxHeight = radius * 0.46
        let mid = Double(count - 1) / 2.0
        let speed = presentation.phase == .starting ? 1.9 : 3.0
        let staticMode = !motionEnabled
        // 正在开启监听时给一个可见的基础能量；聆听时直接映射实时音量。
        let energy: Double = staticMode
            ? 0.55
            : (presentation.phase == .starting ? max(0.38, level) : level)

        var bars: [CGRect] = []
        bars.reserveCapacity(count)
        for index in 0..<count {
            let x = startX + CGFloat(index) * (barWidth + gap)
            let envelope = 1.0 - abs(Double(index) - mid) / mid * 0.48
            let heightRatio: Double
            if staticMode {
                heightRatio = 0.34 + 0.62 * envelope
            } else {
                let phase = time * speed - Double(index) * 0.82
                let primary = 0.5 + 0.5 * sin(phase)
                let secondary = 0.5 + 0.5 * sin(phase * 0.53 + 1.25)
                let organic = 0.62 * primary + 0.38 * secondary
                // 静默时只是低幅起伏；音量越大波形越高、波动幅度越明显。
                let amplitude = 0.14 + 0.86 * energy
                heightRatio = min(
                    1.0,
                    0.12 + envelope * amplitude * (0.42 + 0.78 * organic) + energy * 0.16
                )
            }
            let height = max(barWidth, maxHeight * CGFloat(heightRatio))
            bars.append(CGRect(x: x, y: center.y - height / 2, width: barWidth, height: height))
        }

        // 白色柔光底：随音量增强，让波形在球体上有呼吸般的光感。
        if !staticMode {
            var glow = context
            glow.addFilter(.blur(radius: max(2.0, barWidth * 0.55)))
            let glowOpacity = 0.16 + 0.26 * energy
            for rect in bars {
                glow.fill(
                    Path(roundedRect: rect, cornerRadius: barWidth / 2),
                    with: .color(.white.opacity(glowOpacity))
                )
            }
        }
        for rect in bars {
            context.fill(
                Path(roundedRect: rect, cornerRadius: barWidth / 2),
                with: .color(palette.glyph.opacity(0.97))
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
                            speechLevel: phase == .listening ? 0.7 : 0,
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
