"""Regression tests for Linux HUD ink label parsing, positioning, expiration, and clearing."""
from __future__ import annotations

import sys
import time
from pathlib import Path
from unittest.mock import Mock

import pytest

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from linux.miniskydive_linux import (  # noqa: E402
    _MAX_POSITIONED_INK_LABELS,
    MiniSkydiveLinuxClient,
    _HeadlessLinuxTkStub,
    _parse_ink_command,
    _resolve_hex_color,
    _tk_pos,
    INK_PALETTE,
)


@pytest.fixture
def make_client(request):
    def create(tk_module=_HeadlessLinuxTkStub):
        client = MiniSkydiveLinuxClient("ws://127.0.0.1:8765/v1/session", tk_module=tk_module)
        request.addfinalizer(client._quit_app)
        # Tests drive ticks explicitly, without concurrent timer callbacks.
        client.root.after = Mock(return_value=None)
        return client

    return create


def test_tk_pos_uses_absolute_offsets_on_all_displays():
    assert _tk_pos(-960, 270) == "+-960+270"
    assert _tk_pos(120, -340) == "+120+-340"
    assert _tk_pos(0, 0) == "+0+0"


def test_resolve_hex_color_validates_palette_and_hex() -> None:
    from skydive_agent.actions.parser import _INK_COLORS

    assert _INK_COLORS <= INK_PALETTE.keys()
    assert _resolve_hex_color("sky") == "#38BDF8"
    assert _resolve_hex_color("  AMBER ") == "#FFB547"
    assert _resolve_hex_color("#12aBcD") == "#12aBcD"
    assert _resolve_hex_color("#ZZZZZZ") == "#FF685C"
    assert _resolve_hex_color("unknown-color", default="#22D3EE") == "#22D3EE"
    assert _resolve_hex_color(None) == "#FF685C"


def test_parse_ink_command_normalizes_labels_captions_and_clear() -> None:
    assert _parse_ink_command({"shape": "clear"}, 1920, 1080) == {"op": "clear"}

    cap = _parse_ink_command({"shape": "caption", "params": {"text": "  Hello  "}, "ttl_ms": 5000}, 1920, 1080)
    assert cap == {"op": "caption", "text": "Hello", "ttl_ms": 5000}

    # Unpositioned label falls back to bottom caption bar instead of anchoring at (0, 0).
    unpos = _parse_ink_command({"shape": "label", "params": {"text": "Banner"}}, 1920, 1080)
    assert unpos == {"op": "caption", "text": "Banner", "ttl_ms": 10000}

    # Normalized coordinates map directly to screen space.
    norm_lbl = _parse_ink_command(
        {"shape": "label", "color": "mint", "ttl_ms": 6000, "params": {"nx": 0.5, "ny": 0.25, "text": "Submit"}},
        1920,
        1080,
    )
    assert norm_lbl == {
        "op": "label",
        "x": 960,
        "y": 270,
        "text": "Submit",
        "color": "#34D399",
        "bg": True,
        "ttl_s": 6.0,
    }

    # Frame-pixel coordinates rescale to screen space and guard non-numeric values.
    px_lbl = _parse_ink_command(
        {
            "shape": "label",
            "color": "#00FFAA",
            "ttl_ms": "bad",
            "params": {"x": 320, "y": 180, "frame_w": 640, "frame_h": 360, "text": "Click here", "bg": False},
        },
        1920,
        1080,
    )
    assert px_lbl == {
        "op": "label",
        "x": 960,
        "y": 540,
        "text": "Click here",
        "color": "#00FFAA",
        "bg": False,
        "ttl_s": 10.0,
    }

    assert _parse_ink_command({"shape": "label", "params": {"nx": 0.5, "ny": 0.5, "text": "   "}}, 1920, 1080) is None

    # Non-positive frame_w / frame_h falls back to screen dimensions instead of dividing by 1.
    zero_fw = _parse_ink_command(
        {"shape": "label", "params": {"x": 480, "y": 270, "frame_w": 0, "frame_h": -1, "text": "Fallback"}},
        1920,
        1080,
    )
    assert zero_fw is not None and (zero_fw["x"], zero_fw["y"]) == (480, 270)


