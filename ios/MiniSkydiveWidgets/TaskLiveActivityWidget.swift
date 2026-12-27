import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// MiniSkydive 实时状态 Live Activity：锁屏横幅 + 灵动岛（紧凑 / 展开 / 最小）。
///
/// 主 App 退到后台时由 `TaskLiveActivityController` 启动，按 listening / thinking / acting 等阶段
/// 刷新这里的图标、强调色与文案；回到 App 前台即移除。展开态在任务运行中显示「停止任务」按钮
/// （`StopTaskLiveActivityIntent`，在 App 进程内后台执行，不切走当前 App）。
struct TaskLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TaskActivityAttributes.self) { context in
            LockScreenStatusView(state: context.state, isStale: context.isStale)
                .activityBackgroundTint(TaskPhaseStyle.lockScreenBackground)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(Self.deepLink)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    if state.phase == .listening {
                        ListeningWaveform(
                            level: state.audioLevel,
                            seed: state.updatedAt.timeIntervalSinceReferenceDate,
                            tint: TaskPhaseStyle.tint(.listening),
                            barCount: 5,
                            maxHeight: 28,
                            barWidth: 3,
                            spacing: 2
                        )
                        .padding(.leading, 4)
                    } else {
                        PhaseIcon(phase: state.phase, size: 32)
                            .padding(.leading, 4)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    PhaseBadge(phase: state.phase)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.headline)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Text(state.secondaryLine)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ExpandedFooter(state: state)
                }
            } compactLeading: {
                if state.phase == .listening {
                    ListeningWaveform(
                        level: state.audioLevel,
                        seed: state.updatedAt.timeIntervalSinceReferenceDate,
                        tint: TaskPhaseStyle.tint(.listening),
                        barCount: 4,
                        maxHeight: 15,
                        barWidth: 2.2,
                        spacing: 1.5
                    )
                } else {
                    PhaseIcon(phase: state.phase, size: 18)
                }
            } compactTrailing: {
                Text(TaskPhaseStyle.shortLabel(state.phase))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(TaskPhaseStyle.tint(state.phase))
            } minimal: {
                if state.phase == .listening {
                    ListeningWaveform(
                        level: state.audioLevel,
                        seed: state.updatedAt.timeIntervalSinceReferenceDate,
                        tint: TaskPhaseStyle.tint(.listening),
                        barCount: 3,
                        maxHeight: 12,
                        barWidth: 2.2,
                        spacing: 1.5
                    )
                } else {
                    PhaseIcon(phase: state.phase, size: 18)
                }
            }
            .widgetURL(Self.deepLink)
            .keylineTint(TaskPhaseStyle.tint(state.phase))
        }
    }

    /// 点按灵动岛 / 锁屏横幅回到 App（主 App 已注册 `miniskydive` URL scheme；回到前台后活动随之结束）。
    static let deepLink = URL(string: "miniskydive://status")
}

// MARK: - 锁屏横幅

private struct LockScreenStatusView: View {
    let state: TaskActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if state.phase == .listening {
                ListeningWaveform(
                    level: state.audioLevel,
                    seed: state.updatedAt.timeIntervalSinceReferenceDate,
                    tint: TaskPhaseStyle.tint(.listening),
                    barCount: 5,
                    maxHeight: 26,
                    barWidth: 2.8,
                    spacing: 2.2
                )
                .frame(width: 40, height: 40)
                .background(TaskPhaseStyle.tint(.listening).opacity(0.18), in: Circle())
            } else {
                PhaseIcon(phase: state.phase, size: 40)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(state.headline)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    PhaseBadge(phase: state.phase)
                }

                Text(isStale ? "状态可能已过期，点按打开 MiniSkydive" : state.secondaryLine)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(2)

                if showsGoalRow {
                    HStack(spacing: 6) {
                        Image(systemName: "scope")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(TaskPhaseStyle.tint(state.phase))
                        Text(state.goalLine)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.66))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if state.step > 0 {
                            Text("第 \(state.step) 步")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.66))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var showsGoalRow: Bool {
        let goal = state.goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else { return false }
        return goal != state.detail.trimmingCharacters(in: .whitespacesAndNewlines) || state.step > 0
    }
}

// MARK: - 灵动岛展开态底部

