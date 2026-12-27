import AppKit
import SwiftUI

// SwiftUI glass modifiers: `.liquidGlassSurface` / `.liquidGlassCapsule`.
// macOS 26+ uses the system `.glassEffect(_:in:)`; older systems fall back to a
// `LiquidGlassBackdropView` (`NSVisualEffectView(.hudWindow)` in dark appearance,
// `.underWindowBackground` in light) via `NSViewRepresentable`, plus the same adaptive
// hairline stroke and top highlight overlays. Both paths inherit the environment appearance
// (light/dark) and apply drop shadows to the glass background only, never to content.
// See `LiquidGlassDesign.swift` for conventions.
// SwiftUI's module version is 7.x on the macOS 26 SDK and 8.x on macOS 27 (not 2600), so the
// compiler guard checks `_version: 7` alongside the runtime `#available(macOS 26.0, *)`.

/// Border description for SwiftUI glass surfaces. Supports solid colors and gradients.
public struct LiquidGlassStroke {
    public var style: AnyShapeStyle
    public var width: CGFloat

    public init<S: ShapeStyle>(_ style: S, width: CGFloat = 1) {
        self.style = AnyShapeStyle(style)
        self.width = width
    }

    /// Default hairline: the same adaptive solid token as the AppKit path
    /// (`LiquidGlassDesign.stroke`: white 26% in dark appearance, black 14% in light).
    public static let hairline = LiquidGlassStroke(
        Color(nsColor: LiquidGlassDesign.stroke),
        width: 1
    )
}

public extension LiquidGlassDesign {
    /// SwiftUI default glass tint.
    static var tintColor: Color { Color(nsColor: tint) }
    /// SwiftUI tint for the floating companion capsule / bar.
    static var floatingTintColor: Color { Color(nsColor: floatingTint) }
    /// SwiftUI legibility scrim layered above system glass and below content.
    static var glassScrimColor: Color { Color(nsColor: glassScrim) }
    /// SwiftUI default hairline stroke color.
    static var strokeColor: Color { Color(nsColor: stroke) }
    /// SwiftUI top-edge highlight color.
    static var highlightTopColor: Color { Color(nsColor: highlightTop) }
}

#if canImport(SwiftUI, _version: 7)
@available(macOS 26.0, *)
public extension LiquidGlassDesign {
    /// Builds a native SwiftUI `Glass` configuration from the shared design tokens so the
    /// system Liquid Glass effect, interactive response and morphing animation can be used
    /// directly on macOS 26+.
    static func nativeGlass(
        style: LiquidGlassStyle = .regular,
        tint: Color? = LiquidGlassDesign.tintColor,
        interactive: Bool = false
    ) -> Glass {
        var glass: Glass = style == .regular ? .regular : .clear
        if let tint { glass = glass.tint(tint) }
        if interactive { glass = glass.interactive() }
        return glass
    }
}
#endif

public extension LiquidGlassDesign.Accent {
    static var indigoColor: Color { Color(nsColor: indigo) }
    static var indigoHiColor: Color { Color(nsColor: indigoHi) }
    static var skyColor: Color { Color(nsColor: sky) }
    static var emeraldColor: Color { Color(nsColor: emerald) }
    static var amberColor: Color { Color(nsColor: amber) }
    static var roseColor: Color { Color(nsColor: rose) }
    static var purpleColor: Color { Color(nsColor: purple) }
}

public extension LiquidGlassShadow {
    /// SwiftUI shadow color with `opacity` folded in.
    var swiftUIColor: Color { Color(nsColor: color).opacity(Double(opacity)) }
}

/// Fallback glass background for macOS 13–15: a `LiquidGlassBackdropView` configured with
/// no stroke/highlight (draws `NSVisualEffectView(.hudWindow)` + tint + shadow), reused by
/// the SwiftUI modifiers so the legacy look matches the AppKit primitive.
private struct LiquidGlassFallbackRepresentable: NSViewRepresentable {
    var cornerRadius: CGFloat
    var isCapsule: Bool
    var tint: NSColor?
    var shadow: LiquidGlassShadow?

    func makeNSView(context: Context) -> LiquidGlassBackdropView {
        LiquidGlassBackdropView(
            frame: .zero, cornerRadius: cornerRadius, style: .regular, tint: tint,
            interactive: false, stroke: nil, strokeWidth: 0, showsHighlight: false,
            shadow: shadow, appearance: nil
        )
    }

    func updateNSView(_ nsView: LiquidGlassBackdropView, context: Context) {
        nsView.updateCornerRadius(isCapsule ? LiquidGlassDesign.Radius.capsule : cornerRadius)
        nsView.updateTint(tint)
        nsView.updateShadow(shadow)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LiquidGlassBackdropView,
                      context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? nsView.bounds.width
        let height = proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? nsView.bounds.height
        return CGSize(width: width, height: height)
    }
}

