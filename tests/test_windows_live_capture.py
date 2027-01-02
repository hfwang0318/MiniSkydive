"""Offline regression tests for Windows screen change detection and JPEG encoding."""
from __future__ import annotations

import io
import sys
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock

from PIL import Image

from skydive_agent.actions import windows_executor as executor

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from windows import miniskydive_win as win


def test_unchanged_live_frames_skip_jpeg_but_still_send_heartbeat(monkeypatch):
    image = executor.WindowsScreenImage(Image.new("RGB", (128, 72), "white"), (0, 0, 1920, 1080), "1")
    grab = Mock(return_value=image)
    monkeypatch.setattr(win, "capture_windows_image", grab)
    clock = SimpleNamespace(now=0.0)
    monkeypatch.setattr(win, "time", SimpleNamespace(monotonic=lambda: clock.now))
    encode = Mock(wraps=image.encode)
    monkeypatch.setattr(executor.WindowsScreenImage, "encode", encode)
    stream = win._LiveScreenCapture()

    def capture(at):
        clock.now = at
        return stream.capture(max_edge=128, jpeg_quality=58, display_target="auto")

    with monkeypatch.context() as m:
        m.setattr(Image, "open", Mock(side_effect=AssertionError("live diff decoded a JPEG")))
        first, ratio = capture(0.0)
        assert ratio == 1
        for t in (0.24, 0.48, 1.99):
            assert capture(t) is None
        assert encode.call_count == 1
        heartbeat, ratio = capture(2.0)
        assert heartbeat.jpeg_bytes == first.jpeg_bytes and ratio == 0
        image.rgb.paste("black", (0, 0, 64, 36))
        changed, ratio = capture(2.24)
        assert changed.jpeg_bytes != first.jpeg_bytes and ratio > 0.005
        assert encode.call_count == 3
    with Image.open(io.BytesIO(first.jpeg_bytes)) as decoded:
        assert decoded.size == (128, 72) and decoded.format == "JPEG"
    assert first.display_bounds == image.display_bounds and first.display_id == "1"
    grab.assert_called_with(max_edge=128, display_target="auto")


def test_identical_pixels_on_another_monitor_and_explicit_capture_are_sent(monkeypatch):
    rgb = Image.new("RGB", (128, 72), "black")
    first = executor.WindowsScreenImage(rgb, (0, 0, 1920, 1080), "1")
    second = executor.WindowsScreenImage(rgb, (-1920, 0, 1920, 1080), "2")
    moved = executor.WindowsScreenImage(rgb, (-1920, -200, 1920, 1080), "2")
    monkeypatch.setattr(win, "capture_windows_image", Mock(side_effect=[first, second, moved]))
    stream = win._LiveScreenCapture()
    for expected in (first, second, moved):
        frame, ratio = stream.capture(max_edge=128, jpeg_quality=58, display_target="auto")
        assert frame.display_id == expected.display_id and frame.display_bounds == expected.display_bounds
        assert ratio == 1
    monkeypatch.setattr(executor, "capture_windows_image", Mock(return_value=moved))
    forced = executor.capture_windows_screen(max_edge=128, jpeg_quality=58, seq=87, display_target="2")
    assert forced.seq == 87 and forced.jpeg_bytes == frame.jpeg_bytes
    assert forced.display_bounds == moved.display_bounds
