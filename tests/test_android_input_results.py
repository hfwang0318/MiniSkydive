"""ADB input failures must reach both the executor and MCP callers."""

import asyncio
from unittest.mock import AsyncMock

import pytest

from skydive_agent.actions import android_executor as android
from skydive_agent.actions.parser import parse_action_line
from skydive_agent.mcp_server import SkydiveMCPServer
from skydive_agent.types import ActionCommand, ScreenFrame


@pytest.fixture
def shell(monkeypatch):
    monkeypatch.setattr(android, "resolve_adb_binary", lambda _: "adb")
    monkeypatch.setattr(android, "_DEVICE_DIMENSIONS", {"test-phone": (100, 200)})
    shell = AsyncMock(return_value=(1, "", "device offline"))
    monkeypatch.setattr(android.AndroidExecutor, "_adb_shell", shell)
    return shell


@pytest.mark.parametrize("line", [
    "click 10 20", "double_click 10 20", "right_click 10 20",
    "drag 10 20 30 40", "scroll 10 20 0 5",
    "press back", "press a", "press 1", "hotkey ctrl+c", "hotkey ctrl+z",
])
def test_rejected_input_is_an_action_error(shell, line):
    executor = android.AndroidExecutor(serial="test-phone")
    result = asyncio.run(executor.execute(parse_action_line(line), None))
    assert not result.ok
    assert "device offline" in result.error
    shell.assert_awaited_once()


@pytest.mark.parametrize("text", ["one\ntwo", "你好"])
def test_failed_enter_or_ime_setup_stops_typing(shell, text):
    shell.side_effect = [(0, "com.android.adbkeyboard/.AdbIME", ""), (1, "", "device offline")]
    executor = android.AndroidExecutor(serial="test-phone")
    result = asyncio.run(executor.execute(ActionCommand("type", {"text": text}, "type"), None))
    assert not result.ok
    assert "device offline" in result.error
    assert shell.await_count == 2


@pytest.mark.parametrize("line", ["hotkey ctrl+a", "stroke 10 20 30 40"])
@pytest.mark.parametrize("rc", [0, 1])
def test_fallback_decides_input_result(shell, line, rc):
    shell.side_effect = [(1, "", "unsupported"), (rc, "fallback failed" if rc else "", "")]
    executor = android.AndroidExecutor(serial="test-phone")
    result = asyncio.run(executor.execute(parse_action_line(line), None))
    assert shell.await_count == 2
    assert result.ok == (rc == 0)
    if rc:
        assert "fallback failed" in result.error


@pytest.mark.parametrize("rc", [0, 1])
def test_mcp_reports_adb_input_result(shell, monkeypatch, rc):
    monkeypatch.setenv("SKYDIVE_TARGET", "android")
    monkeypatch.setenv("SKYDIVE_ADB_SERIAL", "test-phone")
    monkeypatch.delenv("SKYDIVE_MCP_DRY_RUN", raising=False)
    server = SkydiveMCPServer()
    server._latest_frame = ScreenFrame(jpeg_bytes=b"", width=100, height=200)
    shell.return_value = (rc, "", "device offline" if rc else "")
    result = asyncio.run(server.handle_tool_call("computer_action", {
        "commands": ["click 10 20", "press back"], "return_screenshot": False, "settle_ms": 0,
    }))
    assert result["isError"] == (rc != 0)
    summary = result["content"][0]["text"]
    assert summary.count("device offline" if rc else "-> OK") == 2
