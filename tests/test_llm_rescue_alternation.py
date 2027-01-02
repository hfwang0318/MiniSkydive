"""Regression tests: reflection rescue must not send two consecutive user messages."""
from __future__ import annotations

import asyncio
import copy
import json
from typing import Any

import httpx

from skydive_agent.config import LLMConfig
from skydive_agent.llm.client import UnifiedDualModeLLM


def _cfg() -> LLMConfig:
    return LLMConfig(base_url="http://127.0.0.1:9/v1", model="test-model", api_key_value="k", dialect="qwen4")


def _run_reflect(messages: list[dict[str, Any]], *, rescue_content: str = "") -> tuple[Any, list[dict[str, Any]]]:
    payloads: list[dict[str, Any]] = []

    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.path.endswith("/_dedup_health"):
            return httpx.Response(404)
        payloads.append(json.loads(request.content))
        if len(payloads) == 1:
            return httpx.Response(
                200,
                json={
                    "choices": [{"message": {"content": "", "reasoning_content": "deep thoughts about the screen"}}],
                    "usage": {"prompt_tokens": 100},
                },
            )
        return httpx.Response(
            200,
            json={
                "choices": [{"message": {"content": rescue_content}}],
                "usage": {"prompt_tokens": 120},
            },
        )

    async def _call() -> Any:
        client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        llm = UnifiedDualModeLLM(_cfg(), http_client=client)
        try:
            return await llm.reflect_low_thinking(messages)
        finally:
            await client.aclose()

    return asyncio.run(_call()), payloads


def test_rescue_merges_instruction_into_last_user_message() -> None:
    messages = [
        {"role": "system", "content": "sys"},
        {"role": "user", "content": "first"},
        {"role": "assistant", "content": "ok"},
        {"role": "user", "content": "reflect now"},
    ]
    original = copy.deepcopy(messages)
    res, payloads = _run_reflect(
        messages, rescue_content='{"task_completed": true, "should_continue": false, "next_action_plan": ""}'
    )
    assert "task_completed" in res.content
    assert len(payloads) == 2
    roles = [m["role"] for m in payloads[1]["messages"]]
    assert roles == ["system", "user", "assistant", "user"]  # no consecutive user messages
    rescue_text = payloads[1]["messages"][-1]["content"]
    assert isinstance(rescue_text, str)
    assert rescue_text.startswith("reflect now")
    assert "[Completed reasoning excerpt]" in rescue_text
    assert "deep thoughts about the screen" in rescue_text
    assert "Output ONLY the final valid JSON object" in rescue_text
    # The caller's message list must not be mutated
    assert messages == original


def test_rescue_appends_text_part_to_multimodal_last_user_message() -> None:
    messages = [
        {"role": "system", "content": "sys"},
        {
            "role": "user",
            "content": [
                {"type": "text", "text": "reflect on this screenshot"},
                {"type": "image_url", "image_url": {"url": "data:image/jpeg;base64,AAAA"}},
            ],
        },
    ]
    original = copy.deepcopy(messages)
    _res, payloads = _run_reflect(
        messages, rescue_content='{"task_completed": false, "should_continue": true, "next_action_plan": "click 1 2"}'
    )
    assert len(payloads) == 2
    roles = [m["role"] for m in payloads[1]["messages"]]
    assert roles == ["system", "user"]
    parts = payloads[1]["messages"][-1]["content"]
    assert isinstance(parts, list) and len(parts) == 3
    assert parts[0] == {"type": "text", "text": "reflect on this screenshot"}
    assert parts[1]["type"] == "image_url"
    assert parts[2]["type"] == "text" and "[Completed reasoning excerpt]" in parts[2]["text"]
    assert messages == original


def test_rescue_appends_user_turn_when_messages_end_with_assistant() -> None:
    messages = [
        {"role": "system", "content": "sys"},
        {"role": "user", "content": "hi"},
        {"role": "assistant", "content": "ok"},
    ]
    _res, payloads = _run_reflect(messages, rescue_content='{"task_completed": true, "should_continue": false, "next_action_plan": ""}')
    assert len(payloads) == 2
    roles = [m["role"] for m in payloads[1]["messages"]]
    assert roles == ["system", "user", "assistant", "user"]
    assert "[Completed reasoning excerpt]" in payloads[1]["messages"][-1]["content"]


def test_no_rescue_request_when_primary_call_returns_content() -> None:
    calls: list[dict[str, Any]] = []

    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.path.endswith("/_dedup_health"):
            return httpx.Response(404)
        calls.append(json.loads(request.content))
        return httpx.Response(
            200,
            json={
                "choices": [{"message": {"content": '{"task_completed": true, "should_continue": false, "next_action_plan": ""}'}}],
                "usage": {"prompt_tokens": 90},
            },
        )

    async def _call() -> Any:
        client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        llm = UnifiedDualModeLLM(_cfg(), http_client=client)
        try:
            return await llm.reflect_low_thinking([{"role": "user", "content": "reflect"}])
        finally:
            await client.aclose()

    res = asyncio.run(_call())
    assert len(calls) == 1
    assert "task_completed" in res.content
