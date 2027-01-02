import asyncio
import json
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest

from skydive_agent.agent.runtime import SkyDiveRuntime
from skydive_agent.api.skydive_session import SkydiveAppSession
from skydive_agent.config import AgentConfig, AppConfig, VADConfig


class RecordingASR:
    def __init__(self):
        self.calls = []

    async def transcribe(self, pcm, sample_rate):
        self.calls.append((len(pcm), sample_rate))
        return SimpleNamespace(text="", elapsed_ms=1.0)


def _session(tmp_path, rate):
    cfg = AppConfig(vad=VADConfig(backend="energy", sample_rate=rate), agent=AgentConfig(dry_run=True))
    cfg.context.runs_dir = str(tmp_path)
    asr = RecordingASR()
    session = SkydiveAppSession(None, SkyDiveRuntime(cfg, llm=object(), asr=asr))
    session._start_task = AsyncMock()
    session.emit = AsyncMock()
    session.set_label = AsyncMock()
    return session, asr


@pytest.mark.parametrize("rate", [8000, 16000])
def test_push_to_talk_audio_is_sent_to_asr_at_the_vad_rate(tmp_path, rate):
    async def check():
        session, asr = _session(tmp_path, rate)
        await session.handle_json(json.dumps({"type": "session.create", "data": {"mode": "dry-run"}}))
        session._ptt_audio.extend(b"\x00\x00" * 24000)  # one second at 24 kHz
        await session.handle_json(json.dumps({"type": "input.audio.end", "data": {}}))
        await asyncio.gather(*session._asr_tasks)
        assert asr.calls == [(rate * 2, rate)]

    asyncio.run(check())


@pytest.mark.parametrize("rate", [8000, 16000])
def test_partial_asr_uses_the_vad_rate(tmp_path, rate):
    async def check():
        session, asr = _session(tmp_path, rate)
        session._spawn_partial_asr_job(b"\x00\x00" * rate, session._utterance_gen)
        await session._partial_asr_task
        assert asr.calls == [(rate * 2, rate)]

    asyncio.run(check())
