#!/usr/bin/env bash
# Build zero-secret, self-contained Linux x86_64 distributions:
#   1) dist/MiniSkydive-Linux-x86_64.tar.gz (portable archive)
#   2) dist/MiniSkydive-Linux-x86_64.run    (one-click self-extracting installer + .desktop launcher)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="$ROOT/dist"
TAR_NAME="${SKYDIVE_LINUX_TAR_NAME:-MiniSkydive-Linux-x86_64.tar.gz}"
TAR_PATH="$OUT_DIR/$TAR_NAME"
RUN_NAME="${SKYDIVE_LINUX_RUN_NAME:-MiniSkydive-Linux-x86_64.run}"
RUN_PATH="$OUT_DIR/$RUN_NAME"

mkdir -p "$OUT_DIR"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/miniskydive-linux.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

PKG="$STAGE/MiniSkydive-Linux"
mkdir -p "$PKG/assets" "$PKG/models" "$PKG/runtime" "$PKG/linux"

# 1. Copy clean source & config (strictly excluding .env.local, runs, caches, secrets)
cp "$ROOT/pyproject.toml" "$PKG/pyproject.toml"
cp "$ROOT/config.toml" "$PKG/config.toml"
rsync -a --exclude '__pycache__' --exclude '*.pyc' --exclude '*.pyo' --exclude '*.egg-info' --exclude '.DS_Store' \
  "$ROOT/src" "$PKG/"
rsync -a --exclude '.DS_Store' "$ROOT/plugin" "$PKG/"
cp "$ROOT/linux/miniskydive_linux.py" "$PKG/linux/miniskydive_linux.py"
cp "$ROOT/linux/install_linux.sh" "$PKG/linux/install_linux.sh"
cp "$ROOT/linux/start_linux.sh" "$PKG/linux/start_linux.sh"
chmod +x "$PKG/linux/install_linux.sh" "$PKG/linux/start_linux.sh"

# 2. Bundle Silero VAD ONNX (~1.8 MB) + SenseVoice-Small int8 (~228 MB) + 256x256 PNG App Icon
CACHE_DIR="${SKYDIVE_BUILD_CACHE:-$HOME/.cache/miniskydive-build}"
mkdir -p "$CACHE_DIR" "$PKG/models/sensevoice"

SENSEVOICE_CACHE="$HOME/Library/Application Support/Skydive-Agent/models/sensevoice"
BUILD_SV_CACHE="$CACHE_DIR/sensevoice"
if [ "${SKYDIVE_BUNDLE_SENSEVOICE:-1}" = "1" ]; then
  mkdir -p "$BUILD_SV_CACHE"
  for fname in tokens.txt model.int8.onnx; do
    if [ -s "$SENSEVOICE_CACHE/$fname" ]; then
      cp "$SENSEVOICE_CACHE/$fname" "$PKG/models/sensevoice/$fname"
    elif [ -s "$BUILD_SV_CACHE/$fname" ]; then
      cp "$BUILD_SV_CACHE/$fname" "$PKG/models/sensevoice/$fname"
    else
      echo "==> Fetching SenseVoice-Small ($fname) into build cache..."
      curl -fL --retry 3 -o "$BUILD_SV_CACHE/$fname.part" \
        "https://hf-mirror.com/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main/$fname"
      mv "$BUILD_SV_CACHE/$fname.part" "$BUILD_SV_CACHE/$fname"
      cp "$BUILD_SV_CACHE/$fname" "$PKG/models/sensevoice/$fname"
    fi
  done
fi

# 3. Pre-bundle standalone Linux x86_64 `uv` binary so offline/domestic networks never hang on GitHub
CACHED_UV_TGZ="$CACHE_DIR/uv-x86_64-unknown-linux-gnu.tar.gz"
if [ ! -s "$CACHED_UV_TGZ" ]; then
  echo "==> Caching standalone Linux x86_64 uv into $CACHED_UV_TGZ ..."
  /usr/bin/curl -fL --retry 3 -x "${https_proxy:-http://127.0.0.1:7890}" \
    -o "$CACHED_UV_TGZ.part" "https://github.com/astral-sh/uv/releases/latest/download/uv-x86_64-unknown-linux-gnu.tar.gz" \
    || /usr/bin/curl -fL --retry 3 -o "$CACHED_UV_TGZ.part" \
    "https://github.com/astral-sh/uv/releases/latest/download/uv-x86_64-unknown-linux-gnu.tar.gz"
  mv "$CACHED_UV_TGZ.part" "$CACHED_UV_TGZ"
