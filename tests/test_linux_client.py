from __future__ import annotations


# === test_linux_realtime_virtual_cursor.py ===
"""Comprehensive tests for:
1) Linux executor, Linux Floating Companion UI, and device target routing
2) OpenAI Realtime WebSocket API (`/v1/realtime`) full-duplex voice, vision & multi-step GUI loop
3) Google Gemini Live WebSocket API (`BidiGenerateContent`) full-duplex audio, video & multi-step GUI loop
4) Virtual Agent Cursor (`cursor.move`) capability negotiation, toggle, and desktop glide/expiry
"""
import asyncio
import base64
import ctypes
import io
import json
import os
import select
import shutil
import socket
import subprocess
import sys
import threading
import time
from contextlib import ExitStack
from pathlib import Path
from typing import Any
from unittest.mock import patch

import numpy as np
import pytest
from PIL import Image
from starlette.testclient import TestClient

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from linux.miniskydive_linux import MiniSkydiveLinuxClient, _HeadlessLinuxTkStub
from skydive_agent.actions.esc_monitor import GlobalEscMonitor
from skydive_agent.actions.executor import make_platform_executor, normalize_device_target
from skydive_agent.actions.linux_executor import LinuxExecutor, coords_to_linux_screen, normalize_linux_keys
from skydive_agent.actions.parser import parse_action_line
from skydive_agent.agent.runtime import SkyDiveRuntime
from skydive_agent.api.server import create_app
from skydive_agent.api.skydive_session import MEDIA_HEADER
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AppConfig, LLMConfig
from skydive_agent.context.history_store import HistoryStore
from skydive_agent.llm.client import LLMCallResult, UnifiedDualModeLLM
from skydive_agent.llm.realtime_bridge import build_realtime_endpoint, resolve_realtime_provider, resolve_ws_proxy
from skydive_agent.types import ScreenFrame
from windows.miniskydive_win import MiniSkydiveWindowsClient, _HeadlessTkStub


def _make_jpeg(w: int = 800, h: int = 500, color: tuple[int, int, int] = (24, 36, 52)) -> bytes:
    buf = io.BytesIO()
    Image.new("RGB", (w, h), color).save(buf, format="JPEG", quality=60)
    return buf.getvalue()


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


# ---------------------------------------------------------------------------
# 1. Linux Executor + Linux Companion UI tests
# ---------------------------------------------------------------------------
@pytest.mark.skipif(not sys.platform.startswith("linux"), reason="Linux sessions")
def test_linux_esc_unavailable(monkeypatch):
    async def check():
        monitor = GlobalEscMonitor(asyncio.get_running_loop(), lambda _: pytest.fail("unexpected Esc"))
        monkeypatch.delenv("DISPLAY", raising=False)
        monkeypatch.delenv("WAYLAND_DISPLAY", raising=False)
        monkeypatch.setenv("XDG_SESSION_TYPE", "x11")
        assert not monitor.start()
        monkeypatch.setenv("DISPLAY", ":12345")
        monkeypatch.setenv("XDG_SESSION_TYPE", "wayland")
        with patch("ctypes.CDLL") as load, patch("skydive_agent.actions.evdev_esc._open_keyboards", return_value=[]):
            assert not monitor.start()
            load.assert_not_called()
        monkeypatch.setenv("XDG_SESSION_TYPE", "x11")
        with patch("ctypes.CDLL", side_effect=OSError("library unavailable")):
            assert not monitor.start()
        monitor.stop()

    asyncio.run(check())


@pytest.mark.skipif(not sys.platform.startswith("linux") or not shutil.which("Xvfb"), reason="requires Xvfb")
def test_linux_global_esc(monkeypatch):
    """Never inject into the developer's display. Use Xvfb's two distinct keyboard sources."""
    try:
        xi = ctypes.CDLL("libXi.so.6")
        xtst = ctypes.CDLL("libXtst.so.6")
    except OSError as exc:
        pytest.skip(str(exc))

    async def check():
        from skydive_agent.actions.x11_esc import _keyboards

        events = asyncio.Queue()
        monitor = GlobalEscMonitor(asyncio.get_running_loop(), events.put_nowait)
        with ExitStack() as stack:
            assert monitor.start()
            stack.callback(monitor.stop)
            assert not monitor.start()

            x = ctypes.CDLL("libX11.so.6")
            x.XOpenDisplay.restype = xi.XOpenDevice.restype = ctypes.c_void_p
            x.XKeysymToKeycode.restype = ctypes.c_ubyte
            display = ctypes.c_void_p(x.XOpenDisplay(None))
            assert display
            stack.callback(x.XCloseDisplay, display)
            keyboard = next(k for k, name in _keyboards(xi, display).items() if name == b"Xvfb keyboard")
            device = ctypes.c_void_p(xi.XOpenDevice(display, keyboard))
            assert device
            stack.callback(xi.XCloseDevice, display, device)
            key = x.XKeysymToKeycode(display, ctypes.c_ulong(0xFF1B))
            assert key

            def send(*states):
                for down in states:
                    assert xtst.XTestFakeDeviceKeyEvent(display, device, key, down, None, 0, 0)
                x.XSync(display, 0)

            # Use the companion's real injection path, then immediately press
            # Escape twice on the ordinary keyboard. No suppression timeout.
            LinuxExecutor()._press_keys_sync(["esc"])
            send(1, 0, 1)
            assert await asyncio.wait_for(events.get(), 2) is False
            assert await asyncio.wait_for(events.get(), 2) is True
            await asyncio.sleep(0.85)  # Hold past auto-repeat and the double-Esc interval.
            assert events.empty()
            send(0, 1, 0)
            assert await asyncio.wait_for(events.get(), 2) is False
            assert events.empty()
            monitor.stop()
            send(1, 0)
            await asyncio.sleep(0.05)
            assert events.empty()
            assert monitor.start()
            send(1, 0)
            assert await asyncio.wait_for(events.get(), 2) is False

    cmd = ["Xvfb", "-displayfd", "1", "-nolisten", "tcp", "-noreset"]
    with subprocess.Popen(cmd, stdout=subprocess.PIPE) as server:
        try:
            assert server.stdout is not None
            assert select.select([server.stdout], [], [], 5)[0]
            number = server.stdout.readline().strip().decode("ascii")
            assert number.isdigit()
            monkeypatch.setenv("DISPLAY", ":" + number)
            monkeypatch.setenv("XDG_SESSION_TYPE", "x11")
            monkeypatch.delenv("WAYLAND_DISPLAY", raising=False)
            asyncio.run(check())
        finally:
            server.terminate()


