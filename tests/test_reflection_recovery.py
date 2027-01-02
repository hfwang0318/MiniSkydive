"""Offline reflection protocol and verification tests. No real actions or model calls."""
import asyncio
import json
import time
from types import SimpleNamespace
from unittest.mock import AsyncMock

import httpx
import pytest

from skydive_agent.actions.executor import CallbackExecutor
from skydive_agent.agent.reflector import parse_reflection_json
from skydive_agent.agent.runtime import SkyDiveRuntime
from skydive_agent.api.skydive_session import SkydiveAppSession
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AppConfig, LLMConfig, VADConfig
from skydive_agent.context.history_store import HistoryStore
from skydive_agent.llm.client import LLMCallResult, UnifiedDualModeLLM
from skydive_agent.types import ActionResult, ScreenFrame

DONE = '{"task_completed":true,"should_continue":false,"next_action_plan":""}'
BAD = 'invalid-model-output'
CONTINUE = '{"outcome":"continue","evidence":"Results tab visible","plan":"Read the results"}'
VERIFIED = '{"outcome":"completed","evidence":"Saved confirmation visible","plan":""}'


def test_recover_envelope_extra_data_and_array_plan():
    decision = parse_reflection_json(
        'Report: {"reflection":{"completed":"false","need_continue":true,'
        '"next_step":["inspect {field}", "open details"]}}\n{"extra":"metadata"}'
    )
    assert decision.should_continue and decision.next_action_plan == "inspect {field}\nopen details"
    assert parse_reflection_json('~~~\n' + DONE + '\n{}').task_completed


@pytest.mark.parametrize("raw", [
    DONE + '{"task_completed":false,"should_continue":false}',
    '{"task_completed":true,"should_continue":true,"plan":"continue"}',
    '{"completed":true,"completed":false,"should_continue":false}',
    '{"decision":' + DONE,
    '{"next_action_plan":""}',
    '{"should_continue":false}',
])
def test_never_guess_completion(raw):
    with pytest.raises(ValueError):
        parse_reflection_json(raw)


def run_task(tmp_path, check, *, first=BAD, stale=False):
    events, actions, checks, fast = [], [], [], []
    frame = ScreenFrame(b"new-image", 40, 40, ts=1) if stale else None

    class Model:
        last_usage = {}
        last_ttft_ms = 0

        async def stream_fast_action(self, messages):
            fast.append(messages)
            yield 'click 3 4\ndone "check"' if len(fast) == 1 else 'done "read"'

        async def reflect_low_thinking(self, messages):
            return LLMCallResult(content=first if len(fast) == 1 else DONE)

        async def verify_reflection(self, messages):
            checks.append(messages)
            if isinstance(check, Exception):
                raise check
            return LLMCallResult(content=check)

    async def execute(cmd, _frame):
        actions.append(cmd.verb)
        return ActionResult(command=cmd, ok=True, simulated=True)

    cfg = AppConfig(vad=VADConfig(backend="energy"))
    cfg.agent.auto_capture_screen = False
    cfg.agent.post_action_settle_ms = 0
    rt = SkyDiveRuntime(
        cfg, llm=Model(), asr=MockASR(), executor=CallbackExecutor(execute),
        history=HistoryStore(tmp_path, session_id="recovery"),
        # Simulate delivery after the request even on a coarse Windows clock.
        fresh_frame_provider=lambda seq: frame or ScreenFrame(b"new-image", 40, 40, seq=seq, ts=time.time() + 0.05),
    )
    rt.on_event(events.append)
    result = asyncio.run(rt.submit_text("Check the search results", wait=True))
    assert BAD not in str(rt.memory.messages())
    assert actions.count("click") == 1
    return result, events, checks, fast


