"""A fresh install without the `silero-vad` package (Windows/Linux source installs before v0.2.1)
must still start: config.toml says backend = "silero", so make_vad falls back to the energy VAD."""
from __future__ import annotations

import pytest

from skydive_agent.agent.runtime import SkyDiveRuntime
from skydive_agent.audio import vad as vad_mod
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AppConfig, VADConfig


class _NoLLM:
    last_usage: dict = {}
    last_ttft_ms = 0.0

    async def stream_fast_action(self, messages):
        if False:
            yield ""

    async def reflect_low_thinking(self, messages):
        raise RuntimeError("not used")

    async def aclose(self):
        return None


def test_silero_backend_falls_back_to_energy_when_model_missing(monkeypatch, capsys):
    def missing(_explicit=""):
        raise FileNotFoundError("silero_vad not installed; run `pip install --no-deps silero-vad`")

    monkeypatch.setattr(vad_mod, "_locate_silero_onnx", missing)
    v = vad_mod.make_vad(VADConfig(backend="silero"))
    assert v.backend_name == "energy"
    assert "pip install --no-deps silero-vad" in capsys.readouterr().err
    # the whole runtime (what `skydive-agent serve` builds first) must come up as well
    rt = SkyDiveRuntime(AppConfig(), llm=_NoLLM(), asr=MockASR("x"))
    assert rt.vad.backend_name == "energy"


def test_silero_backend_is_used_when_installed():
    try:
        vad_mod._locate_silero_onnx()
    except FileNotFoundError:
        pytest.skip("silero-vad not installed in this environment")
    assert vad_mod.make_vad(VADConfig(backend="silero")).backend_name == "silero"
