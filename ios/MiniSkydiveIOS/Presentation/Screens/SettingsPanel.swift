import SwiftUI

/// 侧边栏「设置」分组：iCTRL 引擎与配对、模型（OpenAI 兼容）、语音识别（ASR）、后台保活。
///
/// 文本输入失焦 / 提交 / 切换分组 / 关闭侧边栏时写回 `SettingsEditor.commit()`；
/// 开关、步进器与识别方式切换即时生效并持久化。
struct SettingsPanel: View {
    let model: AppModel
    @Bindable var editor: SettingsEditor

    @State private var showLLMKey = false
    @State private var showASRKey = false
    @FocusState private var focusedField: Field?

    enum Field: Hashable {
        case ictrlURL
        case llmBaseURL, llmModel, llmAPIKey
        case asrBaseURL, asrModel, asrAPIKey, asrLanguage
    }

    var body: some View {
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
        .onChange(of: focusedField) { oldValue, newValue in
            if oldValue != nil, oldValue != newValue {
                editor.commit()
            }
        }
    }

    /// 提交草稿并收起键盘（关闭侧边栏 / 切换分组前调用）。
    func commitAndDismissKeyboard() {
        focusedField = nil
        editor.commit()
    }

    // MARK: - iCTRL 引擎

    private var ictrlSection: some View {
        sectionCard(title: "iCTRL 引擎", icon: "bolt.horizontal.circle.fill") {
            labeledField("服务地址", hint: "默认 http://127.0.0.1:8200（本机回环）。") {
                plainTextField("http://127.0.0.1:8200", text: $editor.draft.ictrl.baseURL, field: .ictrlURL, keyboard: .URL)
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("随语音球自动启停 iCTRL")
                        .font(SkydiveTheme.Typography.subheadline)
                        .foregroundStyle(SkydiveTheme.Text.primary)
                    Text("开启语音前自动检测并拉起；关闭语音时尝试优雅停止服务（需已配对）。")
                        .font(SkydiveTheme.Typography.caption)
                        .foregroundStyle(SkydiveTheme.Text.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("随语音球自动启停 iCTRL", isOn: autoLaunchBinding)
                    .labelsHidden()
                    .tint(SkydiveTheme.Accent.coral)
            }
            .frame(minHeight: 44)

            Button {
                focusedField = nil
                editor.commit()
                Task { await model.startOrReconnectICTRL() }
            } label: {
                HStack(spacing: 6) {
                    if model.isStartingICTRL {
                        ProgressView()
                            .controlSize(.small)
                            .tint(SkydiveTheme.Text.primary)
                    } else {
                        Image(systemName: "power")
                    }
                    Text(startICTRLButtonTitle)
                }
            }
            .buttonStyle(GlassButtonStyle(variant: .secondary, expands: true))
            .disabled(model.isStartingICTRL || model.isCheckingConnection || model.isStoppingICTRL)
            .accessibilityHint("iCTRL 未运行时打开 ictrl://start 拉起并等待就绪；已运行时重新探测连接状态")

            Button {
                focusedField = nil
                editor.commit()
                Task { await model.refreshStatus() }
            } label: {
                HStack(spacing: 6) {
                    if model.isCheckingConnection && !model.isStartingICTRL {
                        ProgressView()
                            .controlSize(.small)
                            .tint(SkydiveTheme.Text.primary)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text(model.isCheckingConnection && !model.isStartingICTRL ? "正在检查连接…" : "检查连接")
                }
            }
            .buttonStyle(GlassButtonStyle(variant: .secondary, expands: true))
            .disabled(model.isCheckingConnection || model.isStartingICTRL || model.isStoppingICTRL)

            Button {
                focusedField = nil
                editor.commit()
                Task { await model.stopICTRLManually() }
            } label: {
                HStack(spacing: 6) {
                    if model.isStoppingICTRL {
                        ProgressView()
                            .controlSize(.small)
                            .tint(SkydiveTheme.Text.primary)
                    } else {
                        Image(systemName: "stop.fill")
                    }
                    Text(model.isStoppingICTRL ? "正在停止 iCTRL…" : "停止 iCTRL")
                }
            }
            .buttonStyle(GlassButtonStyle(variant: .secondary, expands: true))
            .disabled(model.isStoppingICTRL || model.isStartingICTRL || model.isCheckingConnection || isICTRLNotRunning)
            .accessibilityHint("已配对时通过 RPC 优雅停止 iCTRL 服务")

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
                    .foregroundStyle(model.ictrlLaunchGuidance == nil ? SkydiveTheme.Text.secondary : SkydiveTheme.Accent.rose)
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
                editor.commit()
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
            .disabled(model.isPairing || model.isStartingICTRL || model.isStoppingICTRL)

            if case .paired = model.ictrlStatus {
                Button(role: .destructive) {
                    focusedField = nil
                    editor.commit()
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
                plainTextField("https://api.openai.com/v1", text: $editor.draft.llm.baseURL, field: .llmBaseURL, keyboard: .URL)
            }
            labeledField("Model") {
                plainTextField("例如 gpt-4o-mini / qwen-vl-max", text: $editor.draft.llm.model, field: .llmModel, keyboard: .asciiCapable)
            }
            labeledField("API Key", hint: "本地 Ollama 等无需鉴权的服务可留空。") {
                secretField("sk-…", text: $editor.draft.llm.apiKey, isRevealed: $showLLMKey, field: .llmAPIKey)
            }
            HStack(spacing: 8) {
                Text("最大步数")
                    .font(SkydiveTheme.Typography.subheadline)
                    .foregroundStyle(SkydiveTheme.Text.primary)
                Spacer(minLength: 0)
                Text("\(editor.draft.llm.maxSteps)")
                    .font(SkydiveTheme.Typography.subheadline.weight(.semibold))
                    .foregroundStyle(SkydiveTheme.Accent.coral)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Stepper("最大步数", value: maxStepsBinding, in: 2...48)
                    .labelsHidden()
            }
            .frame(minHeight: 44)

            statusHint(
                ok: editor.draft.llm.isConfigured,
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

            VStack(alignment: .leading, spacing: 8) {
                Text("识别方式")
                    .font(SkydiveTheme.Typography.captionBold)
                    .foregroundStyle(SkydiveTheme.Text.secondary)
                ForEach(ASRProvider.allCases, id: \.self) { provider in
                    providerOption(provider)
                }
            }
            .opacity(editor.draft.asr.enabled ? 1 : 0.55)

            if editor.draft.asr.provider == .system {
                labeledField("Language", hint: "例如 zh-CN、en-US；留空默认 zh-CN。设备端可用时离线识别，否则由系统回退到 Apple 服务器识别。") {
                    plainTextField("zh-CN", text: $editor.draft.asr.language, field: .asrLanguage, keyboard: .asciiCapable)
                }
                .opacity(editor.draft.asr.enabled ? 1 : 0.55)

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
                .opacity(editor.draft.asr.enabled ? 1 : 0.55)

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
                    okText: "iOS 自带语音识别无需 Base URL / API Key；首次开启时系统会申请语音识别与麦克风权限。在主页轻点语音球开始或停止聆听。",
                    badText: ""
                )
            } else {
                VStack(alignment: .leading, spacing: SkydiveTheme.Spacing.md) {
                    labeledField("Base URL") {
                        plainTextField("https://api.openai.com/v1", text: $editor.draft.asr.baseURL, field: .asrBaseURL, keyboard: .URL)
                    }
                    labeledField("Model") {
                        plainTextField("whisper-1", text: $editor.draft.asr.model, field: .asrModel, keyboard: .asciiCapable)
                    }
                    labeledField("API Key") {
                        secretField("sk-…", text: $editor.draft.asr.apiKey, isRevealed: $showASRKey, field: .asrAPIKey)
                    }
                    labeledField("Language", hint: "例如 zh、en；留空由服务自动识别。") {
                        plainTextField("zh", text: $editor.draft.asr.language, field: .asrLanguage, keyboard: .asciiCapable)
                    }
                }
                .opacity(editor.draft.asr.enabled ? 1 : 0.55)

                statusHint(
                    ok: editor.draft.asr.isConfigured,
                    okText: "语音识别已配置。",
                    badText: "尚未配置：请填写 Base URL 与 Model。"
                )
            }

            if editor.draft.asr.enabled {
                Text(editor.draft.asr.provider == .system
                    ? (editor.draft.asr.autoStartTask
                        ? "在主页轻点语音球开始持续聆听（再点一次停止）：说话的中间结果实时显示在语音球下方，说完一句（停顿约 1.5 秒）自动以该句为目标开始任务；任务期间继续监听，新的一句会中止当前任务并开始新任务（可在上方关闭「识别到后立即开始任务」）。"
                        : "在主页轻点语音球开始持续聆听（再点一次停止）：说话的中间结果实时显示在语音球下方，说完一句自动保留并继续听下一句；关闭自动开始任务时仅显示识别文本，不会执行任务（可打开上方「识别到后立即开始任务」）。")
                    : "云端方式不支持实时流式：在主页轻点语音球开始录音，再点一次结束并上传转写，识别文本显示在语音球下方。")
                    .font(SkydiveTheme.Typography.caption)
                    .foregroundStyle(SkydiveTheme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func providerOption(_ provider: ASRProvider) -> some View {
        let selected = editor.draft.asr.provider == provider
        let icon = provider == .system ? "iphone" : "cloud"
        let title = provider == .system ? "iOS 自带（设备端）" : "OpenAI 兼容服务"
        let subtitle = provider == .system ? "无需配置，持续实时监听" : "录音后上传转写，不支持实时流式"
        return Button {
            focusedField = nil
            editor.setASRProvider(provider)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(selected ? SkydiveTheme.Accent.coral : SkydiveTheme.Text.secondary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill((selected ? SkydiveTheme.Accent.coral : SkydiveTheme.Accent.neutral).opacity(0.14)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(SkydiveTheme.Typography.footnote.weight(.semibold))
                        .foregroundStyle(SkydiveTheme.Text.primary)
                    Text(subtitle)
                        .font(SkydiveTheme.Typography.caption)
                        .foregroundStyle(SkydiveTheme.Text.tertiary)
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(selected ? SkydiveTheme.Accent.coral : SkydiveTheme.Text.tertiary.opacity(0.6))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: SkydiveTheme.Radius.small + 4, style: .continuous)
                    .fill(selected ? SkydiveTheme.Accent.coral.opacity(0.10) : SkydiveTheme.glassFill.opacity(0.45))
            }
            .overlay {
                RoundedRectangle(cornerRadius: SkydiveTheme.Radius.small + 4, style: .continuous)
                    .strokeBorder(
                        selected ? SkydiveTheme.Accent.coral.opacity(0.65) : SkydiveTheme.strokeSubtle,
                        lineWidth: selected ? 1.1 : 0.8
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: SkydiveTheme.Radius.small + 4, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityLabel("识别方式：\(title)，\(subtitle)")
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
        Text("提示：默认在开启语音前自动检测并拉起 iCTRL，关闭语音时尝试优雅停止 iCTRL（需已配对）；iCTRL 未安装、超时或未挂载开发者镜像时会在主页与上方给出引导，也可在此手动启动 / 停止。")
            .font(SkydiveTheme.Typography.caption)
            .foregroundStyle(SkydiveTheme.Text.tertiary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SkydiveTheme.Spacing.sm)
    }

    // MARK: - 绑定

    private var autoLaunchBinding: Binding<Bool> {
        Binding(
            get: { editor.draft.autoLaunchICTRLEnabled },
            set: { editor.setAutoLaunchICTRLEnabled($0) }
        )
    }

    private var isICTRLNotRunning: Bool {
        if case .runnerNotRunning = model.ictrlStatus { return true }
        return false
    }

    private var startICTRLButtonTitle: String {
        if model.isStartingICTRL { return "正在启动 iCTRL…" }
        switch model.ictrlStatus {
        case .runnerNotRunning: return "启动 iCTRL"
        case .notPaired, .paired: return "重新连接 iCTRL"
        }
    }

    private var maxStepsBinding: Binding<Int> {
        Binding(
            get: { editor.draft.llm.maxSteps },
            set: { editor.setMaxSteps($0) }
        )
    }

    private var asrEnabledBinding: Binding<Bool> {
        Binding(
            get: { editor.draft.asr.enabled },
            set: { editor.setASREnabled($0) }
        )
    }

    private var asrAutoStartBinding: Binding<Bool> {
        Binding(
            get: { editor.draft.asr.autoStartTask },
            set: { editor.setAutoStartTask($0) }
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
            get: { editor.draft.keepAliveEnabled },
            set: { editor.setKeepAliveEnabled($0) }
        )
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
            .onSubmit { editor.commit() }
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
            .onSubmit { editor.commit() }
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
