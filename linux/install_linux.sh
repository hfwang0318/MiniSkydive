#!/usr/bin/env bash
# One-step setup for MiniSkydive on Linux (Ubuntu / Debian / Fedora / Arch).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT"

if [ -f "$ROOT/runtime/bootstrap.sh" ]; then
  exec bash "$ROOT/runtime/bootstrap.sh"
fi

echo "==> Setting up MiniSkydive Linux virtual environment..."
for bin_dir in "$HOME/.local/bin" "${XDG_BIN_HOME:-}" "${UV_INSTALL_DIR:-}"; do
  if [ -n "$bin_dir" ]; then
    export PATH="$bin_dir:$PATH"
  fi
done
HAD_VENV=false
[ -e "$ROOT/.venv" ] && HAD_VENV=true
SYS_PY=""
VENV_READY=false
# Debian can ship venv without ensurepip. Keep a usable interpreter for uv,
# but prefer one which can create a seeded environment on its own.
for PYTHON_BIN in python3.12 python3.11 python3; do
  if ! "$PYTHON_BIN" -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
    continue
  fi
  SYS_PY="${SYS_PY:-$PYTHON_BIN}"
  if "$PYTHON_BIN" -m venv --help >/dev/null 2>&1 \
    && "$PYTHON_BIN" -c 'import ensurepip' >/dev/null 2>&1; then
    SYS_PY="$PYTHON_BIN"
    if "$PYTHON_BIN" -m venv "$ROOT/.venv"; then
      VENV_READY=true
    elif [ "$HAD_VENV" = false ]; then
      rm -rf -- "$ROOT/.venv"
    fi
    break
  fi
done

# Silero VAD ONNX weights, installed WITHOUT the 2 GB PyTorch. Optional: if the download fails the
# brain falls back to its built-in energy VAD, so warn and keep installing instead of aborting.
install_silero_vad() {
  if ! "$@" --no-deps silero-vad; then
    echo "[WARN] silero-vad could not be installed; MiniSkydive will fall back to the built-in energy VAD." >&2
    echo "       Retry later with: $* --no-deps silero-vad" >&2
  fi
}

if [ "$VENV_READY" = true ]; then
  "$ROOT/.venv/bin/python" -m pip install --upgrade pip
  "$ROOT/.venv/bin/python" -m pip install -e "$ROOT" mss
  install_silero_vad "$ROOT/.venv/bin/python" -m pip install
else
  if ! command -v uv >/dev/null 2>&1; then
    curl -LsSf https://astral.sh/uv/install.sh | sh
    hash -r
  fi
  if [ "$HAD_VENV" = false ] || [ ! -x "$ROOT/.venv/bin/python" ]; then
    uv venv --clear --seed --python "${SYS_PY:-3.12}" "$ROOT/.venv"
  else
    uv venv --allow-existing --seed --python "${SYS_PY:-3.12}" "$ROOT/.venv"
  fi
  uv pip install --python "$ROOT/.venv/bin/python" -e "$ROOT" mss
  install_silero_vad uv pip install --python "$ROOT/.venv/bin/python"
fi

if [ -x "$ROOT/.venv/bin/python" ]; then
  echo "[..] Verifying local Silero ONNX VAD..."
  "$ROOT/.venv/bin/python" -c "
from skydive_agent.audio.vad import make_vad
from skydive_agent.config import load_config
cfg = load_config('config.toml')
vad = make_vad(cfg.vad)
print('[OK] Local VAD backend ready:', vad.backend_name)
"
fi

date -Iseconds > "$ROOT/.venv/.miniskydive_linux_ready"
echo "[OK] MiniSkydive Linux environment ready."
