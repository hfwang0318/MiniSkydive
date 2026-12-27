import SwiftUI
import UIKit

// MARK: - 颜色工具

extension Color {
    /// 同时适配浅色 / 深色模式的动态颜色。
    init(light: UIColor, dark: UIColor) {
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    init(lightHex: UInt32, darkHex: UInt32, alpha: Double = 1) {
        self.init(
            light: UIColor(hex: lightHex, alpha: alpha),
            dark: UIColor(hex: darkHex, alpha: alpha)
        )
    }

    init(hex: UInt32, alpha: Double = 1) {
        self.init(uiColor: UIColor(hex: hex, alpha: alpha))
    }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        self.init(red: r, green: g, blue: b, alpha: alpha)
    }
}

// MARK: - 设计 Token

/// MiniSkydive 液态玻璃设计系统 token。
///
/// 色板呼应 Android 端默认墨迹色（coral / amber / indigo）：以珊瑚色作为品牌主强调色，
/// 靛蓝与琥珀作辅助；浅色 / 深色模式全部自适应。圆角层级、间距、字号、阴影与动效曲线
/// 集中在此处，界面组件只引用 token，不手写魔法数字。
enum SkydiveTheme {

    // MARK: 背景

    /// 全局纯色背景：极简、深浅自适应（浅色偏冷灰白 / 深色纯黑），玻璃控件在其上呈现层次。
    enum Backdrop {
        static let solid = Color(lightHex: 0xF2F2F7, darkHex: 0x000000)
    }

    // MARK: 玻璃表面

    /// 默认蓝黑玻璃 tint（浅色更轻、深色更沉）。
    static let glassTint = Color(
        light: UIColor(red: 0.12, green: 0.16, blue: 0.24, alpha: 0.10),
        dark: UIColor(red: 0.10, green: 0.14, blue: 0.21, alpha: 0.30)
    )

