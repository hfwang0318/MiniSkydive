"""Shared MuJoCo scene and constants for the Python and browser engines."""

DT = 0.002
CTRL_STEPS = 5            # control / game logic at 100 Hz
BELT_Y = -0.05
BELT_TOP = 0.10
BELT_HALF = 0.575
BELT_WRAP = 0.025         # the uniform belt slab is shifted back by this much (contact geometry unchanged)
BIN_Y = -0.36
BIN_X = (-0.27, 0.0, 0.27)
BIN_HALF = 0.10
BIN_WALL = 0.08
REJECT_X = (0.61, 0.81)
BASE = (0.0, 0.25)
SHOULDER_Z = 0.30
L1, L2, L3 = 0.38, 0.36, 0.15
ITEM = 0.025               # half size of every item
SPAWN_X = -0.5
COLORS = {
    'red': (0.89, 0.22, 0.21), 'blue': (0.16, 0.42, 0.90),
    'green': (0.18, 0.68, 0.33), 'yellow': (0.98, 0.78, 0.12),
}
BINS = 'ABC'
LEVELS = {
    1: dict(n=3, colors=2, show=None, limit=110, speed=0.030, interval=14, reroute=[], flash=None),
    2: dict(n=4, colors=3, show=None, limit=130, speed=0.035, interval=12, reroute=[], flash=None),
    3: dict(n=5, colors=3, show=8.0, limit=160, speed=0.040, interval=11, reroute=[2], flash=None),
    4: dict(n=6, colors=3, show=7.0, limit=180, speed=0.045, interval=10, reroute=[3], flash=2),
    5: dict(n=7, colors=4, show=6.0, limit=200, speed=0.050, interval=9, reroute=[2, 5], flash=3),
}
VOICE_MS = {'robot_hold': 1930, 'robot_a': 3550, 'robot_b': 3550, 'robot_c': 3550,
            'robot_resume': 2050, 'robot_flash': 2550}
# The location word in both bundled languages is audible by this point.
BIN_WORD_SECONDS = 1.25


def _item_xml(i, it):
    rgb = ' '.join(str(c) for c in COLORS[it['color']])
    shape = f'type="cylinder" size="{ITEM} {ITEM}"' if it['shape'] == 'cyl' else f'type="box" size="{ITEM} {ITEM} {ITEM}"'
    return (
        f'<body name="item{i}" pos="{3 + 0.2 * i} 3 -0.72"><freejoint name="item{i}"/>'
        f'<geom name="item{i}" {shape} rgba="{rgb} 1" mass="0.08" contype="2" conaffinity="15" '
        f'friction="1.2 0.01 0.001" condim="4"/></body>')


