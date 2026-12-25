"""MiniSkydive Native Linux (X11 / Wayland) Floating Companion, HUD Captions & Virtual Agent Cursor.

Zero Electron / zero heavy Qt dependency — runs on standard Python (`tkinter` + `websockets` + `sounddevice`):
  - Compositor-safe click-through Virtual Agent Cursor & floating HUD caption/ink overlay (works on Ubuntu GNOME
    Wayland/X11, KDE Plasma, XFCE, tiling WMs, and headless Xvfb without opaque-black fullscreen artifacts)
  - Draggable dark floating bar (`LISTENING` / `WORKING` / `PAUSED` / `OFFLINE`, Live Mic, Text bar, `■ Stop`, `⚙`, `✕`)
  - Full `/v1/session` client: 24 kHz PipeWire/PulseAudio/ALSA mic streaming (released immediately when paused),
    change-gated screen streaming, on-demand `media.frame.request` (`fresh_frame`), and `LinuxExecutor` dispatch
  - Supports HTTP VLM, OpenAI Realtime WebSocket API, and Gemini Live WebSocket API configuration out of the box
"""
from __future__ import annotations

import argparse
import asyncio
import ctypes
import io
import json
import os
import queue
import re
import struct
import sys
import threading
import time
import urllib.request
import webbrowser
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

from skydive_agent.actions.linux_executor import (
    LinuxExecutor,
    capture_linux_screen,
    get_linux_primary_bounds,
)
from skydive_agent.actions.parser import parse_action_line
from skydive_agent.api.skydive_session import resample_pcm16
from skydive_agent.types import ScreenFrame

MEDIA_HEADER = struct.Struct(">BdI")
_NO_PROXY_OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))
_UNICODE_DASH_RE = re.compile(r"[\u2010-\u2015\u2212\ufe58\ufe63\uff0d]")
_NON_VISIBLE_ASCII_RE = re.compile(r"[^\x21-\x7e]+")


def _clean_ascii_field(raw: str) -> str:
    s = _UNICODE_DASH_RE.sub("-", raw or "").replace("：", ":").replace("／", "/").strip()
    return _NON_VISIBLE_ASCII_RE.sub("", s)


def _detect_dpi_scale(root: Any) -> float:
    for env_k in ("GDK_SCALE", "QT_SCALE_FACTOR"):
        if val := os.environ.get(env_k, "").strip():
            try:
                f = float(val)
                if 0.75 <= f <= 3.5:
                    return max(1.0, f)
            except ValueError:
                pass
    try:
        fpix = getattr(root, "winfo_fpixels", None)
        if callable(fpix):
            dpi = float(fpix("1i"))
            if dpi > 40.0:
                return max(1.0, min(3.0, dpi / 96.0))
    except Exception:
        pass
    return 1.0


def _ensure_loopback_no_proxy() -> None:
    for key in ("NO_PROXY", "no_proxy"):
        cur = os.environ.get(key, "")
        items = [x.strip() for x in cur.split(",") if x.strip()]
        changed = False
        for host in ("127.0.0.1", "localhost", "::1"):
            if host not in items:
                items.append(host)
                changed = True
        if changed:
            os.environ[key] = ",".join(items)


def _linux_settings_path() -> Path:
    xdg = os.environ.get("XDG_CONFIG_HOME")
    base = Path(xdg) if xdg else (Path.home() / ".config")
    return base / "miniskydive" / "settings.json"


def _load_saved_linux_settings() -> dict[str, Any]:
    p = _linux_settings_path()
    try:
        if p.is_file():
            data = json.loads(p.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                return data
    except Exception:
        pass
    return {}


def _save_linux_settings(data: dict[str, Any]) -> None:
    p = _linux_settings_path()
    try:
        p.parent.mkdir(parents=True, exist_ok=True)
        existing = _load_saved_linux_settings()
        existing.update({k: v for k, v in data.items() if v is not None})
        p.write_text(json.dumps(existing, ensure_ascii=False, indent=2), encoding="utf-8")
    except Exception as exc:
        print(f"[LINUX-SETTINGS] Persist warning: {exc}", flush=True)


def _compute_masked_screen_diff(prev_gray: np.ndarray | None, gray: np.ndarray) -> float:
    if prev_gray is None or prev_gray.shape != gray.shape:
        return 1.0
    h, w = gray.shape
    mask = np.ones((h, w), dtype=bool)
    mask[0, :] = False  # top GNOME/KDE panel clock strip
    mask[max(1, int(h * 0.92)) :, :] = False  # bottom dock/panel
    mask[max(1, int(h * 0.76)) :, int(w * 0.20) : int(w * 0.80)] = False  # floating bar & caption zone
    changed = (np.abs(gray - prev_gray) >= 14) & mask
    return float(np.sum(changed)) / float(max(1, int(np.sum(mask))))


_X11_ERR_HANDLER_TYPE = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p)
_NOOP_X11_ERR_HANDLER = _X11_ERR_HANDLER_TYPE(lambda _dpy, _ev: 0)


def _set_noop_x11_error_handler(x11: Any) -> Any:
    x11.XSetErrorHandler.argtypes = [ctypes.c_void_p]
    x11.XSetErrorHandler.restype = ctypes.c_void_p
    return x11.XSetErrorHandler(ctypes.cast(_NOOP_X11_ERR_HANDLER, ctypes.c_void_p))


def _set_x11_borderless_managed(xid: int) -> None:
    """Remove titlebar/borders via EWMH/Motif `_MOTIF_WM_HINTS` while keeping WM keyboard focus & IME input on Ubuntu/Linux."""
    if not sys.platform.startswith("linux") or not xid or not os.environ.get("DISPLAY"):
        return
    try:
        x11 = ctypes.cdll.LoadLibrary("libX11.so.6")
        x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
        x11.XOpenDisplay.restype = ctypes.c_void_p
        x11.XCloseDisplay.argtypes = [ctypes.c_void_p]
        x11.XFlush.argtypes = [ctypes.c_void_p]
        x11.XInternAtom.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]
        x11.XInternAtom.restype = ctypes.c_ulong
        x11.XChangeProperty.argtypes = [
            ctypes.c_void_p,
            ctypes.c_ulong,
            ctypes.c_ulong,
            ctypes.c_ulong,
            ctypes.c_int,
            ctypes.c_int,
            ctypes.c_void_p,
            ctypes.c_int,
        ]
        x11.XQueryTree.argtypes = [
            ctypes.c_void_p,
            ctypes.c_ulong,
            ctypes.POINTER(ctypes.c_ulong),
            ctypes.POINTER(ctypes.c_ulong),
            ctypes.POINTER(ctypes.POINTER(ctypes.c_ulong)),
            ctypes.POINTER(ctypes.c_uint),
        ]
        x11.XQueryTree.restype = ctypes.c_int
        x11.XFree.argtypes = [ctypes.c_void_p]
        dpy = x11.XOpenDisplay(None)
        if not dpy:
            return
        prev_h = _set_noop_x11_error_handler(x11)
        x11.XSync.argtypes = [ctypes.c_void_p, ctypes.c_int]
        try:
            atom = x11.XInternAtom(dpy, b"_MOTIF_WM_HINTS", 0)
            if not atom:
                return
            # flags=2 (MWM_HINTS_DECORATIONS), functions=0, decorations=0, input_mode=0, status=0
            hints = (ctypes.c_ulong * 5)(2, 0, 0, 0, 0)
            chain = [int(xid)]
            cur = int(xid)
            for _ in range(4):
                rw = ctypes.c_ulong(0)
                pw = ctypes.c_ulong(0)
                ch = ctypes.POINTER(ctypes.c_ulong)()
                nc = ctypes.c_uint(0)
                if not x11.XQueryTree(dpy, cur, ctypes.byref(rw), ctypes.byref(pw), ctypes.byref(ch), ctypes.byref(nc)):
                    break
                if ch:
                    x11.XFree(ch)
                pval = int(pw.value)
                if not pval or pval == int(rw.value) or pval in chain:
                    break
                chain.append(pval)
                cur = pval
            # PropModeReplace = 0, format = 32, nelements = 5
            for target_xid in chain:
                x11.XChangeProperty(dpy, target_xid, atom, atom, 32, 0, ctypes.byref(hints), 5)
            x11.XSync(dpy, 0)
        finally:
            x11.XSetErrorHandler(prev_h)
            x11.XCloseDisplay(dpy)
    except Exception:
        pass


