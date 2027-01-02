"""Final recognition jobs may finish out of order within one live session."""

import asyncio
import json
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest

from skydive_agent.agent.runtime import SkyDiveRuntime
from skydive_agent.api.skydive_session import SkydiveAppSession
from skydive_agent.config import AppConfig, VADConfig


@pytest.mark.parametrize("newer", ["voice", "text", "text_then_error", "filler", "error"])
def test_late_transcript_respects_newer_accepted_input(tmp_path, newer):
    async def run():
        ready = asyncio.Event()
        release = asyncio.Event()

        class DelayedASR:
            async def transcribe(self, pcm, rate):
                if pcm == b"first":
                    ready.set()
                    await release.wait()
                    if newer == "text_then_error":
                        raise ValueError("old audio failed")
                elif newer == "error":
                    raise ValueError("no audio")
                return SimpleNamespace(text=pcm.decode(), elapsed_ms=42.0)

        cfg = AppConfig(vad=VADConfig(backend="energy"))
        cfg.context.runs_dir = str(tmp_path)
        session = SkydiveAppSession(None, SkyDiveRuntime(cfg, llm=object(), asr=DelayedASR()))
        session.emit = AsyncMock()
        session.runtime.submit_text = AsyncMock()
        session._frame_ready.set()
        session._spawn_asr_job(b"first")
        first, = session._asr_tasks
        await ready.wait()
        if newer.startswith("text"):
            await session.handle_json(json.dumps({"type": "input.text.append", "data": {"text": "second"}}))
        else:
            session._spawn_asr_job(b"um" if newer == "filler" else b"second")
            await asyncio.gather(*(session._asr_tasks - {first}))
        release.set()
        await first
        expected = "second" if newer in ("voice", "text", "text_then_error") else "first"
        session.runtime.submit_text.assert_awaited_once_with(
            expected, source="text" if newer.startswith("text") else "voice", wait=False,
        )
        finals = [c.kwargs["text"] for c in session.emit.await_args_list if c.args == ("live.transcript",)]
        assert finals == ([] if newer.startswith("text") else [expected])
        if newer == "text_then_error":
            assert not any(c.args == ("error",) for c in session.emit.await_args_list)
        assert not session._asr_tasks
        assert session._asr_in_flight == 0

    asyncio.run(asyncio.wait_for(run(), 5))
