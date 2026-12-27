import SwiftUI

// MARK: - 玻璃样式

/// 玻璃材质档位。`.regular` 是日常卡片/栏位的默认；`.clear` 更通透，适合覆盖在内容上的小控件。
enum GlassStyle: Equatable {
    case regular
    case clear
}

/// 玻璃表面的阴影档位。
enum GlassShadow: Equatable {
    case card
    case floating
    case badge
    case none

    var token: SkydiveTheme.ShadowToken? {
        switch self {
        case .card: return SkydiveTheme.Shadow.card
        case .floating: return SkydiveTheme.Shadow.floating
        case .badge: return SkydiveTheme.Shadow.badge
        case .none: return nil
        }
    }
}

// MARK: - 阴影修饰

private struct GlassShadowModifier: ViewModifier {
    let token: SkydiveTheme.ShadowToken?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let token, token.opacity > 0 {
            content.shadow(
                color: token.resolvedColor,
                radius: token.radius,
                x: token.x,
                y: token.y
            )
        } else {
            content
        }
    }
}

// MARK: - 玻璃表面修饰符

extension View {
    /// 给视图套上统一的液态玻璃表面（玻璃绘制在内容之下）。
    ///
    /// - iOS 26+：使用系统原生 Liquid Glass（`glassEffect(_:in:)`），可叠加 `.tint` 与
    ///   `.interactive()`；阴影只加在玻璃背景层上，文字保持清晰。
    /// - iOS 17.4–18.x：回退为 `.ultraThinMaterial` + 自适应半透明 tint 填充 + 发丝描边
    ///   + 顶部高光渐变，尽量接近原生玻璃质感。
    ///
    /// - Parameters:
    ///   - cornerRadius: 圆角，默认 `SkydiveTheme.Radius.card`（16）。
    ///   - style: `.regular` / `.clear`。
    ///   - tint: 玻璃色调；`nil` 使用主题默认蓝黑玻璃 tint。
    ///   - interactive: iOS 26+ 开启交互式玻璃反馈（按压/触摸响应）。
    ///   - shadow: 阴影档位，默认 `.card`。
    ///   - stroke: 显式描边颜色；`nil` 使用主题默认发丝描边（iOS 26+ 系统玻璃自带边缘时不额外绘制）。
    @ViewBuilder
    func glassSurface(
        cornerRadius: CGFloat = SkydiveTheme.Radius.card,
        style: GlassStyle = .regular,
        tint: Color? = nil,
        interactive: Bool = false,
        shadow: GlassShadow = .card,
        stroke: Color? = nil
    ) -> some View {
        if #available(iOS 26.0, *) {
            glassSurfaceNative(
                cornerRadius: cornerRadius,
                style: style,
                tint: tint,
                interactive: interactive,
                shadow: shadow,
                stroke: stroke
            )
        } else {
            glassSurfaceLegacy(
                cornerRadius: cornerRadius,
                tint: tint,
                shadow: shadow,
                stroke: stroke
            )
        }
    }

    /// 胶囊形玻璃表面（状态胶囊、悬浮按钮等）。
    @ViewBuilder
    func glassCapsule(
        style: GlassStyle = .regular,
        tint: Color? = nil,
        interactive: Bool = false,
        shadow: GlassShadow = .badge,
        stroke: Color? = nil
    ) -> some View {
        if #available(iOS 26.0, *) {
            glassCapsuleNative(
                style: style,
                tint: tint,
                interactive: interactive,
                shadow: shadow,
                stroke: stroke
            )
        } else {
            glassCapsuleLegacy(
                tint: tint,
                shadow: shadow,
                stroke: stroke
            )
        }
    }

    // MARK: iOS 26+ 原生 Liquid Glass

    @available(iOS 26.0, *)
    private func makeNativeGlass(style: GlassStyle, tint: Color?, interactive: Bool) -> Glass {
        var glass: Glass = style == .regular ? .regular : .clear
        glass = glass.tint(tint ?? SkydiveTheme.glassTint)
        if interactive {
            glass = glass.interactive()
        }
        return glass
    }

    @available(iOS 26.0, *)
    private func glassSurfaceNative(
        cornerRadius: CGFloat,
        style: GlassStyle,
        tint: Color?,
        interactive: Bool,
        shadow: GlassShadow,
        stroke: Color?
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let glass = makeNativeGlass(style: style, tint: tint, interactive: interactive)
        return self
            .background {
                shape
                    .fill(Color.clear)
                    .glassEffect(glass, in: shape)
                    .overlay {
                        // 深色模式下系统玻璃采样亮色背景会偏亮，叠一层很轻的遮罩保证文字可读。
                        shape.fill(SkydiveTheme.glassScrim)
                            .allowsHitTesting(false)
                    }
                    .modifier(GlassShadowModifier(token: shadow.token))
                    .allowsHitTesting(false)
            }
            .overlay {
                if let stroke {
                    shape.strokeBorder(stroke, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
    }

    @available(iOS 26.0, *)
    private func glassCapsuleNative(
        style: GlassStyle,
        tint: Color?,
        interactive: Bool,
        shadow: GlassShadow,
        stroke: Color?
    ) -> some View {
        let glass = makeNativeGlass(style: style, tint: tint, interactive: interactive)
        return self
            .background {
                Capsule(style: .continuous)
                    .fill(Color.clear)
                    .glassEffect(glass, in: Capsule(style: .continuous))
                    .overlay {
                        Capsule(style: .continuous)
                            .fill(SkydiveTheme.glassScrim)
                            .allowsHitTesting(false)
                    }
                    .modifier(GlassShadowModifier(token: shadow.token))
                    .allowsHitTesting(false)
            }
            .overlay {
                if let stroke {
                    Capsule(style: .continuous)
                        .strokeBorder(stroke, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
    }

    // MARK: iOS 17.4–18.x 回退（材质 + tint + 发丝描边 + 顶部高光）

    private func glassSurfaceLegacy(
        cornerRadius: CGFloat,
        tint: Color?,
        shadow: GlassShadow,
        stroke: Color?
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background {
                legacyGlassBackground(shape: shape, cornerRadius: cornerRadius, tint: tint, shadow: shadow)
            }
            .overlay {
                // 发丝描边
                shape.strokeBorder(stroke ?? SkydiveTheme.stroke, lineWidth: 0.8)
                    .allowsHitTesting(false)
            }
    }

    private func glassCapsuleLegacy(
        tint: Color?,
        shadow: GlassShadow,
        stroke: Color?
    ) -> some View {
        let shape = Capsule(style: .continuous)
        return self
            .background {
                legacyGlassBackground(shape: shape, cornerRadius: SkydiveTheme.Radius.capsule, tint: tint, shadow: shadow)
            }
            .overlay {
                shape.strokeBorder(stroke ?? SkydiveTheme.stroke, lineWidth: 0.8)
                    .allowsHitTesting(false)
            }
    }

    private func legacyGlassBackground<S: InsettableShape>(
        shape: S,
        cornerRadius: CGFloat,
        tint: Color?,
        shadow: GlassShadow
    ) -> some View {
        let effectiveTint = tint ?? SkydiveTheme.glassTint
        return shape
            .fill(.ultraThinMaterial)
            .overlay {
                shape.fill(SkydiveTheme.glassFill)
            }
            .overlay {
                shape.fill(effectiveTint)
            }
            .overlay {
                // 顶部高光：从顶边向下渐隐的白色光泽，模拟玻璃弧面。
                shape.fill(
                    LinearGradient(
                        stops: [
                            .init(color: SkydiveTheme.highlightTop, location: 0),
                            .init(color: SkydiveTheme.highlightMid, location: 0.22),
                            .init(color: .clear, location: 0.55),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .opacity(0.55)
            }
            .overlay {
                // 边缘高光描边（顶部亮、底部淡），增强玻璃厚度感。
                shape.strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: SkydiveTheme.highlightTop.opacity(0.55), location: 0),
                            .init(color: SkydiveTheme.highlightMid, location: 0.35),
                            .init(color: .clear, location: 0.65),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
            }
            .compositingGroup()
            .modifier(GlassShadowModifier(token: shadow.token))
            .allowsHitTesting(false)
    }
}

// MARK: - iOS 26 GlassEffectContainer 兼容包装

/// 包裹需要合并/形变的玻璃控件组：iOS 26+ 使用原生 `GlassEffectContainer`，
/// 旧系统退化为普通 `Group`（视觉由各控件自己的 `glassSurface` 保证）。
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat?
    private let content: () -> Content

    init(spacing: CGFloat? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            Group {
                content()
            }
        }
    }
}
