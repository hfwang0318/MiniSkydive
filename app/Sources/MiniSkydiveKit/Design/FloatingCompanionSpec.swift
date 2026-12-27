import CoreGraphics
import Foundation

/// Compact status shown inside the collapsed floating companion capsule.
/// Mirrors the label/color/busy rules previously inlined in `FloatingCompanionView.phaseDisplay`
/// while adding an SF Symbol and a tone token that the view maps onto `LiquidGlassDesign.Accent`.
public struct FloatingCompanionStatus: Equatable, Sendable {
    public enum Tone: String, Equatable, Sendable {
        case neutral
        case amber
        case rose
        case sky
        case indigo
        case emerald
    }

    public let label: String
    public let symbolName: String
    public let tone: Tone
    public let busy: Bool

    public init(label: String, symbolName: String, tone: Tone, busy: Bool) {
        self.label = label
        self.symbolName = symbolName
        self.tone = tone
        self.busy = busy
    }

    public static func resolve(
        connection: ConnectionStatus,
        isSpeaking: Bool,
        liveEnabled: Bool,
        phase: AgentPhase,
        phaseLabel: String,
        hasActiveTask: Bool
    ) -> FloatingCompanionStatus {
        switch connection {
        case .offline:
            return FloatingCompanionStatus(label: "OFFLINE", symbolName: "wifi.slash", tone: .neutral, busy: false)
        case .connecting:
            return FloatingCompanionStatus(label: "SYNC", symbolName: "arrow.triangle.2.circlepath", tone: .amber, busy: false)
        case .unreachable:
            return FloatingCompanionStatus(label: "RETRY", symbolName: "arrow.clockwise", tone: .rose, busy: false)
        case .connected:
            if isSpeaking {
                return FloatingCompanionStatus(label: "HEARING", symbolName: "ear.fill", tone: .sky, busy: false)
            }
            let busy = hasActiveTask || phase == .working
            let word = phaseLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !liveEnabled && !busy {
                return FloatingCompanionStatus(label: "PAUSED", symbolName: "pause.fill", tone: .amber, busy: false)
            }
            let lower = word.lowercased()
            let upper = word.uppercased()
            if lower.contains("plan") || lower.contains("think") {
                return FloatingCompanionStatus(label: upper, symbolName: "brain.head.profile", tone: .indigo, busy: true)
            }
            if lower.contains("search") || lower.contains("recall") {
                return FloatingCompanionStatus(label: upper, symbolName: "magnifyingglass", tone: .sky, busy: true)
            }
            if lower.contains("tool") || lower.contains("bash") {
                return FloatingCompanionStatus(label: upper, symbolName: "wrench.and.screwdriver", tone: .amber, busy: true)
            }
            if lower.contains("action") || busy {
                return FloatingCompanionStatus(
                    label: word.isEmpty ? "ACTION" : upper,
                    symbolName: "bolt.fill",
                    tone: .sky,
                    busy: true
                )
            }
            if !word.isEmpty && phase == .listening {
                return FloatingCompanionStatus(label: "LISTENING", symbolName: "waveform", tone: .emerald, busy: false)
            }
            return liveEnabled
                ? FloatingCompanionStatus(label: "LIVE", symbolName: "dot.radiowaves.left.and.right", tone: .emerald, busy: false)
                : FloatingCompanionStatus(label: "PAUSED", symbolName: "pause.fill", tone: .amber, busy: false)
        }
    }
}

/// Geometry and hover timing shared by the SwiftUI companion view and its AppKit host panel.
public enum FloatingCompanionLayout {
    /// Full expanded panel width (`barWidth` 560 + 18pt horizontal insets on each side).
    public static let expandedWidth: CGFloat = 596
    /// Width of the collapsed status capsule.
    public static let collapsedWidth: CGFloat = 148
    /// Height of the collapsed status capsule itself.
    public static let capsuleHeight: CGFloat = 40
    /// Bottom inset of the collapsed capsule so its vertical center (42pt above the panel bottom)
    /// matches the expanded 52pt bar's center (16pt bottom inset + 26pt).
    public static let collapsedBottomInset: CGFloat = 22
    /// Total height of the collapsed panel (capsule + bottom inset).
    public static let collapsedHeight: CGFloat = capsuleHeight + collapsedBottomInset
    /// Expanded panel bottom inset.
    public static let expandedBottomInset: CGFloat = 16
    /// Height of the expanded floating bar surface.
    public static let expandedBarHeight: CGFloat = 52
    public static let minPanelHeight: CGFloat = 48
    public static let maxPanelHeight: CGFloat = 680
    public static let minPanelWidth: CGFloat = 80

    /// Short hover rest before expanding to avoid accidental expansion while passing over the capsule.
    public static let hoverExpandDelay: TimeInterval = 0.18
    /// Grace period after the pointer leaves before collapsing back to the capsule.
    public static let hoverCollapseDelay: TimeInterval = 0.35
    /// Native SwiftUI spring driving the glass capsule <-> bar morph.
    public static let morphResponse: TimeInterval = 0.36
    public static let morphDampingFraction: Double = 0.84
    /// Delay before shrinking the transparent panel window back to capsule bounds after the
    /// native SwiftUI collapse morph finishes (SwiftUI animates the glass; the NSWindow frame
    /// itself only needs to catch up once the morph has settled).
    public static let collapseWindowShrinkDelay: TimeInterval = 0.78

    /// Gap between the panel's bottom edge and the visible screen bottom used when the panel
    /// is first shown and when it is re-anchored after a display configuration change.
    public static let defaultBottomMargin: CGFloat = 18

    public static func panelSize(forContentSize size: CGSize) -> CGSize {
        let width = min(max(ceil(size.width), minPanelWidth), expandedWidth)
        let height = min(max(ceil(size.height), minPanelHeight), maxPanelHeight)
        return CGSize(width: width, height: height)
    }

    /// Computes the next panel frame from the measured SwiftUI content size.
    /// The bottom edge and horizontal center stay anchored so the capsule stays under the pointer
    /// and drawers / reply cards keep growing upward.
    public static func panelFrame(current: CGRect, contentSize: CGSize) -> CGRect {
        let size = panelSize(forContentSize: contentSize)
        var frame = current
        frame.size = size
        frame.origin.x = current.midX - size.width / 2
        return frame
    }

    /// Computes the panel frame anchored near the bottom center of `visibleFrame`, shifted by
    /// `offset` (the user's drag offset from the default anchor) and clamped so the whole panel
    /// stays inside the visible area after display rearrangements (lid close/open, external
    /// display changes).
    public static func anchoredPanelFrame(
        visibleFrame: CGRect,
        contentSize: CGSize,
        offset: CGPoint = .zero,
        bottomMargin: CGFloat = defaultBottomMargin
    ) -> CGRect {
        let size = panelSize(forContentSize: contentSize)
        let minX = visibleFrame.minX
        let maxX = max(minX, visibleFrame.maxX - size.width)
        let minY = visibleFrame.minY
        let maxY = max(minY, visibleFrame.maxY - size.height)
        let x = min(max(visibleFrame.midX + offset.x - size.width / 2, minX), maxX)
        let y = min(max(visibleFrame.minY + bottomMargin + offset.y, minY), maxY)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}
