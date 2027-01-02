import asyncio
import threading

from starlette.testclient import TestClient

from skydive_agent.agent.runtime import SkyDiveRuntime
from skydive_agent.api.server import create_app
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AppConfig, VADConfig


def test_http_stop_targets_running_app_even_with_shared_desktop_memory(tmp_path):
    started = threading.Event()
    cancelled = threading.Event()

    class WaitingModel:
        last_ttft_ms = 0

        async def stream_fast_action(self, messages):
            started.set()
            try:
                await asyncio.Future()
            finally:
                cancelled.set()
            yield "noop\n"

    cfg = AppConfig(vad=VADConfig(backend="energy"))
    cfg.context.runs_dir = str(tmp_path)
    cfg.agent.proactive_screen_watch = False
    app = create_app(runtime=SkyDiveRuntime(cfg, llm=WaitingModel(), asr=MockASR()))
    with TestClient(app) as client, client.websocket_connect("/v1/session") as ws:
        ws.send_json({"type": "session.create", "data": {"mode": "dry-run"}})
        ws.send_json({"type": "input.text.append", "data": {"text": "describe the view"}})
        assert started.wait(5)
        sessions = client.get("/v1/sessions").json()["sessions"]
        sid, = [s["session_id"] for s in sessions if s["kind"] == "app"]
        session = app.state.sessions._app_sessions[sid]
        session._ptt_audio.extend(b"queued")
        response = client.post("/v1/control/stop", json={"session_id": sid})
        assert response.status_code == 200
        assert cancelled.is_set()
        assert not session._ptt_audio and session.runtime.is_idle
        assert response.json()["session_id"] == response.json()["status"]["session_id"] == sid
        assert client.get("/v1/sessions").json()["count"] == len(sessions)

        # The API namespace may already contain an entry with the same ID.
        app.state.sessions.get(sid)
        assert client.post("/v1/control/stop", params={"session_id": sid}).status_code == 409


def test_stop_only_looks_up_existing_sessions(tmp_path):
    cfg = AppConfig(vad=VADConfig(backend="energy"))
    cfg.context.runs_dir = str(tmp_path)
    rt = SkyDiveRuntime(cfg, llm=object(), asr=MockASR())
    app = create_app(runtime=rt)
    with TestClient(app) as client:
        path = "/v1/control/stop"
        assert client.post(path, json={"session_id": "unknown"}).status_code == 404
        assert client.post(path, json={"session_id": ".."}).status_code == 400
        assert client.post(path, content=b"{").status_code == 400
        assert app.state.sessions.active_count() == 1
        assert client.post(path).json()["session_id"] == rt.session_id
        client.get("/health?session_id=other")
        result = client.post(path, headers={"X-SkyDive-Session-Id": "other"})
        assert result.json()["session_id"] == "other"