private struct LiquidGlassShadowModifier: ViewModifier {
    let shadow: LiquidGlassShadow?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let shadow, shadow.opacity > 0 {
            content.shadow(
                color: shadow.swiftUIColor,
                radius: shadow.radius,
                x: shadow.offset.width,
                y: -shadow.offset.height
            )
        } else {
            content
        }
    }
}

private struct LiquidGlassStrokeOverlay<S: InsettableShape>: ViewModifier {
    let shape: S
    let stroke: LiquidGlassStroke?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let stroke, stroke.width > 0 {
            content.overlay {
                shape.stroke(stroke.style, lineWidth: stroke.width)
                    .allowsHitTesting(false)
            }
        } else {
            content
        }
    }
}

private struct LiquidGlassHighlightOverlay<S: InsettableShape>: ViewModifier {
    let shape: S
    let showsHighlight: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if showsHighlight {
            content.overlay {
                shape.stroke(
                    LinearGradient(
                        stops: [
                            .init(color: LiquidGlassDesign.highlightTopColor, location: 0),
                            .init(color: Color(nsColor: LiquidGlassDesign.highlightMid), location: 0.3),
                            .init(color: Color(nsColor: LiquidGlassDesign.highlightBottom), location: 0.6),
                        ],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
            }
        } else {
            content
        }
    }
}

private struct LiquidGlassSpecularOverlay<S: InsettableShape>: ViewModifier {
    let shape: S
    let isEnabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content
                .overlay {
                    shape.fill(
                        LinearGradient(
                            stops: [
                                .init(color: Color(nsColor: LiquidGlassDesign.specularSheenTop), location: 0),
                                .init(color: Color(nsColor: LiquidGlassDesign.specularSheenMid), location: 0.34),
                                .init(color: .clear, location: 0.60),
                                .init(color: Color(nsColor: LiquidGlassDesign.specularSheenBottom), location: 1),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .allowsHitTesting(false)
                }
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: Color(nsColor: LiquidGlassDesign.specularRimTop), location: 0),
                                .init(color: Color(nsColor: LiquidGlassDesign.specularRimMid), location: 0.28),
                                .init(color: Color(nsColor: LiquidGlassDesign.specularRimLow), location: 0.60),
                                .init(color: Color(nsColor: LiquidGlassDesign.specularRimBottom), location: 1),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.7
                    )
                    .allowsHitTesting(false)
                }
                .overlay {
                    shape.strokeBorder(Color(nsColor: LiquidGlassDesign.specularRimInner), lineWidth: 0.5)
                        .padding(1.5)
                        .allowsHitTesting(false)
                }
        } else {
            content
        }
    }
}

public extension View {
    /// Layers the Liquid Glass specular sheen and bright glass rim onto this view using the
    /// shared `LiquidGlassDesign` tokens. Shape follows the view bounds, so it tracks animated
    /// morphing surfaces too.
    func liquidGlassSpecularRim<S: InsettableShape>(in shape: S) -> some View {
        modifier(LiquidGlassSpecularOverlay(shape: shape, isEnabled: true))
    }
}

#if canImport(SwiftUI, _version: 7)
@available(macOS 26.0, *)
private func liquidGlass26Body<Content: View, S: InsettableShape>(
    _ content: Content,
    shape: S,
    style: LiquidGlassStyle,
    tint: Color?,
    stroke: LiquidGlassStroke?,
    showsHighlight: Bool,
    shadow: LiquidGlassShadow?,
    interactive: Bool
) -> some View {
    var glass: Glass = style == .regular ? .regular : .clear
    if let tint { glass = glass.tint(tint) }
    if interactive { glass = glass.interactive() }
    // The drop shadow wraps only the glass background layer, never the content, so text
    // and controls stay crisp (matching the AppKit fallback, which shadows only its backdrop).
    return content
        .background {
            shape
                .fill(Color.clear)
                .glassEffect(glass, in: shape)
                .overlay {
                    shape.fill(LiquidGlassDesign.glassScrimColor)
                        .allowsHitTesting(false)
                }
                .modifier(LiquidGlassShadowModifier(shadow: shadow))
                .allowsHitTesting(false)
        }
        .modifier(LiquidGlassStrokeOverlay(shape: shape, stroke: stroke))
        .modifier(LiquidGlassSpecularOverlay(shape: shape, isEnabled: showsHighlight && stroke == nil))
}
#endif

@ViewBuilder
private func liquidGlassFallbackBody<Content: View, S: InsettableShape>(
    _ content: Content,
    shape: S,
    fallbackRadius: CGFloat,
    isCapsule: Bool,
    tint: Color?,
    stroke: LiquidGlassStroke?,
    showsHighlight: Bool,
    shadow: LiquidGlassShadow?
) -> some View {
    content
        .background {
            LiquidGlassFallbackRepresentable(
                cornerRadius: fallbackRadius,
                isCapsule: isCapsule,
                tint: tint.map { NSColor($0) },
                shadow: shadow
            )
            .allowsHitTesting(false)
        }
        .modifier(LiquidGlassStrokeOverlay(shape: shape, stroke: stroke ?? .hairline))
        // An explicit stroke replaces the default hairline and suppresses the top highlight
        // so the top edge never shows a double rim.
        .modifier(LiquidGlassHighlightOverlay(shape: shape, showsHighlight: showsHighlight && stroke == nil))
}

