"""A slow UI must not stall dispatch of replaceable runtime progress."""

import asyncio
import json

import pytest

from skydive_agent.agent.runtime import SkyDiveRuntime
from skydive_agent.api.skydive_session import SkydiveAppSession
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AgentConfig, AppConfig, VADConfig


class SlowSocket:
    def __init__(self):
        self.sending = asyncio.Event()
        self.release = asyncio.Event()
        self.sent = []

    async def send_text(self, payload):
        if not self.sending.is_set():
            self.sending.set()
            await self.release.wait()
        self.sent.append(json.loads(payload))


def make_session(tmp_path, ws):
    cfg = AppConfig(vad=VADConfig(backend="energy"), agent=AgentConfig(dry_run=True))
    cfg.context.runs_dir = str(tmp_path)
    return SkydiveAppSession(ws, SkyDiveRuntime(cfg, llm=object(), asr=MockASR()))


def test_progress_coalesces_without_blocking_other_runtime_observers(tmp_path):
    async def check():
        ws = SlowSocket()
        session = make_session(tmp_path, ws)
        observed = []
        session.runtime.on_event(lambda ev: observed.append(ev.type))
        async with asyncio.timeout(3):
            await session.runtime._emit("action.emit", verb="click")
            await ws.sending.wait()
            for _ in range(50):
                await session.runtime._emit("reflection.started")
                await session.runtime._emit("history.recalling")
            assert len(observed) == 101
            assert not ws.sent
            ws.release.set()
            await session._progress_task
        assert [msg["data"]["detail"] for msg in ws.sent] == ["Action", "Search"]

    asyncio.run(check())


def test_verification_reply_survives_progress_coalescing(tmp_path):
    async def check():
        ws = SlowSocket()
        session = make_session(tmp_path, ws)
        async with asyncio.timeout(3):
            await session.runtime._emit("action.emit", verb="click")
            await ws.sending.wait()
            await session.runtime._emit("reflection.started")
            await session.runtime._emit("history.recalling")
            await session.runtime._emit("assistant.reply", source="fast", text="Already spoken")
            ws.release.set()
            await session.runtime._emit("assistant.reply", source="verification", text="Please confirm")
            await session._progress_task

        assert [(msg["type"], msg["data"]) for msg in ws.sent] == [
            ("computer.label.updated", {"label": "Working", "detail": "Action"}),
            ("say", {"text": "Please confirm"}),
            ("computer.label.updated", {"label": "Working", "detail": "Search"}),
        ]

    asyncio.run(check())


@pytest.mark.parametrize("kind", ["task.completed", "task.stopped", "error"])
def test_terminal_events_keep_order_and_supersede_pending_progress(tmp_path, kind):
    async def check():
        ws = SlowSocket()
        session = make_session(tmp_path, ws)
        session._active_task_id = "1"
        session._tasks["1"] = {"task_id": "1", "state": "active", "notes": []}
        async with asyncio.timeout(3):
            await session.runtime._emit("reflection.started")
            await ws.sending.wait()
            await session.runtime._emit("history.recalling")
            terminal = asyncio.create_task(session.runtime._emit(kind, goal="test"))
            await asyncio.sleep(0)
            ws.release.set()
            await terminal
        types = [msg["type"] for msg in ws.sent]
        assert types == [
            "computer.label.updated",
            *(["error"] if kind == "error" else []),
            "task.updated",
            "task.outcome",
            "computer.label.updated",
        ]
        assert ws.sent[-1]["data"] == {"label": "Listening"}

    asyncio.run(check())


def test_pause_supersedes_unsent_progress(tmp_path):
    async def check():
        ws = SlowSocket()
        session = make_session(tmp_path, ws)
        ws.release.set()
        await session.runtime._emit("reflection.started")
        await session.set_label("Paused")
        await session._progress_task
        assert [msg["data"] for msg in ws.sent] == [{"label": "Paused"}]

    asyncio.run(check())


def test_disconnect_cancels_blocked_progress_sender(tmp_path):
    class DisconnectingSocket(SlowSocket):
        async def accept(self):
            pass

        async def receive(self):
            await self.sending.wait()
            return {"type": "websocket.disconnect"}

    async def check():
        ws = DisconnectingSocket()
        session = make_session(tmp_path, ws)
        async with asyncio.timeout(3):
            await session.runtime._emit("reflection.started")
            await session.run()
        await session.runtime._emit("assistant.reply", source="verification", text="Too late")
        await session.runtime._emit("reflection.started")
        assert not ws.sent
        assert not session._send_lock.locked()
        assert session._progress_task is None or session._progress_task.done()

    asyncio.run(check())


def test_closed_transport_does_not_commit_failed_label(tmp_path):
    from websockets.exceptions import ConnectionClosed

    class ClosedSocket:
        async def send_text(self, payload):
            raise ConnectionClosed(None, None)

    async def check():
        session = make_session(tmp_path, ClosedSocket())
        session._queue_progress("Search")
        await session._progress_task
        assert (session.status_label, session.status_detail) == ("Listening", None)
        with pytest.raises(ConnectionClosed):
            await session.set_label("Paused")
        assert session.status_label == "Listening"

    asyncio.run(check())


