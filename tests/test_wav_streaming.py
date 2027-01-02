"""Streaming WAV input for the mic client."""
import asyncio
import wave
from contextlib import aclosing
from unittest.mock import AsyncMock, patch

import numpy as np
import pytest

from skydive_agent.audio.mic import iter_wav_pcm16, run_voice_client


def _write_wav(path, rate, samples):
    with wave.open(str(path), "wb") as w:
        w.setnchannels(samples.shape[1])
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(samples.tobytes())


@pytest.mark.parametrize("rate, channels", [(16000, 1), (8000, 1), (48000, 2)])
def test_wav_does_not_read_ahead_of_the_consumer(tmp_path, monkeypatch, rate, channels):
    path = tmp_path / "input.wav"
    _write_wav(path, rate, np.zeros((rate, channels), dtype="<i2"))
    reads = []
    readframes = wave.Wave_read.readframes

    def track_read(reader, count):
        reads.append(count)
        return readframes(reader, count)

    monkeypatch.setattr(wave.Wave_read, "readframes", track_read)

    async def read_two_chunks():
        async with aclosing(iter_wav_pcm16(path, realtime=False)) as chunks:
            for i in (1, 2):
                assert len(await anext(chunks)) == 960
                assert 0 < sum(reads) <= i * rate * 30 // 1000 + 1

    asyncio.run(read_two_chunks())


@pytest.mark.parametrize(
    "rate, channels, frames",
    [(16000, 1, 0), (48000, 2, 1), (16000, 1, 987), (16000, 2, 987), (8000, 1, 987), (44100, 2, 4097)],
)
def test_wav_chunks_match_whole_file_conversion(tmp_path, rate, channels, frames):
    path = tmp_path / "input.wav"
    samples = np.random.default_rng(42).integers(-32768, 32768, (frames, channels), dtype=np.int16)
    _write_wav(path, rate, samples)
    mono = samples.mean(axis=1)
    if rate != 16000 and frames:
        size = max(1, round(frames * 16000 / rate))
        mono = np.interp(np.linspace(0, frames - 1, size), np.arange(frames), mono)
    expected = mono.astype(np.int16).tobytes()

    async def collect():
        return [chunk async for chunk in iter_wav_pcm16(path, chunk_ms=7, realtime=False)]

    chunk_bytes = 16 * 7 * 2
    assert asyncio.run(collect()) == [expected[i : i + chunk_bytes] for i in range(0, len(expected), chunk_bytes)]


def test_truncated_wav_does_not_extend_the_last_sample(tmp_path):
    path = tmp_path / "short.wav"
    _write_wav(path, 8000, np.ones((480, 1), dtype="<i2"))
    path.write_bytes(path.read_bytes()[:-2])

    async def read():
        async with aclosing(iter_wav_pcm16(path, realtime=False)) as chunks:
            assert len(await anext(chunks)) == 960
            with pytest.raises(ValueError, match="Truncated WAV"):
                await anext(chunks)

    asyncio.run(read())


def test_send_failure_closes_wav_before_returning(tmp_path):
    path = tmp_path / "input.wav"
    _write_wav(path, 16000, np.zeros((960, 1), dtype="<i2"))

    async def send():
        with wave.open(str(path), "rb") as reader, patch("websockets.connect") as connect:
            ws = connect.return_value.__aenter__.return_value
            ws.send = AsyncMock(side_effect=ConnectionError("disconnected"))
            with patch("wave.open", return_value=reader), pytest.raises(ConnectionError, match="disconnected"):
                await run_voice_client(wav_path=str(path), realtime=False)
            assert reader.getfp() is None

    asyncio.run(send())
