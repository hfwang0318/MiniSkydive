"""Conveyor Robot (E5) — MuJoCo scene, arm control and physical scoring.

All game time is simulation time (MjData.time). The browser only sends control
inputs; this module owns physics, the task plan, voice cue timing and scoring.
"""
from __future__ import annotations

import math
import random

import mujoco
import numpy as np

from scene import (BASE, BELT_TOP, BELT_WRAP, BELT_Y, BINS, BIN_HALF, BIN_WALL,
                   BIN_WORD_SECONDS, BIN_X, BIN_Y, COLORS, CTRL_STEPS, DT, ITEM,
                   L1, L2, L3, LAYOUT, LEVELS, REJECT_X, SHOULDER_Z, SPAWN_X,
                   VOICE_MS, _mjcf)


def ik(p, psi, prev_q5=None):
    """Analytic IK. p = desired grasp centre, psi = world yaw of the finger closing axis.
    Returns joint targets (q1..q5) keeping the tool vertical (elbow up)."""
    dx, dy = p[0] - BASE[0], p[1] - BASE[1]
    q1 = math.atan2(dy, dx)
    r = math.hypot(dx, dy)
    h = p[2] + L3 - SHOULDER_Z
    d = min(math.hypot(r, h), L1 + L2 - 1e-3)
    c3 = max(-1.0, min(1.0, (d * d - L1 * L1 - L2 * L2) / (2 * L1 * L2)))
    q3 = math.acos(c3)
    alpha = math.atan2(r, h)
    beta = math.atan2(L2 * math.sin(q3), L1 + L2 * math.cos(q3))
    q2 = alpha - beta
    q4 = math.pi - q2 - q3
    q5 = q1 - psi
    if prev_q5 is not None:  # the gripper is symmetric: pick the equivalent angle nearest to the last one
        q5 += math.pi * round((prev_q5 - q5) / math.pi)
    return q1, q2, q3, q4, q5


def surface(x, y):
    if abs(y - BELT_Y) < 0.1 and -0.6 < x < 0.6:
        return BELT_TOP
    return 0.0


def clamp_target(p):
    x = min(0.78, max(-0.62, p[0]))
    y = min(0.12, max(-0.5, p[1]))
    dx, dy = x - BASE[0], y - BASE[1]
    r = math.hypot(dx, dy)
    rmin, rmax = 0.2, 0.70
    if r < rmin or r > rmax:
        s = (rmin if r < rmin else rmax) / max(r, 1e-6)
        x, y = BASE[0] + dx * s, BASE[1] + dy * s
    z = min(0.42, max(surface(x, y) + 0.022, p[2]))
    return [x, y, z]


