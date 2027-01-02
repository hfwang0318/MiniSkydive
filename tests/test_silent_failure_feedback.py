"""Failure/abort paths must tell the user what happened and never leave a task stuck running."""
from __future__ import annotations

import asyncio
import io
import json

from PIL import Image
from starlette.testclient import TestClient

from skydive_agent.agent.runtime import SkyDiveRuntime, format_task_failure_message
from skydive_agent.api.skydive_session import MEDIA_HEADER
from skydive_agent.api.server import create_app
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AgentConfig, AppConfig, VADConfig
from skydive_agent.context.history_store import HistoryStore
from skydive_agent.llm.client import LLMCallResult


def _jpeg(w: int = 800, h: int = 500) -> bytes:
    buf = io.BytesIO()
    Image.new("RGB", (w, h), (30, 40, 50)).save(buf, format="JPEG", quality=60)
    return buf.getvalue()


class _StubLLM:
    def __init__(self, fast_lines: list[str], reflection: str, *, fail_fast: Exception | None = None):
        self.fast_lines = fast_lines
        self.reflection = reflection
        self.fail_fast = fail_fast
        self.last_usage: dict = {}
        self.last_ttft_ms: float | None = 2.0

    async def stream_fast_action(self, messages):
        if self.fail_fast is not None:
            raise self.fail_fast
        for line in self.fast_lines:
            yield line + "\n"

    async def reflect_low_thinking(self, messages) -> LLMCallResult:
        return LLMCallResult(content=self.reflection, reasoning_content="", elapsed_ms=5.0, usage={})

    async def aclose(self) -> None:
        return None


def _cfg(tmp_path) -> AppConfig:
    cfg = AppConfig(
        vad=VADConfig(backend="energy"),
        agent=AgentConfig(dry_run=True, auto_capture_screen=False),
    )
    cfg.context.runs_dir = str(tmp_path)
    return cfg


def test_planner_blocker_emits_user_visible_failure_and_reason(tmp_path):
    llm = _StubLLM(
        ['escalate "stuck on login"'],
        json.dumps({
            "task_completed": False,
            "should_continue": False,
            "next_action_plan": "无法继续：当前页面需要登录",
        }),
    )
    rt = SkyDiveRuntime(_cfg(tmp_path), llm=llm, asr=MockASR(), history=HistoryStore(tmp_path, session_id="paused"))
    rt.update_frame(_jpeg(), 800, 500, label="screen")
    events = []
    rt.on_event(events.append)

    result = asyncio.run(rt.submit_text("帮我完成设置", wait=True))

    assert result["status"] == "paused"
    assert "任务未能完成，已停止" in result["message"]
    assert "当前页面需要登录" in result["message"]
    completed = [e for e in events if e.type == "task.completed"][-1]
    assert completed.data["status"] == "paused"
    assert completed.data["message"] == result["message"]
    replies = [e for e in events if e.type == "assistant.reply" and e.data.get("source") == "system"]
    assert replies and replies[-1].data["text"] == result["message"]
    assert rt._state == "idle"


def test_invalid_reflection_json_fails_loudly_with_reason(tmp_path):
    llm = _StubLLM(['escalate "stuck"'], "not valid json at all")
    rt = SkyDiveRuntime(_cfg(tmp_path), llm=llm, asr=MockASR(), history=HistoryStore(tmp_path, session_id="badjson"))
    rt.update_frame(_jpeg(), 800, 500, label="screen")
    events = []
    rt.on_event(events.append)

    result = asyncio.run(rt.submit_text("继续完成任务", wait=True))

    assert result["status"] == "paused"
    assert "已暂停" in result["message"]
    assert "无法获取最新画面" in result["message"]
    assert any(e.type == "assistant.reply" and e.data.get("source") == "verification" for e in events)
    completed = [e for e in events if e.type == "task.completed"][-1]
    assert completed.data["message"] == result["message"]
    assert rt._state == "idle"


def test_max_steps_exhaustion_notifies_user_instead_of_silent_stop(tmp_path):
    cfg = _cfg(tmp_path)
    cfg.agent.max_steps_per_task = 1
    llm = _StubLLM(
        ['escalate "keep going"'],
        json.dumps({
            "task_completed": False,
            "should_continue": True,
            "next_action_plan": "click 100 200",
        }),
    )
    rt = SkyDiveRuntime(cfg, llm=llm, asr=MockASR(), history=HistoryStore(tmp_path, session_id="maxsteps"))
    rt.update_frame(_jpeg(), 800, 500, label="screen")
    events = []
    rt.on_event(events.append)

    result = asyncio.run(rt.submit_text("一直点击直到完成", wait=True))

    assert result["status"] == "max_steps"
    assert "任务未能完成，已停止" in result["message"]
    assert "最大步数" in result["message"] and "1 步" in result["message"]
    replies = [e for e in events if e.type == "assistant.reply" and e.data.get("source") == "system"]
    assert replies and "最大步数" in replies[-1].data["text"]
    completed = [e for e in events if e.type == "task.completed"][-1]
    assert completed.data["status"] == "max_steps"
    assert completed.data["message"] == result["message"]