@pytest.mark.parametrize("check", [
    '{"outcome":"uncertain","evidence":"Loading","plan":""}',
    '{"outcome":"completed","evidence":"","plan":""}',
    CONTINUE.replace("Read the results", "run_bash echo test"),
    CONTINUE.replace("Read the results", "bash echo test"),
    CONTINUE.replace("Read the results", "search_history last 5m"),
    DONE, BAD, "", RuntimeError("private transport details"),
])
def test_unconfirmed_pauses_and_reports(tmp_path, check):
    result, events, checks, fast = run_task(tmp_path, check)
    assert result["status"] == "paused" and len(checks) == len(fast) == 1
    notice, = [e for e in events if e.type == "assistant.reply"]
    assert notice.data["text"] == result["message"] and "已暂停" in result["message"]
    assert "private" not in result["message"]
    wire = SimpleNamespace(emit=AsyncMock(), _closing=False)
    asyncio.run(SkydiveAppSession._on_runtime_event(wire, notice))
    wire.emit.assert_awaited_once_with("say", text=result["message"])


def test_no_fresh_screen_no_retry(tmp_path):
    result, _, checks, _ = run_task(tmp_path, VERIFIED, stale=True)
    assert result["status"] == "paused" and not checks and "最新画面" in result["message"]


@pytest.mark.parametrize("check,turns", [(VERIFIED, 1), (CONTINUE, 2)])
def test_verified_result(tmp_path, check, turns):
    result, _, checks, fast = run_task(tmp_path, check)
    assert result["status"] == "completed" and len(fast) == turns and len(checks) == 1
    assert [m["role"] for m in checks[0]] == ["system", "user"]
    image = checks[0][-1]["content"][-1]
    assert "click 3 4" in str(checks) and "run_bash" not in str(checks)
    assert image["type"] == "image_url" and BAD not in str(checks)
    if turns == 2:
        assert image in fast[1][-1]["content"]


def test_recover_locally_without_request(tmp_path):
    result, _, checks, _ = run_task(tmp_path, "", first=DONE + '\n{"metadata":1}')
    assert result["status"] == "completed" and not checks


@pytest.mark.parametrize("url,model,dialect,effort", [
    ("https://api.deepseek.com/v1", "deepseek-flash", "deepseek", "max"),
    ("http://127.0.0.1:8000/v1", "deepseek-flash", "deepseek", "max"),
    ("http://127.0.0.1:8000/v1", "qwen4", "qwen4", "low"),
])
def test_only_verification_requests_max_when_supported(url, model, dialect, effort):
    payloads = []

    def handler(request):
        if request.url.path.endswith("/_dedup_health"):
            return httpx.Response(404)
        payloads.append(json.loads(request.content))
        return httpx.Response(200, json={"choices": [{"message": {"content": "" if len(payloads) == 2 else DONE}}]})

    async def exercise():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            cfg = LLMConfig(base_url=url, model=model, dialect=dialect, api_key_value="test")
            llm = UnifiedDualModeLLM(cfg, http_client=client)
            for call in (llm.reflect_low_thinking, llm.verify_reflection, llm.reflect_low_thinking):
                await call([{"role": "user", "content": "check"}])
            assert cfg.reflect_reasoning_effort == "low"

    asyncio.run(exercise())
    assert [p.get("chat_template_kwargs", p)["reasoning_effort"] for p in payloads] == ["low", effort, "low"]


@pytest.mark.parametrize("other", [
    "{'task_completed':false,'should_continue':true,'next_action_plan':'wait'}",
    "{'task_completed': False, 'should_continue': True, 'next_action_plan': 'wait'}",
    "{task_completed: false, should_continue: true, next_action_plan: 'wait'}",
    "{'decision': " + DONE,
    '{"result":{"reflection":{"completed":false,"continue":true,"plan":"wait"}}}',
])
@pytest.mark.parametrize("reverse", [True, False])
def test_conflicting_fragment_requires_verification(tmp_path, other, reverse):
    first = "\n".join([other, DONE] if reverse else [DONE, other])
    result, _, checks, fast = run_task(tmp_path, '{"outcome":"uncertain","evidence":"Pending","plan":""}', first=first)
    assert result["status"] == "paused"
    assert len(checks) == len(fast) == 1
    assert "已暂停" in result["message"]
