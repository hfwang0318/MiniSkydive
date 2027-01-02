"""Regression tests for tolerant reflection JSON parsing and non-aborting malformed reflections."""
from __future__ import annotations

import asyncio
import json
import time
from pathlib import Path
from typing import Any, AsyncIterator

import pytest

from skydive_agent.agent.reflector import parse_reflection_json
from skydive_agent.agent.runtime import SkyDiveRuntime
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AppConfig, VADConfig
from skydive_agent.types import ScreenFrame
from skydive_agent.llm.client import LLMCallResult


def test_parse_reflection_json_accepts_common_model_variants() -> None:
    # List-valued plan -> newline-joined action lines
    d = parse_reflection_json(
        '{"task_completed": false, "should_continue": true, "next_action_plan": ["click 10 20", "type hello"]}'
    )
    assert d.task_completed is False and d.should_continue is True
    assert d.next_action_plan == "click 10 20\ntype hello"

    # Ambiguous partial decisions must go through visual verification.
    for ambiguous in (
        '{"should_continue": true, "next_action_plan": "click 10 20"}',
        '{"task_completed": false, "next_action_plan": "press return"}',
        '{"task_completed": true, "next_action_plan": ""}',
        '{"task_completed": false, "should_continue": true, "next_action_plan": "click 10 20"}'
        ' Note: fallback schema is {"task_completed": true}',
        "{'task_completed': True, 'task_completed': False, 'should_continue': False}",
    ):
        with pytest.raises(ValueError):
            parse_reflection_json(ambiguous)

    # Nested envelope
    d = parse_reflection_json(
        '{"decision": {"task_completed": true, "should_continue": false, "next_action_plan": ""}}'
    )
    assert d.task_completed is True and d.should_continue is False

    # Single-quoted Python-literal dict, numeric plan, bool strings, fenced prose, aliases
    assert parse_reflection_json("{'task_completed': False, 'should_continue': True, 'next_action_plan': 'click 1 2'}").next_action_plan == "click 1 2"
    assert parse_reflection_json('{"task_completed": false, "should_continue": true, "next_action_plan": 123}').next_action_plan == "123"
    d = parse_reflection_json('{"task_completed": "no", "should_continue": "yes", "next_action_plan": "click 1 2"}')
    assert d.task_completed is False and d.should_continue is True
    d = parse_reflection_json(
        'Here is the JSON:\n```json\n{"task_completed": true, "should_continue": false, "next_action_plan": ""}\n```'
    )
    assert d.task_completed is True and d.should_continue is False
    d = parse_reflection_json('{"completed": false, "need_continue": true, "next_step": "click 3 4"}')
    assert d.should_continue is True and d.next_action_plan == "click 3 4"

    # Unrelated leading braces are skipped in favor of the reflection object
    d = parse_reflection_json(
        'context {"x": 1}\n{"task_completed": true, "should_continue": false, "next_action_plan": ""}'
    )
    assert d.task_completed is True

    # Genuinely unusable output still raises (the runtime handles it as a transient parse failure)
    with pytest.raises(ValueError):
        parse_reflection_json("I cannot decide yet")
    with pytest.raises(ValueError):
        parse_reflection_json("{}")


def _runtime(tmp_path: Path, llm: Any) -> SkyDiveRuntime:
    cfg = AppConfig(vad=VADConfig(backend="energy"))
    cfg.context.runs_dir = str(tmp_path / "runs")
    cfg.agent.dry_run = True
    cfg.agent.auto_capture_screen = False
    cfg.agent.fast_burst_max_steps = 12
    rt = SkyDiveRuntime(
        cfg, llm=llm, asr=MockASR(),
        # Simulate delivery after the request even on a coarse Windows clock.
        fresh_frame_provider=lambda seq: ScreenFrame(b"fresh", 320, 180, seq=seq, ts=time.time() + 0.05),
    )
    rt.update_frame(b"fake-jpeg-bytes", 320, 180, label="init")
    return rt


class _OneBadReflectLLM:
    """First reflection is garbage, second is valid; the task must keep running after the first."""

    def __init__(self) -> None:
        self.last_usage: dict[str, Any] = {}
        self.last_ttft_ms: float | None = 5.0
        self.fast_calls = 0
        self.reflect_calls = 0
        self.reflect_prompts: list[list[dict[str, Any]]] = []

    async def stream_fast_action(self, messages: list[dict[str, Any]]) -> AsyncIterator[str]:
        self.fast_calls += 1
        if self.fast_calls == 1:
            yield "click 40 50\n"
        else:
            yield 'done "finished"\n'

    async def reflect_low_thinking(self, messages: list[dict[str, Any]]) -> LLMCallResult:
        self.reflect_calls += 1
        self.reflect_prompts.append(messages)
        if self.reflect_calls == 1:
            return LLMCallResult(content="I think we should keep going but this is not JSON")
        return LLMCallResult(content='{"task_completed": true, "should_continue": false, "next_action_plan": ""}')

    async def verify_reflection(self, messages: list[dict[str, Any]]) -> LLMCallResult:
        return LLMCallResult(content='{"outcome":"continue","evidence":"Results shown","plan":"Read results"}')

    async def aclose(self) -> None:
        return None


def test_malformed_reflection_does_not_abort_runnable_task(tmp_path: Path) -> None:
    llm = _OneBadReflectLLM()
    rt = _runtime(tmp_path, llm)
    res = asyncio.run(rt.submit_text("click the button", source="text", wait=True))
    assert res["status"] == "completed"
    # fast#1 click -> fast#2 done -> reflect#1 malformed -> fast#3 done -> reflect#2 valid
    assert llm.fast_calls == 3  # fast step ran after the malformed reflection
    assert llm.reflect_calls == 2

    # The stored assistant reply for the failed reflection is valid JSON, not the raw garbage.
    assistant_texts = [t.text for t in rt.memory._turns if t.role == "assistant"]
    assert all("not JSON" not in t for t in assistant_texts)
    fallback_replies = [t for t in assistant_texts if "Read results" in t]
    assert len(fallback_replies) == 1
    parsed = json.loads(fallback_replies[0])
    assert parsed["task_completed"] is False and parsed["should_continue"] is True
    assert parsed["next_action_plan"] == "Read results"


class _AlwaysBadReflectLLM:
    def __init__(self) -> None:
        self.last_usage: dict[str, Any] = {}
        self.last_ttft_ms: float | None = 5.0
        self.fast_calls = 0
        self.reflect_calls = 0

    async def stream_fast_action(self, messages: list[dict[str, Any]]) -> AsyncIterator[str]:
        self.fast_calls += 1
        yield 'click 40 50\ndone "check"\n'

    async def reflect_low_thinking(self, messages: list[dict[str, Any]]) -> LLMCallResult:
        self.reflect_calls += 1
        return LLMCallResult(content="still not JSON")

    async def aclose(self) -> None:
        return None


def test_two_consecutive_malformed_reflections_pause_instead_of_looping(tmp_path: Path) -> None:
    llm = _AlwaysBadReflectLLM()
    rt = _runtime(tmp_path, llm)
    res = asyncio.run(rt.submit_text("click the button", source="text", wait=True))
    assert res["status"] == "paused"
    assert llm.reflect_calls == 2  # paused after the second consecutive parse failure
    assert res["last_reflection"]["should_continue"] is False
    assert "已暂停" in res["message"]
    assert llm.fast_calls == 1
