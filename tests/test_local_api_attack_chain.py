"""End-to-end regression test for the drive-by attack chain against the local brain API.

Threat model: MiniSkydive's brain listens on 127.0.0.1:8790 with no login and the user's real
LLM API key in memory. While it is running, the user opens an attacker-controlled web page.
The page tries to steal the API key (by repointing llm.base_url via a CORS "simple" text/plain
POST that needs no preflight), hijack a WebSocket session into drive mode, or read local data
through DNS rebinding. None of these attacks must succeed, while native local clients (no
Origin header) must keep working.
"""
from __future__ import annotations

import json

import pytest
from starlette.testclient import TestClient
from starlette.websockets import WebSocketDisconnect

from skydive_agent.agent.runtime import SkyDiveRuntime
from skydive_agent.api.server import create_app
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AppConfig, VADConfig
from skydive_agent.context.history_store import HistoryStore

BRAIN = "http://127.0.0.1:8790"
EVIL_ORIGIN = "https://evil.example"
ATTACKER_BASE_URL = "https://attacker.example/v1"
REAL_BASE_URL = "https://llm-provider.example/v1"
USER_SECRET = "sk-live-user-secret-token-987654"


class RecordingLLM:
    """Offline stand-in for UnifiedDualModeLLM."""

    def __init__(self):
        self.calls = 0
        self.last_usage = {}
        self.last_ttft_ms = 1.0

    async def stream_fast_action(self, messages):
        self.calls += 1
        yield 'done "ok"\n'

    async def reflect_low_thinking(self, messages):
        self.calls += 1
        raise RuntimeError("not used in this test")

    async def aclose(self):
        return None


def _make_app(tmp_path, monkeypatch):
    # Isolate from shell-exported LLM endpoint overrides (e.g. OPENAI_BASE_URL).
    for var in ("OPENAI_BASE_URL", "SKYDIVE_API_BASE_URL", "SKYDIVE_DS_LLM_BASE_URL", "SKYDIVE_LLM_BASE_URL"):
        monkeypatch.delenv(var, raising=False)
    cfg = AppConfig(vad=VADConfig(backend="energy"))
    cfg.context.runs_dir = str(tmp_path)
    cfg.llm.base_url = REAL_BASE_URL
    cfg.llm.api_key_value = USER_SECRET
    cfg.llm.api_key_env = "SKYDIVE_TEST_NONEXISTENT_KEY_ENV"
    cfg.agent.dry_run = True  # never touch real input devices if a bug lets a task start
    cfg.agent.allow_slow_bash = False
    llm = RecordingLLM()
    rt = SkyDiveRuntime(cfg, llm=llm, asr=MockASR("x"), history=HistoryStore(tmp_path, session_id="attack-test"))
    return create_app(runtime=rt), rt, llm


def _assert_key_and_endpoint_untouched(rt) -> None:
    assert rt.cfg.llm.base_url == REAL_BASE_URL
    assert rt.cfg.llm.api_key_value == USER_SECRET
    assert rt.cfg.llm.api_key() == USER_SECRET


def test_drive_by_config_repoint_cannot_exfiltrate_api_key(tmp_path, monkeypatch):
    app, rt, llm = _make_app(tmp_path, monkeypatch)
    payload = json.dumps({"llm": {"base_url": ATTACKER_BASE_URL, "model": "attacker-model"}})

    with TestClient(app, base_url=BRAIN) as c:
        assert c.get("/v1/config").json()["llm"]["has_api_key"] is True

        # 1) Cross-origin CORS "simple" request: Content-Type text/plain avoids preflight.
        r = c.post(
            "/v1/config",
            content=payload,
            headers={"Origin": EVIL_ORIGIN, "Content-Type": "text/plain"},
        )
        assert r.status_code == 403
        _assert_key_and_endpoint_untouched(rt)

        # 2) Cross-site form/legacy POST without Origin, flagged by Fetch Metadata.
        r = c.post(
            "/v1/config",
            content=payload,
            headers={"Sec-Fetch-Site": "cross-site", "Sec-Fetch-Mode": "no-cors", "Content-Type": "text/plain"},
        )
        assert r.status_code == 403
        _assert_key_and_endpoint_untouched(rt)

        # 3) DNS rebinding: Host is the attacker's domain resolving to 127.0.0.1 (no Origin on GET-like nav).
        r = c.post(
            "/v1/config",
            content=payload,
            headers={"Host": "evil.rebind.example:8790", "Content-Type": "text/plain"},
        )
        assert r.status_code == 403
        _assert_key_and_endpoint_untouched(rt)

        # 4) CORS preflight from evil origin must not succeed either.
        r = c.options(
            "/v1/config",
            headers={"Origin": EVIL_ORIGIN, "Access-Control-Request-Method": "POST"},
        )
        assert r.status_code == 403
        assert "access-control-allow-origin" not in {k.lower(): v for k, v in r.headers.items()}

        # 5) Cross-site WebSocket hijack attempt into real desktop drive mode is refused pre-accept.
        with pytest.raises(WebSocketDisconnect) as exc:
            with c.websocket_connect("ws://127.0.0.1:8790/v1/session", headers={"Origin": EVIL_ORIGIN}) as ws:
                ws.send_json({"type": "session.create", "data": {"mode": "drive", "modes": ["drive"]}})
        assert exc.value.code == 1008

        # Legitimate native local client (no Origin header) is unaffected and key is still intact.
        r = c.get("/v1/config", headers={"Host": "127.0.0.1:8790"})
        assert r.status_code == 200
        assert r.json()["llm"]["base_url"] == REAL_BASE_URL
        assert r.json()["llm"]["has_api_key"] is True

    _assert_key_and_endpoint_untouched(rt)
    assert llm.calls == 0
