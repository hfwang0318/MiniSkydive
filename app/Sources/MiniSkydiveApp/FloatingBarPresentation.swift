import AppKit
import Combine
import MiniSkydiveKit

/// Hover / focus / manual-reveal state for the floating companion bar.
///
/// The bar starts collapsed as a compact status capsule and expands after the pointer rests on it,
/// collapses again after the pointer leaves, and stays expanded while a text field owns focus or
/// after an explicit manual reveal (global hotkey, menu bar toggle, Dock reopen, VoiceOver action).
@MainActor
final class FloatingBarPresentation: ObservableObject {
    @Published private(set) var isExpanded: Bool = false

    private var isHovering = false
    private var isInputFocused = false
    private var isManuallyExpanded = false
    private var hoverSuppressed = false
    private var expandWork: DispatchWorkItem?
    private var collapseWork: DispatchWorkItem?

    private let expandDelay = FloatingCompanionLayout.hoverExpandDelay
    private let collapseDelay = FloatingCompanionLayout.hoverCollapseDelay

    func setHovering(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        isHovering = hovering
        expandWork?.cancel()
        expandWork = nil
        collapseWork?.cancel()
        collapseWork = nil

        if hovering {
            hoverSuppressed = false
            guard !isExpanded else { return }
            scheduleExpand()
        } else {
            // Leaving the panel also ends a manual reveal so hover-out returns to the capsule.
            isManuallyExpanded = false
            if isExpanded {
                scheduleCollapse()
            }
        }
    }

    func setInputFocused(_ focused: Bool) {
        guard focused != isInputFocused else { return }
        isInputFocused = focused
        if focused {
            expandWork?.cancel()
            expandWork = nil
            collapseWork?.cancel()
            collapseWork = nil
            updateExpanded(true)
        } else if !isHovering && !isManuallyExpanded {
            scheduleCollapse()
        }
    }

    /// Explicit reveal from a hotkey / menu bar toggle / Dock reopen / accessibility action.
    func expandManually() {
        isManuallyExpanded = true
        expandWork?.cancel()
        expandWork = nil
        collapseWork?.cancel()
        collapseWork = nil
        updateExpanded(true)
    }

    /// Reset transient hover/focus state when the panel is ordered out so the next reveal starts clean.
    func resetForHidden() {
        expandWork?.cancel()
        expandWork = nil
        collapseWork?.cancel()
        collapseWork = nil
        isHovering = false
        isInputFocused = false
        isManuallyExpanded = false
        hoverSuppressed = false
        updateExpanded(false)
    }

    private func scheduleExpand() {
        expandWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isHovering, !self.hoverSuppressed else { return }
            // Do not grow the panel while the pointer is held down (e.g. dragging the capsule).
            if NSEvent.pressedMouseButtons != 0 {
                self.hoverSuppressed = true
                return
            }
            self.updateExpanded(true)
        }
        expandWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + expandDelay, execute: work)
    }

    private func scheduleCollapse() {
        collapseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard !self.isHovering, !self.isInputFocused else { return }
            self.isManuallyExpanded = false
            self.updateExpanded(false)
        }
        collapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + collapseDelay, execute: work)
    }

    private func updateExpanded(_ value: Bool) {
        if isExpanded != value {
            isExpanded = value
        }
    }
}
