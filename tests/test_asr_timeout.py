"""The one-shot ASR timeout spans the entire WebSocket exchange."""

import asyncio
import json
from unittest.mock import AsyncMock

import pytest

from skydive_agent.audio.asr import WebSocketStreamingASR
from skydive_agent.config import ASRConfig


@pytest.mark.parametrize("stage", ["connect", "receive", "after_final", "send"])
def test_transcribe_times_out_and_cleans_up(stage):
    async def run():
        ws = AsyncMock()
        blocked = asyncio.Event()
        sender_stopped = asyncio.Event()

        async def connect(url, headers):
            if stage == "connect":
                await blocked.wait()
            return ws

        async def send(chunk):
            if stage == "send":
                try:
                    await blocked.wait()
                finally:
                    sender_stopped.set()

        async def messages():
            if stage == "after_final":
                yield json.dumps({"text": "first segment", "is_final": True})
            if stage != "send":
                await blocked.wait()

        ws.send.side_effect = send
        ws.__aiter__.side_effect = messages
        asr = WebSocketStreamingASR(ASRConfig(api_key_cleared=True, timeout_s=0.05), connect=connect)
        with pytest.raises(TimeoutError):
            await asr.transcribe(bytes(3200), 16000)
        if stage != "connect":
            ws.close.assert_awaited_once()
        if stage == "send":
            assert sender_stopped.is_set()

    # The watchdog must fail the test if the configured deadline is ignored.
    asyncio.run(asyncio.wait_for(run(), timeout=2))


def test_transcribe_preserves_caller_cancellation():
    async def run():
        ws = AsyncMock()
        receiving = asyncio.Event()

        async def messages():
            receiving.set()
            await asyncio.Event().wait()
            yield "{}"

        ws.__aiter__.side_effect = messages
        asr = WebSocketStreamingASR(ASRConfig(api_key_cleared=True), connect=AsyncMock(return_value=ws))
        task = asyncio.create_task(asr.transcribe(bytes(3200), 16000))
        await receiving.wait()
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        ws.close.assert_awaited_once()

    asyncio.run(asyncio.wait_for(run(), timeout=2))
