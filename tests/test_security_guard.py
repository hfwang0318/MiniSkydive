"""The local brain API must refuse requests that a web page in the user's browser can send
(cross-site POST, cross-site WebSocket, DNS rebinding) and keep working for native clients
(macOS app, Windows/Linux companions, MCP server: no Origin header) and for its own /console page."""
from __future__ import annotations

import json

import pytest
from starlette.testclient import TestClient
from starlette.websockets import WebSocketDisconnect

from skydive_agent.agent.runtime import SkyDiveRuntime
from skydive_agent.api.server import create_app
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AppConfig, ServerConfig, VADConfig
from skydive_agent.context.history_store import HistoryStore

BRAIN = "http://127.0.0.1:8790"
WS_SESSION = "ws://127.0.0.1:8790/v1/session"
EVIL = "https://evil.example"
CREATE = {"type": "session.create", "data": {"mode": "dry-run", "modes": ["dry-run"]}}


class CountingLLM:
    """Records whether anything reached the model (it never should for blocked requests)."""

    def __init__(self):
        self.calls = 0
        self.last_usage = {}
        self.last_ttft_ms = 1.0

    async def stream_fast_action(self, messages):
        self.calls += 1
        yield 'done "ok"\n'

    async def reflect_low_thinking(self, messages):
        self.calls += 1
        raise RuntimeError("not used")

    async def aclose(self):
        return None


def _app(tmp_path, cfg: AppConfig | None = None):
    cfg = cfg or AppConfig(vad=VADConfig(backend="energy"))
    cfg.context.runs_dir = str(tmp_path)
    llm = CountingLLM()
    rt = SkyDiveRuntime(cfg, llm=llm, asr=MockASR("x"), history=HistoryStore(tmp_path, session_id="sec"))
    return create_app(runtime=rt), llm


def _llm_cfg(client: TestClient) -> dict:
    return client.get("/v1/config").json()["llm"]


def test_cross_site_config_post_is_refused(tmp_path):
    app, _ = _app(tmp_path)
    with TestClient(app, base_url=BRAIN) as c:
        before = _llm_cfg(c)
        body = json.dumps({"llm": {"base_url": "http://attacker.example/v1", "model": "attacker-model"}})
        for origin in (EVIL, "http://127.0.0.1:5555", "http://localhost:8790", "null"):
            r = c.post("/v1/config", content=body, headers={"Origin": origin, "Content-Type": "text/plain"})
            assert r.status_code == 403, origin
        # no Origin, but the browser says the request is cross-site (e.g. a form from another site)
        r = c.post("/v1/config", content=body, headers={"Sec-Fetch-Site": "cross-site", "Content-Type": "text/plain"})
        assert r.status_code == 403
        assert _llm_cfg(c) == before


def test_cross_site_commands_and_shutdown_are_refused(tmp_path):
    app, llm = _app(tmp_path)
    with TestClient(app, base_url=BRAIN) as c:
        assert c.post("/v1/input/text", json={"text": "rm -rf ~", "wait": True}, headers={"Origin": EVIL}).status_code == 403
        assert c.post("/v1/shutdown", headers={"Origin": EVIL}).status_code == 403
        assert c.post("/v1/context/clear", headers={"Origin": EVIL}).status_code == 403
        assert c.get("/health").status_code == 200
    assert llm.calls == 0


@pytest.mark.parametrize("path", ["/v1/session", "/v1/stream"])
def test_cross_site_websocket_is_refused(tmp_path, path):
    app, llm = _app(tmp_path)
    with TestClient(app, base_url=BRAIN) as c:
        for origin in (EVIL, "http://127.0.0.1:5555", "null"):
            with pytest.raises(WebSocketDisconnect) as exc:
                with c.websocket_connect("ws://127.0.0.1:8790" + path, headers={"origin": origin}) as ws:
                    ws.send_json(CREATE)
            assert exc.value.code == 1008
        assert c.get("/health").json()["active_sessions"] == 1
    assert llm.calls == 0