@pytest.mark.skipif(not sys.platform.startswith("linux"), reason="Linux sessions")
def test_linux_esc_stays_off_without_io_exit_handler(monkeypatch):
    """libX11 < 1.7 cannot stop Xlib from calling exit() when the connection breaks."""
    from unittest.mock import MagicMock

    async def check():
        monkeypatch.setenv("DISPLAY", ":12345")
        monkeypatch.setenv("XDG_SESSION_TYPE", "x11")
        monkeypatch.delenv("WAYLAND_DISPLAY", raising=False)
        old_libx11 = MagicMock()
        del old_libx11.XSetIOErrorExitHandler
        with patch("ctypes.CDLL", return_value=old_libx11):
            monitor = GlobalEscMonitor(asyncio.get_running_loop(), lambda _: pytest.fail("unexpected Esc"))
            assert not monitor.start()
        old_libx11.XOpenDisplay.assert_not_called()

    asyncio.run(check())


_X_LOSS_CHILD = r"""
import asyncio, ctypes, sys
from skydive_agent.actions.esc_monitor import GlobalEscMonitor

async def main():
    monitor = GlobalEscMonitor(asyncio.get_running_loop(), lambda _double: None)
    assert monitor.start()
    x = ctypes.CDLL("libX11.so.6")
    x.XOpenDisplay.restype = ctypes.c_void_p
    other = ctypes.c_void_p(x.XOpenDisplay(None))
    assert other
    print("ready", flush=True)
    await asyncio.get_running_loop().run_in_executor(None, sys.stdin.readline)
    await asyncio.sleep(1.0)  # The reader sees EOF and the monitor drains the dead connection.
    print("alive", monitor._x11._fd is None, flush=True)
    monitor.stop()
    print("stopped", flush=True)
    x.XSync(other, 0)  # Any other connection still gets Xlib's own fatal-error handling.
    print("unreachable", flush=True)

asyncio.run(main())
"""


@pytest.mark.skipif(not sys.platform.startswith("linux") or not shutil.which("Xvfb"), reason="requires Xvfb")
def test_linux_global_esc_survives_x_server_loss(monkeypatch):
    """A broken monitor connection turns the shortcut off instead of exiting the brain."""
    try:
        ctypes.CDLL("libXi.so.6")
    except OSError as exc:
        pytest.skip(str(exc))
    if not hasattr(ctypes.CDLL("libX11.so.6"), "XSetIOErrorExitHandler"):
        pytest.skip("libX11 < 1.7")

    cmd = ["Xvfb", "-displayfd", "1", "-nolisten", "tcp", "-noreset"]
    with subprocess.Popen(cmd, stdout=subprocess.PIPE) as server:
        try:
            assert server.stdout is not None
            assert select.select([server.stdout], [], [], 5)[0]
            number = server.stdout.readline().strip().decode("ascii")
            assert number.isdigit()
            env = {k: v for k, v in os.environ.items() if k != "WAYLAND_DISPLAY"}
            env.update(DISPLAY=":" + number, XDG_SESSION_TYPE="x11", PYTHONPATH=os.pathsep.join(sys.path))
            child = subprocess.Popen(
                [sys.executable, "-c", _X_LOSS_CHILD], env=env, text=True,
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            )
            try:
                assert child.stdout is not None and child.stdin is not None
                assert child.stdout.readline().strip() == "ready"
                server.kill()
                server.wait(5)
                child.stdin.write("go\n")
                child.stdin.flush()
                out, err = child.communicate(timeout=20)
            finally:
                if child.poll() is None:
                    child.kill()
            assert "alive True" in out and "stopped" in out, (out, err)
            assert "X11 connection lost" in out
            assert "unreachable" not in out and child.returncode == 1 and "XIO" in err, (out, err, child.returncode)
        finally:
            if server.poll() is None:
                server.terminate()


def test_linux_target_executor_verbs_and_companion_ui(monkeypatch):
    assert normalize_device_target("linux") == "linux"
    assert normalize_device_target("auto", platform_override="linux") == "linux"
    ex = make_platform_executor(target="linux", dry_run=False, coord_space="pixel")
    assert isinstance(ex, LinuxExecutor)

    # Key normalization (`cmd+c` -> `ctrl+c`, `enter` -> `Return`)
    assert normalize_linux_keys(["cmd", "c"]) == ["ctrl", "c"]
    assert normalize_linux_keys(["shift", "enter"]) == ["shift", "Return"]

    # Pixel & normalized coordinate mapping
    frame = ScreenFrame(jpeg_bytes=b"x", width=1000, height=500, seq=1)
    assert coords_to_linux_screen(500, 250, frame=frame, bounds=(0, 0, 2000, 1000), coord_space="pixel") == (1000, 500)

    recorded_cmds: list[tuple[list[str], bytes | None]] = []

    def _fake_runner(argv: list[str], stdin_bytes: bytes | None) -> subprocess.CompletedProcess[bytes]:
        recorded_cmds.append((argv, stdin_bytes))
        return subprocess.CompletedProcess(argv, 0, b"", b"")

    monkeypatch.setenv("XDG_SESSION_TYPE", "x11")
    lex = LinuxExecutor(
        coord_space="pixel",
        bounds_provider=lambda: (0, 0, 1920, 1080),
        runner=_fake_runner,
    )

    async def _run_all() -> None:
        for line in (
            "click 500 250 left",
            "double_click 200 100",
            "right_click 300 150",
            "drag 100 100 400 300",
            "scroll 500 250 0 -3",
            'type "Hello Linux 中文"',
            "press cmd+l",
            'open_app "浏览器"',
            'open_url "https://example.com"',
            "stroke 100 100 200 150 300 120",
        ):
            cmd = parse_action_line(line)
            assert cmd is not None
            res = await lex.execute(cmd, frame)
            assert res.ok is True, f"LinuxExecutor failed on {line}: {res.error}"

    asyncio.run(_run_all())

    flat_argvs = [" ".join(a) for a, _ in recorded_cmds]
    assert any("xdotool mousemove 960 540 click 1" in s for s in flat_argvs)
    assert any("click --repeat 2" in s for s in flat_argvs)
    assert any("click 3" in s for s in flat_argvs)
    assert any("click --repeat 3 --delay 55 4" in s for s in flat_argvs)  # X11 wheel up (3 ticks)
    assert any("xclip -selection clipboard" in s for s in flat_argvs)
    assert any("xdotool key --clearmodifiers ctrl+l" in s for s in flat_argvs)
    assert any("google-chrome" in s for s in flat_argvs)
    assert any("xdg-open https://example.com" in s for s in flat_argvs)

    # Linux Companion UI state sync + Virtual Agent Cursor glide & auto-hide
    lc = MiniSkydiveLinuxClient(
        "ws://127.0.0.1:8790/v1/session",
        tk_module=_HeadlessLinuxTkStub,
        owns_backend=False,
        virtual_cursor=True,
    )
    lc.ui_queue.put(("cursor", (640, 360, "click")))
    lc._ui_tick()
    assert lc._cursor_visible is True
    assert lc.cursor_lbl.get() == "↖ AI ●"

    # Expire cursor -> withdraws cleanly
    lc._cursor_expiry = time.monotonic() - 0.1
    lc._ui_tick()
    assert lc._cursor_visible is False
    assert lc.cursor_win.config_kwargs.get("visible") is False

    # Server `live.state(on=False)` syncs Linux bar to Mic OFF / PAUSED
    lc.ui_queue.put(("live_state", {"on": False, "status_hint": "Paused"}))
    lc._ui_tick()
    assert lc.live_on is False
    assert lc.mic_btn.get() == "○ Mic OFF"
    assert lc.state_lbl.get() == "PAUSED"
    lc._quit_app()


