import AppKit
import Combine
import MiniSkydiveKit
import SwiftUI

/// Borderless, draggable, non-activating floating NSPanel hosting the MiniSkydive Companion Bar.
final class FloatingBarPanel: NSPanel {
    /// The single floating companion panel; lets SwiftUI drag gestures move the window on
    /// macOS 13–14 where `WindowDragGesture` is unavailable.
    static private(set) weak var current: FloatingBarPanel?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        sharingType = .readOnly
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        FloatingBarPanel.current = self
    }
}

/// Hosting view with an `.activeAlways` tracking area so the non-activating panel can react to
/// pointer hover even while another application is active.
final class HoverTrackingHostingView<Content: View>: NSHostingView<Content> {
    var onHoverChange: ((Bool) -> Void)?
    /// Optional hit test in view coordinates; defaults to the full view bounds.
    var hoverHitTest: ((CGPoint, CGRect) -> Bool)?
    private var hoverTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
        syncHoverState()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        // Window frame animations can emit transient enter/exit pairs; always verify the real pointer.
        syncHoverState()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        syncHoverState()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncHoverState()
    }

    /// Re-checks the pointer location against the current panel bounds (used after show/resize).
    func syncHoverState() {
        guard let window, window.isVisible else {
            onHoverChange?(false)
            return
        }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let inside = hoverHitTest?(point, bounds) ?? bounds.contains(point)
        onHoverChange?(inside)
    }
}

