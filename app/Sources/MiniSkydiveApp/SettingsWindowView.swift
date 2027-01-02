import AppKit
import MiniSkydiveKit
import SwiftUI

struct SettingsWindowView: View {
    @ObservedObject var vm: MiniSkydiveViewModel

    enum SectionTab: String, CaseIterable, Identifiable {
        case api = "API & Model"
        case general = "General"
        case permissions = "Permissions"
        case shortcuts = "Shortcuts"

        var id: String { rawValue }
        var icon: (String, Color) {
            switch self {
            case .api: return ("key.horizontal.fill", MSDesign.sky)
            case .general: return ("gearshape.fill", .gray)
            case .permissions: return ("lock.fill", MSDesign.emerald)
            case .shortcuts: return ("command", .gray)
            }
        }
    }

    @State private var selectedTab: SectionTab? = .api
    @State private var recordingShortcut: GlobalHotkeyAction?
    @State private var shortcutMonitor: Any?
    @State private var shortcutError: String?
    @State private var showingPresets = false
    @State private var presetQuery = ""

    var body: some View {
        NavigationSplitView {
            List(SectionTab.allCases, selection: $selectedTab) { tab in
                Label {
                    Text(LocalizedStringKey(tab.rawValue)).font(.system(size: 13))
                } icon: {
                    Image(systemName: tab.icon.0)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: LiquidGlassDesign.Radius.small, style: .continuous)
                                .fill(tab.icon.1.opacity(0.85))
                        )
                }
                .tag(tab)
            }
            .scrollContentBackground(.hidden)
            .navigationSplitViewColumnWidth(170)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    Divider()
                    Button(role: .destructive) {
                        NSApp.terminate(nil)
                    } label: {
                        Label("Quit MiniSkydive", systemImage: "power")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(MSDesign.rose)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        } detail: {
            Group {
                switch selectedTab ?? .api {
                case .api: apiTab
                case .general: generalTab
                case .permissions: permissionsTab
                case .shortcuts: shortcutsTab
                }
            }
            .formStyle(.grouped)
            .toggleStyle(IndigoSwitchStyle())
        }
        .tint(MSDesign.indigo)
        .frame(width: 680, height: 500)
        .onAppear {
            vm.refreshPermissions()
            Task { await vm.syncConfigFromBackend() }
        }
        .background(Color.clear)
    }

    private var apiTab: some View {
        Form {
            Section("Vision Reasoning LLM & Realtime API") {
                Picker("Protocol", selection: $vm.llmDialect) {
                    Text("HTTP VLM").tag("deepseek")
                    Text("OpenAI Realtime").tag("openai_realtime")
                    Text("Gemini Live").tag("gemini_live")
                }
                .pickerStyle(.segmented)
                if vm.llmDialect == "deepseek" {
                    Button(String(localized: "Browse Provider Presets…")) {
                        presetQuery = ""
                        showingPresets = true
                    }
                    .popover(isPresented: $showingPresets) { providerPresets }
                }
                TextField(vm.llmDialect == "deepseek" ? String(localized: "API Base URL") : String(localized: "Realtime WebSocket URL (optional)"), text: $vm.llmBaseURL)
                    .font(.system(.body, design: .monospaced))
                TextField(vm.llmDialect == "deepseek" ? String(localized: "Vision Model") : String(localized: "Realtime Model ID"), text: $vm.llmModel)
                    .font(.system(.body, design: .monospaced))
                HStack {
                    SecureField(
                        vm.hasSavedLLMToken ? String(localized: "Saved (enter to replace)") : String(localized: "API Key (sk-...)"),
                        text: $vm.llmTokenInput
                    )
                    .font(.system(.body, design: .monospaced))
                    if vm.hasSavedLLMToken {
                        Button("Clear") { vm.applyConfig(clearLLMToken: true) }
                    }
                }
            }

            Section("Speech Recognition") {
                Picker("Engine", selection: $vm.asrMode) {
                    Text("Local (On-Device)").tag("local")
                    Text("Custom / Self-Hosted API").tag("http")
                }
                .pickerStyle(.segmented)

                if vm.asrMode == "local" {
                    Picker("Local ASR Model", selection: Binding(
                        get: { vm.asrLocalProfile },
                        set: { vm.selectLocalASRProfile($0) }
                    )) {
                        if vm.asrLocalProfiles.isEmpty {
                            Text("SenseVoice-Small int8 (Bundled Default)").tag("sensevoice-small")
                            Text("Paraformer-zh-en int8 (High-Accuracy Chinese)").tag("paraformer-zh")
                            Text("Whisper-Small int8 (English & 99 Languages)").tag("whisper-small")
                        } else {
                            ForEach(vm.asrLocalProfiles) { prof in
                                let suffix = prof.installed ? " ✓" : (prof.downloading ? " (Downloading…)" : " (~\(prof.approxMB) MB)")
                                Text(prof.title + suffix).tag(prof.id)
                            }
                        }
                    }
                    Text("SenseVoice-Small is bundled offline. Selecting Paraformer or Whisper downloads once to local cache and hot-switches automatically.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    TextField("ASR Endpoint", text: $vm.asrEndpoint, prompt: Text("https://api.example.com/v1/audio/transcriptions"))
                        .font(.system(.body, design: .monospaced))
                    TextField("ASR Model", text: $vm.asrModel, prompt: Text("Model ID"))
                        .font(.system(.body, design: .monospaced))
                    HStack {
                        SecureField(
                            vm.hasSavedASRToken ? String(localized: "Saved (enter to replace)") : String(localized: "API Key (optional)"),
                            text: $vm.asrTokenInput
                        )
                        .font(.system(.body, design: .monospaced))
                        if vm.hasSavedASRToken {
                            Button("Clear") { vm.applyConfig(clearASRToken: true) }
                        }
                    }
                }
            }

            Section("Voice Output (TTS · Auto Barge-in)") {
                Toggle("Speak assistant replies aloud", isOn: $vm.ttsEnabled)
                if vm.ttsEnabled {
                    Picker("Voice Engine", selection: $vm.ttsMode) {
                        Text("System Native (0 MB)").tag("native")
                        Text("Custom TTS API (/v1/audio/speech)").tag("http")
                    }
                    .pickerStyle(.segmented)
                    if vm.ttsMode == "http" {
                        TextField("TTS Endpoint", text: $vm.ttsEndpoint, prompt: Text("https://api.example.com/v1/audio/speech"))
                            .font(.system(.body, design: .monospaced))
                        HStack {
                            TextField("TTS Model", text: $vm.ttsModel, prompt: Text("tts-1"))
                                .font(.system(.body, design: .monospaced))
                            TextField("Voice ID", text: $vm.ttsVoice, prompt: Text("alloy"))
                                .font(.system(.body, design: .monospaced))
                        }
                        HStack {
                            SecureField(
                                vm.hasSavedTTSToken ? String(localized: "Saved (enter to replace)") : String(localized: "API Key (optional)"),
                                text: $vm.ttsTokenInput
                            )
                            .font(.system(.body, design: .monospaced))
                            if vm.hasSavedTTSToken {
                                Button("Clear") { vm.applyConfig(clearTTSToken: true) }
                            }
                        }
                    }
                }
            }

            Section {
                HStack {
                    if let banner = vm.configBanner {
                        Text(banner.message)
                            .foregroundStyle(banner.succeeded ? .green : .red)
                    }
                    Spacer()
                    Button(vm.isSavingConfig ? String(localized: "Applying…") : String(localized: "Save & Apply")) {
                        vm.applyConfig()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.isSavingConfig)
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private var providerPresets: some View {
        let presets = HTTPVisionPreset.matching(presetQuery)
        return VStack(alignment: .leading, spacing: 10) {
            TextField("Search provider or model", text: $presetQuery)
            if presets.isEmpty {
                Text("No matching presets. You can enter a custom endpoint instead.")
                    .foregroundStyle(.secondary)
            }
            ForEach(presets) { preset in
                Button {
                    vm.selectHTTPVisionPreset(preset)
                    showingPresets = false
                } label: {
                    VStack(alignment: .leading) {
                        Text(preset.name).font(.headline)
                        Text(preset.model).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text("Presets only fill in the address and model. You can edit both before saving.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(width: 315)
    }

    private var generalTab: some View {
        Form {
            Section("Runtime Connection") {
                TextField("Backend WebSocket URL", text: $vm.brainWSURL)
                    .font(.system(.body, design: .monospaced))
                HStack {
                    Text("Status: \(String(localized: String.LocalizationValue(vm.connection.rawValue.capitalized)))")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reconnect") { vm.bootAndConnect() }
                }
            }

            Section("Control Target (Desktop & Phone)") {
                Picker("Target Device", selection: Binding(
                    get: { vm.deviceTarget },
                    set: { vm.applyDeviceTarget(target: $0) }
                )) {
                    Text("macOS Desktop").tag("auto")
                    Text("Android Phone (ADB)").tag("android")
                }
                .pickerStyle(.segmented)

                if vm.deviceTarget != "android" {
                    HStack {
                        Picker("Target Display", selection: Binding(
                            get: { vm.displayTarget },
                            set: { vm.applyDisplayTarget($0) }
                        )) {
                            ForEach(vm.availableDisplays) { disp in
                                Text(disp.name).tag(disp.id)
                            }
                        }
                        Button("Refresh") {
                            Task { await vm.refreshAvailableDisplays() }
                        }
                    }
                }

                if vm.deviceTarget == "android" {
                    HStack {
                        TextField("ADB Serial (blank = auto first USB/Wi-Fi phone)", text: $vm.adbSerial)
                            .font(.system(.body, design: .monospaced))
                            .onSubmit { vm.applyDeviceTarget() }
                        Button("Refresh ADB") {
                            Task { await vm.syncDeviceFromBackend(scanADB: true) }
                        }
                        Button("Open Live Phone Mirror") {
                            vm.openPhoneConsole()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    if !vm.adbDevices.isEmpty {
                        Text("Detected ADB devices: \(vm.adbDevices.joined(separator: ", "))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Connect an Android phone with USB Debugging enabled (or `adb connect <ip>:5555`). Speak into your Mac mic to control the phone.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Behavior") {
                Toggle("Allow desktop control (Drive mode)", isOn: $vm.driveMode)
                Toggle("Show virtual AI cursor overlay", isOn: $vm.virtualCursorEnabled)
                Toggle("Route short replies & transcripts to bottom captions", isOn: $vm.routeRepliesToCaptions)
                Toggle("Let model see MiniSkydive's own windows", isOn: $vm.letModelSeeOwnWindow)
            }
        }
        .scrollContentBackground(.hidden)
    }

    private var permissionsTab: some View {
        Form {
            Section("macOS Privacy & Security") {
                permissionRow(
                    title: "Screen Recording",
                    detail: "Required for live vision context and proactive screen watch.",
                    granted: vm.hasScreenPermission,
                    action: { vm.requestScreenPermission() }
                )
                permissionRow(
                    title: "Accessibility",
                    detail: "Required to click, type, scroll, and execute shortcuts on macOS.",
                    granted: vm.hasAccessibilityPermission,
                    action: { vm.requestAccessibilityPermission() }
                )
                permissionRow(
                    title: "Microphone",
                    detail: "Required for 7×24 real-time streaming voice input.",
                    granted: vm.hasMicPermission,
                    action: { vm.requestMicPermission() }
                )
            }

            Section {
                HStack(spacing: LiquidGlassDesign.Spacing.md) {
                    Button("Refresh Status") {
                        vm.refreshPermissions()
                    }
                    Button("Relaunch App") {
                        vm.relaunchApp()
                    }
                }
                Text("Tip: After replacing MiniSkydive with a newer build, if a switch in System Settings already shows ON but isn't recognized, select MiniSkydive, click '−' to remove it, then '+' to re-add it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
    }

    private func permissionRow(title: LocalizedStringKey, detail: LocalizedStringKey, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: LiquidGlassDesign.Spacing.xs) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Label("Granted", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button("Grant…", action: action)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var shortcutsTab: some View {
        Form {
            Section("Global Shortcuts") {
                editableShortcut(.toggleVoice, String(localized: "Pause or resume voice and screen watching"))
                editableShortcut(.toggleBar, String(localized: "Show or hide the Floating Companion Bar"))
                editableShortcut(.toggleDraw, String(localized: "Toggle screen drawing mode"))
                if let shortcutError {
                    Text(shortcutError).font(.callout).foregroundStyle(.red)
                }
                Button("Restore Defaults") {
                    shortcutError = vm.applyShortcuts([:]) ? nil : String(localized: "A default shortcut is already in use.")
                }
                .disabled(recordingShortcut != nil || vm.shortcuts.isEmpty)
            }
            Section("Emergency Controls") {
                shortcutRow("Esc", "Clear screen ink / stop the current task")
                shortcutRow("Esc × 2", "Pause 7×24 voice & screen watch immediately")
            }
        }
        .scrollContentBackground(.hidden)
        .onDisappear { finishRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            finishRecording()
        }
    }

    private func editableShortcut(_ action: GlobalHotkeyAction, _ title: String) -> some View {
        LabeledContent(title) {
            Button(recordingShortcut == action ? String(localized: "Press shortcut…") : vm.shortcut(for: action).displayName) {
                if recordingShortcut == action {
                    finishRecording()
                } else {
                    startRecording(action)
                }
            }
            .accessibilityLabel("\(title): \(recordingShortcut == action ? String(localized: "Press shortcut…") : vm.shortcut(for: action).displayName)")
            .help(String(localized: "Press a combination with Control, Option, or Command. Esc cancels recording."))
        }
    }

    private func startRecording(_ action: GlobalHotkeyAction) {
        finishRecording()
        vm.hotkeys.beginRecording()
        recordingShortcut = action
        shortcutError = nil
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == MiniSkydiveConstants.escapeKeyCode {
                finishRecording()
            } else if let shortcut = GlobalShortcut(event: event) {
                finishRecording(shortcut)
            } else if !event.isARepeat {
                shortcutError = String(localized: "Press a key together with Control, Option, or Command.")
            }
            return nil
        }
        if shortcutMonitor == nil { finishRecording() }
    }

    private func finishRecording(_ shortcut: GlobalShortcut? = nil) {
        guard let action = recordingShortcut else { return }
        if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
        shortcutMonitor = nil
        recordingShortcut = nil
        shortcutError = nil

        var updated = vm.shortcuts
        if let shortcut {
            if GlobalHotkeyAction.allCases.contains(where: { $0 != action && vm.shortcut(for: $0).matches(shortcut) }) {
                shortcutError = String(localized: "This shortcut is assigned to another MiniSkydive action.")
            } else {
                updated[action] = action.defaultShortcut.matches(shortcut) ? nil : shortcut
            }
        }
        if !vm.applyShortcuts(updated) { shortcutError = "This shortcut is unavailable or already in use." }
    }

    private func shortcutRow(_ keys: String, _ desc: LocalizedStringKey) -> some View {
        HStack {
            Text(keys)
                .font(.system(.body, design: .monospaced).weight(.semibold))
                .frame(width: 90, alignment: .leading)
            Text(desc)
                .foregroundStyle(.secondary)
        }
    }
}