@ViewBuilder
private func liquidGlassSurfaceBody<Content: View, S: InsettableShape>(
    _ content: Content,
    shape: S,
    fallbackRadius: CGFloat,
    isCapsule: Bool,
    style: LiquidGlassStyle,
    tint: Color?,
    stroke: LiquidGlassStroke?,
    showsHighlight: Bool,
    shadow: LiquidGlassShadow?,
    interactive: Bool
) -> some View {
    #if canImport(SwiftUI, _version: 7)
    if #available(macOS 26.0, *) {
        liquidGlass26Body(
            content, shape: shape, style: style, tint: tint, stroke: stroke,
            showsHighlight: showsHighlight, shadow: shadow, interactive: interactive
        )
    } else {
        liquidGlassFallbackBody(
            content, shape: shape, fallbackRadius: fallbackRadius, isCapsule: isCapsule,
            tint: tint, stroke: stroke, showsHighlight: showsHighlight, shadow: shadow
        )
    }
    #else
    liquidGlassFallbackBody(
        content, shape: shape, fallbackRadius: fallbackRadius, isCapsule: isCapsule,
        tint: tint, stroke: stroke, showsHighlight: showsHighlight, shadow: shadow
    )
    #endif
}

public extension View {
    /// Applies the unified Liquid Glass surface to this view (glass drawn behind the content).
    ///
    /// macOS 26+ uses `.glassEffect(.regular/.clear, in: RoundedRectangle)` with optional
    /// `.tint` / `.interactive()` on a background layer. The system glass ships its own rim, so
    /// the default `stroke: nil` adds no border there; pass an explicit `LiquidGlassStroke`
    /// (color or gradient) to draw a business accent border. On macOS 13–15, an
    /// `NSVisualEffectView` fallback (inheriting the environment appearance) is clipped to the
    /// same rounded rect and decorated with the adaptive default hairline (`LiquidGlassStroke.hairline`,
    /// the same solid token as the AppKit path). Overlays never intercept clicks; the content
    /// stays interactive.
    ///
    /// - Parameters:
    ///   - cornerRadius: Corner radius; defaults to `LiquidGlassDesign.Radius.card`.
    ///   - style: `.regular` or `.clear` system glass style.
    ///   - tint: Glass tint; defaults to the adaptive `LiquidGlassDesign.tintColor`. Pass `nil`
    ///     for untinted glass.
    ///   - stroke: Optional explicit stroke drawn on both paths; `nil` means system rim on 26+
    ///     and the default adaptive hairline on the fallback. An explicit stroke replaces the
    ///     default hairline and suppresses the fallback top highlight (no double rim).
    ///   - showsHighlight: Draws the top-edge highlight on the fallback path and the specular
    ///     sheen + bright rim on macOS 26+ when no explicit stroke is given.
    ///   - shadow: Optional drop shadow on the glass background layer only; defaults to
    ///     `LiquidGlassDesign.Shadow.card`. Pass `nil` to disable.
    ///   - interactive: Enables interactive glass feedback on macOS 26+.
    @ViewBuilder
    func liquidGlassSurface(
        cornerRadius: CGFloat = LiquidGlassDesign.Radius.card,
        style: LiquidGlassStyle = .regular,
        tint: Color? = LiquidGlassDesign.tintColor,
        stroke: LiquidGlassStroke? = nil,
        showsHighlight: Bool = true,
        shadow: LiquidGlassShadow? = LiquidGlassDesign.Shadow.card,
        interactive: Bool = false
    ) -> some View {
        liquidGlassSurfaceBody(
            self,
            shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            fallbackRadius: cornerRadius,
            isCapsule: false,
            style: style,
            tint: tint,
            stroke: stroke,
            showsHighlight: showsHighlight,
            shadow: shadow,
            interactive: interactive
        )
    }

    /// Capsule variant of `liquidGlassSurface` for floating bars, toolbars and pills.
    /// Uses `Capsule()` on macOS 26+ and a half-height-radius clipped fallback on older systems.
    @ViewBuilder
    func liquidGlassCapsule(
        style: LiquidGlassStyle = .regular,
        tint: Color? = LiquidGlassDesign.tintColor,
        stroke: LiquidGlassStroke? = nil,
        showsHighlight: Bool = true,
        shadow: LiquidGlassShadow? = LiquidGlassDesign.Shadow.card,
        interactive: Bool = false
    ) -> some View {
        liquidGlassSurfaceBody(
            self,
            shape: Capsule(),
            fallbackRadius: LiquidGlassDesign.Radius.capsule,
            isCapsule: true,
            style: style,
            tint: tint,
            stroke: stroke,
            showsHighlight: showsHighlight,
            shadow: shadow,
            interactive: interactive
        )
    }
}
