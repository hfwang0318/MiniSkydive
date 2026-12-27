# macOS Liquid Glass Development Notes (Floating Capsule & Native Morph)

Practical notes from adapting the MiniSkydive macOS client to Liquid Glass (macOS 26+). Focus: how the collapsed status capsule expands on hover into the full floating bar with a Spotlight-style continuous glass morph using native APIs, plus the AppKit/SwiftUI coordination issues encountered and how they were solved.

## Where the code lives

- `app/Sources/MiniSkydiveKit/Design/LiquidGlassDesign.swift` — shared design tokens (tint, stroke, highlight, specular sheen/rim, shadows, radii, accents).
- `app/Sources/MiniSkydiveKit/Design/LiquidGlassSwiftUI.swift` — SwiftUI modifiers `liquidGlassSurface` / `liquidGlassCapsule` / `liquidGlassSpecularRim`, and the native `Glass` factory `nativeGlass(style:tint:interactive:)`.
- `app/Sources/MiniSkydiveKit/Design/FloatingCompanionSpec.swift` — status resolution `FloatingCompanionStatus` and layout/animation constants `FloatingCompanionLayout`.
- `app/Sources/MiniSkydiveApp/FloatingCompanionView.swift` — persistent glass view shared by capsule and expanded bar, plus staggered content cross-fade.
- `app/Sources/MiniSkydiveApp/FloatingBarPresentation.swift` — hover / input-focus / manual-reveal state machine and synchronous expand/collapse callbacks.
- `app/Sources/MiniSkydiveApp/MiniSkydiveMain.swift` — transparent `NSPanel` host, hover tracking, and window sizing around the native morph.

## Native APIs used (macOS 26+)

SwiftUI:

- `GlassEffectContainer(spacing:)` — groups Liquid Glass content.
- `.glassEffect(_:in:)` + `Glass` — `.regular` / `.clear`, chainable `.tint(...)`, `.interactive()`.
- `.glassEffectID(_:in:)` and `.glassEffectTransition(.matchedGeometry)` — identity/transition semantics for glass morphing.
- Animation is still a SwiftUI `Animation.spring(response:dampingFraction:)` driving the view frame.

AppKit:

- `NSGlassEffectView` (style, `cornerRadius`, `tintColor`, macOS 27+ `effectIsInteractive`) for window backdrops and the legacy fallback.
- `NSGlassEffectContainerView` only merges adjacent glass shapes; it does not provide morph animation itself.

## Key lessons

### 1. Morph one persistent view — don't swap `if/else` branches

- Keep a single view with `.glassEffect(..., in: Capsule())` alive and animate only its `.frame(width:height:)`; the system interpolates the glass shape continuously.
- Probe result on macOS 27: two `if/else` branches carrying the same `glassEffectID` + `.matchedGeometry` produced no intermediate frames (instant swap); a persistent view with an animated frame produced continuous intermediate widths.
- Keep `.glassEffectID` + `.glassEffectTransition(.matchedGeometry)`, but the persistent view is what matters.

### 2. Modifier order: content → `clipShape` → `glassEffect`

```swift
surface
    .liquidGlassSpecularRim(in: Capsule())
    .clipShape(Capsule())
    .glassEffect(LiquidGlassDesign.nativeGlass(
        style: .regular,
        tint: LiquidGlassDesign.floatingTintColor,
        interactive: true
    ), in: Capsule())
    .glassEffectID("companionBar", in: companionNamespace)
    .glassEffectTransition(.matchedGeometry)
```

- Placing `.clipShape(Capsule())` before `.glassEffect` keeps fixed-size expanded controls clipped to the morphing capsule instead of overflowing as a rectangle.

### 3. Lay out the SwiftUI root as a fixed expanded-width box, centered

- The root always lays out at the expanded width (`FloatingCompanionLayout.expandedWidth`, 596pt) with the capsule/bar centered inside. While collapsed, the transparent window is only 148pt wide; the window clips the transparent overflow and the capsule stays centered.
- Put the outer centering `.frame(maxWidth: .infinity, alignment: .bottom)` **after** the animation modifiers; otherwise the outer frame animates when the window jumps size and the content slides in from the left.
- Set `sizingOptions = []` on the custom `NSHostingView` subclass (`HoverTrackingHostingView`); otherwise the 596pt ideal width causes `NSHostingView` to auto-resize the `NSWindow` width while leaving its origin unchanged.