# ---------------------------------------------------------------------------
# 2. HTTP OpenAI & Gemini Official Endpoint Compatibility + Dialect Detection
# ---------------------------------------------------------------------------
def test_realtime_provider_detection_and_official_http_payload_cleanliness(monkeypatch):
    import urllib.request

    assert resolve_realtime_provider(LLMConfig(dialect="deepseek", model="deepseek-v4")) is None
    assert resolve_realtime_provider(LLMConfig(dialect="openai_realtime", model="gpt-4o-realtime-preview")) == "openai_realtime"
    assert resolve_realtime_provider(LLMConfig(dialect="deepseek", model="gpt-4o-realtime-preview")) == "openai_realtime"
    assert resolve_realtime_provider(LLMConfig(dialect="gemini_live", model="gemini-2.0-flash-exp")) == "gemini_live"
    assert resolve_realtime_provider(LLMConfig(dialect="deepseek", model="gemini-4-live")) == "gemini_live"

    # Leftover local default URL `http://127.0.0.1:8000/v1` + `your-vision-model` must auto-upgrade on Windows!
    oai_def_url, _ = build_realtime_endpoint(
        LLMConfig(dialect="openai_realtime", base_url="http://127.0.0.1:8000/v1", model="your-vision-model", api_key_value="sk-w"),
        "openai_realtime",
    )
    assert oai_def_url == "wss://api.openai.com/v1/realtime?model=gpt-4o-realtime-preview"

    # Clash / v2rayN Windows System Proxy returns BOTH `socks` and `https`/`http` -> MUST pick HTTP CONNECT (`http://...`)
    # instead of `socks5h://` so Windows never crashes without `python-socks`!
    monkeypatch.setattr(
        urllib.request,
        "getproxies",
        lambda: {"http": "http://127.0.0.1:7890", "https": "http://127.0.0.1:7890", "socks": "http://127.0.0.1:7890"},
    )
    monkeypatch.setattr(urllib.request, "proxy_bypass", lambda _h: False)
    assert resolve_ws_proxy("wss://api.openai.com/v1/realtime") == "http://127.0.0.1:7890"
    assert resolve_ws_proxy("ws://127.0.0.1:8790/v1/session") is None

    oai_url, oai_hdr = build_realtime_endpoint(
        LLMConfig(dialect="openai_realtime", base_url="https://api.openai.com/v1", model="gpt-4o-realtime-preview", api_key_value="sk-test123"),
        "openai_realtime",
    )
    assert oai_url == "wss://api.openai.com/v1/realtime?model=gpt-4o-realtime-preview"
    assert oai_hdr["OpenAI-Beta"] == "realtime=v1"
    assert oai_hdr["Authorization"] == "Bearer sk-test123"

    gem_url, gem_hdr = build_realtime_endpoint(
        LLMConfig(dialect="gemini_live", base_url="", model="gemini-4-live", api_key_value="AIzaSyTest"),
        "gemini_live",
    )
    assert "BidiGenerateContent" in gem_url and "key=AIzaSyTest" in gem_url
    assert gem_hdr["x-goog-api-key"] == "AIzaSyTest"

    # Official HTTP OpenAI / Gemini endpoints must NOT receive vLLM-only `chat_template_kwargs`
    c_oai = UnifiedDualModeLLM(LLMConfig(dialect="openai", base_url="https://api.openai.com/v1", model="gpt-4.1"))
    assert "chat_template_kwargs" not in c_oai.build_fast_action_payload([{"role": "user", "content": "hi"}])
    asyncio.run(c_oai.aclose())

    c_ds = UnifiedDualModeLLM(LLMConfig(dialect="deepseek", base_url="http://127.0.0.1:8000/v1", model="ds"))
    assert "chat_template_kwargs" in c_ds.build_fast_action_payload([{"role": "user", "content": "hi"}])
    assert "x-opencode-session" not in c_ds._headers()
    asyncio.run(c_ds.aclose())

    # OpenCode Go (`opencode.ai` or `oc_sk_...` key) auto-injects `x-opencode-session` and omits `chat_template_kwargs`
    c_oc = UnifiedDualModeLLM(
        LLMConfig(base_url="https://opencode.ai/inference/go/v1", model="kimi-k2.5", api_key_value="oc_sk_demo123"),
        session_id="sess42",
    )
    oc_h = c_oc._headers()
    assert oc_h["x-opencode-session"] == "ses_sess42"
    assert oc_h["Authorization"] == "Bearer oc_sk_demo123"
    assert "chat_template_kwargs" not in c_oc.build_fast_action_payload([{"role": "user", "content": "hi"}])
    asyncio.run(c_oc.aclose())