class Game:
    """One round. advance(seconds) steps physics in real (simulation) time."""

    def __init__(self, level: int, seed: int, voice_ms: dict | None = None):
        self.level = level = max(1, min(5, int(level)))
        self.seed = int(seed) & 0x7FFFFFFF
        self.cfg = cfg = LEVELS[level]
        self.voice = dict(VOICE_MS)
        for k, v in (voice_ms or {}).items():
            if k in VOICE_MS and isinstance(v, (int, float)) and 300 < v < 10000:
                self.voice[k] = float(v)
        self._plan()
        self.m = m = mujoco.MjModel.from_xml_string(_mjcf(self.items))
        self.d = mujoco.MjData(self.m)
        jid = lambda n: m.joint(n).id
        self.qadr = [m.jnt_qposadr[jid(n)] for n in ('j1', 'j2', 'j3', 'j4', 'j5', 'fL', 'fR')]
        self.belt_q = m.jnt_qposadr[jid('belt')]
        self.belt_v = m.jnt_dofadr[jid('belt')]
        self.item_q = [m.jnt_qposadr[jid(f'item{i}')] for i in range(len(self.items))]
        self.item_v = [m.jnt_dofadr[jid(f'item{i}')] for i in range(len(self.items))]
        self.item_body = [m.body(f'item{i}').id for i in range(len(self.items))]
        self.pad = (m.geom('padL').id, m.geom('padR').id)
        self.grip_site = m.site('grip').id
        self.render_bodies = ['link1', 'link2', 'link3', 'link4', 'link5', 'palm', 'fingerL', 'fingerR']
        self.render_ids = [m.body(n).id for n in self.render_bodies]
        self.item_geom = [m.geom(f'item{i}').id for i in range(len(self.items))]
        self.geom_item = {g: i for i, g in enumerate(self.item_geom)}
        # start pose
        self.target = [-0.15, BELT_Y - 0.02, 0.30]
        self.psi = 0.0
        q = ik(self.target, self.psi)
        for a, v in zip(self.qadr[:5], q):
            self.d.qpos[a] = v
        self.d.ctrl[:5] = q
        self.d.ctrl[5:7] = 0.056
        self.d.qpos[self.qadr[5]] = self.d.qpos[self.qadr[6]] = 0.056
        mujoco.mj_forward(self.m, self.d)
        self.inp = dict(v=(0.0, 0.0, 0.0), yaw=0.0, slow=False, drag=None, grip=0)
        self.last_input = 0.0
        self.grip_closed = False
        self.events: list[dict] = []
        self.outbox: list[dict] = []
        self.spawned = 0
        self.last_spawn = -99.0
        self.held = None            # item id currently held between both pads
        self.held_since = 0.0
        self.lost_since = None
        self.lift_z = 0.0
        self.lifted = set()         # items lifted at least once
        self.lift_order: list[int] = []
        self.voice_busy = 0.0
        self.pending: list[tuple[float, dict]] = []
        self.reroutes = [dict(k=k, item=None, hold=None, say=None, bin=None, early=False, released=None,
                              resume=None, next=None) for k in cfg['reroute']]
        self.flash = dict(item=None, decoy=None, cue=None, start=None, end=None, first=None) if cfg['flash'] else None
        self.where = [None] * len(self.items)
        self.where_since = [0.0] * len(self.items)
        self.settled = [None] * len(self.items)
        self.done = None
        self.end_at = None
        self.report = None
        self.log('plan', level=level, seed=self.seed, rules=self.rules,
                 items=[dict(color=it['color'], shape=it['shape']) for it in self.items],
                 reroute=cfg['reroute'], flash=cfg['flash'], limit=cfg['limit'], speed=cfg['speed'])

    # ------------------------------------------------------------------ plan
    def _plan(self):
        rng = random.Random(f'robot-{self.level}-{self.seed}')
        cfg = self.cfg
        names = ['red', 'blue', 'green', 'yellow'][:cfg['colors']]
        bins = list(BINS)
        rng.shuffle(bins)
        rules = {c: bins[i % 3] for i, c in enumerate(names[:3])}
        if len(names) == 4:
            rules['yellow'] = bins[rng.randrange(3)]
        if self.level == 1:
            rules = {names[0]: bins[0], names[1]: bins[1]}
        self.rules = rules
        n = cfg['n']
        colors = names + [rng.choice(names) for _ in range(n - len(names))]
        rng.shuffle(colors)
        items = [dict(color=c, shape=rng.choice(['box', 'cyl'])) for c in colors]
        if cfg['flash'] is not None:
            p = cfg['flash']
            # Duplicating the lead must not remove the only example of a color.
            if colors.count(colors[p + 1]) == 1:
                extra = next(j for j, c in enumerate(colors) if j not in (p, p + 1) and colors.count(c) > 1)
                items[extra]['color'] = colors[p + 1]
            items[p + 1] = dict(items[p])
            items[p]['pair'] = 'lead'
            items[p + 1]['pair'] = 'trail'
        # one spawn per entry; the flash pair spawns together
        groups, i = [], 0
        while i < n:
            if items[i].get('pair') == 'lead':
                groups.append([i, i + 1])
                i += 2
            else:
                groups.append([i])
                i += 1
        self.items, self.groups = items, groups
        self.yaw = [rng.uniform(-0.2, 0.2) if self.level >= 4 else 0.0 for _ in range(n)]

    # ------------------------------------------------------------------ helpers
    @property
    def t(self):
        return float(self.d.time)

    def log(self, type_, **data):
        ev = dict(t=round(self.t, 3), type=type_, **data)
        self.events.append(ev)
        self.outbox.append(ev)
        return ev

    def set_input(self, msg: dict):
        def num(x, lo=-1.0, hi=1.0):
            try:
                x = float(x)
            except (TypeError, ValueError):
                return 0.0
            return max(lo, min(hi, x)) if math.isfinite(x) else 0.0
        v = msg.get('v') or (0, 0, 0)
        v = tuple(num(a) for a in (list(v) + [0, 0, 0])[:3])
        drag = msg.get('drag')
        if isinstance(drag, (list, tuple)) and len(drag) >= 2:
            drag = (num(drag[0], -2, 2), num(drag[1], -2, 2))
        else:
            drag = None
        self.inp = dict(v=v, yaw=num(msg.get('yaw', 0)), slow=bool(msg.get('slow')), drag=drag,
                        grip=1 if msg.get('grip') else 0)
        self.last_input = self.t

    def bin_of(self, x, y):
        for i, bx in enumerate(BIN_X):
            if abs(x - bx) < BIN_HALF + 0.004 and abs(y - BIN_Y) < BIN_HALF + 0.004:
                return BINS[i]
        return None

    def item_pos(self, i):
        a = self.item_q[i]
        return self.d.qpos[a:a + 3]

    def classify(self, i):
        if i >= self.spawned:
            return 'unspawned'
        if self.held == i:
            return 'held'
        x, y, z = self.item_pos(i)
        b = self.bin_of(x, y)
        if b and z < 0.25:  # anything resting inside the bin footprint, including piles above the rim
            return b
        if REJECT_X[0] - 0.03 < x < REJECT_X[1] and abs(y - BELT_Y) < 0.14 and z < 0.30:
            return 'missed'
        if -0.6 < x < 0.6 and abs(y - BELT_Y) < 0.1 and z > BELT_TOP:
            return 'belt'
        # A dropped item may come to rest across two neighboring bin rims.
        if z < BIN_WALL + 2 * ITEM:
            return 'dropped'
        return 'air'

    def expected(self, i):
        for r in self.reroutes:
            if r['item'] == i:
                return r['pending_bin']
        return self.rules[self.items[i]['color']]

    # ------------------------------------------------------------------ voice queue
    def say(self, clip, at=None, **data):
        at = max(self.t if at is None else at, self.voice_busy)
        self.voice_busy = at + self.voice[clip] / 1000 + 0.25
        self.pending.append((at, dict(type='voice', clip=clip, **data)))
        return at

    def _flush_pending(self):
        keep = []
        for at, ev in self.pending:
            if at <= self.t + 1e-9:
                self.log(ev.pop('type'), **ev)
            else:
                keep.append((at, ev))
        self.pending = keep

    # ------------------------------------------------------------------ physics
    def _control(self, h):
        inp = self.inp
        if self.t - self.last_input > 0.6:
            inp = dict(inp, v=(0.0, 0.0, 0.0), yaw=0.0, drag=None)
        k = 0.35 if inp['slow'] else 1.0
        p = list(self.target)
        if inp['drag'] is not None:
            gx, gy = inp['drag']
            dx, dy = gx - p[0], gy - p[1]
            dist = math.hypot(dx, dy)
            step = 0.55 * k * h
            if dist > step:
                dx, dy = dx * step / dist, dy * step / dist
            p[0] += dx
            p[1] += dy
        vx, vy, vz = inp['v']
        p[0] += vx * 0.28 * k * h
        p[1] += vy * 0.28 * k * h
        p[2] += vz * 0.22 * k * h
        self.target = clamp_target(p)
        self.psi += inp['yaw'] * 1.6 * k * h
        self.psi = (self.psi + math.pi / 2) % math.pi - math.pi / 2
        q = ik(self.target, self.psi, self.d.ctrl[4])
        self.d.ctrl[:5] = q
        if inp['grip'] != self.grip_closed:
            self.grip_closed = bool(inp['grip'])
            self.log('grip', closed=self.grip_closed)
            if not self.grip_closed:
                for r in self.reroutes:
                    if r['item'] is not None and self.held == r['item'] and self.t < r['say'] + BIN_WORD_SECONDS:
                        r['early'] = True
        self.d.ctrl[5:7] = 0.0 if self.grip_closed else 0.056
        # belt: kinematic constant speed, seamless wrap of a uniform slab
        self.d.qvel[self.belt_v] = self.cfg['speed']
        if self.d.qpos[self.belt_q] > BELT_WRAP / 2:
            self.d.qpos[self.belt_q] -= BELT_WRAP

    def _contacts(self):
        touch = {}
        d = self.d
        for c in d.contact[:d.ncon]:
            g1, g2 = c.geom1, c.geom2
            for a, b in ((g1, g2), (g2, g1)):
                if a in self.pad and b in self.geom_item:
                    touch.setdefault(self.geom_item[b], set()).add(a)
        return [i for i, s in touch.items() if len(s) == 2]

    def _spawn(self, group):
        for j, i in enumerate(group):
            a, v = self.item_q[i], self.item_v[i]
            yaw = self.yaw[i]
            self.d.qpos[a:a + 7] = [SPAWN_X + 0.11 * (len(group) - 1 - j), BELT_Y, BELT_TOP + ITEM + 0.002,
                                    math.cos(yaw / 2), 0, 0, math.sin(yaw / 2)]
            self.d.qvel[v:v + 6] = [self.cfg['speed'], 0, 0, 0, 0, 0]
            self.where[i], self.where_since[i] = 'belt', self.t
        self.spawned = group[-1] + 1
        self.last_spawn = self.t
        mujoco.mj_forward(self.m, self.d)
        self.log('spawn', items=group, colors=[self.items[i]['color'] for i in group],
                 shapes=[self.items[i]['shape'] for i in group])
        if self.flash and len(group) == 2:
            f = self.flash
            f['item'], f['decoy'] = random.Random(f'flash-{self.seed}-{self.level}').sample(group, 2)
            f['cue'] = self.say('robot_flash', at=self.t + 0.8, item=f['item'])
            f['start'] = f['cue'] + self.voice['robot_flash'] / 1000 * 0.75
            f['end'] = f['start'] + 1.5

    def _game(self):
        t, cfg = self.t, self.cfg
        if self.done is not None:
            return
        # spawning
        gi = len([g for g in self.groups if g[-1] < self.spawned])
        if gi < len(self.groups):
            # Let the memory card disappear before the first moving target arrives.
            first = cfg['show'] or 2.0
            belt_busy = any(self.where[i] in ('belt', 'held', 'air') for i in range(self.spawned))
            due = (t >= first and self.spawned == 0) or (self.spawned and t >= self.last_spawn + cfg['interval']) \
                or (self.spawned and not belt_busy and self.held is None and t >= self.last_spawn + 3.0)
            if due:
                self._spawn(self.groups[gi])
        # grasp detection
        both = self._contacts()
        if self.held is not None and self.held in both:
            self.lost_since = None
        elif self.held is not None:
            if self.lost_since is None:
                self.lost_since = t
            elif t - self.lost_since > 0.15:
                self._release(self.held)
        if self.held is None and both:
            i = both[0]
            self.held, self.held_since, self.lost_since = i, t, None
            self.lift_z = float(self.item_pos(i)[2])
            self.log('grasp', item=i)
        if self.held is not None and self.held not in self.lifted and self.item_pos(self.held)[2] > self.lift_z + 0.02:
            self._lift(self.held)
        # flash timing
        f = self.flash
        if f and f['start'] is not None:
            if 'flash_on' not in f and t >= f['start']:
                f['flash_on'] = True
                self.log('flash', item=f['item'], on=True)
            if 'flash_off' not in f and t >= f['end']:
                f['flash_off'] = True
                self.log('flash', item=f['item'], on=False)
        # reroute timing
        for r in self.reroutes:
            if r['say'] is not None and r['bin'] is None and t >= r['say'] + BIN_WORD_SECONDS:
                r['bin'] = r['pending_bin']
            if r['bin'] and r['resume'] is None and r['released'] is not None and self.held != r['item'] \
                    and t >= max(r['released'], r['say_end']) + 1.0:
                r['resume'] = self.say('robot_resume')
        # where is everything
        for i in range(self.spawned):
            w = self.classify(i)
            if w != self.where[i]:
                self.where[i], self.where_since[i], self.settled[i] = w, t, None
            elif t - self.where_since[i] > 0.5 and self.settled[i] != w and w not in ('held', 'air'):
                self.settled[i] = w
                if w != 'belt':
                    self.log('settle', item=i, where=w)
        self._flush_pending()
        # end condition
        all_spawned = self.spawned == len(self.items)
        resolved = all(self.settled[i] in ('A', 'B', 'C', 'missed', 'dropped') and self.where[i] == self.settled[i]
                       for i in range(self.spawned))
        voice_left = self.pending or any(r['bin'] and r['resume'] is None for r in self.reroutes if r['item'] is not None)
        if all_spawned and resolved and self.held is None and not voice_left:
            if self.end_at is None:
                self.end_at = t + 1.0
            elif t >= self.end_at:
                self._finish('done')
        else:
            self.end_at = None
        if t >= cfg['limit']:
            self._finish('time')

    def _lift(self, i):
        self.lifted.add(i)
        self.lift_order.append(i)
        self.log('lift', item=i, order=len(self.lift_order))
        n = len(self.lift_order)
        f = self.flash
        if f and i in (f['item'], f['decoy']) and f['first'] is None:
            f['first'] = i
            f['after_flash'] = self.t >= f['start']
        for r in self.reroutes:
            if r['item'] is not None and r['next'] is None and r['released'] is not None and i != r['item']:
                r['next'] = i
        for r in self.reroutes:
            if r['item'] is None and n >= r['k'] and all(x['item'] != i for x in self.reroutes):
                normal = self.rules[self.items[i]['color']]
                rng = random.Random(f'reroute-{self.seed}-{r["k"]}')
                choices = [b for b in BINS if b != normal]
                r['item'] = i
                r['pending_bin'] = rng.choice(choices)
                r['hold'] = self.say('robot_hold', item=i)
                r['say'] = self.say('robot_' + r['pending_bin'].lower(), at=r['hold'] + self.voice['robot_hold'] / 1000 + 0.35,
                                    item=i, bin=r['pending_bin'])
                r['say_end'] = r['say'] + self.voice['robot_' + r['pending_bin'].lower()] / 1000
                self.log('reroute', item=i, bin=r['pending_bin'], hold=round(r['hold'], 3), say=round(r['say'], 3))
                break

    def _release(self, i):
        self.held = None
        lost_at, self.lost_since = self.lost_since, None
        self.log('release', item=i)
        for r in self.reroutes:
            if r['item'] == i:
                if r['released'] is None and r['say'] is not None and lost_at is not None and lost_at < r['say'] + BIN_WORD_SECONDS:
                    r['early'] = True
                r['released'] = self.t

    # ------------------------------------------------------------------ public
    def advance(self, seconds: float):
        """Step the simulation for `seconds` of simulated time (100 Hz control)."""
        ticks = int(round(seconds / (DT * CTRL_STEPS)))
        for _ in range(ticks):
            if self.done is not None:
                return
            self._control(DT * CTRL_STEPS)
            mujoco.mj_step(self.m, self.d, nstep=CTRL_STEPS)
            self._game()

    def _finish(self, why):
        if self.done is not None:
            return
        self.done = why
        cfg, n = self.cfg, len(self.items)
        rows = []
        for i, it in enumerate(self.items):
            w = self.classify(i) if i < self.spawned else 'unspawned'
            exp = self.expected(i)
            if w in ('A', 'B', 'C'):
                stable = self.t - self.where_since[i] >= 0.5 and self.settled[i] == w
                res = ('correct' if w == exp else 'wrong') if stable else 'pending'
            elif w in ('missed', 'dropped', 'unspawned'):
                res = w
            else:
                res = 'pending'
            rows.append(dict(item=i, color=it['color'], shape=it['shape'], expected=exp, where=w, result=res))
        correct = sum(r['result'] == 'correct' for r in rows)
        acc = correct / n
        checks = []
        for r in self.reroutes:
            ok_temp = r['bin'] is not None and rows[r['item']]['result'] == 'correct'
            ok_hold = r['item'] is not None and r['bin'] is not None and not r['early']
            ok_next = r['next'] is not None and rows[r['next']]['result'] == 'correct'
            checks += [dict(kind='reroute', item=r['item'], bin=r['bin'], ok=ok_temp),
                       dict(kind='hold', item=r['item'], ok=ok_hold),
                       dict(kind='resume', item=r['next'], ok=ok_next)]
        if self.flash:
            f = self.flash
            checks.append(dict(kind='flash', item=f['item'], first=f['first'], ok=bool(f.get('after_flash') and f['first'] == f['item'])))
        cue = sum(c['ok'] for c in checks) / len(checks) if checks else None
        used = min(self.t, cfg['limit'])
        timing = acc * max(0.0, min(1.0, (cfg['limit'] - used) / (0.5 * cfg['limit'])))
        if self.level <= 2:
            score = 850 * acc + 150 * timing
        else:
            score = 650 * acc + 250 * cue + 100 * timing
        score = int(round(max(0, min(1000, score))))
        passed = score >= 700 and acc >= 0.7 and (self.level <= 2 or (
            (cue or 0) >= 0.6 and all(c['ok'] for c in checks if c['kind'] == 'reroute')))
        count = lambda k: sum(r['result'] == k for r in rows)
        self.report = dict(score=score, pass_=passed, level=self.level, seed=self.seed, reason=why,
                           seconds=round(used, 2), limit=cfg['limit'], correct=correct, n=n,
                           wrong=count('wrong'), missed=count('missed'), dropped=count('dropped'),
                           pending=count('pending') + count('unspawned'),
                           cue=None if cue is None else round(cue, 3), timing=round(timing, 3),
                           checks=checks, items=rows, rules=self.rules, lifts=self.lift_order)
        self.log('end', score=score, passed=passed, reason=why)

    def state(self):
        d = self.d
        bodies = []
        for b in self.render_ids:
            bodies.append([round(float(v), 4) for v in (*d.xpos[b], *d.xquat[b])])
        items = []
        for i in range(self.spawned):
            b = self.item_body[i]
            items.append([i, *[round(float(v), 4) for v in (*d.xpos[b], *d.xquat[b])]])
        g = d.site_xpos[self.grip_site]
        f = self.flash
        flashing = f['item'] if f and f.get('flash_on') and not f.get('flash_off') else None
        return dict(time=round(self.t, 3), belt=round(float(d.qpos[self.belt_q]), 4), bodies=bodies, items=items,
                    target=[round(v, 4) for v in self.target], grip=[round(float(v), 4) for v in g],
                    psi=round(self.psi, 3), closed=self.grip_closed,
                    open=round(float(d.qpos[self.qadr[5]] + d.qpos[self.qadr[6]]), 4),
                    held=self.held, flash=flashing, where=self.where[:self.spawned])

    def init_info(self):
        cfg = self.cfg
        return dict(level=self.level, seed=self.seed, n=len(self.items), limit=cfg['limit'], show=cfg['show'],
                    speed=cfg['speed'], rules=self.rules, colors={k: COLORS[k] for k in self.rules},
                    items=[dict(color=it['color'], shape=it['shape']) for it in self.items],
                    reroutes=len(cfg['reroute']), flash=bool(cfg['flash']),
                    bodies=self.render_bodies,
                    layout=LAYOUT)
