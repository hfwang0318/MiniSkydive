"""A session may receive another display's frame while the model is thinking."""

import asyncio
from unittest.mock import AsyncMock

import pytest

from skydive_agent.agent.runtime import SkyDiveRuntime
from skydive_agent.api.skydive_session import SkydiveAppSession
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AgentConfig, AppConfig, VADConfig
from skydive_agent.types import ActionCommand, ScreenFrame


@pytest.mark.parametrize("change", ["display", "bounds", "during_send", "pending_meta", "refresh", "during_refresh"])
def test_pointer_target_matches_model_display(tmp_path, change):
    async def run():
        cfg = AppConfig(vad=VADConfig(backend="energy"), agent=AgentConfig(device_target="windows"))
        cfg.context.runs_dir = str(tmp_path)
        session = SkydiveAppSession(None, SkyDiveRuntime(cfg, llm=object(), asr=MockASR()))
        session.emit = AsyncMock()
        session.request_cmd = AsyncMock(return_value={"ok": True})
        bounds = (0, 0, 1920, 1080)
        # Runtime archive numbers are independent of the client's wire sequence.
        model = ScreenFrame(b"model", 640, 360, seq=99, display_id="1", display_bounds=bounds)

        def publish(seq, display, rect):
            session.latest_app_seq = seq
            session.display_id = display
            session.latest_app_frame = ScreenFrame(
                b"live", 1280, 720, seq=seq, display_id=display, display_bounds=rect,
            )

        other = (-1920, 0, 1920, 1080)
        publish(2, 2 if change == "display" else 1, other if change == "bounds" else bounds)
        if change == "pending_meta":
            publish(3, None, None)
            session.display_id = 1  # Last known ID until the new JPEG's metadata arrives.
        if change in ("during_send", "during_refresh"):
            async def switch(*args, **kwargs):
                if change == "during_send":
                    publish(3, 2, other)
                else:
                    publish(3, 1, bounds)
            session.emit.side_effect = switch

        cmd = ActionCommand("click", {"x": 320, "y": 180}, "click 320 180")
        result = await session.runtime.executor.execute(cmd, model)
        if change in ("refresh", "during_refresh"):
            assert result.ok
            item = session.request_cmd.await_args.args[1]
            assert (item["frame_seq"], item["target"]) == (2, {"x": 640, "y": 360, "display": 1})
        else:
            assert not result.ok and result.error == "display_mismatch"
            session.request_cmd.assert_not_awaited()

    asyncio.run(run())
