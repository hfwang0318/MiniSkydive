"""Probe or start a local MiniSkydive brain for windows/start_windows.bat."""
from __future__ import annotations

import argparse
import http.client
import json
import math
import os
import subprocess
import sys
import time
from collections import deque
from pathlib import Path

DEFAULT_PORT = 8790
DEFAULT_WAIT = 90.0
POLL_INTERVAL = 0.25
REUSE_RUNNING = 3
_MAX_HEALTH_BYTES = 1024 * 1024  # Includes the current goal and latest reflection.


def _valid_port(port: int) -> bool:
    return isinstance(port, int) and 1 <= port <= 65535


def _read_health(port: int, timeout: float) -> dict | None:
    """Use a direct loopback connection, with no proxy or redirect handling."""
    if not _valid_port(port):
        return None
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=max(0.05, float(timeout)))
    try:
        conn.request("GET", "/health")
        resp = conn.getresponse()
        if resp.status != 200:
            return None
        body = resp.read(_MAX_HEALTH_BYTES + 1)
        if len(body) > _MAX_HEALTH_BYTES:
            return None
        data = json.loads(body.decode("utf-8"))
        if (isinstance(data, dict) and isinstance(data.get("state"), str)
                and isinstance(data.get("active_sessions"), int)):
            return data
        return None
    except (OSError, http.client.HTTPException, ValueError, RecursionError):
        return None
    finally:
        conn.close()


def check_health(port: int, timeout: float = 1.0) -> bool:
    return _read_health(port, timeout) is not None


def _wait_for_health(port: int, wait: float, proc: subprocess.Popen | None) -> dict | None:
    """Poll until ready, the child exits, or the startup deadline passes."""
    if not _valid_port(port) or not math.isfinite(wait) or wait < 0:
        return None
    deadline = time.monotonic() + wait
    while True:
        if proc is not None and proc.poll() is not None:
            return None
        remaining = deadline - time.monotonic()
        if wait and remaining <= 0:
            return None
        timeout = max(0.05, min(1.0, remaining)) if wait else 1.0
        data = _read_health(port, timeout=timeout)
        if data is not None:
            return data
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return None
        time.sleep(min(POLL_INTERVAL, remaining))


def wait_for_brain(port: int, wait: float = DEFAULT_WAIT, *, proc: subprocess.Popen | None = None) -> bool:
    data = _wait_for_health(port, wait, proc)
    return data is not None and (proc is None or proc.poll() is None)


def _spawn(args: argparse.Namespace) -> int:
    cmd = [sys.executable, "-m", "skydive_agent.cli", "serve", "--config", args.config,
           "--target", "windows", "--live", "--host", "127.0.0.1", "--port", str(args.port)]
    flags = 0
    if sys.platform == "win32":
        flags = subprocess.CREATE_NO_WINDOW | subprocess.CREATE_NEW_PROCESS_GROUP
    args.log.parent.mkdir(parents=True, exist_ok=True)
    with args.log.open("w", encoding="utf-8") as log:
        proc = subprocess.Popen(
            cmd, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT,
            creationflags=flags, start_new_session=sys.platform != "win32",
            env={**os.environ, "PYTHONIOENCODING": "utf-8", "PYTHONUNBUFFERED": "1"},
        )
    result = 1
    try:
        data = _wait_for_health(args.port, args.wait, proc)
        pid = data.get("pid") if data is not None else None
        if type(pid) is int and pid != proc.pid:
            result = REUSE_RUNNING
        elif proc.poll() is not None:
            # A competing launcher may have bound the port before our first poll.
            if check_health(args.port, timeout=0.25):
                result = REUSE_RUNNING
        elif data is not None:
            # Older brains omit pid. A live child remains the legacy fallback.
            result = 0
        return result
    finally:
        if result != 0:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
            if result != REUSE_RUNNING:
                with args.log.open(encoding="utf-8", errors="replace") as log:
                    sys.stderr.writelines(deque(log, maxlen=25))


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--port", type=int, default=DEFAULT_PORT)
    ap.add_argument("--wait", type=float, help="Seconds to poll (0 = single check, default 90 for --spawn).")
    ap.add_argument("--spawn", action="store_true")
    ap.add_argument("--log", type=Path, default=Path("runs/brain.log"))
    ap.add_argument("--config", default="config.toml")
    args = ap.parse_args(argv)
    if args.wait is None:
        args.wait = DEFAULT_WAIT if args.spawn else 0.0
    if not _valid_port(args.port) or not math.isfinite(args.wait) or args.wait < 0:
        print("Expected port 1..65535 and a finite, non-negative wait.", file=sys.stderr)
        return 2
    try:
        if args.spawn:
            return _spawn(args)
        return 0 if wait_for_brain(args.port, args.wait) else 1
    except OSError as exc:
        print(f"Brain startup failed: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
