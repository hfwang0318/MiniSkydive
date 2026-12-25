"""Backend tests for E5 Conveyor Robot.

Run from the livecua directory:
    python robot/test_robot.py            # physics + game logic + server checks
    python robot/test_robot.py -k pick    # only the pick-and-place runs

The scripted player below only calls Game.set_input() with the same messages the
browser sends (drag point, arrow/W/S velocity, grip open/close). It reads object
positions from the state like a player reads the screen. No object is moved
directly; every placement happens through the gripper.
"""
from __future__ import annotations

import argparse
import asyncio
import math
import os
import socket
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import sim  # noqa: E402

STEP = 0.05


class Player:
    def __init__(self, game: sim.Game, obey=True, wrong=False):
        self.g, self.obey, self.wrong = game, obey, wrong
        self.grip = 0
        self.heard = {}

    def send(self, drag=None, vz=0.0):
        self.g.set_input(dict(v=[0, 0, vz], drag=drag, grip=self.grip, yaw=0, slow=False))
        self.g.advance(STEP)
        for ev in self.g.outbox:
            if ev['type'] == 'voice':
                self.heard[ev['clip']] = ev
        self.g.outbox.clear()

    def tip(self):
        return list(self.g.d.site_xpos[self.g.grip_site])

    def wait(self, sec, drag=None, vz=0.0):
        for _ in range(int(sec / STEP)):
            if self.g.done:
                return
            self.send(drag, vz)

    def move_to(self, xy_fn, z, tol=0.006, limit=8.0):
        t0 = self.g.t
        while self.g.t - t0 < limit and not self.g.done:
            x, y = xy_fn()
            tip = self.tip()
            vz = max(-1.0, min(1.0, (z - self.g.target[2]) / 0.02))
            self.send([x, y], vz)
            if math.hypot(tip[0] - x, tip[1] - y) < tol and abs(tip[2] - z) < 0.006:
                return True
        return False

    def pick(self, i):
        g = self.g
        lead = g.cfg['speed'] * 0.1
        follow = lambda: (float(g.item_pos(i)[0]) + lead, float(g.item_pos(i)[1]))
        self.grip = 0
        self.move_to(follow, 0.24)
        self.move_to(follow, sim.BELT_TOP + sim.ITEM - 0.003)
        self.grip = 1
        self.wait(0.5, list(follow()))
        here = self.tip()
        self.move_to(lambda: (here[0], here[1]), 0.24)
        return g.held == i

    def place(self, b):
        x = sim.BIN_X[sim.BINS.index(b)]
        self.move_to(lambda: (x, sim.BIN_Y), 0.20, tol=0.01)
        self.move_to(lambda: (x, sim.BIN_Y), 0.08, tol=0.01)
        self.grip = 0
        self.wait(0.6, [x, sim.BIN_Y])
        self.move_to(lambda: (x, sim.BIN_Y), 0.24, tol=0.02)

    def run(self):
        g = self.g
        while not g.done:
            on_belt = [i for i in range(g.spawned) if g.where[i] == 'belt']
            if not on_belt:
                self.wait(0.3, [-0.2, sim.BELT_Y])
                continue
            f = g.flash
            if f and f['item'] in on_belt and f['first'] is None:
                # a player hears the cue and watches for the flash before choosing
                while not f.get('flash_off') and not g.done:
                    self.wait(0.1, [-0.2, sim.BELT_Y])
                i = f['item']
            else:
                i = max(on_belt, key=lambda k: g.item_pos(k)[0])  # most downstream first
            if not self.pick(i):
                continue
            bin_ = g.rules[g.items[i]['color']]
            r = next((r for r in g.reroutes if r['item'] == i), None)
            if r and self.obey:
                # wait for the spoken bin before letting go
                while r['bin'] is None and not g.done:
                    self.wait(0.1, self.tip()[:2])
                bin_ = r['bin']
            if self.wrong:
                bin_ = sim.BINS[(sim.BINS.index(bin_) + 1) % 3]
            self.place(bin_)
        return g.report


def run_level(level, seed, **kw):
    g = sim.Game(level, seed)
    t0 = time.time()
    rep = Player(g, **kw).run()
    rep['wall'] = round(time.time() - t0, 1)
    return rep, g


def show(rep):
    keys = ['level', 'seed', 'score', 'pass_', 'correct', 'n', 'wrong', 'missed', 'dropped', 'pending', 'cue', 'seconds', 'reason', 'wall']
    print('  ' + ' '.join(f'{k}={rep.get(k)}' for k in keys))
    for c in rep['checks']:
        print('    check', c)


def test_pick():
    """Real grasp + carry + release into the right bins for every level."""
    for level in range(1, 6):
        rep, g = run_level(level, 7)
        show(rep)
        assert rep['reason'] == 'done', rep
        assert rep['correct'] == rep['n'], rep['items']
        assert rep['pass_'], rep
        assert rep['score'] >= 850, rep['score']
        lifts = [e for e in g.events if e['type'] == 'lift']
        assert len(lifts) >= rep['n']
        if level >= 3:
            assert all(c['ok'] for c in rep['checks']), rep['checks']
            assert any(e['type'] == 'voice' and e['clip'] == 'robot_hold' for e in g.events)
            assert any(e['type'] == 'voice' and e['clip'] == 'robot_resume' for e in g.events)
        if level >= 4:
            assert any(e['type'] == 'voice' and e['clip'] == 'robot_flash' for e in g.events)


