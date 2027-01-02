import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import MiniSkydiveKit

@Suite("macOS floating bar controls")
struct FloatingBarControlsTests {
    @Test func restoreBarOnSecondaryDisplay() {
        let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let secondary = CGRect(x: -1280, y: 0, width: 1280, height: 800)
        let size = CGSize(width: 596, height: 86)
        let saved = CGPoint(x: -950, y: 170)
        #expect(FloatingBarPlacement.origin(for: saved, size: size, primary: primary, displays: [primary, secondary]) == saved)
        #expect(FloatingBarPlacement.origin(for: saved, size: size, primary: primary, displays: [primary]) == CGPoint(x: 422, y: 18))
    }

    @Test func clampPartiallyVisibleBar() {
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = FloatingBarPlacement.origin(
            for: CGPoint(x: 1200, y: 880), size: CGSize(width: 596, height: 86),
            primary: display, displays: [display]
        )
        #expect(origin == CGPoint(x: 844, y: 814))
    }

    @Test func expandingDrawerStaysOnBarsDisplay() {
        let lower = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let upper = CGRect(x: 0, y: 900, width: 1440, height: 900)
        let origin = FloatingBarPlacement.origin(
            for: CGPoint(x: 600, y: 800), size: CGSize(width: 596, height: 350),
            primary: lower, displays: [lower, upper], anchorSize: CGSize(width: 596, height: 86)
        )
        #expect(origin == CGPoint(x: 600, y: 550))
    }

    @Test func recordAndPersistModifiedShortcut() throws {
        let event = try #require(keyEvent(kVK_ANSI_K, [.control, .option], "k"))
        let shortcut = try #require(GlobalShortcut(event: event))
        #expect(shortcut.displayName == "⌃⌥K")
        let encoded = try JSONEncoder().encode([GlobalHotkeyAction.toggleVoice: shortcut])
        let restored = try JSONDecoder().decode([GlobalHotkeyAction: GlobalShortcut].self, from: encoded)
        #expect(restored[.toggleVoice] == shortcut)
        #expect(!shortcut.matches(GlobalHotkeyAction.toggleVoice.defaultShortcut))
    }

    @Test func rejectTypingKeysAndReserveEscape() throws {
        let bare = try #require(keyEvent(kVK_ANSI_K, [], "k"))
        let escape = try #require(keyEvent(kVK_Escape, [.control], "\u{1B}"))
        #expect(GlobalShortcut(event: bare) == nil)
        #expect(GlobalShortcut(event: escape) == nil)
    }

    private func keyEvent(_ keyCode: Int, _ flags: NSEvent.ModifierFlags, _ characters: String) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters,
                         isARepeat: false, keyCode: UInt16(keyCode))
    }
}
