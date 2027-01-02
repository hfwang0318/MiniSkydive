"""Regression tests for Linux IME detection and clipboard bypass on ASCII text entry."""
from __future__ import annotations

import asyncio
import subprocess
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from skydive_agent.actions import linux_executor  # noqa: E402
from skydive_agent.actions.parser import parse_action_line  # noqa: E402
from skydive_agent.types import ScreenFrame  # noqa: E402


def test_linux_ime_active_detects_fcitx5_and_ibus(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(linux_executor.sys, "platform", "linux")

    # 1. Fcitx5 active (`2`) vs inactive (`1`)
    monkeypatch.setattr(linux_executor.shutil, "which", lambda name: f"/usr/bin/{name}" if name == "fcitx5-remote" else None)
    monkeypatch.setattr(
        linux_executor.subprocess,
        "run",
        lambda argv, **_kw: subprocess.CompletedProcess(argv, 0, "2\n", ""),
    )
    assert linux_executor._linux_ime_active() is True

    monkeypatch.setattr(
        linux_executor.subprocess,
        "run",
        lambda argv, **_kw: subprocess.CompletedProcess(argv, 0, "1\n", ""),
    )
    assert linux_executor._linux_ime_active() is False

    # 2. IBus composing engine (`libpinyin`) vs plain keyboard (`xkb:us::eng`)
    monkeypatch.setattr(linux_executor.shutil, "which", lambda name: f"/usr/bin/{name}" if name == "ibus" else None)
    monkeypatch.setattr(
        linux_executor.subprocess,
        "run",
        lambda argv, **_kw: subprocess.CompletedProcess(argv, 0, "libpinyin\n", ""),
    )
    assert linux_executor._linux_ime_active() is True

    monkeypatch.setattr(
        linux_executor.subprocess,
        "run",
        lambda argv, **_kw: subprocess.CompletedProcess(argv, 0, "xkb:us::eng\n", ""),
    )
    assert linux_executor._linux_ime_active() is False


def test_x11_ascii_type_uses_clipboard_paste_when_ime_is_active(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(linux_executor, "detect_linux_session_type", lambda env=None: "x11")
    recorded: list[tuple[list[str], bytes | None]] = []

    def _fake_runner(argv: list[str], stdin: bytes | None) -> subprocess.CompletedProcess[bytes]:
        recorded.append((list(argv), stdin))
        return subprocess.CompletedProcess(argv, 0, b"", b"")

    ex = linux_executor.LinuxExecutor(
        coord_space="pixel",
        bounds_provider=lambda: (0, 0, 1920, 1080),
        runner=_fake_runner,
    )
    frame = ScreenFrame(jpeg_bytes=b"x", width=1920, height=1080, seq=1)

    # With IME inactive, ASCII text still uses `xdotool type` without touching the clipboard.
    ex._ime_active = lambda: False  # type: ignore[method-assign]
    r1 = asyncio.run(ex.execute(parse_action_line('type "codex"'), frame))  # type: ignore[arg-type]
    assert r1.ok is True
    assert recorded == [(["xdotool", "type", "--clearmodifiers", "--delay", "8", "--", "codex"], None)]

    # With IME active, ASCII text pastes via `xclip` + `ctrl+v` so IME preedit does not swallow Return.
    recorded.clear()
    ex._ime_active = lambda: True  # type: ignore[method-assign]
    r2 = asyncio.run(ex.execute(parse_action_line('type "codex"'), frame))  # type: ignore[arg-type]
    assert r2.ok is True
    assert recorded == [
        (["xclip", "-selection", "clipboard"], b"codex"),
        (["xdotool", "key", "--clearmodifiers", "ctrl+v"], None),
    ]
