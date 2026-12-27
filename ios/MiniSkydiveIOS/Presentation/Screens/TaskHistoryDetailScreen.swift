import SwiftUI
import UIKit

// MARK: - 路由与样式辅助

/// 全屏任务详情路由。
struct HistoryDetailRoute: Identifiable, Equatable {
    let id: UUID
}

extension TaskOutcome {
    /// 状态色（运行中靛蓝 / 已完成翡翠 / 失败玫红 / 已停止与已中断琥珀）。
    var tintColor: Color {
        switch self {
        case .running: return SkydiveTheme.Accent.indigo
        case .completed: return SkydiveTheme.Accent.emerald
        case .failed: return SkydiveTheme.Accent.rose
        case .stopped, .interrupted: return SkydiveTheme.Accent.amber
        }
    }

    /// 状态图标。
    var iconName: String {
        switch self {
        case .running: return "waveform"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .stopped: return "stop.circle.fill"
        case .interrupted: return "exclamationmark.triangle.fill"
        }
    }
}

/// 任务历史展示格式化工具。
enum TaskHistoryFormat {
    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    static let listTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    /// 耗时文案：不到 1 秒按毫秒/一位小数，超过 1 分钟按分秒。
    static func durationText(_ seconds: TimeInterval) -> String {
        let clamped = max(0, seconds)
        if clamped < 1 {
            return String(format: "%.0f 毫秒", clamped * 1000)
        }
        if clamped < 60 {
            return String(format: "%.1f 秒", clamped)
        }
        let minutes = Int(clamped) / 60
        let secs = Int(clamped) % 60
        return "\(minutes) 分 \(String(format: "%02d", secs)) 秒"
    }

    static func durationText(for record: TaskHistoryRecord, now: Date = Date()) -> String {
        if let duration = record.duration {
            return durationText(duration)
        }
        return "进行中 · 已 \(durationText(max(0, now.timeIntervalSince(record.startedAt))))"
    }
}

// MARK: - 状态徽标

/// 任务状态胶囊：图标 + 状态短标签（运行中 / 已完成 / 失败 / 已停止 / 已中断）。
struct TaskOutcomeBadge: View {
    let outcome: TaskOutcome

    var body: some View {
        let tint = outcome.tintColor
        HStack(spacing: 5) {
            Image(systemName: outcome.iconName)
                .font(.system(size: 11, weight: .bold))
            Text(outcome.statusTitle)
                .font(SkydiveTheme.Typography.captionBold)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background {
            Capsule().fill(tint.opacity(0.14))
        }
        .overlay {
            Capsule().strokeBorder(tint.opacity(0.32), lineWidth: 0.8)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("任务状态：\(outcome.statusTitle)")
    }
}

// MARK: - 历史列表行

/// 历史任务列表行：状态图标 + 指令标题 + 状态/时间/耗时/步骤数；右侧菜单可删除单条。
struct TaskHistoryRow: View {
    let record: TaskHistoryRecord
    var onOpen: () -> Void
    var onDelete: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onOpen) {
                HStack(alignment: .center, spacing: 11) {
                    iconBadge
                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.goal)
                            .font(SkydiveTheme.Typography.subheadline.weight(.semibold))
                            .foregroundStyle(SkydiveTheme.Text.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: 5) {
                            Text(record.statusTitle)
                                .foregroundStyle(record.outcome.tintColor)
                            Text("·")
                                .foregroundStyle(SkydiveTheme.Text.tertiary)
                            Text(TaskHistoryFormat.listTimeFormatter.string(from: record.startedAt))
                                .foregroundStyle(SkydiveTheme.Text.tertiary)
                            Text("·")
                                .foregroundStyle(SkydiveTheme.Text.tertiary)
                            Text(record.duration.map { TaskHistoryFormat.durationText($0) } ?? "进行中")
                                .foregroundStyle(SkydiveTheme.Text.tertiary)
                        }
                        .font(SkydiveTheme.Typography.caption)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 4) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(SkydiveTheme.Text.tertiary)
                        Text("\(record.steps.count) 步")
                            .font(SkydiveTheme.Typography.caption)
                            .foregroundStyle(SkydiveTheme.Text.tertiary)
                            .monospacedDigit()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("历史任务：\(record.goal)，\(record.statusTitle)，\(record.steps.count) 步")
            .accessibilityHint("打开任务详情")

            if let onDelete {
                Menu {
                    Button(role: .destructive, action: onDelete) {
                        Label("删除这条历史", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(SkydiveTheme.Text.secondary)
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("更多操作")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: SkydiveTheme.Radius.card, shadow: .badge)
    }

    private var iconBadge: some View {
        let tint = record.outcome.tintColor
        return ZStack {
            Circle()
                .fill(tint.opacity(0.16))
            Image(systemName: record.outcome.iconName)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(tint)
                .symbolEffect(.pulse, isActive: record.isRunning)
        }
        .frame(width: 34, height: 34)
        .accessibilityHidden(true)
    }
}

// MARK: - 历史截图缩略图

/// 历史截图缩略图：异步读取并解码本地保存的截图文件。
struct HistoryScreenshotThumbnail: View {
    let reference: String
    let model: AppModel

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    SkydiveTheme.glassFill.opacity(0.8)
                    Image(systemName: "photo")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(SkydiveTheme.Text.tertiary)
                }
            }
        }
        .frame(width: 52, height: 92)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .task(id: reference) {
            let data = model.historyScreenshotData(for: reference)
            guard let data else {
                image = nil
                return
            }
            let decoded: UIImage? = await Task.detached(priority: .utility) {
                UIImage(data: data)
            }.value
            guard !Task.isCancelled else { return }
            image = decoded
        }
    }
}