### 4. Coordinating the transparent `NSWindow` with the native morph

- **Grow the window before expanding**: use a synchronous `onWillExpand` callback before `isExpanded` flips to grow the panel frame (bottom edge + horizontal center anchored), so the first SwiftUI expanded layout frame is already centered in the wider window.
- **Delay shrinking on collapse**: let the collapse morph finish inside the large window, then shrink the panel back to 148×62 (`collapseShrinkWork`, `collapseWindowShrinkDelay = 0.78s`); cancel the shrink if hover returns.
- **Filter interpolated sizes**: during the animation `GeometryReader` reports widths between 148 and 596. `resizeFloatingPanel(toContentSize:)` only applies a frame when the width matches the target width for the current state.
- `@Published isExpanded` publishes during `willSet`, so an async subscription runs after SwiftUI's next layout. Use synchronous `onWillExpand` / `onExpandedChange` callbacks so panel sizing happens before layout.

### 5. Content fade: stagger it, and use transition animations

- Outgoing content fades out immediately (0.05s); incoming content fades in only after the glass has settled (delay 0.4s, duration 0.12s), so the two sets of text/icons never overlap.
- Use `if/else` with `.transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.12).delay(0.4)), removal: .opacity.animation(.easeOut(duration: 0.05))))`.
- Do not attach `.animation(..., value: isExpanded)` directly to the content child: it also animates the child's position/layout with that delayed curve, shifting/clipping content during the morph. Let the transition own opacity; keep layout animation on the outer container.

### 6. Hover tracking for a non-activating panel

- Use `NSTrackingArea` with `[.mouseEnteredAndExited, .activeAlways, .inVisibleRect]` so the non-activating `NSPanel` receives hover.
- Window frame changes/animations emit spurious `mouseExited` / `mouseEntered`. In `mouseEntered`, `mouseExited`, `updateTrackingAreas`, and `viewDidMoveToWindow`, re-check the real pointer against the hosting view bounds: `window.mouseLocationOutsideOfEventStream` converted via `convert(_:from: nil)` and `bounds.contains(point)`.
- Suppress hover expansion while dragging using `NSEvent.pressedMouseButtons != 0`.
- Call `syncHoverState()` after showing/resizing the panel.

### 7. Look: legible contrast plus a real glass rim

- In dark appearance, system `.regular` glass samples the backdrop: over a white window it turns very light and white text loses contrast. Measured on macOS 27: passing dark colors to `Glass.tint` (black / dark blue 0.4–0.8) barely darkens `.regular` glass.
- Fix: layer a light adaptive legibility scrim between the glass and the content (`LiquidGlassDesign.glassScrim`: black 22% in dark appearance, white 20% in light). The floating bar adds `Capsule().fill(glassScrimColor)` at the bottom of its `surface` ZStack; `liquidGlassSurface` overlays the same scrim inside its glass background. Blur/translucency remain, but white text keeps contrast over white windows and dark backdrops stay readable.
- Text/icon contrast: dark-appearance `.secondary` (about 55% white) reads faint over glass, so the floating bar uses `Color.primary.opacity(0.86–0.92)`, raises divider opacity to 0.24, adds a low-opacity dark text shadow (`glassTextShadow`, 38% black in dark appearance) to white/accent text and icons, and brightens dark accents (emerald / amber / indigo / purple). The light scrim keeps the backdrop translucent (Dock-like) while the shadow keeps text readable. The prompt is a custom overlay shown while `vm.draftText.isEmpty`, avoiding the system placeholder dimming on focus so focused and unfocused colors match.
- Overlay `liquidGlassSpecularRim(in: Capsule())` on the glass chain:
  - diagonal linear sheen (top highlight → clear middle → soft bottom reflection);
  - subtle bright top / bottom-return rim gradient (`strokeBorder`, 0.7pt, lower opacity — avoid a heavy outline);
  - inner 0.5pt refraction hairline at low opacity.
