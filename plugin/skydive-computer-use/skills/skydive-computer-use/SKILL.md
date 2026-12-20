---
name: skydive-computer-use
description: Operate macOS, Windows 10/11, or a connected Android Phone (ADB) via the Skydive Computer Use MCP server — capture live screenshots, click/tap/type/scroll/drag with exact pixel coordinates, sketch smooth curves/shapes, launch apps/URLs, or delegate autonomous visual tasks to a running MiniSkydive daemon.
---

# Skydive Computer Use

Use the `skydive-computer-use` MCP server to see and operate **macOS**, **Windows 10/11**, or an **Android Phone (USB / Wireless ADB)** reliably from Antigravity, Codex, Claude Code, or any MCP-compatible agent harness.

## Available MCP Tools

- **`computer_screenshot`**: Capture the current screen (`target`: `"auto"` default host desktop, `"macos"`, `"windows"`, or `"phone"`/`"android"`) as JPEG and inspect its exact pixel dimensions (`W x H`). Always call this first before clicking/tapping or typing into an unfamiliar screen state.
- **`computer_action`**: Execute one or more GUI/touch commands using exact pixel coordinates matching the latest screenshot (`0, 0` = top-left; `W, H` = bottom-right). Returns a fresh post-action screenshot by default (`return_screenshot: true`). Pass optional `target: "phone"` (and `adb_serial`) to control an Android phone over ADB.
  - Pointer / Touch: `move X Y`, `click X Y [left|right|middle]`, `double_click X Y`, `right_click X Y`, `drag X1 Y1 X2 Y2`, `mouse_down X Y`, `mouse_up X Y`, `scroll X Y DX DY`
  - Screen Overlay (zero-mouse-hijack transparent HUD ink, labels & subtitles): `pen X1 Y1 X2 Y2 ... [color=...] [width=N] [ttl=MS]`, `marker X1 Y1 X2 Y2 ... [color=...] [width=N] [ttl=MS]`, `label X Y "text" [color=...]`, `caption "subtitle" [ttl=MS]`, `clear`
  - Drawing (continuous spline curves on open canvases/whiteboards/touchscreens): `stroke X1 Y1 X2 Y2 ...`, `circle CX CY R [SEGMENTS]`, `ellipse CX CY RX RY [ANGLE]`
  - Keyboard / Hardware Keys: `type "text"` (supports Unicode/CJK), `press KEY` (`enter`, `esc`/`back`, `home`, `recent`, etc.), `hotkey KEY+KEY`
  - System / Timing: `open_app "App Name"` (e.g. `"Google Chrome"`, `"微信"`), `open_url "https://..."`, `wait MS`
- **`computer_open`**: Convenience wrapper to open an app (`app`) or URL (`url`) directly on macOS, Windows, or Android (`target: "phone"`).
- **`computer_delegate`**: Check health of a running `MiniSkydive` daemon (`http://127.0.0.1:8790`) or delegate a multi-step natural-language desktop/phone goal to it.

## Operating Procedure

1. **Observe first**: Call `computer_screenshot` and read the reported resolution `W x H`.
2. **Ground every coordinate**: Pick exact pixel coordinates `(X, Y)` directly from the latest screenshot — never guess coordinates from memory.
3. **Prefer direct launch**: Use `computer_open` (or `open_app` / `open_url`) instead of Spotlight/Start Menu or clicking the browser address bar.
4. **One UI step at a time**: For standard navigation/forms, emit 1 action per `computer_action` call and inspect the returned updated screenshot before proceeding.
5. **Stream drawings together**: When sketching on an active canvas/whiteboard, you may send multiple `circle`, `ellipse`, and `stroke` lines in a single `computer_action` call for smooth rendering.
6. **Confirm destructive actions**: Before deleting files, sending external messages/emails, submitting payments, or executing irreversible clicks, ask the user for explicit confirmation.

## Platform Permissions

- **macOS**: Grant **Screen Recording** and **Accessibility** under *System Settings → Privacy & Security*.
- **Windows 10/11**: Works out of the box via Win32 GDI/Per-Monitor DPI v2 capture and `SendInput`.
- **Android Phone**: Enable **USB Debugging** in *Developer Options* and connect via USB (or `adb connect <phone-ip>:5555`).