// MARK: - 任务详情页

/// 历史 / 运行中任务的详情页：指令、状态与耗时、结果或失败原因、截图预览、完整步骤明细。
///
/// 运行中的任务随 `AppModel.taskHistory` 实时刷新并自动滚动到最新步骤；返回回到侧边栏（与主页）。
struct TaskHistoryDetailScreen: View {
    let model: AppModel
    let recordID: UUID
    var onBack: () -> Void

    @State private var selectedReference: String?
    @State private var selectedImage: UIImage?
    @State private var isLoadingImage = false
    @State private var showDeleteConfirm = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var record: TaskHistoryRecord? { model.historyRecord(id: recordID) }

    var body: some View {
        ZStack {
            SkydiveBackdrop()
            VStack(spacing: 0) {
                topBar
                if let record {
                    content(record)
                } else {
                    missingView
                }
            }
        }
        .confirmationDialog("删除这条历史任务？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                model.deleteHistoryRecord(id: recordID)
                onBack()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(record?.goal ?? "")
        }
    }

    // MARK: 顶栏

    private var topBar: some View {
        ZStack {
            Text("任务详情")
                .font(SkydiveTheme.Typography.headline)
                .foregroundStyle(SkydiveTheme.Text.primary)
                .accessibilityAddTraits(.isHeader)

            HStack {
                Button(action: onBack) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 14, weight: .bold))
                        Text("返回")
                            .font(SkydiveTheme.Typography.footnote.weight(.semibold))
                    }
                    .foregroundStyle(SkydiveTheme.Text.primary)
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .glassCapsule(style: .regular, interactive: true, shadow: .badge)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回侧边栏")

                Spacer(minLength: 0)