def _mjcf(items=()) -> str:
    env = 'contype="1" conaffinity="6"'
    grip = 'contype="4" conaffinity="11"'
    walls = []
    for i, bx in enumerate(BIN_X):
        h, t, z = BIN_HALF, 0.008, BIN_WALL / 2
        walls += [
            f'<geom name="bin{i}_n" type="box" pos="{bx} {BIN_Y + h + t} {z}" size="{h + 2 * t} {t} {z}" {env}/>',
            f'<geom name="bin{i}_s" type="box" pos="{bx} {BIN_Y - h - t} {z}" size="{h + 2 * t} {t} {z}" {env}/>',
            f'<geom name="bin{i}_w" type="box" pos="{bx - h - t} {BIN_Y} {z}" size="{t} {h} {z}" {env}/>',
            f'<geom name="bin{i}_e" type="box" pos="{bx + h + t} {BIN_Y} {z}" size="{t} {h} {z}" {env}/>',
        ]
    rx0, rx1 = REJECT_X
    rc, rh = (rx0 + rx1) / 2, (rx1 - rx0) / 2
    walls += [
        f'<geom name="rej_e" type="box" pos="{rx1} {BELT_Y} 0.035" size="0.008 0.13 0.035" {env}/>',
        f'<geom name="rej_n" type="box" pos="{rc} {BELT_Y + 0.13} 0.035" size="{rh} 0.008 0.035" {env}/>',
        f'<geom name="rej_s" type="box" pos="{rc} {BELT_Y - 0.13} 0.035" size="{rh} 0.008 0.035" {env}/>',
    ]
    bodies = [_item_xml(i, it) for i, it in enumerate(items)]
    return f"""
<mujoco model="conveyor_robot">
  <compiler angle="radian" autolimits="true"/>
  <option timestep="{DT}" integrator="implicitfast" cone="elliptic" impratio="10"/>
  <worldbody>
    <geom name="floor" type="plane" pos="0 0 -0.75" size="6 6 0.1" {env}/>
    <geom name="table" type="box" pos="0 0 -0.02" size="1.0 0.75 0.02" {env} friction="0.9 0.01 0.001"/>
    <geom name="frame" type="box" pos="0 {BELT_Y} 0.045" size="0.6 0.1 0.045" {env}/>
    <geom name="rail_n" type="box" pos="0 {BELT_Y + 0.092} 0.109" size="0.6 0.006 0.009" {env}/>
    <geom name="rail_s" type="box" pos="0 {BELT_Y - 0.092} 0.109" size="0.6 0.006 0.009" {env}/>
    {''.join(walls)}
    <body name="belt" pos="0 {BELT_Y} {BELT_TOP - 0.005}">
      <joint name="belt" type="slide" axis="1 0 0" armature="500" damping="0"/>
      <geom name="belt" type="box" size="{BELT_HALF} 0.086 0.005" mass="5" contype="8" conaffinity="6" friction="1.0 0.01 0.001"/>
    </body>
    <body name="link1" pos="{BASE[0]} {BASE[1]} 0.10" gravcomp="1">
      <joint name="j1" type="hinge" axis="0 0 1" damping="30" armature="0.2"/>
      <geom type="cylinder" fromto="0 0 0 0 0 0.2" size="0.075" mass="2" contype="0" conaffinity="0"/>
      <body name="link2" pos="0 0 0.2" gravcomp="1">
        <joint name="j2" type="hinge" axis="0 1 0" damping="40" armature="0.2"/>
        <geom type="capsule" fromto="0 0 0 0 0 {L1}" size="0.05" mass="1.5" contype="0" conaffinity="0"/>
        <body name="link3" pos="0 0 {L1}" gravcomp="1">
          <joint name="j3" type="hinge" axis="0 1 0" damping="25" armature="0.1"/>
          <geom type="capsule" fromto="0 0 0 0 0 {L2}" size="0.042" mass="1.0" contype="0" conaffinity="0"/>
          <body name="link4" pos="0 0 {L2}" gravcomp="1">
            <joint name="j4" type="hinge" axis="0 1 0" damping="8" armature="0.05"/>
            <geom type="sphere" size="0.04" mass="0.4" contype="0" conaffinity="0"/>
            <body name="link5" pos="0 0 0" gravcomp="1">
              <joint name="j5" type="hinge" axis="0 0 1" damping="3" armature="0.02"/>
              <geom type="cylinder" fromto="0 0 0 0 0 0.05" size="0.034" mass="0.3" contype="0" conaffinity="0"/>
              <body name="palm" pos="0 0 0.06" gravcomp="1">
                <geom name="palm" type="box" pos="0 0 0.015" size="0.075 0.028 0.015" mass="0.3" {grip}/>
                <site name="grip" pos="0 0 0.09"/>
                <body name="fingerL" pos="0 0 0" gravcomp="1">
                  <joint name="fL" type="slide" axis="1 0 0" range="0 0.056" damping="5" armature="0.01"/>
                  <geom name="padL" type="box" pos="0.006 0 0.07" size="0.006 0.016 0.04" mass="0.05" {grip} friction="1.6 0.02 0.002" condim="4"/>
                </body>
                <body name="fingerR" pos="0 0 0" gravcomp="1">
                  <joint name="fR" type="slide" axis="-1 0 0" range="0 0.056" damping="5" armature="0.01"/>
                  <geom name="padR" type="box" pos="-0.006 0 0.07" size="0.006 0.016 0.04" mass="0.05" {grip} friction="1.6 0.02 0.002" condim="4"/>
                </body>
              </body>
            </body>
          </body>
        </body>
      </body>
    </body>
    {''.join(bodies)}
  </worldbody>
  <actuator>
    <position name="a1" joint="j1" kp="400"/>
    <position name="a2" joint="j2" kp="700"/>
    <position name="a3" joint="j3" kp="450"/>
    <position name="a4" joint="j4" kp="120"/>
    <position name="a5" joint="j5" kp="40"/>
    <position name="aL" joint="fL" kp="100" ctrlrange="0 0.056" forcerange="-4 4"/>
    <position name="aR" joint="fR" kp="100" ctrlrange="0 0.056" forcerange="-4 4"/>
  </actuator>
</mujoco>"""


LAYOUT = dict(belt_y=BELT_Y, belt_top=BELT_TOP, belt_half=BELT_HALF, belt_wrap=BELT_WRAP,
              bin_x=BIN_X, bin_y=BIN_Y, bin_half=BIN_HALF, bin_wall=BIN_WALL,
              reject_x=REJECT_X, base=BASE, item=ITEM, spawn_x=SPAWN_X,
              l1=L1, l2=L2, l3=L3, shoulder_z=SHOULDER_Z)
