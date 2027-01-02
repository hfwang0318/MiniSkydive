# MiniSkydive for Linux (x86_64)

MiniSkydive runs natively on Linux (`x86_64` — Ubuntu, Debian, Fedora, Arch, X11 / Wayland / Xvfb) with a lightweight native floating companion bar, compositor-independent click-through HUD captions & **Virtual AI Cursor**, full-duplex **OpenAI Realtime** & **Google Gemini Live** WebSocket streaming, and pre-bundled offline `SenseVoice-Small int8` + `silero_vad.onnx`.

## Option 1 · Standalone Self-Extracting Installer (`.run`)

1. Download [**`MiniSkydive-Linux-x86_64.run`**](https://github.com/MiG-NJU/MiniSkydive/releases/latest/download/MiniSkydive-Linux-x86_64.run) (or portable [**`MiniSkydive-Linux-x86_64.tar.gz`**](https://github.com/MiG-NJU/MiniSkydive/releases/latest/download/MiniSkydive-Linux-x86_64.tar.gz)) from [GitHub Releases](https://github.com/MiG-NJU/MiniSkydive/releases/latest).
2. Run the installer in a terminal:
   ```bash
   chmod +x MiniSkydive-Linux-x86_64.run
   ./MiniSkydive-Linux-x86_64.run
   ```
   - Verifies SHA-256 payload integrity and installs into `~/.local/share/MiniSkydive`.
   - Creates `~/.local/bin/miniskydive` CLI launcher and an Application Menu shortcut (`~/.local/share/applications/miniskydive.desktop`).
   - Bundles standalone `uv` + offline `silero_vad.onnx` & `SenseVoice-Small int8` (bootstraps an isolated Python 3.12 runtime automatically on first run).
3. *(Recommended desktop input packages)* For native GUI clicking, window management, and CJK clipboard paste:
   - **Ubuntu / Debian (X11)**: `sudo apt install -y python3-tk xdotool xclip wmctrl libportaudio2`
   - **Wayland**: `sudo apt install -y python3-tk ydotool wtype wl-clipboard grim wmctrl libportaudio2` *(optional `wmctrl` helps list and focus XWayland windows such as VS Code or Chrome)*
4. Click **`⚙`** on the bottom Floating Bar to choose **HTTP VLM**, **OpenAI Realtime**, or **Gemini Live**, enter your API Key, and toggle **`↖ Virtual AI Cursor ON / OFF`**. The dialog also edits **Capture max edge** (640–3840) and **Capture JPEG quality** (30–95) — the same values as `config.toml`'s `[agent] watch_max_edge` / `jpeg_quality`, re-synced from `/v1/config` on every connect/reconnect.

## Option 2 · Run from Source on Linux

```bash
git clone https://github.com/MiG-NJU/MiniSkydive.git
cd MiniSkydive
./linux/install_linux.sh
./linux/start_linux.sh
```

## Global Escape on Linux (X11 & Wayland)

Press **Esc** to stop the current task while another window has focus. Press it
twice within 650 ms to also pause listening. The foreground app still receives
the key.

- **X11**: listens via XInput 2.1 (`libXi.so.6` / `libxi6`, `libX11 >= 1.7`) and
  ignores the XTEST keyboard used by MiniSkydive, so the agent can press Esc to
  dismiss a menu without cancelling its task. If the X server goes away while the
  brain keeps running, the shortcut turns off cleanly.
- **Wayland (opt-in)**: when your user has read access to physical `/dev/input/event*`
  keyboards (for example via `sudo usermod -aG input $USER` and re-login),
  MiniSkydive listens on those physical evdev descriptors and skips virtual/uinput
  devices (such as `ydotoold`). Without `input` group access (the default on most
  distros) or in headless sessions, the global shortcut stays disabled and you can
  use the companion's Stop button.
