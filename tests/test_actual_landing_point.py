"""Tests for returning actual pointer landing points and drawing the crosshair at that point."""
from __future__ import annotations

import asyncio
import base64
import io
import json
import math
from typing import Any, AsyncIterator

from PIL import Image
from starlette.testclient import TestClient

from skydive_agent.actions.executor import CallbackExecutor, MacOSExecutor
from skydive_agent.actions.parser import parse_action_line
from skydive_agent.agent.runtime import SkyDiveRuntime
from skydive_agent.api.server import create_app
from skydive_agent.api.skydive_session import MEDIA_HEADER, _parse_actual_point
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AppConfig, VADConfig
from skydive_agent.context.history_store import HistoryStore
from skydive_agent.llm.client import LLMCallResult
from skydive_agent.types import ActionResult, ScreenFrame


def _jpeg(width: int, height: int, color: tuple[int, int, int]) -> bytes:
    buf = io.BytesIO()
    Image.new("RGB", (width, height), color).save(buf, format="JPEG", quality=85)
    return buf.getvalue()


def _red_pixels_near(im: Image.Image, cx: int, cy: int, radius: int = 22) -> int:
    count = 0
    for y in range(max(0, cy - radius), min(im.height, cy + radius + 1)):
        for x in range(max(0, cx - radius), min(im.width, cx + radius + 1)):
            r, g, b = im.getpixel((x, y))[:3]
            if r > 170 and r > g + 70 and r > b + 70:
                count += 1
    return count


def _last_image_b64(messages: list[dict[str, Any]]) -> str:
    content = messages[-1]["content"]
    assert isinstance(content, list), "expected multimodal user message with an image"
    for part in reversed(content):
        if isinstance(part, dict) and part.get("type") == "image_url":
            return str(part["image_url"]["url"]).split(",", 1)[1]
    raise AssertionError("no image_url part attached")


def _prompt_text(messages: list[dict[str, Any]]) -> str:
    content = messages[-1]["content"]
    if isinstance(content, str):
        return content
    return "\n".join(str(p.get("text", "")) for p in content if isinstance(p, dict))


def test_parse_actual_point_handles_valid_clamped_and_malformed_payloads() -> None:
    actual, norm, display = _parse_actual_point(
        {"actual_point": {"x": 735.0, "y": 478.0, "display": 2, "nx": 0.25, "ny": 0.75}}
    )
    assert actual == (735.0, 478.0)
    assert norm == (0.25, 0.75)
    assert display == 2

    _, clamped, _ = _parse_actual_point({"actual_point": {"nx": 2.0, "ny": -1.0}})
    assert clamped == (1.0, 0.0)

    assert _parse_actual_point({"ok": True}) == (None, None, None)
    assert _parse_actual_point({"actual_point": {"x": True, "y": "10"}}) == (None, None, None)
    assert _parse_actual_point({"actual_point": {"x": math.nan, "y": 1.0}}) == (None, None, None)


def test_annotate_pointer_marker_prefers_actual_landing_point_over_requested() -> None:
    base = ScreenFrame(
        jpeg_bytes=_jpeg(600, 400, (20, 24, 32)),
        width=600,
        height=400,
        seq=1,
    )
    click = parse_action_line("click 300 100")
    assert click is not None

    # Requested target is (300, 100), but the executor reports landing at normalized (0.25, 0.75)
    # -> pixel (150, 299) on this 600x400 frame.
    result = ActionResult(
        command=click,
        ok=True,
        actual_point=(735.0, 478.0),
        actual_point_norm=(0.25, 0.75),
        actual_display_id=1,
    )
    annotated, marker_pt = SkyDiveRuntime._annotate_pointer_marker(
        base, [result], coord_space="pixel"
    )
    assert annotated is not None
    assert marker_pt == (150, 299)
    with Image.open(io.BytesIO(annotated.jpeg_bytes)) as im:
        rgb = im.convert("RGB")
        assert _red_pixels_near(rgb, 150, 299) > 0
        assert _red_pixels_near(rgb, 300, 100) == 0

    # Legacy/local results without actual_point keep the requested coordinate fallback.
    fallback = ActionResult(command=click, ok=True)
    annotated_fb, marker_fb = SkyDiveRuntime._annotate_pointer_marker(
        base, [fallback], coord_space="pixel"
    )
    assert annotated_fb is not None
    assert marker_fb == (300, 100)
    with Image.open(io.BytesIO(annotated_fb.jpeg_bytes)) as im:
        rgb = im.convert("RGB")
        assert _red_pixels_near(rgb, 300, 100) > 0

    # Normalized model coordinate mode reports the crosshair in 0..1000 units.
    norm_click = parse_action_line("click 500 250")
    assert norm_click is not None
    annotated_n, marker_n = SkyDiveRuntime._annotate_pointer_marker(
        base,
        [ActionResult(command=norm_click, ok=True, actual_point_norm=(0.25, 0.75))],
        coord_space="normalized",
    )
    assert annotated_n is not None
    assert marker_n == (250, 750)


