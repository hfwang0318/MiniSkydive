import asyncio
import threading
from types import SimpleNamespace

import pytest

from skydive_agent.actions import windows_executor as win
from skydive_agent.actions.parser import parse_action_line


@pytest.mark.parametrize("line", ['type "' + "z" * 128 + '"', "drag 10 10 90 90", "hotkey ctrl a", "double_click 20 30"])
def test_stop_drains_native_worker_and_releases_held_input(monkeypatch, line):
    bounds = (0, 0, 320, 240)
    executor = win.WindowsExecutor(coord_space="pixel")
    monkeypatch.setattr(win, "sys", SimpleNamespace(platform="win32"))
    monkeypatch.setattr(win, "enable_windows_dpi_awareness", lambda: None)
    monkeypatch.setattr(win, "get_windows_virtual_bounds", lambda: bounds)
    monkeypatch.setattr(win, "check_windows_uipi_target", lambda *_: (True, ""))
    monkeypatch.setattr(executor, "_resolve_target_bounds", lambda _: bounds)
    monkeypatch.setattr(executor, "_move_abs", lambda *_: None)
    first = threading.Event()
    release = threading.Event()
    batches = []

    def send(items):
        batches.append(items)
        if len(batches) == 1:
            first.set()
            assert release.wait(5)

    monkeypatch.setattr(executor, "_send_inputs", send)

    async def run():
        task = asyncio.create_task(executor.execute(parse_action_line(line), None))
        try:
            assert await asyncio.to_thread(first.wait, 3)
            for _ in range(2):
                task.cancel()
                await asyncio.sleep(0)
                assert not task.done()
        finally:
            release.set()
        with pytest.raises(asyncio.CancelledError):
            await asyncio.wait_for(task, 2)

        if line.startswith("drag"):
            assert [b[0].u.mi.dwFlags for b in batches] == [win.MOUSEEVENTF_LEFTDOWN, win.MOUSEEVENTF_LEFTUP]
        elif line.startswith("hotkey"):
            down, up = batches
            assert down[0].u.ki.wVk == up[0].u.ki.wVk
            assert up[0].u.ki.dwFlags & win.KEYEVENTF_KEYUP
        else:
            assert len(batches) == 1
        batches.clear()
        assert (await executor.execute(parse_action_line('type "new"'), None)).ok
        assert [len(b) for b in batches] == [6]

    asyncio.run(run())
