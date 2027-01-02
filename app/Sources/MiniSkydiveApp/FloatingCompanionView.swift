import AppKit
import MiniSkydiveKit
import SwiftUI

// MARK: - MiniSkydive Adaptive Design Tokens (alias the shared LiquidGlassDesign.Accent palette)

enum MSDesign {
    static let indigo = LiquidGlassDesign.Accent.indigoColor
    static let indigoHi = LiquidGlassDesign.Accent.indigoHiColor
    static let sky = LiquidGlassDesign.Accent.skyColor
    static let emerald = LiquidGlassDesign.Accent.emeraldColor
    static let amber = LiquidGlassDesign.Accent.amberColor
    static let rose = LiquidGlassDesign.Accent.roseColor
    static let purple = LiquidGlassDesign.Accent.purpleColor
}

struct IndigoSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: LiquidGlassDesign.Spacing.sm)
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? MSDesign.indigo : Color.primary.opacity(0.16))
                    .frame(width: 34, height: 19)
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
                    .frame(width: 15, height: 15)
                    .padding(.horizontal, 2)
            }
            .animation(.spring(response: 0.22, dampingFraction: 0.82), value: configuration.isOn)
            .onTapGesture { configuration.isOn.toggle() }
        }
    }
}

struct MSPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, LiquidGlassDesign.Spacing.md)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: LiquidGlassDesign.Radius.small, style: .continuous)
                    .fill(LinearGradient(colors: [MSDesign.indigo, MSDesign.sky], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .opacity(configuration.isPressed ? 0.82 : 1.0)
            )
    }
}

struct MSSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, LiquidGlassDesign.Spacing.md)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: LiquidGlassDesign.Radius.small, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : 0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: LiquidGlassDesign.Radius.small, style: .continuous)
                    .stroke(Color.primary.opacity(0.14), lineWidth: 0.8)
            )
    }
}

// MARK: - MiniSkydive Floating Companion Bar (560pt Frosted Material Capsule + Indigo/Cyan Gradient Border)

struct FloatingCompanionView: View {
    @ObservedObject var vm: MiniSkydiveViewModel
    @ObservedObject var presentation: FloatingBarPresentation
    var openSettings: () -> Void
    var openHistory: () -> Void
    var onSizeChange: (CGSize) -> Void
    var onMove: (CGPoint) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var focusedField: Field?
    @State private var drawer: DrawerKind = .none
    @Namespace private var companionNamespace

    enum DrawerKind { case none, ink, api, activity }
    enum Field: Hashable {
        case prompt
        case llmURL, llmModel, llmKey
        case asrURL, asrModel, asrKey
    }

    private let barWidth: CGFloat = 560
    private var isExpanded: Bool { presentation.isExpanded }
    private var collapsedPanelWidth: CGFloat { FloatingCompanionLayout.collapsedWidth }
    /// Keeps light text legible over the translucent Dock-like glass without making it opaque.
    private var glassTextShadow: Color {
        colorScheme == .dark ? Color.black.opacity(0.38) : Color.clear
    }

    private var barMorphAnimation: Animation {
        .spring(
            response: FloatingCompanionLayout.morphResponse,
            dampingFraction: FloatingCompanionLayout.morphDampingFraction
        )
    }

