"""Concurrent callers share one runtime, as with /v1/input/text and /v1/control/stop."""

import asyncio

from skydive_agent.actions.executor import CallbackExecutor
from skydive_agent.agent.runtime import SkyDiveRuntime
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AppConfig, VADConfig
from skydive_agent.context.history_store import HistoryStore
from skydive_agent.types import ActionResult


def test_stop_owns_every_replacement(tmp_path):
    async def run():
        entered = asyncio.Event()
        release = asyncio.Event()
        calls = []
        workers = []

        class Model:
            last_usage = {}
            last_ttft_ms = 0

            async def stream_fast_action(self, messages):
                workers.append(asyncio.current_task())
                entered.set()
                await release.wait()
                yield 'say "late"\ndone "done"\n'

        async def execute(cmd, frame):
            calls.append(cmd.raw)
            return ActionResult(cmd, simulated=True)

        runtime = SkyDiveRuntime(
            AppConfig(vad=VADConfig(backend="energy")), llm=Model(), asr=MockASR(),
            executor=CallbackExecutor(execute), history=HistoryStore(tmp_path),
        )
        runtime.update_frame(b"screen", 100, 100)
        # A waiting caller must not hold the transition lock for the duration of inference.
        first = asyncio.create_task(runtime.submit_text("first"))
        await entered.wait()
        entered.clear()
        await asyncio.gather(
            runtime.submit_text("second", wait=False),
            runtime.submit_text("third", wait=False),
        )
        await entered.wait()
        await runtime.stop_current(reason="api_stop")
        release.set()
        await asyncio.gather(first, *workers, return_exceptions=True)
        assert not calls
        assert runtime.is_idle
        assert (await runtime.submit_text("after stop"))["status"] == "completed"
        assert len(calls) == 2
        await runtime.aclose()

    asyncio.run(asyncio.wait_for(run(), 5))
