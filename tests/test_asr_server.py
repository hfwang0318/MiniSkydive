"""WebSocket ASR work and buffering limits, without model downloads."""

import pytest
from starlette.testclient import TestClient
from starlette.websockets import WebSocketDisconnect

from skydive_agent.audio.asr_server import ASRServerConfig, MockASRBackend, Qwen3ASRBackend, create_asr_app


class CountingBackend(MockASRBackend):
    def __init__(self):
        super().__init__()
        self.calls = []

    def transcribe_pcm(self, pcm16, sample_rate, language=None):
        self.calls.append((pcm16, sample_rate, language))
        return str(len(pcm16))


@pytest.mark.parametrize("steps", [0, 1, 8, 65])
def test_offline_partials_bound_total_audio_and_preserve_final(steps):
    backend = CountingBackend()
    chunks = [bytes([i]) * 16 for i in range(steps)]
    audio = b"".join(chunks)
    app = create_asr_app(ASRServerConfig(partial_step_ms=1), backend=backend)
    with TestClient(app) as client, client.websocket_connect("/v1/audio/stream?sample_rate=8000&language=en") as ws:
        for chunk in chunks:
            ws.send_bytes(chunk)
        ws.send_json({"type": "eof"})
        partials = []
        while True:
            event = ws.receive_json()
            if event["is_final"]:
                break
            partials.append(event["partial"])

    assert event == {"text": str(len(audio)), "is_final": True, "speech_final": True}
    assert backend.calls[-1] == (audio, 8000, "en")
    assert sum(len(pcm) for pcm, _, _ in backend.calls) <= 3 * len(audio)
    assert [pcm for pcm, _, _ in backend.calls].count(audio) == 1
    assert partials == [str(16 * n) for n in (1, 2, 4, 8, 16, 32, 64) if n <= steps]


def test_offline_uneven_chunks_do_not_reuse_a_stale_preview():
    backend = CountingBackend()
    cfg = ASRServerConfig(partial_step_ms=1, max_buffer_bytes=46)
    with TestClient(create_asr_app(cfg, backend=backend)) as client, client.websocket_connect(
        "/v1/audio/stream?sample_rate=8000"
    ) as ws:
        ws.send_bytes(b"a" * 24)
        assert ws.receive_json() == {"partial": "24", "is_final": False}
        ws.send_bytes(b"b" * 22)
        ws.send_json({"type": "CloseStream"})
        assert ws.receive_json() == {"text": "46", "is_final": True, "speech_final": True}
    assert [pcm for pcm, _, _ in backend.calls] == [b"a" * 24, b"a" * 24 + b"b" * 22]


def test_offline_limit_rejects_excess_audio_without_returning_a_truncated_final():
    backend = CountingBackend()
    app = create_asr_app(ASRServerConfig(max_buffer_bytes=8), backend=backend)
    with TestClient(app) as client, client.websocket_connect("/v1/audio/stream") as ws:
        ws.send_bytes(b"a" * 8)
        ws.send_bytes(b"xx")
        with pytest.raises(WebSocketDisconnect) as exc:
            ws.receive_json()
        assert exc.value.code == 1009
    assert not backend.calls


class NativeBackend(Qwen3ASRBackend):
    def __init__(self):
        self.chunks = []

    @property
    def supports_native_streaming(self):
        return True

    def open_native_stream(self, **kwargs):
        return self.chunks

    def stream_step(self, state, pcm16, sample_rate):
        state.append(pcm16)
        return "partial"

    def stream_finish(self, state):
        return "finished"


def test_native_stream_releases_consumed_chunks_and_flushes_tail():
    backend = NativeBackend()
    cfg = ASRServerConfig(partial_step_ms=1, max_buffer_bytes=16)
    with TestClient(create_asr_app(cfg, backend=backend)) as client, client.websocket_connect(
        "/v1/audio/stream?sample_rate=8000"
    ) as ws:
        for chunk in (b"a" * 16, b"b" * 16):
            ws.send_bytes(chunk)
            assert ws.receive_json() == {"partial": "partial", "is_final": False}
        ws.send_bytes(b"cc")
        ws.send_json({"type": "CloseStream"})
        assert ws.receive_json() == {"text": "finished", "is_final": True, "speech_final": True}
    assert backend.chunks == [b"a" * 16, b"b" * 16, b"cc"]