def test_local_executor_reports_pointer_landing_point() -> None:
    from skydive_agent.actions.executor import get_macos_logical_bounds

    frame = ScreenFrame(jpeg_bytes=b"x", width=1000, height=500, seq=1)
    exe = MacOSExecutor(coord_space="pixel")
    click = parse_action_line("click 500 250")
    assert click is not None
    actual, norm = exe._pointer_landing(click, frame)
    assert actual is not None and norm is not None
    ox, oy, lw, lh = get_macos_logical_bounds()
    assert abs(actual[0] - (ox + 0.5 * lw)) < 0.01
    assert abs(actual[1] - (oy + 0.5 * lh)) < 0.01
    assert abs(norm[0] - 0.5) < 1e-6 and abs(norm[1] - 0.5) < 1e-6

    drag = parse_action_line("drag 0 0 1000 500")
    assert drag is not None
    _, drag_norm = exe._pointer_landing(drag, frame)
    assert drag_norm is not None
    assert abs(drag_norm[0] - 1.0) < 1e-6 and abs(drag_norm[1] - 1.0) < 1e-6

    press = parse_action_line("press space")
    assert press is not None
    assert exe._pointer_landing(press, frame) == (None, None)


class _ClickLLM:
    def __init__(self) -> None:
        self.last_usage: dict[str, Any] = {}
        self.last_ttft_ms = 1.0
        self.fast_messages: list[list[dict[str, Any]]] = []

    async def stream_fast_action(self, messages: list[dict[str, Any]]) -> AsyncIterator[str]:
        self.fast_messages.append(list(messages))
        if len(self.fast_messages) == 1:
            yield "click 320 180\n"
        else:
            yield 'done "clicked"\n'

    async def reflect_low_thinking(self, messages: list[dict[str, Any]]) -> LLMCallResult:
        return LLMCallResult(
            content=json.dumps({"task_completed": True, "should_continue": False, "next_action_plan": ""}),
            elapsed_ms=2.0,
        )

    async def aclose(self) -> None:
        return None