# ---------------------------------------------------------------------------
# 3. OpenAI Realtime WebSocket API End-to-End (Voice + Vision + 2-Step GUI)
# ---------------------------------------------------------------------------
def test_openai_realtime_websocket_bridge_voice_and_multistep_gui(tmp_path):
    import websockets

    rt_port = _free_port()
    received_events: list[dict[str, Any]] = []
    response_turn = {"n": 0}
    server_loop_holder: dict[str, Any] = {}
    stop_srv_evt = threading.Event()

    async def _mock_openai_realtime_handler(ws: Any) -> None:
        async for raw in ws:
            ev = json.loads(raw)
            received_events.append(ev)
            etype = ev.get("type")
            if etype == "session.update":
                await ws.send(json.dumps({"type": "session.updated", "session": ev.get("session")}))
            elif etype == "input_audio_buffer.append":
                # Simulate Server VAD speech detection + voice transcription + reply on first audio packet!
                if not any(x.get("type") == "_voice_handled" for x in received_events):
                    received_events.append({"type": "_voice_handled"})
                    await ws.send(json.dumps({"type": "input_audio_buffer.speech_started"}))
                    await ws.send(json.dumps({"type": "input_audio_buffer.speech_stopped"}))
                    await ws.send(
                        json.dumps(
                            {
                                "type": "conversation.item.input_audio_transcription.completed",
                                "transcript": "语音测试你好",
                            }
                        )
                    )
                    await ws.send(json.dumps({"type": "response.text.delta", "delta": 'say "你好，OpenAI Realtime 已连接"\n'}))
                    await ws.send(json.dumps({"type": "response.text.delta", "delta": 'done "greeted"\n'}))
                    await ws.send(json.dumps({"type": "response.done"}))
            elif etype == "response.create":
                response_turn["n"] += 1
                if response_turn["n"] == 1:
                    # Step 1: emit normalized 0..1000 click (500, 500 -> 400, 250 on 800x500 frame!) without `done`
                    await ws.send(json.dumps({"type": "response.text.delta", "delta": "click 500 500 left\n"}))
                    await ws.send(json.dumps({"type": "response.done"}))
                else:
                    # Step 2 (after receiving post-action fresh_frame!): verify & finish
                    await ws.send(json.dumps({"type": "response.text.delta", "delta": 'say "已完成点击确认"\ndone "clicked"\n'}))
                    await ws.send(json.dumps({"type": "response.done"}))

    def _run_mock_rt_server() -> None:
        async def _serve() -> None:
            server_loop_holder["ready"] = True
            async with websockets.serve(_mock_openai_realtime_handler, "127.0.0.1", rt_port):
                while not stop_srv_evt.is_set():
                    await asyncio.sleep(0.05)

        asyncio.run(_serve())

    t_srv = threading.Thread(target=_run_mock_rt_server, daemon=True)
    t_srv.start()
    while "ready" not in server_loop_holder:
        time.sleep(0.02)

    try:
        cfg = AppConfig()
        cfg.context.runs_dir = str(tmp_path)
        cfg.llm.dialect = "openai_realtime"
        cfg.llm.base_url = f"ws://127.0.0.1:{rt_port}/v1/realtime"
        cfg.llm.model = "gpt-4o-realtime-preview"
        cfg.llm.api_key_value = "sk-local-realtime-test"

        rt = SkyDiveRuntime(cfg, asr=MockASR("unused"), history=HistoryStore(tmp_path, session_id="rt-oai"))
        app = create_app(runtime=rt)

        with TestClient(app) as client:
            with client.websocket_connect("/v1/session") as ws:
                ws.send_json(
                    {
                        "type": "session.create",
                        "data": {
                            "mode": "drive",
                            "capabilities": ["fresh_frame", "virtual_cursor"],
                            "displays": [{"id": 1, "width_pt": 800, "height_pt": 500, "scale": 1.0, "origin": [0, 0]}],
                        },
                    }
                )
                _ = ws.receive_json()
                _ = ws.receive_json()
                ws.send_bytes(MEDIA_HEADER.pack(1, 0.05, 1) + _make_jpeg(800, 500))

                # (A) Send live 24kHz PCM audio -> routed directly to OpenAI Realtime WS!
                pcm24k = np.zeros(2400, dtype=np.int16).tobytes()
                ws.send_bytes(MEDIA_HEADER.pack(2, 0.10, 1) + pcm24k)

                saw_voice_transcript = False
                saw_voice_reply = False
                for _ in range(30):
                    ev = ws.receive_json()
                    if ev["type"] == "live.transcript" and ev["data"]["text"] == "语音测试你好":
                        saw_voice_transcript = True
                    elif ev["type"] == "say" and "OpenAI Realtime 已连接" in ev["data"]["text"]:
                        saw_voice_reply = True
                    elif ev["type"] == "task.outcome" and ev["data"]["outcome"] == "completed" and saw_voice_reply:
                        break
                assert saw_voice_transcript and saw_voice_reply

                # (B) Multi-step closed-loop GUI task over OpenAI Realtime + Virtual Agent Cursor!
                ws.send_json({"type": "input.text.append", "data": {"text": "Click center button"}})
                executed_lines: list[str] = []
                cursor_moves: list[dict[str, Any]] = []
                saw_fresh_pull = False
                saw_final_say = False
                for _ in range(45):
                    ev = ws.receive_json()
                    if ev["type"] == "cursor.move":
                        cursor_moves.append(ev["data"])
                    elif ev["type"] == "computer.commands":
                        for c in ev["data"]["cmds"]:
                            executed_lines.append(c["line"])
                            ws.send_json(
                                {
                                    "type": "computer.command.results",
                                    "data": {"results": [{"cmd_id": c["cmd_id"], "ok": True, "exec_ms": 9.5}]},
                                }
                            )
                    elif ev["type"] == "media.frame.request":
                        saw_fresh_pull = True
                        ws.send_bytes(MEDIA_HEADER.pack(1, 0.4, 2) + _make_jpeg(800, 500, (80, 120, 160)))
                        ws.send_json({"type": "media.frame.result", "data": {"request_id": ev["data"]["request_id"], "ok": True, "seq": 2}})
                    elif ev["type"] == "say" and "已完成点击确认" in ev["data"]["text"]:
                        saw_final_say = True
                    elif ev["type"] == "task.outcome" and ev["data"]["outcome"] == "completed" and saw_final_say:
                        break

                assert executed_lines == ["click 400 250", 'done "clicked"']
                assert saw_fresh_pull is True
                assert saw_final_say is True
                assert len(cursor_moves) >= 1
                assert abs(cursor_moves[0]["nx"] - 0.5) < 0.01 and abs(cursor_moves[0]["ny"] - 0.5) < 0.01
    finally:
        stop_srv_evt.set()
        t_srv.join(timeout=2.0)