fi
tar -xzf "$CACHED_UV_TGZ" -C "$PKG/runtime"

if [ -x "$ROOT/.venv/bin/python" ]; then
  SILERO_ONNX="$("$ROOT/.venv/bin/python" -c 'from skydive_agent.audio.vad import _locate_silero_onnx; print(_locate_silero_onnx())' 2>/dev/null || true)"
  if [ -z "$SILERO_ONNX" ] || [ ! -f "$SILERO_ONNX" ]; then
    echo "[..] silero-vad is missing from the build venv; installing it (--no-deps)..."
    "$ROOT/.venv/bin/python" -m pip install --quiet --no-deps silero-vad || true
    SILERO_ONNX="$("$ROOT/.venv/bin/python" -c 'from skydive_agent.audio.vad import _locate_silero_onnx; print(_locate_silero_onnx())' 2>/dev/null || true)"
  fi
  if [ -n "$SILERO_ONNX" ] && [ -f "$SILERO_ONNX" ]; then
    cp "$SILERO_ONNX" "$PKG/models/silero_vad.onnx"
  fi
  "$ROOT/.venv/bin/python" - "$ROOT" "$PKG/assets/miniskydive.png" <<'PY'
import sys
from pathlib import Path
from PIL import Image, ImageDraw

root, out_png = Path(sys.argv[1]), Path(sys.argv[2])
icns = root / "app" / "Resources" / "AppIcon.icns"
im = None
if icns.is_file():
    try:
        im = Image.open(icns).convert("RGBA").resize((256, 256), Image.Resampling.LANCZOS)
    except Exception:
        im = None
if im is None:
    im = Image.new("RGBA", (256, 256), (17, 24, 39, 255))
    d = ImageDraw.Draw(im)
    d.rounded_rectangle([16, 16, 240, 240], radius=56, fill=(15, 23, 42, 255), outline=(56, 189, 248, 255), width=8)
    d.ellipse([68, 68, 188, 188], fill=(56, 189, 248, 255))
im.save(out_png, format="PNG")
PY
fi
# Never ship a package without the VAD model (config.toml defaults to backend = "silero").
if [ ! -s "$PKG/models/silero_vad.onnx" ]; then
  echo "[ERR] models/silero_vad.onnx is missing; run: .venv/bin/python -m pip install --no-deps silero-vad" >&2
  exit 1
fi

# 4. Self-bootstrapping Linux runtime provisioner
cat > "$PKG/runtime/bootstrap.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VENV_PY="$ROOT/.venv/bin/python"
READY_STAMP="$ROOT/.venv/.miniskydive_linux_ready"
USER_DATA="${XDG_DATA_HOME:-$HOME/.local/share}/skydive-agent/models"
CACHE_DATA="$HOME/.cache/skydive-agent/models"
mkdir -p "$USER_DATA" "$CACHE_DATA/sensevoice"

if [ -f "$ROOT/models/silero_vad.onnx" ] && [ ! -f "$USER_DATA/silero_vad.onnx" ]; then
  cp "$ROOT/models/silero_vad.onnx" "$USER_DATA/silero_vad.onnx"
fi
if [ -d "$ROOT/models/sensevoice" ]; then
  for fn in tokens.txt model.int8.onnx; do
    if [ -s "$ROOT/models/sensevoice/$fn" ] && [ ! -s "$CACHE_DATA/sensevoice/$fn" ]; then
      cp "$ROOT/models/sensevoice/$fn" "$CACHE_DATA/sensevoice/$fn"
    fi
  done
fi

if [ -f "$READY_STAMP" ] && [ -x "$VENV_PY" ]; then
  exit 0
fi

echo "==> MiniSkydive first-launch setup (Linux x86_64)..."

for bin_dir in "$HOME/.local/bin" "${XDG_BIN_HOME:-}" "${UV_INSTALL_DIR:-}"; do
  if [ -n "$bin_dir" ]; then
    export PATH="$bin_dir:$PATH"
  fi
done
UV_BIN="$(find "$ROOT/runtime" -type f -name uv -perm -111 2>/dev/null | head -n 1 || true)"
if [ -z "$UV_BIN" ] && command -v uv >/dev/null 2>&1; then
  UV_BIN="$(command -v uv)"
