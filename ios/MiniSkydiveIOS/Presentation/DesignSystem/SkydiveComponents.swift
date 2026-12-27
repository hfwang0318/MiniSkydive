import SwiftUI
import UIKit

// MARK: - 状态胶囊

/// 状态胶囊的语义状态。
enum StatusPillState: Equatable {
    case ready
    case notReady
    case checking
    case waiting
    case warning

    var color: Color {
        switch self {
        case .ready: return SkydiveTheme.Accent.emerald
        case .notReady: return SkydiveTheme.Accent.rose
        case .checking: return SkydiveTheme.Accent.indigo
        case .waiting: return SkydiveTheme.Accent.amber
        case .warning: return SkydiveTheme.Accent.amber
        }
    }
}

/// 连接 / 模型 / 保活等状态胶囊：状态色点 + 可选图标 + 文本。传入 `action` 时可点按（≥44pt 触摸目标）。
struct StatusPill: View {
    let title: String
    let state: StatusPillState
    var systemImage: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        if let action {
            Button(action: action) {
                pillVisual
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("\(title)，点击刷新")
        } else {
            pillVisual
                .accessibilityElement(children: .combine)
        }
    }

    private var pillVisual: some View {
        HStack(spacing: 6) {
            if state == .checking {
                ProgressView()
                    .controlSize(.mini)
                    .tint(state.color)
                    .frame(width: 10, height: 10)
            } else {
                Circle()
                    .fill(state.color)
                    .frame(width: 8, height: 8)
                    .shadow(color: state.color.opacity(0.65), radius: 3, x: 0, y: 0)
            }
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(state.color)
            }
            Text(title)
                .font(SkydiveTheme.Typography.captionBold)
                .foregroundStyle(SkydiveTheme.Text.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .glassCapsule(style: .regular, shadow: .badge)
    }
}

// MARK: - 玻璃卡片

/// 统一圆角、内边距与阴影的玻璃卡片容器。
struct GlassCard<Content: View>: View {
    var cornerRadius: CGFloat
    var padding: CGFloat
    var shadow: GlassShadow
    private let content: Content

    init(
        cornerRadius: CGFloat = SkydiveTheme.Radius.card,
        padding: CGFloat = SkydiveTheme.Spacing.lg,
        shadow: GlassShadow = .card,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.shadow = shadow
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface(cornerRadius: cornerRadius, shadow: shadow)
    }
}

// MARK: - 玻璃按钮样式

/// 玻璃风格按钮样式：prominent（品牌珊瑚主按钮）/ secondary（玻璃次按钮）/ destructive（警示停止）。
struct GlassButtonStyle: ButtonStyle {
    enum Variant {
        case prominent
        case secondary
        case destructive
    }

    var variant: Variant = .prominent
    var expands: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        GlassButtonBody(configuration: configuration, variant: variant, expands: expands)
    }
}

private struct GlassButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let variant: GlassButtonStyle.Variant
    let expands: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .font(SkydiveTheme.Typography.button)
            .foregroundStyle(foregroundStyle)
            .padding(.horizontal, SkydiveTheme.Spacing.lg)
            .frame(maxWidth: expands ? .infinity : nil)
            .frame(minHeight: 48)
            .background { background }
            .contentShape(RoundedRectangle(cornerRadius: SkydiveTheme.Radius.card, style: .continuous))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.88 : 1) : 0.45)
            .animation(SkydiveTheme.Motion.press, value: configuration.isPressed)
            .animation(SkydiveTheme.Motion.quick, value: isEnabled)
    }

    private var foregroundStyle: Color {
        switch variant {
        case .prominent, .destructive:
            return SkydiveTheme.Text.onAccent
        case .secondary:
            return SkydiveTheme.Text.primary
        }
    }

    @ViewBuilder
    private var background: some View {
        switch variant {
        case .prominent:
            accentBackground(
                top: SkydiveTheme.Accent.coral,
                bottom: SkydiveTheme.Accent.coral.opacity(0.82)
            )
        case .destructive:
            accentBackground(
                top: SkydiveTheme.Accent.rose,
                bottom: SkydiveTheme.Accent.rose.opacity(0.82)
            )
        case .secondary:
            RoundedRectangle(cornerRadius: SkydiveTheme.Radius.card, style: .continuous)
                .fill(Color.clear)
                .glassSurface(
                    cornerRadius: SkydiveTheme.Radius.card,
                    style: .regular,
                    interactive: true,
                    shadow: .badge
                )
        }
    }

    private func accentBackground(top: Color, bottom: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: SkydiveTheme.Radius.card, style: .continuous)
        return shape
            .fill(
                LinearGradient(
                    colors: [top, bottom],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.55), Color.white.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
            }
            .shadow(color: top.opacity(0.32), radius: 10, x: 0, y: 5)
    }
}