    var body: some View {
        VStack(alignment: .center, spacing: 10) {
            if isExpanded && showsTopContent {
                expandedTopContent
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom)))
            } else if let bubble = collapsedBubble {
                liveResponseCard(bubble)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom)))
            }
            morphingBar
        }
        .padding(.top, (isExpanded || collapsedBubble != nil) ? 14 : 0)
        .padding(.bottom, isExpanded ? FloatingCompanionLayout.expandedBottomInset : FloatingCompanionLayout.collapsedBottomInset)
        // Fixed expanded-width layout box: the capsule / bar stays horizontally centered inside
        // it while its own width animates, so the native glass morph grows symmetrically around
        // the panel center even though the transparent NSWindow snaps to its new frame first.
        .frame(width: FloatingCompanionLayout.expandedWidth)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { geo in
                let usesWideLayout = isExpanded || collapsedBubble != nil
                let measured = CGSize(
                    width: usesWideLayout ? FloatingCompanionLayout.expandedWidth : collapsedPanelWidth,
                    height: geo.size.height
                )
                Color.clear
                    .onAppear { onSizeChange(measured) }
                    .onChange(of: measured) { size in onSizeChange(size) }
            }
        )
        .onChange(of: focusedField) { field in
            presentation.setInputFocused(field != nil)
        }
        .onChange(of: isExpanded) { expanded in
            if !expanded { focusedField = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            guard let window = note.object as? NSWindow, window is FloatingBarPanel else { return }
            focusedField = nil
        }
        // Animations stay inside the centered layout box so the outer frame follows the
        // NSWindow size snap instantly instead of sliding from the compact origin.
        .animation(reduceMotion ? nil : barMorphAnimation, value: isExpanded)
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86), value: drawer)
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86), value: vm.bubble?.id)
        // Center the fixed-width layout box (it overflows the compact window horizontally while
        // collapsed, and the window clips the transparent margins) and pin it to the bottom edge.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    /// Assistant / live reply bubble that stays visible above the capsule even while collapsed.
    private var collapsedBubble: LiveBubble? {
        guard !isExpanded, let bubble = vm.bubble, !bubble.usesScreenCaption else { return nil }
        return bubble
    }

    private var showsTopContent: Bool {
        if vm.connectionNote != nil, vm.connection != .connected { return true }
        if vm.connection == .connected,
           !vm.permissionBannerDismissed,
           (vm.screenCaptureBlocked || vm.micCaptureBlocked || vm.micSilentWarning || vm.accessibilityBlocked) {
            return true
        }
        if let b = vm.bubble, !b.usesScreenCaption { return true }
        return drawer != .none
    }

    @ViewBuilder
    private var expandedTopContent: some View {
        if let note = vm.connectionNote, vm.connection != .connected {
            connectionStrip(note)
        } else if vm.connection == .connected,
                  !vm.permissionBannerDismissed,
                  (vm.screenCaptureBlocked || vm.micCaptureBlocked || vm.micSilentWarning || vm.accessibilityBlocked) {
            permissionWarningStrip
        }

        if let b = vm.bubble, !b.usesScreenCaption {
            liveResponseCard(b)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }

        switch drawer {
        case .none:
            EmptyView()
        case .ink:
            inkDrawerCard
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        case .api:
            apiDrawerCard
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        case .activity:
            activityDrawerCard
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    // MARK: - Morphing Glass Capsule / Bar (native Liquid Glass on macOS 26+)

    @ViewBuilder
    private var morphingBar: some View {
        // Staggered cross-fade (Spotlight-style): the outgoing content drops out immediately while
        // the incoming content fades in only after the glass has widened/narrowed, so the two sets
        // of controls never overlap mid-morph.
        let contentTransition: AnyTransition = reduceMotion
            ? .identity
            : .asymmetric(
                insertion: .opacity.animation(.easeOut(duration: 0.12).delay(0.4)),
                removal: .opacity.animation(.easeOut(duration: 0.05))
            )
        let surface = ZStack {
            Capsule().fill(LiquidGlassDesign.glassScrimColor)
            if isExpanded {
                expandedBarControls
                    .frame(width: barWidth, height: FloatingCompanionLayout.expandedBarHeight)
                    .fixedSize(horizontal: true, vertical: true)
                    .transition(contentTransition)
            } else {
                collapsedStatusContent
                    .frame(width: collapsedPanelWidth, height: FloatingCompanionLayout.capsuleHeight)
                    .fixedSize(horizontal: true, vertical: true)
                    .transition(contentTransition)
            }
        }
        .frame(
            width: isExpanded ? barWidth : collapsedPanelWidth,
            height: isExpanded ? FloatingCompanionLayout.expandedBarHeight : FloatingCompanionLayout.capsuleHeight
        )
        // Drag anywhere on the non-interactive glass background to move the panel. Attaching the
        // gesture at the container level keeps buttons, text fields and pickers on top fully
        // interactive (SwiftUI routes their clicks/drags to the control, not to this gesture).
        .contentShape(Capsule())
        .modifier(CompanionWindowDragModifier())

        #if canImport(SwiftUI, _version: 7)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 10) {
                surface
                    .liquidGlassSpecularRim(in: Capsule())
                    .clipShape(Capsule())
                    .glassEffect(
                        LiquidGlassDesign.nativeGlass(
                            style: .regular,
                            tint: LiquidGlassDesign.floatingTintColor,
                            interactive: true
                        ),
                        in: Capsule()
                    )
                    .glassEffectID("companionBar", in: companionNamespace)
                    .glassEffectTransition(.matchedGeometry)
            }
            .animation(reduceMotion ? nil : barMorphAnimation, value: isExpanded)
        } else {
            legacyMorphingBar(surface)
        }
        #else
        legacyMorphingBar(surface)
        #endif
    }

    private func legacyMorphingBar<Surface: View>(_ surface: Surface) -> some View {
        surface
            .clipShape(Capsule())
            .liquidGlassCapsule(
                style: .regular,
                tint: LiquidGlassDesign.floatingTintColor,
                showsHighlight: true,
                shadow: nil
            )
            .animation(reduceMotion ? nil : barMorphAnimation, value: isExpanded)
    }

    // MARK: - Collapsed Status Capsule Content

    private var collapsedStatusContent: some View {
        let status = companionStatus
        let accent = toneColor(status.tone)
        return HStack(spacing: 7) {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.16))
                    .frame(width: 26, height: 26)
                if vm.liveEnabled && vm.isSpeaking {
                    BarWaveform(speaking: true, level: Double(vm.micLevel), color: accent)
                } else {
                    Image(systemName: status.symbolName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(accent)
                        .shadow(color: glassTextShadow, radius: 1.5, y: 0.5)
                        .contentTransition(.opacity)
                }
            }
            Text(status.label)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(accent)
                .shadow(color: glassTextShadow, radius: 1.5, y: 0.5)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentTransition(.opacity)
        }
        .padding(.leading, 6)
        .padding(.trailing, 12)
        .frame(width: collapsedPanelWidth, height: FloatingCompanionLayout.capsuleHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("MiniSkydive, \(status.label)")
        .accessibilityHint("Hover to expand the companion bar")
        .accessibilityAction(named: "Expand") {
            presentation.expandManually()
        }
        .help("MiniSkydive · \(status.label) — hover to expand")
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: status)
    }

    // MARK: - Phase Badge Info

    private var companionStatus: FloatingCompanionStatus {
        FloatingCompanionStatus.resolve(
            connection: vm.connection,
            isSpeaking: vm.isSpeaking,
            liveEnabled: vm.liveEnabled,
            phase: vm.phase,
            phaseLabel: vm.phaseLabel,
            hasActiveTask: vm.activeTask != nil
        )
    }

    private func toneColor(_ tone: FloatingCompanionStatus.Tone) -> Color {
        switch tone {
        case .neutral: return Color.primary.opacity(0.82)
        case .amber: return MSDesign.amber
        case .rose: return MSDesign.rose
        case .sky: return MSDesign.sky
        case .indigo: return MSDesign.indigo
        case .emerald: return MSDesign.emerald
        }
    }

    private var phaseDisplay: (label: String, color: Color, busy: Bool) {
        let status = companionStatus
        return (status.label, toneColor(status.tone), status.busy)
    }

    // MARK: - Expanded Bar Controls

    private var expandedBarControls: some View {
        let info = phaseDisplay
        let hasText = !vm.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return HStack(spacing: 10) {
            FloatingBarDragHandle(onMove: onMove)
                .frame(width: 24, height: 40)

            // Left: Live Voice & Vision toggle pill with animated sine waveform
            Button {
                if vm.liveEnabled {
                    vm.stopCurrentTask()
                    vm.setLive(false)
                } else {
                    vm.setLive(true)
                }
            } label: {
                HStack(spacing: 7) {
                    ZStack {
                        Circle()
                            .fill(vm.liveEnabled ? info.color.opacity(0.18) : Color.primary.opacity(0.08))
                            .frame(width: 30, height: 30)
                        if vm.liveEnabled {
                            BarWaveform(speaking: vm.isSpeaking, level: Double(vm.micLevel), color: info.color)
                        } else {
                            Image(systemName: "mic.slash.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.primary.opacity(0.82))
                                .shadow(color: glassTextShadow, radius: 1.5, y: 0.5)
                        }
                    }
                    Text(info.label)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(vm.liveEnabled ? info.color : Color.primary.opacity(0.86))
                        .shadow(color: glassTextShadow, radius: 1.5, y: 0.5)
                        .lineLimit(1)
                        .frame(maxWidth: 116, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.trailing, 4)
                }
                .padding(.leading, 3)
                .padding(.trailing, 6)
                .frame(height: 36)
                .background(Capsule().fill(vm.liveEnabled ? info.color.opacity(0.15) : Color.primary.opacity(0.08)))
                .overlay(Capsule().strokeBorder(vm.liveEnabled ? info.color.opacity(0.72) : Color.primary.opacity(0.30), lineWidth: 1.2))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("\(vm.liveEnabled ? String(localized: "Pause") : String(localized: "Resume")) \(String(localized: "voice and screen watching")) (\(vm.shortcut(for: .toggleVoice).displayName))")

            // Center: Direct inline prompt input. The placeholder is our own overlay so its
            // color stays identical whether the field is focused or not.
            ZStack(alignment: .leading) {
                if vm.draftText.isEmpty {
                    Text(info.busy ? String(localized: "Ask MiniSkydive…") : String(localized: "Ask MiniSkydive, or just speak…"))
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(Color.primary.opacity(0.92))
                        .shadow(color: glassTextShadow, radius: 1.5, y: 0.5)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }
                TextField("", text: $vm.draftText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(.primary)
                    .shadow(color: glassTextShadow, radius: 1.5, y: 0.5)
                    .focused($focusedField, equals: .prompt)
                    .onSubmit {
                        if hasText { vm.submitDraft() }
                    }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Primary action: Stop (when running) OR Send (when text entered)
            if info.busy && !hasText {
                Button { vm.stopCurrentTask() } label: {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 1.5).fill(.white).frame(width: 7, height: 7)
                        Text("Stop").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(Capsule().fill(MSDesign.rose))
                }
                .buttonStyle(.plain)
                .help("Stop current action (Esc)")
            } else if hasText {
                Button { vm.submitDraft() } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(
                            Circle().fill(
                                LinearGradient(colors: [MSDesign.indigo, MSDesign.sky], startPoint: .topLeading, endPoint: .bottomTrailing)
                            )
                        )
                }
                .buttonStyle(.plain)
            }

            // Subtle divider
            Rectangle()
                .fill(Color.primary.opacity(0.24))
                .frame(width: 0.8, height: 20)

            // Right: Compact drawer toggles
            HStack(spacing: 4) {
                barIconButton(
                    vm.ttsEnabled ? "speaker.wave.2.fill" : "speaker.slash",
                    active: vm.ttsEnabled,
                    help: vm.ttsEnabled
                        ? String(localized: "Voice Output (TTS) ON — click to mute")
                        : String(localized: "Voice Output (TTS) OFF — click to speak replies")
                ) {
                    vm.toggleTTS()
                }
                barIconButton(
                    "paintbrush.pointed",
                    active: drawer == .ink || vm.overlay.model.drawModeActive || vm.overlay.model.hasActiveInk,
                    help: "\(String(localized: "Screen ink and captions")) (\(vm.shortcut(for: .toggleDraw).displayName))"
                ) {
                    drawer = (drawer == .ink) ? .none : .ink
                }
                barIconButton("key.horizontal", active: drawer == .api, help: String(localized: "API URL, Model & Token")) {
                    drawer = (drawer == .api) ? .none : .api
                    if drawer == .api {
                        Task { await vm.syncConfigFromBackend() }
                    }
                }
                barIconButton("list.bullet.rectangle", active: drawer == .activity, help: String(localized: "Active & Recent Runs")) {
                    drawer = (drawer == .activity) ? .none : .activity
                }
                barIconButton("gearshape", active: false, help: String(localized: "Settings (⌘,)"), action: openSettings)
                barIconButton("xmark", active: false, help: String(localized: "Quit MiniSkydive (⌘Q)")) {
                    NSApp.terminate(nil)
                }
            }
        }
        .contextMenu {
            Button("Settings & API… (⌘,)") { openSettings() }
            Button("Task History…") { openHistory() }
            Divider()
            Button("Quit MiniSkydive (⌘Q)") { NSApp.terminate(nil) }
        }
        .padding(.horizontal, 9)
        .frame(width: barWidth, height: FloatingCompanionLayout.expandedBarHeight)
    }

    private func barIconButton(_ icon: String, active: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(active ? MSDesign.indigo : Color.primary.opacity(0.92))
                .shadow(color: glassTextShadow, radius: 1.5, y: 0.5)
                .frame(width: 28, height: 28)
                .background(Circle().fill(active ? MSDesign.indigo.opacity(0.14) : Color.clear))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Connection Alert

    private func connectionStrip(_ note: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.exclamationmark")
                .foregroundStyle(MSDesign.amber)
            Text(note)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
            Button("Reconnect") {
                vm.bootAndConnect()
            }
            .buttonStyle(MSSecondaryButtonStyle())
        }
        .padding(.horizontal, LiquidGlassDesign.Spacing.md)
        .padding(.vertical, LiquidGlassDesign.Spacing.sm)
        .frame(width: barWidth)
        .liquidGlassSurface(cornerRadius: LiquidGlassDesign.Radius.card, shadow: nil)
    }

    private var permissionWarningStrip: some View {
        let micNotDetermined = vm.micCaptureBlocked && vm.micAuthStatus == .notDetermined
        let needScreen = vm.screenCaptureBlocked
        let onlySilent = !needScreen && !vm.micCaptureBlocked && vm.micSilentWarning
        let onlyAccessibility = !needScreen && !vm.micCaptureBlocked && !vm.micSilentWarning && vm.accessibilityBlocked

        let msg: String = {
            if micNotDetermined && !needScreen {
                return String(localized: "Microphone access required for live voice control.")
            } else if needScreen {
                return String(localized: "Screen Recording required — enable MiniSkydive in System Settings (after an update, remove with '-' & re-add), then Relaunch.")
            } else if onlySilent {
                return String(localized: "No audio detected from the active microphone — check Sound Input or click Retry.")
            } else if onlyAccessibility {
                return String(localized: "Accessibility required for desktop control — enable MiniSkydive in System Settings → Accessibility.")
            } else {
                return String(localized: "Microphone access denied — enable MiniSkydive in System Settings → Microphone, then Relaunch.")
            }
        }()

        return HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(MSDesign.amber)
            Text(msg)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if micNotDetermined && !needScreen {
                Button("Allow Mic") {
                    vm.requestMicPermission()
                }
                .buttonStyle(MSPrimaryButtonStyle())
            } else if onlyAccessibility {
                Button("Grant") {
                    vm.requestAccessibilityPermission()
                }
                .buttonStyle(MSPrimaryButtonStyle())
            } else if onlySilent {
                Button("Sound") {
                    vm.openSoundInputSettings()
                }
                .buttonStyle(MSSecondaryButtonStyle())
                Button("Retry") {
                    vm.retryMicCapture()
                }
                .buttonStyle(MSPrimaryButtonStyle())
            } else {
                Button("Settings") {
                    if needScreen {
                        vm.requestScreenPermission()
                    } else {
                        vm.requestMicPermission()
                    }
                }
                .buttonStyle(MSSecondaryButtonStyle())
                Button("Relaunch") {
                    vm.relaunchApp()
                }
                .buttonStyle(MSPrimaryButtonStyle())
            }
            Button {
                vm.dismissPermissionBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.82))
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, LiquidGlassDesign.Spacing.md)
        .padding(.vertical, LiquidGlassDesign.Spacing.sm)
        .frame(width: barWidth)
        .liquidGlassSurface(cornerRadius: LiquidGlassDesign.Radius.card, shadow: nil)
    }

    // MARK: - Live Transcript / Assistant Reply Card

    private func liveResponseCard(_ b: LiveBubble) -> some View {
        let accent = b.isTranscript ? MSDesign.sky : MSDesign.indigo

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(accent).frame(width: 6, height: 6)
                Text(b.isTranscript ? String(localized: "LIVE VOICE") : "MINISKYDIVE")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(accent)
                Spacer()
                Button { vm.dismissBubble() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.82))
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
            }

            let content = Text(b.text)
                .font(.system(size: 13.5, weight: .regular))
                .foregroundStyle(b.isTranscript ? Color.primary.opacity(0.9) : .primary)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            if b.text.count > 260 {
                ScrollView { content }
                    .frame(height: 200)
            } else {
                content
            }
        }
        .padding(.horizontal, LiquidGlassDesign.Spacing.md)
        .padding(.vertical, LiquidGlassDesign.Spacing.md)
        .frame(width: barWidth)
        .fixedSize(horizontal: false, vertical: true)
        .liquidGlassSurface(cornerRadius: LiquidGlassDesign.Radius.card, shadow: nil)
    }

    // MARK: - Screen Ink & Captions Drawer

    private var inkDrawerCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Toggle("Draw on Screen (\(vm.shortcut(for: .toggleDraw).displayName))", isOn: Binding(
                    get: { vm.overlay.model.drawModeActive },
                    set: { vm.overlay.setDrawMode($0) }
                ))
                .frame(width: 184)
                Spacer(minLength: 0)
                Picker("Tool", selection: Binding(
                    get: { vm.overlay.model.inkTool },
                    set: { vm.overlay.setDrawMode(vm.overlay.model.drawModeActive, tool: $0) }
                )) {
                    Text("Pen").tag(InkToolKind.pen)
                    Text("Marker").tag(InkToolKind.marker)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .tint(MSDesign.indigo)
                .frame(width: 118)
                HStack(spacing: 4) {
                    ForEach(InkPalette.names, id: \.self) { name in
                        inkSwatch(name)
                    }
                }
            }
            Divider()
            HStack(spacing: 10) {
                Toggle("Captions for Replies", isOn: $vm.routeRepliesToCaptions)
                    .frame(width: 196)
                Spacer()
                Button { vm.overlay.clearInk() } label: {
                    Label("Clear Ink", systemImage: "eraser")
                }
                .buttonStyle(MSSecondaryButtonStyle())
                .help("Clear screen ink, labels and captions (Esc)")
            }
        }
        .font(.system(size: 12, weight: .medium))
        .toggleStyle(IndigoSwitchStyle())
        .padding(LiquidGlassDesign.Spacing.md)
        .frame(width: barWidth)
        .liquidGlassSurface(cornerRadius: LiquidGlassDesign.Radius.card, shadow: nil)
    }

    private func inkSwatch(_ name: String) -> some View {
        let selected = vm.overlay.model.inkColor == name
        return Button {
            vm.overlay.setDrawMode(vm.overlay.model.drawModeActive, color: name)
        } label: {
            Circle()
                .fill(InkPalette.swiftUIColor(name))
                .overlay(Circle().stroke(.primary.opacity(0.2), lineWidth: 0.8))
                .frame(width: 17, height: 17)
                .frame(width: 24, height: 24)
                .overlay(Circle().stroke(selected ? MSDesign.indigo : .clear, lineWidth: 2))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(name.capitalized)
    }

    // MARK: - API & Model Quick Drawer

    private var apiDrawerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("OPEN API CONFIGURATION")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(MSDesign.indigo)
                Spacer()
                if let banner = vm.configBanner {
                    Text(banner.message)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(banner.succeeded ? MSDesign.emerald : MSDesign.rose)
                }
                Button { drawer = .none } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.82))
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)
            }

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    Text("LLM URL").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.primary.opacity(0.82))
                    TextField("https://api.example.com/v1", text: $vm.llmBaseURL)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                        .focused($focusedField, equals: .llmURL)
                }
                GridRow {
                    Text("Model").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.primary.opacity(0.82))
                    TextField("your-vision-model", text: $vm.llmModel)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                        .focused($focusedField, equals: .llmModel)
                }
                GridRow {
                    Text("LLM Key").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.primary.opacity(0.82))
                    HStack(spacing: 6) {
                        SecureField(vm.hasSavedLLMToken ? String(localized: "Saved (enter to replace)") : "sk-...", text: $vm.llmTokenInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                            .focused($focusedField, equals: .llmKey)
                        if vm.hasSavedLLMToken {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(MSDesign.emerald)
                            Button("Clear") { vm.applyConfig(clearLLMToken: true) }
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color.primary.opacity(0.82))
                                .buttonStyle(.plain)
                        }
                    }
                }
            }

            Divider().opacity(0.35)

            HStack {
                Text("SPEECH / ASR")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.82))
                Spacer()
                Picker("", selection: $vm.asrMode) {
                    Text("Built-in Local").tag("local")
                    Text("Remote API").tag("http")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 196)
            }

            if vm.asrMode == "local" {
                HStack(spacing: 8) {
                    Text("Model").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.primary.opacity(0.82))
                    Picker("", selection: Binding(
                        get: { vm.asrLocalProfile },
                        set: { vm.selectLocalASRProfile($0) }
                    )) {
                        Text("SenseVoice-Small (Default)").tag("sensevoice-small")
                        Text("Paraformer-zh-en (High-Acc)").tag("paraformer-zh")
                        Text("Whisper-Small (Multilingual)").tag("whisper-small")
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    GridRow {
                        Text("ASR URL").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.primary.opacity(0.82))
                        TextField("https://api.example.com/v1/audio/transcriptions", text: $vm.asrEndpoint)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                            .focused($focusedField, equals: .asrURL)
                    }
                    GridRow {
                        Text("ASR Model").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.primary.opacity(0.82))
                        TextField("Model ID", text: $vm.asrModel)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                            .focused($focusedField, equals: .asrModel)
                    }
                    GridRow {
                        Text("ASR Key").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.primary.opacity(0.82))
                        HStack(spacing: 6) {
                            SecureField(vm.hasSavedASRToken ? String(localized: "Saved (enter to replace)") : "sk-...", text: $vm.asrTokenInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))
                                .focused($focusedField, equals: .asrKey)
                            if vm.hasSavedASRToken {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(MSDesign.emerald)
                                Button("Clear") { vm.applyConfig(clearASRToken: true) }
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Color.primary.opacity(0.82))
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            HStack {
                Button("All Settings...") { drawer = .none; openSettings() }
                    .font(.system(size: 11.5)).foregroundStyle(Color.primary.opacity(0.82)).buttonStyle(.plain)
                Text("·").foregroundStyle(.tertiary)
                Button("Quit (⌘Q)") { NSApp.terminate(nil) }
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(MSDesign.rose).buttonStyle(.plain)
                Spacer()
                Button(vm.isSavingConfig ? String(localized: "Applying…") : String(localized: "Save & Apply")) {
                    vm.applyConfig()
                }
                .buttonStyle(MSPrimaryButtonStyle())
                .disabled(vm.isSavingConfig)
            }
        }
        .padding(LiquidGlassDesign.Spacing.md)
        .frame(width: barWidth)
        .liquidGlassSurface(cornerRadius: LiquidGlassDesign.Radius.card, shadow: nil)
    }

    // MARK: - Activity & Recent Runs Drawer

    private var activityDrawerCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(vm.activeTask != nil ? String(localized: "ACTIVE TASK") : String(localized: "RECENT RUNS"))
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(MSDesign.indigo)
                Spacer()
                Button("Full History") { drawer = .none; openHistory() }
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(MSDesign.indigo).buttonStyle(.plain)
                Button { NSApp.terminate(nil) } label: {
                    Text("Quit").font(.system(size: 11, weight: .medium)).foregroundStyle(MSDesign.rose)
                }
                .buttonStyle(.plain)
                .padding(.leading, 8)
                Button { drawer = .none } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.82))
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)
            }

            if let active = vm.activeTask {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.mini)
                        Text(active.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        Spacer()
                        Button("Stop") { vm.stopCurrentTask() }
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(MSDesign.rose)
                            .buttonStyle(.plain)
                    }
                    ForEach(Array(active.notes.suffix(4).enumerated()), id: \.offset) { _, note in
                        HStack(spacing: 6) {
                            Circle().fill(MSDesign.sky).frame(width: 5, height: 5)
                            Text(note)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.primary.opacity(0.82))
                                .lineLimit(1)
                        }
                    }
                }
            } else if vm.tasks.isEmpty {
                Text("No runs yet — speak or type below to get started.")
                    .font(.system(size: 12)).foregroundStyle(Color.primary.opacity(0.82))
            } else {
                ForEach(vm.tasks.prefix(4)) { t in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(t.isActive ? MSDesign.sky : (t.state == "done" ? MSDesign.emerald : MSDesign.rose))
                            .frame(width: 6, height: 6)
                        Text(t.title).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button {
                            vm.rerunTask(t)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10))
                                .foregroundStyle(Color.primary.opacity(0.82))
                        }
                        .buttonStyle(.plain)
                        .help("Run again")
                        Text(relativeAge(t.updatedAt))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Color.primary.opacity(0.82))
                    }
                }
            }

            HStack(spacing: 12) {
                Text("\(vm.shortcut(for: .toggleVoice).displayName) Voice · \(vm.shortcut(for: .toggleBar).displayName) Show/Hide Bar · Esc×2 Pause")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.82))
                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(LiquidGlassDesign.Spacing.md)
        .frame(width: barWidth)
        .liquidGlassSurface(cornerRadius: LiquidGlassDesign.Radius.card, shadow: nil)
    }

    private func relativeAge(_ date: Date) -> String {
        let s = Date().timeIntervalSince(date)
        if s < 60 { return "now" }
        if s < 3600 { return "\(max(1, Int(s / 60)))m" }
        if s < 86400 { return "\(Int(s / 3600))h" }
        let f = DateFormatter()
        f.dateFormat = "EEE"
        return f.string(from: date)
    }
}

