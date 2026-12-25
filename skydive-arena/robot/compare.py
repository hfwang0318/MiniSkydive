"""Replay Python reference controls in WASM. Requires the Python test deps and Node 20+."""
import json
from pathlib import Path
import subprocess

from test_robot import Player, sim, STEP


def trace(level, seed, **options):
    game = sim.Game(level, seed)
    controls = []
    send = game.set_input

    def record(msg):
        controls.append(msg)
        send(msg)

    game.set_input = record
    report = Player(game, **options).run()
    return dict(level=level, seed=seed, controls=controls, interval=STEP, report=report,
                plan=game.init_info(), priority=game.flash and game.flash['item'])


if __name__ == '__main__':
    tests = [trace(level, 7) for level in range(1, 6)]
    tests += [trace(2, 11, wrong=True), trace(3, 11, obey=False)]
    subprocess.run(['node', 'test-wasm.mjs'], cwd=Path(__file__).parent, check=True,
                   text=True, input=json.dumps(tests))