def test_linux_client_renders_expires_and_clears_positioned_ink_labels(make_client) -> None:
    client = make_client()
    client.origin_x, client.origin_y, client.screen_w, client.screen_h = (-1920, 0, 1920, 1080)

    # 1. Positioned label opens a borderless topmost window at the multi-monitor negative origin.
    client.ui_queue.put(
        (
            "ink",
            {
                "shape": "label",
                "color": "sky",
                "ttl_ms": 5000,
                "params": {"nx": 0.5, "ny": 0.25, "text": "Target button"},
            },
        )
    )
    client._ui_tick()
    assert len(client._positioned_label_wins) == 1
    win, _exp = client._positioned_label_wins[0]
    assert win.config_kwargs["geometry"] == "+-960+270"
    assert win.config_kwargs["highlightbackground"] == "#38BDF8"

    # 2. Expired labels are destroyed on the next UI tick.
    client._positioned_label_wins[0] = (win, time.monotonic() - 1.0)
    client._ui_tick()
    assert client._positioned_label_wins == []

    # 3. `ink.draw` clear and Stop button both clear active positioned labels and caption.
    client.ui_queue.put(
        (
            "ink",
            {
                "shape": "label",
                "color": "amber",
                "ttl_ms": 8000,
                "params": {"nx": 0.2, "ny": 0.3, "text": "Step 1"},
            },
        )
    )
    client._ui_tick()
    assert len(client._positioned_label_wins) == 1

    client.ui_queue.put(("ink", {"shape": "clear"}))
    client._ui_tick()
    assert client._positioned_label_wins == []

    client.ui_queue.put(
        (
            "ink",
            {
                "shape": "label",
                "color": "coral",
                "ttl_ms": 8000,
                "params": {"nx": 0.4, "ny": 0.4, "text": "Step 2"},
            },
        )
    )
    client._ui_tick()
    assert len(client._positioned_label_wins) == 1
    client._on_stop_clicked()
    assert client._positioned_label_wins == []


def test_positioned_label_clamps_by_widget_size_and_caps_window_count(make_client) -> None:
    destroyed: list[int] = []

    class _SizedTkStub(_HeadlessLinuxTkStub):
        _seq = 0

        class _SizedWidget(_HeadlessLinuxTkStub._Widget):
            def __init__(self, *_a, **_kw) -> None:
                super().__init__(*_a, **_kw)
                _SizedTkStub._seq += 1
                self.wid = _SizedTkStub._seq

            def winfo_reqwidth(self) -> int:
                return 260

            def winfo_reqheight(self) -> int:
                return 52

            def destroy(self) -> None:
                destroyed.append(self.wid)

        Toplevel = _SizedWidget

    client = make_client(_SizedTkStub)
    client.origin_x, client.origin_y, client.screen_w, client.screen_h = (0, 0, 1920, 1080)

    # Wide label anchored at the bottom-right corner stays completely inside screen bounds.
    client.ui_queue.put(
        (
            "ink",
            {
                "shape": "label",
                "color": "sky",
                "ttl_ms": 5000,
                "params": {"nx": 1.0, "ny": 1.0, "text": "Long label near edge"},
            },
        )
    )
    client._ui_tick()
    assert len(client._positioned_label_wins) == 1
    first_win = client._positioned_label_wins[0][0]
    assert first_win.config_kwargs["geometry"] == "+1652+1020"

    # Flooding labels caps active Toplevel count and destroys the oldest evicted window.
    for i in range(_MAX_POSITIONED_INK_LABELS + 2):
        client.ui_queue.put(
            (
                "ink",
                {
                    "shape": "label",
                    "ttl_ms": 5000,
                    "params": {"nx": 0.2, "ny": 0.2, "text": f"Item {i}"},
                },
            )
        )
    client._ui_tick()
    assert len(client._positioned_label_wins) == _MAX_POSITIONED_INK_LABELS
    assert first_win.wid in destroyed