# ---------------------------------------------------------------------------
# 4. Google Gemini Live (`BidiGenerateContent`) End-to-End (Audio/Video/GUI)
# ---------------------------------------------------------------------------
def test_gemini_live_websocket_bridge_bidi_audio_video_and_gui(tmp_path):
    import websockets

    gem_port = _free_port()
    gem_received: list[dict[str, Any]] = []
    client_turns = {"n": 0}
    ready_holder: dict[str, bool] = {}
    stop_evt = threading.Event()

    async def _mock_gemini_live_handler(ws: Any) -> None:
        async for raw in ws:
            ev = json.loads(raw)
            gem_received.append(ev)
            if "setup" in ev:
                await ws.send(json.dumps({"setupComplete": {}}))
                await ws.send(
                    json.dumps(
                        {
                            "sessionResumptionUpdate": {
                                "newHandle": "gem_resume_token_001",
                                "resumable": True,
                            }
                        }
                    )
                )
            elif "clientContent" in ev:
                client_turns["n"] += 1
                if client_turns["n"] == 1:
                    await ws.send(
                        json.dumps(
                            {
                                "serverContent": {
                                    "modelTurn": {"parts": [{"text": "click 250 500 left\n"}]},
                                    "turnComplete": True,
                                }
                            }
                        )
                    )
                else:
                    await ws.send(
                        json.dumps(
                            {
                                "serverContent": {
                                    "modelTurn": {"parts": [{"text": 'say "Gemini Live 多步执行成功"\ndone "ok"\n'}]},
                                    "turnComplete": True,
                                }
                            }
                        )
                    )

    def _run_gem_server() -> None:
        async def _serve() -> None:
            ready_holder["ok"] = True
            async with websockets.serve(_mock_gemini_live_handler, "127.0.0.1", gem_port):
                while not stop_evt.is_set():
                    await asyncio.sleep(0.05)

        asyncio.run(_serve())

    t_srv = threading.Thread(target=_run_gem_server, daemon=True)
    t_srv.start()
    while "ok" not in ready_holder:
        time.sleep(0.02)

    try:
        cfg = AppConfig()
        cfg.context.runs_dir = str(tmp_path)
        cfg.llm.dialect = "gemini_live"
        cfg.llm.base_url = f"ws://127.0.0.1:{gem_port}/ws/BidiGenerateContent"
        cfg.llm.model = "gemini-4-live"
        cfg.llm.api_key_value = "AIzaLocalMockKey"

        rt = SkyDiveRuntime(cfg, asr=MockASR("unused"), history=HistoryStore(tmp_path, session_id="rt-gem"))
        app = create_app(runtime=rt)

        with TestClient(app) as client:
            with client.websocket_connect("/v1/session") as ws:
                ws.send_json(
                    {
                        "type": "session.create",
                        "data": {
                            "mode": "drive",
                            "capabilities": ["fresh_frame", "virtual_cursor"],
                            "displays": [{"id": 1, "width_pt": 800, "height_pt": 500, "scale": 1.0, "origin": [0, 0]}],
                        },
                    }
                )
                _ = ws.receive_json()
                _ = ws.receive_json()

                # Push screen frame + meta AND 24kHz audio chunk -> verify 16kHz audio + JPEG video forwarded to Gemini Live!
                ws.send_bytes(MEDIA_HEADER.pack(1, 0.05, 1) + _make_jpeg(800, 500))
                ws.send_json({"type": "media.frame.meta", "data": {"seq": 1, "display": 1, "width": 800, "height": 500, "change_ratio": 0.4}})
                ws.send_bytes(MEDIA_HEADER.pack(2, 0.10, 1) + np.zeros(2400, dtype=np.int16).tobytes())

                # Trigger 2-step GUI task
                ws.send_json({"type": "input.text.append", "data": {"text": "Click left pane"}})

                cmds_seen: list[str] = []
                gem_said = False
                for _ in range(45):
                    ev = ws.receive_json()
                    if ev["type"] == "computer.commands":
                        for c in ev["data"]["cmds"]:
                            cmds_seen.append(c["line"])
                            ws.send_json({"type": "computer.command.results", "data": {"results": [{"cmd_id": c["cmd_id"], "ok": True}]}})
                    elif ev["type"] == "media.frame.request":
                        ws.send_bytes(MEDIA_HEADER.pack(1, 0.3, 2) + _make_jpeg(800, 500, (90, 60, 40)))
                        ws.send_json({"type": "media.frame.result", "data": {"request_id": ev["data"]["request_id"], "ok": True, "seq": 2}})
                    elif ev["type"] == "say" and "Gemini Live 多步执行成功" in ev["data"]["text"]:
                        gem_said = True
                    elif ev["type"] == "task.outcome" and ev["data"]["outcome"] == "completed" and gem_said:
                        break

                # 250/1000 of 800 -> 200, 500/1000 of 500 -> 250 (`X` horizontal first, `Y` vertical second!)
                assert cmds_seen == ["click 200 250", 'done "ok"']
                assert gem_said is True

                # Verify setup, 16kHz resampled PCM audio, and JPEG video chunks reached Gemini Live server
                assert any("setup" in m and m["setup"]["model"] == "models/gemini-4-live" for m in gem_received)
                audio_msgs = [m for m in gem_received if "realtimeInput" in m and "audio" in m["realtimeInput"]]
                assert audio_msgs and audio_msgs[0]["realtimeInput"]["audio"]["mimeType"] == "audio/pcm;rate=16000"
                raw_16k = base64.b64decode(audio_msgs[0]["realtimeInput"]["audio"]["data"])
                # 2400 samples @ 24kHz (4800 bytes) -> 1600 samples @ 16kHz (3200 bytes)
                assert abs(len(raw_16k) - 3200) <= 4
                video_msgs = [m for m in gem_received if "realtimeInput" in m and "video" in m["realtimeInput"]]
                assert video_msgs and video_msgs[0]["realtimeInput"]["video"]["mimeType"] == "image/jpeg"
    finally:
        stop_evt.set()
        t_srv.join(timeout=2.0)


# ---------------------------------------------------------------------------
# 5. Virtual Agent Cursor Runtime Toggle & Windows Canvas Glide/Cleanup
# ---------------------------------------------------------------------------
class _OneClickLLM:
    def __init__(self) -> None:
        self.last_usage: dict[str, int] = {}
        self.last_ttft_ms = 8.0

    async def stream_fast_action(self, _messages):
        yield "click 500 500 left\n"
        yield 'done "ok"\n'

    async def reflect_low_thinking(self, _messages) -> LLMCallResult:
        return LLMCallResult(
            content=json.dumps({"task_completed": True, "should_continue": False, "next_action_plan": "", "reason": "ok", "confidence": 0.99}),
            elapsed_ms=5.0,
        )

    async def aclose(self) -> None:
        return None


def test_virtual_cursor_toggle_and_windows_overlay_cleanup(tmp_path):
    cfg = AppConfig()
    cfg.context.runs_dir = str(tmp_path)
    rt = SkyDiveRuntime(cfg, llm=_OneClickLLM(), asr=MockASR("hi"), history=HistoryStore(tmp_path, session_id="vcur"))
    app = create_app(runtime=rt)

    with TestClient(app) as client:
        assert client.get("/v1/config").json()["virtual_cursor"] is True

        with client.websocket_connect("/v1/session") as ws:
            ws.send_json(
                {
                    "type": "session.create",
                    "data": {
                        "mode": "drive",
                        "capabilities": ["virtual_cursor"],
                        "displays": [{"id": 1, "width_pt": 800, "height_pt": 500, "scale": 1.0, "origin": [0, 0]}],
                    },
                }
            )
            _ = ws.receive_json()
            _ = ws.receive_json()
            ws.send_bytes(MEDIA_HEADER.pack(1, 0.05, 1) + _make_jpeg(800, 500))

            # Enabled -> emits `cursor.move`
            ws.send_json({"type": "input.text.append", "data": {"text": "Click 1"}})
            saw_cursor_on = False
            for _ in range(30):
                ev = ws.receive_json()
                if ev["type"] == "cursor.move":
                    saw_cursor_on = True
                elif ev["type"] == "computer.commands":
                    for c in ev["data"]["cmds"]:
                        ws.send_json({"type": "computer.command.results", "data": {"results": [{"cmd_id": c["cmd_id"], "ok": True}]}})
                elif ev["type"] == "task.updated" and ev["data"]["state"] == "done":
                    break
            assert saw_cursor_on is True

            # Toggle OFF via `/v1/config` -> zero `cursor.move` events emitted
            r_off = client.post("/v1/config", json={"virtual_cursor": False})
            assert r_off.status_code == 200 and r_off.json()["virtual_cursor"] is False

            ws.send_json({"type": "input.text.append", "data": {"text": "Click 2"}})
            saw_cursor_off = False
            for _ in range(30):
                ev = ws.receive_json()
                if ev["type"] == "cursor.move":
                    saw_cursor_off = True
                elif ev["type"] == "computer.commands":
                    for c in ev["data"]["cmds"]:
                        ws.send_json({"type": "computer.command.results", "data": {"results": [{"cmd_id": c["cmd_id"], "ok": True}]}})
                elif ev["type"] == "task.updated" and ev["data"]["state"] == "done":
                    break
            assert saw_cursor_off is False

    # Windows client Virtual Agent Cursor smooth multi-frame glide + automatic TTL cleanup
    wc = MiniSkydiveWindowsClient("ws://127.0.0.1:8790/v1/session", tk_module=_HeadlessTkStub, virtual_cursor=True)
    start_pos = wc._cursor_pos
    wc.ui_queue.put(("cursor", (320, 200, "click")))
    wc._ui_tick()
    assert len(wc._cursor_item_ids) == 5
    mid_pos = wc._cursor_pos
    # First tick interpolates smoothly between initial position and (320, 200) rather than teleporting
    assert mid_pos != start_pos and mid_pos != (320.0, 200.0)
    for _ in range(15):
        wc._ui_tick()
    assert wc._cursor_pos == (320.0, 200.0)
    wc._cursor_expiry = time.monotonic() - 0.1
    wc._ui_tick()
    assert wc._cursor_item_ids == []
    wc._quit_app()


