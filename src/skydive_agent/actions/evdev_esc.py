"""Listen for Escape through Linux evdev on Wayland without grabbing the keyboard."""
from __future__ import annotations

import asyncio
import glob
import os
import struct
import time
from typing import Callable

from .linux_executor import detect_linux_session_type

_EV_SYN = 0
_SYN_DROPPED = 3
_EV_KEY = 1
_KEY_ESC = 1
_BUS_VIRTUAL = 0x0006
# struct input_event { struct timeval time; __u16 type; __u16 code; __s32 value; }
_EVENT_FMT = "llHHi"
_EVENT_SIZE = struct.calcsize(_EVENT_FMT)
# EVIOCGID, EVIOCGBIT(0, 8), EVIOCGBIT(EV_KEY=1, 96)
_EVIOCGID = (2 << 30) | (8 << 16) | (ord("E") << 8) | 0x02
_EVIOCGBIT_EV = (2 << 30) | (8 << 16) | (ord("E") << 8) | 0x20
_EVIOCGBIT_KEY = (2 << 30) | (96 << 16) | (ord("E") << 8) | 0x21
_EVIOCSCLOCKID = (1 << 30) | (4 << 16) | (ord("E") << 8) | 0xA0
_CLOCK_MONOTONIC = 1
_EVENT_GLOB = "/dev/input/event*"


def _is_virtual_sysfs_device(dev_path: str, sys_input_dir: str = "/sys/class/input") -> bool:
    """Return True when sysfs resolves this event node under `/sys/devices/virtual/input/` (uinput/ydotoold)."""
    sys_node = os.path.join(sys_input_dir, os.path.basename(dev_path))
    try:
        # Match `/sys/devices/virtual/input/` specifically so Bluetooth LE (`uhid`) keyboards under
        # `/sys/devices/virtual/misc/uhid/` are still accepted.
        return os.path.realpath(sys_node).startswith("/sys/devices/virtual/input/")
    except OSError:
        return False


def _open_keyboards(device_glob: str | None = None) -> list[int]:
    """Open readable physical `/dev/input/event*` keyboards reporting `KEY_ESC`, skipping virtual/uinput devices."""
    try:
        import fcntl
    except ImportError:
        return []
    pattern = _EVENT_GLOB if device_glob is None else device_glob
    if not pattern:
        return []
    flags = os.O_RDONLY | os.O_NONBLOCK | getattr(os, "O_CLOEXEC", 0)
    fds: list[int] = []
    for path in sorted(glob.glob(pattern)):
        if _is_virtual_sysfs_device(path):
            continue
        fd: int | None = None
        try:
            fd = os.open(path, flags)
            id_buf = bytearray(8)
            fcntl.ioctl(fd, _EVIOCGID, id_buf, True)
            if struct.unpack_from("HHHH", id_buf)[0] == _BUS_VIRTUAL:
                continue
            ev_bits = bytearray(8)
            fcntl.ioctl(fd, _EVIOCGBIT_EV, ev_bits, True)
            if not (struct.unpack_from("L", ev_bits)[0] & (1 << _EV_KEY)):
                continue
            key_bits = bytearray(96)
            fcntl.ioctl(fd, _EVIOCGBIT_KEY, key_bits, True)
            if not (struct.unpack_from("L", key_bits)[0] & (1 << _KEY_ESC)):
                continue
            try:
                fcntl.ioctl(fd, _EVIOCSCLOCKID, struct.pack("i", _CLOCK_MONOTONIC))
            except OSError:
                pass  # Older kernels still supply event timestamps.
            fds.append(fd)
            fd = None  # Ownership transferred to the monitor.
        except OSError:
            pass
        finally:
            if fd is not None:
                fd_to_close, fd = fd, None
                try:
                    os.close(fd_to_close)
                except OSError:
                    pass
    return fds


class EvdevEscMonitor:
    """Monitor physical Escape presses on Linux Wayland via asyncio-registered evdev descriptors."""

    def __init__(self, loop: asyncio.AbstractEventLoop, on_esc: Callable[[bool], None], double_window_s: float) -> None:
        self._loop = loop
        self._on_esc = on_esc
        self._double_s = double_window_s
        self._fds: set[int] = set()
        self._held: set[int] = set()
        self._bufs: dict[int, bytearray] = {}
        self._last_ts: float | None = None

    def start(self) -> bool:
        if self._fds or self._loop.is_closed():
            return False
        if detect_linux_session_type() != "wayland":
            return False
        fds = _open_keyboards()
        if not fds:
            return False
        self._held.clear()
        self._bufs.clear()
        self._last_ts = None
        registered: list[int] = []
        try:
            for fd in fds:
                self._loop.add_reader(fd, self._drain, fd)
                self._fds.add(fd)
                self._bufs[fd] = bytearray()
                registered.append(fd)
            return True
        except (OSError, NotImplementedError, RuntimeError, ValueError):
            for fd in fds:
                if fd not in registered:
                    try:
                        os.close(fd)
                    except OSError:
                        pass
            self.stop()
            return False

    def stop(self) -> None:
        for fd in list(self._fds):
            self._drop_fd(fd)
        self._held.clear()
        self._bufs.clear()

    def _drop_fd(self, fd: int) -> None:
        if fd in self._fds:
            self._fds.discard(fd)
            if not self._loop.is_closed():
                try:
                    self._loop.remove_reader(fd)
                except Exception:
                    pass
        self._held.discard(fd)
        self._bufs.pop(fd, None)
        try:
            os.close(fd)
        except OSError:
            pass

    def _drain(self, fd: int) -> None:
        buf = self._bufs.get(fd)
        if buf is None:
            return
        disconnected = False
        while True:
            try:
                chunk = os.read(fd, _EVENT_SIZE * 16)
            except BlockingIOError:
                break
            except OSError:
                disconnected = True
                break
            if not chunk:
                disconnected = True
                break
            buf.extend(chunk)
        n = len(buf) // _EVENT_SIZE
        if n:
            events = [struct.unpack_from(_EVENT_FMT, buf, i * _EVENT_SIZE) for i in range(n)]
            del buf[: n * _EVENT_SIZE]
            for sec, usec, ev_type, code, value in events:
                if fd not in self._fds:
                    return
                if ev_type == _EV_SYN and code == _SYN_DROPPED:
                    self._held.discard(fd)
                    self._last_ts = None
                    continue
                if ev_type != _EV_KEY or code != _KEY_ESC:
                    continue
                if value == 0:
                    self._held.discard(fd)
                    continue
                if value != 1 or fd in self._held:
                    continue
                self._held.add(fd)
                now = sec + usec * 1e-6 if sec or usec else time.monotonic()
                double = self._last_ts is not None and 0 <= now - self._last_ts <= self._double_s
                self._last_ts = now
                self._on_esc(double)
        if disconnected and fd in self._fds:
            self._drop_fd(fd)
            if not self._fds:
                print("[ESC] Evdev keyboard connection lost; global Escape is off until the next session", flush=True)
