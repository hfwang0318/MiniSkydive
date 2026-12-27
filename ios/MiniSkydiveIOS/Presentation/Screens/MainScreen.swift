import SwiftUI

/// 主界面：标题区 + 连接状态 + 实时截图 + 字幕条 + 步骤流 + 底部任务输入栏。
struct MainScreen: View {
    @Bindable var model: AppModel
    var onOpenSettings: () -> Void

    @FocusState private var isInputFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, SkydiveTheme.Spacing.lg)
                .padding(.top, SkydiveTheme.Spacing.xs)
                .padding(.bottom, SkydiveTheme.Spacing.sm)

            if let message = model.statusMessage {
                ErrorBanner(
                    message: message,
                    style: model.statusMessageStyle,
                    onDismiss: {
                        withAnimation(SkydiveTheme.Motion.standard) {
                            model.dismissStatusMessage()
                        }
                    }
                )
                .padding(.horizontal, SkydiveTheme.Spacing.lg)
                .padding(.bottom, SkydiveTheme.Spacing.sm)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: SkydiveTheme.Spacing.md) {
                        statusCard
                        ScreenshotPreview(snapshot: model.latestScreenshot, maxImageHeight: 220)
                        CaptionBar(
                            text: model.caption,
                            phaseTitle: model.phaseHeadline,
                            phaseColor: model.phaseColor,
                            isActive: model.isRunning || model.phase.isActive
                        )
                        stepsCard
                    }
                    .padding(.horizontal, SkydiveTheme.Spacing.lg)
                    .padding(.top, SkydiveTheme.Spacing.xxs)
                    .padding(.bottom, SkydiveTheme.Spacing.lg)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: model.steps.last?.id) { _, newID in
                    guard let newID else { return }
                    if reduceMotion {
                        proxy.scrollTo(newID, anchor: .bottom)
                    } else {
                        withAnimation(SkydiveTheme.Motion.quick) {
                            proxy.scrollTo(newID, anchor: .bottom)
                        }
                    }
                }
            }

            bottomBar
        }
        .animation(SkydiveTheme.Motion.standard, value: model.statusMessage)
        .animation(SkydiveTheme.Motion.standard, value: model.phase)
    }

    // MARK: - 顶部标题区

    private var header: some View {
        HStack(alignment: .center, spacing: SkydiveTheme.Spacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: SkydiveTheme.Radius.small + 4, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [SkydiveTheme.Accent.coral, SkydiveTheme.Accent.indigo],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "sparkles")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 38, height: 38)
            .overlay {
                RoundedRectangle(cornerRadius: SkydiveTheme.Radius.small + 4, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.45), lineWidth: 1)
            }
            .shadow(color: SkydiveTheme.Accent.coral.opacity(0.32), radius: 8, x: 0, y: 4)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text("MiniSkydive")
                    .font(SkydiveTheme.Typography.title3)
                    .foregroundStyle(SkydiveTheme.Text.primary)
                Text("语音 + 视觉的手机操作助手")
                    .font(SkydiveTheme.Typography.caption)
                    .foregroundStyle(SkydiveTheme.Text.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            Spacer(minLength: 0)

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(SkydiveTheme.Text.primary)
                    .frame(width: 44, height: 44)
                    .glassCapsule(style: .regular, interactive: true, shadow: .badge)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开设置")
        }
    }

    // MARK: - 连接状态卡

    private var statusCard: some View {
        GlassCard(padding: SkydiveTheme.Spacing.md, shadow: .card) {
            VStack(alignment: .leading, spacing: SkydiveTheme.Spacing.sm) {
                HStack(spacing: SkydiveTheme.Spacing.sm) {
                    StatusPill(
                        title: "iCTRL \(model.connectionStatusText)",
                        state: model.connectionStatusPillState,
                        systemImage: "bolt.horizontal.circle.fill",
                        action: {
                            Task { await model.refreshStatus() }
                        }
                    )
                    StatusPill(
                        title: model.llmConfigured ? "模型 已配置" : "模型 未配置",
                        state: model.modelStatusPillState,
                        systemImage: "cpu",
                        action: onOpenSettings
                    )
                    Spacer(minLength: 0)
                }

                Text(model.connectionStatusDetail)
                    .font(SkydiveTheme.Typography.footnote)
                    .foregroundStyle(SkydiveTheme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                    .animation(SkydiveTheme.Motion.standard, value: model.connectionStatusDetail)

                if case .notPaired = model.ictrlStatus {
                    Button {
                        onOpenSettings()
                    } label: {
                        HStack(spacing: 4) {
                            Text("去设置配对")
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .font(SkydiveTheme.Typography.captionBold)
                        .foregroundStyle(SkydiveTheme.Accent.coral)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 步骤流

    private var stepsCard: some View {
        GlassCard(padding: SkydiveTheme.Spacing.sm, shadow: .card) {
            VStack(alignment: .leading, spacing: SkydiveTheme.Spacing.xs) {
                HStack(spacing: 6) {
                    Image(systemName: "list.bullet.rectangle.portrait")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SkydiveTheme.Text.secondary)
                    Text("步骤记录")
                        .font(SkydiveTheme.Typography.captionBold)
                        .foregroundStyle(SkydiveTheme.Text.secondary)
                    Spacer(minLength: 0)
                    Text("\(model.steps.count) 条")
                        .font(SkydiveTheme.Typography.caption)
                        .foregroundStyle(SkydiveTheme.Text.tertiary)
                }
                .padding(.horizontal, 6)
                .padding(.top, 4)

                if model.steps.isEmpty {
                    VStack(spacing: SkydiveTheme.Spacing.sm) {
                        Image(systemName: "text.badge.plus")
                            .font(.system(size: 24, weight: .light))
                            .foregroundStyle(SkydiveTheme.Text.tertiary)
                        Text("暂无步骤")
                            .font(SkydiveTheme.Typography.subheadline.weight(.medium))
                            .foregroundStyle(SkydiveTheme.Text.secondary)
                        Text("任务开始后，模型指令、执行结果与错误会按顺序显示在这里")
                            .font(SkydiveTheme.Typography.caption)
                            .foregroundStyle(SkydiveTheme.Text.tertiary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, SkydiveTheme.Spacing.lg)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, SkydiveTheme.Spacing.xl)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(model.steps) { entry in
                            StepRow(entry: entry)
                                .id(entry.id)
                                .transition(.asymmetric(
                                    insertion: .move(edge: .bottom).combined(with: .opacity),
                                    removal: .opacity
                                ))
                        }
                    }
                    .animation(SkydiveTheme.Motion.quick, value: model.steps.last?.id)
                }
            }
        }
    }

    // MARK: - 底部输入区

    private var bottomBar: some View {
        VStack(spacing: SkydiveTheme.Spacing.sm + 2) {
            HStack(alignment: .bottom, spacing: SkydiveTheme.Spacing.sm) {
                TextField(
                    "描述任务，例如：打开设置并查看 Wi-Fi",
                    text: $model.taskInput,
                    axis: .vertical
                )
                .lineLimit(1...4)
                .font(SkydiveTheme.Typography.body)
                .foregroundStyle(SkydiveTheme.Text.primary)
                .tint(SkydiveTheme.Accent.coral)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($isInputFocused)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(minHeight: 48)
                .glassSurface(
                    cornerRadius: SkydiveTheme.Radius.card,
                    style: .regular,
                    interactive: true,
                    shadow: .none
                )
                .accessibilityLabel("任务输入框")

                micButton
            }

            HStack(spacing: SkydiveTheme.Spacing.sm + 2) {
                Button {
                    isInputFocused = false
                    withAnimation(SkydiveTheme.Motion.standard) {
                        model.clearSession()
                    }
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(SkydiveTheme.Text.primary)
                        .frame(width: 48, height: 48)
                        .glassSurface(
                            cornerRadius: SkydiveTheme.Radius.card,
                            interactive: true,
                            shadow: .badge
                        )
                }
                .buttonStyle(.plain)
                .disabled(!model.canClearSession)
                .opacity(model.canClearSession ? 1 : 0.4)
                .accessibilityLabel("清空会话")

                if model.isRunning {
                    Button(role: .destructive) {
                        isInputFocused = false
                        model.stopTask()
                    } label: {
                        Label("停止任务", systemImage: "stop.fill")
                    }
                    .buttonStyle(GlassButtonStyle(variant: .destructive, expands: true))
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .accessibilityLabel("停止任务")
                } else {
                    Button {
                        isInputFocused = false
                        model.startTask()
                    } label: {
                        Label("开始任务", systemImage: "play.fill")
                    }
                    .buttonStyle(GlassButtonStyle(variant: .prominent, expands: true))
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .accessibilityLabel("开始任务")
                }
            }
            .animation(SkydiveTheme.Motion.quick, value: model.isRunning)
        }
        .padding(.horizontal, SkydiveTheme.Spacing.lg)
        .padding(.top, SkydiveTheme.Spacing.sm + 2)
        .padding(.bottom, SkydiveTheme.Spacing.sm)
    }

    /// 语音输入按钮：实时监听模式下点按开始/暂停持续监听（说话实时填入输入框）；
    /// 云端模式下点按开始/结束录音并转写；转写 / 启动中显示进度。
    private var micButton: some View {
        let busy = model.isStartingRecording || model.isTranscribing
        let recording = model.isRecordingVoice
        let live = model.isLiveListening
        let disabled = model.isRunning || busy

        return Button {
            isInputFocused = false
            model.toggleRecording()
        } label: {
            ZStack {
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(recording ? .white : SkydiveTheme.Accent.coral)
                } else {
                    Image(systemName: recording ? "stop.fill" : "mic.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(recording ? Color.white : SkydiveTheme.Accent.coral)
                        .symbolEffect(.pulse, isActive: recording && !reduceMotion)
                }
            }
            .frame(width: 48, height: 48)
            .background {
                if recording {
                    RoundedRectangle(cornerRadius: SkydiveTheme.Radius.card, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [SkydiveTheme.Accent.coral, SkydiveTheme.Accent.rose],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .shadow(color: SkydiveTheme.Accent.coral.opacity(0.42), radius: 10, x: 0, y: 5)
                } else {
                    Color.clear.glassSurface(
                        cornerRadius: SkydiveTheme.Radius.card,
                        interactive: true,
                        shadow: .badge
                    )
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: SkydiveTheme.Radius.card, style: .continuous))
            .scaleEffect(recording && !reduceMotion ? 1.03 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .animation(SkydiveTheme.Motion.quick, value: recording)
        .animation(SkydiveTheme.Motion.quick, value: busy)
        .accessibilityLabel(recording ? (live ? "暂停实时监听" : "停止录音并识别") : "语音输入")
        .accessibilityHint(micAccessibilityHint(recording: recording, live: live))
    }

    private func micAccessibilityHint(recording: Bool, live: Bool) -> String {
        if recording {
            return live ? "结束当前这句话并暂停实时监听" : "结束录音，识别后填入任务输入框"
        }
        return model.isLiveVoiceMode ? "点击开始实时监听，说话会实时填入任务输入框" : "点击开始录音"
    }
}
