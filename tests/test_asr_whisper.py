"""Check the audio handed to faster-whisper without loading a model."""

import io
import sys
import wave
from types import SimpleNamespace
from unittest.mock import Mock

import numpy as np
import pytest
from starlette.testclient import TestClient
from starlette.websockets import WebSocketDisconnect

from skydive_agent.audio.asr_server import ASRServerConfig, create_asr_app, create_asr_backend


@pytest.fixture
def whisper(monkeypatch):
    model = Mock()
    model.transcribe.return_value = ([SimpleNamespace(text=" hello ")], None)
    monkeypatch.setitem(sys.modules, "faster_whisper", SimpleNamespace(WhisperModel=Mock(return_value=model)))
    return model


def wav_bytes(pcm, rate):
    data = io.BytesIO()
    with wave.open(data, "wb") as wav:
        wav.setparams((1, 2, rate, 0, "NONE", "not compressed"))
        wav.writeframes(pcm)
    return data.getvalue()


@pytest.mark.parametrize("rate", [8000, 16000, 48000])
@pytest.mark.parametrize("transport", ["wav", "stream"])
def test_whisper_receives_one_second_at_16khz(whisper, rate, transport):
    samples = np.linspace(-16384, 16384, rate, dtype=np.int16)
    pcm = samples.tobytes()
    with TestClient(create_asr_app(ASRServerConfig(backend="faster-whisper"))) as client:
        if transport == "wav":
            response = client.post(
                "/v1/audio/transcriptions",
                files={"file": ("test.wav", wav_bytes(pcm, rate), "audio/wav")},
                data={"language": "en"},
            )
            assert response.json()["text"] == "hello"
            assert whisper.transcribe.call_count == 1
        else:
            with client.websocket_connect(f"/v1/audio/stream?sample_rate={rate}&language=en") as ws:
                ws.send_bytes(pcm)
                assert ws.receive_json()["partial"] == "hello"
                ws.send_json({"type": "eof"})
                assert ws.receive_json()["text"] == "hello"
            assert whisper.transcribe.call_count == 1

    for call in whisper.transcribe.call_args_list:
        audio = call.args[0]
        assert audio.shape == (16000,)
        assert audio.dtype == np.float32
        assert call.kwargs["language"] == "en"
        if rate == 16000:
            np.testing.assert_array_equal(audio, samples.astype(np.float32) / 32768.0)
        else:
            np.testing.assert_allclose(audio, np.linspace(-0.5, 0.5, 16000), atol=1 / 32768)


def test_whisper_skips_incomplete_samples(whisper):
    backend = create_asr_backend(ASRServerConfig(backend="faster-whisper"))
    assert backend.transcribe_pcm(b"\x00", 8000) == ""
    whisper.transcribe.assert_not_called()


@pytest.mark.parametrize("rate", ["0", "-1", "bad"])
def test_invalid_stream_rate_is_rejected_before_transcription(whisper, rate):
    with TestClient(create_asr_app(ASRServerConfig(backend="faster-whisper"))) as client:
        with pytest.raises(WebSocketDisconnect) as exc:
            with client.websocket_connect(f"/v1/audio/stream?sample_rate={rate}") as ws:
                ws.send_json({"type": "eof"})
                ws.receive_json()
        assert exc.value.code == 1008
    whisper.transcribe.assert_not_called()
