import SwiftUI

/// 侧边栏「关于」分组：应用标识、版本信息、许可与使用说明。
struct AboutPanel: View {
    private var shortVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    private var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    private var versionText: String {
        "\(shortVersion)（\(buildNumber)）"
    }

    private var bundleID: String {
        Bundle.main.bundleIdentifier ?? "ai.miniskydive.ios"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: SkydiveTheme.Spacing.lg) {
                identityCard
                infoCard
                guideCard
                footerNote
            }
            .padding(.horizontal, SkydiveTheme.Spacing.lg)
            .padding(.top, SkydiveTheme.Spacing.xs)
            .padding(.bottom, SkydiveTheme.Spacing.xxl)
        }
    }

    private var identityCard: some View {
        GlassCard(padding: SkydiveTheme.Spacing.xl, shadow: .card) {
            VStack(spacing: SkydiveTheme.Spacing.md) {
                ZStack {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(SkydiveTheme.Accent.coral)
                    Image(systemName: "sparkles")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 72, height: 72)
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.45), lineWidth: 1)
                }
                .shadow(color: SkydiveTheme.Accent.coral.opacity(0.34), radius: 12, x: 0, y: 6)
                .accessibilityHidden(true)

                VStack(spacing: 4) {
                    Text("MiniSkydive")
                        .font(SkydiveTheme.Typography.title)
                        .foregroundStyle(SkydiveTheme.Text.primary)
                    Text("语音 + 视觉的手机操作助手")
                        .font(SkydiveTheme.Typography.subheadline)
                        .foregroundStyle(SkydiveTheme.Text.secondary)
                    Text("版本 \(versionText)")
                        .font(SkydiveTheme.Typography.caption)
                        .foregroundStyle(SkydiveTheme.Text.tertiary)
                        .monospacedDigit()
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var infoCard: some View {
        GlassCard(padding: SkydiveTheme.Spacing.lg, shadow: .card) {
            VStack(alignment: .leading, spacing: SkydiveTheme.Spacing.md) {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SkydiveTheme.Accent.coral)
                    Text("应用信息")
                        .font(SkydiveTheme.Typography.headline)
                        .foregroundStyle(SkydiveTheme.Text.primary)
                }
                infoRow(label: "应用", value: "MiniSkydive iOS 自控端")
                Divider().opacity(0.4)
                infoRow(label: "版本", value: versionText)
                Divider().opacity(0.4)
                infoRow(label: "Bundle ID", value: bundleID, monospaced: true)
                Divider().opacity(0.4)
                infoRow(label: "开源许可", value: "Apache-2.0")
                Divider().opacity(0.4)
                infoRow(label: "运行方式", value: "OpenAI 兼容视觉模型 + 本机 iCTRL 引擎")
            }
        }
    }

    private var guideCard: some View {
        GlassCard(padding: SkydiveTheme.Spacing.lg, shadow: .card) {
            VStack(alignment: .leading, spacing: SkydiveTheme.Spacing.sm) {
                HStack(spacing: 8) {
                    Image(systemName: "hand.tap.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SkydiveTheme.Accent.coral)
                    Text("使用方式")
                        .font(SkydiveTheme.Typography.headline)
                        .foregroundStyle(SkydiveTheme.Text.primary)
                }
                bullet("轻点主页语音球开始或停止持续聆听：聆听时球体呈现流动光效与波形，再次轻点即关闭语音。")
                bullet("App 只支持语音交互：开启语音前会自动检测并拉起 iCTRL，关闭语音时同步停止 iCTRL 与正在运行的任务。")
                bullet("说完一句会自动以该句为目标开始任务；任务执行中继续说话会中止当前任务并执行新指令。")
                bullet("任务过程、截图与历史记录都在侧边栏「记录」中，点开任意历史任务可回看每一步的指令、动作、结果与耗时。")
            }
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(SkydiveTheme.Accent.coral.opacity(0.7))
                .frame(width: 5, height: 5)
                .padding(.top, 7)
            Text(text)
                .font(SkydiveTheme.Typography.footnote)
                .foregroundStyle(SkydiveTheme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func infoRow(label: String, value: String, monospaced: Bool = false) -> some View {
        HStack(alignment: .top, spacing: SkydiveTheme.Spacing.md) {
            Text(label)
                .font(SkydiveTheme.Typography.footnote)
                .foregroundStyle(SkydiveTheme.Text.tertiary)
                .frame(width: 78, alignment: .leading)
            Text(value)
                .font(monospaced ? SkydiveTheme.Typography.mono : SkydiveTheme.Typography.footnote.weight(.medium))
                .foregroundStyle(SkydiveTheme.Text.primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label)：\(value)")
    }

    private var footerNote: some View {
        Text("任务指令与截图仅保存在本机；调用模型时任务文本与截图会发送到你配置的模型服务。")
            .font(SkydiveTheme.Typography.caption)
            .foregroundStyle(SkydiveTheme.Text.tertiary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SkydiveTheme.Spacing.md)
    }
}