// MARK: - 步骤行

extension StepLogEntry.Kind {
    var iconName: String {
        switch self {
        case .info: return "info.circle.fill"
        case .model: return "sparkles"
        case .action: return "hand.tap.fill"
        case .result: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        case .user: return "person.fill"
        }
    }

    var tintColor: Color {
        switch self {
        case .info: return SkydiveTheme.Accent.sky
        case .model: return SkydiveTheme.Accent.indigo
        case .action: return SkydiveTheme.Accent.coral
        case .result: return SkydiveTheme.Accent.emerald
        case .warning: return SkydiveTheme.Accent.amber
        case .error: return SkydiveTheme.Accent.rose
        case .user: return SkydiveTheme.Accent.sky
        }
    }

    var displayName: String {
        switch self {
        case .info: return "信息"
        case .model: return "模型"
        case .action: return "动作"
        case .result: return "结果"
        case .warning: return "提示"
        case .error: return "错误"
        case .user: return "我"
        }
    }
}

/// 步骤日志行：类型图标（带色底） + 文本 + 步骤序号 / 时间。
struct StepRow: View {
    let entry: StepLogEntry

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private var isEmphasized: Bool {
        entry.kind == .error || entry.kind == .warning || entry.kind == .action
    }

    var body: some View {
        HStack(alignment: .top, spacing: SkydiveTheme.Spacing.sm + 2) {
            ZStack {
                Circle()
                    .fill(entry.kind.tintColor.opacity(0.16))
                Image(systemName: entry.kind.iconName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(entry.kind.tintColor)
            }
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.text)
                    .font(isEmphasized ? SkydiveTheme.Typography.footnote.weight(.medium) : SkydiveTheme.Typography.footnote)
                    .foregroundStyle(isEmphasized ? SkydiveTheme.Text.primary : SkydiveTheme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                HStack(spacing: 6) {
                    Text("#\(entry.step)")
                        .font(SkydiveTheme.Typography.mono)
                        .foregroundStyle(entry.kind.tintColor)
                    Text("·")
                        .foregroundStyle(SkydiveTheme.Text.tertiary)
                    Text(entry.kind.displayName)
                        .font(SkydiveTheme.Typography.caption)
                        .foregroundStyle(SkydiveTheme.Text.tertiary)
                    Spacer(minLength: 0)
                    Text(Self.timeFormatter.string(from: entry.timestamp))
                        .font(SkydiveTheme.Typography.mono)
                        .foregroundStyle(SkydiveTheme.Text.tertiary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background {
            if entry.kind == .error || entry.kind == .warning {
                RoundedRectangle(cornerRadius: SkydiveTheme.Radius.small + 2, style: .continuous)
                    .fill(entry.kind.tintColor.opacity(0.10))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("步骤 \(entry.step)，\(entry.kind.displayName)：\(entry.text)")
    }
}

// MARK: - 字幕条

/// 字幕条：显示当前阶段与助手字幕 / 状态文本，文本切换带淡入淡出。
struct CaptionBar: View {
    let text: String
    let phaseTitle: String
    let phaseColor: Color
    let isActive: Bool
    var placeholder: String = "输入任务并点击开始，MiniSkydive 会一边操作一边在这里播报进展。"

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        VStack(alignment: .leading, spacing: SkydiveTheme.Spacing.sm) {
            HStack(spacing: 7) {
                Circle()
                    .fill(phaseColor)
                    .frame(width: 8, height: 8)
                    .shadow(color: phaseColor.opacity(0.6), radius: 3, x: 0, y: 0)
                    .scaleEffect(isActive && pulse && !reduceMotion ? 1.35 : 1.0)
                    .opacity(isActive && pulse && !reduceMotion ? 0.65 : 1.0)
                Text(phaseTitle)
                    .font(SkydiveTheme.Typography.captionBold)
                    .foregroundStyle(phaseColor)
                    .contentTransition(.opacity)
                Spacer(minLength: 0)
                if isActive {
                    Text("进行中")
                        .font(SkydiveTheme.Typography.caption)
                        .foregroundStyle(SkydiveTheme.Text.tertiary)
                }
            }

            Group {
                if text.isEmpty {
                    Text(placeholder)
                        .foregroundStyle(SkydiveTheme.Text.tertiary)
                        .font(SkydiveTheme.Typography.subheadline)
                } else {
                    Text(text)
                        .foregroundStyle(SkydiveTheme.Text.primary)
                        .font(SkydiveTheme.Typography.bodyMedium)
                        .contentTransition(.opacity)
                }
            }
            .lineLimit(4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .id(text.isEmpty ? "__placeholder__" : text)
            .transition(.opacity)
        }
        .padding(SkydiveTheme.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: SkydiveTheme.Radius.card, shadow: .card)
        .animation(SkydiveTheme.Motion.standard, value: text)
        .animation(SkydiveTheme.Motion.standard, value: phaseTitle)
        .onAppear {
            if !reduceMotion {
                withAnimation(SkydiveTheme.Motion.pulse) {
                    pulse = true
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 截图预览

/// 最新截图卡片：解码 `ScreenSnapshot.jpegData` 展示当前手机画面；支持加载 shimmer 与空态占位。
struct ScreenshotPreview: View {
    let snapshot: ScreenSnapshot?
    var isLoading: Bool = false
    var maxImageHeight: CGFloat = 260

    @State private var image: UIImage?
    @State private var isDecoding = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var aspectRatio: CGFloat {
        guard let snapshot, snapshot.pixelWidth > 0, snapshot.pixelHeight > 0 else {
            return 9.0 / 19.5
        }
        return CGFloat(snapshot.pixelWidth) / CGFloat(snapshot.pixelHeight)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SkydiveTheme.Spacing.sm + 2) {
            header
            content
        }
        .padding(SkydiveTheme.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: SkydiveTheme.Radius.card, shadow: .card)
        .task(id: snapshot) {
            await decodeSnapshot()
        }
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(spacing: SkydiveTheme.Spacing.sm) {
            Image(systemName: "iphone.gen3")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(SkydiveTheme.Accent.indigo)
            Text("实时画面")
                .font(SkydiveTheme.Typography.captionBold)
                .foregroundStyle(SkydiveTheme.Text.secondary)
            Spacer(minLength: 0)
            if let snapshot {
                Text("#\(snapshot.sequence) · \(snapshot.pixelWidth)×\(snapshot.pixelHeight)")
                    .font(SkydiveTheme.Typography.mono)
                    .foregroundStyle(SkydiveTheme.Text.tertiary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .frame(maxHeight: maxImageHeight)
                .clipShape(RoundedRectangle(cornerRadius: SkydiveTheme.Radius.small + 4, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: SkydiveTheme.Radius.small + 4, style: .continuous)
                        .strokeBorder(SkydiveTheme.stroke, lineWidth: 0.8)
                }
                .shadow(color: .black.opacity(0.18), radius: 10, x: 0, y: 5)
                .transition(.opacity)
                .accessibilityLabel("最新屏幕截图，第 \(snapshot?.sequence ?? 0) 帧")
        } else if isLoading || (snapshot != nil && isDecoding) {
            ShimmerPlaceholder()
                .frame(maxWidth: .infinity)
                .frame(height: min(220, maxImageHeight))
                .accessibilityLabel("截图加载中")
        } else if snapshot != nil {
            emptyState(
                icon: "photo.badge.exclamationmark",
                title: "截图解码失败",
                subtitle: "下一帧截图会自动替换显示"
            )
        } else {
            emptyState(
                icon: "rectangle.dashed.and.paperclip",
                title: "等待第一张截图",
                subtitle: "开始任务后，这里会实时显示手机画面"
            )
        }
    }

    private func emptyState(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: SkydiveTheme.Spacing.sm) {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(SkydiveTheme.Text.tertiary)
            Text(title)
                .font(SkydiveTheme.Typography.subheadline.weight(.medium))
                .foregroundStyle(SkydiveTheme.Text.secondary)
            Text(subtitle)
                .font(SkydiveTheme.Typography.caption)
                .foregroundStyle(SkydiveTheme.Text.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 150)
        .background {
            RoundedRectangle(cornerRadius: SkydiveTheme.Radius.small + 4, style: .continuous)
                .strokeBorder(
                    SkydiveTheme.strokeSubtle,
                    style: StrokeStyle(lineWidth: 1, dash: [5, 5])
                )
                .background {
                    RoundedRectangle(cornerRadius: SkydiveTheme.Radius.small + 4, style: .continuous)
                        .fill(SkydiveTheme.glassFill.opacity(0.5))
                }
        }
        .accessibilityElement(children: .combine)
    }

    private func decodeSnapshot() async {
        guard let snapshot else {
            image = nil
            isDecoding = false
            return
        }
        if image != nil {
            // 已有画面时先保留旧图，解码完再淡入替换，避免闪烁。
            isDecoding = true
        } else {
            isDecoding = true
        }
        let data = snapshot.jpegData
        let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
            UIImage(data: data)
        }.value
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? .linear(duration: 0.01) : SkydiveTheme.Motion.gentle) {
            if let decoded {
                image = decoded
            } else if self.snapshot?.sequence == snapshot.sequence {
                image = nil
            }
            isDecoding = false
        }
    }
}

/// 加载态 shimmer 占位块。
struct ShimmerPlaceholder: View {
    @State private var phase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SkydiveTheme.Radius.small + 4, style: .continuous)
        shape
            .fill(SkydiveTheme.glassFill.opacity(0.7))
            .overlay {
                if !reduceMotion {
                    GeometryReader { proxy in
                        LinearGradient(
                            colors: [
                                Color.clear,
                                Color.white.opacity(0.38),
                                Color.clear,
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: max(proxy.size.width * 0.55, 1))
                        .offset(x: phase * proxy.size.width * 1.4)
                    }
                    .clipShape(shape)
                }
            }
            .overlay {
                shape.strokeBorder(SkydiveTheme.strokeSubtle, lineWidth: 0.8)
            }
            .onAppear {
                guard !reduceMotion else { return }
                phase = -1
                withAnimation(SkydiveTheme.Motion.shimmer) {
                    phase = 1
                }
            }
    }
}

// MARK: - 错误 / 提示横幅

/// 顶部可见的错误 / 警告提示条，可关闭，不拦截下方内容的点击（仅横幅本身可点）。
struct ErrorBanner: View {
    enum Style {
        case error
        case warning
        case info

        var color: Color {
            switch self {
            case .error: return SkydiveTheme.Accent.rose
            case .warning: return SkydiveTheme.Accent.amber
            case .info: return SkydiveTheme.Accent.indigo
            }
        }

        var icon: String {
            switch self {
            case .error: return "exclamationmark.octagon.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .info: return "info.circle.fill"
            }
        }
    }

    let message: String
    var style: Style = .error
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: SkydiveTheme.Spacing.sm + 2) {
            Image(systemName: style.icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(style.color)
                .padding(.top, 1)

            Text(message)
                .font(SkydiveTheme.Typography.footnote.weight(.medium))
                .foregroundStyle(SkydiveTheme.Text.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(SkydiveTheme.Text.secondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(SkydiveTheme.strokeSubtle))
                }
                .buttonStyle(.plain)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityLabel("关闭提示")
            }
        }
        .padding(.leading, SkydiveTheme.Spacing.md + 2)
        .padding(.trailing, onDismiss == nil ? SkydiveTheme.Spacing.md : 0)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: SkydiveTheme.Radius.card, style: .continuous)
                .fill(style.color.opacity(0.16))
                .allowsHitTesting(false)
        }
        .glassSurface(
            cornerRadius: SkydiveTheme.Radius.card,
            style: .clear,
            tint: style.color.opacity(0.20),
            shadow: .card,
            stroke: style.color.opacity(0.45)
        )
        .accessibilityElement(children: .contain)
    }
}

// MARK: - 预览

#Preview("组件") {
    ZStack {
        SkydiveBackdrop()
        ScrollView {
            VStack(spacing: 14) {
                HStack {
                    StatusPill(title: "引擎已就绪", state: .ready, systemImage: "bolt.horizontal.circle.fill")
                    StatusPill(title: "检查中", state: .checking)
                }
                CaptionBar(text: "正在打开设置并查看 Wi-Fi", phaseTitle: "工作中", phaseColor: SkydiveTheme.Accent.coral, isActive: true)
                ScreenshotPreview(snapshot: nil)
                ErrorBanner(message: "请先在设置中配置模型 Base URL 与 Model", style: .error, onDismiss: {})
                GlassCard {
                    VStack(spacing: 8) {
                        StepRow(entry: StepLogEntry(step: 1, kind: .model, text: "click 100 200"))
                        StepRow(entry: StepLogEntry(step: 1, kind: .result, text: "tap (201, 430)"))
                        StepRow(entry: StepLogEntry(step: 2, kind: .error, text: "执行失败：click 100 200 → 未配对"))
                    }
                }
                Button("开始任务") {}.buttonStyle(GlassButtonStyle(variant: .prominent, expands: true))
            }
            .padding()
        }
    }
}
