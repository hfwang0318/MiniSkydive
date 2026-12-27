import AppKit
import QuartzCore

// AppKit glass primitives: `makeBackdrop`, `updateCornerRadius` and the CALayer surface
// helper. See `LiquidGlassDesign.swift` for the design conventions and token usage.

private let highlightLayerName = "liquidGlass.highlight"
private let highlightLineWidth: CGFloat = 1.2

private func clampedRadius(_ radius: CGFloat, in rect: CGRect) -> CGFloat {
    let limit = max(0, min(rect.width, rect.height) / 2)
    return max(0, min(radius, limit))
}

private func roundedPath(in rect: CGRect, cornerRadius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
}

private func highlightGradientColors(appearance: NSAppearance?) -> [CGColor] {
    [
        LiquidGlassDesign.resolvedCGColor(LiquidGlassDesign.highlightTop, appearance: appearance),
        LiquidGlassDesign.resolvedCGColor(LiquidGlassDesign.highlightMid, appearance: appearance),
        LiquidGlassDesign.resolvedCGColor(LiquidGlassDesign.highlightBottom, appearance: appearance),
    ]
}

/// Top-edge rim highlight: a gradient border masked to the rounded outline, so it stays
/// inside `bounds` and is unaffected by the host layer's `masksToBounds`.
private func makeHighlightLayer(appearance: NSAppearance?) -> CAGradientLayer {
    let gradient = CAGradientLayer()
    gradient.name = highlightLayerName
    gradient.colors = highlightGradientColors(appearance: appearance)
    gradient.locations = [0, 0.34, 1]
    gradient.startPoint = CGPoint(x: 0.5, y: 1)
    gradient.endPoint = CGPoint(x: 0.5, y: 0.42)
    gradient.zPosition = 1
    let mask = CAShapeLayer()
    mask.fillColor = nil
    mask.strokeColor = NSColor.white.cgColor
    mask.lineWidth = highlightLineWidth
    gradient.mask = mask
    return gradient
}

private func layoutHighlightLayer(_ gradient: CAGradientLayer, bounds rect: CGRect, cornerRadius: CGFloat) {
    gradient.frame = rect
    guard let mask = gradient.mask as? CAShapeLayer else { return }
    mask.frame = CGRect(origin: .zero, size: rect.size)
    let inset = highlightLineWidth / 2
    let strokeRect = rect.insetBy(dx: inset, dy: inset)
    guard strokeRect.width > 0, strokeRect.height > 0 else {
        mask.path = nil
        return
    }
    mask.path = roundedPath(in: strokeRect, cornerRadius: max(0, cornerRadius - inset))
}

/// Host view for `makeBackdrop`. Holds the system glass (or `NSVisualEffectView` fallback)
/// plus tint, hairline border, top highlight and an optional drop shadow on the unclipped
/// container layer, so callers can insert a single view at the bottom of their hierarchy
/// and keep placing controls as siblings above it.
///
/// The backdrop is decorative: it never accepts hit testing, so controls above or around it
/// stay clickable on every macOS version.
final class LiquidGlassBackdropView: NSView {
    let glassView: NSView
    private let isSystemGlass: Bool
    private let interactive: Bool
    private let appearanceOverride: NSAppearance?
    private let tintLayer = CALayer()
    private let borderLayer = CAShapeLayer()
    private let highlightLayer: CAGradientLayer?
    private let stroke: NSColor?
    private let strokeWidth: CGFloat
    private var tint: NSColor?
    private var dropShadow: LiquidGlassShadow?
    private var cornerRadius: CGFloat

    init(frame frameRect: NSRect, cornerRadius: CGFloat, style: LiquidGlassStyle, tint: NSColor?,
         interactive: Bool, stroke: NSColor?, strokeWidth: CGFloat, showsHighlight: Bool,
         shadow: LiquidGlassShadow?, appearance: NSAppearance?) {
        let made = LiquidGlassBackdropView.makeGlassView(
            cornerRadius: cornerRadius, style: style, tint: tint, interactive: interactive
        )
        self.glassView = made.view
        self.isSystemGlass = made.isSystem
        self.interactive = interactive
        self.appearanceOverride = appearance
        self.tint = tint
        self.dropShadow = shadow
        self.cornerRadius = max(0, cornerRadius)
        // Same rule as the SwiftUI modifiers: the default token (or nil) leans on the system
        // glass rim on macOS 26+; the legacy path draws the token hairline and top highlight.
        // An explicit custom stroke draws on both paths and suppresses the top highlight so
        // the rim is never doubled.
        let isDefaultStroke = stroke == nil || stroke === LiquidGlassDesign.stroke
        let usesSystemRim = made.isSystem && isDefaultStroke
        self.stroke = usesSystemRim ? nil : stroke
        self.strokeWidth = strokeWidth
        let highlightAllowed = !made.isSystem && showsHighlight && isDefaultStroke
        let resolving = appearance ?? NSAppearance(named: .aqua)
        self.highlightLayer = highlightAllowed ? makeHighlightLayer(appearance: resolving) : nil
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) { nil }