def test_live_stop_invalidates_progress_waiting_for_send_lock(tmp_path):
    async def check():
        ws = SlowSocket()
        session = make_session(tmp_path, ws)
        async with asyncio.timeout(3):
            blocked = asyncio.create_task(session.emit("say", text="first"))
            await ws.sending.wait()
            session._queue_progress("Action")
            await asyncio.sleep(0)
            session._queue_progress("Search")
            stop = asyncio.create_task(session.handle_json('{"type":"live.stop","data":{}}'))
            await asyncio.sleep(0)
            session._queue_progress("Planning")
            ws.release.set()
            await asyncio.gather(blocked, stop, session._progress_task)
        assert [msg["data"] for msg in ws.sent] == [{"text": "first"}, {"on": False}, {"label": "Idle"}]

    asyncio.run(check())


@pytest.mark.parametrize("physical", [False, True])
def test_emergency_stop_runs_before_blocked_tts(tmp_path, physical):
    from unittest.mock import AsyncMock

    async def check():
        ws = SlowSocket()
        session = make_session(tmp_path, ws)
        session.runtime.stop_current = AsyncMock()
        session._tts_client_speaking = True
        async with asyncio.timeout(3):
            stop = asyncio.create_task(session._handle_global_esc(False) if physical else session.stop_from_client())
            await ws.sending.wait()
            session.runtime.stop_current.assert_awaited_once()
            session._queue_progress("Action")
            ws.release.set()
            await stop
        assert [msg["type"] for msg in ws.sent] == ["tts.stop"]

    asyncio.run(check())


def test_queue_progress_after_close_is_safe_without_running_loop(tmp_path):
    session = make_session(tmp_path, SlowSocket())
    session._closing = True
    session._queue_progress("Action")
    assert session._pending_progress is None and session._progress_task is None


def test_monitor_stops_even_when_start_raises(tmp_path, monkeypatch):
    from unittest.mock import AsyncMock, Mock
    from skydive_agent.api import skydive_session

    async def check():
        ws = SlowSocket()
        ws.accept = AsyncMock()
        session = make_session(tmp_path, ws)
        session.base_runtime.cfg.agent.dry_run = False
        monitor = Mock()
        monitor.start.side_effect = RuntimeError("monitor unavailable")
        monkeypatch.setattr(skydive_session, "GlobalEscMonitor", Mock(return_value=monitor))
        with pytest.raises(RuntimeError, match="monitor unavailable"):
            await session.run()
        monitor.stop.assert_called_once()

    asyncio.run(check())


@pytest.mark.parametrize("source", ["button", "escape", "physical_esc", "live.stop"])
def test_stop_cancels_realtime_worker_and_queue_before_socket_unblocks(tmp_path, source):
    from unittest.mock import AsyncMock

    async def check():
        ws = SlowSocket()
        session = make_session(tmp_path, ws)
        session._tts_client_speaking = True
        session._active_task_id = "1"
        session._tasks["1"] = {"task_id": "1", "state": "active", "notes": []}
        session.runtime.stop_current = AsyncMock(wraps=session.runtime.stop_current)
        bridge = session._ensure_realtime_bridge()
        bridge._active_turn_opened_task = True
        bridge._get_latest_frame = lambda: None
        dispatched = []
        started = asyncio.Event()

        async def execute(cmd, frame):
            started.set()
            await session.emit("computer.safety.started")
            dispatched.append(cmd.verb)

        bridge._execute_action = execute
        bridge.provider = "openai_realtime"
        provider_write = asyncio.Event()

        async def send(raw):
            provider_write.set()
            await ws.release.wait()

        bridge._ws = AsyncMock()
        bridge._ws.send = send
        async with asyncio.timeout(3):
            blocker = asyncio.create_task(session.emit("say", text="blocked"))
            await ws.sending.wait()
            worker = bridge._exec_worker_task = asyncio.create_task(bridge._action_worker_loop())
            bridge._enqueue_text_delta("click 20 20\nclick 30 30\n")
            await started.wait()
            assert bridge._exec_queue.qsize() == 1
            if source == "live.stop":
                stopping = asyncio.create_task(session.handle_json('{"type":"live.stop","data":{}}'))
            elif source == "escape":
                stopping = asyncio.create_task(session._handle_global_esc(False))
            elif source == "physical_esc":
                session._tts_client_speaking = False
                session._on_global_esc(False)
                stopping = asyncio.sleep(0)
            else:
                stopping = asyncio.create_task(session.stop_from_client())
            await provider_write.wait()
            if source != "live.stop":
                session.runtime.stop_current.assert_awaited_once()
            else:
                session.runtime.stop_current.assert_not_awaited()
            assert bridge._turn_cancelled and bridge._exec_queue.empty()
            assert worker.cancelled()
            bridge._enqueue_text_delta("click 40 40\n")
            ws.release.set()
            await asyncio.gather(blocker, stopping)
            assert dispatched == []
            assert bridge._exec_queue.empty()
            # The next turn still has a functioning worker.
            started.clear()
            bridge._reset_turn_state()
            bridge._enqueue_text_delta("click 50 50\n")
            await started.wait()
            assert dispatched == ["click"]
            await bridge.aclose()

    asyncio.run(check())
