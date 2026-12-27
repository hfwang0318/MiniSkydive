import AppKit
import QuartzCore

// MARK: - Liquid Glass Design System
//
// Unified visual language for MiniSkydive's Liquid Glass UI. Later UI workers should
// pull tokens from `LiquidGlassDesign` and build surfaces with the AppKit primitives
// (`LiquidGlassSurface.swift`) or SwiftUI modifiers (`LiquidGlassSwiftUI.swift`),
// instead of hand-rolling `.regularMaterial`, corner radii, borders and shadows.
//
// ## Material & appearance
// - By default every surface inherits the system/environment appearance (light or dark);
//   do not set `.environment(\.colorScheme, ...)` or `NSWindow.appearance` on app windows.
// - macOS 26+: AppKit uses `NSGlassEffectView` (`style: .regular/.clear`, `cornerRadius`,
//   `tintColor`); SwiftUI uses the system `.glassEffect(_:in:)` with `Glass.regular/.clear`,
//   optionally `.tint(...)` / `.interactive()`. The system glass follows the environment.
// - macOS 13–15 fallback: `NSVisualEffectView(.hudWindow)` in dark appearance and
//   `NSVisualEffectView(.underWindowBackground)` in light appearance, both
//   `blendingMode: .behindWindow`, `state: .active`, layered with the same adaptive tint fill,
//   hairline stroke, top highlight and shadow.
// - Full-screen overlays (subtitles, ink toolbar, virtual cursor/caption decorations) keep
//   their original forced dark look by passing `appearance: LiquidGlassDesign.darkAppearance`
//   plus white content explicitly at the call site.
//
// ## Corner radius hierarchy
// - `Radius.small`  8   small controls, icon badges
// - `Radius.card`   16  cards, drawers, toast strips
// - `Radius.panel`  20  floating bars, toolbars, window panels
// - `Radius.capsule`    capsules (pair with `Capsule()` in SwiftUI; clamped to half height)
// - `Radius.captionBase` 40  subtitle platter base radius (multiply by screen scale, then
//                            clamp to half the platter height at render time)
//
// ## Surface recipe
// - `tint`: default blue-black glass tint, light/dark adaptive, passed to
//   `NSGlassEffectView.tintColor` / `Glass.tint` on 26+, and drawn as a translucent fill on
//   the legacy fallback. Pass `nil` to opt out.
// - `stroke`: default adaptive hairline (`LiquidGlassDesign.stroke`: dark = white 26%,
//   light = black 14%). AppKit and SwiftUI fallback resolve the same solid token. On 26+
//   the system glass ships its own rim, so `stroke: nil` draws nothing there; pass an explicit
//   `LiquidGlassStroke` (e.g. a brand color/gradient) when a business border is required.
//   An explicit stroke replaces the default hairline; it never stacks on top of it.
// - `highlightTop` / `highlightMid` / `highlightBottom`: adaptive top-edge gradient rim
//   (light = white 70% → 10% → clear, dark = white 40% → 6% → clear). Both the AppKit and
//   SwiftUI paths draw it on the legacy fallback only; macOS 26+ relies on the system glass
//   rim (the default token stroke and highlight are not stacked on top of it).
//   The highlight is only layered when the surface uses the default hairline (or an
//   unspecified stroke); passing an explicit custom stroke suppresses it so the top edge
//   never shows a double rim.
// - `Shadow.card` / `Shadow.floating`: drop-shadow presets. Offsets use CALayer/AppKit
//   coordinates (positive y is up), so a shadow under the surface has negative height;
//   SwiftUI modifiers negate the height automatically. Shadows are applied to the glass
//   background layer only, never to content.
//
// ## Usage
// AppKit:
//   let backdrop = LiquidGlassDesign.makeBackdrop(frame: bounds,
//                                                 cornerRadius: LiquidGlassDesign.Radius.panel,
//                                                 shadow: LiquidGlassDesign.Shadow.card)
//   root.addSubview(backdrop)                       // keep it at the bottom of `root`
//   LiquidGlassDesign.updateCornerRadius(of: backdrop, to: newRadius)
// Overlay (forced dark):
//   let backdrop = LiquidGlassDesign.makeBackdrop(frame: bounds,
//                                                 appearance: LiquidGlassDesign.darkAppearance)
// SwiftUI:
//   card.liquidGlassSurface(cornerRadius: LiquidGlassDesign.Radius.card,
//                           stroke: LiquidGlassStroke(MSDesign.indigo, width: 1.4))
//   bar.liquidGlassCapsule(shadow: LiquidGlassDesign.Shadow.floating)
// Pure CALayer (ripples, virtual cursor badges, etc.):
//   LiquidGlassDesign.applyLayerSurface(to: layer,
//                                       cornerRadius: LiquidGlassDesign.Radius.capsule,
//                                       shadow: LiquidGlassDesign.Shadow.card)

