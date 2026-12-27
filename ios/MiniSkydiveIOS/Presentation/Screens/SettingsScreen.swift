import SwiftUI

/// 设置页：iCTRL 引擎与配对、模型（OpenAI 兼容）、语音识别（ASR）、后台保活。
///
/// 文本输入失焦 / 提交 / 关闭页面时写回 `AppModel.saveSettings`；开关与步进器即时生效。
/// 所有字段按玻璃卡片分组，浅色 / 深色模式均由设计系统 token 自适应。
struct SettingsScreen: View {
    let model: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var draft: AppSettings
    @State private var showLLMKey = false
    @State private var showASRKey = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case ictrlURL
        case llmBaseURL, llmModel, llmAPIKey
        case asrBaseURL, asrModel, asrAPIKey, asrLanguage
    }

    init(model: AppModel, initialSettings: AppSettings) {
        self.model = model
        _draft = State(initialValue: initialSettings)
    }

    var body: some View {
        ZStack {
            SkydiveBackdrop()
            VStack(spacing: 0) {
                topBar
                ScrollView {
                    VStack(spacing: SkydiveTheme.Spacing.lg) {
                        ictrlSection
                        llmSection
                        asrSection
                        keepAliveSection
                        footerNote
                    }
                    .padding(.horizontal, SkydiveTheme.Spacing.lg)
                    .padding(.top, SkydiveTheme.Spacing.xs)
                    .padding(.bottom, SkydiveTheme.Spacing.xxl)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .onChange(of: focusedField) { oldValue, newValue in
            if oldValue != nil, oldValue != newValue {
                commit()
            }
        }
        .onDisappear {
            commit()
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 1) {
                Text("设置")
                    .font(SkydiveTheme.Typography.title)
                    .foregroundStyle(SkydiveTheme.Text.primary)
                Text("修改会自动保存")
                    .font(SkydiveTheme.Typography.caption)
                    .foregroundStyle(SkydiveTheme.Text.tertiary)
            }
            Spacer()
            Button {
                focusedField = nil
                commit()
                dismiss()
            } label: {
                Text("完成")
                    .font(SkydiveTheme.Typography.headline)
                    .foregroundStyle(SkydiveTheme.Accent.coral)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("完成并关闭设置")
        }
        .padding(.horizontal, SkydiveTheme.Spacing.xl)
        .padding(.top, SkydiveTheme.Spacing.lg + 6)
        .padding(.bottom, SkydiveTheme.Spacing.sm)
    }

    // MARK: - iCTRL 引擎

    private var ictrlSection: some View {
        sectionCard(title: "iCTRL 引擎", icon: "bolt.horizontal.circle.fill") {
            labeledField("服务地址", hint: "默认 http://127.0.0.1:8200（本机回环）。") {
                plainTextField("http://127.0.0.1:8200", text: $draft.ictrl.baseURL, field: .ictrlURL, keyboard: .URL)
            }

            Button {
                focusedField = nil
                commit()
                Task { await model.refreshStatus() }
            } label: {
                HStack(spacing: 6) {
                    if model.isCheckingConnection {
                        ProgressView()
                            .controlSize(.small)
                            .tint(SkydiveTheme.Text.primary)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text(model.isCheckingConnection ? "正在检查连接…" : "检查连接")
                }
            }
            .buttonStyle(GlassButtonStyle(variant: .secondary, expands: true))
            .disabled(model.isCheckingConnection)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 6) {
                    Circle()
                        .fill(model.connectionStatusPillState.color)
                        .frame(width: 8, height: 8)
                        .padding(.top, 5)
                    Text(model.pairingStatusText)
                        .font(SkydiveTheme.Typography.footnote.weight(.medium))
                        .foregroundStyle(SkydiveTheme.Text.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(model.connectionStatusDetail)
                    .font(SkydiveTheme.Typography.caption)
                    .foregroundStyle(SkydiveTheme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let pairingMessage = model.pairingMessage, !pairingMessage.isEmpty {
                    Text(pairingMessage)
                        .font(SkydiveTheme.Typography.footnote.weight(.semibold))
                        .foregroundStyle(pairingMessageColor(pairingMessage))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("配对结果：\(pairingMessage)")
                }
            }
            .padding(SkydiveTheme.Spacing.sm + 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: SkydiveTheme.Radius.small + 2, style: .continuous)
                    .fill(SkydiveTheme.glassFill.opacity(0.55))
            }

            Button {
                focusedField = nil
                commit()
                Task { await model.pairDevice() }
            } label: {
                HStack(spacing: 8) {
                    if model.isPairing {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                        Text("等待在 iCTRL 通知中允许…")
                    } else {
                        Image(systemName: "link.badge.plus")
                        Text("配对 iCTRL")
                    }
                }
            }
            .buttonStyle(GlassButtonStyle(variant: .prominent, expands: true))
            .disabled(model.isPairing)

            if case .paired = model.ictrlStatus {
                Button(role: .destructive) {
                    focusedField = nil
                    Task { await model.unpairDevice() }
                } label: {
                    Label("解除配对", systemImage: "link.badge.minus")
                }
                .buttonStyle(GlassButtonStyle(variant: .secondary, expands: true))
            }
        }
    }

    // MARK: - 模型

    private var llmSection: some View {
        sectionCard(title: "模型（OpenAI 兼容）", icon: "cpu") {
            labeledField("Base URL") {
                plainTextField("https://api.openai.com/v1", text: $draft.llm.baseURL, field: .llmBaseURL, keyboard: .URL)
            }
            labeledField("Model") {
                plainTextField("例如 gpt-4o-mini / qwen-vl-max", text: $draft.llm.model, field: .llmModel, keyboard: .asciiCapable)
            }
            labeledField("API Key", hint: "本地 Ollama 等无需鉴权的服务可留空。") {
                secretField("sk-…", text: $draft.llm.apiKey, isRevealed: $showLLMKey, field: .llmAPIKey)
            }
            HStack(spacing: 8) {
                Text("最大步数")
                    .font(SkydiveTheme.Typography.subheadline)
                    .foregroundStyle(SkydiveTheme.Text.primary)
                Spacer(minLength: 0)
                Text("\(draft.llm.maxSteps)")
                    .font(SkydiveTheme.Typography.subheadline.weight(.semibold))
                    .foregroundStyle(SkydiveTheme.Accent.coral)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Stepper("最大步数", value: maxStepsBinding, in: 2...48)
                    .labelsHidden()
            }
            .frame(minHeight: 44)

            statusHint(
                ok: draft.llm.isConfigured,
                okText: "模型已配置，可以开始任务。",
                badText: "尚未配置：请填写 Base URL 与 Model。"
            )
        }
    }

    // MARK: - 语音识别

    private var asrSection: some View {
        sectionCard(title: "语音识别（ASR）", icon: "waveform") {
            HStack(spacing: 8) {
                Text("启用语音识别")
                    .font(SkydiveTheme.Typography.subheadline)
                    .foregroundStyle(SkydiveTheme.Text.primary)
                Spacer(minLength: 0)
                Toggle("启用语音识别", isOn: asrEnabledBinding)
                    .labelsHidden()
                    .tint(SkydiveTheme.Accent.coral)
            }
            .frame(minHeight: 44)

            VStack(alignment: .leading, spacing: 6) {
                Text("识别方式")
                    .font(SkydiveTheme.Typography.captionBold)
                    .foregroundStyle(SkydiveTheme.Text.secondary)
                HStack(spacing: 8) {
                    ForEach(ASRProvider.allCases, id: \.self) { provider in
                        Button {
                            focusedField = nil
                            draft.asr.provider = provider
                            if provider == .system,
                               draft.asr.language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                draft.asr.language = "zh-CN"
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: provider == .system ? "iphone" : "cloud")
                                    .font(.system(size: 13, weight: .semibold))
                                Text(provider == .system ? "iOS 自带（设备端）" : "OpenAI 兼容服务")
                            }
                        }
                        .buttonStyle(GlassButtonStyle(
                            variant: draft.asr.provider == provider ? .prominent : .secondary,
                            expands: true
                        ))
                        .accessibilityAddTraits(draft.asr.provider == provider ? .isSelected : [])
                    }
                }
            }
            .opacity(draft.asr.enabled ? 1 : 0.55)

            if draft.asr.provider == .system {
                labeledField("Language", hint: "例如 zh-CN、en-US；留空默认 zh-CN。设备端可用时离线识别，否则由系统回退到 Apple 服务器识别。") {
                    plainTextField("zh-CN", text: $draft.asr.language, field: .asrLanguage, keyboard: .asciiCapable)
                }
                .opacity(draft.asr.enabled ? 1 : 0.55)

                HStack(spacing: 8) {
                    Text("识别到后立即开始任务")
                        .font(SkydiveTheme.Typography.subheadline)
                        .foregroundStyle(SkydiveTheme.Text.primary)
                    Spacer(minLength: 0)
                    Toggle("识别到后立即开始任务", isOn: asrAutoStartBinding)
                        .labelsHidden()
                        .tint(SkydiveTheme.Accent.coral)
                }
                .frame(minHeight: 44)
                .opacity(draft.asr.enabled ? 1 : 0.55)

                HStack(spacing: 8) {
                    Text("说到一半提前执行")
                        .font(SkydiveTheme.Typography.subheadline)
                        .foregroundStyle(SkydiveTheme.Text.primary)
                    Spacer(minLength: 0)
                    Toggle("说到一半提前执行", isOn: asrEarlyActionBinding)
                        .labelsHidden()
                        .tint(SkydiveTheme.Accent.coral)
                }
                .frame(minHeight: 44)
                .opacity(draft.asr.enabled ? 1 : 0.55)

                statusHint(
                    ok: true,
                    okText: "使用 iOS 自带语音识别，开启后自动实时监听（无需按麦克风、无需 Base URL / API Key）；首次使用时系统会申请语音识别与麦克风权限。",
                    badText: ""
                )
            } else {
                VStack(alignment: .leading, spacing: SkydiveTheme.Spacing.md) {
                    labeledField("Base URL") {
                        plainTextField("https://api.openai.com/v1", text: $draft.asr.baseURL, field: .asrBaseURL, keyboard: .URL)
                    }
                    labeledField("Model") {
                        plainTextField("whisper-1", text: $draft.asr.model, field: .asrModel, keyboard: .asciiCapable)
                    }
                    labeledField("API Key") {
                        secretField("sk-…", text: $draft.asr.apiKey, isRevealed: $showASRKey, field: .asrAPIKey)
                    }
                    labeledField("Language", hint: "例如 zh、en；留空由服务自动识别。") {
                        plainTextField("zh", text: $draft.asr.language, field: .asrLanguage, keyboard: .asciiCapable)
                    }
                }
                .opacity(draft.asr.enabled ? 1 : 0.55)

                statusHint(
                    ok: draft.asr.isConfigured,
                    okText: "语音识别已配置。",
                    badText: "尚未配置：请填写 Base URL 与 Model。"
                )
            }

            if draft.asr.enabled {
                Text(draft.asr.provider == .system
                    ? (draft.asr.autoStartTask
                        ? "启用后，主界面会自动进入持续实时监听（像桌面端一样随时说话）：说话的中间结果实时填入任务输入框，说完一句（停顿约 1.5 秒）会把识别文本作为任务目标立即开始执行，任务结束后自动继续听下一句。App 退到后台后仍会继续监听（状态栏会显示麦克风使用指示，耗电会增加），点主界面麦克风可暂停/继续（暂停时不会自动开始任务）；任务运行时会自动暂停监听，结束后恢复。"
                        : "启用后，主界面会自动进入持续实时监听（像桌面端一样随时说话）：说话的中间结果实时填入任务输入框，说完一句自动保留并继续听下一句；App 退到后台后仍会继续监听（状态栏会显示麦克风使用指示，耗电会增加），点主界面麦克风可暂停/继续；任务运行时会自动暂停监听，结束后恢复。当前只填入输入框，不会自动开始任务（可打开上方“识别到后立即开始任务”）。")
                    : "启用后，可在主界面任务输入框旁点击麦克风按钮说话；录音结束后会发送到以上 ASR 服务转写，并把识别文本填入输入框（云端服务不支持实时流式，需手动开始/结束）。")
                    .font(SkydiveTheme.Typography.caption)
                    .foregroundStyle(SkydiveTheme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - 后台保活

    private var keepAliveSection: some View {
        sectionCard(title: "后台保活", icon: "waveform.badge.mic") {
            HStack(spacing: 8) {
                Text("静音音频后台保活")
                    .font(SkydiveTheme.Typography.subheadline)
                    .foregroundStyle(SkydiveTheme.Text.primary)
                Spacer(minLength: 0)
                Toggle("静音音频后台保活", isOn: keepAliveBinding)
                    .labelsHidden()
                    .tint(SkydiveTheme.Accent.coral)
            }
            .frame(minHeight: 44)

            Text("使用静音音频让 App 在后台继续运行任务，会增加耗电。关闭后切到后台约 30 秒可能被系统挂起，正在运行的任务会中断。")
                .font(SkydiveTheme.Typography.caption)
                .foregroundStyle(SkydiveTheme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Circle()
                    .fill(model.keepAliveRunning ? SkydiveTheme.Accent.emerald : SkydiveTheme.Accent.neutral)
                    .frame(width: 8, height: 8)
                    .shadow(color: model.keepAliveRunning ? SkydiveTheme.Accent.emerald.opacity(0.6) : .clear, radius: 3)
                Text(model.keepAliveRunning ? "保活运行中" : "保活未运行")
                    .font(SkydiveTheme.Typography.footnote.weight(.medium))
                    .foregroundStyle(SkydiveTheme.Text.primary)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)

            if let error = model.keepAliveError {
                Text(error)
                    .font(SkydiveTheme.Typography.caption)
                    .foregroundStyle(SkydiveTheme.Accent.rose)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("保活错误：\(error)")
            }

            HStack(spacing: SkydiveTheme.Spacing.sm + 2) {
                Button {
                    model.startKeepAlive()
                } label: {
                    Label("测试开启", systemImage: "play.fill")
                }
                .buttonStyle(GlassButtonStyle(variant: .secondary))
                .disabled(model.keepAliveRunning)

                Button {
                    model.stopKeepAlive()
                } label: {
                    Label("停止", systemImage: "stop.fill")
                }
                .buttonStyle(GlassButtonStyle(variant: .secondary))
                .disabled(!model.keepAliveRunning)
            }
        }
    }

    private var footerNote: some View {
        Text("提示：iCTRL 未启动或未配对时任务仍会开始，但截图与执行会失败，并在主界面以红色错误提示显示。")
            .font(SkydiveTheme.Typography.caption)
            .foregroundStyle(SkydiveTheme.Text.tertiary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SkydiveTheme.Spacing.sm)
    }

    // MARK: - 绑定

    private var maxStepsBinding: Binding<Int> {
        Binding(
            get: { draft.llm.maxSteps },
            set: { newValue in
                draft.llm.maxSteps = newValue
                commit()
            }
        )
    }

    private var asrEnabledBinding: Binding<Bool> {
        Binding(
            get: { draft.asr.enabled },
            set: { newValue in
                draft.asr.enabled = newValue
                commit()
            }
        )
    }

    private var asrAutoStartBinding: Binding<Bool> {
        Binding(
            get: { draft.asr.autoStartTask },
            set: { newValue in
                draft.asr.autoStartTask = newValue
                commit()
            }
        )
    }

    private var asrEarlyActionBinding: Binding<Bool> {
        Binding(
            get: { draft.asr.earlyActionOnPartial },
            set: { newValue in
                draft.asr.earlyActionOnPartial = newValue
                commit()
            }
        )
    }

    private var keepAliveBinding: Binding<Bool> {
        Binding(
            get: { draft.keepAliveEnabled },
            set: { newValue in
                draft.keepAliveEnabled = newValue
                commit()
            }
        )
    }

    // MARK: - 保存

    private func commit() {
        model.saveSettings(draft)
    }

    private func pairingMessageColor(_ message: String) -> Color {
        if message.contains("成功") || message.contains("已解除") {
            return SkydiveTheme.Accent.emerald
        }
        return SkydiveTheme.Accent.rose
    }

    // MARK: - 通用组件

    private func sectionCard<Content: View>(
        title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        GlassCard(padding: SkydiveTheme.Spacing.lg, shadow: .card) {
            VStack(alignment: .leading, spacing: SkydiveTheme.Spacing.md) {
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SkydiveTheme.Accent.coral)
                    Text(title)
                        .font(SkydiveTheme.Typography.headline)
                        .foregroundStyle(SkydiveTheme.Text.primary)
                }
                content()
            }
        }
    }

    private func labeledField<Content: View>(
        _ label: String,
        hint: String? = nil,
        @ViewBuilder field: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(SkydiveTheme.Typography.captionBold)
                .foregroundStyle(SkydiveTheme.Text.secondary)
            field()
            if let hint {
                Text(hint)
                    .font(SkydiveTheme.Typography.caption)
                    .foregroundStyle(SkydiveTheme.Text.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func plainTextField(
        _ placeholder: String,
        text: Binding<String>,
        field: Field,
        keyboard: UIKeyboardType
    ) -> some View {
        TextField(placeholder, text: text)
            .keyboardType(keyboard)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .focused($focusedField, equals: field)
            .settingsFieldStyle()
    }

    private func secretField(
        _ placeholder: String,
        text: Binding<String>,
        isRevealed: Binding<Bool>,
        field: Field
    ) -> some View {
        HStack(spacing: 4) {
            Group {
                if isRevealed.wrappedValue {
                    TextField(placeholder, text: text)
                } else {
                    SecureField(placeholder, text: text)
                }
            }
            .keyboardType(.asciiCapable)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .focused($focusedField, equals: field)
            .font(SkydiveTheme.Typography.subheadline)
            .foregroundStyle(SkydiveTheme.Text.primary)
            .tint(SkydiveTheme.Accent.coral)
            .frame(minHeight: 44)

            Button {
                isRevealed.wrappedValue.toggle()
            } label: {
                Image(systemName: isRevealed.wrappedValue ? "eye.slash.fill" : "eye.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(SkydiveTheme.Text.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isRevealed.wrappedValue ? "隐藏 API Key" : "显示 API Key")
        }
        .padding(.leading, 12)
        .padding(.trailing, 2)
        .settingsFieldBackground()
    }

    private func statusHint(ok: Bool, okText: String, badText: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ok ? SkydiveTheme.Accent.emerald : SkydiveTheme.Accent.amber)
                .padding(.top, 1)
            Text(ok ? okText : badText)
                .font(SkydiveTheme.Typography.caption)
                .foregroundStyle(ok ? SkydiveTheme.Accent.emerald : SkydiveTheme.Accent.amber)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 输入框样式

private extension View {
    func settingsFieldBackground() -> some View {
        self
            .background {
                RoundedRectangle(cornerRadius: SkydiveTheme.Radius.small + 2, style: .continuous)
                    .fill(SkydiveTheme.glassFill.opacity(0.75))
            }
            .overlay {
                RoundedRectangle(cornerRadius: SkydiveTheme.Radius.small + 2, style: .continuous)
                    .strokeBorder(SkydiveTheme.strokeSubtle, lineWidth: 0.8)
            }
    }

    func settingsFieldStyle() -> some View {
        self
            .font(SkydiveTheme.Typography.subheadline)
            .foregroundStyle(SkydiveTheme.Text.primary)
            .tint(SkydiveTheme.Accent.coral)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .settingsFieldBackground()
    }
}
