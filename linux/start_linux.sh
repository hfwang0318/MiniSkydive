#!/usr/bin/env bash
# Start MiniSkydive local brain & native Linux Floating Companion.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT"

if [ -x "$ROOT/MiniSkydive" ] && [ "$(uname -s)" = "Linux" ]; then
  exec "$ROOT/MiniSkydive" "$@"
fi

if [ ! -x "$ROOT/.venv/bin/python" ]; then
  bash "$ROOT/linux/install_linux.sh"
fi

PORT="${SKYDIVE_PORT:-8790}"
export PYTHONUTF8=1 PYTHONIOENCODING=utf-8 PYTHONUNBUFFERED=1

OWNED_FLAG=""
if ! curl -fsS --noproxy '*' "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
  mkdir -p "$ROOT/runs"
  nohup "$ROOT/.venv/bin/python" -m skydive_agent.cli serve \
    --config "$ROOT/config.toml" --target linux --live --host 127.0.0.1 --port "$PORT" \
    >>"$ROOT/runs/brain.log" 2>&1 &
  BRAIN_PID=$!
  READY=0
  for _ in $(seq 1 120); do
    if curl -fsS --noproxy '*' "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
      READY=1
      break
    fi
    sleep 0.25
  done
  if [ "$READY" != "1" ]; then
    kill "$BRAIN_PID" 2>/dev/null || true
    echo "[ERROR] MiniSkydive brain failed to start on 127.0.0.1:${PORT}. Recent log:" >&2
    tail -n 25 "$ROOT/runs/brain.log" >&2 || true
    exit 1
  fi
  OWNED_FLAG="--owns-backend"
fi

exec "$ROOT/.venv/bin/python" "$ROOT/linux/miniskydive_linux.py" \
  --url "ws://127.0.0.1:${PORT}/v1/session" $OWNED_FLAG "$@"
