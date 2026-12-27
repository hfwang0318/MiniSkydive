import SwiftUI

/// 侧边栏「历史」分组（排在第一个 tab）：当前会话（状态、字幕、实时截图、最近步骤、清空会话）与历史任务列表。
///
/// - 当前运行中的任务会实时刷新，步骤自动滚动到最新一条；
/// - 点击任意历史任务（含运行中任务）打开全屏任务详情页查看完整步骤、截图与耗时；
/// - 历史任务支持单条删除与清空（运行中的记录不可删除）。
struct RecordsPanel: View {
    let model: AppModel
    var onOpenRecord: (UUID) -> Void

    @State private var showClearHistoryConfirm = false
    @State private var pendingDeleteRecord: TaskHistoryRecord?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: SkydiveTheme.Spacing.lg) {
                    currentSessionCard(proxy: proxy)
                    historySection
                }
                .padding(.horizontal, SkydiveTheme.Spacing.lg)
                .padding(.top, SkydiveTheme.Spacing.xs)
                .padding(.bottom, SkydiveTheme.Spacing.xxl)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.steps.last?.id) { _, newID in
                guard let newID, model.isRunning else { return }
                if reduceMotion {
                    proxy.scrollTo(newID, anchor: .bottom)
                } else {
                    withAnimation(SkydiveTheme.Motion.quick) {
                        proxy.scrollTo(newID, anchor: .bottom)
                    }
                }
            }
        }
        .confirmationDialog("清空全部历史任务？", isPresented: $showClearHistoryConfirm, titleVisibility: .visible) {
            Button("清空历史", role: .destructive) {
                model.clearTaskHistory()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("已保存的历史任务与截图会被删除，正在运行的任务不受影响。")
        }
        .confirmationDialog(
            "删除这条历史任务？",
            isPresented: Binding(
                get: { pendingDeleteRecord != nil },
                set: { if !$0 { pendingDeleteRecord = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let record = pendingDeleteRecord {
                Button("删除", role: .destructive) {
                    model.deleteHistoryRecord(id: record.id)
                    pendingDeleteRecord = nil
                }
            }
            Button("取消", role: .cancel) {
                pendingDeleteRecord = nil
            }
        } message: {
            Text(pendingDeleteRecord?.goal ?? "")
        }
    }

    // MARK: - 当前会话

    private func currentSessionCard(proxy: ScrollViewProxy) -> some View {
        GlassCard(padding: SkydiveTheme.Spacing.lg, shadow: .card) {
            VStack(alignment: .leading, spacing: SkydiveTheme.Spacing.md) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(SkydiveTheme.Accent.coral)
                    Text("当前会话")
                        .font(SkydiveTheme.Typography.headline)
                        .foregroundStyle(SkydiveTheme.Text.primary)
                    Spacer(minLength: 0)
                    if model.isRunning {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(SkydiveTheme.Accent.indigo)
                            Text("运行中")
                                .font(SkydiveTheme.Typography.captionBold)
                                .foregroundStyle(SkydiveTheme.Accent.indigo)
                        }
                    } else if model.isLiveListening {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(SkydiveTheme.Accent.sky)
                                .frame(width: 7, height: 7)
                            Text("聆听中")
                                .font(SkydiveTheme.Typography.captionBold)
                                .foregroundStyle(SkydiveTheme.Accent.sky)
                        }
                    }
                }

                if model.canClearSession {
                    HStack(alignment: .top, spacing: 7) {
                        Circle()
                            .fill(model.phaseColor)
                            .frame(width: 8, height: 8)
                            .padding(.top, 5)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.phaseHeadline)
                                .font(SkydiveTheme.Typography.footnote.weight(.semibold))
                                .foregroundStyle(model.phaseColor)
                                .fixedSize(horizontal: false, vertical: true)
                            if !model.caption.isEmpty && model.caption != model.phaseHeadline {
                                Text(model.caption)
                                    .font(SkydiveTheme.Typography.footnote)
                                    .foregroundStyle(SkydiveTheme.Text.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .lineLimit(3)
                            }
                        }
                    }

                    ScreenshotPreview(snapshot: model.latestScreenshot, maxImageHeight: 170)

                    if model.steps.isEmpty {
                        Text("暂无步骤记录")
                            .font(SkydiveTheme.Typography.footnote)
                            .foregroundStyle(SkydiveTheme.Text.tertiary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 6)
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(model.steps.suffix(3)) { entry in
                                StepRow(entry: entry)
                                    .id(entry.id)
                            }
                            if model.steps.count > 3 {
                                Text("仅显示最近 3 条，共 \(model.steps.count) 条；打开详情查看全部步骤")
                                    .font(SkydiveTheme.Typography.caption)
                                    .foregroundStyle(SkydiveTheme.Text.tertiary)
                                    .padding(.horizontal, 10)
                                    .padding(.top, 4)
                            }
                        }
                    }

                    VStack(spacing: 8) {
                        if let recordID = model.activeHistoryRecordID {
                            Button {
                                onOpenRecord(recordID)
                            } label: {
                                Label(model.isRunning ? "查看运行详情" : "查看任务详情", systemImage: "rectangle.stack")
                            }
                            .buttonStyle(GlassButtonStyle(variant: .secondary, expands: true))
                            .accessibilityHint("打开本次任务的完整步骤与截图")
                        }
                        Button(role: .destructive) {
                            withAnimation(SkydiveTheme.Motion.standard) {
                                model.clearSession()
                            }
                        } label: {
                            Label("清空当前会话", systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(GlassButtonStyle(variant: .secondary, expands: true))
                        .accessibilityHint("清空当前输入、步骤、字幕与截图，历史任务保留")
                    }
                } else {
                    VStack(spacing: SkydiveTheme.Spacing.sm) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 24, weight: .light))
                            .foregroundStyle(SkydiveTheme.Text.tertiary)
                        Text("暂无进行中的会话")
                            .font(SkydiveTheme.Typography.subheadline.weight(.medium))
                            .foregroundStyle(SkydiveTheme.Text.secondary)
                        Text("回到主页轻点语音球开始聆听，说出指令即可执行任务。")
                            .font(SkydiveTheme.Typography.caption)
                            .foregroundStyle(SkydiveTheme.Text.tertiary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, SkydiveTheme.Spacing.md)
                }
            }
        }
    }

    // MARK: - 历史任务

    private var historySection: some View {
        VStack(alignment: .leading, spacing: SkydiveTheme.Spacing.sm + 2) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SkydiveTheme.Accent.coral)
                    Text("历史任务")
                        .font(SkydiveTheme.Typography.headline)
                        .foregroundStyle(SkydiveTheme.Text.primary)
                    if !model.taskHistory.isEmpty {
                        Text("\(model.taskHistory.count)")
                            .font(SkydiveTheme.Typography.captionBold)
                            .foregroundStyle(SkydiveTheme.Text.tertiary)
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
                if !model.taskHistory.isEmpty {
                    Button {
                        showClearHistoryConfirm = true
                    } label: {
                        Text("清空")
                            .font(SkydiveTheme.Typography.footnote.weight(.semibold))
                            .foregroundStyle(SkydiveTheme.Accent.coral)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空全部历史任务")
                }
            }
            .padding(.horizontal, 4)

            if model.taskHistory.isEmpty {
                GlassCard(padding: SkydiveTheme.Spacing.lg, shadow: .none) {
                    VStack(spacing: SkydiveTheme.Spacing.sm) {
                        Image(systemName: "clock")
                            .font(.system(size: 24, weight: .light))
                            .foregroundStyle(SkydiveTheme.Text.tertiary)
                        Text("暂无历史任务")
                            .font(SkydiveTheme.Typography.subheadline.weight(.medium))
                            .foregroundStyle(SkydiveTheme.Text.secondary)
                        Text("每次完成的语音任务都会连同步骤与截图保存在本机，点开可查看详情。")
                            .font(SkydiveTheme.Typography.caption)
                            .foregroundStyle(SkydiveTheme.Text.tertiary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, SkydiveTheme.Spacing.sm)
                }
            } else {
                LazyVStack(spacing: SkydiveTheme.Spacing.sm) {
                    ForEach(model.taskHistory) { record in
                        TaskHistoryRow(
                            record: record,
                            onOpen: { onOpenRecord(record.id) },
                            onDelete: record.isRunning ? nil : { pendingDeleteRecord = record }
                        )
                        .contextMenu {
                            if !record.isRunning {
                                Button(role: .destructive) {
                                    pendingDeleteRecord = record
                                } label: {
                                    Label("删除这条历史", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
