"""Headless regressions for Windows rendering and negotiated microphone capabilities."""
import asyncio
import json
import struct
import sys
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import MagicMock, Mock, call

import pytest

ROOT = str(Path(__file__).resolve().parents[1])
if ROOT not in sys.path:
    sys.path.insert(0, ROOT)

from skydive_agent import cli, config
from skydive_agent.actions import windows_executor
from skydive_agent.api.skydive_session import MEDIA_HEADER, SkydiveAppSession
from windows import miniskydive_win as win, ui_glass


def test_live_aec_changes_follow_actual_tts_echo_gate():
    session = SkydiveAppSession.__new__(SkydiveAppSession)
    session.live_on = True
    session._audio_logged_nonzero = True
    session._tts_speaking_until = 0
    session.client_capabilities = {"tts"}
    session.client_state = {}
    vad = SimpleNamespace(in_speech=False, feed=Mock(return_value=[]))
    session.runtime = SimpleNamespace(vad=vad, cfg=config.AppConfig())
    session.runtime.cfg.vad.speech_dbfs = -40

    async def event(kind, **data):
        await session.handle_json(json.dumps({"type": kind, "data": data}))

    async def delivered(expected, amplitude=520):
        vad.feed.reset_mock()
        await session.handle_binary(MEDIA_HEADER.pack(2, 0.0, 1) + struct.pack("<h", amplitude) * 960)
        assert vad.feed.call_count == int(expected)

    async def exercise():
        await event("tts.state", speaking=True)
        await delivered(False)
        for value in ("true", 1, None):
            await event("client.state", hardware_aec=value)
            await delivered(False)
        await event("client.state", hardware_aec=True)
        await delivered(True)
        await event("client.state", unrelated=True)
        for value in ("false", 0, None):
            await event("client.state", hardware_aec=value)
            await delivered(True)
        await event("client.state", hardware_aec=False)
        assert session.client_capabilities == {"tts"}
        await delivered(False)
        await delivered(True, amplitude=4000)
        vad.in_speech = True
        await delivered(True)
        vad.in_speech = False
        await event("tts.state", speaking=False)
        await delivered(True)

    asyncio.run(exercise())


def test_provenance_and_serve_log_only_names(monkeypatch, tmp_path, capsys):
    import uvicorn
    from skydive_agent.api import server

    path = tmp_path / "config.toml"
    path.write_text('[asr]\nmode = "local"\n')
    (tmp_path / ".env.local").write_text(
        'SKYDIVE_ASR_MODE=http\nSKYDIVE_ASR_TOKEN=hidden-token\nSKYDIVE_MODEL=ignored\n'
    )
    for name in ("SKYDIVE_ASR_MODE", "SKYDIVE_ASR_TOKEN", "SKYDIVE_ASR_API_KEY"):
        monkeypatch.setenv(name, "")
        monkeypatch.delenv(name)
    monkeypatch.setenv("SKYDIVE_MODEL", "hidden-model")
    monkeypatch.setenv("SKYDIVE_DS_PORT", "9090")
    assert config.load_config(path).env_overrides["asr.mode"] == ("SKYDIVE_ASR_MODE", ".env.local")
    create = Mock()
    monkeypatch.setattr(server, "create_app", create)
    monkeypatch.setattr(uvicorn, "run", Mock())
    cli.main(["serve", "--config", str(path), "--port", "9091", "--vad-backend", "energy"])
    cfg = create.call_args.args[0]
    assert cfg.asr.mode == "http"
    assert cfg.llm.model == "hidden-model"
    assert cfg.env_overrides["asr.mode"] == ("SKYDIVE_ASR_MODE", ".env.local")
    assert cfg.env_overrides["llm.model"] == ("SKYDIVE_MODEL", "env")
    assert "server.port" not in cfg.env_overrides
    log = capsys.readouterr().out
    assert log.count("[CONFIG] Environment overrides active:") == 1
    assert "asr.api_key_value <- SKYDIVE_ASR_TOKEN (.env.local)" in log
    assert "hidden-" not in log + repr(cfg.env_overrides)


def test_companion_normalizes_ipv6_loopback(monkeypatch):
    monkeypatch.setenv("NO_PROXY", "[::1],intranet")
    win._ensure_loopback_no_proxy()
    assert win.os.environ["NO_PROXY"].split(",") == ["::1", "intranet", "127.0.0.1", "localhost"]


