import AppKit
import Combine
import MiniSkydiveKit
import SwiftUI

/// Borderless, draggable, non-activating floating NSPanel hosting the MiniSkydive Companion Bar.
final class FloatingBarPanel: NSPanel {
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
    }
}

@MainActor
final class MiniSkydiveAppDelegate: NSObject, NSApplicationDelegate {
    private let vm = MiniSkydiveViewModel()
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var floatingPanel: FloatingBarPanel?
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

        vm.overlay.floatingBarWindow = floatingPanel
        vm.onToggleBarRequested = { [weak self] in
            self?.toggleFloatingPanel(focus: true)
        }

        // Keep the Floating Bar clickable above the full-screen Metal ink canvas during Draw mode (⌥D)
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
        vm.shutdown()
    }

    /// Standard application & Edit menu so Cmd+C / Cmd+V / Cmd+X / Cmd+A / Cmd+Z work in all windows.
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit MiniSkydive", action: #selector(menuQuit), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    /// Route Cmd+V/C/X/A/Z directly to the focused text field even inside a `.nonactivatingPanel`
    /// (where `NSApp.isActive` is false and menu-bar key equivalents would otherwise be ignored).
    private func installEditShortcutMonitor() {
        editKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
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
        let toggleBar = NSMenuItem(title: "Show / Hide Floating Bar (⌥Space)", action: #selector(menuToggleBar), keyEquivalent: "")
        toggleBar.target = self
        menu.addItem(toggleBar)

        let toggleLive = NSMenuItem(title: "Toggle Live Voice (⌃Space)", action: #selector(menuToggleLive), keyEquivalent: "")
        toggleLive.target = self
        menu.addItem(toggleLive)

        let toggleDraw = NSMenuItem(title: "Draw on Screen (⌥D)", action: #selector(menuToggleDraw), keyEquivalent: "")
        toggleDraw.target = self
        menu.addItem(toggleDraw)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings & API…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let historyItem = NSMenuItem(title: "Task History…", action: #selector(menuOpenHistory), keyEquivalent: "")
        historyItem.target = self
        menu.addItem(historyItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit MiniSkydive", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        self.statusMenu = menu
        self.statusItem = item
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = (event?.type == .rightMouseUp) || (event?.modifierFlags.contains(.control) == true)
        if isRightClick, let menu = statusMenu, let item = statusItem {
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
        } else {
            toggleFloatingPanel(focus: true)
        }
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
        let width: CGFloat = 596
        let height: CGFloat = 86
        let origin = NSPoint(
            x: visible.midX - width / 2,
            y: visible.minY + 18
        )
        let rect = NSRect(origin: origin, size: NSSize(width: width, height: height))
        let panel = FloatingBarPanel(contentRect: rect)

        let contentView = FloatingCompanionView(
            vm: vm,
            openSettings: { [weak self] in self?.openSettingsWindow() },
            openHistory: { [weak self] in self?.openHistoryWindow() },
            onHeightChange: { [weak self] newHeight in
                self?.resizeFloatingPanel(toHeight: newHeight)
            }
        )
        let hostView = NSHostingView(rootView: contentView)
        hostView.frame = NSRect(origin: .zero, size: rect.size)
        hostView.autoresizingMask = [.width, .height]
        hostView.wantsLayer = true
        hostView.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hostView
        panel.setFrame(rect, display: true)
        panel.orderFrontRegardless()
        self.floatingPanel = panel
    }

    private func resizeFloatingPanel(toHeight targetHeight: CGFloat) {
        guard let panel = floatingPanel else { return }
        let clamped = max(82, min(680, ceil(targetHeight)))
        var frame = panel.frame
        let widthChanged = abs(frame.size.width - 596) > 1
        guard widthChanged || abs(frame.size.height - clamped) > 1 else { return }
        // Keep bottom edge anchored so drawers & reply cards grow upward
        frame.size.width = 596
        frame.size.height = clamped
        panel.setFrame(frame, display: true, animate: false)
    }

    func showFloatingPanel(focus: Bool = false) {
        guard let panel = floatingPanel else { return }
        panel.orderFrontRegardless()
        if focus {
            panel.makeKey()
        }
    }

    func toggleFloatingPanel(focus: Bool = false) {
        guard let panel = floatingPanel else { return }
        if panel.isVisible {
            panel.orderOut(nil)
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
        win.title = "MiniSkydive Settings"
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
        win.title = "MiniSkydive Task History"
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