private struct ExpandedFooter: View {
    let state: TaskActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "scope")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(TaskPhaseStyle.tint(state.phase))
            Text(state.goalLine)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if state.step > 0 {
                Text("第 \(state.step) 步")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if state.canStop {
                // 点按直接在 App 进程内停止当前任务（LiveActivityIntent，不离开当前 App）。
                Button(intent: StopTaskLiveActivityIntent()) {
                    Label("停止任务", systemImage: "stop.fill")
                        .font(.caption2.weight(.semibold))
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.mini)
                .tint(Color(red: 0.93, green: 0.29, blue: 0.39))
            } else {
                Text("点按打开")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 4)
            }
        }
        .padding(.horizontal, 4)
    }
}

// MARK: - 聆听语音波形

/// 聆听阶段的语音波形反馈：几根圆角竖条的高度由 App 低频推送的音量档位（0…1，4 档）
/// 与最近一次更新的时间共同决定；每次状态更新（有声音约 2.5 次/秒、安静约 1 次/秒）
/// 高度随之起伏，形成类似系统录音的动态效果，避免高频推送被系统限流。
private struct ListeningWaveform: View {
    let level: Double
    let seed: TimeInterval
    let tint: Color
    var barCount: Int = 4
    var maxHeight: CGFloat = 16
    var barWidth: CGFloat = 2.4
    var spacing: CGFloat = 1.6

    var body: some View {
        let clamped = min(max(level, 0), 1)
        HStack(alignment: .center, spacing: spacing) {
            ForEach(0..<barCount, id: \.self) { index in
                let middle = Double(max(barCount - 1, 1)) / 2.0
                let envelope = 1.0 - abs(Double(index) - middle) / max(middle, 0.5) * 0.34
                let phase = seed * 5.2 + Double(index) * 1.15
                let wave = 0.55 + 0.45 * sin(phase) * cos(phase * 0.61 + 0.9)
                let activity = 0.18 + 0.82 * clamped
                let ratio = min(1.0, max(0.14, activity * envelope * (0.42 + 0.58 * wave) + 0.10 * clamped))
                Capsule(style: .continuous)
                    .fill(tint)
                    .frame(width: barWidth, height: max(barWidth, maxHeight * ratio))
            }
        }
        .frame(height: maxHeight)
        .animation(.easeInOut(duration: 0.28), value: level)
        .accessibilityHidden(true)
    }
}

// MARK: - 图标与徽标

private struct PhaseIcon: View {
    let phase: TaskActivityAttributes.ContentState.Phase
    let size: CGFloat

    var body: some View {
        let tint = TaskPhaseStyle.tint(phase)
        Image(systemName: TaskPhaseStyle.symbol(phase))
            .font(.system(size: size * 0.52, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.20), in: Circle())
    }
}

private struct PhaseBadge: View {
    let phase: TaskActivityAttributes.ContentState.Phase

    var body: some View {
        let tint = TaskPhaseStyle.tint(phase)
        Text(TaskPhaseStyle.shortLabel(phase))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.22), in: Capsule())
    }
}

// MARK: - 阶段样式

/// 阶段 → 图标 / 强调色 / 短标签；色板与 App 内 SkydiveTheme.Accent 对应（Widget 扩展不引入 App 主题）。
enum TaskPhaseStyle {
    static let lockScreenBackground = Color(red: 0.04, green: 0.07, blue: 0.14)

    static func tint(_ phase: TaskActivityAttributes.ContentState.Phase) -> Color {
        switch phase {
        case .listening: return Color(red: 0.22, green: 0.74, blue: 0.97)   // sky
        case .thinking: return Color(red: 0.51, green: 0.55, blue: 0.97)    // indigo
        case .acting: return Color(red: 1.00, green: 0.51, blue: 0.41)       // coral
        case .completed: return Color(red: 0.20, green: 0.83, blue: 0.60)    // emerald
        case .failed: return Color(red: 0.98, green: 0.44, blue: 0.52)       // rose
        case .stopped: return Color(red: 0.98, green: 0.75, blue: 0.14)      // amber
        case .idle: return Color(red: 0.58, green: 0.64, blue: 0.72)         // slate
        }
    }

    static func symbol(_ phase: TaskActivityAttributes.ContentState.Phase) -> String {
        switch phase {
        case .listening: return "waveform"
        case .thinking: return "brain.head.profile"
        case .acting: return "hand.tap.fill"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .stopped: return "stop.circle.fill"
        case .idle: return "pause.circle.fill"
        }
    }

    /// 灵动岛紧凑态右侧的 2 字短标签。
    static func shortLabel(_ phase: TaskActivityAttributes.ContentState.Phase) -> String {
        switch phase {
        case .listening: return "聆听"
        case .thinking: return "思考"
        case .acting: return "执行"
        case .completed: return "完成"
        case .failed: return "失败"
        case .stopped: return "停止"
        case .idle: return "待命"
        }
    }
}