    /// Decorative glass never intercepts events; interactive glass on macOS 27+ keeps its
    /// system hit testing so `effectIsInteractive` still works when explicitly requested.
    override func hitTest(_ point: NSPoint) -> NSView? {
        interactive ? super.hitTest(point) : nil
    }

    private static func makeGlassView(cornerRadius: CGFloat, style: LiquidGlassStyle,
                                      tint: NSColor?, interactive: Bool) -> (view: NSView, isSystem: Bool) {
        #if canImport(AppKit, _version: 2600)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: .zero)
            glass.style = style == .regular ? .regular : .clear
            glass.cornerRadius = max(0, cornerRadius)
            glass.tintColor = tint
            #if canImport(AppKit, _version: 2700)
            if #available(macOS 27.0, *), interactive {
                glass.effectIsInteractive = true
            }
            #endif
            return (glass, true)
        }
        #endif
        let blur = NSVisualEffectView(frame: .zero)
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        return (blur, false)
    }

    private var resolvingAppearance: NSAppearance {
        appearanceOverride ?? effectiveAppearance
    }

    private func configure() {
        if let appearanceOverride {
            appearance = appearanceOverride
        }
        wantsLayer = true
        guard let root = layer else { return }
        root.masksToBounds = false

        if let appearanceOverride {
            glassView.appearance = appearanceOverride
        }
        glassView.wantsLayer = true
        glassView.autoresizingMask = [.width, .height]
        addSubview(glassView)
        glassView.layer?.masksToBounds = true
        syncFallbackMaterial()

        if !isSystemGlass, tint != nil {
            tintLayer.name = "liquidGlass.tint"
            tintLayer.masksToBounds = true
            root.addSublayer(tintLayer)
        }
        if stroke != nil, strokeWidth > 0 {
            borderLayer.name = "liquidGlass.border"
            borderLayer.fillColor = nil
            borderLayer.lineWidth = strokeWidth
            root.addSublayer(borderLayer)
        }
        if let highlightLayer {
            root.addSublayer(highlightLayer)
        }
        refreshAppearanceDependentColors()
        updateContentsScale()
        applyShadow()
        syncGeometry()
    }

    override func layout() {
        super.layout()
        syncGeometry()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncGeometry()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateContentsScale()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearanceDependentColors()
        syncGeometry()
    }

    private func updateContentsScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        borderLayer.contentsScale = scale
        highlightLayer?.contentsScale = scale
        (highlightLayer?.mask as? CAShapeLayer)?.contentsScale = scale
    }

    /// The fallback material adapts to the resolved appearance: `.hudWindow` stays dark for
    /// overlays and dark mode, `.underWindowBackground` keeps light-mode windows readable.
    private func syncFallbackMaterial() {
        guard !isSystemGlass, let blur = glassView as? NSVisualEffectView else { return }
        let dark = appearanceOverride.map(LiquidGlassDesign.isDark)
            ?? LiquidGlassDesign.isDark(effectiveAppearance)
        blur.material = dark ? .hudWindow : .underWindowBackground
    }

    private func refreshAppearanceDependentColors() {
        syncFallbackMaterial()
        let appearance = resolvingAppearance
        if tintLayer.superlayer != nil, let tint {
            tintLayer.backgroundColor = LiquidGlassDesign.resolvedCGColor(tint, appearance: appearance)
        }
        if borderLayer.superlayer != nil, let stroke {
            borderLayer.strokeColor = LiquidGlassDesign.resolvedCGColor(stroke, appearance: appearance)
        }
        highlightLayer?.colors = highlightGradientColors(appearance: appearance)
    }

    private func applyShadow() {
        guard let root = layer else { return }
        let shadow = dropShadow ?? LiquidGlassDesign.Shadow.none
        root.shadowColor = LiquidGlassDesign.resolvedCGColor(shadow.color, appearance: nil)
        root.shadowOpacity = shadow.opacity
        root.shadowRadius = shadow.radius
        root.shadowOffset = shadow.offset
        if shadow.opacity <= 0 {
            root.shadowPath = nil
        }
    }

    private func syncGeometry() {
        let rect = CGRect(origin: .zero, size: bounds.size)
        let radius = clampedRadius(cornerRadius, in: rect)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = radius
        glassView.frame = bounds
        glassView.layer?.cornerRadius = radius
        glassView.layer?.masksToBounds = true
        if isSystemGlass {
            #if canImport(AppKit, _version: 2600)
            if #available(macOS 26.0, *), let glass = glassView as? NSGlassEffectView {
                glass.cornerRadius = radius
            }
            #endif
        }
        if tintLayer.superlayer != nil {
            tintLayer.frame = rect
            tintLayer.cornerRadius = radius
        }
        if borderLayer.superlayer != nil {
            borderLayer.frame = rect
            let inset = strokeWidth / 2
            let strokeRect = rect.insetBy(dx: inset, dy: inset)
            borderLayer.path = strokeRect.width > 0 && strokeRect.height > 0
                ? roundedPath(in: strokeRect, cornerRadius: max(0, radius - inset))
                : nil
        }
        if let highlightLayer {
            layoutHighlightLayer(highlightLayer, bounds: rect, cornerRadius: radius)
        }
        if let dropShadow, dropShadow.opacity > 0 {
            layer?.shadowPath = roundedPath(in: rect, cornerRadius: radius)
        } else {
            layer?.shadowPath = nil
        }
        CATransaction.commit()
    }

    func updateCornerRadius(_ radius: CGFloat) {
        cornerRadius = max(0, radius)
        syncGeometry()
    }

    func updateTint(_ newTint: NSColor?) {
        guard !sameColor(tint, newTint) else { return }
        tint = newTint
        if isSystemGlass {
            #if canImport(AppKit, _version: 2600)
            if #available(macOS 26.0, *), let glass = glassView as? NSGlassEffectView {
                glass.tintColor = newTint
            }
            #endif
        } else {
            if let newTint {
                if tintLayer.superlayer == nil, let glassLayer = glassView.layer {
                    tintLayer.name = "liquidGlass.tint"
                    tintLayer.masksToBounds = true
                    layer?.insertSublayer(tintLayer, above: glassLayer)
                }
                tintLayer.backgroundColor = LiquidGlassDesign.resolvedCGColor(
                    newTint, appearance: resolvingAppearance
                )
            } else {
                tintLayer.removeFromSuperlayer()
            }
            syncGeometry()
        }
    }

    func updateShadow(_ newShadow: LiquidGlassShadow?) {
        dropShadow = newShadow
        applyShadow()
        syncGeometry()
    }

    private func sameColor(_ lhs: NSColor?, _ rhs: NSColor?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (l?, r?): return l.isEqual(r)
        default: return false
        }
    }
}