def _try_make_x11_window_click_through(xid: int) -> None:
    """Apply empty XShape input region (`ShapeInput = 2`) on X11 (including outer Tk wrapper window) so overlay widgets never intercept clicks."""
    if not sys.platform.startswith("linux") or not xid or not os.environ.get("DISPLAY"):
        return
    try:
        x11 = ctypes.cdll.LoadLibrary("libX11.so.6")
        xext = ctypes.cdll.LoadLibrary("libXext.so.6")
        x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
        x11.XOpenDisplay.restype = ctypes.c_void_p
        x11.XCloseDisplay.argtypes = [ctypes.c_void_p]
        x11.XFlush.argtypes = [ctypes.c_void_p]
        x11.XQueryTree.argtypes = [
            ctypes.c_void_p,
            ctypes.c_ulong,
            ctypes.POINTER(ctypes.c_ulong),
            ctypes.POINTER(ctypes.c_ulong),
            ctypes.POINTER(ctypes.POINTER(ctypes.c_ulong)),
            ctypes.POINTER(ctypes.c_uint),
        ]
        x11.XQueryTree.restype = ctypes.c_int
        x11.XFree.argtypes = [ctypes.c_void_p]
        xext.XShapeCombineRectangles.argtypes = [
            ctypes.c_void_p,
            ctypes.c_ulong,
            ctypes.c_int,
            ctypes.c_int,
            ctypes.c_int,
            ctypes.c_void_p,
            ctypes.c_int,
            ctypes.c_int,
            ctypes.c_int,
        ]
        dpy = x11.XOpenDisplay(None)
        if dpy:
            prev_h = _set_noop_x11_error_handler(x11)
            x11.XSync.argtypes = [ctypes.c_void_p, ctypes.c_int]
            try:
                chain = [int(xid)]
                cur = int(xid)
                for _ in range(6):
                    rw = ctypes.c_ulong(0)
                    pw = ctypes.c_ulong(0)
                    ch = ctypes.POINTER(ctypes.c_ulong)()
                    nc = ctypes.c_uint(0)
                    if not x11.XQueryTree(dpy, cur, ctypes.byref(rw), ctypes.byref(pw), ctypes.byref(ch), ctypes.byref(nc)):
                        break
                    if ch:
                        x11.XFree(ch)
                    pval = int(pw.value)
                    if not pval or pval == int(rw.value) or pval in chain:
                        break
                    chain.append(pval)
                    cur = pval
                for target_xid in chain:
                    # destKind=2 (ShapeInput), op=0 (ShapeSet), n_rects=0 -> 100% click-through
                    xext.XShapeCombineRectangles(dpy, target_xid, 2, 0, 0, None, 0, 0, 0)
                x11.XSync(dpy, 0)
            finally:
                x11.XSetErrorHandler(prev_h)
                x11.XCloseDisplay(dpy)
    except Exception:
        pass