/// Lets the user drag the floating capsule/bar background to move its panel window.
/// macOS 15+ uses the system `WindowDragGesture`; on macOS 13–14 the window origin is moved
/// from a global drag gesture because `WindowDragGesture` is unavailable there.
private struct CompanionWindowDragModifier: ViewModifier {
    @State private var dragStartOrigin: CGPoint?

    @ViewBuilder
    func body(content: Content) -> some View {
        // `WindowDragGesture` ships with the macOS 15 SDK (SwiftUI module version 6+); guard it
        // at compile time too so older SDKs still build the manual fallback.
        #if canImport(SwiftUI, _version: 6)
        if #available(macOS 15.0, *) {
            content.gesture(WindowDragGesture())
        } else {
            manualDrag(content)
        }
        #else
        manualDrag(content)
        #endif
    }

    private func manualDrag(_ content: Content) -> some View {
        content.gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    guard let panel = FloatingBarPanel.current else { return }
                    if dragStartOrigin == nil {
                        dragStartOrigin = CGPoint(
                            x: panel.frame.minX - value.translation.width,
                            y: panel.frame.minY + value.translation.height
                        )
                    }
                    guard let origin = dragStartOrigin else { return }
                    panel.setFrameOrigin(CGPoint(
                        x: origin.x + value.translation.width,
                        y: origin.y - value.translation.height
                    ))
                }
                .onEnded { _ in dragStartOrigin = nil }
        )
    }
}

/// Compact 4-bar animated sine-wave + mic-boosted waveform inside the MiniSkydive Floating Bar.
private struct BarWaveform: View {
    let speaking: Bool
    let level: Double
    let color: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.08)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.2) {
                ForEach(0..<4, id: \.self) { i in
                    let w: [Double] = [0.55, 1.0, 0.82, 0.50]
                    let wave = 0.28 + 0.24 * abs(sin(t * (speaking ? 10.0 : 3.2) + Double(i) * 1.1))
                    let boost = min(1.0, level * 1.7 + (speaking ? 0.42 : 0.0))
                    let h = max(4, min(16, (wave + boost * 0.72) * w[i] * 16))
                    Capsule().fill(color).frame(width: 2.4, height: h)
                }
            }
        }
    }
}
