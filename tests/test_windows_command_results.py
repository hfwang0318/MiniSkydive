"""Windows command acknowledgements with an in-memory socket and executor."""
from __future__ import annotations

import asyncio
import json
import queue
import sys
import threading
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import websockets

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from windows import miniskydive_win as win


def test_windows_invalid_command_fails_individually(monkeypatch):
    client = win.MiniSkydiveWindowsClient.__new__(win.MiniSkydiveWindowsClient)
    client.ws_url = "ws://test.invalid/v1/session"
    client.ui_queue, client.stop_flag = queue.Queue(), threading.Event()
    client.screen_w, client.screen_h = 1920, 1080
    client.live_on, client.display_target = False, "auto"
    client._hydrate_saved_settings_to_backend = client._sync_runtime_config_from_backend = Mock()
    execute = AsyncMock(return_value=SimpleNamespace(ok=True, error=None))
    client.executor = SimpleNamespace(execute=execute)
    batch = [
        {"mode": "drive", "cmd_id": "bad", "line": "click bad 360"},
        {"mode": "drive", "cmd_id": "unknown", "line": "unknown_action"},
        {"mode": "drive", "cmd_id": "empty", "line": ""},
        {"mode": "drive", "cmd_id": "overflow", "line": "click 1e999 2"},
        {"mode": "drive", "cmd_id": "empty_keys", "line": "press +"},
        {"mode": "drive", "cmd_id": "end", "line": 'done ""'},
        {"mode": "drive", "cmd_id": "good", "line": 'type "double check"'},
    ]
    results = {}

    class Socket:
        async def __aenter__(self):
            return self

        async def __aexit__(self, *_exc):
            client.stop_flag.set()

        async def send(self, data):
            event = json.loads(data)
            if event["type"] == "computer.command.results":
                results.update((item["cmd_id"], item) for item in event["data"]["results"])

        async def __aiter__(self):
            yield json.dumps({"type": "computer.commands", "data": {"cmds": batch}})

    monkeypatch.setattr(websockets, "connect", lambda *a, **kw: Socket())
    monkeypatch.setitem(sys.modules, "sounddevice", None)
    monkeypatch.setattr(win, "_ensure_loopback_no_proxy", lambda: None)
    asyncio.run(asyncio.wait_for(client._network_main(), timeout=3))
    calls = execute.await_args_list
    assert [c.args[0].verb for c in calls] == ["type"]
    assert calls[0].args[0].args["text"] == "double check"
    assert results["good"]["ok"]
    assert results["end"]["ok"]
    for cid in ("bad", "unknown", "empty", "overflow", "empty_keys"):
        assert not results[cid]["ok"]
        assert results[cid]["error"] == "unsupported_command"
        assert results[cid]["exec_ms"] >= 0