@pytest.mark.parametrize("use_env", [True, False])
def test_safe_ui_skips_overlay_and_drawing(monkeypatch, use_env):
    monkeypatch.setenv("SKYDIVE_WIN_SAFE_UI", "1" if use_env else "0")
    monkeypatch.setattr(win, "_load_saved_win_settings", lambda: {})
    monkeypatch.setattr(win, "list_windows_displays", lambda: [])
    monkeypatch.setattr(win, "get_windows_primary_bounds", lambda: (0, 0, 1280, 800))
    monkeypatch.setattr(win, "_apply_window_visual_polish", Mock(side_effect=AssertionError))
    client = win.MiniSkydiveWindowsClient("ws://localhost", tk_module=win._HeadlessTkStub, safe_ui=not use_env)
    assert client.safe_ui and client.overlay_win is None
    client._show_ripple(1, 1)
    client._move_virtual_cursor(1, 1)
    client._apply_ink({"shape": "label"})
    client._show_caption("test")
    client.clear_ink()
    assert not client._ink_items


def test_safe_ui_cli(monkeypatch):
    factory = Mock()
    monkeypatch.setattr(win, "MiniSkydiveWindowsClient", factory)
    monkeypatch.setattr(win, "_load_tk_or_fallback", lambda _: (win._HeadlessTkStub, True))
    monkeypatch.setattr(win.sys, "argv", ["win", "--safe-ui"])
    win.main()
    assert factory.call_args.kwargs["safe_ui"] is True


def test_overlay_verifies_styles_and_places_absolute_negative_origin(monkeypatch):
    user = Mock()
    monkeypatch.setattr(win, "sys", SimpleNamespace(platform="win32"))
    monkeypatch.setattr(ui_glass, "user32", lambda: user)
    bar, overlay = 2**34 + 1, 2**34 + 2
    client = win.MiniSkydiveWindowsClient.__new__(win.MiniSkydiveWindowsClient)
    client.root, client.overlay_win, client.canvas = Mock(), Mock(), Mock()
    client.root.winfo_id.return_value = 10
    client.overlay_win.winfo_id.return_value = 20
    client.origin_x, client.origin_y, client.screen_w, client.screen_h = 0, 0, 640, 480
    user.GetAncestor.return_value = bar
    client._refresh_overlay_platform_mask()
    user.SetWindowLongW.assert_not_called()
    client.overlay_win.withdraw.assert_called_once()
    user.GetAncestor.side_effect = lambda hwnd, flag: overlay if hwnd == 20 else bar
    user.GetWindowLongW.return_value = 0
    client._refresh_overlay_platform_mask()
    assert client.overlay_win.withdraw.call_count == 2
    user.GetWindowLongW.side_effect = [0, 0x080800A0, 0x080800A0]
    client._sync_overlay_bounds((-1920, -80, 1920, 1080))
    assert client.overlay_win.withdraw.call_count == 2
    client.overlay_win.geometry.assert_called_once_with("1920x1080")
    user.SetWindowPos.assert_called_with(overlay, bar, -1920, -80, 1920, 1080, 0x10)
    user.GetAncestor.assert_any_call(20, 2)
    user.SetLayeredWindowAttributes.assert_called_once_with(overlay, 0x30201, 255, 1)


def test_dpi_prefers_wrapper_and_retries_failed_awareness(monkeypatch):
    user, root = Mock(), Mock()
    monkeypatch.setattr(win, "sys", SimpleNamespace(platform="win32"))
    monkeypatch.setattr(ui_glass, "user32", lambda: user)
    root.winfo_fpixels.return_value = 120.118
    root.winfo_id.return_value = 10
    user.GetAncestor.return_value = 11
    user.GetDpiForWindow.return_value = 120
    assert win._detect_dpi_scale(root) == 1.25
    root.winfo_id.return_value = 0
    assert win._detect_dpi_scale(root) == 120.118 / 96
    user.GetDpiForWindow.assert_called_once_with(11)
    monkeypatch.setattr(windows_executor, "sys", win.sys)
    monkeypatch.setattr(windows_executor, "_DPI_INITIALIZED", False)
    dll = SimpleNamespace(shcore=Mock(), user32=user)
    monkeypatch.setattr(windows_executor.ctypes, "windll", dll, raising=False)
    user.SetProcessDpiAwarenessContext.return_value = False
    user.GetThreadDpiAwarenessContext.return_value = 0
    user.SetProcessDPIAware.return_value = False
    dll.shcore.SetProcessDpiAwareness.return_value = -1
    windows_executor.enable_windows_dpi_awareness()
    assert not windows_executor._DPI_INITIALIZED
    dll.shcore.SetProcessDpiAwareness.return_value = 0
    windows_executor.enable_windows_dpi_awareness()
    assert windows_executor._DPI_INITIALIZED