fi

HAD_VENV=false
[ -e "$ROOT/.venv" ] && HAD_VENV=true
SYS_PY=""
VENV_READY=false
for PY in python3.12 python3.11 python3; do
  if ! "$PY" -c 'import sys, tkinter; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
    continue
  fi
  SYS_PY="${SYS_PY:-$PY}"
  if "$PY" -m venv --help >/dev/null 2>&1 && "$PY" -c 'import ensurepip' >/dev/null 2>&1; then
    SYS_PY="$PY"
    if [ -z "$UV_BIN" ]; then
      if "$PY" -m venv "$ROOT/.venv"; then
        VENV_READY=true
      elif [ "$HAD_VENV" = false ]; then
        rm -rf -- "$ROOT/.venv"
      fi
    fi
    break
  fi
done

if [ "$VENV_READY" = true ]; then
  "$VENV_PY" -m pip install --timeout 20 --index-url "https://pypi.tuna.tsinghua.edu.cn/simple" --upgrade pip || true
  "$VENV_PY" -m pip install --timeout 25 --index-url "https://pypi.tuna.tsinghua.edu.cn/simple" -e "$ROOT" mss \
    || "$VENV_PY" -m pip install --timeout 30 -e "$ROOT" mss
else
  if [ -z "$UV_BIN" ]; then
    echo "[ERR] Install python3-venv or uv to create the runtime." >&2
    exit 1
  fi
  export UV_HTTP_TIMEOUT=25
  export UV_DEFAULT_INDEX="https://pypi.tuna.tsinghua.edu.cn/simple"
  VENV_MODE=--allow-existing
  if [ "$HAD_VENV" = false ] || [ ! -x "$VENV_PY" ]; then
    VENV_MODE=--clear
  fi
  if [ -n "$SYS_PY" ]; then
    "$UV_BIN" venv "$VENV_MODE" --seed --python "$SYS_PY" "$ROOT/.venv" \
      || "$UV_BIN" venv "$VENV_MODE" --seed --python-preference only-managed --python 3.12 "$ROOT/.venv"
  else
    "$UV_BIN" venv "$VENV_MODE" --seed --python-preference only-managed --python 3.12 "$ROOT/.venv" || {
      export UV_PYTHON_INSTALL_MIRROR="https://gh-proxy.com/https://github.com/astral-sh/python-build-standalone/releases/download"
      "$UV_BIN" venv "$VENV_MODE" --seed --python-preference only-managed --python 3.12 "$ROOT/.venv"
    }
  fi
  "$UV_BIN" pip install --python "$VENV_PY" --index-url "https://pypi.tuna.tsinghua.edu.cn/simple" -e "$ROOT" mss \
    || "$UV_BIN" pip install --python "$VENV_PY" -e "$ROOT" mss
fi

date -Iseconds > "$READY_STAMP"
echo "[OK] MiniSkydive Linux runtime ready!"
SH
chmod +x "$PKG/runtime/bootstrap.sh"

# 5. Cross-compile static native Linux x86_64 ELF launcher `MiniSkydive`
echo "==> Cross-compiling native Linux x86_64 launcher MiniSkydive ..."
(
  cd "$ROOT/linux/launcher"
  CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o "$PKG/MiniSkydive" ./cmd/launcher
)
chmod +x "$PKG/MiniSkydive"

# 6. Build portable .tar.gz archive
rm -f "$TAR_PATH" "$RUN_PATH"
COPYFILE_DISABLE=1 tar -C "$STAGE" -czf "$TAR_PATH" "MiniSkydive-Linux"
TAR_SHA="$(shasum -a 256 "$TAR_PATH" | awk '{print $1}')"
echo "==> Linux portable archive ready: $TAR_PATH ($(du -h "$TAR_PATH" | awk '{print $1}'))"
echo "    SHA-256: $TAR_SHA"

# 7. Build single-file self-extracting `.run` installer (`MiniSkydive-Linux-x86_64.run`)
cat > "$STAGE/installer_header.sh" <<EOF
#!/usr/bin/env bash
# MiniSkydive Self-Extracting Linux x86_64 Installer
set -euo pipefail

EXPECTED_SHA256="$TAR_SHA"
INSTALL_DIR="\${MINISKYDIVE_INSTALL_DIR:-\${XDG_DATA_HOME:-\$HOME/.local/share}/MiniSkydive}"
NO_LAUNCH=0

