"""Regression tests for Linux Wayland ydotool scroll, hotkeys, exit-code checks, and socket probing."""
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


def test_wayland_ydotool_scroll_hotkeys_and_error_checking(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(linux_executor, "detect_linux_session_type", lambda env=None: "wayland")
    recorded: list[list[str]] = []
    fail_ydotool = {"flag": False}

    def _fake_runner(argv: list[str], _stdin: bytes | None) -> subprocess.CompletedProcess[bytes]:
        recorded.append(list(argv))
        if argv[0] == "wtype":
            return subprocess.CompletedProcess(argv, 1, b"", b"Compositor does not support virtual keyboard")
        if argv[0] == "ydotool" and fail_ydotool["flag"]:
            return subprocess.CompletedProcess(argv, 1, b"", b"failed to connect socket")
        return subprocess.CompletedProcess(argv, 0, b"", b"")

    ex = linux_executor.LinuxExecutor(
        coord_space="pixel", bounds_provider=lambda: (0, 0, 1920, 1080), runner=_fake_runner
    )
    ex._has_tool = lambda name: name in ("ydotool", "wtype", "wl-copy")  # type: ignore[method-assign]
    frame = ScreenFrame(jpeg_bytes=b"x", width=1920, height=1080, seq=1)

    async def _run() -> None:
        # 1. Scroll uses `ydotool mousemove -w` (not `ydotool click 0xC2` middle click).
        r_scroll = await ex.execute(parse_action_line("scroll 500 400 0 3"), frame)  # type: ignore[arg-type]
        assert r_scroll.ok and ["ydotool", "mousemove", "-w", "-x", "0", "-y", "-3"] in recorded
        assert ["ydotool", "click", "0xC2"] not in recorded
        # 2. Hotkeys fall back from failing `wtype` to `ydotool key` with evdev keycodes.
        assert linux_executor.keys_to_evdev_keycodes(["shift", "plus"]) == [42, 13]
        r_key = await ex.execute(parse_action_line("press cmd+c"), frame)  # type: ignore[arg-type]
        assert r_key.ok and ["ydotool", "key", "29:1", "46:1", "46:0", "29:0"] in recorded
        # 3. Failing ydotool commands raise instead of silently succeeding.
        fail_ydotool["flag"] = True
        r_fail = await ex.execute(parse_action_line("click 100 200 left"), frame)  # type: ignore[arg-type]
        assert not r_fail.ok and "ydotool failed" in (r_fail.error or "")

    asyncio.run(_run())


def test_check_linux_permissions_verifies_ydotool_socket(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(linux_executor, "detect_linux_session_type", lambda env=None: "wayland")
    monkeypatch.setattr(linux_executor, "get_linux_primary_bounds", lambda: (0, 0, 1920, 1080))
    monkeypatch.setattr(linux_executor.shutil, "which", lambda name: f"/usr/bin/{name}" if name == "ydotool" else None)

    monkeypatch.setattr(linux_executor, "_ydotool_socket_available", lambda env=None: False)
    perms_down = linux_executor.check_linux_permissions()
    assert perms_down["ydotool_daemon_running"] is False and perms_down["input_backend"] == "none"
    assert perms_down["accessibility"] is False

    monkeypatch.setattr(linux_executor, "_ydotool_socket_available", lambda env=None: True)
    perms_up = linux_executor.check_linux_permissions()
    assert perms_up["ydotool_daemon_running"] is True and perms_up["input_backend"] == "ydotool"
    assert perms_up["accessibility"] is True


def _ydotool_mousemove_values(argv: list[str]) -> list[int] | None:
    """Mirror `ydotool mousemove` argument parsing (Client/tool_mousemove.c, getopt_long "hawx:y:").

    Returns the two values ydotool would use, or None where ydotool prints its help and exits 1.
    """
    import getopt

    assert argv[:2] == ["ydotool", "mousemove"]
    opts, rest = getopt.gnu_getopt(argv[2:], "hawx:y:", ["absolute", "help", "wheel", "xpos=", "ypos="])
    def strtol(text: str) -> int:  # C strtol(): a non-numeric token reads as 0
        try:
            return int(text)
        except ValueError:
            return 0

    values = [strtol(val) for flag, val in opts if flag in ("-x", "--xpos", "-y", "--ypos")]
    values += [strtol(val) for val in rest]
    return values if len(values) == 2 else None


def test_ydotool_mousemove_arguments_parse_to_two_values(monkeypatch: pytest.MonkeyPatch) -> None:
    # The `--` form treats `-x 0 -y -3` as four positional values, so ydotool exits 1.
    assert _ydotool_mousemove_values(["ydotool", "mousemove", "-w", "--", "-x", "0", "-y", "-3"]) is None
    assert _ydotool_mousemove_values(["ydotool", "mousemove", "-w", "-x", "0", "-y", "-3"]) == [0, -3]

    monkeypatch.setattr(linux_executor, "detect_linux_session_type", lambda env=None: "wayland")
    recorded: list[list[str]] = []

    def _fake_runner(argv: list[str], _stdin: bytes | None) -> subprocess.CompletedProcess[bytes]:
        recorded.append(list(argv))
        return subprocess.CompletedProcess(argv, 0, b"", b"")

    ex = linux_executor.LinuxExecutor(
        coord_space="pixel", bounds_provider=lambda: (0, 0, 1920, 1080), runner=_fake_runner
    )
    ex._has_tool = lambda name: name == "ydotool"  # type: ignore[method-assign]
    frame = ScreenFrame(jpeg_bytes=b"x", width=1920, height=1080, seq=1)

    async def _run() -> None:
        for line in ("scroll 500 400 0 3", "scroll 500 400 0 -2", "scroll 500 400 4 0", "move 10 20"):
            res = await ex.execute(parse_action_line(line), frame)  # type: ignore[arg-type]
            assert res.ok, (line, res.error)

    asyncio.run(_run())
    moves = [argv for argv in recorded if argv[:2] == ["ydotool", "mousemove"]]
    assert moves, recorded
    for argv in moves:
        assert _ydotool_mousemove_values(argv) is not None, argv
    wheel = [_ydotool_mousemove_values(argv) for argv in moves if "-w" in argv]
    # Model dy > 0 scrolls down (negative REL_WHEEL); dx > 0 scrolls right (positive REL_HWHEEL).
    assert wheel == [[0, -3], [0, 2], [4, 0]]


@pytest.mark.parametrize(
    ("coord_space", "line", "x_span", "y_span"),
    [
        ("pixel", "ellipse 50 50 25 2 90", (48, 52), (25, 75)),  # centre
        ("pixel", "ellipse 96 50 25 2 90", (94, 98), (25, 75)),  # near the right edge
        ("pixel", "ellipse 50 96 2 25 90", (25, 75), (94, 98)),  # near the bottom edge
        ("pixel", "ellipse 90 50 25 10", (65, 99), (40, 60)),  # really leaves the screen
        ("pixel", "circle 96 50 20", (76, 99), (30, 70)),
        ("normalized", "ellipse 960 500 250 20 90", (94, 98), (25, 75)),
    ],
)
def test_linux_shape_radii_are_not_clamped_before_rotation(
    coord_space: str, line: str, x_span: tuple[int, int], y_span: tuple[int, int]
) -> None:
    # A 101px screen makes the normalized 0..1000 scale exactly 10:1.
    size = 101 if coord_space == "normalized" else 100
    ex = linux_executor.LinuxExecutor(coord_space=coord_space, bounds_provider=lambda: (0, 0, size, size))
    ops: list[tuple[str, int, int]] = []
    ex._pointer_sync = ops.extend  # type: ignore[method-assign]

    res = asyncio.run(ex.execute(parse_action_line(line), None))  # type: ignore[arg-type]

    assert res.ok, res.error
    xs = [x for kind, x, _ in ops if kind.startswith("move")]
    ys = [y for kind, _, y in ops if kind.startswith("move")]
    assert (min(xs), max(xs)) == x_span
    assert (min(ys), max(ys)) == y_span


@pytest.mark.parametrize("line", [
    "stroke 80 50 99 20 99 80 80 50",
    "circle 110 50 20",
    "ellipse 110 50 20 10",
])
def test_shape_uses_one_monitor_and_clips_only_perimeter(line):
    from unittest.mock import Mock

    bounds = Mock(side_effect=[(-100, 10, 100, 100)])
    executor = linux_executor.LinuxExecutor(coord_space="pixel", bounds_provider=bounds)
    ops = []
    executor._pointer_sync = ops.extend
    result = asyncio.run(executor.execute(parse_action_line(line), None))
    assert result.ok, result.error
    bounds.assert_called_once()
    moves = [(x, y) for op, x, y in ops if op.startswith("move")]
    assert moves and all(-100 <= x < 0 and 10 <= y < 110 for x, y in moves)
    if not line.startswith("stroke"):
        assert min(x for x, _ in moves) == -10


@pytest.mark.parametrize("space,line", [
    ("pixel", "circle 96 50 20"),
    ("normalized", "ellipse 960 500 200 100 90"),
])
def test_hud_radius_preserved_near_edge(space, line):
    from skydive_agent.api.skydive_session import _build_ink_stroke

    frame = ScreenFrame(jpeg_bytes=b"", width=100, height=100)
    pts, *_ = _build_ink_stroke(parse_action_line(line), frame, space)
    assert min(y for _, y in pts) == 30
    assert max(y for _, y in pts) == 70
