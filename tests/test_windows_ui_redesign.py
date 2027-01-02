"""Tests for redesigned Windows UI i18n, theme renderers, settings persistence, and task history."""
from __future__ import annotations

import sys
import unicodedata
from pathlib import Path
from typing import Any

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from windows import miniskydive_win, ui_glass, ui_i18n, ui_theme


def test_i18n_key_parity_and_resolution() -> None:
    en_keys = set(ui_i18n.STRINGS["en"].keys())
    zh_keys = set(ui_i18n.STRINGS["zh-CN"].keys())
    assert en_keys == zh_keys, f"i18n key mismatch: only_en={en_keys - zh_keys}, only_zh={zh_keys - en_keys}"

    assert ui_i18n.resolve_language("en") == "en"
    assert ui_i18n.resolve_language("zh-CN") == "zh-CN"
    assert ui_i18n.resolve_language("zh") == "zh-CN"
    assert ui_i18n.resolve_language("unknown") == "en"
    assert ui_i18n.resolve_language("auto") in ("en", "zh-CN")

    assert ui_i18n.tr("en", "tab_general") == "General"
    assert ui_i18n.tr("zh-CN", "tab_general") == "通用"
    assert ui_i18n.tr("zh-CN", "hist_count", n=5) == "会话任务（5）"
    assert ui_i18n.status_label_text("zh-CN", "Listening") == "监听中"
    assert ui_i18n.status_label_text("en", "working") == "ACTION"
    assert ui_i18n.status_label_text("zh-CN", "Reconnecting") == "重连中"