while [ \$# -gt 0 ]; do
  case "\$1" in
    --target)
      INSTALL_DIR="\$2"
      shift 2
      ;;
    --no-launch)
      NO_LAUNCH=1
      shift
      ;;
    --help|-h)
      echo "Usage: \$0 [--target <install_dir>] [--no-launch]"
      exit 0
      ;;
    *)
      shift
      ;;
  esac
done

ARCHIVE_LINE="\$(awk '/^__MINISKYDIVE_PAYLOAD_BELOW__\$/ {print NR + 1; exit 0;}' "\$0")"
TMP_TGZ="\$(mktemp "\${TMPDIR:-/tmp}/miniskydive-payload.XXXXXX.tar.gz")"
trap 'rm -f "\$TMP_TGZ"' EXIT

tail -n +"\$ARCHIVE_LINE" "\$0" > "\$TMP_TGZ"
if command -v sha256sum >/dev/null 2>&1; then
  ACTUAL_SHA="\$(sha256sum "\$TMP_TGZ" | awk '{print \$1}')"
elif command -v shasum >/dev/null 2>&1; then
  ACTUAL_SHA="\$(shasum -a 256 "\$TMP_TGZ" | awk '{print \$1}')"
else
  ACTUAL_SHA="\$EXPECTED_SHA256"
fi

if [ "\$ACTUAL_SHA" != "\$EXPECTED_SHA256" ]; then
  echo "[ERROR] Payload SHA-256 mismatch (\$ACTUAL_SHA != \$EXPECTED_SHA256)" >&2
  exit 1
fi

echo "==> Installing MiniSkydive into \$INSTALL_DIR ..."
mkdir -p "\$INSTALL_DIR"
tar -xzf "\$TMP_TGZ" --strip-components=1 -C "\$INSTALL_DIR"
chmod +x "\$INSTALL_DIR/MiniSkydive" "\$INSTALL_DIR/runtime/bootstrap.sh" "\$INSTALL_DIR/linux/start_linux.sh"

if [ "\$NO_LAUNCH" != "1" ]; then
  BIN_DIR="\$HOME/.local/bin"
  APP_DIR="\${XDG_DATA_HOME:-\$HOME/.local/share}/applications"
  mkdir -p "\$BIN_DIR" "\$APP_DIR"
  ln -sf "\$INSTALL_DIR/MiniSkydive" "\$BIN_DIR/miniskydive"
  cat > "\$APP_DIR/miniskydive.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=MiniSkydive
Comment=7x24 Full-Duplex Desktop & Mobile AI Companion
Exec=\$INSTALL_DIR/MiniSkydive
Icon=\$INSTALL_DIR/assets/miniskydive.png
Terminal=false
Categories=Utility;Accessibility;Development;
StartupNotify=false
DESKTOP
  chmod +x "\$APP_DIR/miniskydive.desktop"
  echo "[OK] Installed CLI symlink: \$BIN_DIR/miniskydive"
  echo "[OK] Installed desktop entry: \$APP_DIR/miniskydive.desktop"
  if [ "\$(uname -s)" = "Linux" ]; then
    echo "==> Launching MiniSkydive..."
    exec "\$INSTALL_DIR/MiniSkydive"
  fi
fi

echo "[OK] MiniSkydive extracted cleanly to \$INSTALL_DIR"
exit 0
__MINISKYDIVE_PAYLOAD_BELOW__
EOF

cat "$STAGE/installer_header.sh" "$TAR_PATH" > "$RUN_PATH"
chmod +x "$RUN_PATH"

# Verify `.run` self-extracting installer integrity right now
VERIFY_DIR="$STAGE/verify_extract"
"$RUN_PATH" --target "$VERIFY_DIR" --no-launch
test -x "$VERIFY_DIR/MiniSkydive"
test -f "$VERIFY_DIR/linux/miniskydive_linux.py"
test -f "$VERIFY_DIR/runtime/bootstrap.sh"

RUN_SHA="$(shasum -a 256 "$RUN_PATH" | awk '{print $1}')"
echo "==> Linux standalone .run installer ready: $RUN_PATH ($(du -h "$RUN_PATH" | awk '{print $1}'))"
echo "    SHA-256: $RUN_SHA"