public extension LiquidGlassDesign {
    /// Creates a glass backdrop view to insert at the bottom of a host view.
    ///
    /// On macOS 26+ this wraps `NSGlassEffectView`; on macOS 13–15 it falls back to
    /// `NSVisualEffectView(.hudWindow)` in dark mode or `.underWindowBackground` in light mode
    /// plus the same adaptive tint, stroke, highlight and shadow. The returned view is
    /// decorative (`hitTest` returns `nil`), so put interactive controls as siblings above it.
    ///
    /// - Parameters:
    ///   - frame: Initial frame in the host's coordinates.
    ///   - cornerRadius: Corner radius; clamped to half the smaller dimension at render time.
    ///   - style: `.regular` or `.clear` system glass style (fallback ignores it).
    ///   - tint: Glass tint; defaults to the adaptive `LiquidGlassDesign.tint`. Pass `nil` for untinted glass.
    ///   - stroke: Hairline border color; defaults to the adaptive `LiquidGlassDesign.stroke`.
    ///     On macOS 26+ the default token (or `nil`) relies on the system glass rim and draws
    ///     no extra border; on macOS 13–15 it draws the token hairline. Pass `nil` to omit the
    ///     fallback border, or an explicit custom color to draw on both paths (which also
    ///     suppresses the top highlight).
    ///   - strokeWidth: Border width in points.
    ///   - showsHighlight: Draws the top-edge gradient rim on the fallback path (macOS 26+
    ///     relies on the system rim) when using the default hairline.
    ///   - shadow: Optional drop shadow drawn outside the clipped glass; see `Shadow` presets.
    ///   - interactive: Enables `NSGlassEffectView.effectIsInteractive` on macOS 27+.
    ///   - appearance: Appearance override; `nil` (default) inherits the system/environment
    ///     appearance. Overlays pass `LiquidGlassDesign.darkAppearance`.
    @discardableResult
    static func makeBackdrop(
        frame: NSRect = .zero,
        cornerRadius: CGFloat = Radius.panel,
        style: LiquidGlassStyle = .regular,
        tint: NSColor? = LiquidGlassDesign.tint,
        stroke: NSColor? = LiquidGlassDesign.stroke,
        strokeWidth: CGFloat = 1,
        showsHighlight: Bool = true,
        shadow: LiquidGlassShadow? = nil,
        interactive: Bool = false,
        appearance: NSAppearance? = LiquidGlassDesign.appearance
    ) -> NSView {
        LiquidGlassBackdropView(
            frame: frame, cornerRadius: cornerRadius, style: style, tint: tint,
            interactive: interactive, stroke: stroke, strokeWidth: strokeWidth,
            showsHighlight: showsHighlight, shadow: shadow, appearance: appearance
        )
    }