    /// 悬浮条 / 输入栏的轻 tint。
    static let floatingTint = Color(
        light: UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.30),
        dark: UIColor(red: 0.96, green: 0.98, blue: 1.0, alpha: 0.12)
    )

    /// 旧系统回退时叠在材质上的填充色（浅色偏白、深色偏蓝黑）。
    static let glassFill = Color(
        light: UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.42),
        dark: UIColor(red: 0.08, green: 0.12, blue: 0.20, alpha: 0.38)
    )

    /// 可读性遮罩（叠在系统玻璃上、内容之下）。
    static let glassScrim = Color(
        light: UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.16),
        dark: UIColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.18)
    )

    /// 侧边栏旧系统回退材质上叠加的半透明填充（浅色偏白、深色偏深蓝黑，保证文字可读）。
    static let panelFill = Color(
        light: UIColor(red: 0.97, green: 0.98, blue: 1.0, alpha: 0.66),
        dark: UIColor(red: 0.05, green: 0.08, blue: 0.15, alpha: 0.74)
    )

    /// 侧边栏原生玻璃上的可读性遮罩。
    static let panelScrim = Color(
        light: UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.30),
        dark: UIColor(red: 0.02, green: 0.04, blue: 0.09, alpha: 0.38)
    )

    /// 默认发丝描边：深色白 26%，浅色黑 14%。
    static let stroke = Color(
        light: UIColor.black.withAlphaComponent(0.14),
        dark: UIColor.white.withAlphaComponent(0.26)
    )

    /// 更安静的发丝描边（用于已自带边缘的系统玻璃）。
    static let strokeSubtle = Color(
        light: UIColor.black.withAlphaComponent(0.09),
        dark: UIColor.white.withAlphaComponent(0.15)
    )

    /// 顶部高光渐变起点。
    static let highlightTop = Color(
        light: UIColor.white.withAlphaComponent(0.72),
        dark: UIColor.white.withAlphaComponent(0.40)
    )

    /// 顶部高光渐变中段。
    static let highlightMid = Color(
        light: UIColor.white.withAlphaComponent(0.10),
        dark: UIColor.white.withAlphaComponent(0.06)
    )

    // MARK: 文字

    enum Text {
        static let primary = Color(lightHex: 0x0B1220, darkHex: 0xF4F7FF)
        static let secondary = Color(lightHex: 0x4B5568, darkHex: 0xAAB5CC)
        static let tertiary = Color(lightHex: 0x7C879C, darkHex: 0x71809B)
        static let onAccent = Color.white
    }

    // MARK: 强调色与状态色

    enum Accent {
        /// 品牌主强调色（珊瑚）。
        static let coral = Color(lightHex: 0xF0644A, darkHex: 0xFF8368)
        static let coralSoft = Color(lightHex: 0xFDEDE8, darkHex: 0x3A1B14)
        static let amber = Color(lightHex: 0xD97706, darkHex: 0xFBBF24)
        static let indigo = Color(lightHex: 0x4F46E5, darkHex: 0x818CF8)
        static let indigoSoft = Color(lightHex: 0xECEBFD, darkHex: 0x1B1B45)
        static let sky = Color(lightHex: 0x0284C7, darkHex: 0x38BDF8)
        static let emerald = Color(lightHex: 0x059669, darkHex: 0x34D399)
        static let rose = Color(lightHex: 0xE11D48, darkHex: 0xFB7185)
        static let neutral = Color(lightHex: 0x64748B, darkHex: 0x94A3B8)
    }

    // MARK: 圆角

    enum Radius {
        /// 小控件、图标底板、标签。
        static let small: CGFloat = 8
        /// 卡片、弹窗内容、提示条。
        static let card: CGFloat = 16
        /// 悬浮栏、面板。
        static let panel: CGFloat = 20
        /// 胶囊（配合 Capsule / 半高圆角）。
        static let capsule: CGFloat = 999
    }

    // MARK: 间距

    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 28
    }

    // MARK: 触摸目标

    /// Apple HIG 建议的最小可点区域。
    static let minTouchTarget: CGFloat = 44

    // MARK: 字体（圆体，支持 Dynamic Type）

    enum Typography {
        static let largeTitle = Font.system(.largeTitle, design: .rounded).weight(.bold)
        static let title = Font.system(.title2, design: .rounded).weight(.bold)
        static let title3 = Font.system(.title3, design: .rounded).weight(.semibold)
        static let headline = Font.system(.headline, design: .rounded).weight(.semibold)
        static let body = Font.system(.body, design: .rounded)
        static let bodyMedium = Font.system(.body, design: .rounded).weight(.medium)
        static let callout = Font.system(.callout, design: .rounded)
        static let subheadline = Font.system(.subheadline, design: .rounded)
        static let footnote = Font.system(.footnote, design: .rounded)
        static let caption = Font.system(.caption, design: .rounded)
        static let captionBold = Font.system(.caption, design: .rounded).weight(.semibold)
        static let button = Font.system(.headline, design: .rounded).weight(.semibold)
        static let mono = Font.system(.caption, design: .monospaced)
    }

    // MARK: 阴影

    struct ShadowToken: Equatable {
        var color: Color
        var opacity: Double
        var radius: CGFloat
        var x: CGFloat
        var y: CGFloat

        var resolvedColor: Color { color.opacity(opacity) }
    }

    enum Shadow {
        static let card = ShadowToken(color: .black, opacity: 0.16, radius: 12, x: 0, y: 6)
        static let floating = ShadowToken(color: .black, opacity: 0.26, radius: 20, x: 0, y: 10)
        static let badge = ShadowToken(color: .black, opacity: 0.20, radius: 4, x: 0, y: 2)
        static let none = ShadowToken(color: .black, opacity: 0, radius: 0, x: 0, y: 0)
    }

    // MARK: 动效

    enum Motion {
        static let press = Animation.spring(response: 0.22, dampingFraction: 0.72)
        static let quick = Animation.spring(response: 0.26, dampingFraction: 0.86)
        static let standard = Animation.spring(response: 0.38, dampingFraction: 0.84)
        static let gentle = Animation.easeInOut(duration: 0.32)
        static let pulse = Animation.easeInOut(duration: 1.0).repeatForever(autoreverses: true)
        static let shimmer = Animation.linear(duration: 1.4).repeatForever(autoreverses: false)
        static let durationQuick: Double = 0.18
        static let durationStandard: Double = 0.32
    }
}