def test_glass_ink_must_paint_before_reducing_alpha(monkeypatch, caplog):
    user, root, surface, ink = Mock(), Mock(), Mock(), Mock()
    user.GetAncestor.return_value = 123

    def bounds(hwnd, rect):
        rect._obj.right, rect._obj.bottom = 560, 52
        return True

    user.GetWindowRect.side_effect = bounds
    surface.ink = None
    ink.paint.side_effect = OSError("ink failed")
    monkeypatch.setattr(ui_glass, "user32", lambda: user)
    monkeypatch.setattr(ui_glass, "_enabled", lambda: True)
    monkeypatch.setattr(ui_glass._local, "engine", object(), raising=False)
    monkeypatch.setattr(ui_glass, "_Surface", Mock(return_value=surface))
    monkeypatch.setattr(ui_glass, "_Ink", Mock(return_value=ink))
    plain = Mock()
    ui_glass.attach(root, 26, 24, .65, clear=True, on_fallback=plain)
    root.glass_sync()
    root.glass_sync()
    root.attributes.assert_called_once_with("-alpha", 1.0)
    surface.close.assert_called_once()
    plain.assert_called_once()
    assert caplog.text.count("ink failed") == 1


def test_config_sync_timeout_and_recovery(monkeypatch, capsys):
    response = MagicMock()
    response.__enter__.return_value.read.return_value = b'{"virtual_cursor":false}'
    opener = Mock()
    opener.open.side_effect = [TimeoutError()] * 3 + [response, TimeoutError()]
    monkeypatch.setattr(win, "_NO_PROXY_OPENER", opener)
    monkeypatch.setattr(win, "time", SimpleNamespace(monotonic=Mock(side_effect=[0, 1, 30, 31])))
    client = win.MiniSkydiveWindowsClient.__new__(win.MiniSkydiveWindowsClient)
    client.ws_url = "ws://localhost/v1/session"
    for _ in range(5):
        client._sync_runtime_config_from_backend()
    assert client.virtual_cursor_enabled is False
    assert opener.open.call_args_list == [call("http://localhost/v1/config", timeout=5.0)] * 5
    assert capsys.readouterr().out.count("config sync skipped") == 3


@pytest.mark.parametrize("safe_ui", [True, False])
def test_plain_rich_bar_restores_opaque_background(monkeypatch, safe_ui):
    from windows import ui_components

    client = win.MiniSkydiveWindowsClient.__new__(win.MiniSkydiveWindowsClient)
    client.root, client.bar_canvas = Mock(), Mock()
    client._last_bar = None
    client.safe_ui = safe_ui
    client.p = {"bar_bg": "#161B24"}
    monkeypatch.setattr(ui_components, "sys", SimpleNamespace(platform="win32"))
    client._use_plain_bar()
    client.root.attributes.assert_called_once_with("-alpha", 1.0)
    client.root.configure.assert_called_once_with(bg="#161B24")
    client.bar_canvas.configure.assert_called_once_with(bg="#161B24")
    if safe_ui:
        client.root.wm_attributes.assert_not_called()
    else:
        client.root.wm_attributes.assert_called_once_with("-transparentcolor", "")
    assert client._plain_bar


def test_no_proxy_normalizes_bracketed_ipv6_literals_and_ports(monkeypatch):
    import os
    import httpx
    from skydive_agent.config import LLMConfig
    from skydive_agent.llm.client import UnifiedDualModeLLM

    monkeypatch.delenv("no_proxy", raising=False)
    monkeypatch.setenv("NO_PROXY", "localhost,[::1],[2001:db8::1],[::1]:8080")
    llm = UnifiedDualModeLLM(LLMConfig(base_url="http://127.0.0.1:8000/v1", model="test"))
    try:
        entries = os.environ["NO_PROXY"].split(",")
        assert "::1" in entries
        assert "2001:db8::1" in entries
        assert "all://[::1]:8080" in entries
        assert "[::1]" not in entries
    finally:
        import asyncio
        asyncio.run(llm.aclose())