@MainActor
final class MiniSkydiveAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private static let floatingBarOffsetKey = "ms.floatingBarOffset"
    private let vm = MiniSkydiveViewModel()
    private let barPresentation = FloatingBarPresentation()
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var floatingPanel: FloatingBarPanel?
    private weak var hoverHost: HoverTrackingHostingView<FloatingCompanionView>?
    private var lastExpandedPanelSize: CGSize?
    private var lastMeasuredContentSize: CGSize?
    private var collapseShrinkWork: DispatchWorkItem?
    /// User drag offset of the panel from the main screen's bottom-center anchor.
    private var panelUserOffset: CGPoint = .zero
    /// Guards programmatic frame updates from being mistaken for user drags.
    private var isApplyingPanelFrame = false
    private var settingsWindow: NSWindow?
    private var historyWindow: NSWindow?
    private var editKeyMonitor: Any?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()
        installEditShortcutMonitor()
        setupMenuBar()
        setupFloatingPanel()
        observeDisplayChanges()
        barPresentation.onWillExpand = { [weak self] in
            self?.prepareFloatingPanelForExpansion()
        }
        barPresentation.onExpandedChange = { [weak self] expanded in
            self?.barPresentationDidChange(expanded: expanded)
        }

        vm.overlay.floatingBarWindow = floatingPanel
        vm.onToggleBarRequested = { [weak self] in
            self?.toggleFloatingPanel(focus: true)
        }

        // Keep the floating bar clickable above the full-screen Metal ink canvas during drawing.
        vm.overlay.model.$drawModeActive
            .receive(on: DispatchQueue.main)
            .sink { [weak self] drawing in
                self?.floatingPanel?.level = drawing
                    ? NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
                    : .floating
            }
            .store(in: &cancellables)

        // Reflect active/idle state on menu bar accessibility label
        vm.$phase
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase in
                self?.statusItem?.button?.setAccessibilityLabel(
                    phase == .idle ? "MiniSkydive" : "MiniSkydive, \(phase.displayTitle)"
                )
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reanchorFloatingPanelAfterDisplayChange() }
            .store(in: &cancellables)

        vm.startApp()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showFloatingPanel(focus: true)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let monitor = editKeyMonitor {
            NSEvent.removeMonitor(monitor)
            editKeyMonitor = nil
        }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        vm.shutdown()
    }

    /// Standard application & Edit menu so Cmd+C / Cmd+V / Cmd+X / Cmd+A / Cmd+Z work in all windows.
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: String(localized: "Settings…"), action: #selector(menuOpenSettings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "Quit MiniSkydive"), action: #selector(menuQuit), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: String(localized: "Edit"))
        editMenu.addItem(withTitle: String(localized: "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: String(localized: "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    /// Route Cmd+V/C/X/A/Z/Q/, directly inside `.nonactivatingPanel`
    /// (where `NSApp.isActive` is false and menu-bar key equivalents would otherwise be ignored).
    private func installEditShortcutMonitor() {
        editKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags.contains(.command), !flags.contains(.control), !flags.contains(.option) else {
                return event
            }
            guard let key = event.charactersIgnoringModifiers?.lowercased() else {
                return event
            }
            if flags == [.command, .shift], key == "z" {
                if NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) { return nil }
                return event
            }
            guard flags == [.command] else { return event }
            if key == "q" {
                NSApp.terminate(nil)
                return nil
            }
            if key == "," {
                self?.openSettingsWindow()
                return nil
            }
            let action: Selector?
            switch key {
            case "v": action = #selector(NSText.paste(_:))
            case "c": action = #selector(NSText.copy(_:))
            case "x": action = #selector(NSText.cut(_:))
            case "a": action = #selector(NSText.selectAll(_:))
            case "z": action = Selector(("undo:"))
            default: action = nil
            }
            if let action, NSApp.sendAction(action, to: nil, from: nil) {
                return nil
            }
            return event
        }
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = item.button {
            if let img = loadBrandMenuIcon() {
                btn.image = img
            } else {
                btn.image = NSImage(systemSymbolName: "waveform.circle.fill", accessibilityDescription: "MiniSkydive")
            }
            btn.target = self
            btn.action = #selector(statusItemClicked(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
            btn.setAccessibilityLabel("MiniSkydive")
        }

        let menu = NSMenu()
        menu.delegate = self
        let toggleBar = NSMenuItem(title: String(localized: "Show / Hide Floating Bar"), action: #selector(menuToggleBar), keyEquivalent: "")
        toggleBar.target = self
        menu.addItem(toggleBar)

        let toggleLive = NSMenuItem(title: String(localized: "Toggle Live Voice"), action: #selector(menuToggleLive), keyEquivalent: "")
        toggleLive.target = self
        menu.addItem(toggleLive)

        let toggleDraw = NSMenuItem(title: String(localized: "Draw on Screen"), action: #selector(menuToggleDraw), keyEquivalent: "")
        toggleDraw.target = self
        menu.addItem(toggleDraw)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: String(localized: "Settings & API…"), action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let historyItem = NSMenuItem(title: String(localized: "Task History…"), action: #selector(menuOpenHistory), keyEquivalent: "")
        historyItem.target = self
        menu.addItem(historyItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: String(localized: "Quit MiniSkydive"), action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        self.statusMenu = menu
        item.menu = menu
        self.statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let shortcuts: [(Selector, String, GlobalHotkeyAction)] = [
            (#selector(menuToggleBar), String(localized: "Show / Hide Floating Bar"), .toggleBar),
            (#selector(menuToggleLive), String(localized: "Toggle Live Voice"), .toggleVoice),
            (#selector(menuToggleDraw), String(localized: "Draw on Screen"), .toggleDraw),
        ]
        for (selector, title, action) in shortcuts {
            menu.items.first { $0.action == selector }?.title = "\(title) (\(vm.shortcut(for: action).displayName))"
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        toggleFloatingPanel(focus: true)
    }

    private func loadBrandMenuIcon() -> NSImage? {
        if let url = Bundle.main.url(forResource: "BrandMark", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            img.size = NSSize(width: 18, height: 18)
            return img
        }
        return nil
    }

    private func setupFloatingPanel() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        panelUserOffset = loadFloatingPanelOffset()
        let contentSize = CGSize(width: FloatingCompanionLayout.collapsedWidth, height: FloatingCompanionLayout.collapsedHeight)
        let rect = FloatingCompanionLayout.anchoredPanelFrame(
            visibleFrame: visible,
            contentSize: contentSize,
            offset: panelUserOffset
        )
        let panel = FloatingBarPanel(contentRect: rect)
        panel.delegate = self

        let contentView = FloatingCompanionView(
            vm: vm,
            presentation: barPresentation,
            openSettings: { [weak self] in self?.openSettingsWindow() },
            openHistory: { [weak self] in self?.openHistoryWindow() },
            onSizeChange: { [weak self] size in
                self?.resizeFloatingPanel(toContentSize: size)
            },
            onMove: { [weak self] origin in
                self?.floatingBarDragEnded(at: origin)
            }
        )
        let hostView = HoverTrackingHostingView(rootView: contentView)
        // The SwiftUI root is laid out in a fixed expanded-width box that overflows the compact
        // window; keep NSHostingView from resizing the panel window to its ideal size.
        hostView.sizingOptions = []
        hostView.onHoverChange = { [weak self] hovering in
            self?.barPresentation.setHovering(hovering)
        }
        hostView.hoverHitTest = { [weak self] point, bounds in
            guard let self else { return bounds.contains(point) }
            if self.barPresentation.isExpanded {
                return bounds.contains(point)
            }
            // Collapsed: only the capsule itself expands the bar, even when a reply card makes
            // the transparent window wider/taller above it.
            let capsuleRect = CGRect(
                x: (bounds.width - FloatingCompanionLayout.collapsedWidth) / 2,
                y: bounds.height - FloatingCompanionLayout.collapsedHeight,
                width: FloatingCompanionLayout.collapsedWidth,
                height: FloatingCompanionLayout.capsuleHeight
            )
            return capsuleRect.contains(point)
        }
        hostView.frame = NSRect(origin: .zero, size: rect.size)
        hostView.autoresizingMask = [.width, .height]
        hostView.wantsLayer = true
        hostView.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hostView
        panel.setFrame(rect, display: true)
        self.floatingPanel = panel
        self.hoverHost = hostView
        panel.orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in
            self?.hoverHost?.syncHoverState()
        }
    }

    private func loadFloatingPanelOffset() -> CGPoint {
        guard let stored = UserDefaults.standard.string(forKey: Self.floatingBarOffsetKey) else { return .zero }
        let point = NSPointFromString(stored)
        guard point.x.isFinite, point.y.isFinite else { return .zero }
        return CGPoint(x: point.x, y: point.y)
    }

    private func persistFloatingPanelOffset() {
        UserDefaults.standard.set(
            NSStringFromPoint(NSPoint(x: panelUserOffset.x, y: panelUserOffset.y)),
            forKey: Self.floatingBarOffsetKey
        )
    }

    /// Called when a drag-handle drag ends: record the final offset, persist it, and keep the
    /// panel fully inside the visible screen area.
    private func floatingBarDragEnded(at origin: CGPoint) {
        guard let panel = floatingPanel,
              let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        panelUserOffset = CGPoint(
            x: origin.x + panel.frame.width / 2 - visible.midX,
            y: origin.y - (visible.minY + FloatingCompanionLayout.defaultBottomMargin)
        )
        persistFloatingPanelOffset()
        let target = FloatingCompanionLayout.anchoredPanelFrame(
            visibleFrame: visible,
            contentSize: currentPanelContentSize,
            offset: panelUserOffset
        )
        if !framesApproximatelyEqual(panel.frame, target) {
            applyFloatingPanelFrame(target)
        }
        hoverHost?.syncHoverState()
    }

    private var collapsedContentSize: CGSize {
        CGSize(width: FloatingCompanionLayout.collapsedWidth, height: FloatingCompanionLayout.collapsedHeight)
    }

    private func framesApproximatelyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.size.width - b.size.width) < 0.5
            && abs(a.size.height - b.size.height) < 0.5
            && abs(a.origin.x - b.origin.x) < 0.5
            && abs(a.origin.y - b.origin.y) < 0.5
    }

    /// Applies a frame to the floating panel while marking it as programmatic so the window
    /// delegate does not record it as a user drag offset.
    private func applyFloatingPanelFrame(_ frame: CGRect) {
        guard let panel = floatingPanel else { return }
        isApplyingPanelFrame = true
        panel.setFrame(frame, display: true)
        isApplyingPanelFrame = false
    }

    private func observeDisplayChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(displayConfigurationChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceCenter.addObserver(
            self,
            selector: #selector(displayConfigurationChanged),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        workspaceCenter.addObserver(
            self,
            selector: #selector(displayConfigurationChanged),
            name: NSWorkspace.screensDidWakeNotification,
            object: nil
        )
    }

    @objc private func displayConfigurationChanged() {
        // Let AppKit finish migrating windows and settling screen frames before re-anchoring.
        DispatchQueue.main.async { [weak self] in
            self?.reanchorFloatingPanelAfterDisplayChange()
        }
    }

    /// Size the panel should occupy in its current collapsed/expanded state from the last
    /// SwiftUI measurement, used when re-anchoring after a display configuration change.
    private var currentPanelContentSize: CGSize {
        if barPresentation.isExpanded {
            return lastExpandedPanelSize
                ?? lastMeasuredContentSize
                ?? CGSize(width: FloatingCompanionLayout.expandedWidth, height: 82)
        }
        return lastMeasuredContentSize ?? collapsedContentSize
    }

    /// Re-anchors the panel to the main screen near the bottom center (preserving the user's drag
    /// offset). Closing and reopening the lid can make AppKit move or resize the panel while the
    /// displays reconfigure; without this, subsequent center-anchored resizes keep the wrong
    /// center and the capsule stays shifted to one side.
    private func reanchorFloatingPanelAfterDisplayChange() {
        guard let panel = floatingPanel,
              let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let target = FloatingCompanionLayout.anchoredPanelFrame(
            visibleFrame: screen.visibleFrame,
            contentSize: currentPanelContentSize,
            offset: panelUserOffset
        )
        if !framesApproximatelyEqual(panel.frame, target) {
            applyFloatingPanelFrame(target)
        }
        hoverHost?.syncHoverState()
    }

    /// Records the user's drag offset whenever the panel is moved by dragging (mouse held);
    /// system display-reconfiguration moves and programmatic resizes are ignored.
    func windowDidMove(_ notification: Notification) {
        guard let panel = floatingPanel,
              let moved = notification.object as? NSWindow, moved === panel,
              !isApplyingPanelFrame else { return }
        guard NSEvent.pressedMouseButtons != 0 else { return }
        guard let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        panelUserOffset = CGPoint(
            x: panel.frame.midX - visible.midX,
            y: panel.frame.minY - (visible.minY + FloatingCompanionLayout.defaultBottomMargin)
        )
        persistFloatingPanelOffset()
    }

    /// The window bounds follow the SwiftUI glass morph. On expand the transparent window grows
    /// immediately so the native morph is never clipped; on collapse it stays large until the
    /// native SwiftUI animation settles, then shrinks around the capsule (same center/bottom,
    /// so the shrink itself is invisible).
    /// Grows the transparent panel around the capsule before SwiftUI flips to the expanded
    /// layout, so the first expanded frame already has the capsule centered in the wider window.
    private func prepareFloatingPanelForExpansion() {
        guard let panel = floatingPanel else { return }
        collapseShrinkWork?.cancel()
        collapseShrinkWork = nil
        let size = lastExpandedPanelSize
            ?? CGSize(width: FloatingCompanionLayout.expandedWidth, height: 82)
        let targetFrame = FloatingCompanionLayout.panelFrame(current: panel.frame, contentSize: size)
        if !framesApproximatelyEqual(panel.frame, targetFrame) {
            applyFloatingPanelFrame(targetFrame)
        }
    }

    private func barPresentationDidChange(expanded: Bool) {
        guard let panel = floatingPanel else { return }
        if expanded {
            prepareFloatingPanelForExpansion()
        } else {
            collapseShrinkWork?.cancel()
            collapseShrinkWork = nil
            lastMeasuredContentSize = nil
            guard panel.isVisible else { return }
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                shrinkFloatingPanelToCollapsed()
                return
            }
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.barPresentation.isExpanded else { return }
                self.collapseShrinkWork = nil
                self.shrinkFloatingPanelToCollapsed()
            }
            collapseShrinkWork = work
            DispatchQueue.main.asyncAfter(
                deadline: .now() + FloatingCompanionLayout.collapseWindowShrinkDelay,
                execute: work
            )
        }
    }

    private func shrinkFloatingPanelToCollapsed() {
        guard let panel = floatingPanel, !barPresentation.isExpanded else { return }
        let size = lastMeasuredContentSize ?? collapsedContentSize
        let targetFrame = FloatingCompanionLayout.panelFrame(current: panel.frame, contentSize: size)
        if !framesApproximatelyEqual(panel.frame, targetFrame) {
            applyFloatingPanelFrame(targetFrame)
        }
    }

    /// Keeps the transparent panel window sized around the measured SwiftUI content, anchored
    /// at the bottom edge and horizontal center. The capsule <-> bar morph animation itself is
    /// handled natively by SwiftUI Liquid Glass (`GlassEffectContainer` + `glassEffect`).
    private func resizeFloatingPanel(toContentSize contentSize: CGSize) {
        let width = contentSize.width
        let isKnownWidth = abs(width - FloatingCompanionLayout.collapsedWidth) < 1
            || abs(width - FloatingCompanionLayout.expandedWidth) < 1
        guard isKnownWidth else { return }
        lastMeasuredContentSize = contentSize
        guard let panel = floatingPanel, panel.isVisible else { return }

        if barPresentation.isExpanded {
            lastExpandedPanelSize = contentSize
            let targetFrame = FloatingCompanionLayout.panelFrame(current: panel.frame, contentSize: contentSize)
            if !framesApproximatelyEqual(panel.frame, targetFrame) {
                applyFloatingPanelFrame(targetFrame)
            }
        } else if collapseShrinkWork == nil || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let targetFrame = FloatingCompanionLayout.panelFrame(current: panel.frame, contentSize: contentSize)
            if !framesApproximatelyEqual(panel.frame, targetFrame) {
                applyFloatingPanelFrame(targetFrame)
            }
        }
    }

    func showFloatingPanel(focus: Bool = false) {
        guard let panel = floatingPanel else { return }
        if !panel.isVisible {
            // Re-showing starts collapsed; hover (or focusing the input) expands it again.
            barPresentation.resetForHidden()
            let size = lastMeasuredContentSize ?? collapsedContentSize
            let targetFrame = FloatingCompanionLayout.panelFrame(current: panel.frame, contentSize: size)
            if !framesApproximatelyEqual(panel.frame, targetFrame) {
                applyFloatingPanelFrame(targetFrame)
            }
        }
        panel.orderFrontRegardless()
        if focus {
            panel.makeKey()
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let size = self.lastMeasuredContentSize {
                self.resizeFloatingPanel(toContentSize: size)
            }
            self.hoverHost?.syncHoverState()
        }
    }

    func toggleFloatingPanel(focus: Bool = false) {
        guard let panel = floatingPanel else { return }
        if panel.isVisible {
            collapseShrinkWork?.cancel()
            collapseShrinkWork = nil
            panel.orderOut(nil)
            barPresentation.resetForHidden()
            lastMeasuredContentSize = collapsedContentSize
            let collapsedFrame = FloatingCompanionLayout.panelFrame(current: panel.frame, contentSize: collapsedContentSize)
            if !framesApproximatelyEqual(panel.frame, collapsedFrame) {
                applyFloatingPanelFrame(collapsedFrame)
            }
        } else {
            showFloatingPanel(focus: focus)
        }
    }

    /// Hosts a SwiftUI root view over the unified Liquid Glass window backdrop
    /// (`NSGlassEffectView` on macOS 26+, `NSVisualEffectView` fallback) so the Settings and
    /// History windows match the floating bar's glass language. The backdrop inherits the
    /// system light/dark appearance, so title bar, form controls and text stay adaptive.
    private func makeGlassWindowContent<Content: View>(_ rootView: Content) -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        container.wantsLayer = true
        let backdrop = LiquidGlassDesign.makeBackdrop(
            frame: container.bounds,
            cornerRadius: 0,
            style: .regular,
            stroke: nil,
            showsHighlight: false,
            shadow: nil
        )
        backdrop.autoresizingMask = [.width, .height]
        container.addSubview(backdrop)
        let hostView = NSHostingView(rootView: rootView)
        hostView.frame = container.bounds
        hostView.autoresizingMask = [.width, .height]
        hostView.wantsLayer = true
        hostView.layer?.backgroundColor = NSColor.clear.cgColor
        container.addSubview(hostView)
        return container
    }

    private func applyGlassWindowChrome(_ win: NSWindow) {
        win.isOpaque = false
        win.backgroundColor = .clear
    }

    func openSettingsWindow() {
        if let win = settingsWindow {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 500),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = String(localized: "MiniSkydive Settings")
        win.isReleasedWhenClosed = false
        applyGlassWindowChrome(win)
        win.center()
        win.contentView = makeGlassWindowContent(SettingsWindowView(vm: vm))
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.settingsWindow = win
    }

    func openHistoryWindow() {
        if let win = historyWindow {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 480),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = String(localized: "MiniSkydive Task History")
        win.isReleasedWhenClosed = false
        applyGlassWindowChrome(win)
        win.center()
        win.contentView = makeGlassWindowContent(HistoryWindowView(vm: vm))
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.historyWindow = win
    }

    @objc private func menuToggleBar() { toggleFloatingPanel(focus: true) }
    @objc private func menuToggleLive() { vm.toggleLive() }
    @objc private func menuToggleDraw() { vm.overlay.toggleDrawMode() }
    @objc private func menuOpenSettings() { openSettingsWindow() }
    @objc private func menuOpenHistory() { openHistoryWindow() }
    @objc private func menuQuit() { NSApp.terminate(nil) }
}

@main
struct MiniSkydiveEntrypoint {
    static func main() {
        let app = NSApplication.shared
        let delegate = MiniSkydiveAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
