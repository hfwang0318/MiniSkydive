import os
import sys
from pathlib import Path
from unittest.mock import Mock

import pytest

ROOT = str(Path(__file__).resolve().parents[1])
if ROOT not in sys.path:
    sys.path.insert(0, ROOT)

from windows.microphones import inputs, resolve, rates, level, can_send


def test_input_selection_handles_reordered_indices():
    rows = [{"name": "speaker", "max_input_channels": 0, "hostapi": 0},
            {"name": "BT", "max_input_channels": 1, "hostapi": 0, "default_samplerate": 32000}]
    devices = inputs(rows, [{"name": "WASAPI"}])
    assert len(devices) == 1
    key = next(iter(devices))
    assert resolve(devices, key) == 1
    assert resolve(inputs(rows[::-1], [{"name": "WASAPI"}]), key) == 0
    assert resolve({}, "") is None
    with pytest.raises(LookupError):
        resolve({}, key)
    assert rates(rows[1]) == [24000, 32000, 48000, 44100, 16000]


def test_meter_and_privacy():
    assert level(bytes(200)) == 0
    assert level(b"\x00\x80" * 32) == 100
    assert can_send(True, False, False)
    assert not can_send(True, False, True)
    assert not can_send(True, True, False)
    assert not can_send(False, False, False)


def test_local_meter_never_uses_live_callback_and_releases_stream(monkeypatch):
    import time
    from types import SimpleNamespace
    from windows.microphones import Microphone

    mic = Microphone({"mic_input": "Test · MME"})
    original = mic.generation
    events = []

    class Stream:
        def __init__(self, **kw):
            self.callback = kw["callback"]
            assert kw["device"] == 0

        def __enter__(self):
            assert not mic.enabled(True)
            self.callback(b"\x00\x40" * 128)
            events.append(mic.peak)
            mic.local(True)
            return self

        def __exit__(self, *_):
            events.append("closed")

    row = {"name": "Test", "max_input_channels": 1, "hostapi": 0}
    sd = SimpleNamespace(query_devices=lambda *a, **kw: row if kw else [row],
                         query_hostapis=lambda: [{"name": "MME"}], RawInputStream=Stream)
    monkeypatch.setitem(sys.modules, "sounddevice", sd)
    mic.local(True)
    for _ in range(100):
        if not mic.busy:
            break
        time.sleep(.01)
    assert events == [50, "closed"]
    assert not mic.current(True, original)
    assert mic.enabled(True)
    mic.update("", True)
    assert not mic.enabled(True)


def test_removed_input_requires_same_device_on_retry():
    from types import SimpleNamespace
    from windows.microphones import Microphone

    rows = [{"name": "Other", "hostapi": 0, "max_input_channels": 1}]
    sd = SimpleNamespace(query_devices=lambda *a, **kw: rows[a[0]] if kw else rows,
                         query_hostapis=lambda: [{"name": "WASAPI"}])
    mic = Microphone({"mic_input": "Headset · WASAPI"})
    with pytest.raises(LookupError):
        mic.route(sd)
    mic.retry()
    rows.append({"name": "Headset", "hostapi": 0, "max_input_channels": 1})
    assert mic.route(sd)[0] == 1


def test_muted_status_does_not_override_active_task():
    from windows.ui_components import RichWindowsUIMixin
    from windows.microphones import Microphone
    from types import SimpleNamespace
    app = SimpleNamespace(p={"amber": "amber", "cyan_text": "blue"}, _lang=lambda: "en",
                          microphone=Microphone({"mic_muted": True}), live_on=True,
                          tasks_history=[], _t=lambda k: k)
    assert RichWindowsUIMixin._status_visual(app, "Listening") == ("mic_off", "amber", False, False)
    app.tasks_history.append({"state": "active"})
    assert RichWindowsUIMixin._status_visual(app, "Listening")[2]


def test_same_name_on_one_host_is_not_an_identity():
    rows = [{"name": "USB", "hostapi": host, "max_input_channels": 1} for host in (0, 1, 0)]
    devices = inputs(rows, [{"name": "MME"}, {"name": "WASAPI"}])
    assert devices == {"USB · WASAPI": 1}
    with pytest.raises(LookupError):
        resolve(devices, "USB · MME")


def walk(parent):
    for child in parent.winfo_children():
        yield child
        yield from walk(child)


@pytest.fixture
def desktop(tmp_path, monkeypatch):
    if sys.platform != "win32" or not os.getenv("MINISKYDIVE_UI_TEST"):
        pytest.skip("requires an interactive Windows desktop")
    from windows import miniskydive_win as ui
    monkeypatch.setattr(ui, "_win_settings_path", lambda: tmp_path / "settings.json")
    opener = Mock()
    opener.open.side_effect = OSError("offline")
    monkeypatch.setattr(ui, "_NO_PROXY_OPENER", opener)
    app = ui.MiniSkydiveWindowsClient("ws://test.invalid/v1/session")
    try:
        app.root.update()
        yield app
    finally:
        app.stop_flag.set()
        app.root.destroy()


def test_mute_without_pausing_and_device_menu(desktop, monkeypatch):
    app = desktop
    app.microphone.devices = {"Test · WASAPI": 1}
    app._open_rich_settings_dialog(active_tab="microphone")
    app.root.update()
    labels = [w for w in walk(app._settings_win) if w.winfo_class() == "Label"]
    mute = next(w for w in labels if w["text"] == app._t("mic_mute"))
    switch = mute.master.winfo_children()[-1]
    switch.event_generate("<ButtonRelease-1>", x=4, y=4)
    assert app.microphone.muted and app.live_on
    refresh = next(w for w in labels if w["text"] == app._t("mic_refresh"))
    picker = refresh.master.winfo_children()[-1]
    monkeypatch.setattr(app.tk.Menu, "tk_popup", lambda menu, x, y: menu.invoke(1))
    picker.event_generate("<ButtonRelease-1>", x=4, y=4)
    assert app._load_settings_fn()["mic_input"] == "Test · WASAPI"
    assert app._load_settings_fn()["mic_muted"] is True
