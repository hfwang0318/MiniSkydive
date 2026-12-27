import SwiftUI
import UIKit

/// 主页左侧滑出边栏（液态玻璃 + 遮罩）：
/// - 顶栏：品牌、当前分组说明、关闭按钮；
/// - 分组切换：历史（排在第一位） / 设置 / 关于；
/// - 历史：当前会话（实时截图 / 步骤 / 清空）与可点击进入详情页的历史任务列表；
/// - 设置：iCTRL、模型、ASR、后台保活（全部设置收拢于此）；
/// - 关于：版本、许可与使用说明。
struct SidebarView: View {
    let model: AppModel
    @Binding var sidebar: SidebarState
    var onClose: () -> Void
    var onOpenRecord: (UUID) -> Void

    @State private var editor: SettingsEditor

    init(model: AppModel,
         sidebar: Binding<SidebarState>,
         onClose: @escaping () -> Void,
         onOpenRecord: @escaping (UUID) -> Void) {
        self.model = model
        self._sidebar = sidebar
        self.onClose = onClose
        self.onOpenRecord = onOpenRecord
        self._editor = State(initialValue: SettingsEditor(model: model))
    }

    var body: some View {
        ZStack {
            SidebarGlassBackground()
            VStack(spacing: 0) {
                header
                tabBar
                    .padding(.horizontal, SkydiveTheme.Spacing.lg)
                    .padding(.bottom, SkydiveTheme.Spacing.sm)
                panelContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            editor.reload()
        }
        .onChange(of: sidebar.selectedTab) { oldTab, newTab in
            if oldTab == .settings, newTab != .settings {
                editor.commit()
            }
            dismissKeyboard()
        }
        .onDisappear {
            editor.commit()
        }
    }

    // MARK: - 顶栏与分组

    private var header: some View {
        HStack(alignment: .center, spacing: SkydiveTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text("MiniSkydive")
                    .font(SkydiveTheme.Typography.title)
                    .foregroundStyle(SkydiveTheme.Text.primary)
                Text(headerSubtitle)
                    .font(SkydiveTheme.Typography.caption)
                    .foregroundStyle(SkydiveTheme.Text.tertiary)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 0)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(SkydiveTheme.Text.primary)
                    .frame(width: 40, height: 40)
                    .glassCapsule(style: .regular, interactive: true, shadow: .badge)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭侧边栏")
        }
        .padding(.horizontal, SkydiveTheme.Spacing.xl)
        .padding(.top, SkydiveTheme.Spacing.md)
        .padding(.bottom, SkydiveTheme.Spacing.sm + 2)
    }

    private var headerSubtitle: String {
        switch sidebar.selectedTab {
        case .settings: return "所有设置都在这里，修改会自动保存"
        case .records: return "当前会话与历史任务"
        case .about: return "版本与使用说明"
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(SidebarTab.allCases) { tab in
                let selected = sidebar.selectedTab == tab
                Button {
                    select(tab)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.systemImage)
                            .font(.system(size: 12, weight: .semibold))
                        Text(tab.title)
                            .font(SkydiveTheme.Typography.footnote.weight(.semibold))
                    }
                    .foregroundStyle(selected ? SkydiveTheme.Text.primary : SkydiveTheme.Text.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background {
                        if selected {
                            Capsule(style: .continuous)
                                .fill(SkydiveTheme.Accent.coral.opacity(0.16))
                        }
                    }
                    .overlay {
                        if selected {
                            Capsule(style: .continuous)
                                .strokeBorder(SkydiveTheme.Accent.coral.opacity(0.36), lineWidth: 0.9)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
            }
        }
        .padding(4)
        .glassCapsule(style: .regular, shadow: .badge)
    }

    @ViewBuilder
    private var panelContent: some View {
        switch sidebar.selectedTab {
        case .settings:
            SettingsPanel(model: model, editor: editor)
        case .records:
            RecordsPanel(model: model) { recordID in
                dismissKeyboard()
                onOpenRecord(recordID)
            }
        case .about:
            AboutPanel()
        }
    }

    // MARK: - 动作

    private func select(_ tab: SidebarTab) {
        guard sidebar.selectedTab != tab else { return }
        withAnimation(SkydiveTheme.Motion.quick) {
            sidebar.select(tab)
        }
    }

    private func close() {
        editor.commit()
        dismissKeyboard()
        onClose()
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }
}

// MARK: - 侧边栏背景材质

/// 侧边栏背景：iOS 26+ 原生 Liquid Glass（`glassEffect(_:in:)`），旧系统回退 `.ultraThinMaterial` +
/// 自适应 tint + 顶部高光 + 发丝描边 + 阴影；左侧贴合屏幕边缘、右侧大圆角。
private struct SidebarGlassBackground: View {
    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 30,
            topTrailingRadius: 30,
            style: .continuous
        )
    }

    var body: some View {
        Group {
            if #available(iOS 26.0, *) {
                nativeGlass
            } else {
                legacyGlass
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @available(iOS 26.0, *)
    private var nativeGlass: some View {
        shape
            .fill(Color.clear)
            .glassEffect(.regular.tint(SkydiveTheme.glassTint), in: shape)
            .overlay {
                shape.fill(SkydiveTheme.panelScrim)
            }
            .overlay {
                shape.strokeBorder(SkydiveTheme.strokeSubtle, lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.28), radius: 24, x: 8, y: 0)
    }

    private var legacyGlass: some View {
        shape
            .fill(.ultraThinMaterial)
            .overlay {
                shape.fill(SkydiveTheme.panelFill)
            }
            .overlay {
                shape.fill(
                    LinearGradient(
                        stops: [
                            .init(color: SkydiveTheme.highlightTop.opacity(0.30), location: 0),
                            .init(color: .clear, location: 0.45),
                        ],
                        startPoint: .topTrailing,
                        endPoint: .bottomLeading
                    )
                )
            }
            .overlay {
                shape.strokeBorder(SkydiveTheme.strokeSubtle, lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.24), radius: 24, x: 8, y: 0)
    }
}