def test_theme_palettes_and_supersampled_renderers() -> None:
    dark = ui_theme.get_palette("dark")
    light = ui_theme.get_palette("light")
    assert set(dark.keys()) == set(light.keys())
    assert dark["accent"] == "#6366F1"
    assert light["accent"] == "#4F46E5"
    assert dark["sky"] == "#22D3EE"
    assert light["sky"] == "#06B6D4"

    for scale in (1.0, 1.25, 1.75, 2):
        w, h = round(560 * scale), round(52 * scale)
        panel = ui_theme.rounded(w, h, h // 2, dark["bar_bg"],
                                 edge=(dark["accent"], dark["sky"]), stroke=1.5 * scale)
        assert panel.size == (w, h) and panel.mode == "RGBA"
        assert panel.getpixel((0, 0))[3] == 0
        assert panel.getpixel((w // 2, h // 2)) == ui_theme.hex_to_rgba(dark["bar_bg"])
        assert panel.getpixel((w // 4, 0)) != panel.getpixel((3 * w // 4, 0))
        btn = ui_theme.rounded(round(30 * scale), round(30 * scale), round(15 * scale),
                               light["accent"], gradient=light["sky"])
        assert btn.mode == "RGBA" and btn.width == round(30 * scale)

        sw = ui_theme.render_switch(int(36 * scale), int(20 * scale), is_on=True, accent_hex=dark["accent"], off_hex=dark["switch_off"], bg_hex=dark["card_bg"])
        assert sw.mode == "RGBA"

        orb = ui_theme.render_status_orb(int(26 * scale), done=False)
        orb_mono = ui_theme.render_status_orb(int(26 * scale), done=False, monochrome=True, dark=False)
        orb_done = ui_theme.render_status_orb(int(26 * scale), done=True)
        assert orb.mode == "RGBA" and orb_mono.mode == "RGBA" and orb_done.mode == "RGBA"
        assert light["caption_bg"] == light["bar_bg"] and dark["caption_bg"] == "#14161B"

        cur = ui_theme.render_virtual_cursor(scale, is_click=True)
        assert cur.mode == "RGBA" and cur.width > 0

        badge = ui_theme.render_icon("gear", int(22 * scale), "#FFFFFF")
        assert badge.size == (int(22 * scale), int(22 * scale))

    logo = ui_theme.load_brand_logo(32)
    assert logo.size == (32, 32) and logo.mode == "RGBA"


def test_language_theme_and_task_history_state(tmp_path: Path, monkeypatch: Any) -> None:
    fake_settings = tmp_path / "settings.json"
    monkeypatch.setattr(miniskydive_win, "_win_settings_path", lambda: fake_settings)

    client = miniskydive_win.MiniSkydiveWindowsClient.__new__(miniskydive_win.MiniSkydiveWindowsClient)
    client._rich_ui = False
    client._save_settings_fn = miniskydive_win._save_win_settings
    client._load_settings_fn = miniskydive_win._load_saved_win_settings
    client.ui_language_pref = "en"
    client.theme_pref = "dark"
    client.tasks_history = []

    client.set_ui_language("zh-CN")
    client.set_theme("light")
    saved = miniskydive_win._load_saved_win_settings()
    assert saved["ui_language"] == "zh-CN"
    assert saved["theme"] == "light"
    assert client._t("btn_save_apply") == "保存并应用"
    assert client._palette()["win_bg"] == ui_theme.PALETTES["light"]["win_bg"]

    client._record_task("Run pytest", state="active", note="starting")
    client._record_task("Run pytest", state="done", note="18 passed")
    assert len(client.tasks_history) == 1
    assert client.tasks_history[0]["state"] == "done"
    assert client.tasks_history[0]["notes"] == ["starting", "18 passed"]

def test_activity_tracks_server_ids_and_snapshots_without_duplicate_notes():
    client = miniskydive_win.MiniSkydiveWindowsClient.__new__(miniskydive_win.MiniSkydiveWindowsClient)
    client.tasks_history = []
    client._record_task("Review", task_id="a", notes=["first"])
    client._record_task("Review", task_id="b")
    for _ in range(2):
        client._record_task("Review", task_id="a", state="done", notes=["first", "second"])
    assert len(client.tasks_history) == 2
    assert client.tasks_history[1]["notes"] == ["first", "second"]
    assert client.tasks_history[1]["state"] == "done"
    assert client.tasks_history[0]["state"] == "active"


def test_rich_status_and_offline_draft():
    from unittest.mock import Mock

    client = miniskydive_win.MiniSkydiveWindowsClient.__new__(miniskydive_win.MiniSkydiveWindowsClient)
    client.p = ui_theme.get_palette("light")
    client.ui_language_pref = "en"
    client.live_on = True
    client.tasks_history = []
    assert client._status_visual("Listening")[2:] == (False, True)
    assert client._status_visual("Working")[2:] == (True, True)
    client.live_on = False
    assert client._status_visual("Idle")[0] == "PAUSED"
    client._record_task("Review", task_id="a")
    assert client._status_visual("Idle")[2]
    assert not client._status_visual("Reconnecting")[2]
    client.net_loop = client.out_queue = None
    client._draft = Mock()
    client._draft.get.return_value = "Keep this text"
    client._show_reply_card = Mock()
    client._rich_submit_entry()
    client._draft.set.assert_not_called()
    client._show_reply_card.assert_called_once()


def test_rich_bar_keeps_stop_available_for_backend_phase():
    from unittest.mock import Mock

    client = miniskydive_win.MiniSkydiveWindowsClient.__new__(miniskydive_win.MiniSkydiveWindowsClient)
    client.p = ui_theme.get_palette("light")
    client.ui_language_pref = "en"
    client._rich_ui = client.live_on = client._reachable = True
    client.tasks_history = []
    client._redraw_rich_bar = Mock()
    for phase in ("Opening", "Planning", "Tool", "Search"):
        client._apply_status_badge(phase, "Working")
        assert client._status_visual(client.status_label)[2]
    client._apply_status_badge("Listening", "Listening")
    assert not client._status_visual(client.status_label)[2]


def test_reconnect_ends_stale_tasks_and_keeps_sessions_apart():
    """A task active when the connection drops never gets its final task.updated (the new /v1/session
    starts empty and numbers its tasks from 1 again), so it must not keep the bar busy. The events go
    through ui_queue and _ui_tick exactly as the network thread sends them."""
    import queue
    import threading
    from unittest.mock import Mock

    client = miniskydive_win.MiniSkydiveWindowsClient.__new__(miniskydive_win.MiniSkydiveWindowsClient)
    client.p = ui_theme.get_palette("light")
    client.ui_language_pref = "en"
    client._rich_ui = client.live_on = client._reachable = True
    client._settings_win = client._history_win = client._active_drawer = None
    client._caption_win = client._reply_win = None
    client.tasks_history = []
    client.ui_queue = queue.Queue()
    client.stop_flag = threading.Event()
    client.root, client.canvas = Mock(), Mock()
    client._ink_items, client._caption_ids, client._cursor_item_ids = [], [], []
    client._caption_expiry = client._cursor_expiry = client._reply_expiry = 0.0
    client._cursor_pos = client._cursor_target = (0.0, 0.0)
    for name in ("_redraw_rich_bar", "_tick_rich_waveform", "_refresh_overlay_platform_mask",
                 "_render_virtual_cursor_step", "_clear_rich_caption"):
        setattr(client, name, Mock())

    def recv(*events):  # what the network thread puts on ui_queue for each server message
        for event in events:
            client.ui_queue.put(event)
        client._ui_tick()

    def task(session, tid, title, state="active"):
        return ("task", {"task_id": tid, "title": title, "state": state, "notes": [], "session": session})

    busy = lambda: client._status_visual(client.status_label)[2]  # noqa: E731
    recv(("session_started", "s_old"), task("s_old", "1", "Fill the sheet"), ("status", ("Working", "Working")))
    assert busy()
    recv(("status", ("Reconnecting", "Reconnecting")))
    recv(("session_started", "s_new"), ("status", ("Listening", "Listening")))
    assert not busy()
    assert client.tasks_history[0]["state"] == "stopped"
    assert client.tasks_history[0]["notes"] == [client._t("note_interrupted")]

    recv(task("s_new", "1", "Open the browser"))
    assert [(i["title"], i["state"]) for i in client.tasks_history] == [
        ("Open the browser", "active"), ("Fill the sheet", "stopped")]
    assert busy()
    recv(task("s_new", "1", "Open the browser", state="done"))
    assert not busy()
    assert miniskydive_win._session_task_id({"task_id": 3}) == "3"
    assert miniskydive_win._session_task_id({"task_id": ""}) is None


def _rich_settings_client(config):
    import io
    import json
    import queue
    import threading
    from unittest.mock import Mock

    client = miniskydive_win.MiniSkydiveWindowsClient.__new__(miniskydive_win.MiniSkydiveWindowsClient)
    client.root, client.tk = Mock(), Mock()
    client.tk.StringVar.side_effect = lambda master, value: miniskydive_win._HeadlessTkStub.StringVar(value)
    client._rich_ui = True
    client._form = client._settings_win = None
    client._load_settings_fn = lambda: {}
    client._http_base = lambda: "http://test.invalid"
    client._opener_ref = Mock()
    client._opener_ref.open.side_effect = [
        io.BytesIO(json.dumps(config).encode()), io.BytesIO(b'{"configured_target":"android"}')]
    client.max_edge, client.jpeg_quality = 1280, 58
    client.tts_enabled = False
    client._refresh_form, client._apply_status_badge = Mock(), Mock()
    client._tick_rich_waveform, client._refresh_overlay_platform_mask = Mock(), Mock()
    client._ink_items, client._caption_ids, client._cursor_item_ids = [], [], []
    client.stop_flag = threading.Event()
    client.ui_queue, client.out_queue = queue.Queue(), None
    return client


@pytest.mark.parametrize("enabled,toggle", [(True, False), (False, False), (None, False), (False, True)])
def test_rich_settings_sync_keeps_tts_boolean_and_ui_queue_alive(enabled, toggle):
    config = {"tts": {} if enabled is None else {"enabled": enabled},
              "capture": {"max_edge": 1536}, "display_target": "2"}
    client = _rich_settings_client(config)
    client.tts_enabled = False if toggle else not enabled

    client._start_form()
    callback = client.ui_queue.get(timeout=2)
    if toggle:
        client.tts_enabled = True  # User changed the immediate switch while the request was pending.
    client.ui_queue.put(callback)
    client.ui_queue.put(("status", "Listening"))
    client._ui_tick()
    assert client.tts_enabled is (toggle or enabled is not False)
    assert "tts_enabled" not in client._form
    assert int(client._form["capture_max_edge"].get()) == 1536
    assert client._form["device_target"].get() == "android"
    assert client._form["display_target"].get() == "2"
    client._refresh_form.assert_called_once()
    client._apply_status_badge.assert_called_once_with("Listening", "Listening")
    client.root.after.assert_called_once_with(40, client._ui_tick)


@pytest.mark.parametrize("quick", [True, False])
@pytest.mark.parametrize("edit_before_sync", [True, False])
def test_settings_sync_preserves_model_edit_and_live_asr_mode(quick, edit_before_sync):
    from unittest.mock import Mock

    client = _rich_settings_client({
        "llm": {"model": "server-model"}, "asr": {"mode": "http"},
        "capture": {"max_edge": 1536}, "display_target": "2",
    })
    client._save_settings_fn, client._post_config = Mock(), Mock()
    client._clean_ascii_fn = str
    client._start_form()
    _, populate = client.ui_queue.get(timeout=2)
    if edit_before_sync:
        client._form["model"].set("edited-model")
    populate()
    if edit_before_sync:
        client._refresh_form.assert_not_called()
    else:
        client._form["model"].set("edited-model")

    client._save_form(quick=quick)
    payload, target = client._post_config.call_args.args
    assert payload["model"] == "edited-model"
    assert payload["asr"]["mode"] == "http"
    if not quick:
        assert payload["capture"]["max_edge"] == 1536
        assert payload["display_target"] == "2"
        assert target == "android"


def test_config_validation_and_secret_placeholders():
    from unittest.mock import Mock

    client = miniskydive_win.MiniSkydiveWindowsClient.__new__(miniskydive_win.MiniSkydiveWindowsClient)
    client._saving = False
    client._save_settings_fn = Mock()
    client._refresh_form = Mock()
    client._post_config = Mock()
    client._clean_ascii_fn = miniskydive_win._clean_ascii_field
    client._has_secret = {"token": True, "asr_api_key": True}
    client._form = {}
    for key, value in {
        "capture_jpeg_quality": "96", "capture_max_edge": "1280", "device_target": "windows",
        "asr_mode": "http", "asr_model": "speech", "asr_endpoint": "https://example.invalid",
        "token": "", "asr_api_key": "",
    }.items():
        client._form[key] = Mock()
        client._form[key].get.return_value = value
    client._save_form()
    assert client._notice == "saved_bad_capture"
    client._save_settings_fn.assert_not_called()
    client._post_config.assert_not_called()
    client._form["capture_jpeg_quality"].get.return_value = "81"
    client._save_form()
    record = client._save_settings_fn.call_args.args[0]
    assert "token" not in record and "asr_api_key" not in record
    payload, target = client._post_config.call_args.args
    assert "token" not in payload and "api_key" not in payload["asr"]
    assert payload["asr"]["model"] == "speech" and target == "windows"
    assert payload["capture"] == {"max_edge": 1280, "jpeg_quality": 81}

def test_glass_rim_is_clipped_and_leaves_entry_surface_seamless():
    for appearance in ("light", "dark"):
        p = ui_theme.get_palette(appearance)
        for scale in (1.0, 1.25, 1.5, 1.75, 2):
            w, h = round(560 * scale), round(52 * scale)
            bar = ui_theme.glass(w, h, h // 2, p["bar_bg"], scale=scale)
            assert bar.getpixel((0, 0))[3] == 0
            assert bar.getpixel((w - 1, h - 1))[3] == 0
            center = ui_theme.hex_to_rgba(p["bar_bg"])
            assert bar.getpixel((w // 2, h // 2)) == center
            assert bar.getpixel((w // 2, 1)) != center
            shine = ui_theme.reflection(bar, w // 2, scale)
            assert bar.getchannel("A").tobytes() == shine.getchannel("A").tobytes()
            assert shine.getpixel((w // 2, h // 2)) == center
            assert shine.getpixel((w // 2, 1)) != bar.getpixel((w // 2, 1))


def test_glass_disabled_uses_opaque_tk_without_native_windows(monkeypatch):
    from unittest.mock import Mock

    win = Mock()
    monkeypatch.setattr(ui_glass, "_enabled", lambda: False)
    ui_glass.attach(win, 26, 24, .7)
    win.attributes.assert_not_called()
    win.bind.assert_not_called()


def test_glass_lifecycle_hides_native_window_and_falls_back_on_error(monkeypatch):
    from types import SimpleNamespace
    from unittest.mock import Mock

    windows = SimpleNamespace(user32=Mock())
    monkeypatch.setattr(ui_glass.ct, "windll", windows, raising=False)
    monkeypatch.setattr(ui_glass, "_enabled", lambda: True)
    monkeypatch.setattr(ui_glass._local, "engine", object(), raising=False)
    factory = Mock()
    monkeypatch.setattr(ui_glass, "_Surface", factory)

    def rect(_hwnd, bounds):
        bounds._obj.right = 560
        bounds._obj.bottom = 52
        return True

    windows.user32.GetParent.return_value = 101
    windows.user32.GetWindowRect.side_effect = rect
    win, handlers = Mock(), {}
    win.bind.side_effect = lambda event, callback, **kw: handlers.update({event: callback})
    event = SimpleNamespace(widget=win)
    ui_glass.attach(win, 26, 24, .7)
    handlers["<Map>"](event)
    handlers["<Configure>"](event)
    assert factory.call_count == 1
    factory.return_value.sync.assert_called_with(0, 0, 560, 52)
    win.attributes.assert_called_with("-alpha", .7)
    handlers["<Unmap>"](event)
    factory.return_value.close.assert_called_once()
    assert win.glass_surface is None
    factory.side_effect = OSError("no compositor")
    handlers["<Map>"](event)
    win.attributes.assert_called_with("-alpha", 1.0)
    assert win.glass_surface is None


def test_tool_motion_settles_and_reverses_without_leaving_a_timer_running():
    from windows.ui_components import _Spring

    spring = _Spring()
    spring.target = 3.
    assert spring.advance(.03)
    assert 0 < spring.value < 3 and spring.speed > 0
    spring.target = 0.
    for delta in [.016, .033, .1] * 8:
        spring.advance(delta)
    assert (spring.value, spring.speed) == (0., 0.)
    assert not spring.advance(.016)
    spring.target = 2.
    spring.advance(1.)
    assert spring.value == 2. and spring.speed == 0.


def test_glass_corner_matches_native_clip_and_center_stays_flat():
    glass = ui_theme.glass(840, 78, 39, "#161B24", scale=1.5)
    # The native compositor flattens its cubic at this pixel. A circular clip
    # double-tints it, creating a dark speck along the 150% DPI silhouette.
    assert glass.getpixel((13, 9))[3] == 0
    assert glass.getpixel((14, 9))[3] == 255
    for x in (80, 227, 420, 725):
        assert glass.getpixel((x, 39)) == (22, 27, 36, 255)
    assert glass.getpixel((420, 0))[0] < 50
    reflected = ui_theme.reflection(glass, 420, 1.5, amount=0.)
    assert reflected.tobytes() == glass.tobytes()


def test_live_lens_updates_stop_on_unmap(monkeypatch):
    from types import SimpleNamespace
    from unittest.mock import Mock

    user = Mock()
    def rect(_hwnd, bounds):
        bounds._obj.right, bounds._obj.bottom = 560, 52
        return True

    user.GetParent.return_value = 101
    user.GetWindowRect.side_effect = rect
    monkeypatch.setattr(ui_glass.ct, "windll", SimpleNamespace(user32=user), raising=False)
    monkeypatch.setattr(ui_glass, "_enabled", lambda: True)
    monkeypatch.setattr(ui_glass._local, "engine", object(), raising=False)
    factory = Mock()
    monkeypatch.setattr(ui_glass, "_Surface", factory)
    win, handlers = Mock(), {}
    win.bind.side_effect = lambda event, callback, **kw: handlers.update({event: callback})
    event = SimpleNamespace(widget=win)
    ui_glass.attach(win, 26, 24, .65, fill="#161B24")
    handlers["<Map>"](event)
    handlers["<Configure>"](event)
    factory.return_value.lens.tint.assert_called_once_with("#161B24", .65)
    assert win.after.call_count == 1
    handlers["<Unmap>"](event)
    win.after_cancel.assert_called_once_with(win.after.return_value)
    factory.return_value.close.assert_called_once()
    assert win.glass_surface is None


def test_glass_is_independent_of_system_theme_and_persists(tmp_path, monkeypatch):
    monkeypatch.setattr(miniskydive_win, "_win_settings_path", lambda: tmp_path / "settings.json")
    client = miniskydive_win.MiniSkydiveWindowsClient.__new__(miniskydive_win.MiniSkydiveWindowsClient)
    client._rich_ui = False
    client._save_settings_fn = miniskydive_win._save_win_settings
    client.set_theme("glass")
    saved = miniskydive_win._load_saved_win_settings()
    assert saved["theme"] == "glass"
    for system in ("light", "dark"):
        monkeypatch.setattr(ui_theme, "detect_windows_theme", lambda: system)
        assert ui_theme.resolve_theme("auto") == system
        assert ui_theme.resolve_theme(saved["theme"]) == "glass"
        assert client._palette() == ui_theme.PALETTES["glass"]
        assert client._palette()["bar_bg"] == "#000000"
        assert set(client._palette()) == set(ui_theme.PALETTES[system])
    assert ui_i18n.tr("zh-CN", "opt_glass") == "纯液态玻璃"
    assert ui_i18n.tr("en", "opt_glass") == "Clear Glass"


def test_clear_glass_keeps_ink_opaque_and_matte_transparent():
    from PIL import Image

    frame = Image.new("RGBA", (80, 34), (0, 0, 0, 0))
    frame.paste((255, 255, 255, 0), (31, 10, 49, 25))
    frame.putpixel((16, 8), (5, 235, 110, 0))
    alpha = ui_glass._ink_alpha(frame)
    assert alpha.getpixel((0, 0)) == 0
    assert alpha.getpixel((33, 14)) == 255
    assert 0 < alpha.getpixel((30, 14)) < 255
    assert alpha.getpixel((16, 8)) >= 235


def test_switching_clear_glass_restores_opacity_and_releases_overlay(monkeypatch):
    from unittest.mock import Mock
    from types import SimpleNamespace

    user = Mock()
    user.GetParent.return_value = 101
    def get_rect(_owner, rect):
        rect._obj.right, rect._obj.bottom = 560, 52
        return True

    user.GetWindowRect.side_effect = get_rect
    monkeypatch.setattr(ui_glass.ct, "windll", SimpleNamespace(user32=user), raising=False)
    monkeypatch.setattr(ui_glass, "_enabled", lambda: True)
    monkeypatch.setattr(ui_glass._local, "engine", object(), raising=False)
    factory, ink = Mock(), Mock()
    factory.return_value.ink = None
    monkeypatch.setattr(ui_glass, "_Surface", factory)
    monkeypatch.setattr(ui_glass, "_Ink", ink)
    win = Mock()
    ui_glass.attach(win, 26, 24, .65, fill="#161B24")
    win.glass_sync()
    ui_glass.tint(win, "#000000", clear=True)
    assert win.glass_surface.ink == ink.return_value
    ink.assert_called_once_with(101, False, False)
    win.attributes.assert_called_with("-alpha", .055)
    ui_glass.tint(win, ui_theme.get_palette("light")["bar_bg"], opacity=.92)
    ink.return_value.close.assert_called_once()
    assert win.glass_surface.ink is None
    win.attributes.assert_called_with("-alpha", .92)
    ui_glass.tint(win, ui_theme.get_palette("dark")["bar_bg"], opacity=.65)
    win.attributes.assert_called_with("-alpha", .65)
    assert factory.call_count == 1


def test_light_theme_distinguishes_text_from_hint_and_lightens_bar():
    client = miniskydive_win.MiniSkydiveWindowsClient.__new__(miniskydive_win.MiniSkydiveWindowsClient)
    client.theme_pref = "light"
    palette = client._palette()
    for rgb in zip(*(ui_theme.hex_to_rgba(palette[name])[:3] for name in ("fg", "secondary", "muted", "bar_bg"))):
        assert 0 < rgb[0] < rgb[1] < rgb[2] < rgb[3]
    light_opacity = client._bar_opacity
    # The light theme should stay bright even with a black desktop underneath.
    for surface, alpha in (("bar_bg", light_opacity), ("caption_bg", light_opacity),
                           ("win_bg", client._window_opacity), ("sidebar_bg", client._window_opacity)):
        visible = ui_theme.blend_hex(palette[surface], "#000000", alpha)
        assert min(ui_theme.hex_to_rgba(visible)[:3]) >= 230
        assert alpha < 1
    client.theme_pref = "dark"
    client._palette()
    assert client._bar_opacity == .65 and client._window_opacity == .84


def test_caption_wrap_preserves_sentences_words_and_hard_breaks():
    from unittest.mock import Mock

    # Equal advances let us check break positions even on hosts without CJK fonts.
    font = Mock()
    font.getbbox.side_effect = lambda line: (0, 0, len(line), 1)
    wrap = ui_theme._caption_lines
    assert wrap("今天完成了三项任务，明天继续核对。", font, 12) == ["今天完成了三项任务，", "明天继续核对。"]
    assert len(wrap("完成工作后，明天继续核对清单。", font, 8)) == 2
    assert wrap("Start testing now", font, 10) == ["Start", "testing", "now"]
    assert wrap("A\n\nB", font, 10) == ["A", "", "B"]
    assert wrap("abcdefghij", font, 4) == ["abcd", "efgh", "ij"]
    lines = wrap("明天整理记录，完成。", font, 6)
    assert "".join(lines) == "明天整理记录，完成。"
    assert all(len(line) <= 6 and not line.startswith(("，", "。")) for line in lines)


def test_caption_ink_fits_available_width_and_renders_both_lines():
    for appearance in ("light", "dark", "glass"):
        color = ui_theme.get_palette(appearance)["fg"]
        for px in (16, 20, 24, 28, 32):
            line = ui_theme.typography("Hello", px, color, appearance=appearance)
            caption = ui_theme.typography("Hello\nHello", px, color, appearance=appearance, max_width=line.width)
            assert caption.width == line.width and caption.height > 2 * line.height
            alpha = caption.getchannel("A")
            assert alpha.crop((0, 0, line.width, line.height)).getbbox()
            assert alpha.crop((0, caption.height - line.height, line.width, caption.height)).getbbox()
            wrapped = ui_theme.typography("Hello " * 12, px, color, appearance=appearance, max_width=line.width * 3)
            assert wrapped.width <= line.width * 3 and wrapped.height > caption.height


def test_caption_refresh_updates_ink_without_resetting_click_through(monkeypatch):
    from unittest.mock import Mock, call
    from windows import ui_components

    client = miniskydive_win.MiniSkydiveWindowsClient.__new__(miniskydive_win.MiniSkydiveWindowsClient)
    client.theme_pref = "glass"
    client.p = client._palette()
    client._sp = round
    client._bar_w = 560
    client._caption_win = client._reply_win = None
    client._floating_window = Mock()
    client._panel = Mock()
    client._label = Mock()
    client._show_card = Mock()
    client._hwnd_of = Mock(return_value=123)
    client._set_click_through = Mock()
    set_image = Mock()
    monkeypatch.setattr(ui_components, "_set_image", set_image)
    monkeypatch.setattr(ui_components, "sys", Mock(platform="win32"))
    client._show_rich_caption("First")
    win = client._caption_win
    assert win.bind.call_args.args[0] == "<Map>"
    win.bind.call_args.args[1](Mock(widget=win))
    first = set_image.call_args.args[1]
    client._show_rich_caption("Second\nLine")
    assert set_image.call_args.args[1].height > first.height
    assert client._caption_text.configure.call_args_list == [call(text="First"), call(text="Second\nLine")]
    client._floating_window.assert_called_once()
    client._set_click_through.assert_called_once_with(123)


def test_typography_keeps_ink_color_and_aligned_baselines():
    # Use ASCII here so this also runs on builders without Windows CJK fonts.
    for appearance in ("light", "dark", "glass"):
        color = ui_theme.get_palette(appearance)["muted"]
        for size in (12, 15, 23, 30):
            line = ui_theme.typography("MiniSkydive", size, color, appearance=appearance)
            cap = ui_theme.typography("Mini", size, color, appearance=appearance)
            assert line.height == cap.height
            assert line.width > cap.width
            assert line.getchannel("A").getbbox()
            assert line.getchannel("A").getpixel((0, 0)) == 0
            assert line.convert("RGB").getextrema() == tuple((c, c) for c in ui_theme.hex_to_rgba(color)[:3])


def test_typography_uses_static_fallback_without_variation_axes(monkeypatch):
    from unittest.mock import Mock
    font = Mock()
    font.set_variation_by_axes.side_effect = OSError("no variation axes")
    monkeypatch.setattr(ui_theme.ImageFont, "truetype", Mock(return_value=font))
    fallback = Mock()
    monkeypatch.setattr(ui_theme, "load_pil_font", fallback)
    for latin, mono in ((False, False), (True, False), (True, True)):
        result = ui_theme._text_face.__wrapped__(52, 620, latin, mono)
        assert result is fallback.return_value
        fallback.assert_called_with(52, bold=True, mono=mono, latin=latin)


def test_caption_typography_composes_hangul_before_wrapping(monkeypatch):
    expected = "MiniSkydive 응답: 한글 자막"
    observed = []
    original = ui_theme._caption_lines

    def record_text(text, font, limit):
        observed.append(text)
        return original(text, font, limit)

    monkeypatch.setattr(ui_theme, "_caption_lines", record_text)
    precomposed = ui_theme.typography(expected, 16, "#FFFFFF", max_width=160)
    decomposed = ui_theme.typography(unicodedata.normalize("NFD", expected), 16, "#FFFFFF", max_width=160)

    assert observed == [expected, expected]
    assert precomposed.size == decomposed.size
    assert precomposed.tobytes() == decomposed.tobytes()


def test_windows_hangul_uses_malgun_gothic():
    if not (ui_theme._WINDOWS_FONTS / "malgun.ttf").is_file():
        pytest.skip("Malgun Gothic is not installed on this runner")

    font = ui_theme._text_face(64, 445, False, False, hangul=True)
    assert font.getname()[0] == "Malgun Gothic"
    assert bytes(font.getmask("가")) != bytes(font.getmask("힣"))
    assert ui_theme.typography("한", 16, "#FFFFFF").tobytes() != ui_theme.typography("글", 16, "#FFFFFF").tobytes()


def test_windows_tk_accepts_the_localized_malgun_gothic_name(monkeypatch):
    if sys.platform != "win32":
        pytest.skip("Windows Tk font enumeration")
    tkfont = pytest.importorskip("tkinter.font")
    from types import SimpleNamespace

    monkeypatch.setattr(tkfont, "families", lambda _root: ("Segoe UI", "맑은 고딕"))
    assert ui_theme.tk_hangul_family(SimpleNamespace(tk=object())) == "맑은 고딕"


def test_glass_text_shadow_is_local_and_does_not_wrap():
    from PIL import Image

    frame = Image.new("RGBA", (51, 51), (0, 0, 0, 0))
    frame.paste((255, 255, 255, 0), (24, 10, 27, 32))
    frame.paste((255, 255, 255, 0), (24, 47, 27, 51))
    alpha = ui_glass._ink_alpha(frame)
    assert alpha.getpixel((25, 0)) == 0
    assert alpha.getpixel((25, 17)) == 255
    assert alpha.getpixel((25, 32)) > alpha.getpixel((25, 9)) > 0
    assert alpha.getpixel((18, 17)) == 0


def test_excluded_tk_owner_without_glass_survives_remap(monkeypatch):
    from types import SimpleNamespace
    from unittest.mock import Mock

    user, win = Mock(), Mock()
    monkeypatch.setattr(ui_glass.sys, "platform", "win32")
    monkeypatch.setattr(ui_glass.ct, "windll", SimpleNamespace(user32=user), raising=False)
    monkeypatch.setattr(ui_glass, "_enabled", lambda: False)
    win.winfo_id.return_value = 100
    user.GetParent.side_effect = [101, 102]
    ui_glass.attach(win, 26, 24, .7, exclude=True)
    win.bind.assert_called_once_with("<Map>", win.bind.call_args.args[1], add="+")
    on_map = win.bind.call_args.args[1]
    on_map(SimpleNamespace(widget=object()))
    on_map(SimpleNamespace(widget=win))
    calls = user.SetWindowDisplayAffinity.call_args_list
    assert [(c.args[0].value, c.args[1]) for c in calls] == [(101, 0x11), (102, 0x11)]
    user.SetWindowLongW.assert_not_called()


def test_hangul_bitmaps_are_distinct_with_installed_fonts():
    candidates = [
        ui_theme._WINDOWS_FONTS / "malgun.ttf", ui_theme._WINDOWS_FONTS / "gulim.ttc",
        Path("/System/Library/Fonts/AppleSDGothicNeo.ttc"),
        Path("/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"),
        Path("/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc"),
        Path("/usr/share/fonts/google-noto-cjk/NotoSansCJK-Regular.ttc"),
        Path("/usr/share/fonts/truetype/nanum/NanumGothic.ttf"),
    ]
    if not any(path.is_file() for path in candidates):
        pytest.skip("No Korean font available")
    for bold in (True, False):
        first, second = [ui_theme.typography(c, 20, "#FFFFFF", bold=bold) for c in "한글"]
        assert first.getbbox() and second.getbbox()
        assert first.tobytes() != second.tobytes()


def test_mixed_cjk_uses_both_faces_during_wrapping_and_drawing(monkeypatch):
    chinese = ui_theme._text_face(64, 445, False, False, hangul=False)
    korean = ui_theme._text_face(64, 445, False, False, True)
    if not all(isinstance(face, ui_theme.ImageFont.FreeTypeFont) for face in (chinese, korean)):
        pytest.skip("Mixed-script runs require two FreeType faces")
    original = ui_theme.ImageDraw.ImageDraw.text
    calls = []

    def record(draw, xy, text, **kw):
        calls.append((text, kw["font"]))
        return original(draw, xy, text, **kw)

    monkeypatch.setattr(ui_theme.ImageDraw.ImageDraw, "text", record)
    image = ui_theme.typography("简体한글", 16, "#FFFFFF", max_width=42)
    assert image.width <= 42
    assert "".join(run for run, _ in calls) == "简体한글"
    for run, face in calls:
        assert face is (korean if ui_theme.has_hangul(run) else chinese)


def test_entry_font_switches_even_when_bar_cache_key_is_unchanged():
    from unittest.mock import Mock

    client = miniskydive_win.MiniSkydiveWindowsClient.__new__(miniskydive_win.MiniSkydiveWindowsClient)
    client.p = ui_theme.get_palette("light")
    client._sp = round
    client._bar_w, client._bar_h = 560, 52
    client._korean_face = "Malgun Gothic"
    client.ui_language_pref = "en"
    client.live_on = True
    client.status_label = "Listening"
    client._active_drawer = None
    client.root, client.entry, client._mic, client._draft = Mock(), Mock(), Mock(), Mock()
    client.root.focus_get.return_value = client.entry
    client._status_visual = Mock(return_value=("Listening", "sky", False, True))
    client._last_bar = ("Listening", "sky", False, True, True, True, True, "en", True, None, False, client.p["bar_bg"])
    for text in ("abc", "中文", "中文한", "글", "abc"):
        client._draft.get.return_value = text
        client._redraw_rich_bar()
    assert [c.kwargs["font"][0] for c in client.entry.configure.call_args_list] == [
        "Segoe UI", "Malgun Gothic", "Segoe UI",
    ]


def test_short_title_composes_before_truncation():
    title = "한글" * 18
    short = miniskydive_win.MiniSkydiveWindowsClient._short_title
    assert short(unicodedata.normalize("NFD", title)) == title[:19] + "…" + title[-10:]


def test_legacy_entry_switches_on_focus_and_key_release(monkeypatch):
    class TkStub(miniskydive_win._HeadlessTkStub):
        class Entry(miniskydive_win._HeadlessTkStub._Widget):
            def bind(self, event, handler):
                self.config_kwargs[event] = handler

    monkeypatch.setattr(miniskydive_win, "tk_hangul_family", lambda root: "Malgun Gothic")
    monkeypatch.setattr(miniskydive_win, "_load_saved_win_settings", lambda: {})
    client = miniskydive_win.MiniSkydiveWindowsClient("ws://127.0.0.1:8790/v1/session", tk_module=TkStub, safe_ui=True)
    try:
        entry = client.entry
        assert entry.config_kwargs["font"] == ("Segoe UI", 10)
        entry.insert(0, "한글")
        entry.config_kwargs["<FocusIn>"](None)
        assert entry.config_kwargs["font"] == ("Malgun Gothic", 10)
        entry.insert(0, "中文")
        entry.config_kwargs["<KeyRelease>"](None)
        assert entry.config_kwargs["font"] == ("Segoe UI", 10)
    finally:
        client._quit_app()


def test_mixed_cjk_with_legacy_latin1_bitmap(monkeypatch):
    from PIL import ImageFont

    bitmap = getattr(ImageFont, "load_default_imagefont", ImageFont.load_default)()
    assert not isinstance(bitmap, ImageFont.FreeTypeFont)
    monkeypatch.setattr(ui_theme, "_text_face", lambda *args, **kwargs: bitmap)
    actual = ui_theme.typography("中한", 16, "#FFFFFF", max_width=48)
    expected = ui_theme.typography("??", 16, "#FFFFFF", max_width=48)
    assert actual.getbbox() and actual.tobytes() == expected.tobytes()


def test_windows_ui_tick_reschedules_after_callback_failure():
    import queue
    import threading
    from unittest.mock import Mock

    client = miniskydive_win.MiniSkydiveWindowsClient.__new__(miniskydive_win.MiniSkydiveWindowsClient)
    client.root = Mock()
    client.stop_flag = threading.Event()
    client.ui_queue = queue.Queue()
    client.ui_queue.put(("ui_callback", Mock(side_effect=RuntimeError("callback failed"))))
    with pytest.raises(RuntimeError, match="callback failed"):
        client._ui_tick()
    client.root.after.assert_called_once_with(40, client._ui_tick)
    assert client._tick_after_id is client.root.after.return_value