# === test_linux_capture_config.py ===
"""Issue #20 Req 1 follow-up: Linux client follows backend `/v1/config` capture settings."""
import json
import sys
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from linux.miniskydive_linux import MiniSkydiveLinuxClient


class _FakeResponse:
    def __init__(self, payload: dict[str, Any]) -> None:
        self._raw = json.dumps(payload).encode("utf-8")

    def read(self) -> bytes:
        return self._raw

    def __enter__(self) -> "_FakeResponse":
        return self

    def __exit__(self, *_exc: Any) -> bool:
        return False


class _FakeOpener:
    def __init__(self, payload: dict[str, Any] | None = None, exc: Exception | None = None) -> None:
        self._payload = payload or {}
        self._exc = exc
        self.urls: list[str] = []

    def open(self, url: Any, timeout: float = 0.0) -> Any:
        self.urls.append(str(getattr(url, "full_url", url)))
        if self._exc is not None:
            raise self._exc
        return _FakeResponse(self._payload)


def _bare_client() -> MiniSkydiveLinuxClient:
    client = MiniSkydiveLinuxClient.__new__(MiniSkydiveLinuxClient)
    client.ws_url = "ws://127.0.0.1:8790/v1/session"
    client.max_edge = 1280
    client.jpeg_quality = 58
    return client


def test_linux_sync_capture_config_from_backend(monkeypatch: Any) -> None:
    opener = _FakeOpener({"capture": {"max_edge": 1920, "jpeg_quality": 82}})
    monkeypatch.setattr("linux.miniskydive_linux._NO_PROXY_OPENER", opener)
    client = _bare_client()

    client._sync_runtime_config_from_backend()

    assert client.max_edge == 1920
    assert client.jpeg_quality == 82
    assert opener.urls == ["http://127.0.0.1:8790/v1/config"]


def test_linux_sync_capture_config_clamps_and_tolerates_offline(monkeypatch: Any) -> None:
    client = _bare_client()

    monkeypatch.setattr(
        "linux.miniskydive_linux._NO_PROXY_OPENER",
        _FakeOpener({"capture": {"max_edge": 99999, "jpeg_quality": 10}}),
    )
    client._sync_runtime_config_from_backend()
    assert client.max_edge == 3840
    assert client.jpeg_quality == 30

    monkeypatch.setattr("linux.miniskydive_linux._NO_PROXY_OPENER", _FakeOpener(exc=OSError("offline")))
    client._sync_runtime_config_from_backend()
    assert client.max_edge == 3840
    assert client.jpeg_quality == 30


def test_linux_sync_capture_config_ignores_missing_section(monkeypatch: Any) -> None:
    monkeypatch.setattr("linux.miniskydive_linux._NO_PROXY_OPENER", _FakeOpener({"llm": {}}))
    client = _bare_client()

    client._sync_runtime_config_from_backend()

    assert client.max_edge == 1280
    assert client.jpeg_quality == 58


def test_linux_sync_runtime_config_applies_virtual_cursor(monkeypatch: Any) -> None:
    client = _bare_client()
    client.virtual_cursor_enabled = True
    monkeypatch.setattr("linux.miniskydive_linux._NO_PROXY_OPENER", _FakeOpener({"virtual_cursor": False}))

    client._sync_runtime_config_from_backend()

    assert client.virtual_cursor_enabled is False


def test_linux_offline_enter_keeps_input_without_queuing_it() -> None:
    client = MiniSkydiveLinuxClient(
        "ws://127.0.0.1:8790/v1/session",
        tk_module=_HeadlessLinuxTkStub,
        owns_backend=False,
    )
    try:
        client.entry.insert(0, "open browser")
        client._on_submit_text()
        assert client.entry.get() == "open browser"
        assert "disconnected" in client.caption_lbl.get().lower()
    finally:
        client._quit_app()


def test_linux_cross_thread_send_is_bound_to_its_original_connection_queue() -> None:
    client = MiniSkydiveLinuxClient(
        "ws://127.0.0.1:8790/v1/session",
        tk_module=_HeadlessLinuxTkStub,
        owns_backend=False,
    )
    try:
        async def _check() -> None:
            client.net_loop = asyncio.get_running_loop()
            first_q: asyncio.Queue[tuple[str, Any]] = asyncio.Queue()
            second_q: asyncio.Queue[tuple[str, Any]] = asyncio.Queue()
            client.out_queue = first_q

            assert client._post_net("json", {"type": "input.text.append", "data": {"text": "old"}}) is True
            client.out_queue = second_q
            await asyncio.sleep(0)

            assert first_q.qsize() == 1
            assert second_q.qsize() == 0

            client.out_queue = None
            assert client._post_net("json", {"type": "input.text.append", "data": {"text": "drop"}}) is False

        asyncio.run(_check())
    finally:
        client._quit_app()


def test_linux_concurrent_frame_producers_send_distinct_paired_ids() -> None:
    from linux import miniskydive_linux as mod

    async def _check() -> None:
        first_binary = asyncio.Event()
        unblock = asyncio.Event()
        sent: list[Any] = []

        class _Socket:
            async def send(self, value: Any) -> None:
                sent.append(value)
                if len(sent) == 1:
                    first_binary.set()
                    await unblock.wait()

        pub = mod._FramePublisher(_Socket(), time.monotonic())
        streaming = ScreenFrame(jpeg_bytes=b"ordinary-image", width=4, height=4)
        requested = ScreenFrame(jpeg_bytes=b"requested-image", width=5, height=5)
        video_task = asyncio.create_task(pub.publish(streaming, "media.frame.meta", change_ratio=0.1))
        await first_binary.wait()
        fresh_task = asyncio.create_task(pub.publish(requested, "media.frame.result", request_id="r1", ok=True))
        await asyncio.sleep(0)
        assert len(sent) == 1
        unblock.set()
        await asyncio.gather(video_task, fresh_task)

        b1, meta, b2, result = sent
        assert mod.MEDIA_HEADER.unpack_from(b1)[2] == json.loads(meta)["data"]["seq"] == 1
        assert mod.MEDIA_HEADER.unpack_from(b2)[2] == json.loads(result)["data"]["seq"] == 2
        assert b1[mod.MEDIA_HEADER.size :] == streaming.jpeg_bytes
        assert b2[mod.MEDIA_HEADER.size :] == requested.jpeg_bytes
        assert pub.latest is not None and pub.latest.seq == 2

    asyncio.run(_check())