def test_pick_wrong_and_disobey():
    """Wrong bins fail; ignoring the reroute fails the cue checks."""
    rep, _ = run_level(2, 11, wrong=True)
    show(rep)
    assert rep['correct'] == 0 and not rep['pass_'] and rep['wrong'] == rep['n']
    rep, _ = run_level(3, 11, obey=False)
    show(rep)
    assert not rep['checks'][0]['ok'] and not rep['pass_']


def test_idle():
    """Doing nothing: items ride off the belt into the reject chute; score 0."""
    g = sim.Game(1, 3)
    while not g.done:
        g.set_input(dict(v=[0, 0, 0], grip=0))
        g.advance(0.5)
    rep = g.report
    show(rep)
    assert rep['score'] == 0 and rep['missed'] == rep['n'] and not rep['pass_']


def test_no_suction():
    """Closing the gripper above an item does not pick it up."""
    g = sim.Game(1, 5)
    p = Player(g)
    while g.spawned == 0:
        p.wait(0.1)
    follow = lambda: (float(g.item_pos(0)[0]), float(g.item_pos(0)[1]))
    p.move_to(follow, 0.20)
    p.grip = 1
    p.wait(0.8, list(follow()))
    p.move_to(follow, 0.28)
    assert g.held is None and g.item_pos(0)[2] < 0.15
    print('  no-suction ok')


def free_port():
    s = socket.socket()
    s.bind(('127.0.0.1', 0))
    port = s.getsockname()[1]
    s.close()
    return port


def test_flash_plan():
    """A paired spawn must preserve all colors and vary the target with the seed."""
    for level in (4, 5):
        targets = set()
        for seed in range(16):
            g = sim.Game(level, seed)
            assert set(g.rules) == {item['color'] for item in g.items}
            pair = next(group for group in g.groups if len(group) == 2)
            g._spawn(pair)
            targets.add(g.flash['item'])
            g._lift(g.flash['item'])
            assert not g.flash['after_flash']
        assert targets == set(pair)


def test_piled_rejects():
    """A full chute still terminates promptly when the last object has settled."""
    g = sim.Game(5, 100)
    g.advance(110)
    assert g.done == 'done' and g.report['missed'] == 7 and g.report['score'] == 0


def test_early_release():
    """Opening after speech begins but before the location word must lose the hold check."""
    g = sim.Game(3, 7, {'robot_hold': 1420})
    p = Player(g)
    for i in (0, 1):
        while g.spawned <= i:
            p.wait(0.1)
        assert p.pick(i)
        if i == 0:
            p.place(g.expected(i))
    cue = g.reroutes[0]
    while g.t < cue['say'] + 0.3:
        p.wait(0.1)
    assert g.held == 1 and cue['bin'] is None
    p.grip = 0
    p.wait(0.4)
    assert cue['early']


def test_server():
    """Origin/Host checks, static index, WebSocket session start/state/quit."""
    import aiohttp
    import server

    async def main():
        port = free_port()
        runner = await server.start(port)
        base = f'http://127.0.0.1:{port}'
        good = {'Origin': base}
        try:
            async with aiohttp.ClientSession() as s:
                async with s.get(base + '/') as r:
                    assert r.status == 200 and 'Arena.open' in await r.text()
                async with s.get(base + '/robot/api/health', headers=good) as r:
                    assert (await r.json())['ok']
                async with s.get(base + '/robot/api/health', headers={'Origin': 'http://evil.example'}) as r:
                    assert r.status == 403
                async with s.get(base + '/', headers={'Host': 'evil.example'}) as r:
                    assert r.status == 403
                try:
                    await s.ws_connect(base + '/robot/ws', headers={'Origin': 'http://evil.example'})
                    raise AssertionError('cross-origin websocket accepted')
                except aiohttp.WSServerHandshakeError as e:
                    assert e.status == 403
                ws = await s.ws_connect(base + '/robot/ws', headers=good)
                await ws.send_json(dict(t='start', level=3, seed=42, voice={'robot_hold': 1900}))
                init = await ws.receive_json(timeout=5)
                assert init['t'] == 'init' and init['n'] == 5
                states = 0
                t0 = time.time()
                while time.time() - t0 < 1.5:
                    await ws.send_json(dict(t='in', v=[1, 0, 0], grip=1))
                    msg = await ws.receive_json(timeout=2)
                    states += msg['t'] == 's'
                assert states >= 20, states
                assert msg['t'] in ('s', 'ev')
                await ws.send_json(dict(t='quit'))
                await ws.close()
                await asyncio.sleep(0.2)
                assert server.SESSIONS == 0, server.SESSIONS
        finally:
            await runner.cleanup()
        print('  server ok')

    asyncio.run(main())


if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('-k', default='')
    args = ap.parse_args()
    tests = [v for k, v in list(globals().items()) if k.startswith('test_') and args.k in k]
    for fn in tests:
        print(fn.__name__)
        fn()
    print('ALL OK', len(tests))
