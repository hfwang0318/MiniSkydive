from __future__ import annotations

import asyncio
import json

from skydive_agent.actions.executor import CallbackExecutor
from skydive_agent.agent.runtime import SkyDiveRuntime
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AppConfig, VADConfig
from skydive_agent.context.history_store import HistoryStore
from skydive_agent.llm.client import LLMCallResult
from skydive_agent.types import ActionResult


class _PauseThenClickLLM:
    """Soft-pauses the runtime (like VAD speech_start) right before emitting a click."""

    def __init__(self) -> None:
        self.last_usage: dict = {}
        self.last_ttft_ms = 1.0
        self.rt: SkyDiveRuntime | None = None

    async def stream_fast_action(self, messages):
        assert self.rt is not None
        self.rt.set_soft_pause(True)
        yield "click 12 15\n"

    async def reflect_low_thinking(self, messages) -> LLMCallResult:
        return LLMCallResult(
            content=json.dumps({
                "task_completed": True,
                "should_continue": False,
                "next_action_plan": "",
                "reason": "done",
                "confidence": 0.99,
            }),
            elapsed_ms=1.0,
        )

    async def aclose(self):
        return None


def _make_runtime(tmp_path, executed: list[float]) -> SkyDiveRuntime:
    llm = _PauseThenClickLLM()

    async def exec_cb(cmd, frame):
        executed.append(asyncio.get_running_loop().time())
        return ActionResult(command=cmd, ok=True, simulated=True)

    rt = SkyDiveRuntime(
        AppConfig(vad=VADConfig(backend="energy")),
        llm=llm,
        asr=MockASR(),
        executor=CallbackExecutor(exec_cb),
        history=HistoryStore(tmp_path, session_id="soft-pause-timeout"),
    )
    llm.rt = rt
    rt._soft_pause_timeout_s = 0.05
    return rt


def test_soft_pause_timeout_does_not_resume_while_user_is_still_speaking(tmp_path):
    executed: list[float] = []
    rt = _make_runtime(tmp_path, executed)
    speaking = {"on": True}
    rt.soft_pause_hold = lambda: speaking["on"]

    async def scenario():
        run = asyncio.create_task(rt.submit_text("click the button", wait=True))
        # Several timeout periods pass while the user is still talking.
        await asyncio.sleep(0.4)
        assert executed == [], "queued click was dispatched while the user was still speaking"
        released_at = asyncio.get_running_loop().time()
        speaking["on"] = False
        return released_at, await asyncio.wait_for(run, timeout=5)

    released_at, res = asyncio.run(scenario())
    assert res["status"] == "completed"
    # The queued click only runs once the user has finished speaking.
    assert executed and executed[0] >= released_at


def test_soft_pause_timeout_still_resumes_when_nothing_is_pending(tmp_path):
    executed: list[float] = []
    rt = _make_runtime(tmp_path, executed)
    rt.soft_pause_hold = lambda: False

    # Nothing from the user is pending, so the old fallback still unblocks the task after the timeout.
    res = asyncio.run(asyncio.wait_for(rt.submit_text("click the button", wait=True), timeout=5))
    assert res["status"] == "completed"
    assert executed
