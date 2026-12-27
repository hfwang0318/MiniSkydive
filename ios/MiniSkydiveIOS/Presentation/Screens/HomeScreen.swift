import SwiftUI

/// 主页（ChatGPT 语音模式风格，仅语音交互）：
/// - 顶部左侧玻璃圆钮打开侧边栏（设置 / 记录 / 关于），中间仅保留品牌名；
/// - 屏幕中央大号语音球 + 球下方状态文案（待命 / 正在启动 iCTRL… / 聆听 / 思考 / 执行 / 完成 / 失败原因）；
/// - 底部仅保留必要的状态提示：iCTRL 启动进度与可关闭的错误 / 提示条。
///
/// App 只支持语音交互，主页不再提供文字输入框或发送按钮；任务指令只来自持续语音监听。
/// 实时截图预览、步骤记录与历史任务全部收进侧边栏「记录」分组与任务详情页。
struct HomeScreen: View {
    @Bindable var model: AppModel
    var onOpenSidebar: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let diameter = orbDiameter(in: proxy.size)
            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, SkydiveTheme.Spacing.xl)
                    .padding(.top, SkydiveTheme.Spacing.xs)

                Spacer(minLength: SkydiveTheme.Spacing.md)

                orbSection(diameter: diameter)
                    .padding(.horizontal, SkydiveTheme.Spacing.xl)
                    .frame(maxWidth: .infinity)

                Spacer(minLength: SkydiveTheme.Spacing.md)

                bottomSection
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    /// 语音球直径：随屏幕宽度、高度自适应（大屏上限 300pt，小屏下限 132pt）。
    private func orbDiameter(in size: CGSize) -> CGFloat {
        let available = min(size.width * 0.62, size.height * 0.42, 300)
        return max(132, available)
    }

    // MARK: - 顶栏

    private var topBar: some View {
        ZStack {
            HStack {
                Button(action: onOpenSidebar) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(SkydiveTheme.Text.primary)
                        .frame(width: 44, height: 44)
                        .glassCapsule(style: .regular, interactive: true, shadow: .badge)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开侧边栏")
                .accessibilityHint("打开设置、历史任务与关于")
                Spacer(minLength: 0)
            }

            Text("MiniSkydive")
                .font(SkydiveTheme.Typography.headline)
                .foregroundStyle(SkydiveTheme.Text.secondary)
                .accessibilityAddTraits(.isHeader)
        }
    }

    // MARK: - 语音球区

    private func orbSection(diameter: CGFloat) -> some View {
        let orb = model.voiceOrbPresentation
        return VStack(spacing: 20) {
            VoiceOrbView(
                presentation: orb,
                isVoiceOn: model.isVoiceEnabled || model.isStartingVoice,
                diameter: diameter,
                speechLevel: model.voiceInputLevel
            ) {
                model.toggleVoiceOrb()
            }

            VStack(spacing: 6) {
                Text(orb.title)
                    .font(SkydiveTheme.Typography.title3)
                    .foregroundStyle(SkydiveTheme.Text.primary)
                    .multilineTextAlignment(.center)
                    .contentTransition(.opacity)
                if !orb.detail.isEmpty {
                    Text(orb.detail)
                        .font(SkydiveTheme.Typography.subheadline)
                        .foregroundStyle(detailColor(for: orb.phase))
                        .multilineTextAlignment(.center)
                        .lineLimit(orb.phase == .failed ? 4 : 2)
                        .minimumScaleFactor(0.82)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 10)
            .animation(SkydiveTheme.Motion.standard, value: orb)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(orb.title)。\(orb.detail)")
        }
    }

    private func detailColor(for phase: VoiceOrbPhase) -> Color {
        switch phase {
        case .failed:
            return SkydiveTheme.Accent.rose
        case .completed:
            return SkydiveTheme.Accent.emerald
        default:
            return SkydiveTheme.Text.secondary
        }
    }

    // MARK: - 底部状态区（iCTRL 启动进度 + 错误 / 提示横幅）

    private var bottomSection: some View {
        VStack(spacing: SkydiveTheme.Spacing.sm + 2) {
            if let activity = model.ictrlServiceActivityText {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(SkydiveTheme.Accent.indigo)
                    Text(activity)
                        .font(SkydiveTheme.Typography.footnote.weight(.medium))
                        .foregroundStyle(SkydiveTheme.Text.primary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassCapsule(
                    style: .regular,
                    tint: SkydiveTheme.floatingTint,
                    shadow: .badge
                )
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .accessibilityElement(children: .combine)
                .accessibilityLabel(activity)
            }

            if let message = model.statusMessage {
                ErrorBanner(message: message, style: model.statusMessageStyle) {
                    withAnimation(SkydiveTheme.Motion.standard) {
                        model.dismissStatusMessage()
                    }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, SkydiveTheme.Spacing.lg)
        .padding(.bottom, SkydiveTheme.Spacing.lg)
        .animation(SkydiveTheme.Motion.standard, value: model.statusMessage)
        .animation(SkydiveTheme.Motion.standard, value: model.ictrlServiceActivityText)
    }
}

#Preview("主页 · 待命") {
    ZStack {
        SkydiveBackdrop()
        HomeScreen(model: AppModel(container: .live()), onOpenSidebar: {})
    }
}