def test_computer_command_results_actual_point_drives_crosshair(tmp_path) -> None:
    old_jpg = _jpeg(640, 360, (20, 30, 40))
    fresh_jpg = _jpeg(640, 360, (205, 205, 205))

    cfg = AppConfig(vad=VADConfig(backend="energy"))
    cfg.context.runs_dir = str(tmp_path)
    cfg.agent.post_action_settle_ms = 0
    cfg.agent.post_action_fresh_timeout_ms = 600
    llm = _ClickLLM()
    rt = SkyDiveRuntime(cfg, llm=llm, asr=MockASR(), history=HistoryStore(tmp_path, session_id="ff-base"))
    app = create_app(runtime=rt)

    with TestClient(app) as client:
        with client.websocket_connect("/v1/session") as ws:
            ws.send_json({
                "type": "session.create",
                "id": "c1",
                "ts": 0.0,
                "data": {
                    "client": "Skydive-Agent.app/0.3",
                    "displays": [{"id": 1, "width_pt": 640, "height_pt": 360, "scale": 2.0, "origin": [0, 0]}],
                    "modes": ["drive", "dry-run"],
                    "mode": "drive",
                    "drive_consent": True,
                    "capabilities": ["fresh_frame"],
                },
            })
            assert ws.receive_json()["type"] == "session.created"
            assert ws.receive_json()["type"] == "computer.label.updated"

            ws.send_bytes(MEDIA_HEADER.pack(1, 0.1, 1) + old_jpg)
            ws.send_json({"type": "input.text.append", "id": "t1", "ts": 0.2, "data": {"text": "点击目标"}})

            fresh_request_seen = False
            commands_seen: list[str] = []
            for _ in range(80):
                ev = ws.receive_json()
                if ev["type"] == "computer.commands":
                    for c in ev["data"]["cmds"]:
                        commands_seen.append(c["line"])
                        result: dict[str, Any] = {"cmd_id": c["cmd_id"], "ok": True, "at": 0.3}
                        if c["line"].startswith("click "):
                            # App posts the click at global logical (160, 270) and reports normalized
                            # (0.25, 0.75) within the captured 640x360 frame; this differs from the
                            # requested model coordinate (320, 180)/(0.5, 0.5).
                            result["actual_point"] = {
                                "x": 160.0,
                                "y": 270.0,
                                "display": 1,
                                "nx": 0.25,
                                "ny": 0.75,
                            }
                        ws.send_json({
                            "type": "computer.command.results",
                            "id": "ack_" + c["cmd_id"],
                            "ts": 0.3,
                            "data": {"results": [result]},
                        })
                elif ev["type"] == "media.frame.request":
                    fresh_request_seen = True
                    req_id = ev["data"]["request_id"]
                    ws.send_bytes(MEDIA_HEADER.pack(1, 0.4, 9) + fresh_jpg)
                    ws.send_json({
                        "type": "media.frame.result",
                        "id": "fr_result",
                        "ts": 0.41,
                        "data": {"request_id": req_id, "ok": True, "seq": 9},
                    })
                if ev["type"] == "task.updated" and ev["data"]["state"] == "done":
                    break

            assert fresh_request_seen
            assert commands_seen[0] == "click 320 180"
            assert len(llm.fast_messages) == 2

            second_prompt = _prompt_text(llm.fast_messages[1])
            # Crosshair marker must reflect the actual reported landing point: (0.25*639, 0.75*359)
            # rounded -> (160, 269), not the requested (320, 180).
            assert "actual landing point 160, 269" in second_prompt

            shown_b64 = _last_image_b64(llm.fast_messages[1])
            with Image.open(io.BytesIO(base64.b64decode(shown_b64))) as im:
                rgb = im.convert("RGB")
                assert rgb.size == (640, 360)
                assert rgb.getpixel((10, 10))[0] > 150  # fresh light frame, not the old dark frame
                assert _red_pixels_near(rgb, 160, 269) > 0
                assert _red_pixels_near(rgb, 320, 180) == 0


def test_legacy_results_without_actual_point_do_not_claim_actual_landing(tmp_path) -> None:
    frame_jpg = _jpeg(640, 360, (200, 200, 200))

    def provider(seq: int) -> ScreenFrame:
        return ScreenFrame(jpeg_bytes=frame_jpg, width=640, height=360, seq=seq)

    async def execute(cmd, frame):
        return ActionResult(command=cmd, ok=True, elapsed_ms=1.0)

    cfg = AppConfig(vad=VADConfig(backend="energy"))
    cfg.context.runs_dir = str(tmp_path)
    cfg.agent.dry_run = False
    cfg.agent.post_action_settle_ms = 0
    cfg.agent.post_action_fresh_timeout_ms = 200
    llm = _ClickLLM()
    rt = SkyDiveRuntime(
        cfg,
        llm=llm,
        asr=MockASR(),
        executor=CallbackExecutor(execute),
        history=HistoryStore(tmp_path, session_id="legacy-landing"),
        frame_provider=provider,
    )
    res = asyncio.run(rt.submit_text("点击目标", wait=True))
    assert res["status"] == "completed"
    assert len(llm.fast_messages) == 2
    second_prompt = _prompt_text(llm.fast_messages[1])
    assert "requested target 320, 180" in second_prompt
    assert "actual landing point unavailable for this screenshot" in second_prompt
    assert "actual landing point 320, 180" not in second_prompt