def test_linux_active_backend_phase_keeps_stop_visible() -> None:
    import queue as _q
    from threading import Event
    from unittest.mock import Mock

    for phase in ("Action", "Planning", "Tool", "Search", "Opening"):
        client = MiniSkydiveLinuxClient.__new__(MiniSkydiveLinuxClient)
        client.ui_queue = _q.Queue()
        client.status_pill, client.state_lbl, client.dot_lbl, client.stop_btn = Mock(), Mock(), Mock(), Mock()
        client.dpi_scale = 1.0
        client.entry, client.entry_wrap = Mock(), Mock()
        client.task_active = False
        client.stop_flag = Event()
        client.stop_flag.set()
        client._caption_expiry = 0.0
        client._cursor_visible = False

        client.ui_queue.put(("status", ("Working", phase)))
        client._ui_tick()
        assert client.state_lbl.configure.call_args.kwargs["text"] == phase.upper()
        client.stop_btn.pack.assert_called_once()
        assert client.task_active is True

        client.ui_queue.put(("status", ("Listening", None)))
        client._ui_tick()
        client.stop_btn.pack_forget.assert_called_once()
        assert client.task_active is False


def test_console_target_list_includes_linux(tmp_path: Path) -> None:
    cfg = AppConfig()
    cfg.agent.dry_run = True
    cfg.agent.device_target = "linux"
    runtime = SkyDiveRuntime(cfg, asr=MockASR(), history=HistoryStore(tmp_path, session_id="console"))
    with TestClient(create_app(runtime=runtime)) as client:
        assert client.get("/v1/device").json()["configured_target"] == "linux"
        assert '<option value="linux">' in client.get("/console").text


def test_linux_client_binds_wm_delete_window_and_quits_idempotently() -> None:
    client = MiniSkydiveLinuxClient(
        "ws://127.0.0.1:8790/v1/session",
        tk_module=_HeadlessLinuxTkStub,
        owns_backend=False,
    )
    assert client.root.protocols.get("WM_DELETE_WINDOW") == client._quit_app
    destroy_calls = 0
    real_destroy = client.root.destroy

    def _counting_destroy() -> None:
        nonlocal destroy_calls
        destroy_calls += 1
        real_destroy()

    client.root.destroy = _counting_destroy  # type: ignore[method-assign]
    client.root.protocols["WM_DELETE_WINDOW"]()
    client._quit_app()  # second invocation must be a safe no-op
    assert client.stop_flag.is_set() is True
    assert destroy_calls == 1


@pytest.mark.skipif(not hasattr(os, "kill") or not sys.platform.startswith("linux"), reason="POSIX SIGTERM")
def test_linux_client_sigterm_triggers_graceful_quit_and_restores_handlers() -> None:
    import signal

    prev_term = signal.getsignal(signal.SIGTERM)
    client = MiniSkydiveLinuxClient(
        "ws://127.0.0.1:8790/v1/session",
        tk_module=_HeadlessLinuxTkStub,
        owns_backend=True,
    )
    shutdown_calls = 0

    def _fake_shutdown() -> bool:
        nonlocal shutdown_calls
        shutdown_calls += 1
        return True

    client._request_owned_backend_shutdown = _fake_shutdown  # type: ignore[method-assign]
    client._install_signal_handlers()
    try:
        handler = signal.getsignal(signal.SIGTERM)
        assert callable(handler) and handler is not prev_term
        handler(signal.SIGTERM, None)
        assert client._signal_quit is True
        assert client.stop_flag.is_set() is False
        client._ui_tick()
        assert client.stop_flag.is_set() is True
        assert shutdown_calls == 1
        assert signal.getsignal(signal.SIGTERM) == prev_term
    finally:
        client._restore_signal_handlers()


def test_linux_session_skips_local_watch_when_client_owns_fresh_frame() -> None:
    from skydive_agent.api.skydive_session import SkydiveAppSession

    sess = object.__new__(SkydiveAppSession)
    sess._resolved_target = lambda: "linux"  # type: ignore[method-assign]
    sess._session_created = False
    sess.client_capabilities = set()
    sess._last_app_frame_at = 0.0

    # Before handshake completes, do not race the Linux companion for screen capture.
    assert sess._should_skip_local_watch() is True

    # Native Linux client owns screen streaming (`fresh_frame`).
    sess._session_created = True
    sess.client_capabilities = {"fresh_frame", "virtual_cursor"}
    assert sess._should_skip_local_watch() is True

    # Standalone Web Console on Linux does not stream frames, so backend fallback watch remains active.
    sess.client_capabilities = set()
    assert sess._should_skip_local_watch() is False


def test_provide_latest_frame_skips_local_linux_capture_when_client_owns_fresh_frame(monkeypatch: Any) -> None:
    from types import SimpleNamespace

    from skydive_agent.api import skydive_session
    from skydive_agent.api.skydive_session import SkydiveAppSession

    monkeypatch.setattr(skydive_session.sys, "platform", "linux")
    sess = object.__new__(SkydiveAppSession)
    sess._resolved_target = lambda: "linux"  # type: ignore[method-assign]
    sess._session_created = True
    sess.client_capabilities = {"fresh_frame", "virtual_cursor"}
    sess.latest_app_frame = None
    sess.runtime = SimpleNamespace(
        cfg=SimpleNamespace(agent=SimpleNamespace(watch_max_edge=1280, jpeg_quality=60, dry_run=False))
    )

    calls = 0

    def _local_capture(**kwargs: Any) -> ScreenFrame:
        nonlocal calls
        calls += 1
        return ScreenFrame(jpeg_bytes=_make_jpeg(320, 200), width=320, height=200, seq=kwargs["seq"])

    sess._capture_local_target = _local_capture  # type: ignore[method-assign]

    frame = sess._provide_latest_frame(seq=3)
    assert calls == 0
    assert frame.seq == 3
    assert len(frame.jpeg_bytes) > 0

    # Standalone console without `fresh_frame` still falls back to local Brain capture.
    sess.client_capabilities = set()
    frame2 = sess._provide_latest_frame(seq=4)
    assert calls == 1
    assert frame2.seq == 4
    assert frame2.width == 320