/// Glass material style shared by the AppKit and SwiftUI primitives.
public enum LiquidGlassStyle: Equatable {
    case regular
    case clear
}

/// Drop-shadow description in CALayer/AppKit coordinates (positive y is up).
public struct LiquidGlassShadow {
    public var color: NSColor
    public var opacity: Float
    public var radius: CGFloat
    public var offset: CGSize

    public init(color: NSColor = .black, opacity: Float = 0.35, radius: CGFloat = 16,
                offset: CGSize = CGSize(width: 0, height: -7)) {
        self.color = color
        self.opacity = opacity
        self.radius = radius
        self.offset = offset
    }
}

/// Design tokens shared by MiniSkydiveKit and the app target.
public enum LiquidGlassDesign {
    /// Default appearance override: `nil` inherits the system/environment appearance.
    /// Floating bars and regular windows leave this `nil` so light and dark mode both work.
    public static let appearance: NSAppearance? = nil

    /// Forced dark appearance for full-screen overlays (subtitles, ink toolbar, virtual cursor),
    /// preserving the original dark glass look with white content.
    public static let darkAppearance: NSAppearance? = NSAppearance(named: .darkAqua)

    /// True when the appearance resolves to a dark variant (including vibrant / high-contrast).
    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [
            .darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua,
        ]) != nil
    }

    /// Builds a light/dark adaptive color from two concrete colors.
    static func adaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            isDark(appearance) ? dark : light
        }
    }

    // MARK: Colors (light/dark adaptive)

    /// Default blue-black glass tint: subtle in light mode, matches the legacy subtitle platter
    /// in dark mode.
    public static let tint = adaptive(
        light: NSColor(srgbRed: 0.12, green: 0.16, blue: 0.24, alpha: 0.12),
        dark: NSColor(srgbRed: 0.10, green: 0.14, blue: 0.21, alpha: 0.30)
    )
    /// Default hairline border: white 26% on dark glass, black 14% on light glass so it stays
    /// visible on bright backgrounds.
    public static let stroke = adaptive(
        light: NSColor.black.withAlphaComponent(0.14),
        dark: NSColor.white.withAlphaComponent(0.26)
    )
    /// Quieter hairline for surfaces that already carry a rim (e.g. system glass).
    public static let strokeSubtle = adaptive(
        light: NSColor.black.withAlphaComponent(0.10),
        dark: NSColor.white.withAlphaComponent(0.16)
    )
    /// Top-edge highlight at the start of the vertical gradient.
    public static let highlightTop = adaptive(
        light: NSColor.white.withAlphaComponent(0.70),
        dark: NSColor.white.withAlphaComponent(0.40)
    )
    /// Mid stop of the top-edge highlight gradient.
    static let highlightMid = adaptive(
        light: NSColor.white.withAlphaComponent(0.10),
        dark: NSColor.white.withAlphaComponent(0.06)
    )
    /// Top-edge highlight fades to clear at the bottom.
    public static let highlightBottom = NSColor.clear
    /// Tint for compact floating companion surfaces.
    public static let floatingTint = adaptive(
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.18),
        dark: NSColor(srgbRed: 0.96, green: 0.98, blue: 1.0, alpha: 0.12)
    )
    /// Legibility scrim layered above the system glass (below content). macOS 26 `.regular`
    /// glass in dark appearance samples bright backdrops and turns too light for white text, and
    /// `Glass.tint` does not darken it enough; a light scrim keeps the backdrop translucent
    /// (Dock-like) while text shadows and brighter foregrounds preserve legibility.
    public static let glassScrim = adaptive(
        light: NSColor.white.withAlphaComponent(0.20),
        dark: NSColor.black.withAlphaComponent(0.22)
    )
    /// Liquid Glass specular sheen: top-leading highlight fading through the body to a soft
    /// bottom reflection. Layered by the SwiftUI glass modifiers on macOS 26+ so surfaces read
    /// as curved glass instead of flat translucent blur.
    public static let specularSheenTop = adaptive(
        light: NSColor.white.withAlphaComponent(0.30),
        dark: NSColor.white.withAlphaComponent(0.14)
    )
    public static let specularSheenMid = adaptive(
        light: NSColor.white.withAlphaComponent(0.08),
        dark: NSColor.white.withAlphaComponent(0.03)
    )
    public static let specularSheenBottom = adaptive(
        light: NSColor.white.withAlphaComponent(0.10),
        dark: NSColor.white.withAlphaComponent(0.05)
    )
    /// Subtle glass rim gradient stops (top → mid → low → bottom), kept understated like the Dock.
    public static let specularRimTop = adaptive(
        light: NSColor.white.withAlphaComponent(0.62),
        dark: NSColor.white.withAlphaComponent(0.54)
    )
    public static let specularRimMid = adaptive(
        light: NSColor.white.withAlphaComponent(0.14),
        dark: NSColor.white.withAlphaComponent(0.10)
    )
    public static let specularRimLow = adaptive(
        light: NSColor.white.withAlphaComponent(0.06),
        dark: NSColor.white.withAlphaComponent(0.04)
    )
    public static let specularRimBottom = adaptive(
        light: NSColor.white.withAlphaComponent(0.32),
        dark: NSColor.white.withAlphaComponent(0.24)
    )
    /// Subtle inner refraction line just inside the rim.
    public static let specularRimInner = adaptive(
        light: NSColor.white.withAlphaComponent(0.08),
        dark: NSColor.white.withAlphaComponent(0.07)
    )
    /// Base shadow color; combine with `Shadow` presets for opacity/radius/offset.
    public static let shadowColor = NSColor.black

    // MARK: Corner radii

    public enum Radius {
        /// Small controls and icon badges.
        public static let small: CGFloat = 8
        /// Cards, drawers and toast strips.
        public static let card: CGFloat = 16
        /// Floating bars, toolbars and window panels.
        public static let panel: CGFloat = 20
        /// Capsule surfaces; clamped to half the view's smaller dimension.
        public static let capsule: CGFloat = 999
        /// Subtitle platter base radius before applying the screen scale factor.
        public static let captionBase: CGFloat = 40
    }

    // MARK: Spacing

    public enum Spacing {
        public static let xs: CGFloat = 4
        public static let sm: CGFloat = 8
        public static let md: CGFloat = 12
        public static let lg: CGFloat = 16
        public static let xl: CGFloat = 20
    }

    // MARK: Shadows

    public enum Shadow {
        /// Subtitle platter / floating overlay shadow (black 35%, radius 16, offset y -7).
        public static let floating = LiquidGlassShadow(
            color: LiquidGlassDesign.shadowColor, opacity: 0.35, radius: 16,
            offset: CGSize(width: 0, height: -7)
        )
        /// Card / drawer shadow (black 20%, radius 10, offset y -4).
        public static let card = LiquidGlassShadow(
            color: LiquidGlassDesign.shadowColor, opacity: 0.20, radius: 10,
            offset: CGSize(width: 0, height: -4)
        )
        /// Compact badge / pill shadow (black 24%, radius 4, offset y -1.5).
        public static let badge = LiquidGlassShadow(
            color: LiquidGlassDesign.shadowColor, opacity: 0.24, radius: 4,
            offset: CGSize(width: 0, height: -1.5)
        )
        /// Explicitly no shadow; clears any existing shadow on `applyLayerSurface`.
        public static let none = LiquidGlassShadow(color: .black, opacity: 0, radius: 0, offset: .zero)
    }

    // MARK: Brand accents (light/dark adaptive)

    public enum Accent {
        public static let indigo = adaptive(0x4F46E5, 0x818CF8)
        public static let indigoHi = adaptive(0x6366F1, 0x93C5FD)
        public static let sky = adaptive(0x06B6D4, 0x22D3EE)
        public static let emerald = adaptive(0x059669, 0x34D399)
        public static let amber = adaptive(0xD97706, 0xFBBF24)
        public static let rose = adaptive(0xE11D48, 0xFB7185)
        public static let purple = adaptive(0x7C3AED, 0xC084FC)

        static func adaptive(_ lightHex: UInt32, _ darkHex: UInt32) -> NSColor {
            LiquidGlassDesign.adaptive(
                light: NSColor(hex: lightHex),
                dark: NSColor(hex: darkHex)
            )
        }
    }

    // MARK: Color helpers

    /// Resolves a (possibly dynamic) NSColor to a CGColor for the given drawing appearance.
    /// With `appearance == nil` the color resolves against the current drawing appearance,
    /// which lets glass surfaces inherit the system light/dark setting.
    public static func resolvedCGColor(_ color: NSColor,
                                       appearance: NSAppearance? = LiquidGlassDesign.appearance) -> CGColor {
        guard let appearance else { return color.cgColor }
        var resolved = color.cgColor
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.cgColor
        }
        return resolved
    }
}
