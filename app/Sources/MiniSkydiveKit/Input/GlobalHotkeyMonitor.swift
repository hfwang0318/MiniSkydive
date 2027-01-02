import AppKit
import Carbon.HIToolbox
import Foundation

/// Global Carbon shortcuts and physical Esc / double-Esc safety controls.
public final class GlobalHotkeyMonitor {
    public var onToggleVoiceMute: (() -> Void)?
    public var onToggleFloatingBar: (() -> Void)?
    public var onToggleDrawMode: (() -> Void)?
    public var onEscapePressed: ((Bool) -> Void)? // isDoubleEscape

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var keyMonitors: [Any] = []
    private var lastEscapeTime: TimeInterval = 0
    private var shortcuts: [GlobalHotkeyAction: GlobalShortcut] = [:]
    private var isRecording = false

    private static let signature: OSType = 0x4D53_4B59 // 'MSKY'

    public init() {}

    deinit {
        stop()
    }

    public func start(shortcuts: [GlobalHotkeyAction: GlobalShortcut] = [:]) {
        stop()
        self.shortcuts = shortcuts
        installCarbonHandler()
        if eventHandlerRef != nil { _ = registerShortcuts(shortcuts) }
        installEscapeMonitors()
    }

    public func stop() {
        unregisterShortcuts()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
        for mon in keyMonitors {
            NSEvent.removeMonitor(mon)
        }
        keyMonitors.removeAll()
        isRecording = false
        lastEscapeTime = 0
    }

    public func beginRecording() {
        isRecording = true
        unregisterShortcuts()
    }

    /// Rebind immediately. Restore the previous bindings if a changed shortcut is unavailable.
    public func applyShortcuts(_ updated: [GlobalHotkeyAction: GlobalShortcut]) -> Bool {
        isRecording = false
        guard eventHandlerRef != nil else { return false }
        unregisterShortcuts()
        let failed = registerShortcuts(updated)
        let changed = failed.contains { action in
            let old = shortcuts[action] ?? action.defaultShortcut
            let new = updated[action] ?? action.defaultShortcut
            return !old.matches(new)
        }
        if changed {
            unregisterShortcuts()
            _ = registerShortcuts(shortcuts)
            return false
        }
        shortcuts = updated
        return true
    }

    private func unregisterShortcuts() {
        for ref in hotKeyRefs { UnregisterEventHotKey(ref) }
        hotKeyRefs.removeAll()
    }

    private func installCarbonHandler() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData, let event else { return noErr }
                let monitor = Unmanaged<GlobalHotkeyMonitor>.fromOpaque(userData).takeUnretainedValue()
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr, hotKeyID.signature == GlobalHotkeyMonitor.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                DispatchQueue.main.async {
                    guard !monitor.isRecording else { return }
                    switch GlobalHotkeyAction(rawValue: hotKeyID.id) {
                    case .toggleVoice: monitor.onToggleVoiceMute?()
                    case .toggleBar: monitor.onToggleFloatingBar?()
                    case .toggleDraw: monitor.onToggleDrawMode?()
                    case .none: break
                    }
                }
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
        if status != noErr { eventHandlerRef = nil }
    }

    private func registerShortcuts(_ bindings: [GlobalHotkeyAction: GlobalShortcut]) -> [GlobalHotkeyAction] {
        GlobalHotkeyAction.allCases.filter { action in
            let shortcut = bindings[action] ?? action.defaultShortcut
            let id = EventHotKeyID(signature: Self.signature, id: action.rawValue)
            var ref: EventHotKeyRef?
            guard RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr,
                  let ref else { return true }
            hotKeyRefs.append(ref)
            return false
        }
    }

    private func installEscapeMonitors() {
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] ev in
            self?.handleKeyDown(ev)
        }) {
            keyMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] ev in
            if let self, !self.isRecording { self.handleKeyDown(ev) }
            return ev
        }) {
            keyMonitors.append(local)
        }
    }

    private func handleKeyDown(_ event: NSEvent) {
        guard event.keyCode == MiniSkydiveConstants.escapeKeyCode, !event.isARepeat else { return }
        if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == MiniSkydiveConstants.syntheticEventTag {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let isDouble = (now - lastEscapeTime) <= 0.45
        lastEscapeTime = isDouble ? 0 : now
        DispatchQueue.main.async { [weak self] in
            self?.onEscapePressed?(isDouble)
        }
    }
}