def test_pre_loop_setup_exception_reports_failure_and_resets_running_state(tmp_path):
    """An error before the old try-block (e.g. initial frame capture) used to leave state='running' with no feedback."""
    llm = _StubLLM(['done "ok"'], '{"task_completed": true, "should_continue": false, "next_action_plan": ""}')

    def failing_provider(seq: int):
        raise RuntimeError("capture failed")

    rt = SkyDiveRuntime(
        _cfg(tmp_path),
        llm=llm,
        asr=MockASR(),
        history=HistoryStore(tmp_path, session_id="preloop"),
        frame_provider=failing_provider,
    )
    events = []
    rt.on_event(events.append)

    result = asyncio.run(rt.submit_text("帮我截图并操作", wait=True))

    assert result["status"] == "error"
    assert "任务执行失败，已停止" in result["message"]
    assert "capture failed" in result["message"]
    assert rt._state == "idle"
    assert rt._current_goal is None
    assert rt._active_task is not None and rt._active_task.done()
    errors = [e for e in events if e.type == "error"]
    assert errors and "capture failed" in errors[-1].data["message"]
    assert "任务执行失败，已停止" in errors[-1].data["message"]
    replies = [e for e in events if e.type == "assistant.reply" and e.data.get("source") == "system"]
    assert replies and "capture failed" in replies[-1].data["text"]
    completed = [e for e in events if e.type == "task.completed"][-1]
    assert completed.data["status"] == "error"
    assert completed.data["message"] == result["message"]


def test_mid_task_llm_exception_emits_explicit_failure_in_app_session(tmp_path):
    llm = _StubLLM([], "", fail_fast=RuntimeError("transient connection reset"))
    cfg = _cfg(tmp_path)
    rt = SkyDiveRuntime(cfg, llm=llm, asr=MockASR(), history=HistoryStore(tmp_path, session_id="mid-error"))
    app = create_app(runtime=rt)

    with TestClient(app) as client:
        with client.websocket_connect("/v1/session") as ws:
            ws.send_json({
                "type": "session.create",
                "id": "c1",
                "ts": 0.0,
                "data": {"client": "MiniSkydive/0.2", "displays": [], "modes": ["drive"], "mode": "drive", "drive_consent": True},
            })
            assert ws.receive_json()["type"] == "session.created"
            assert ws.receive_json()["type"] == "computer.label.updated"
            ws.send_bytes(MEDIA_HEADER.pack(1, 0.1, 1) + _jpeg())
            ws.send_json({"type": "input.text.append", "id": "t1", "ts": 0.2, "data": {"text": "帮我打开设置"}})

            error_messages: list[str] = []
            stopped_task: dict | None = None
            for _ in range(20):
                ev = ws.receive_json()
                if ev["type"] == "error":
                    error_messages.append(ev["data"]["message"])
                if ev["type"] == "task.updated" and ev["data"]["state"] == "stopped":
                    stopped_task = ev["data"]
                    break

            assert error_messages, "Expected user-visible error event"
            assert "任务执行失败，已停止" in error_messages[-1]
            assert "transient connection reset" in error_messages[-1]
            assert stopped_task is not None
            assert any("任务执行失败，已停止" in note for note in stopped_task["notes"])


def test_app_session_paused_task_emits_say_feedback_and_task_note(tmp_path):
    llm = _StubLLM(['escalate "stuck"'], "not valid json")
    rt = SkyDiveRuntime(_cfg(tmp_path), llm=llm, asr=MockASR(), history=HistoryStore(tmp_path, session_id="app-paused"))
    app = create_app(runtime=rt)

    with TestClient(app) as client:
        with client.websocket_connect("/v1/session") as ws:
            ws.send_json({
                "type": "session.create",
                "id": "c1",
                "ts": 0.0,
                "data": {"client": "MiniSkydive/0.2", "displays": [], "modes": ["drive"], "mode": "drive", "drive_consent": True},
            })
            assert ws.receive_json()["type"] == "session.created"
            assert ws.receive_json()["type"] == "computer.label.updated"
            ws.send_bytes(MEDIA_HEADER.pack(1, 0.1, 1) + _jpeg())
            ws.send_json({"type": "input.text.append", "id": "t1", "ts": 0.2, "data": {"text": "帮我完成任务"}})

            said: list[str] = []
            stopped_task: dict | None = None
            for _ in range(20):
                ev = ws.receive_json()
                if ev["type"] == "say":
                    said.append(ev["data"]["text"])
                if ev["type"] == "task.updated" and ev["data"]["state"] == "stopped":
                    stopped_task = ev["data"]
                    break

            assert said, "Expected a user-visible say feedback event"
            assert "已暂停" in said[-1]
            assert "无法获取最新画面" in said[-1]
            assert stopped_task is not None
            assert any("已暂停" in note for note in stopped_task["notes"])


def test_normal_completion_has_no_failure_notice(tmp_path):
    llm = _StubLLM(['say "完成了"', 'done "已完成"'], '{"task_completed": true, "should_continue": false, "next_action_plan": ""}')
    rt = SkyDiveRuntime(_cfg(tmp_path), llm=llm, asr=MockASR(), history=HistoryStore(tmp_path, session_id="normal"))
    rt.update_frame(_jpeg(), 800, 500, label="screen")
    events = []
    rt.on_event(events.append)

    result = asyncio.run(rt.submit_text("简单问答", wait=True))

    assert result["status"] == "completed"
    assert "message" not in result
    assert not any(e.type == "assistant.reply" and e.data.get("source") == "system" for e in events)
    completed = [e for e in events if e.type == "task.completed"][-1]
    assert completed.data["status"] == "completed"
    assert "message" not in completed.data
    assert format_task_failure_message("completed") == ""