def test_invalid_and_partial_label_arguments():
    assert _parse_ink_command(None, 100, 100) is None
    for shape in ("label", "caption"):
        assert _parse_ink_command({"shape": shape, "params": {"text": None}}, 100, 100) is None
    for params in ({"nx": 0.1}, {"y": 30}, {"nx": 0.3, "y": 30}):
        cmd = {"shape": "label", "params": dict(params, text="Info"), "ttl_ms": 10**400}
        assert _parse_ink_command(cmd, 100, 100) == {"op": "caption", "text": "Info", "ttl_ms": 10000}


def test_stop_filters_queued_ink_but_preserves_new_labels(make_client):
    client = make_client()
    ink = {"shape": "label", "params": {"text": "old", "x": 10, "y": 20}}
    client.ui_queue.put(("ink", ink))
    client.ui_queue.put(("display_bounds", (-400, 10, 400, 300)))
    client._on_stop_clicked()
    client.ui_queue.put(("ink", {**ink, "color": "mint"}))
    client._ui_tick()
    [(win, _)] = client._positioned_label_wins
    assert win.config_kwargs["geometry"] == "+-390+30"
    assert win.config_kwargs["highlightbackground"] == INK_PALETTE["mint"]


def test_positioned_label_falls_back_when_click_through_fails(make_client, monkeypatch):
    from types import SimpleNamespace
    from linux import miniskydive_linux

    client = make_client()
    win = Mock(winfo_id=Mock(return_value=42), winfo_reqwidth=Mock(return_value=80),
               winfo_reqheight=Mock(return_value=40))
    client.tk = SimpleNamespace(__name__="tkinter", Toplevel=Mock(return_value=win), Label=Mock())
    client._show_caption = Mock()
    monkeypatch.setattr(miniskydive_linux, "_try_make_x11_window_click_through", lambda xid: False)
    client._show_positioned_label({"text": "a" * 500}, time.monotonic() + 5)
    assert not client._positioned_label_wins
    assert client.tk.Label.call_args.kwargs["text"] == "a" * 240
    assert client.tk.Label.call_args.kwargs["justify"] == "left"
    win.withdraw.assert_called_once()
    win.deiconify.assert_called_once()
    win.destroy.assert_called_once()
    client._show_caption.assert_called_once_with("a" * 240, 10000)


def test_ui_tick_reschedules_after_error(make_client):
    client = make_client()
    client._apply_ink = Mock(side_effect=RuntimeError("bad widget"))
    client.ui_queue.put(("ink", {}))
    with pytest.raises(RuntimeError):
        client._ui_tick()
    client.root.after.assert_called_once_with(35, client._ui_tick)


def test_headless_timers_cancel_on_request_and_destroy():
    root = _HeadlessLinuxTkStub.Tk()
    first = root.after(60000, Mock())
    second = root.after(60000, Mock())
    root.after_cancel(first)
    assert first.finished.is_set() and not second.finished.is_set()
    root.destroy()
    assert second.finished.is_set() and root.after(1, Mock()) is None


@pytest.mark.parametrize("extension,x_error,expected", [(False, False, False), (True, True, False), (True, False, True)])
def test_x11_click_through_requires_shape_and_successful_sync(monkeypatch, extension, x_error, expected):
    from types import SimpleNamespace
    from linux import miniskydive_linux as linux

    x11, xext = Mock(), Mock()
    x11.XOpenDisplay.return_value = 21
    xext.XShapeQueryExtension.return_value = extension
    x11.XSetErrorHandler.return_value = None

    def sync(display, _discard):
        if x_error:
            callback = x11.XSetErrorHandler.call_args.args[0]
            linux.ctypes.cast(callback, linux._X11_ERR_HANDLER_TYPE)(display, None)

    x11.XSync.side_effect = sync
    monkeypatch.setattr(linux, "sys", SimpleNamespace(platform="linux"))
    monkeypatch.setenv("DISPLAY", ":1")
    monkeypatch.setattr(linux.ctypes.cdll, "LoadLibrary", Mock(side_effect=[x11, xext]))
    assert linux._try_make_x11_window_click_through(17) is expected
    assert xext.XShapeCombineRectangles.called == extension
    x11.XCloseDisplay.assert_called_once_with(21)