class MiniSkydiveLinuxClient:
    def __init__(
        self,
        ws_url: str,
        *,
        max_edge: int = 1280,
        tk_module: Any = None,
        owns_backend: bool = False,
        virtual_cursor: bool = True,
    ) -> None:
        if tk_module is None:
            import tkinter as tk_mod

            self.tk = tk_mod
        else:
            self.tk = tk_module
        self.ws_url = ws_url
        self.max_edge = max_edge
        self.jpeg_quality = 58
        self.owns_backend = bool(owns_backend)
        saved = _load_saved_linux_settings()
        self.virtual_cursor_enabled = bool(saved.get("virtual_cursor", virtual_cursor))
        self.session_id: str = ""
        self.ui_queue: queue.Queue[tuple[str, Any]] = queue.Queue()
        self.out_queue: asyncio.Queue[tuple[str, Any]] | None = None
        self.net_loop: asyncio.AbstractEventLoop | None = None
        self._live_state_event: asyncio.Event | None = None
        self.stop_flag = threading.Event()

        self.live_on = True
        self.task_active = False
        self.status_label = "Connecting"
        self.executor = LinuxExecutor(coord_space="pixel")

        self.origin_x, self.origin_y, self.screen_w, self.screen_h = get_linux_primary_bounds()
        self.root = self.tk.Tk()
        self.root.title("MiniSkydive")
        # IMPORTANT on Ubuntu/GNOME/KDE/Wayland: NEVER use `overrideredirect(True)` on the interactive Floating Bar!
        # Window managers deny keyboard focus & IME input to `overrideredirect` windows, making the text box un-typeable.
        # Instead keep `self.root` WM-managed and strip borders via `_MOTIF_WM_HINTS` (decorations=0) + `-topmost`.
        self.root.attributes("-topmost", True)
        if callable(getattr(self.root, "resizable", None)):
            self.root.resizable(False, False)
        self.root.configure(bg="#111622")
        self.dpi_scale = _detect_dpi_scale(self.root)

        self._drag_origin = (0, 0)
        self._build_floating_bar()
        self._layout_floating_bar()
        self.root.update_idletasks()
        if self.root.winfo_id():
            _set_x11_borderless_managed(int(self.root.winfo_id()))
            if callable(getattr(self.root, "after", None)):
                self.root.after(120, lambda: _set_x11_borderless_managed(int(self.root.winfo_id())))
        self._build_hud_overlays()

        self._caption_expiry: float = 0.0
        self._cursor_expiry: float = 0.0
        self._cursor_pos: tuple[float, float] = (self.screen_w * 0.5, self.screen_h * 0.5)
        self._cursor_target: tuple[float, float] = self._cursor_pos
        self._cursor_visible: bool = False

    def _sp(self, px: int) -> int:
        return max(1, int(round(px * self.dpi_scale)))

    def _layout_floating_bar(self) -> None:
        self.root.update_idletasks()
        req_w = int(getattr(self.bar_frame, "winfo_reqwidth", lambda: 0)() or 0)
        req_h = int(getattr(self.bar_frame, "winfo_reqheight", lambda: 0)() or 0)
        max_w = max(360, self.screen_w - self._sp(32))
        bar_w = min(max_w, max(self._sp(660), req_w + self._sp(180)))
        bar_h = max(self._sp(54), req_h + self._sp(8))
        bx = self.origin_x + max(16, (self.screen_w - bar_w) // 2)
        by = self.origin_y + max(32, self.screen_h - bar_h - self._sp(64))
        self.root.geometry(f"{bar_w}x{bar_h}+{bx}+{by}")

    def _build_floating_bar(self) -> None:
        tk = self.tk
        sp = self._sp
        bar = tk.Frame(self.root, bg="#111622", highlightthickness=1, highlightbackground="#2A3548")
        bar.pack(fill="both", expand=True)
        bar.bind("<ButtonPress-1>", self._on_drag_start)
        bar.bind("<B1-Motion>", self._on_drag_move)
        self.bar_frame = bar

        self.dot_lbl = tk.Label(bar, text="●", fg="#34D399", bg="#111622", font=("Sans", 12, "bold"))
        self.dot_lbl.pack(side="left", padx=(sp(12), sp(4)))
        self.dot_lbl.bind("<ButtonPress-1>", self._on_drag_start)
        self.dot_lbl.bind("<B1-Motion>", self._on_drag_move)

        self.state_lbl = tk.Label(bar, text="LISTENING", fg="#E2E8F0", bg="#111622", font=("Sans", 9, "bold"), width=11, anchor="w")
        self.state_lbl.pack(side="left", padx=(0, sp(6)))
        self.state_lbl.bind("<ButtonPress-1>", self._on_drag_start)
        self.state_lbl.bind("<B1-Motion>", self._on_drag_move)

        # Outside-in right-pack order: [● LISTENING] [entry] [■ Stop] [🎙 Mic ON] [⚙] [✕]
        self.clear_btn = tk.Button(
            bar,
            text="✕",
            command=self._quit_app,
            bg="#1E293B",
            fg="#FDA4AF",
            activebackground="#334155",
            relief="flat",
            font=("Sans", 9, "bold"),
            padx=sp(8),
        )
        self.clear_btn.pack(side="right", padx=(sp(4), sp(12)), pady=sp(9))

        self.settings_btn = tk.Button(
            bar,
            text="⚙",
            command=self._open_settings_dialog,
            bg="#1E293B",
            fg="#E2E8F0",
            activebackground="#334155",
            relief="flat",
            font=("Sans", 10),
            padx=sp(8),
        )
        self.settings_btn.pack(side="right", padx=(sp(4), sp(2)), pady=sp(9))

        self.mic_btn = tk.Button(
            bar,
            text="● Mic ON",
            command=self._toggle_mic,
            bg="#1D4ED8",
            fg="#FFFFFF",
            activebackground="#2563EB",
            relief="flat",
            font=("Sans", 9, "bold"),
            padx=sp(9),
        )
        self.mic_btn.pack(side="right", padx=(sp(6), sp(2)), pady=sp(9))

        self.stop_btn = tk.Button(
            bar,
            text="■ Stop",
            command=self._on_stop_clicked,
            bg="#EF4444",
            fg="#FFFFFF",
            activebackground="#DC2626",
            relief="flat",
            font=("Sans", 9, "bold"),
            padx=sp(8),
        )

        self.entry = tk.Entry(
            bar,
            bg="#1B2335",
            fg="#F8FAFC",
            insertbackground="#38BDF8",
            relief="flat",
            font=("Sans", 10),
        )
        self.entry.pack(side="left", fill="x", expand=True, padx=sp(6), pady=sp(10), ipady=sp(4))
        self.entry.bind("<Button-1>", self._focus_entry)
        self._bind_entry_shortcuts(self.entry)
        self.entry.bind("<Return>", self._on_submit_text)
        self.entry.bind("<Escape>", lambda _e: self._on_stop_clicked())

    @staticmethod
    def _bind_entry_shortcuts(ent: Any) -> None:
        """Bind standard Ctrl+A (Select All) & Ctrl+V (CLIPBOARD paste) on Linux Tkinter Entry widgets."""
        def _select_all(_e: Any = None) -> str:
            if callable(getattr(ent, "select_range", None)):
                ent.select_range(0, "end")
            if callable(getattr(ent, "icursor", None)):
                ent.icursor("end")
            return "break"

        def _paste_clip(_e: Any = None) -> str:
            try:
                txt = ent.clipboard_get()
            except Exception:
                return "break"
            if txt:
                try:
                    ent.delete("sel.first", "sel.last")
                except Exception:
                    pass
                ent.insert("insert", txt)
            return "break"

        ent.bind("<Control-a>", _select_all)
        ent.bind("<Control-A>", _select_all)
        ent.bind("<Control-v>", _paste_clip)
        ent.bind("<Control-V>", _paste_clip)

    def _focus_entry(self, _event: Any = None) -> None:
        if callable(getattr(self.root, "focus_force", None)):
            try:
                self.root.focus_force()
            except Exception:
                pass
        if callable(getattr(self.entry, "focus_set", None)):
            try:
                self.entry.focus_set()
            except Exception:
                pass

    def _build_hud_overlays(self) -> None:
        """Build compositor-independent floating Caption Platter and Virtual Agent Cursor windows."""
        tk = self.tk
        sp = self._sp

        # 1. Floating Caption Platter (above Floating Bar)
        cap_win = tk.Toplevel(self.root)
        cap_win.overrideredirect(True)
        cap_win.attributes("-topmost", True)
        cap_win.configure(bg="#0F172A", highlightthickness=1, highlightbackground="#38BDF8")
        self.caption_lbl = tk.Label(
            cap_win,
            text="",
            fg="#F8FAFC",
            bg="#0F172A",
            font=("Sans", 11, "bold"),
            wraplength=min(sp(720), max(300, self.screen_w - sp(120))),
            justify="center",
            padx=sp(18),
            pady=sp(10),
        )
        self.caption_lbl.pack()
        cap_win.update_idletasks()
        _try_make_x11_window_click_through(cap_win.winfo_id())
        if callable(getattr(cap_win, "withdraw", None)):
            cap_win.withdraw()
        self.caption_win = cap_win

        # 2. Virtual Agent Cursor badge (offset +6,+6 from click point & XShape click-through on X11)
        cur_win = tk.Toplevel(self.root)
        cur_win.overrideredirect(True)
        cur_win.attributes("-topmost", True)
        cur_win.configure(bg="#0284C7", highlightthickness=1, highlightbackground="#38BDF8")
        self.cursor_lbl = tk.Label(
            cur_win,
            text="↖ AI",
            fg="#FFFFFF",
            bg="#0284C7",
            font=("Sans", 8, "bold"),
            padx=sp(5),
            pady=sp(2),
        )
        self.cursor_lbl.pack()
        cur_win.update_idletasks()
        _try_make_x11_window_click_through(cur_win.winfo_id())
        if callable(getattr(cur_win, "withdraw", None)):
            cur_win.withdraw()
        self.cursor_win = cur_win

    def _on_drag_start(self, event: Any) -> None:
        self._drag_origin = (event.x_root - self.root.winfo_x(), event.y_root - self.root.winfo_y())

    def _on_drag_move(self, event: Any) -> None:
        nx = event.x_root - self._drag_origin[0]
        ny = event.y_root - self._drag_origin[1]
        self.root.geometry(f"+{nx}+{ny}")

    def _post_net(self, kind: str, payload: Any) -> None:
        if self.net_loop and self.out_queue and not self.net_loop.is_closed():
            self.net_loop.call_soon_threadsafe(self.out_queue.put_nowait, (kind, payload))

    def _on_submit_text(self, _event: Any = None) -> None:
        txt = self.entry.get().strip()
        if not txt:
            return
        self.entry.delete(0, "end")
        self._post_net("json", {"type": "input.text.append", "data": {"text": txt}})

    def _on_stop_clicked(self) -> None:
        self._hide_caption()
        self._post_net("json", {"type": "computer.input.nack", "data": {"scope": "user"}})

    def _wake_live_event(self) -> None:
        ev = self._live_state_event
        loop = self.net_loop
        if ev is not None and loop is not None and not loop.is_closed():
            try:
                loop.call_soon_threadsafe(ev.set)
            except Exception:
                pass

    def _apply_status_badge(self, lbl: str) -> None:
        self.status_label = lbl
        self.state_lbl.configure(text=lbl.upper()[:12])
        low = lbl.lower()
        is_work = low in ("working", "action", "thinking", "planning", "search", "tool")
        if is_work:
            dot_col = "#38BDF8"
        elif low in ("offline", "reconnecting"):
            dot_col = "#EF4444"
        elif low in ("paused", "idle"):
            dot_col = "#94A3B8"
        else:
            dot_col = "#34D399"
        self.dot_lbl.configure(fg=dot_col)
        if is_work and not self.task_active:
            self.task_active = True
            self.stop_btn.pack(side="right", before=self.entry, padx=(self._sp(4), self._sp(2)), pady=self._sp(9))
        elif not is_work and self.task_active:
            self.task_active = False
            self.stop_btn.pack_forget()

    def _apply_live_state(self, on: bool, *, status_hint: str | None = None) -> None:
        self.live_on = bool(on)
        self.mic_btn.configure(
            text="● Mic ON" if self.live_on else "○ Mic OFF",
            bg="#1D4ED8" if self.live_on else "#334155",
        )
        if status_hint and not self.task_active:
            self._apply_status_badge(status_hint)
        self._wake_live_event()

    def _toggle_mic(self) -> None:
        new_on = not self.live_on
        self._apply_live_state(new_on, status_hint="Listening" if new_on else "Paused")
        self._post_net("json", {"type": "live.start" if new_on else "live.stop", "data": {}})

    def _http_base(self) -> str:
        base = self.ws_url.replace("wss://", "https://").replace("ws://", "http://")
        return base.split("/v1/")[0].rstrip("/")

    def _request_owned_backend_shutdown(self) -> bool:
        if not self.owns_backend:
            return False
        http_base = self._http_base()
        req = urllib.request.Request(
            f"{http_base}/v1/shutdown",
            data=json.dumps({"exclude_session": self.session_id}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        try:
            with _NO_PROXY_OPENER.open(req, timeout=1.2) as resp:
                return int(getattr(resp, "status", 200)) == 200
        except Exception:
            return False

    def _quit_app(self) -> None:
        self.stop_flag.set()
        self._wake_live_event()
        self._request_owned_backend_shutdown()
        self.root.destroy()

    def _show_caption(self, text: str, ttl_ms: int = 6500) -> None:
        clean = text.strip()
        if not clean:
            self._hide_caption()
            return
        self.caption_lbl.configure(text=clean)
        self.caption_win.update_idletasks()
        cw = max(180, int(getattr(self.caption_win, "winfo_reqwidth", lambda: 280)() or 280))
        ch = max(36, int(getattr(self.caption_win, "winfo_reqheight", lambda: 44)() or 44))
        cx = self.origin_x + max(16, (self.screen_w - cw) // 2)
        cy = self.origin_y + max(24, self.screen_h - ch - self._sp(136))
        self.caption_win.geometry(f"{cw}x{ch}+{cx}+{cy}")
        if callable(getattr(self.caption_win, "deiconify", None)):
            self.caption_win.deiconify()
        if self.caption_win.winfo_id():
            _try_make_x11_window_click_through(int(self.caption_win.winfo_id()))
        self._caption_expiry = time.monotonic() + max(2.0, min(20.0, ttl_ms / 1000.0))

    def _hide_caption(self) -> None:
        self._caption_expiry = 0.0
        if callable(getattr(self.caption_win, "withdraw", None)):
            self.caption_win.withdraw()

    def _move_virtual_cursor(self, px: int, py: int, verb: str = "move") -> None:
        if not self.virtual_cursor_enabled:
            return
        tx = float(max(0, min(self.screen_w - 1, int(px))))
        ty = float(max(0, min(self.screen_h - 1, int(py))))
        self._cursor_target = (tx, ty)
        badge_txt = "↖ AI ●" if verb in ("click", "double_click", "right_click", "drag") else "↖ AI"
        badge_bg = "#0EA5E9" if verb in ("click", "double_click", "right_click") else "#0284C7"
        self.cursor_lbl.configure(text=badge_txt, bg=badge_bg)
        self.cursor_win.configure(bg=badge_bg)
        self._cursor_expiry = time.monotonic() + 3.5
        if not self._cursor_visible:
            self._cursor_visible = True
            if callable(getattr(self.cursor_win, "deiconify", None)):
                self.cursor_win.deiconify()
            if self.cursor_win.winfo_id():
                _try_make_x11_window_click_through(int(self.cursor_win.winfo_id()))
        self._render_virtual_cursor_step()

    def _render_virtual_cursor_step(self) -> None:
        if not self._cursor_visible:
            return
        cx, cy = self._cursor_pos
        tx, ty = self._cursor_target
        nx = cx + (tx - cx) * 0.42
        ny = cy + (ty - cy) * 0.42
        if abs(tx - nx) < 1.0 and abs(ty - ny) < 1.0:
            nx, ny = tx, ty
        self._cursor_pos = (nx, ny)
        # Offset by (+6, +6) so the badge never covers the exact pixel under the pointer
        gx = self.origin_x + int(round(nx)) + 6
        gy = self.origin_y + int(round(ny)) + 6
        self.cursor_win.geometry(f"+{gx}+{gy}")

    def _push_settings_to_backend(self, payload: dict[str, Any], device_target: str) -> tuple[bool, str]:
        http_base = self._http_base()
        try:
            req1 = urllib.request.Request(
                f"{http_base}/v1/config",
                data=json.dumps(payload).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            _NO_PROXY_OPENER.open(req1, timeout=3.0).read()
            req2 = urllib.request.Request(
                f"{http_base}/v1/device",
                data=json.dumps({"device_target": device_target}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            _NO_PROXY_OPENER.open(req2, timeout=3.0).read()
            return True, ""
        except Exception as exc:
            err_msg = f"Saved locally, but local runtime is offline ({http_base}): {exc}"
            self.ui_queue.put(("status", "Offline"))
            self.ui_queue.put(("say", f"Saved locally — local runtime is offline ({http_base})."))
            return False, err_msg

    def _open_settings_dialog(self) -> None:
        tk = self.tk
        sp = self._sp
        http_base = self._http_base()
        cfg_data: dict[str, Any] = {}
        dev_data: dict[str, Any] = {}
        backend_reachable = False
        try:
            with _NO_PROXY_OPENER.open(f"{http_base}/v1/config", timeout=2.0) as r:
                cfg_data = json.loads(r.read())
            with _NO_PROXY_OPENER.open(f"{http_base}/v1/device", timeout=2.0) as r:
                dev_data = json.loads(r.read())
            backend_reachable = True
        except Exception:
            saved_fallback = _load_saved_linux_settings()
            cfg_data = {
                "url": saved_fallback.get("url", ""),
                "model": saved_fallback.get("model", ""),
                "llm": {"dialect": saved_fallback.get("dialect", "deepseek")},
                "asr": {"mode": saved_fallback.get("asr_mode", "local")},
            }
            dev_data = {"configured_target": saved_fallback.get("device_target", "linux")}

        win = tk.Toplevel(self.root)
        win.title("MiniSkydive Settings (Linux)")
        win.configure(bg="#111622")
        win.attributes("-topmost", True)

        def add_field(label_txt: str, initial: str, *, secret: bool = False) -> Any:
            tk.Label(win, text=label_txt, fg="#94A3B8", bg="#111622", font=("Sans", 9, "bold"), anchor="w").pack(fill="x", padx=sp(18), pady=(sp(10), sp(2)))
            ent = tk.Entry(win, bg="#1B2335", fg="#F8FAFC", insertbackground="#38BDF8", relief="flat", font=("Sans", 10), show="•" if secret else "")
            ent.pack(fill="x", padx=sp(18), ipady=sp(4))
            self._bind_entry_shortcuts(ent)
            if initial:
                ent.insert(0, initial)
            return ent

        llm_sec = cfg_data.get("llm") or {}
        asr_sec = cfg_data.get("asr") or {}
        dialect_var = tk.StringVar(value=str(llm_sec.get("dialect") or "deepseek"))
        tk.Label(win, text="Protocol / API Mode", fg="#94A3B8", bg="#111622", font=("Sans", 9, "bold"), anchor="w").pack(fill="x", padx=sp(18), pady=(sp(10), sp(2)))
        dial_row = tk.Frame(win, bg="#111622")
        dial_row.pack(fill="x", padx=sp(18))
        _known_default_urls = {
            "",
            "http://127.0.0.1:8000/v1",
            "wss://api.openai.com/v1/realtime",
            "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent",
        }
        _known_default_models = {"", "your-vision-model", "gpt-4o-realtime-preview", "gemini-2.0-flash-live-001"}
        url_e: Any = None
        mod_e: Any = None

        def _on_dialect_selected() -> None:
            if url_e is None or mod_e is None:
                return
            sel = dialect_var.get()
            cur_u = url_e.get().strip()
            cur_m = mod_e.get().strip()
            if sel == "openai_realtime":
                if cur_u in _known_default_urls:
                    url_e.delete(0, "end")
                    url_e.insert(0, "wss://api.openai.com/v1/realtime")
                if cur_m in _known_default_models:
                    mod_e.delete(0, "end")
                    mod_e.insert(0, "gpt-4o-realtime-preview")
            elif sel == "gemini_live":
                if cur_u in _known_default_urls:
                    url_e.delete(0, "end")
                    url_e.insert(0, "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")
                if cur_m in _known_default_models:
                    mod_e.delete(0, "end")
                    mod_e.insert(0, "gemini-2.0-flash-live-001")
            else:
                if cur_u in _known_default_urls:
                    url_e.delete(0, "end")
                    url_e.insert(0, "http://127.0.0.1:8000/v1")

        for lbl_d, val_d in (("HTTP VLM", "deepseek"), ("OpenAI Realtime", "openai_realtime"), ("Gemini Live", "gemini_live")):
            tk.Radiobutton(dial_row, text=lbl_d, variable=dialect_var, value=val_d, command=_on_dialect_selected, bg="#111622", fg="#F8FAFC", selectcolor="#1E293B").pack(side="left", padx=(0, sp(10)))

        url_e = add_field("API Base URL / Realtime WS URL", str(llm_sec.get("base_url") or cfg_data.get("url") or "http://127.0.0.1:8000/v1"))
        mod_e = add_field("Model ID (e.g. VLM, gpt-4o-realtime-preview, gemini-2.0-flash-live)", str(llm_sec.get("model") or cfg_data.get("model") or ""))
        key_e = add_field("API Key (leave blank to keep existing)", "", secret=True)

        asr_mode_var = tk.StringVar(value=str(asr_sec.get("mode") or "local"))
        tk.Label(win, text="Speech Recognition (ASR)", fg="#94A3B8", bg="#111622", font=("Sans", 9, "bold"), anchor="w").pack(fill="x", padx=sp(18), pady=(sp(10), sp(2)))
        asr_row = tk.Frame(win, bg="#111622")
        asr_row.pack(fill="x", padx=sp(18))
        tk.Radiobutton(asr_row, text="Local SenseVoice", variable=asr_mode_var, value="local", bg="#111622", fg="#F8FAFC", selectcolor="#1E293B").pack(side="left")
        tk.Radiobutton(asr_row, text="Remote ASR API", variable=asr_mode_var, value="http", bg="#111622", fg="#F8FAFC", selectcolor="#1E293B").pack(side="left", padx=12)
        asr_key_e = add_field("Remote ASR API Key (optional)", "", secret=True)

        tgt_var = tk.StringVar(value="android" if dev_data.get("configured_target") == "android" else "linux")
        tk.Label(win, text="Control Target & Virtual Cursor", fg="#94A3B8", bg="#111622", font=("Sans", 9, "bold"), anchor="w").pack(fill="x", padx=sp(18), pady=(sp(10), sp(2)))
        tgt_row = tk.Frame(win, bg="#111622")
        tgt_row.pack(fill="x", padx=sp(18))
        tk.Radiobutton(tgt_row, text="■ Linux Desktop", variable=tgt_var, value="linux", bg="#111622", fg="#F8FAFC", selectcolor="#1E293B").pack(side="left")
        tk.Radiobutton(tgt_row, text="◆ Android Phone (ADB)", variable=tgt_var, value="android", bg="#111622", fg="#F8FAFC", selectcolor="#1E293B").pack(side="left", padx=12)

        vcur_var = tk.StringVar(value="1" if self.virtual_cursor_enabled else "0")
        vcur_row = tk.Frame(win, bg="#111622")
        vcur_row.pack(fill="x", padx=sp(18), pady=(sp(6), 0))
        tk.Radiobutton(vcur_row, text="↖ Virtual AI Cursor ON", variable=vcur_var, value="1", bg="#111622", fg="#38BDF8", selectcolor="#1E293B").pack(side="left")
        tk.Radiobutton(vcur_row, text="Virtual Cursor OFF", variable=vcur_var, value="0", bg="#111622", fg="#94A3B8", selectcolor="#1E293B").pack(side="left", padx=12)

        cap_sec = cfg_data.get("capture") if isinstance(cfg_data.get("capture"), dict) else {}
        cap_edge_e = add_field(
            "Capture max edge (640-3840)",
            str(cap_sec.get("max_edge") if cap_sec.get("max_edge") is not None else self.max_edge),
        )
        cap_quality_e = add_field(
            "Capture JPEG quality (30-95)",
            str(cap_sec.get("jpeg_quality") if cap_sec.get("jpeg_quality") is not None else self.jpeg_quality),
        )

        status_notice_lbl = tk.Label(
            win,
            text="" if backend_reachable else f"⚠ Local runtime is offline ({http_base}). Settings will be saved locally.",
            fg="#FCA5A5",
            bg="#111622",
            font=("Sans", 8, "bold"),
            anchor="w",
            justify="left",
            wraplength=sp(460),
        )
        status_notice_lbl.pack(fill="x", padx=sp(18), pady=(sp(8), 0))

        btn_row = tk.Frame(win, bg="#111622")
        btn_row.pack(fill="x", padx=sp(18), pady=sp(14))

        def save_all() -> None:
            clean_url = _clean_ascii_field(url_e.get())
            clean_model = _clean_ascii_field(mod_e.get())
            clean_key = _clean_ascii_field(key_e.get())
            clean_asr_key = _clean_ascii_field(asr_key_e.get())
            self.virtual_cursor_enabled = vcur_var.get() == "1"
            if not self.virtual_cursor_enabled and self._cursor_visible:
                self._cursor_visible = False
                if callable(getattr(self.cursor_win, "withdraw", None)):
                    self.cursor_win.withdraw()
            cap_payload: dict[str, Any] = {}
            edge_txt = str(cap_edge_e.get()).strip()
            quality_txt = str(cap_quality_e.get()).strip()
            try:
                if edge_txt:
                    cap_payload["max_edge"] = int(edge_txt)
                if quality_txt:
                    cap_payload["jpeg_quality"] = int(quality_txt)
            except ValueError:
                status_notice_lbl.configure(text="⚠ Capture values must be integers: max edge 640-3840, JPEG quality 30-95.")
                return
            payload: dict[str, Any] = {
                "dialect": dialect_var.get(),
                "url": clean_url,
                "model": clean_model,
                "virtual_cursor": self.virtual_cursor_enabled,
                "asr": {"mode": asr_mode_var.get()},
            }
            if clean_key:
                payload["token"] = clean_key
            if clean_asr_key:
                payload["asr"]["api_key"] = clean_asr_key
            if cap_payload:
                payload["capture"] = cap_payload
            persist_rec: dict[str, Any] = {
                "dialect": dialect_var.get(),
                "url": clean_url,
                "model": clean_model,
                "asr_mode": asr_mode_var.get(),
                "device_target": tgt_var.get(),
                "virtual_cursor": self.virtual_cursor_enabled,
            }
            if clean_key:
                persist_rec["token"] = clean_key
            if clean_asr_key:
                persist_rec["asr_api_key"] = clean_asr_key
            if "max_edge" in cap_payload:
                persist_rec["capture_max_edge"] = cap_payload["max_edge"]
            if "jpeg_quality" in cap_payload:
                persist_rec["capture_jpeg_quality"] = cap_payload["jpeg_quality"]
            _save_linux_settings(persist_rec)
            ok, err_msg = self._push_settings_to_backend(payload, tgt_var.get())
            if ok:
                self._sync_runtime_config_from_backend()
                win.destroy()
            else:
                status_notice_lbl.configure(text=f"⚠ {err_msg}")

        tk.Button(btn_row, text="Open Web Mirror", command=lambda: webbrowser.open(f"{http_base}/console"), bg="#1E293B", fg="#E2E8F0", relief="flat", padx=sp(10), pady=sp(5)).pack(side="left")
        tk.Button(btn_row, text="Save & Apply", command=save_all, bg="#0284C7", fg="#FFFFFF", relief="flat", font=("Sans", 9, "bold"), padx=sp(14), pady=sp(5)).pack(side="right")
        tk.Button(btn_row, text="Close", command=win.destroy, bg="#1E293B", fg="#CBD5E1", relief="flat", padx=sp(10), pady=sp(5)).pack(side="right", padx=(0, sp(8)))

        win.update_idletasks()
        req_w = int(getattr(win, "winfo_reqwidth", lambda: 0)() or 0)
        req_h = int(getattr(win, "winfo_reqheight", lambda: 0)() or 0)
        dlg_w = min(max(400, self.screen_w - sp(40)), max(sp(540), req_w + sp(24)))
        dlg_h = min(max(400, self.screen_h - sp(40)), max(sp(480), req_h + sp(20)))
        dx = self.origin_x + max(20, (self.screen_w - dlg_w) // 2)
        dy = self.origin_y + max(20, (self.screen_h - dlg_h) // 2)
        win.geometry(f"{dlg_w}x{dlg_h}+{dx}+{dy}")
        if callable(getattr(win, "lift", None)):
            win.lift()

    def _ui_tick(self) -> None:
        now = time.monotonic()
        while True:
            try:
                kind, payload = self.ui_queue.get_nowait()
            except queue.Empty:
                break
            if kind == "status":
                self._apply_status_badge(str(payload))
            elif kind == "live_state":
                if isinstance(payload, dict):
                    self._apply_live_state(bool(payload.get("on", False)), status_hint=payload.get("status_hint"))
                else:
                    self._apply_live_state(bool(payload), status_hint="Listening" if payload else "Paused")
            elif kind == "say":
                self._show_caption(str(payload), 7000)
            elif kind == "ink":
                shape = str(payload.get("shape", "")).lower()
                if shape == "clear":
                    self._hide_caption()
                elif shape in ("caption", "label"):
                    txt = str((payload.get("params") or {}).get("text", "")).strip()
                    if txt:
                        self._show_caption(txt, int(payload.get("ttl_ms") or 7000))
            elif kind == "cursor":
                self._move_virtual_cursor(int(payload[0]), int(payload[1]), str(payload[2]))

        if self._caption_expiry > 0 and now >= self._caption_expiry:
            self._hide_caption()

        if self._cursor_visible:
            if now >= self._cursor_expiry:
                self._cursor_visible = False
                if callable(getattr(self.cursor_win, "withdraw", None)):
                    self.cursor_win.withdraw()
            else:
                self._render_virtual_cursor_step()

        if not self.stop_flag.is_set():
            self.root.after(35, self._ui_tick)

    def _hydrate_saved_settings_to_backend(self) -> None:
        saved = _load_saved_linux_settings()
        if not saved:
            return
        http_base = self._http_base()
        cfg_payload: dict[str, Any] = {}
        if saved.get("dialect"):
            cfg_payload["dialect"] = str(saved["dialect"])
        if saved.get("url"):
            cfg_payload["url"] = _clean_ascii_field(str(saved["url"]))
        if saved.get("model"):
            cfg_payload["model"] = _clean_ascii_field(str(saved["model"]))
        if saved.get("token"):
            cfg_payload["token"] = _clean_ascii_field(str(saved["token"]))
        if "virtual_cursor" in saved:
            cfg_payload["virtual_cursor"] = bool(saved["virtual_cursor"])
        asr_sec: dict[str, Any] = {}
        if saved.get("asr_mode"):
            asr_sec["mode"] = str(saved["asr_mode"])
        if saved.get("asr_api_key"):
            asr_sec["api_key"] = _clean_ascii_field(str(saved["asr_api_key"]))
        if asr_sec:
            cfg_payload["asr"] = asr_sec
        cap_sec: dict[str, Any] = {}
        if saved.get("capture_max_edge") is not None:
            cap_sec["max_edge"] = saved["capture_max_edge"]
        if saved.get("capture_jpeg_quality") is not None:
            cap_sec["jpeg_quality"] = saved["capture_jpeg_quality"]
        if cap_sec:
            cfg_payload["capture"] = cap_sec
        try:
            if cfg_payload:
                req1 = urllib.request.Request(
                    f"{http_base}/v1/config",
                    data=json.dumps(cfg_payload).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                _NO_PROXY_OPENER.open(req1, timeout=3.0).read()
            if saved.get("device_target"):
                req2 = urllib.request.Request(
                    f"{http_base}/v1/device",
                    data=json.dumps({"device_target": str(saved["device_target"])}).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                _NO_PROXY_OPENER.open(req2, timeout=3.0).read()
        except Exception:
            pass

    def _sync_runtime_config_from_backend(self) -> None:
        """Apply `/v1/config` runtime settings (`virtual_cursor`, `capture.max_edge` / `capture.jpeg_quality`)."""
        http_base = self._http_base()
        try:
            with _NO_PROXY_OPENER.open(f"{http_base}/v1/config", timeout=2.0) as r:
                cfg = json.loads(r.read())
        except Exception as exc:
            print(f"[LINUX-CONFIG] config sync skipped: {exc}", flush=True)
            return
        if not isinstance(cfg, dict):
            return
        if isinstance(cfg.get("virtual_cursor"), bool):
            self.virtual_cursor_enabled = bool(cfg["virtual_cursor"])
        cap = cfg.get("capture")
        if not isinstance(cap, dict):
            return
        try:
            if cap.get("max_edge") is not None:
                self.max_edge = max(640, min(3840, int(cap["max_edge"])))
        except (TypeError, ValueError):
            pass
        try:
            if cap.get("jpeg_quality") is not None:
                self.jpeg_quality = max(30, min(95, int(cap["jpeg_quality"])))
        except (TypeError, ValueError):
            pass

    async def _network_main(self) -> None:
        import websockets

        _ensure_loopback_no_proxy()
        self.net_loop = asyncio.get_running_loop()
        self.out_queue = asyncio.Queue()
        self._live_state_event = asyncio.Event()
        seq = 0
        t0 = time.monotonic()

        while not self.stop_flag.is_set():
            try:
                await asyncio.to_thread(self._hydrate_saved_settings_to_backend)
                await asyncio.to_thread(self._sync_runtime_config_from_backend)
                async with websockets.connect(self.ws_url, max_size=24 * 1024 * 1024) as ws:
                    self.ui_queue.put(("status", "Listening" if self.live_on else "Paused"))
                    await ws.send(
                        json.dumps(
                            {
                                "type": "session.create",
                                "id": "linux_init",
                                "ts": 0.0,
                                "data": {
                                    "client": "MiniSkydive-Linux/0.1",
                                    "mode": "drive",
                                    "modes": ["drive", "dry-run"],
                                    "drive_consent": True,
                                    "live": bool(self.live_on),
                                    "capabilities": ["fresh_frame", "virtual_cursor"],
                                    "displays": [
                                        {
                                            "id": 1,
                                            "width_pt": self.screen_w,
                                            "height_pt": self.screen_h,
                                            "scale": 1.0,
                                            "origin": [self.origin_x, self.origin_y],
                                        }
                                    ],
                                },
                            }
                        )
                    )
                    if self.live_on:
                        await ws.send(json.dumps({"type": "live.start", "id": "linux_live", "ts": 0.0, "data": {}}))
                    else:
                        await ws.send(json.dumps({"type": "live.stop", "id": "linux_live_stop", "ts": 0.0, "data": {}}))

                    latest_sent_frame: dict[str, ScreenFrame | None] = {"frame": None}

                    async def sender_loop() -> None:
                        assert self.out_queue is not None
                        while not self.stop_flag.is_set():
                            kind, payload = await self.out_queue.get()
                            if kind == "json":
                                await ws.send(json.dumps(payload))
                            elif kind == "bytes":
                                await ws.send(payload)

                    async def screen_loop() -> None:
                        nonlocal seq
                        prev_gray: np.ndarray | None = None
                        last_emit = 0.0
                        while not self.stop_flag.is_set():
                            if not self.live_on and latest_sent_frame["frame"] is not None:
                                prev_gray = None
                                assert self._live_state_event is not None
                                self._live_state_event.clear()
                                if not self.live_on and not self.stop_flag.is_set():
                                    try:
                                        await asyncio.wait_for(self._live_state_event.wait(), timeout=0.5)
                                    except TimeoutError:
                                        pass
                                continue
                            await asyncio.sleep(0.26)
                            try:
                                frame = await asyncio.to_thread(
                                    capture_linux_screen,
                                    max_edge=self.max_edge,
                                    jpeg_quality=self.jpeg_quality,
                                    seq=seq + 1,
                                )
                            except Exception:
                                continue
                            with Image.open(io.BytesIO(frame.jpeg_bytes)) as im:
                                gray = np.asarray(im.convert("L").resize((64, 36)), dtype=np.int16)
                            now = time.monotonic()
                            if not self.live_on:
                                ratio = 0.0
                            else:
                                ratio = _compute_masked_screen_diff(prev_gray, gray)
                                if prev_gray is not None and ratio < 0.005 and (now - last_emit) < 2.0:
                                    continue
                            prev_gray = gray
                            last_emit = now
                            seq += 1
                            latest_sent_frame["frame"] = frame
                            await ws.send(MEDIA_HEADER.pack(1, now - t0, seq) + frame.jpeg_bytes)
                            await ws.send(
                                json.dumps(
                                    {
                                        "type": "media.frame.meta",
                                        "data": {
                                            "seq": seq,
                                            "display": 1,
                                            "width": frame.width,
                                            "height": frame.height,
                                            "change_ratio": round(ratio, 4),
                                        },
                                    }
                                )
                            )

                    async def mic_loop() -> None:
                        try:
                            import sounddevice as sd
                        except ImportError:
                            return
                        loop = asyncio.get_running_loop()
                        aud_seq = 0
                        candidate_rates: list[int] = [24000]
                        try:
                            dev_info = sd.query_devices(kind="input")
                            if isinstance(dev_info, dict) and dev_info.get("default_samplerate"):
                                dr = int(round(float(dev_info["default_samplerate"])))
                                if dr > 0 and dr not in candidate_rates:
                                    candidate_rates.append(dr)
                        except Exception:
                            pass
                        for r_fb in (48000, 44100, 16000):
                            if r_fb not in candidate_rates:
                                candidate_rates.append(r_fb)

                        warned = False
                        while not self.stop_flag.is_set():
                            if not self.live_on:
                                assert self._live_state_event is not None
                                self._live_state_event.clear()
                                if not self.live_on and not self.stop_flag.is_set():
                                    try:
                                        await asyncio.wait_for(self._live_state_event.wait(), timeout=0.5)
                                    except TimeoutError:
                                        pass
                                continue

                            audio_q: asyncio.Queue[bytes] = asyncio.Queue(maxsize=48)

                            def cb(indata: Any, _frames: int, _time_info: Any, _status: Any) -> None:
                                if self.live_on and not self.stop_flag.is_set():
                                    try:
                                        loop.call_soon_threadsafe(audio_q.put_nowait, bytes(indata))
                                    except Exception:
                                        pass

                            opened_rate: int | None = None
                            last_exc: Exception | None = None
                            for rate_try in candidate_rates:
                                if not self.live_on or self.stop_flag.is_set():
                                    break
                                try:
                                    blk = max(256, int(round(rate_try * 0.04)))
                                    with sd.RawInputStream(samplerate=rate_try, blocksize=blk, channels=1, dtype="int16", callback=cb):
                                        opened_rate = rate_try
                                        warned = False
                                        while self.live_on and not self.stop_flag.is_set():
                                            try:
                                                pcm = await asyncio.wait_for(audio_q.get(), timeout=0.12)
                                            except TimeoutError:
                                                continue
                                            if not self.live_on:
                                                break
                                            if opened_rate != 24000:
                                                pcm = resample_pcm16(pcm, opened_rate, 24000)
                                            aud_seq += 1
                                            await ws.send(MEDIA_HEADER.pack(2, time.monotonic() - t0, aud_seq) + pcm)
                                    break
                                except asyncio.CancelledError:
                                    raise
                                except Exception as exc:
                                    last_exc = exc
                            if opened_rate is None and self.live_on and not self.stop_flag.is_set():
                                if not warned:
                                    warned = True
                                    print(f"[LINUX-AUDIO] Microphone stream unavailable: {last_exc}", flush=True)
                                await asyncio.sleep(2.0)

                    tasks = [
                        asyncio.create_task(sender_loop()),
                        asyncio.create_task(screen_loop()),
                        asyncio.create_task(mic_loop()),
                    ]
                    try:
                        async for raw in ws:
                            if not isinstance(raw, str):
                                continue
                            msg = json.loads(raw)
                            etype = msg.get("type", "")
                            d = msg.get("data") or {}
                            if etype == "session.created":
                                self.session_id = str(d.get("session") or "")
                            elif etype == "live.state":
                                on_val = bool(d.get("on", False))
                                self.live_on = on_val
                                if self._live_state_event is not None:
                                    self._live_state_event.set()
                                self.ui_queue.put(("live_state", {"on": on_val, "status_hint": "Listening" if on_val else "Paused"}))
                            elif etype == "computer.label.updated":
                                lbl = d.get("detail") or d.get("label") or ("Listening" if self.live_on else "Paused")
                                if not self.live_on and str(lbl).lower() in ("idle", "listening"):
                                    lbl = "Paused"
                                self.ui_queue.put(("status", lbl))
                            elif etype == "live.activity":
                                if d.get("active"):
                                    self.ui_queue.put(("status", "Hearing"))
                            elif etype == "live.transcript":
                                t_txt = str(d.get("text") or "").strip()
                                if t_txt:
                                    self.ui_queue.put(("say", f"🎙 {t_txt}"))
                            elif etype == "ink.draw":
                                self.ui_queue.put(("ink", d))
                            elif etype == "say":
                                self.ui_queue.put(("say", d.get("text", "")))
                            elif etype == "cursor.move":
                                nx_val = d.get("nx")
                                ny_val = d.get("ny")
                                if isinstance(nx_val, (int, float)) and isinstance(ny_val, (int, float)):
                                    cx = int(float(nx_val) * self.screen_w)
                                    cy = int(float(ny_val) * self.screen_h)
                                    self.ui_queue.put(("cursor", (cx, cy, str(d.get("verb") or "move"))))
                            elif etype == "error":
                                err_msg = str(d.get("message") or "").strip()
                                if err_msg:
                                    self.ui_queue.put(("say", err_msg[:180]))
                            elif etype == "media.frame.request":
                                req_id = d.get("request_id", "")
                                try:
                                    seq += 1
                                    fresh = await asyncio.to_thread(
                                        capture_linux_screen,
                                        max_edge=self.max_edge,
                                        jpeg_quality=self.jpeg_quality,
                                        seq=seq,
                                    )
                                    latest_sent_frame["frame"] = fresh
                                    await ws.send(MEDIA_HEADER.pack(1, time.monotonic() - t0, seq) + fresh.jpeg_bytes)
                                    await ws.send(
                                        json.dumps(
                                            {"type": "media.frame.result", "data": {"request_id": req_id, "ok": True, "seq": seq}}
                                        )
                                    )
                                except Exception:
                                    await ws.send(
                                        json.dumps({"type": "media.frame.result", "data": {"request_id": req_id, "ok": False}})
                                    )
                            elif etype == "computer.commands":
                                results = []
                                for item in d.get("cmds") or []:
                                    cid = item.get("cmd_id", "")
                                    line = str(item.get("line", ""))
                                    wire_norm = line.strip()
                                    if wire_norm.startswith("double "):
                                        wire_norm = "double_click " + wire_norm[7:]
                                    elif wire_norm.startswith("click ") and wire_norm.endswith(" right"):
                                        wire_norm = "right_click " + wire_norm[6:-6].strip()
                                    parsed = parse_action_line(wire_norm)
                                    ok, err = True, None
                                    t_exec0 = time.perf_counter()
                                    if parsed is not None:
                                        tgt = item.get("target")
                                        f_ref = latest_sent_frame["frame"]
                                        if tgt and f_ref and f_ref.width > 0:
                                            rx = int(float(tgt.get("x", 0)) / f_ref.width * self.screen_w)
                                            ry = int(float(tgt.get("y", 0)) / f_ref.height * self.screen_h)
                                            self.ui_queue.put(("cursor", (rx, ry, parsed.verb)))
                                        res = await self.executor.execute(parsed, latest_sent_frame["frame"])
                                        ok, err = res.ok, res.error
                                    exec_ms = round((time.perf_counter() - t_exec0) * 1000.0, 1)
                                    results.append({"cmd_id": cid, "ok": ok, "error": err, "exec_ms": exec_ms, "at": time.time()})
                                await ws.send(json.dumps({"type": "computer.command.results", "data": {"results": results}}))
                    finally:
                        for t in tasks:
                            t.cancel()
                        await asyncio.gather(*tasks, return_exceptions=True)
            except Exception:
                self.ui_queue.put(("status", "Offline"))
                await asyncio.sleep(1.5)

    def run(self) -> None:
        net_thread = threading.Thread(target=lambda: asyncio.run(self._network_main()), daemon=True)
        net_thread.start()
        self.root.after(35, self._ui_tick)
        self.root.mainloop()
        self.stop_flag.set()


class _HeadlessLinuxTkStub:
    """Minimal UI stub when `python3-tk` is absent on headless Linux servers (falls back to Web Console)."""

    class _Widget:
        def __init__(self, *_a: Any, **_kw: Any) -> None:
            self._text = str(_kw.get("text", ""))
            self.config_kwargs: dict[str, Any] = dict(_kw)

        def pack(self, *_a: Any, **_kw: Any) -> None: pass
        def pack_forget(self) -> None: pass
        def bind(self, *_a: Any, **_kw: Any) -> None: pass
        def configure(self, **_kw: Any) -> None:
            self.config_kwargs.update(_kw)
            if "text" in _kw:
                self._text = str(_kw["text"])
        def title(self, *_a: Any) -> None: pass
        def overrideredirect(self, *_a: Any) -> None: pass
        def attributes(self, *_a: Any) -> None: pass
        def geometry(self, g: str = "") -> None:
            self.config_kwargs["geometry"] = g
        def update_idletasks(self) -> None: pass
        def withdraw(self) -> None:
            self.config_kwargs["visible"] = False
        def deiconify(self) -> None:
            self.config_kwargs["visible"] = True
        def winfo_id(self) -> int: return 0
        def winfo_x(self) -> int: return 0
        def winfo_y(self) -> int: return 0
        def insert(self, *_a: Any) -> None:
            if len(_a) >= 2:
                self._text = str(_a[1])
        def get(self) -> str: return self._text
        def delete(self, *_a: Any) -> None: self._text = ""

    class StringVar:
        def __init__(self, value: str = "") -> None: self._v = value
        def get(self) -> str: return self._v
        def set(self, v: str) -> None: self._v = v

    class Tk(_Widget):
        def __init__(self) -> None:
            super().__init__()
            self._stopped = False

        def after(self, ms: int, fn: Any) -> None:
            if not self._stopped:
                t = threading.Timer(ms / 1000.0, fn)
                t.daemon = True
                t.start()

        def mainloop(self) -> None:
            while not self._stopped:
                time.sleep(0.2)

        def destroy(self) -> None:
            self._stopped = True

    Toplevel = Frame = Label = Entry = Button = Radiobutton = Canvas = _Widget


def _load_tk_or_fallback(http_console_url: str) -> Any:
    try:
        import tkinter as tk

        return tk, False
    except Exception as exc:
        print(f"[LINUX-UI] tkinter unavailable ({exc}); opening Web Console at {http_console_url}", flush=True)
        try:
            webbrowser.open(http_console_url)
        except Exception:
            pass
        return _HeadlessLinuxTkStub, True


def main() -> None:
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            try:
                stream.reconfigure(encoding="utf-8", errors="replace")
            except Exception:
                pass
    ap = argparse.ArgumentParser(description="MiniSkydive Native Linux Companion")
    ap.add_argument("--url", default="ws://127.0.0.1:8790/v1/session")
    ap.add_argument("--max-edge", type=int, default=1280)
    ap.add_argument("--owns-backend", action="store_true")
    ap.add_argument("--no-virtual-cursor", action="store_true")
    args = ap.parse_args()
    http_console = args.url.replace("wss://", "https://").replace("ws://", "http://").split("/v1/")[0] + "/console"
    tk_mod, _ = _load_tk_or_fallback(http_console)
    MiniSkydiveLinuxClient(
        args.url,
        max_edge=args.max_edge,
        tk_module=tk_mod,
        owns_backend=bool(args.owns_backend),
        virtual_cursor=not bool(args.no_virtual_cursor),
    ).run()


if __name__ == "__main__":
    main()
