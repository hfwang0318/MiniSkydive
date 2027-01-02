"""A microphone that outpaces its consumer loses chunks, but raises nothing on the event loop."""
from __future__ import annotations

import asyncio
import sys
import types
from pathlib import Path
from typing import Any

import pytest
import websockets

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from linux.miniskydive_linux import MiniSkydiveLinuxClient, _HeadlessLinuxTkStub
from skydive_agent.api.skydive_session import MEDIA_HEADER
from skydive_agent.audio.mic import iter_microphone_pcm16
from windows.miniskydive_win import MiniSkydiveWindowsClient, _HeadlessTkStub


def _chunk(i: int) -> bytes:
    return i.to_bytes(2, "little")


@pytest.fixture
def speak(monkeypatch):
    """Install a fake `sounddevice` that delivers `burst` chunks as soon as the stream opens."""
    mic: dict[str, Any] = {}

    class _FakeRawInputStream:
        def __init__(self, *, callback: Any, **_kwargs: Any) -> None:
            mic["callback"] = callback

        def __enter__(self):
            for i in range(mic["burst"]):
                self.say(i)
            return self

        def __exit__(self, *_a: Any) -> bool:
            return False

        @staticmethod
        def say(i: int) -> None:
            mic["callback"](_chunk(i), 1, None, None)

    fake_sd = types.SimpleNamespace(
        query_devices=lambda kind="input": {"default_samplerate": 24000},
        RawInputStream=_FakeRawInputStream,
    )
    monkeypatch.setitem(sys.modules, "sounddevice", fake_sd)

    def _set_burst(burst: int):
        mic["burst"] = burst
        return _FakeRawInputStream.say

    return _set_burst


def _record_loop_errors() -> list[BaseException | None]:
    errors: list[BaseException | None] = []
    asyncio.get_running_loop().set_exception_handler(lambda _loop, ctx: errors.append(ctx.get("exception")))
    return errors


@pytest.mark.parametrize("burst", [127, 128, 140])
def test_cli_microphone_drops_chunks_past_the_queue_limit(speak, burst):
    say = speak(burst)
    kept = min(burst, 128)

    async def _run() -> None:
        errors = _record_loop_errors()
        chunks = iter_microphone_pcm16()
        got = [await anext(chunks) for _ in range(kept)]
        say(999)
        got.append(await anext(chunks))
        await chunks.aclose()

        assert got == [_chunk(i) for i in range(kept)] + [_chunk(999)]
        assert errors == []

    asyncio.run(asyncio.wait_for(_run(), timeout=5))


@pytest.mark.parametrize("burst", [47, 48, 60])
@pytest.mark.parametrize(
    ("client_cls", "tk_stub"),
    [(MiniSkydiveWindowsClient, _HeadlessTkStub), (MiniSkydiveLinuxClient, _HeadlessLinuxTkStub)],
    ids=["windows", "linux"],
)
def test_companion_microphone_drops_chunks_past_the_queue_limit(monkeypatch, speak, client_cls, tk_stub, burst):
    say = speak(burst)
    kept = min(burst, 48)
    client = client_cls("ws://127.0.0.1:1/v1/session", tk_module=tk_stub, owns_backend=False)
    monkeypatch.setattr(client, "_hydrate_saved_settings_to_backend", lambda: None)
    monkeypatch.setattr(client, "_sync_runtime_config_from_backend", lambda: None)

    async def _run() -> None:
        errors = _record_loop_errors()
        sent: list[bytes] = []
        done = asyncio.Event()

        class _FakeSocket:
            async def __aenter__(self):
                return self

            async def __aexit__(self, *_a: Any) -> bool:
                return False

            async def send(self, message: str | bytes) -> None:
                if isinstance(message, str) or MEDIA_HEADER.unpack_from(message)[0] != 2:
                    return
                sent.append(message[MEDIA_HEADER.size:])
                if len(sent) == kept:
                    say(999)
                elif len(sent) > kept:
                    client.stop_flag.set()
                    done.set()

            def __aiter__(self):
                return self

            async def __anext__(self) -> str:
                await done.wait()
                raise StopAsyncIteration

        monkeypatch.setattr(websockets, "connect", lambda *_a, **_kw: _FakeSocket())
        await client._network_main()

        assert sent == [_chunk(i) for i in range(kept)] + [_chunk(999)]
        assert errors == []

    try:
        asyncio.run(asyncio.wait_for(_run(), timeout=10))
    finally:
        client.stop_flag.set()
