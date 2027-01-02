"""Short Korean and kana-only speech reaches the agent; fillers and stray scripts still don't."""
from __future__ import annotations

import math
import time

import numpy as np
import pytest
from starlette.testclient import TestClient

from skydive_agent.agent.runtime import SkyDiveRuntime
from skydive_agent.api.server import create_app
from skydive_agent.api.skydive_session import MEDIA_HEADER, _is_voice_filler
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AppConfig, VADConfig
from skydive_agent.context.history_store import HistoryStore


class _SayLLM:
    last_usage: dict = {}
    last_ttft_ms = 1.0

    async def stream_fast_action(self, messages):
        yield 'say "ok"\ndone "ok"\n'

    async def aclose(self):
        return None


@pytest.mark.parametrize(
    "text",
    ["크롬 열어줘", "멈춰", "꺼.", "아니요", "おしえて", "とめて。", "スクロール", "打开浏览器", "Open Chrome", "open カメラ"],
)
def test_short_commands_are_not_fillers(text):
    assert not _is_voice_filler(text)


@pytest.mark.parametrize(
    "text",
    ["", "。", "嗯", "음...", "어", "네.", "えっと、", "はい。", "の", "ー", "・", "ขอบคุณ", "धन्यवाद", "شكرا", "yeah", "Hmm"],
)
def test_fillers_and_stray_scripts_are_still_ignored(text):
    assert _is_voice_filler(text)


@pytest.mark.parametrize("spoken", ["크롬 열어줘", "おしえて"])
def test_short_speech_starts_a_task(tmp_path, spoken):
    cfg = AppConfig(vad=VADConfig(backend="energy", start_ms=60, hangover_ms=150, speech_dbfs=-30.0))
    cfg.context.runs_dir = str(tmp_path)
    rt = SkyDiveRuntime(cfg, llm=_SayLLM(), asr=MockASR(spoken), history=HistoryStore(tmp_path, session_id="voice"))
    t = np.arange(6000, dtype=np.float32) / 24000.0
    speech = (12000 * np.sin(2.0 * math.pi * 440.0 * t)).astype(np.int16).tobytes()

    def wait_for(ws, etype):
        """Return the events up to and including the next `etype`."""
        events = [ws.receive_json()]
        while events[-1]["type"] != etype:
            events.append(ws.receive_json())
        return events

    with TestClient(create_app(runtime=rt)) as client, client.websocket_connect("/v1/session") as ws:
        ws.send_json({"type": "session.create", "data": {"mode": "dry-run"}})
        ws.send_json({"type": "live.start", "data": {}})
        wait_for(ws, "live.state")
        ws.send_bytes(MEDIA_HEADER.pack(2, 0.1, 1) + speech)
        ws.send_bytes(MEDIA_HEADER.pack(2, 0.4, 2) + bytes(24000))
        deadline = time.monotonic() + 5
        while not rt.asr.calls and time.monotonic() < deadline:
            time.sleep(0.01)

        # A dropped transcript sends nothing, so `live.start` marks where to stop reading.
        ws.send_json({"type": "live.start", "data": {}})
        events = wait_for(ws, "live.state")
        finals = [e["data"]["text"] for e in events if e["type"] == "live.transcript" and e["data"].get("final")]
        assert finals == [spoken]
        if not any(e["type"] == "task.updated" for e in events):
            events = wait_for(ws, "task.updated")
        assert next(e for e in events if e["type"] == "task.updated")["data"]["title"] == spoken