def test_filler_asr_does_not_unpause_while_user_is_still_speaking(tmp_path):
    import asyncio
    from unittest.mock import AsyncMock
    from skydive_agent.agent.runtime import SkyDiveRuntime
    from skydive_agent.api.skydive_session import SkydiveAppSession
    from skydive_agent.config import AppConfig, VADConfig

    class _FillerASR:
        async def transcribe(self, pcm: bytes, rate: int):
            return SimpleNamespace(text="嗯", elapsed_ms=5.0, is_final=True)

    async def _run():
        cfg = AppConfig(vad=VADConfig(backend="energy"))
        cfg.context.runs_dir = str(tmp_path)
        rt = SkyDiveRuntime(cfg, llm=object(), asr=_FillerASR())
        sess = SkydiveAppSession(None, rt)
        sess.emit = AsyncMock()
        sess.set_label = AsyncMock()
        sess.runtime.set_soft_pause(True)
        sess.runtime.vad._in_speech = True  # user is still speaking!
        sess._spawn_asr_job(b"\x00\x00" * 800)
        await asyncio.gather(*list(sess._asr_tasks))
        assert not sess.runtime._resume_event.is_set(), "Filler ASR must not unpause while VAD is still in speech"
        # Pausing live mic (`_discard_pending_speech`) must release soft-pause so running tasks don't stall 6s
        sess._discard_pending_speech()
        assert sess.runtime._resume_event.is_set()
        await sess.runtime.aclose()
        await rt.aclose()

    asyncio.run(_run())


def test_tts_state_clears_previous_utterance_during_pending_http_synthesis(tmp_path, monkeypatch):
    import asyncio
    import json
    from unittest.mock import AsyncMock
    from skydive_agent.agent.runtime import SkyDiveRuntime
    from skydive_agent.api.skydive_session import SkydiveAppSession
    from skydive_agent.audio import tts
    from skydive_agent.audio.asr import MockASR
    from skydive_agent.config import AppConfig, TTSConfig, VADConfig

    async def _run():
        started = asyncio.Event()

        async def _slow_synth(text, c):
            started.set()
            await asyncio.Future()
            return b"", "audio/wav"

        monkeypatch.setattr(tts, "synthesize_http_speech", _slow_synth)
        cfg = AppConfig(vad=VADConfig(backend="energy"))
        cfg.context.runs_dir = str(tmp_path)
        cfg.tts = TTSConfig(enabled=True, mode="native")
        rt = SkyDiveRuntime(cfg, llm=object(), asr=MockASR())
        sess = SkydiveAppSession(None, rt)
        sess.emit = AsyncMock()

        await sess.maybe_speak_reply("First reply")
        uid_1 = sess.emit.await_args.kwargs["utterance_id"]
        await sess.handle_json(json.dumps({"type": "tts.state", "data": {"speaking": True, "utterance_id": uid_1}}))
        assert sess._tts_client_speaking is True

        # Switch to HTTP TTS for second reply; while synthesis is pending, uid_1 finishes playing
        sess.runtime.cfg.tts.mode = "http"
        await sess.maybe_speak_reply("Second reply")
        await asyncio.wait_for(started.wait(), timeout=1.0)
        await sess.handle_json(json.dumps({"type": "tts.state", "data": {"speaking": False, "utterance_id": uid_1}}))
        assert sess._tts_client_speaking is False
        assert sess._is_tts_speaking() is False
        await sess.interrupt_tts()
        await sess.runtime.aclose()
        await rt.aclose()

    asyncio.run(_run())


def test_overlay_z_order_anchors_behind_glass_surface_hwnd(monkeypatch):
    client = win.MiniSkydiveWindowsClient.__new__(win.MiniSkydiveWindowsClient)
    client.overlay_win = Mock()
    client.root = SimpleNamespace(glass_surface=SimpleNamespace(hwnd=9003, ink=SimpleNamespace(hwnd=9002)))
    client.origin_x, client.origin_y, client.screen_w, client.screen_h = 0, 0, 1920, 1080
    u32 = Mock()
    u32.SetWindowPos.return_value = True
    monkeypatch.setattr(win, "sys", SimpleNamespace(platform="win32"))
    monkeypatch.setattr(ui_glass, "hwnd_of", lambda w: 9999 if w is client.overlay_win else 9001)
    monkeypatch.setattr(win, "_make_win32_click_through", lambda hwnd, bar: hwnd == 9999 and bar == 9001)
    monkeypatch.setattr(ui_glass, "user32", lambda: u32)
    client._refresh_overlay_platform_mask()
    u32.SetWindowPos.assert_called_once_with(9999, 9003, 0, 0, 1920, 1080, 0x10)
