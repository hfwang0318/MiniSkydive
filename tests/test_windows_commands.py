"""Exercise the Windows session loop without opening a desktop, audio device or socket."""
from __future__ import annotations

import asyncio
import json
import queue
import sys
import threading
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest
import websockets

from skydive_agent.actions import windows_executor as executor
from skydive_agent.actions.parser import parse_action_line
from skydive_agent.types import ScreenFrame

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from windows import miniskydive_win as win


def _session(monkeypatch, events):
    client = win.MiniSkydiveWindowsClient.__new__(win.MiniSkydiveWindowsClient)
    client.ws_url = "ws://test.invalid/v1/session"
    client.ui_queue, client.stop_flag = queue.Queue(), threading.Event()
    client.screen_w, client.screen_h = 1920, 1080
    client.live_on, client.display_target = False, "auto"
    client.max_edge, client.jpeg_quality = 1280, 58
    client._hydrate_saved_settings_to_backend = client._sync_runtime_config_from_backend = Mock()
    execute = AsyncMock(return_value=SimpleNamespace(ok=True, error=None))
    client.executor = SimpleNamespace(execute=execute)
    primary = ScreenFrame(b"main", 1280, 720, display_id="1", display_bounds=(0, 0, 1920, 1080))
    secondary = ScreenFrame(b"left", 1024, 768, display_id="2", display_bounds=(-1600, 0, 1600, 1200))
    captures = iter([primary, secondary])
    sent = []

    class Socket:
        async def __aenter__(self):
            return self

        async def __aexit__(self, *_exc):
            client.stop_flag.set()

        async def send(self, data):
            if isinstance(data, str):
                sent.append(json.loads(data))

        async def __aiter__(self):
            for kind, data in events:
                for item in data.get("cmds", []):
                    item.setdefault("mode", "drive")
                yield json.dumps({"type": kind, "data": data})

    monkeypatch.setattr(websockets, "connect", lambda *a, **kw: Socket())
    monkeypatch.setitem(sys.modules, "sounddevice", None)
    monkeypatch.setattr(win, "_ensure_loopback_no_proxy", lambda: None)
    monkeypatch.setattr(win, "capture_windows_screen", lambda **kw: next(captures, secondary))
    asyncio.run(asyncio.wait_for(client._network_main(), timeout=3))
    results = {r["cmd_id"]: r for m in sent if m["type"] == "computer.command.results"
               for r in m["data"]["results"]}
    return execute.await_args_list, results, sent, list(client.ui_queue.queue)


def test_windows_pointer_commands_use_their_own_published_frame(monkeypatch):
    calls, results, _, ui = _session(monkeypatch, [
        ("media.frame.request", {"request_id": "first"}),
        ("media.frame.request", {"request_id": "second"}),
        ("computer.commands", {"frame_seq": 1, "cmds": [
            {"cmd_id": "first", "line": "click 640 360", "target": {"display": 1, "x": 640, "y": 360}},
            {"cmd_id": "second", "line": "double 1023 767", "frame_seq": 2,
             "target": {"display": 2, "x": 1023, "y": 767}},
        ]}),
    ])
    assert [c.args[1].seq for c in calls] == [1, 2]
    assert [c.args[0].verb for c in calls] == ["click", "double_click"]
    points = []
    for call in calls:
        cmd, frame = call.args
        points.append(executor.map_windows_coords(cmd.args["x"], cmd.args["y"], frame=frame,
                                                  primary_bounds=frame.display_bounds))
    assert points == [(960, 540), (-1, 1199)]
    assert [data for event, data in ui if event == "ripple"] == [(960, 540), (1599, 1199)]
    assert results["first"]["ok"] and results["second"]["ok"]


def test_windows_rejects_unmatched_frames_without_replaying_input(monkeypatch):
    calls, results, sent, ui = _session(monkeypatch, [
        ("media.frame.request", {"request_id": "first"}),
        ("computer.commands", {"cmds": [
            {"cmd_id": "wrong", "line": "click 10 20", "frame_seq": 1, "target": {"display": 2}},
            {"cmd_id": "missing", "line": "drag 10 20 30 40", "frame_seq": 999},
        ]}),
        ("display.target.updated", {"display_target": "2"}),
        ("computer.commands", {"cmds": [
            {"cmd_id": "old", "line": "scroll 4 4 0 1", "frame_seq": 1},
            {"cmd_id": "text", "line": 'type "ok"'},
        ]}),
    ])
    assert [c.args[0].verb for c in calls] == ["type"]
    assert results["text"]["ok"]
    for cid in ("wrong", "missing", "old"):
        assert not results[cid]["ok"]
        assert results[cid]["error"] in ("stale_frame", "display_mismatch")
    assert not any(event in ("cursor", "ripple") for event, _ in ui)
    assert any(m["type"] == "media.frame.meta" for m in sent)


def test_frame_mappings_bound_memory_and_invalidate_in_flight_captures():
    async def check():
        socket = SimpleNamespace(send=AsyncMock())
        frames = win._FramePublisher(socket, 0)
        frame = ScreenFrame(b"large image", 1280, 720, display_id="1", display_bounds=(0, 0, 1920, 1080))
        for _ in range(33):
            await frames.publish(frame, "media.frame.meta")
        assert frames.lookup(1) is None
        assert frames.lookup(2).jpeg_bytes == b""
        assert frames.latest.seq == 33
        generation = frames.select_target("auto")
        assert frames.lookup(33) is frames.latest
        frames.select_target("2")
        frames.select_target("auto")
        assert frames.latest is None and frames.lookup(33) is None
        assert not await frames.publish(frame, "media.frame.meta", generation=generation)
        assert socket.send.await_count == 66
        await frames.publish(frame, "media.frame.meta")
        assert frames.latest.seq == 34

    asyncio.run(check())


def test_windows_executor_rejects_changed_monitor_bounds_before_moving(monkeypatch):
    monkeypatch.setattr(executor, "enable_windows_dpi_awareness", lambda: None)
    monkeypatch.setattr(executor, "get_windows_virtual_bounds", lambda: (0, 0, 3520, 1200))
    monkeypatch.setattr(executor, "list_windows_displays", lambda: [
        {"id": "2", "left": 1920, "top": 0, "width": 1600, "height": 1200},
    ])
    frame = ScreenFrame(b"", 1024, 768, display_id="2", display_bounds=(-1600, 0, 1600, 1200))
    desktop = executor.WindowsExecutor(coord_space="pixel")
    move = Mock()
    monkeypatch.setattr(desktop, "_move_abs", move)
    with pytest.raises(RuntimeError, match="display_mismatch"):
        desktop._exec_win32_sync(parse_action_line("move 50 50"), frame)
    move.assert_not_called()