def test_dns_rebinding_host_is_refused(tmp_path):
    app, _ = _app(tmp_path)
    with TestClient(app, base_url="http://rebind.attacker.example:8790") as c:
        r = c.get("/v1/config")
        assert r.status_code == 403 and "llm" not in r.json()
        with pytest.raises(WebSocketDisconnect):
            with c.websocket_connect("ws://rebind.attacker.example:8790/v1/session") as ws:
                ws.send_json(CREATE)


def test_cross_site_subresource_get_is_refused_but_navigation_works(tmp_path):
    app, _ = _app(tmp_path)
    with TestClient(app, base_url=BRAIN) as c:
        img = {"Sec-Fetch-Site": "cross-site", "Sec-Fetch-Mode": "no-cors", "Sec-Fetch-Dest": "image"}
        assert c.get("/v1/device/screenshot.jpg", headers=img).status_code == 403
        assert c.get("/v1/history", headers={"Sec-Fetch-Site": "same-site", "Sec-Fetch-Mode": "no-cors"}).status_code == 403
        nav = {"Sec-Fetch-Site": "cross-site", "Sec-Fetch-Mode": "navigate", "Sec-Fetch-Dest": "document"}
        assert c.get("/console", headers=nav).status_code == 200


def test_native_clients_and_own_console_still_work(tmp_path):
    app, _ = _app(tmp_path)
    with TestClient(app, base_url=BRAIN) as c:
        # macOS app / companions / MCP server / curl: no Origin header
        assert c.post("/v1/config", json={"llm": {"model": "native"}}).status_code == 200
        assert _llm_cfg(c)["model"] == "native"
        with c.websocket_connect(WS_SESSION) as ws:
            ws.send_json(CREATE)
            assert ws.receive_json()["type"] == "session.created"
        # the built-in /console page is same-origin
        same = {"Origin": BRAIN, "Sec-Fetch-Site": "same-origin"}
        assert c.post("/v1/config", json={"llm": {"model": "console"}}, headers=same).status_code == 200
        assert _llm_cfg(c)["model"] == "console"
        with c.websocket_connect(WS_SESSION, headers={"origin": BRAIN}) as ws:
            ws.send_json(CREATE)
            assert ws.receive_json()["type"] == "session.created"
        # user opens the console by typing / bookmarking the URL
        assert c.get("/console", headers={"Sec-Fetch-Site": "none", "Sec-Fetch-Mode": "navigate"}).status_code == 200
    for base, host_header in (
        ("http://localhost:8790", "localhost:8790"),
        ("http://[::1]:8790", "[::1]:8790"),
        ("http://192.168.1.20:8790", "192.168.1.20:8790"),
    ):
        app, _ = _app(tmp_path)
        # Pass Host explicitly instead of an IPv6 base_url: some Starlette TestClient versions
        # split netloc on the first ":" and fail to parse bracketed IPv6 before sending.
        with TestClient(app, base_url="http://127.0.0.1:8790") as c:
            assert c.get("/health", headers={"Host": host_header}).status_code == 200, base
            r = c.post(
                "/v1/config",
                json={"llm": {"model": "lan"}},
                headers={"Host": host_header, "Origin": base},
            )
            assert r.status_code == 200, base


def test_allowed_origins_from_config_and_env(tmp_path, monkeypatch):
    cfg = AppConfig(vad=VADConfig(backend="energy"), server=ServerConfig(allowed_origins=["http://localhost:5173"]))
    app, _ = _app(tmp_path, cfg)
    with TestClient(app, base_url=BRAIN) as c:
        hdr = {"Origin": "http://localhost:5173", "Sec-Fetch-Site": "same-site"}
        assert c.post("/v1/config", json={"llm": {"model": "dev-ui"}}, headers=hdr).status_code == 200
        assert c.post("/v1/config", json={}, headers={"Origin": "http://localhost:5174"}).status_code == 403
    monkeypatch.setenv("SKYDIVE_ALLOWED_ORIGINS", "https://my-dashboard.example")
    monkeypatch.setenv("SKYDIVE_ALLOWED_HOSTS", "testserver,brain.lan")
    app, _ = _app(tmp_path)
    with TestClient(app, base_url="http://brain.lan:8790") as c:
        assert c.post("/v1/config", json={}, headers={"Origin": "https://my-dashboard.example"}).status_code == 200
        assert c.post("/v1/config", json={}, headers={"Origin": EVIL}).status_code == 403