- Keep all tokens in `LiquidGlassDesign` with light/dark adaptive colors. Set `shadow: nil` for the floating bar, cards, and drawers to avoid a rectangular shadow halo.

### 9. Collapsed reply card and hover hit region

- Assistant / live reply cards (`vm.bubble`, non-caption) stay visible above the collapsed capsule. The root keeps its 596pt fixed-width layout box and reports its measured height through `GeometryReader`; the panel window grows upward anchored at the bottom edge and horizontal center, and shrinks back to 148×62 when the bubble disappears.
- Once a reply card widens the collapsed window, hover must not test the whole window bounds (passing over the card would expand the bar). `HoverTrackingHostingView.hoverHitTest` uses only the capsule rect while collapsed (centered 148pt wide, 40pt tall, 22pt above the window bottom) and the whole window while expanded.
- Moving the pointer out collapses the bar even if an input field was focused (and clears focus); window key loss (`NSWindow.didResignKeyNotification`) also clears `@FocusState` so stale focus cannot block collapsing.
- Hiding and re-showing via ⌥Space or the menu bar starts collapsed again (no `expandManually()`); only hovering the capsule or focusing an input expands it.

### 8. Accessibility / reduce motion

- SwiftUI reads `@Environment(\.accessibilityReduceMotion)` to disable morph and content transitions.
- AppKit checks `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion` and shrinks the panel immediately on collapse instead of waiting for the delay.

## Verification approach (reusable)

- `cd app && swift build` and `cd app && swift test` (status resolution and anchored panel frame tests).
- On-device frame capture: move the pointer onto the capsule with `CGWarpMouseCursorPosition`, sample panel frames with `CGWindowListCopyWindowInfo`, capture frames with `screencapture -x -l <windowid>`, then composite over white to inspect intermediate frames.
- Note: `screencapture -l` captures only the window itself and does not sample the real backdrop, so glass appears darker in isolation; judge brightness from a full-screen capture that includes the actual window behind it.
- Checklist: centered first frame, no rectangular shadow, continuous morph with no jump, no content overlap/clipping, window does not shrink before the collapse morph settles, hover expansion stays stable.

## Troubleshooting quick reference

| Symptom | Cause | Fix |
| --- | --- | --- |
| Rectangular shadow around capsule | `Shadow`/window shadow left on floating surfaces | `shadow: nil`, `hasShadow = false` |
| Instant jump when expanding | `if/else` swaps two glass views | One persistent `.glassEffect` view, animate its frame |
| Expanded controls overflow as a rectangle | `clipShape` after `glassEffect` | `.clipShape(Capsule())` before `.glassEffect` |
| Capsule drawn at left on first expanded frame | Window grew before SwiftUI relayout; or `NSHostingView` auto-sized the window | `sizingOptions = []`; fixed 596pt centered layout; `onWillExpand` grows window first |
| Content shifted/clipped as it fades in | Animation attached to content child also drives its layout | Use `.transition(.asymmetric(...))` for opacity only |
| Content clipped mid-collapse / window shrinks too early | `GeometryReader` reports interpolated widths during morph | Filter resizes by target state width; shrink window after morph |
| Expands then collapses by itself | Spurious `mouseExited` from window resizing | Re-validate real pointer position on every hover event |
| Faint text on white background | System glass samples white backdrop; `Glass.tint` cannot darken it | Light `glassScrim` + higher text/icon contrast + text shadow + brighter accents + subtle specular rim |
| Glass looks too heavy / background not translucent | scrim too strong and rim too thick | 22% scrim, 0.7pt low-opacity rim, rely on text shadow for readability |
| Focused/unfocused text color differs | System TextField placeholder dims on focus | Custom empty-state placeholder overlay with fixed color/shadow |
| Capsule drifts left after closing/reopening the lid; cannot be dragged | Display reconfiguration moves/resizes the panel and nothing re-anchors it; `isMovableByWindowBackground` is ignored when the content view is an `NSHostingView` | Re-anchor to the main screen bottom-center on screen-parameter/wake notifications (keeping the user's drag offset, clamped on screen); attach `WindowDragGesture` (macOS 15+, compile-guarded) or a manual `DragGesture` fallback to the capsule surface |