    /// Updates the corner radius of a view returned by `makeBackdrop` without implicit
    /// animations, so per-frame spring resizes do not leave a ghosted corner or shadow
    /// silhouette. Raw `NSGlassEffectView` / `NSVisualEffectView` views are also supported:
    /// their layer corner radius and `masksToBounds` are kept in sync (plus
    /// `NSGlassEffectView.cornerRadius` on macOS 26+).
    static func updateCornerRadius(of view: NSView, to radius: CGFloat) {
        if let backdrop = view as? LiquidGlassBackdropView {
            backdrop.updateCornerRadius(radius)
            return
        }
        let clamped = clampedRadius(radius, in: view.bounds)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.wantsLayer = true
        view.layer?.cornerRadius = clamped
        view.layer?.masksToBounds = true
        #if canImport(AppKit, _version: 2600)
        if #available(macOS 26.0, *), let glass = view as? NSGlassEffectView {
            glass.cornerRadius = clamped
        }
        #endif
        CATransaction.commit()
    }

    /// Applies the unified glass surface look to any `CALayer` (badges, pills, ripple halos).
    ///
    /// Sets the corner radius, hairline border, optional background tint, optional drop shadow
    /// and an optional top-edge highlight sublayer, which is inserted above existing content.
    /// The highlight rim is drawn inside `bounds`, so it is never clipped by `masksToBounds`.
    /// A drop shadow is still clipped when the layer itself has `masksToBounds == true`; in that
    /// case put the shadow on an unclipped parent layer or pass it to `makeBackdrop`.
    /// Passing `shadow: nil` leaves any existing shadow untouched; use `Shadow.none` to clear it.
    /// Colors resolve against `appearance` (default: environment/current drawing appearance);
    /// overlays pass `LiquidGlassDesign.darkAppearance`.
    ///
    /// - Returns: The highlight sublayer, or `nil` when `showsHighlight` is false.
    @discardableResult
    static func applyLayerSurface(
        to layer: CALayer,
        cornerRadius: CGFloat,
        bounds: CGRect? = nil,
        tint: NSColor? = nil,
        stroke: NSColor? = LiquidGlassDesign.stroke,
        strokeWidth: CGFloat = 1,
        showsHighlight: Bool = true,
        shadow: LiquidGlassShadow? = nil,
        appearance: NSAppearance? = LiquidGlassDesign.appearance
    ) -> CALayer? {
        let rect = CGRect(origin: .zero, size: (bounds ?? layer.bounds).size)
        let radius = clampedRadius(cornerRadius, in: rect)
        layer.cornerRadius = radius
        if let stroke, strokeWidth > 0 {
            layer.borderWidth = strokeWidth
            layer.borderColor = resolvedCGColor(stroke, appearance: appearance)
        } else {
            layer.borderWidth = 0
            layer.borderColor = nil
        }
        if let tint {
            layer.backgroundColor = resolvedCGColor(tint, appearance: appearance)
        }
        if let shadow {
            if shadow.opacity > 0 {
                layer.shadowColor = resolvedCGColor(shadow.color, appearance: appearance)
                layer.shadowOpacity = shadow.opacity
                layer.shadowRadius = shadow.radius
                layer.shadowOffset = shadow.offset
                layer.shadowPath = roundedPath(in: rect, cornerRadius: radius)
            } else {
                layer.shadowOpacity = 0
                layer.shadowPath = nil
            }
        }
        let existing = layer.sublayers?.first { $0.name == highlightLayerName } as? CAGradientLayer
        if showsHighlight {
            let gradient = existing ?? makeHighlightLayer(appearance: appearance)
            if gradient.superlayer !== layer {
                layer.addSublayer(gradient)
            }
            gradient.colors = highlightGradientColors(appearance: appearance)
            gradient.contentsScale = layer.contentsScale
            (gradient.mask as? CAShapeLayer)?.contentsScale = layer.contentsScale
            layoutHighlightLayer(gradient, bounds: rect, cornerRadius: radius)
            return gradient
        }
        existing?.removeFromSuperlayer()
        return nil
    }
}
