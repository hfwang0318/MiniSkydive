"""Regression tests for skipping redundant JPEG decode on identical Linux screen frames."""
from __future__ import annotations

import io
import sys
from pathlib import Path

import pytest
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from linux import miniskydive_linux  # noqa: E402


def _make_jpeg(color: tuple[int, int, int]) -> bytes:
    buf = io.BytesIO()
    Image.new("RGB", (128, 72), color).save(buf, format="JPEG", quality=70)
    return buf.getvalue()


def test_compute_screen_frame_change_skips_decode_for_paused_and_identical_frames(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    open_calls = 0
    real_open = miniskydive_linux.Image.open

    def _counting_open(*args, **kwargs):
        nonlocal open_calls
        open_calls += 1
        return real_open(*args, **kwargs)

    monkeypatch.setattr(miniskydive_linux.Image, "open", _counting_open)

    frame_a = _make_jpeg((20, 30, 40))
    frame_a_copy = bytes(bytearray(frame_a))
    frame_b = _make_jpeg((220, 210, 200))

    # 1. When live streaming is paused, skip JPEG decode completely.
    gray0, ratio0 = miniskydive_linux._compute_screen_frame_change(frame_a, None, None, live_on=False)
    assert gray0 is None
    assert ratio0 == 0.0
    assert open_calls == 0

    # 2. First live frame decodes once and reports full change (1.0).
    gray1, ratio1 = miniskydive_linux._compute_screen_frame_change(frame_a, None, None, live_on=True)
    assert gray1 is not None and gray1.shape == (36, 64)
    assert ratio1 == 1.0
    assert open_calls == 1

    # 3. Same bytes object skips decode and reuses previous grayscale buffer.
    gray2, ratio2 = miniskydive_linux._compute_screen_frame_change(frame_a, frame_a, gray1, live_on=True)
    assert gray2 is gray1
    assert ratio2 == 0.0
    assert open_calls == 1

    # 4. Freshly allocated identical JPEG bytes also skip decode.
    gray3, ratio3 = miniskydive_linux._compute_screen_frame_change(frame_a_copy, frame_a, gray1, live_on=True)
    assert gray3 is gray1
    assert ratio3 == 0.0
    assert open_calls == 1

    # 5. Changed frame decodes and computes a non-zero diff ratio.
    gray4, ratio4 = miniskydive_linux._compute_screen_frame_change(frame_b, frame_a, gray1, live_on=True)
    assert gray4 is not None and gray4 is not gray1
    assert ratio4 > 0.5
    assert open_calls == 2


@pytest.mark.parametrize("change", ["display_id", "display_bounds", "width", "height", "reset", "external", "pause", "same"])
def test_screen_loop_rechecks_baseline_after_capture(monkeypatch, change):
    import asyncio
    import json
    import queue
    import threading
    from dataclasses import replace
    from types import SimpleNamespace
    from unittest.mock import AsyncMock

    async def run():
        mod = miniskydive_linux
        client = SimpleNamespace(stop_flag=threading.Event(), live_on=True, display_target="auto",
                                 ui_queue=queue.Queue(), max_edge=128, jpeg_quality=70)
        ws = SimpleNamespace(send=AsyncMock())
        frames = mod._FramePublisher(ws, 0)
        frame = mod.ScreenFrame(jpeg_bytes=_make_jpeg((20, 30, 40)), width=128, height=72,
                                display_id="1", display_bounds=(0, 0, 128, 72))
        overrides = {"display_id": "2", "display_bounds": (-128, 0, 128, 72), "width": 127, "height": 71}

        async def capture(*args, **kwargs):
            if frames.latest is None:
                return frame
            client.stop_flag.set()
            if change == "reset":
                frames.latest = None
            elif change == "external":
                await frames.publish(frame, "media.frame.result")
            elif change == "pause":
                client.live_on = False
            elif change in overrides:
                return replace(frame, **{change: overrides[change]})
            return frame

        monkeypatch.setattr(mod, "asyncio", SimpleNamespace(to_thread=capture, sleep=AsyncMock()))
        await mod.MiniSkydiveLinuxClient._screen_loop(client, frames)
        sent = [json.loads(call.args[0]) for call in ws.send.await_args_list if isinstance(call.args[0], str)]
        ratios = [msg["data"]["change_ratio"] for msg in sent if msg["type"] == "media.frame.meta"]
        assert ratios == ([1.0] if change in ("pause", "same") else [1.0, 1.0])

    asyncio.run(run())
