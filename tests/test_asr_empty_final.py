"""Regression coverage for final and partial WebSocket ASR segments."""

import asyncio
import json
from unittest.mock import AsyncMock

import pytest

from skydive_agent.audio.asr import WebSocketStreamingASR
from skydive_agent.config import ASRConfig


def transcribe(*messages):
    ws = AsyncMock()
    ws.__aiter__.return_value = [json.dumps(msg) for msg in messages]
    asr = WebSocketStreamingASR(ASRConfig(api_key_cleared=True), connect=AsyncMock(return_value=ws))
    result = asyncio.run(asr.transcribe(bytes(3200), 16000))
    assert result.is_final
    return result.text


@pytest.mark.parametrize(
    ("text", "expected"),
    [("", ""), ("   ", ""), ("<|zh|><|NEUTRAL|>", ""), ("show the date", "show the date")],
)
def test_server_final_replaces_partial_even_when_cleaned_text_is_empty(text, expected):
    assert transcribe(
        {"partial": "show the clock", "is_final": False},
        {"text": text, "is_final": True, "speech_final": True},
    ) == expected


def test_empty_final_without_partial():
    assert transcribe({"text": "", "is_final": True}) == ""


def test_empty_final_only_discards_current_partial():
    segments = [
        {"text": "first", "is_final": True},
        {"text": "second", "is_final": True},
        {"partial": "discard me"},
        {"text": "", "is_final": True},
    ]
    assert transcribe(*segments) == "first second"
    assert transcribe(*segments, {"text": "third", "is_final": True}) == "first second third"


def test_close_without_final_keeps_last_partial():
    assert transcribe({"partial": "draft"}, {"partial": "last draft"}) == "last draft"


def test_control_message_without_text_does_not_retract_partial():
    assert transcribe({"partial": "draft"}, {"type": "final"}) == "draft"


def test_boolean_final_flag_does_not_turn_partial_into_completed_segment():
    assert transcribe({"text": "draft", "final": False}, {"text": "done", "final": True}) == "done"


def test_string_final_can_explicitly_clear_partial():
    assert transcribe({"final": "done"}, {"partial": "draft"}, {"final": ""}) == "done"