def test_device_screenshot_skips_local_capture_while_linux_client_owns_capture(tmp_path: Path) -> None:
    cfg = AppConfig()
    cfg.agent.dry_run = True
    cfg.agent.device_target = "linux"
    runtime = SkyDiveRuntime(cfg, asr=MockASR(), history=HistoryStore(tmp_path, session_id="linux-cap-own"))

    calls = 0

    def _fake_capture(**kwargs: Any) -> ScreenFrame:
        nonlocal calls
        calls += 1
        return ScreenFrame(jpeg_bytes=_make_jpeg(320, 200), width=320, height=200, seq=kwargs.get("seq", 0))

    runtime._capture_native_screen = _fake_capture  # type: ignore[method-assign]

    with TestClient(create_app(runtime=runtime)) as client:
        # 1. Native Linux client with `fresh_frame` connected, no frame pushed yet -> Brain must not capture locally.
        with client.websocket_connect("/v1/session") as ws:
            ws.send_json({"type": "session.create", "data": {"mode": "drive", "capabilities": ["fresh_frame"]}})
            _ = ws.receive_json()
            _ = ws.receive_json()
            resp = client.get("/v1/device/screenshot.jpg")
            assert resp.status_code == 200
            assert resp.headers["content-type"] == "image/jpeg"
            assert calls == 0

            # Once the client pushes a frame, `/v1/device/screenshot.jpg` serves it directly.
            pushed = _make_jpeg(400, 240, (12, 34, 56))
            ws.send_bytes(MEDIA_HEADER.pack(1, 0.05, 1) + pushed)
            ws.send_json({"type": "media.frame.meta", "data": {"seq": 1, "display": 1, "width": 400, "height": 240}})
            ws.send_json({"type": "live.stop", "data": {}})
            _ = ws.receive_json()
            resp_live = client.get("/v1/device/screenshot.jpg")
            assert resp_live.status_code == 200
            assert resp_live.content == pushed
            assert calls == 0

        # 2. Standalone Web Console without `fresh_frame` -> Brain local capture remains active.
        with client.websocket_connect("/v1/session") as ws:
            ws.send_json({"type": "session.create", "data": {"mode": "drive", "capabilities": []}})
            _ = ws.receive_json()
            _ = ws.receive_json()
            resp2 = client.get("/v1/device/screenshot.jpg")
            assert resp2.status_code == 200
            assert calls == 1


@pytest.mark.skipif(not sys.platform.startswith("linux"), reason="Linux Wayland evdev Esc monitor")
def test_linux_wayland_evdev_global_esc(monkeypatch: Any) -> None:
    import struct
    from skydive_agent.actions import evdev_esc

    def _ev(ev_type: int, code: int, value: int) -> bytes:
        return struct.pack(evdev_esc._EVENT_FMT, 0, 0, ev_type, code, value)

    async def check() -> None:
        rfd, wfd = os.pipe()
        os.set_blocking(rfd, False)
        monkeypatch.setenv("XDG_SESSION_TYPE", "wayland")
        monkeypatch.delenv("DISPLAY", raising=False)
        monkeypatch.setattr(evdev_esc, "_open_keyboards", lambda: [rfd])

        events: asyncio.Queue[bool] = asyncio.Queue()
        monitor = GlobalEscMonitor(asyncio.get_running_loop(), events.put_nowait, double_window_s=0.35)
        try:
            assert monitor.start() is True
            assert monitor.start() is False
            assert monitor._evdev is not None and monitor._x11 is None

            # Non-Esc key + release + auto-repeat are ignored; physical press fires single Esc.
            os.write(wfd, _ev(1, 30, 1) + _ev(1, 1, 0) + _ev(1, 1, 2) + _ev(1, 1, 1))
            assert await asyncio.wait_for(events.get(), 1.5) is False

            # Held press without release is ignored; release + press within window fires double Esc.
            os.write(wfd, _ev(1, 1, 1) + _ev(1, 1, 2) + _ev(1, 1, 0) + _ev(1, 1, 1))
            assert await asyncio.wait_for(events.get(), 1.5) is True

            # Wait past double-Esc window -> split-chunk release + press is a fresh single Esc.
            await asyncio.sleep(0.4)
            chunked = _ev(1, 1, 0) + _ev(1, 1, 1)
            os.write(wfd, chunked[:10])
            await asyncio.sleep(0.02)
            assert events.empty()
            os.write(wfd, chunked[10:])
            assert await asyncio.wait_for(events.get(), 1.5) is False
            assert events.empty()

            # Stop and restart on a fresh pipe works cleanly.
            monitor.stop()
            os.close(wfd)
            rfd2, wfd = os.pipe()
            os.set_blocking(rfd2, False)
            monkeypatch.setattr(evdev_esc, "_open_keyboards", lambda: [rfd2])
            assert monitor.start() is True
            os.write(wfd, _ev(1, 1, 1))
            assert await asyncio.wait_for(events.get(), 1.5) is False

            # Unplugging the keyboard (EOF on fd) disconnects cleanly without crashing the loop.
            os.close(wfd)
            wfd = -1
            await asyncio.sleep(0.05)
            assert monitor._evdev is not None and not monitor._evdev._fds
        finally:
            monitor.stop()
            if wfd >= 0:
                os.close(wfd)

    asyncio.run(check())


@pytest.mark.skipif(not sys.platform.startswith("linux"), reason="Linux evdev virtual device filter")
def test_linux_evdev_skips_virtual_sysfs_devices(tmp_path: Path) -> None:
    from skydive_agent.actions.evdev_esc import _is_virtual_sysfs_device

    sys_input = tmp_path / "sys_input"
    sys_input.mkdir()
    virt = sys_input / "event15"
    virt.symlink_to("/sys/devices/virtual/input/input19/event15")
    phys = sys_input / "event4"
    phys.symlink_to("/sys/devices/platform/i8042/serio0/input/input4/event4")
    ble_uhid = sys_input / "event20"
    ble_uhid.symlink_to("/sys/devices/virtual/misc/uhid/0005:05AC:024F.0002/input/input24/event20")

    assert _is_virtual_sysfs_device("/dev/input/event15", str(sys_input)) is True
    assert _is_virtual_sysfs_device("/dev/input/event4", str(sys_input)) is False
    assert _is_virtual_sysfs_device("/dev/input/event20", str(sys_input)) is False


@pytest.mark.parametrize("dropped", [False, True])
def test_evdev_esc_batched_timestamps_and_dropped_release(dropped):
    import struct
    from skydive_agent.actions import evdev_esc

    def event(sec, kind, code, value):
        return struct.pack(evdev_esc._EVENT_FMT, sec, 1000, kind, code, value)

    presses = []
    monitor = evdev_esc.EvdevEscMonitor(None, presses.append, 0.4)
    monitor._fds.add(12)
    monitor._bufs[12] = bytearray()
    middle = event(42, 0, 3, 0) if dropped else event(42, 1, 1, 0)
    batch = event(42, 1, 1, 1) + middle + event(42 if dropped else 44, 1, 1, 1)
    with patch.object(evdev_esc.os, "read", side_effect=[batch, BlockingIOError()]):
        monitor._drain(12)
    assert presses == [False, False]


def test_evdev_rejected_fd_close_is_not_retried():
    fcntl = pytest.importorskip("fcntl")
    from skydive_agent.actions import evdev_esc

    with patch.object(evdev_esc.glob, "glob", return_value=["/dev/input/event-test"]), \
         patch.object(evdev_esc.os, "open", return_value=17), \
         patch.object(fcntl, "ioctl", return_value=0), \
         patch.object(evdev_esc.os, "close", side_effect=OSError) as close:
        assert evdev_esc._open_keyboards() == []
    close.assert_called_once_with(17)