                if let record, !record.isRunning {
                    Button {
                        showDeleteConfirm = true
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(SkydiveTheme.Accent.rose)
                            .frame(width: 40, height: 40)
                            .glassCapsule(style: .regular, interactive: true, shadow: .badge)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除这条历史任务")
                }
            }
        }
        .padding(.horizontal, SkydiveTheme.Spacing.lg)
        .padding(.top, SkydiveTheme.Spacing.xs)
        .padding(.bottom, SkydiveTheme.Spacing.xs)
    }

    // MARK: 内容

    private func content(_ record: TaskHistoryRecord) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: SkydiveTheme.Spacing.md) {
                    headerCard(record)
                    if let error = record.errorMessage {
                        errorCard(error, interrupted: record.outcome == .interrupted)
                    } else if !record.finalMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        resultCard(record.finalMessage, outcome: record.outcome)
                    }
                    if !record.screenshots.isEmpty {
                        screenshotsCard(record)
                    }
                    stepsCard(record)
                }
                .padding(.horizontal, SkydiveTheme.Spacing.lg)
                .padding(.top, SkydiveTheme.Spacing.sm)
                .padding(.bottom, SkydiveTheme.Spacing.xxl)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: record.steps.count) { _, _ in
                guard record.isRunning, let last = record.steps.last else { return }
                if reduceMotion {
                    proxy.scrollTo(last.id, anchor: .bottom)
                } else {
                    withAnimation(SkydiveTheme.Motion.quick) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private func headerCard(_ record: TaskHistoryRecord) -> some View {
        GlassCard(padding: SkydiveTheme.Spacing.lg, shadow: .card) {
            VStack(alignment: .leading, spacing: SkydiveTheme.Spacing.md) {
                HStack(alignment: .center, spacing: 8) {
                    TaskOutcomeBadge(outcome: record.outcome)
                    Spacer(minLength: 0)
                    Text(TaskHistoryFormat.dateTimeFormatter.string(from: record.startedAt))
                        .font(SkydiveTheme.Typography.caption)
                        .foregroundStyle(SkydiveTheme.Text.tertiary)
                        .monospacedDigit()
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("任务指令")
                        .font(SkydiveTheme.Typography.captionBold)
                        .foregroundStyle(SkydiveTheme.Text.tertiary)
                    Text(record.goal)
                        .font(SkydiveTheme.Typography.title3)
                        .foregroundStyle(SkydiveTheme.Text.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }

                HStack(spacing: 8) {
                    metaChip(icon: "timer", text: "耗时 \(TaskHistoryFormat.durationText(for: record))")
                    metaChip(icon: "list.number", text: "\(record.steps.count) 条步骤")
                    if !record.screenshots.isEmpty {
                        metaChip(icon: "photo", text: "\(record.screenshots.count) 张截图")
                    }
                }
            }
        }
    }

    private func metaChip(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(SkydiveTheme.Typography.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(SkydiveTheme.Text.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
            Capsule().fill(SkydiveTheme.glassFill.opacity(0.7))
        }
        .overlay {
            Capsule().strokeBorder(SkydiveTheme.strokeSubtle, lineWidth: 0.7)
        }
        .accessibilityElement(children: .combine)
    }

    private func errorCard(_ message: String, interrupted: Bool) -> some View {
        GlassCard(padding: SkydiveTheme.Spacing.md, shadow: .card) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: interrupted ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SkydiveTheme.Accent.rose)
                    Text(interrupted ? "任务中断" : "失败原因")
                        .font(SkydiveTheme.Typography.captionBold)
                        .foregroundStyle(SkydiveTheme.Accent.rose)
                }
                Text(message)
                    .font(SkydiveTheme.Typography.subheadline.weight(.medium))
                    .foregroundStyle(SkydiveTheme.Text.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func resultCard(_ message: String, outcome: TaskOutcome) -> some View {
        let title: String
        switch outcome {
        case .completed: title = "完成结果"
        case .stopped: title = "停止说明"
        case .running: title = "当前进展"
        default: title = "说明"
        }
        return GlassCard(padding: SkydiveTheme.Spacing.md, shadow: .card) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: outcome.iconName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(outcome.tintColor)
                    Text(title)
                        .font(SkydiveTheme.Typography.captionBold)
                        .foregroundStyle(outcome.tintColor)
                }
                Text(message)
                    .font(SkydiveTheme.Typography.subheadline)
                    .foregroundStyle(SkydiveTheme.Text.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func screenshotsCard(_ record: TaskHistoryRecord) -> some View {
        let selected = selectedScreenshot(in: record)
        return GlassCard(padding: SkydiveTheme.Spacing.md, shadow: .card) {
            VStack(alignment: .leading, spacing: SkydiveTheme.Spacing.sm + 2) {
                HStack(spacing: 6) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SkydiveTheme.Accent.indigo)
                    Text("截图预览")
                        .font(SkydiveTheme.Typography.captionBold)
                        .foregroundStyle(SkydiveTheme.Text.secondary)
                    Spacer(minLength: 0)
                    Text("共 \(record.screenshots.count) 张")
                        .font(SkydiveTheme.Typography.caption)
                        .foregroundStyle(SkydiveTheme.Text.tertiary)
                }

                Group {
                    if let selectedImage {
                        Image(uiImage: selectedImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .frame(maxHeight: 320)
                            .clipShape(RoundedRectangle(cornerRadius: SkydiveTheme.Radius.small + 4, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: SkydiveTheme.Radius.small + 4, style: .continuous)
                                    .strokeBorder(SkydiveTheme.stroke, lineWidth: 0.8)
                            }
                            .shadow(color: .black.opacity(0.16), radius: 10, x: 0, y: 5)
                            .transition(.opacity)
                            .accessibilityLabel("截图第 \(selected?.sequence ?? 0) 帧")
                    } else if isLoadingImage {
                        ShimmerPlaceholder()
                            .frame(maxWidth: .infinity)
                            .frame(height: 200)
                            .accessibilityLabel("截图加载中")
                    } else {
                        VStack(spacing: 6) {
                            Image(systemName: "photo.badge.exclamationmark")
                                .font(.system(size: 22, weight: .light))
                                .foregroundStyle(SkydiveTheme.Text.tertiary)
                            Text("截图无法读取")
                                .font(SkydiveTheme.Typography.caption)
                                .foregroundStyle(SkydiveTheme.Text.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 140)
                    }
                }

                if record.screenshots.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(record.screenshots) { shot in
                                Button {
                                    selectedReference = shot.reference
                                } label: {
                                    HistoryScreenshotThumbnail(reference: shot.reference, model: model)
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(
                                                    shot.reference == selected?.reference ? SkydiveTheme.Accent.coral : SkydiveTheme.strokeSubtle,
                                                    lineWidth: shot.reference == selected?.reference ? 2 : 0.8
                                                )
                                        }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("查看第 \(shot.sequence) 帧截图")
                                .accessibilityAddTraits(shot.reference == selected?.reference ? .isSelected : [])
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .task(id: selected?.reference) {
            await loadSelectedImage(reference: selected?.reference)
        }
    }

    private func stepsCard(_ record: TaskHistoryRecord) -> some View {
        GlassCard(padding: SkydiveTheme.Spacing.sm, shadow: .card) {
            VStack(alignment: .leading, spacing: SkydiveTheme.Spacing.xs) {
                HStack(spacing: 6) {
                    Image(systemName: "list.bullet.rectangle.portrait")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SkydiveTheme.Text.secondary)
                    Text("步骤明细")
                        .font(SkydiveTheme.Typography.captionBold)
                        .foregroundStyle(SkydiveTheme.Text.secondary)
                    Spacer(minLength: 0)
                    Text("\(record.steps.count) 条")
                        .font(SkydiveTheme.Typography.caption)
                        .foregroundStyle(SkydiveTheme.Text.tertiary)
                }
                .padding(.horizontal, 6)
                .padding(.top, 4)

                if record.steps.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "text.badge.plus")
                            .font(.system(size: 22, weight: .light))
                            .foregroundStyle(SkydiveTheme.Text.tertiary)
                        Text("暂无步骤")
                            .font(SkydiveTheme.Typography.subheadline.weight(.medium))
                            .foregroundStyle(SkydiveTheme.Text.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, SkydiveTheme.Spacing.xl)
                } else {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(record.steps) { step in
                            StepRow(entry: step.logEntry)
                                .id(step.id)
                        }
                    }
                    .padding(.bottom, 4)
                }
            }
        }
    }

    private var missingView: some View {
        VStack(spacing: SkydiveTheme.Spacing.md) {
            Spacer()
            Image(systemName: "tray")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(SkydiveTheme.Text.tertiary)
            Text("这条任务记录已不存在")
                .font(SkydiveTheme.Typography.headline)
                .foregroundStyle(SkydiveTheme.Text.primary)
            Text("可能已被删除，返回侧边栏查看其它历史任务。")
                .font(SkydiveTheme.Typography.footnote)
                .foregroundStyle(SkydiveTheme.Text.secondary)
            Button("返回侧边栏", action: onBack)
                .buttonStyle(GlassButtonStyle(variant: .secondary))
            Spacer()
        }
        .padding(.horizontal, SkydiveTheme.Spacing.xl)
    }

    // MARK: 截图选择与加载

    private func selectedScreenshot(in record: TaskHistoryRecord) -> TaskHistoryScreenshot? {
        if let selectedReference,
           let match = record.screenshots.first(where: { $0.reference == selectedReference }) {
            return match
        }
        return record.latestScreenshot
    }

    private func loadSelectedImage(reference: String?) async {
        guard let reference else {
            selectedImage = nil
            isLoadingImage = false
            return
        }
        isLoadingImage = selectedImage == nil
        let data = model.historyScreenshotData(for: reference)
        let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
            data.flatMap { UIImage(data: $0) }
        }.value
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : SkydiveTheme.Motion.gentle) {
            selectedImage = decoded
            isLoadingImage = false
        }
    }
}
