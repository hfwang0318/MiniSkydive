"""MiniSkydive's Windows companion, matching the SwiftUI floating bar and grouped forms."""
from __future__ import annotations

import ctypes
import json
import math
import sys
import threading
import time
import unicodedata
import urllib.request
import webbrowser
from typing import Any

from PIL import Image

if __package__:
    from . import ui_glass, ui_theme as theme
    from .ui_i18n import resolve_language, status_label_text, tr
else:
    import ui_glass
    import ui_theme as theme
    from ui_i18n import resolve_language, status_label_text, tr

from skydive_agent.actions.windows_executor import is_windows_admin_or_high_integrity, relaunch_windows_as_admin

KEY_COLOR = "#010203"
DIALECTS = {
    "deepseek": ("", ""),
    "openai_realtime": ("wss://api.openai.com/v1/realtime", "gpt-4o-realtime-preview"),
    "gemini_live": ("wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent", "gemini-2.0-flash-live-001"),
}


def _photo(image: Image.Image, *, keyed: bool = False) -> Any:
    # Import only on the desktop. The headless client does not require Tcl/Tk.
    from PIL import ImageTk

    if keyed:
        flat = Image.new("RGB", image.size, KEY_COLOR)
        flat.paste(image, mask=image.getchannel("A").point(lambda a: 255 if a >= 128 else 0))
        image = flat
    return ImageTk.PhotoImage(image)


def _set_image(widget: Any, image: Image.Image, *, keyed: bool = False) -> None:
    widget.photo = _photo(image, keyed=keyed)
    widget.configure(image=widget.photo)


def _bind_click(widget: Any, command: Any) -> None:
    widget.configure(cursor="hand2", takefocus=True)
    widget.bind("<ButtonRelease-1>", lambda e: command() if 0 <= e.x < widget.winfo_width()
                and 0 <= e.y < widget.winfo_height() else None)
    for seq in ("<Return>", "<space>"):
        widget.bind(seq, lambda _e: command())


class _Spring:
    """Damped motion with a time-based step so a slow Tk tick cannot overshoot wildly."""
    def __init__(self, start=0.):
        self.value = self.target = start
        self.speed = 0.

    def advance(self, dt):
        if self.value == self.target and not self.speed:
            return False
        decay = math.exp(-19 * dt)
        sin, cos = math.sin(17 * dt), math.cos(17 * dt)
        x = self.value - self.target
        y = (self.speed + 19 * x) / 17
        self.value = self.target + decay * (x * cos + y * sin)
        self.speed = decay * (self.speed * cos - (17 * x + 19 * y) * sin)
        if abs(self.value - self.target) + abs(self.speed) * .04 < .002:
            self.value, self.speed = self.target, 0.
        return True


class RichWindowsUIMixin:
    safe_ui = False
    _plain_bar = False

    def _palette(self) -> dict[str, str]:
        self._appearance = theme.resolve_theme(self.theme_pref)
        # Keep a white center over dark desktops, with refraction at the perimeter.
        light = self._appearance == "light"
        self._bar_opacity = .92 if light else .65
        self._window_opacity = .96 if light else .84
        return theme.PALETTES[self._appearance]

    @property
    def _clear_glass(self):
        return not self.safe_ui and self.theme_pref == "glass"

    def _lang(self) -> str:
        return resolve_language(self.ui_language_pref)

    def _t(self, key: str, **fmt: Any) -> str:
        return tr(self._lang(), key, **fmt)

    def _font(self, px: float = 13, *, bold: bool = False, mono: bool = False, text: str = "") -> tuple:
        if self._korean_face and theme.has_hangul(text):
            face = self._korean_face
        elif mono:
            face = "Cascadia Mono"
        elif self._lang() == "zh-CN":
            face = self._chinese_medium if self._clear_glass and not bold else self._chinese_face
        else:
            face = "Segoe UI Semibold" if bold else "Segoe UI"
            bold = False
        return face, -self._sp(px), "bold" if bold else "normal"

    def _type(self, text, size, color, *, bold=False, mono=False):
        return theme.typography(text, self._sp(size), color, bold=bold, mono=mono, appearance=self._appearance)

    def _label(self, parent, text="", size=13, *, color="fg", bold=False, mono=False, **kw):
        text = unicodedata.normalize("NFC", text)
        label = self.tk.Label(parent, text=text, font=self._font(size, bold=bold, mono=mono, text=text),
                             bg=parent["bg"], fg=self.p.get(color, color), bd=0, padx=0, pady=0,
                             highlightthickness=0, **kw)
        if text and len(text) <= 96 and "compound" not in kw and "\n" not in text:
            title = self._type(text, size, label["fg"], bold=bold, mono=mono)
            if title.width <= kw.get("wraplength", title.width):
                _set_image(label, title)
        return label

    def _frame(self, parent, **kw):
        return self.tk.Frame(parent, bg=parent["bg"], **kw)

    def _rule(self, parent, pad=0):
        self.tk.Frame(parent, bg=self.p["line"], height=1).pack(fill="x", padx=pad)

    def _panel(self, parent, radius=15, *, surface="card_bg", edge=None, inset=14, top=4):
        """The content sets the height. Only redraw the rounded background when resized."""
        sp, p = self._sp, self.p
        if parent["bg"] == KEY_COLOR:
            caption = surface == "caption_bg"
            opacity = self._bar_opacity if self._appearance == "light" else (.77 if caption else .71)
            fill = p[surface] if radius >= 15 else None
            if not hasattr(parent, "glass_surface"):
                ui_glass.attach(parent, sp(radius), sp(22), opacity, exclude=caption,
                                fill=fill, clear=self._clear_glass)
            else:
                ui_glass.tint(parent, fill, clear=self._clear_glass, opacity=opacity)
        frame = self._frame(parent)
        frame.pack(fill="x")
        backing = self._label(frame)
        backing.place(relwidth=1, relheight=1)
        content = self.tk.Frame(frame, bg=p[surface])
        content.pack(fill="x", padx=sp(inset), pady=sp(top))

        def paint(e):
            if e.width <= 1 or e.height <= 1:
                return
            # A history may be thousands of pixels high. Stretch only the flat middle strip.
            height = min(e.height, sp(2 * radius + 4))
            floating = frame["bg"] == KEY_COLOR
            if floating:
                image = theme.glass(e.width, height, sp(radius), p[surface],
                                    scale=self.dpi_scale, tint=edge)
            else:
                image = theme.rounded(e.width, height, sp(radius), p[surface], background=frame["bg"])
            if height < e.height:
                middle = height // 2
                expanded = Image.new("RGBA", (e.width, e.height))
                expanded.paste(image.crop((0, 0, e.width, middle)))
                expanded.paste(image.crop((0, middle, e.width, middle + 1)).resize(
                    (e.width, e.height - height), Image.Resampling.NEAREST), (0, middle))
                expanded.paste(image.crop((0, middle, e.width, height)), (0, e.height - height + middle))
                image = expanded
            _set_image(backing, image, keyed=frame["bg"] == KEY_COLOR)

        frame.bind("<Configure>", paint)
        return content

    def _button(self, parent, text, command, *, kind="secondary", size=12, icon=None):
        p, sp = self.p, self._sp
        primary = kind == "primary"
        text_only = kind in ("link", "danger", "quiet")
        fg = {"link": p["action"], "danger": p["rose"], "quiet": p["secondary"],
              "primary": "#FFFFFF"}.get(kind, p["fg"])
        btn = self._label(parent, text, size, color=fg, bold=primary, compound="center")
        _bind_click(btn, command)
        h = sp(28 if not text_only else 23)
        title = self._type(text, size, fg, bold=primary) if text else None
        w = (title.width if title else 0) + sp(24 if not text_only else 10)
        btn.configure(compound="none")
        if icon:
            w = h
        normal = p["blue"] if primary else (parent["bg"] if text_only else p["selected"])

        def redraw(active=False):
            fill = theme.blend_hex("#FFFFFF" if primary else p["fg"], normal, .1) if active else normal
            if text_only and not active:
                bg = Image.new("RGBA", (w, h), parent["bg"])
            else:
                bg = theme.rounded(w, h, h // 2, fill, background=parent["bg"])
            if icon:
                glyph = theme.render_icon(icon, sp(17), fg)
                bg.alpha_composite(glyph, ((w - glyph.width) // 2, (h - glyph.height) // 2))
            if title:
                bg.alpha_composite(title, ((w - title.width) // 2, (h - title.height) // 2))
            _set_image(btn, bg)

        for seq in ("<Enter>", "<FocusIn>"):
            btn.bind(seq, lambda e: redraw(True))
        for seq in ("<Leave>", "<FocusOut>"):
            btn.bind(seq, lambda e: redraw())
        redraw()
        return btn

    def _segmented(self, parent, options, value, command):
        """Use native text over the rounded selection, with keyboard navigation."""
        p, sp = self.p, self._sp
        h = sp(27)
        selected = [i for i, (val, _) in enumerate(options) if val == value]
        current = selected[0] if selected else 0
        box = self._frame(parent, height=h, takefocus=True)
        backing = self._label(box)
        labels = [self._label(box, text, 12, bold=i == current, color="fg" if i == current else "secondary")
                  for i, (_, text) in enumerate(options)]
        # Reserve the emphasized width so switching a segment does not move its neighbors.
        widths = [max(lbl.winfo_reqwidth(), self._type(text, 12, p["fg"], bold=True).width) + sp(20)
                  for lbl, (_, text) in zip(labels, options)]
        w = sum(widths) + sp(4)
        box.configure(width=w)
        backing.place(x=0, y=0, width=w, height=h)
        image = theme.rounded(w, h, h // 2, p["control"], background=parent["bg"])
        x = sp(2)
        for i, ((val, _), label, width) in enumerate(zip(options, labels, widths)):
            if i == current:
                button = theme.rounded(width, h - 2 * sp(2), (h - 2 * sp(2)) // 2, p["selected"])
                image.alpha_composite(button, (x, sp(2)))
            label.configure(bg=p["selected"] if i == current else p["control"], cursor="hand2")
            label.place(x=x + sp(8), y=h // 2, anchor="w", width=width - 2 * sp(8), height=h - 2 * sp(5))
            label.bind("<Button-1>", lambda _e, v=val: command(v) if v != value else None)
            x += width
        def pick(e):
            right = sp(2)
            for i, width in enumerate(widths):
                right += width
                if e.x < right:
                    if i != current:
                        command(options[i][0])
                    break

        backing.configure(cursor="hand2")
        backing.bind("<Button-1>", pick)
        _set_image(backing, image)
        box.bind("<Left>", lambda _e: command(options[(current - 1) % len(options)][0]))
        box.bind("<Right>", lambda _e: command(options[(current + 1) % len(options)][0]))
        box.pack(side="right")
        return box

    def _switch(self, parent, attr):
        sp, p = self._sp, self.p
        switch = self._label(parent)

        def draw():
            _set_image(switch, theme.render_switch(sp(39), sp(23), is_on=getattr(self, attr),
                       accent_hex=p["green"], off_hex=p["switch_off"], bg_hex=parent["bg"]))

        def toggle():
            value = not getattr(self, attr)
            setattr(self, attr, value)
            if attr == "virtual_cursor_enabled":
                if not value:
                    self._clear_virtual_cursor()
                self._save_settings_fn({"virtual_cursor": value})
                self._post_config({"virtual_cursor": value})
            elif attr == "tts_enabled":
                if not value and hasattr(self, "tts_player"):
                    self.tts_player.stop()
                    self._post_net("json", {"type": "tts.state", "data": {"speaking": False}})
                if hasattr(self, "_apply_tts_btn_style"):
                    self._apply_tts_btn_style()
                self._save_settings_fn({"tts_enabled": value})
                self._post_config({"tts": {"enabled": value}})
            else:
                self._save_settings_fn({attr: value})
                self._clear_rich_caption()
            draw()

        draw()
        _bind_click(switch, toggle)
        switch.pack(side="right")

    def _status_visual(self, raw_status: str) -> tuple[str, str, bool, bool]:
        p = self.p
        low = raw_status.lower().strip()
        if low in ("connecting", "reconnecting", "offline"):
            return self._t("st_" + low), p["amber" if low == "connecting" else "rose"], False, False
        busy = getattr(self, "_backend_working", False) or any(t["state"] == "active" for t in self.tasks_history)
        if low in ("idle", "listening", "paused", "live") and busy:
            low = "working"
        if not self.live_on and low in ("idle", "live", "listening", "paused"):
            low = "paused"
        mic = getattr(self, "microphone", None)
        if mic and self.live_on and low in ("idle", "live", "listening", "hearing") and not busy:
            if mic.busy or mic.muted or mic.status == "mic_retry":
                key = "mic_local" if mic.busy else "mic_off" if mic.muted else "mic_wait"
                return self._t(key), p["amber"], False, False
        text = status_label_text(self._lang(), low)
        if low == "paused":
            return text, p["secondary"], False, False
        if low == "hearing":
            return text, p["cyan_text"], busy, True
        for tokens, color in ((("plan", "think"), "action"), (("search", "recall", "action", "working"), "cyan_text"),
                              (("tool", "bash"), "amber")):
            if any(token in low for token in tokens):
                return text, p[color], True, self.live_on
        return text, p["cyan_text" if busy else "emerald"], busy, self.live_on

    def _hwnd_of(self, win):
        return ui_glass.hwnd_of(win) if sys.platform == "win32" else win.winfo_id()

    def _work_area(self):
        if sys.platform == "win32":
            from ctypes.wintypes import RECT
            rect = RECT()
            if ui_glass.user32().SystemParametersInfoW(48, 0, ctypes.byref(rect), 0):
                return rect.left, rect.top, rect.right, rect.bottom
        return 0, 0, self.screen_w, self.screen_h

    def _use_plain_bar(self):
        self._plain_bar = True
        self.root.attributes("-alpha", 1.0)
        if sys.platform == "win32" and not self.safe_ui:
            self.root.wm_attributes("-transparentcolor", "")
        self.root.configure(bg=self.p["bar_bg"])
        self.bar_canvas.configure(bg=self.p["bar_bg"])
        if self._last_bar is not None:
            self._last_bar = None
            self.root.after_idle(self._redraw_rich_bar)

    def _build_rich_floating_bar(self):
        from tkinter import font
        tk, sp, root = self.tk, self._sp, self.root
        families = font.families(root)
        self._chinese_face = "Noto Sans SC" if "Noto Sans SC" in families else "Microsoft YaHei UI"
        self._chinese_medium = "Noto Sans SC Medium" if "Noto Sans SC Medium" in families else self._chinese_face
        self.p = self._palette()
        self._drawer_win = self._reply_win = self._settings_win = self._history_win = None
        self._active_drawer = self._caption_win = self._tip = self._tip_timer = None
        self._form = None
        self._last_wave = 0
        self._last_bar = None
        self._dragging = False
        self._reachable = False
        self._area = self._work_area()
        left, top, right, bottom = self._area
        self._bar_w, self._bar_h = min(sp(560), right - left - sp(16)), sp(52)
        self._bar_xy = ((right + left - self._bar_w) // 2, bottom - self._bar_h - sp(24))
        background = self.p["bar_bg"] if self.safe_ui else KEY_COLOR
        root.configure(bg=background)
        if sys.platform == "win32" and not self.safe_ui:
            root.wm_attributes("-transparentcolor", KEY_COLOR)
        root.geometry(f"{self._bar_w}x{self._bar_h}+{self._bar_xy[0]}+{self._bar_xy[1]}")
        self.bar_canvas = tk.Canvas(root, highlightthickness=0, bd=0, bg=background)
        ui_glass.attach(root, self._bar_h / 2, sp(24), self._bar_opacity,
                        exclude=True, fill=self.p["bar_bg"], clear=self._clear_glass,
                        native=not self.safe_ui, on_fallback=self._use_plain_bar)
        self.bar_canvas.pack(fill="both", expand=True)
        self.bar_canvas.bind("<ButtonPress-1>", self._on_drag_start)
        self.bar_canvas.bind("<B1-Motion>", self._on_drag_move)
        self._draft = tk.StringVar(master=root)
        self.entry = tk.Entry(root, textvariable=self._draft, relief="flat", highlightthickness=0,
                              bd=0, font=self._font(15))
        self._placeholder = self._label(root, size=15, anchor="w")
        self._placeholder.configure(cursor="xterm")
        self._placeholder.bind("<Button-1>", lambda _e: self.entry.focus_force())
        self.entry.bind("<Return>", self._rich_submit_entry)
        self.entry.bind("<FocusIn>", lambda _e: self._redraw_rich_bar())
        self.entry.bind("<FocusOut>", lambda _e: self._redraw_rich_bar())
        self._draft.trace_add("write", lambda *_: self._redraw_rich_bar())
        self._glint_timer = None
        self._motion = not self.safe_ui and ui_glass.motion_enabled()
        self._glint_x, self._glint_y, self._glint_power = _Spring(.5), _Spring(), _Spring()
        self._tool_x, self._tool_size = _Spring(), _Spring()
        self._hover_tool = None
        root.bind("<Destroy>", self._cancel_animation, add="+")
        root.bind("<Motion>", self._move_reflection, add="+")
        root.bind("<Leave>", self._move_reflection, add="+")
        root.bind("<Escape>", lambda _e: self._on_stop_clicked())
        root.bind("<Control-space>", lambda _e: self._toggle_mic())
        root.bind("<Control-comma>", lambda _e: self._open_settings_dialog())
        self._tools = {}
        for name, icon, action in (
            ("ink", "pen", lambda: self._toggle_drawer("ink")),
            ("api", "key", lambda: self._toggle_drawer("api")),
            ("activity", "list", lambda: self._toggle_drawer("activity")),
            ("settings", "gear", self._open_settings_dialog),
        ):
            label = self._label(root)
            _bind_click(label, action)
            label.bind("<Enter>", lambda _e, n=name: self._tool_hover(n, True))
            label.bind("<Leave>", lambda _e, n=name: self._tool_hover(n, False))
            label.bind("<FocusIn>", lambda _e: self._aim_tools())
            label.bind("<FocusOut>", lambda _e: self._aim_tools())
            self._tools[name] = (label, icon)
        self._action = self._label(root, size=12, color="#FFFFFF", bold=True, compound="center")
        _bind_click(self._action, lambda: self._rich_submit_entry() if self._draft.get().strip()
                    else self._on_stop_clicked())
        self._mic = tk.Canvas(root, highlightthickness=0, bd=0)
        _bind_click(self._mic, self._toggle_mic)
        self._mic.bind("<ButtonPress-1>", self._on_drag_start)
        self._mic.bind("<B1-Motion>", self._on_drag_move)
        self._mic.bind("<ButtonRelease-1>", lambda e: self._toggle_mic() if not self._dragging else None)
        self._mic.bind("<FocusIn>", lambda _e: self._redraw_rich_bar())
        self._mic.bind("<FocusOut>", lambda _e: self._redraw_rich_bar())
        self._redraw_rich_bar()

    def _aim_tools(self):
        focused = self.root.focus_get()
        keyboard = next((name for name, (label, _) in self._tools.items() if label == focused), None)
        selected = self._hover_tool or keyboard or self._active_drawer
        self._tool_size.target = float(bool(selected))
        if selected:
            self._tool_x.target = list(self._tools).index(selected)
            if self._tool_size.value == 0:
                self._tool_x.value = self._tool_x.target
        self._animate_glass()

    def _paint_tools(self):
        # Share one moving lens between adjacent Tk hit targets. Keep the icons
        # stationary as the selection stretches in the direction of travel.
        sp, p = self._sp, self.p
        step, h = sp(32), sp(32)
        strip = self._bar_material.crop((self._tool_left, (self._bar_h - h) // 2,
                                         self._tool_left + len(self._tools) * step, (self._bar_h - h) // 2 + h))
        size = max(0., self._tool_size.value)
        if size > .01:
            speed = self._tool_x.speed
            stretch = min(.42, abs(speed) * .023)
            height = max(2, round(sp(29) * (.68 + .32 * size - stretch * .25)))
            width = max(2, round(height * (1 + stretch)))
            center = (.5 + self._tool_x.value - speed * .004) * step
            fill = theme.blend_hex(p["action"] if self._active_drawer else p["fg"],
                                   p["bar_bg"], (.24 if self._active_drawer else .14) * size)
            bubble = theme.rounded(width, height, height // 2, fill)
            strip.alpha_composite(bubble, (round(center - width/2), (h - height) // 2))
        for i, (name, (label, icon)) in enumerate(self._tools.items()):
            color = p["fg" if name == self._hover_tool else "secondary"]
            if name == self._active_drawer:
                color = p["action"]
            if getattr(label, "glyph_color", None) != color:
                label.glyph_color = color
                label.glyph = theme.render_icon(icon, sp(17), color)
            piece = strip.crop((i * step, 0, (i + 1) * step, h))
            piece.alpha_composite(label.glyph, ((step - label.glyph.width) // 2, (h - label.glyph.height) // 2))
            _set_image(label, piece)

    def _tool_hover(self, name, hover):
        self._hover_tool = name if hover else None
        self._aim_tools()
        if self._tip_timer:
            self.root.after_cancel(self._tip_timer)
            self._tip_timer = None
        if self._tip:
            self._tip.destroy()
            self._tip = None

        def show_tip():
            self._tip_timer = None
            label = self._tools[name][0]
            win = self._tip = self._floating_window()
            inner = self._panel(win, radius=7, inset=9, top=5)
            self._label(inner, self._t("tip_" + name), 12).pack()
            win.update_idletasks()
            x = min(self._area[2] - win.winfo_reqwidth(), label.winfo_rootx()
                    + (label.winfo_width() - win.winfo_reqwidth()) // 2)
            y = self._bar_xy[1] - win.winfo_reqheight() - self._sp(4)
            win.geometry(f"+{max(0, x)}+{max(0, y)}")
            win.deiconify()

        if hover and not self._active_drawer:
            self._tip_timer = self.root.after(520, show_tip)

    def _redraw_rich_bar(self):
        sp, p, w, h = self._sp, self.p, self._bar_w, self._bar_h
        text, accent, busy, wave = self._status_visual(self.status_label)
        focused = self.root.focus_get() == self.entry
        filled = bool(self._draft.get().strip())
        self.task_active = busy
        key = (text, accent, busy, wave, focused, filled, bool(self._draft.get()), self._lang(),
               self.live_on, self._active_drawer, self.root.focus_get() == self._mic, p["bar_bg"])
        entry_font = self._font(15, text=self._draft.get())
        if getattr(self, "_last_entry_font", None) != entry_font:
            self.entry.configure(font=entry_font)
            self._last_entry_font = entry_font
        if key == self._last_bar:
            return
        self._last_bar = key
        mic_focused = self.root.focus_get() == self._mic
        hot = focused or self.status_label.lower() == "hearing"
        canvas = self.bar_canvas
        if not self._plain_bar:
            ui_glass.tint(self.root, p["bar_bg"], clear=self._clear_glass, opacity=self._bar_opacity)
        if self._plain_bar:
            self.root.configure(bg=p["bar_bg"])
            canvas.configure(bg=p["bar_bg"])
            bar = Image.new("RGBA", (w, h), p["bar_bg"])
        else:
            strength = (1.36 if hot else 1.1) * (.42 if self._clear_glass else 1.)
            bar = theme.glass(w, h, h / 2, p["bar_bg"], scale=self.dpi_scale,
                              strength=strength, tint=p["sky"] if hot else None)
        canvas.delete("all")
        self._bar_material = bar
        if not self._plain_bar and self._glint_power.value > 0:
            bar = theme.reflection(bar, self._glint_x.value * w, self.dpi_scale,
                                   self._glint_power.value, self._glint_y.value)
        canvas.photo = _photo(bar, keyed=not self._plain_bar)
        self._bar_image_id = canvas.create_image(0, 0, anchor="nw", image=canvas.photo)
        divider = w - sp(146)
        canvas.create_line(divider, sp(16), divider, h - sp(16), fill=theme.blend_hex(p["fg"], p["bar_bg"], .14))
        self._tool_left = divider + sp(8)
        self._paint_tools()
        self._aim_tools()
        for i, (label, _) in enumerate(self._tools.values()):
            label.place(x=self._tool_left + i * sp(32), y=(h - sp(32)) // 2)

        mic = self._mic
        mic.delete("all")
        title = self._type(text, 12 if text.isascii() else 13, accent, bold=True)
        mw, mh = title.width + sp(52), sp(36)
        mic.configure(width=mw, height=mh, bg=p["bar_bg"])
        mic.place(x=sp(9), y=h // 2, anchor="w")
        opacity = .135 if self._appearance == "dark" else .09
        fill = theme.blend_hex(accent, p["bar_bg"], .25 if mic_focused else opacity)
        pill = bar.crop((sp(9), (h - mh) // 2, sp(9) + mw, (h - mh) // 2 + mh))
        pill.alpha_composite(theme.rounded(mw, mh, mh // 2, fill))
        if not wave:
            icon = "mic_off" if not self.live_on or text == self._t("mic_off") else "rerun"
            glyph = theme.render_icon(icon, sp(17), accent)
            pill.alpha_composite(glyph, (sp(10), (mh - glyph.height) // 2))
        pill.alpha_composite(title, (sp(40), (mh - title.height) // 2))
        mic.photo = _photo(pill)
        mic.create_image(0, 0, anchor="nw", image=mic.photo)
        self._wave_color = accent if wave else None
        self._last_wave = 0
        self._tick_rich_waveform()

        end = divider - sp(10)
        if filled or busy:
            a = self._action
            a.configure(text="" if filled else self._t("btn_stop"), compound="none", bg=p["bar_bg"])
            aw = sp(30 if filled else 65)
            action = theme.rounded(aw, sp(30), sp(15), p["blue"] if filled else "#FF375F",
                                   background=p["bar_bg"])
            if filled:
                glyph = theme.render_icon("send", sp(19), "#FFFFFF")
                action.alpha_composite(glyph, ((aw - glyph.width) // 2, (action.height - glyph.height) // 2))
            else:
                stop = self._type(self._t("btn_stop"), 12, "#FFFFFF", bold=True)
                offset = (aw - stop.width - sp(12)) // 2
                action.alpha_composite(theme.rounded(sp(7), sp(7), sp(1.5), "#FFFFFF"),
                                       (offset, (action.height - sp(7)) // 2))
                action.alpha_composite(stop, (offset + sp(12), (action.height - stop.height) // 2))
            _set_image(a, action)
            a.place(x=end, y=h // 2, anchor="e")
            end -= aw + sp(7)
        else:
            self._action.place_forget()
        start = mw + sp(20)
        position = dict(x=start, y=h // 2, anchor="w", width=max(1, end - start), height=sp(28))
        self.entry.configure(bg=p["bar_bg"], fg=p["fg"], insertbackground=p["action"],
                             selectbackground=p["accent"], selectforeground="white")
        self.entry.place(**position)
        if self._draft.get() or focused:
            self._placeholder.place_forget()
        else:
            hint = "bar_placeholder_busy" if busy else "bar_placeholder" if self.live_on else "bar_placeholder_paused"
            self._placeholder.configure(text=self._t(hint), bg=p["bar_bg"], fg=p["muted"])
            prompt = self._type(self._t(hint), 15, p["muted"])
            if prompt.width > position["width"]:
                prompt = self._type(self._t(hint), 14, p["muted"])
            _set_image(self._placeholder, prompt)
            self._placeholder.place(**position)
            self._placeholder.lift()

    def _move_reflection(self, event):
        if not self._motion or not getattr(self.root, "glass_surface", None):
            return
        x, y = event.x_root - self._bar_xy[0], event.y_root - self._bar_xy[1]
        inside = 0 <= x < self._bar_w and 0 <= y < self._bar_h
        if inside:
            self._glint_x.target = x / self._bar_w
            self._glint_y.target = 2 * y / self._bar_h - 1
            if self._glint_power.value == 0:
                self._glint_x.value = self._glint_x.target
        self._glint_power.target = float(inside)
        self._animate_glass()

    def _cancel_animation(self, event):
        if event.widget is self.root:
            for timer in (self._glint_timer, self._tip_timer):
                if timer is not None:
                    self.root.after_cancel(timer)
            self._glint_timer = self._tip_timer = None

    def _animate_glass(self):
        if self._glint_timer is None:
            self._animation_time = time.monotonic()
            self._glint_timer = self.root.after(12, self._paint_reflection)

    def _paint_reflection(self):
        self._glint_timer = None
        now = time.monotonic()
        dt = now - self._animation_time if self._motion else 1.
        self._animation_time = now
        light = [s.advance(dt) for s in (self._glint_x, self._glint_y, self._glint_power)]
        tools = [s.advance(dt) for s in (self._tool_x, self._tool_size)]
        if any(tools):
            self._paint_tools()
        if any(light) and not self._plain_bar:
            bar = self._bar_material
            power = max(0., self._glint_power.value)
            x, y = self._glint_x.value, self._glint_y.value
            if power:
                bar = theme.reflection(bar, x * self._bar_w, self.dpi_scale, power, y)
            panel = getattr(self.root, "glass_surface", None)
            if panel and panel.lens:
                dx = (x - .5) * 46 + max(-15, min(15, self._glint_x.speed * 4))
                panel.lens.tilt(dx * power * self.dpi_scale, 12 * y * power * self.dpi_scale)
            self.bar_canvas.photo = _photo(bar, keyed=True)
            self.bar_canvas.itemconfigure(self._bar_image_id, image=self.bar_canvas.photo)
        if self._motion and (any(light) or any(tools)):
            self._glint_timer = self.root.after(12, self._paint_reflection)

    def _tick_rich_waveform(self):
        t = time.monotonic()
        if not self._wave_color or t - self._last_wave < .075:
            return
        self._last_wave = t
        self._mic.delete("wave")
        hearing = self.status_label.lower() == "hearing"
        for i, weight in enumerate((.55, 1, .82, .50)):
            wave = abs(math.sin(t * (10 if hearing else 3.2) + i * 1.1))
            half = max(1, self._sp((3.8 + wave * 2.7 + (2 if hearing else 0)) * weight) - 1)
            x, y = self._sp(12 + i * 4.6), self._sp(18)
            self._mic.create_line(x, y - half, x, y + half, fill=self._wave_color, width=self._sp(2.4),
                                  capstyle="round", tags="wave")

    def _rich_submit_entry(self, _event=None):
        text = self._draft.get().strip()
        if text and self._send_task(text):
            self._draft.set("")

    def _send_task(self, text):
        if hasattr(self, "tts_player") and self.tts_player is not None:
            self.tts_player.stop()
        if self._post_net("json", {"type": "input.text.append", "data": {"text": text}}):
            return True
        self._show_reply_card(self._t("msg_not_sent"), is_warning=True)
        return False

    def _rich_on_drag_move(self, event):
        left, top, right, bottom = self._area
        x = min(max(left, event.x_root - self._drag_origin[0]), right - self._bar_w)
        y = min(max(top, event.y_root - self._drag_origin[1]), bottom - self._bar_h)
        if not self._dragging and math.dist(self._bar_xy, (x, y)) < self._sp(3):
            return
        self._dragging = True
        if self._motion and getattr(self.root, "glass_surface", None):
            # The refracted perimeter lags a flick, then settles after release.
            self._glint_x.speed = max(-6, min(6, (self._bar_xy[0] - x) / self._sp(4)))
            self._glint_y.speed = max(-18, min(18, (self._bar_xy[1] - y) / self.dpi_scale))
            self._animate_glass()
        self._bar_xy = x, y
        self.root.geometry(f"+{x}+{y}")
        self._position_cards()

    def _floating_window(self):
        win = self.tk.Toplevel(self.root)
        win.withdraw()
        win.overrideredirect(True)
        win.attributes("-topmost", True)
        win.configure(bg=self.p["bar_bg"] if self.safe_ui else KEY_COLOR)
        if sys.platform == "win32" and not self.safe_ui:
            win.wm_attributes("-transparentcolor", KEY_COLOR)
        return win

    def _position_cards(self):
        x, y = self._bar_xy
        left, top, right, bottom = self._area
        gap = self._sp(15)
        above, below = y, y + self._bar_h
        for win in (self._drawer_win, self._reply_win, self._caption_win):
            if win is None:
                continue
            w = win.winfo_reqwidth() if win is self._caption_win else self._bar_w
            h = win.winfo_reqheight()
            px = max(left, min(right - w, x + (self._bar_w - w) // 2))
            if above - top >= h + gap or above - top >= bottom - below:
                py = above = max(top, above - h - gap)
            else:
                py = min(bottom - h, below + gap)
                below = py + h
            win.geometry(f"{w}x{h}+{px}+{py}")

    def _show_card(self, win):
        win.update_idletasks()
        self._position_cards()
        win.deiconify()
        win.lift()

    def _close_drawer(self):
        if self._drawer_win is not None:
            self._drawer_win.destroy()
        self._drawer_win = self._active_drawer = None
        if not self._settings_win:
            self._form = None
        self._position_cards()
        self._redraw_rich_bar()

    def _toggle_drawer(self, kind):
        same = self._active_drawer == kind
        self._tool_hover(kind, False)
        self._close_drawer()
        if same:
            return
        if kind == "api" and self._settings_win:
            self._open_rich_settings_dialog(active_tab="api")
            return
        self._active_drawer = kind
        self._drawer_win = self._floating_window()
        self._drawer_win.bind("<Escape>", lambda _e: self._close_drawer())
        self._redraw_rich_bar()
        if kind == "api":
            self._start_form()
        self._draw_drawer()

    def _card_header(self, parent, title, close, accent):
        row = self._frame(parent)
        row.pack(fill="x", pady=(0, self._sp(5)))
        self._label(row, title, 13, bold=True, color=accent).pack(side="left")
        self._button(row, "", close, kind="quiet", icon="close").pack(side="right")
        return row

    def _draw_drawer(self):
        win, kind, sp, t = self._drawer_win, self._active_drawer, self._sp, self._t
        for child in win.winfo_children():
            child.destroy()
        card = self._panel(win, 22, surface="bar_bg", inset=19, top=13)
        active = any(item["state"] == "active" for item in self.tasks_history)
        title = {"ink": "tip_ink", "api": "drawer_api_title",
                 "activity": "drawer_act_active" if active else "drawer_act_title"}[kind]
        header = self._card_header(card, t(title), self._close_drawer, "action")
        if kind == "ink":
            row = self._frame(card)
            row.pack(fill="x", pady=(sp(6), sp(3)))
            for key, attr in (("lbl_virtual_cursor", "virtual_cursor_enabled"),
                              ("lbl_bottom_caption", "route_replies_to_captions")):
                group = self._frame(row)
                group.pack(side="left", padx=(0, sp(18)))
                self._label(group, t(key), 12).pack(side="left", padx=(0, sp(8)))
                self._switch(group, attr)
            self._button(row, t("btn_clear_ink"), self.clear_ink).pack(side="right")
        elif kind == "activity":
            self._button(header, t("btn_quit"), self._quit_app, kind="danger").pack(side="right", padx=sp(5))
            self._button(header, t("btn_full_history"), self._open_history_window, kind="link").pack(side="right")
            if not self.tasks_history:
                self._label(card, t("act_empty"), 13, color="secondary", anchor="w").pack(fill="x", pady=sp(10))
            for item in self.tasks_history[:4]:
                row = self._frame(card)
                row.pack(fill="x", pady=sp(2))
                state = item["state"]
                color = "sky" if state == "active" else "emerald" if state == "done" else "rose"
                self._label(row, "●", 10, color=color).pack(side="left", padx=(0, sp(8)))
                if state == "active":
                    self._button(row, t("btn_stop"), self._on_stop_clicked, kind="danger").pack(side="right")
                else:
                    self._label(row, self._format_age(item["at"]), 12, color="secondary").pack(side="right")
                    self._button(row, "", lambda i=item: self._send_task(i["title"]),
                                 icon="rerun", kind="quiet").pack(side="right", padx=sp(6))
                self._label(row, self._short_title(item["title"]), 14, bold=state == "active",
                            anchor="w", width=1).pack(side="left", expand=True, fill="x")
            self.tk.Frame(card, height=1, bg=self.p["border"]).pack(fill="x", pady=sp(8))
            self._label(card, t("shortcut_foot"), 12, color="secondary").pack(anchor="w")
        elif kind == "api":
            self._api_fields(card, quick=True)
            self._form_footer(card, quick=True)
        self._show_card(win)

    def _clear_reply(self):
        if self._reply_win:
            self._reply_win.destroy()
            self._reply_win = None
            self._position_cards()

    def _show_reply_card(self, text, *, is_warning=False):
        self._clear_reply()
        self._clear_rich_caption()
        message = unicodedata.normalize("NFC", text.removeprefix("🎙").strip())
        if not message:
            return
        sp, p = self._sp, self.p
        win = self._reply_win = self._floating_window()
        win.message = (text, is_warning)
        voice = text.startswith("🎙")
        accent = "amber" if is_warning else "sky" if voice else "action"
        title = "card_warning" if is_warning else "card_voice_kicker" if voice else "card_reply_kicker"
        card = self._panel(win, 22, surface="bar_bg", inset=19, top=13, edge=p[accent])
        self._card_header(card, self._t(title), self._clear_reply, accent)
        body = self.tk.Text(card, height=1, width=50, wrap="word", font=self._font(15, text=message),
                            fg=p["fg"], bg=card["bg"], relief="flat", bd=0, highlightthickness=0,
                            spacing2=sp(2), spacing3=sp(3), padx=0, pady=0, selectbackground=p["accent"])
        body.pack(fill="x")
        body.insert("1.0", message)
        body.configure(state="disabled")
        def fit_reply(event):
            if event.width <= 1:
                return
            lines = body.count("1.0", "end-1c", "displaylines")
            height = min(9, 1 + (lines[0] if lines else 0))
            if body["height"] != height:
                body.configure(height=height)
                win.update_idletasks()
                self._position_cards()

        body.bind("<Configure>", fit_reply)
        self._show_card(win)
        self._reply_expiry = time.monotonic() + max(8, min(40, len(message) / 10))

    def _clear_rich_caption(self):
        if self._caption_win:
            self._caption_win.destroy()
            self._caption_win = None

    def _show_rich_caption(self, text, ttl_ms=6500):
        self._clear_reply()
        clean = unicodedata.normalize("NFC", text.removeprefix("🎙").strip())
        if not clean:
            self._clear_rich_caption()
            return
        if len(clean) > 140 or clean.count("\n") > 3:
            self._show_reply_card(text)
            return
        p, sp = self.p, self._sp
        if not self._caption_win:
            win = self._caption_win = self._floating_window()
            # Only the mapped HWND is stable. Apply the color key before the glass
            # layer sets its alpha, never on subsequent subtitle updates.
            if sys.platform == "win32":
                win.bind("<Map>", lambda e: self._set_click_through(self._hwnd_of(win))
                         if e.widget is win else None, add="+")
            inner = self._panel(win, radius=22, surface="caption_bg", inset=16, top=11)
            waveform = self._label(inner)
            waveform.pack(side="left", padx=(0, sp(10)))
            _set_image(waveform, theme.render_icon("waveform", sp(22), p["cyan_text"]))
            self._caption_text = self._label(inner, size=16, justify="left")
            self._caption_text.pack(side="left")
        available = self._bar_w - 2 * sp(16) - sp(22) - sp(10)
        ink = theme.typography(clean, sp(16), p["fg"], appearance=self._appearance,
                               max_width=max(sp(32), available))
        self._caption_text.configure(text=clean)
        _set_image(self._caption_text, ink)
        self._show_card(self._caption_win)
        self._caption_expiry = time.monotonic() + ttl_ms / 1000

    def _render_rich_cursor_step(self):
        if not self.virtual_cursor_enabled or self._cursor_expiry <= 0:
            return
        cx, cy = self._cursor_pos
        tx, ty = self._cursor_target
        nx, ny = cx + (tx - cx) * .45, cy + (ty - cy) * .45
        if abs(tx - nx) < 1 and abs(ty - ny) < 1:
            nx, ny = tx, ty
        self._cursor_pos = nx, ny
        click = self._cursor_verb in ("click", "double_click", "right_click", "drag")
        if getattr(self, "_cursor_click", None) != click:
            self._cursor_click = click
            self._cursor_photo = _photo(theme.render_virtual_cursor(self.dpi_scale, is_click=click), keyed=True)
        x, y = round(nx) - self._sp(14), round(ny) - self._sp(14)
        if self._cursor_item_ids:
            cid = self._cursor_item_ids[0]
            self.canvas.coords(cid, x, y)
            self.canvas.itemconfigure(cid, image=self._cursor_photo)
        else:
            self._cursor_item_ids = [self.canvas.create_image(x, y, image=self._cursor_photo, anchor="nw")]

    def _record_task(self, title, *, state="active", note=None, task_id=None, notes=None):
        """The server sends a snapshot keyed by task_id, including previous notes."""
        title = title.strip()
        if not title:
            return
        hist = self.tasks_history
        item = next((i for i in hist if task_id and i.get("task_id") == task_id), None)
        if not task_id and hist and hist[0]["title"] == title and hist[0]["state"] == "active":
            item = hist[0]
        if item is None:
            item = {"task_id": task_id, "notes": []}
            hist.insert(0, item)
            del hist[40:]
        item.update(title=title, state=state, at=time.time())
        if isinstance(notes, list):
            item["notes"] = [str(n) for n in notes if n]
        if note and note not in item["notes"]:
            item["notes"].append(note)
        if getattr(self, "_rich_ui", False):
            self._redraw_rich_bar()
            if self._active_drawer == "activity":
                self._draw_drawer()
            if self._history_win:
                self._draw_history()

    def _end_stale_tasks(self):
        """Called when a new /v1/session starts. It has no tasks yet, so anything still active
        belongs to a dropped connection and must not keep the bar in its working state."""
        note = self._t("note_interrupted")
        changed = False
        for item in self.tasks_history:
            if item["state"] == "active":
                item["state"] = "stopped"
                if note not in item["notes"]:
                    item["notes"].append(note)
                changed = True
        if changed and getattr(self, "_rich_ui", False):
            self._redraw_rich_bar()
            if self._active_drawer == "activity":
                self._draw_drawer()
            if self._history_win:
                self._draw_history()

    def _format_age(self, ts):
        delta = max(0, int(time.time() - ts))
        if delta < 60:
            return self._t("age_now")
        if delta < 3600:
            return self._t("age_min", n=delta // 60)
        return self._t("age_hour", n=delta // 3600)

    @staticmethod
    def _short_title(title):
        title = unicodedata.normalize("NFC", " ".join(title.split()))
        return title if len(title) <= 31 else title[:19] + "…" + title[-10:]

    def _window(self, title, width, height):
        sp = self._sp
        left, top, right, bottom = self._area
        w, h = min(sp(width), right - left - sp(16)), min(sp(height), bottom - top - sp(62))
        win = self.tk.Toplevel(self.root)
        win.withdraw()
        win.geometry(f"{w}x{h}+{(right + left - w) // 2}+{(bottom + top - h) // 2}")
        win.minsize(w, h)
        win.title(title)
        win.configure(bg=self.p["win_bg"])
        win.attributes("-topmost", True)
        if not self.safe_ui:
            ui_glass.attach(win, sp(8), sp(18), self._window_opacity, framed=True, clear=self._clear_glass)
        win.logo = _photo(theme.load_brand_logo(sp(32)))
        win.iconphoto(False, win.logo)
        win.update_idletasks()
        if not self.safe_ui:
            theme.apply_win32_window_chrome(self._hwnd_of(win), dark=theme.resolve_theme(self.theme_pref) != "light")
        return win

    def _scroll_body(self, parent):
        """Give long histories and small desktop work areas a scrollable detail pane."""
        tk, sp, p = self.tk, self._sp, self.p
        container = self._frame(parent)
        container.pack(fill="both", expand=True)
        canvas = tk.Canvas(container, highlightthickness=0, bg=parent["bg"], bd=0)
        canvas.pack(side="left", fill="both", expand=True)
        rail = tk.Canvas(container, width=sp(7), highlightthickness=0, bg=parent["bg"], bd=0)
        rail.pack(side="right", fill="y")
        inner = self._frame(canvas)
        ident = canvas.create_window(sp(20), 0, window=inner, anchor="nw")

        def thumb(first, last):
            rail.delete("all")
            if float(last) - float(first) < .999:
                h = canvas.winfo_height()
                rail.create_line(sp(3), h * float(first) + sp(3), sp(3), h * float(last) - sp(3),
                                 width=sp(4), fill=p["switch_off"], capstyle="round")

        def resize(e):
            canvas.itemconfigure(ident, width=max(1, e.width - sp(33)))
            canvas.configure(scrollregion=(0, 0, e.width, max(e.height, inner.winfo_reqheight())))

        def wheel(e):
            if inner.winfo_height() > canvas.winfo_height():
                canvas.yview_scroll(-int(e.delta / 120), "units")

        canvas.bind("<Configure>", resize)
        inner.bind("<Configure>", lambda e: canvas.configure(scrollregion=(0, 0, canvas.winfo_width(),
                                                                          max(e.height, canvas.winfo_height()))))
        canvas.configure(yscrollcommand=thumb)
        for seq in ("<Button-1>", "<B1-Motion>"):
            rail.bind(seq, lambda e: canvas.yview_moveto(e.y / max(1, rail.winfo_height())))
        parent.winfo_toplevel().bind("<MouseWheel>", wheel)
        return inner

    def _open_history_window(self):
        self._close_drawer()
        if self._history_win:
            self._history_win.deiconify()
            self._history_win.lift()
            return
        win = self._history_win = self._window(self._t("hist_title"), 540, 420)

        def close():
            self._history_win = None
            win.destroy()

        win.protocol("WM_DELETE_WINDOW", close)
        self._draw_history()
        win.deiconify()
        win.lift()

    def _draw_history(self):
        win, t, sp = self._history_win, self._t, self._sp
        for child in win.winfo_children():
            child.destroy()
        win.configure(bg=self.p["win_bg"])
        win.title(t("hist_title"))
        head = self._frame(win, height=sp(52))
        head.pack(fill="x", padx=sp(20))
        head.pack_propagate(False)
        self._label(head, t("hist_count", n=len(self.tasks_history)), 15, bold=True).pack(side="left")

        def clear_done():
            self.tasks_history[:] = [i for i in self.tasks_history if i["state"] == "active"]
            self._draw_history()
            if self._active_drawer == "activity":
                self._draw_drawer()

        if any(item["state"] != "active" for item in self.tasks_history):
            self._button(head, t("btn_clear_done"), clear_done).pack(side="right")
        if not self.tasks_history:
            center = self._frame(win)
            center.place(relx=.5, rely=.47, anchor="center")
            icon = self._label(center)
            _set_image(icon, theme.render_icon("history", sp(46), self.p["muted"]))
            icon.pack(pady=sp(10))
            self._label(center, t("hist_empty_title"), 16, bold=True).pack()
            self._label(center, t("hist_empty_desc"), 13, color="secondary", wraplength=sp(340)).pack(pady=sp(7))
            return
        body = self._scroll_body(win)
        group = self._panel(body, top=4, inset=14)
        for index, item in enumerate(self.tasks_history):
            if index:
                self._rule(group)
            row = self._frame(group)
            row.pack(fill="x", pady=(sp(10), sp(7)))
            state = item["state"]
            active = state == "active"
            color = self.p["action" if active else "emerald" if state == "done" else "rose"]
            text = t("badge_" + state) if state in ("active", "done", "stopped") else state
            tag = self._label(row, text, 11, color=color, bold=True, compound="center")
            fill = theme.blend_hex(color, row["bg"], .13)
            _set_image(tag, theme.rounded(tag.winfo_reqwidth() + sp(17), sp(22), sp(11), fill, background=row["bg"]))
            tag.pack(side="right")
            action = self._on_stop_clicked if active else lambda i=item: self._send_task(i["title"])
            self._button(row, t("btn_stop" if active else "btn_rerun"), action,
                         kind="danger" if active else "link").pack(side="right", padx=sp(8))
            self._label(row, item["title"], 13.5, bold=True, wraplength=sp(300), justify="left").pack(side="left")
            for note in item["notes"]:
                self._label(group, "•  " + note, 12, color="secondary", justify="left",
                            wraplength=sp(450)).pack(anchor="w", pady=(0, sp(6)))
            self._frame(group, height=sp(4)).pack()
        self._frame(body, height=sp(18)).pack()


    # Shared preferences and quick API editor. All Tk calls stay on the UI thread.
    def _start_form(self):
        if self._form is not None:
            return
        saved = self._load_settings_fn()
        values = {
            "dialect": "deepseek", "url": "", "model": "", "token": "",
            "asr_mode": "local", "asr_profile": "sensevoice-small",
            "asr_endpoint": "", "asr_model": "", "asr_api_key": "",
            "capture_max_edge": self.max_edge, "capture_jpeg_quality": self.jpeg_quality,
            "device_target": "windows", "display_target": getattr(self, "display_target", "auto") or "auto",
        }
        f = self._form = {k: self.tk.StringVar(master=self.root, value=saved.get(k, v)
                          if k not in ("token", "asr_api_key") else "") for k, v in values.items()}
        initial = {k: var.get() for k, var in f.items()}
        initial_tts = self.tts_enabled
        self._has_secret = {k: bool(saved.get(k)) for k in ("token", "asr_api_key")}
        self._notice = ""
        self._reachable = self.out_queue is not None
        self._saving = False
        base = self._http_base()

        def sync():
            try:
                with self._opener_ref.open(base + "/v1/config", timeout=1.8) as response:
                    cfg = json.loads(response.read())
                with self._opener_ref.open(base + "/v1/device", timeout=1.8) as response:
                    device = json.loads(response.read())
                llm, asr, tts_c, capture = (cfg.get(key) or {} for key in ("llm", "asr", "tts", "capture"))
                tts_enabled = tts_c.get("enabled") if isinstance(tts_c, dict) else None
                live = {
                    "dialect": llm.get("dialect"), "url": llm.get("base_url", cfg.get("url")),
                    "model": llm.get("model", cfg.get("model")), "asr_mode": asr.get("mode"),
                    "asr_profile": asr.get("local_profile") or "sensevoice-small",
                    "asr_endpoint": asr.get("endpoint"), "asr_model": asr.get("model"),
                    "capture_max_edge": capture.get("max_edge"), "capture_jpeg_quality": capture.get("jpeg_quality"),
                    "device_target": "android" if device.get("configured_target") == "android" else "windows",
                    "display_target": cfg.get("display_target") or getattr(self, "display_target", "auto") or "auto",
                }
            except (OSError, ValueError, AttributeError):
                return

            def populate():
                if self._form is not f or self._notice:
                    return
                self._reachable = True
                if self._settings_win:
                    self._update_connection()
                # TTS is an immediate switch, separate from the editable StringVars.
                if self.tts_enabled == initial_tts and isinstance(tts_enabled, bool):
                    self.tts_enabled = tts_enabled
                # Keep edits made during the fetch, but sync untouched fields before saving.
                edited = {key for key, value in initial.items() if f[key].get() != value}
                for key, value in live.items():
                    if value is not None and key not in edited:
                        f[key].set(value)
                self._has_secret.update(token=bool(cfg.get("has_token") or llm.get("has_api_key")),
                                        asr_api_key=bool(cfg.get("asr_has_token") or asr.get("has_api_key")))
                # Redrawing would destroy the entry the user is typing in.
                if not edited:
                    self._refresh_form()

            self.ui_queue.put(("ui_callback", populate))

        threading.Thread(target=sync, daemon=True).start()

    def _refresh_form(self):
        if self._settings_win:
            self._draw_settings()
        if self._active_drawer == "api":
            self._draw_drawer()

    def _post_config(self, payload, target=None, *, callback=None):
        def post():
            try:
                for endpoint, data in (("config", payload), ("device", {"device_target": target} if target else None)):
                    if data:
                        req = urllib.request.Request(self._http_base() + "/v1/" + endpoint,
                                                     data=json.dumps(data).encode("utf-8"),
                                                     headers={"Content-Type": "application/json"})
                        with self._opener_ref.open(req, timeout=3) as resp:
                            resp.read()
                ok = True
            except (OSError, ValueError):
                ok = False
            if callback:
                self.ui_queue.put(("ui_callback", lambda: callback(ok)))

        threading.Thread(target=post, daemon=True).start()

    def _save_form(self, quick=False):
        if self._saving:
            return
        f = self._form
        record = {k: self._clean_ascii_fn(v.get()) for k, v in f.items()
                  if k not in ("token", "asr_api_key") or v.get().strip()}
        if not quick:
            try:
                edge = int(f["capture_max_edge"].get())
                quality = int(f["capture_jpeg_quality"].get())
                if not (640 <= edge <= 3840 and 30 <= quality <= 95):
                    raise ValueError
            except ValueError:
                self._notice = "saved_bad_capture"
                self._refresh_form()
                return
            record.update(capture_max_edge=edge, capture_jpeg_quality=quality)
            self.max_edge, self.jpeg_quality = edge, quality
        else:
            for k in ("capture_max_edge", "capture_jpeg_quality", "device_target", "display_target"):
                record.pop(k, None)
        payload = {k: record[k] for k in ("url", "model", "dialect", "token") if k in record}
        asr_payload = {k[4:]: v for k, v in record.items()
                       if k.startswith("asr_") and k != "asr_profile" and (v or k == "asr_mode")}
        if record.get("asr_profile"):
            asr_payload["local_profile"] = record["asr_profile"]
        payload["asr"] = asr_payload
        if not quick:
            payload["capture"] = {"max_edge": edge, "jpeg_quality": quality}
            if record.get("display_target"):
                payload["display_target"] = record["display_target"]
                self.display_target = record["display_target"]
                if hasattr(self, "executor"):
                    self.executor.display_target = self.display_target
        self._save_settings_fn(record)
        for k in self._has_secret:
            if record.get(k):
                self._has_secret[k] = True
                f[k].set("")
        self._saving = True
        self._notice = "applying"
        self._refresh_form()

        def finished(ok):
            if self._form is f:
                self._reachable = ok
                self._saving = False
                self._notice = "saved_synced" if ok else "saved_local_offline"
                self._refresh_form()

        self._post_config(payload, record.get("device_target"), callback=finished)

    def _change_appearance(self):
        if not getattr(self, "_rich_ui", False):
            return
        self.p = self._palette()
        self._redraw_rich_bar()
        for win in (self._settings_win, self._history_win):
            if win and not self.safe_ui:
                theme.apply_win32_window_chrome(self._hwnd_of(win), dark=theme.resolve_theme(self.theme_pref) != "light")
                ui_glass.tint(win, None, clear=self._clear_glass, opacity=self._window_opacity)
        if self._settings_win:
            self._draw_settings()
        if self._history_win:
            self._draw_history()
        if self._drawer_win:
            self._draw_drawer()
        if self._reply_win:
            text, warning = self._reply_win.message
            expiry = self._reply_expiry
            self._show_reply_card(text, is_warning=warning)
            self._reply_expiry = expiry
        if self._caption_win:
            remaining = self._caption_expiry - time.monotonic()
            text = self._caption_text["text"]
            self._clear_rich_caption()
            if remaining > 0:
                self._show_rich_caption(text, ttl_ms=remaining * 1000)

    def set_ui_language(self, pref):
        self.ui_language_pref = pref
        self._save_settings_fn({"ui_language": pref})
        self._change_appearance()

    def set_theme(self, pref):
        self.theme_pref = pref
        self._save_settings_fn({"theme": pref})
        self._change_appearance()

    def _group(self, parent, key):
        self._label(parent, self._t(key), 12, color="secondary", bold=True).pack(
            anchor="w", padx=self._sp(3), pady=(self._sp(14), self._sp(6)))
        return self._panel(parent)

    def _row(self, parent, label="", height=40):
        if parent.winfo_children():
            self._rule(parent)
        row = self._frame(parent, height=self._sp(height))
        row.pack(fill="x")
        row.pack_propagate(False)
        if label:
            self._label(row, self._t(label), 13).pack(side="left", padx=(0, self._sp(12)))
        return row

    def _entry(self, row, key, *, width=None, placeholder=""):
        p, sp, var = self.p, self._sp, self._form[key]
        secret = key in self._has_secret
        holder = self._frame(row, height=sp(27), width=sp(width or 1))
        holder.pack(side="right", fill=None if width else "x", expand=not width)
        bg = self._label(holder)
        bg.place(relwidth=1, relheight=1)
        entry = self.tk.Entry(holder, textvariable=var, font=self._font(12, mono=True), relief="flat",
                              highlightthickness=0, bd=0, bg=p["field"], fg=p["fg"], insertbackground=p["action"],
                              selectbackground=p["accent"], show="•" if secret else "")
        entry.place(x=sp(8), rely=.5, relwidth=1, width=-sp(16), anchor="w")
        if secret and self._has_secret[key]:
            placeholder = self._t("ph_key_keep")
        hint = self._label(holder, placeholder, 12, color="muted", anchor="w", cursor="xterm")
        hint.configure(bg=p["field"])
        hint.bind("<Button-1>", lambda e: entry.focus_set())

        def paint(_e=None):
            if holder.winfo_width() <= sp(12):
                return
            focused = entry.focus_get() == entry
            _set_image(bg, theme.rounded(holder.winfo_width(), sp(27), sp(10), p["field"],
                                         edge=p["accent"] if focused else None, background=row["bg"]))
            if placeholder and not focused and not var.get():
                hint.place(x=sp(8), rely=.5, relwidth=1, width=-sp(16), anchor="w")
                hint.lift()
            else:
                hint.place_forget()

        holder.bind("<Configure>", paint)
        entry.bind("<FocusIn>", paint)
        entry.bind("<FocusOut>", paint)
        return entry

    def _api_fields(self, parent, *, quick=False):
        sp, t, f = self._sp, self._t, self._form
        group = parent if quick else self._group(parent, "grp_llm")

        def select_protocol(value):
            defaults = DIALECTS[value]
            for i, name in enumerate(("url", "model")):
                if f[name].get().strip() in {"", "your-vision-model", *(pair[i] for pair in DIALECTS.values())}:
                    f[name].set(defaults[i])
            f["dialect"].set(value)
            self._notice = ""
            self._refresh_form()

        if not quick:
            row = self._row(group, "lbl_protocol")
            self._segmented(row, [("deepseek", "HTTP VLM"), ("openai_realtime", "OpenAI Realtime"),
                                  ("gemini_live", "Gemini Live")], f["dialect"].get(), select_protocol)

        def field(parent, label, key, hint=""):
            row = self._row(parent, height=37)
            title = self._frame(row, width=sp(110), height=sp(30))
            title.pack(side="left")
            title.pack_propagate(False)
            self._label(title, t(label), 12, color="secondary").pack(side="left")
            self._entry(row, key, placeholder=hint)

        realtime = f["dialect"].get() != "deepseek"
        field(group, "lbl_ws" if realtime else "lbl_llm_url", "url", "wss://…" if realtime else "https://…")
        field(group, "lbl_model", "model", t("ph_model"))
        field(group, "lbl_llm_key", "token", t("lbl_key_placeholder"))

        def select_asr(value):
            f["asr_mode"].set(value)
            self._notice = ""
            self._refresh_form()

        asr = parent if quick else self._group(parent, "grp_asr")
        row = self._row(asr, "lbl_asr_short" if quick else "lbl_asr_engine", 41)
        self._segmented(row, [("local", t("asr_local")), ("http", t("asr_remote"))],
                        f["asr_mode"].get(), select_asr)
        if f["asr_mode"].get() == "local":
            if not quick:
                def select_asr_profile(val):
                    f["asr_profile"].set(val)
                    self._notice = ""
                    self._refresh_form()

                prow = self._row(asr, "lbl_asr_profile", 41)
                self._segmented(
                    prow,
                    [("sensevoice-small", "SenseVoice"), ("paraformer-zh", "Paraformer"), ("whisper-small", "Whisper")],
                    f["asr_profile"].get() or "sensevoice-small",
                    select_asr_profile,
                )
            self._label(asr, t("desc_asr_local"), 12, color="secondary").pack(anchor="w", pady=(0, sp(7)))
        else:
            field(asr, "lbl_asr_endpoint", "asr_endpoint", "https://…")
            field(asr, "lbl_asr_model", "asr_model")
            field(asr, "lbl_asr_key", "asr_api_key", t("lbl_key_placeholder"))
        if quick:
            return
        row = self._row(self._group(parent, "grp_capture"), height=42)
        for name, key, unit in (("lbl_cap_edge", "capture_max_edge", "px"), ("lbl_cap_quality", "capture_jpeg_quality", "%")):
            part = self._frame(row)
            part.pack(side="left", fill="x", expand=True, padx=(0, sp(9)))
            self._label(part, t(name), 12).pack(side="left")
            self._label(part, unit, 12, color="secondary").pack(side="right", padx=(sp(5), sp(4)))
            self._entry(part, key, width=63)

    def _form_footer(self, parent, *, quick=False):
        sp, t = self._sp, self._t
        row = self._frame(parent, height=sp(38 if quick else 54))
        row.pack(side="bottom", fill="x", padx=0 if quick else sp(20))
        row.pack_propagate(False)
        if quick:
            self._button(row, t("btn_all_settings"), lambda: self._open_rich_settings_dialog(active_tab="api"),
                         kind="link").pack(side="left", padx=(0, sp(8)))
        self._button(row, t("applying" if self._saving else "btn_save_apply"),
                     lambda: self._save_form(quick), kind="primary").pack(side="right")
        if not quick:
            self._button(row, t("btn_close"), self._close_settings).pack(side="right", padx=sp(8))
        if self._notice and self._notice != "applying":
            color = "emerald" if self._notice == "saved_synced" else "amber"
            self._label(row, t(self._notice), 11, color=color, wraplength=sp(255), justify="left").pack(side="left")

    def _close_settings(self):
        self._settings_win.destroy()
        self._settings_win = self._form = None

    def _open_rich_settings_dialog(self, *, active_tab="api"):
        self._tool_hover("settings", False)
        self._settings_tab = active_tab
        if self._settings_win is None:
            self._settings_win = self._window(self._t("settings_title"), 680, 500)
            self._settings_win.protocol("WM_DELETE_WINDOW", self._close_settings)
        self._close_drawer()
        self._start_form()
        self._draw_settings()
        self._settings_win.deiconify()
        self._settings_win.lift()

    def _draw_settings(self):
        win, sp, p, t = self._settings_win, self._sp, self.p, self._t
        style = (self._lang(), p["win_bg"])
        if getattr(win, "style_key", None) == style:
            for paint in win.nav_painters.values():
                paint()
            self._update_connection()
            self._draw_detail(win.detail)
            return
        win.style_key = style
        win.nav_painters = {}
        for child in win.winfo_children():
            child.destroy()
        win.title(t("settings_title"))
        win.configure(bg=p["win_bg"])
        sidebar = self.tk.Frame(win, width=sp(170), bg=p["sidebar_bg"])
        sidebar.pack(side="left", fill="y")
        sidebar.pack_propagate(False)
        self.tk.Frame(win, width=1, bg=p["border"]).pack(side="left", fill="y")
        brand = self._frame(sidebar)
        brand.pack(fill="x", padx=sp(16), pady=(sp(20), sp(22)))
        logo = self._label(brand)
        _set_image(logo, theme.load_brand_logo(sp(30)))
        logo.pack(side="left", padx=(0, sp(9)))
        self._label(brand, "MiniSkydive", 14, bold=True).pack(side="left")

        def choose(tab):
            if tab != self._settings_tab:
                self._settings_tab = tab
                self._draw_settings()

        for tab, glyph, badge in (("api", "key", "#0DAAC4"), ("general", "gear", "#81818A"),
                                  ("microphone", "waveform", "#E65943"),
                                  ("permissions", "lock", "#10B981"), ("shortcuts", "keyboard", "#85858E")):
            active = self._settings_tab == tab
            nav = self._frame(sidebar, height=sp(35), takefocus=True)
            nav.pack(fill="x", padx=sp(10), pady=sp(1))
            bg = self._label(nav)
            bg.place(relwidth=1, relheight=1)
            icon = self._label(nav)
            icon.place(x=sp(9), rely=.5, anchor="w")
            label = self._label(nav, t("tab_" + tab), 13, color="#FFFFFF" if active else "fg")
            label.place(x=sp(38), rely=.5, anchor="w")

            def paint(hover=False, tab_id=tab, text=label, backing=bg, small=icon, name=glyph, tint=badge):
                selected = tab_id == self._settings_tab
                color = p["blue"] if selected else p["hover"] if hover else p["sidebar_bg"]
                if getattr(backing, "fill", None) == color:
                    return
                backing.fill = color
                w, h = sp(170) - 2 * sp(10), sp(35)
                if selected or hover:
                    _set_image(backing, theme.rounded(w, h, h // 2, color, background=sidebar["bg"]))
                else:
                    _set_image(backing, Image.new("RGBA", (w, h), sidebar["bg"]))
                text.configure(bg=color, fg="#FFFFFF" if selected else p["fg"])
                _set_image(text, self._type(text["text"], 13, text["fg"], bold=selected))
                tile = theme.rounded(sp(21), sp(21), sp(6), tint, background=color)
                mark = theme.render_icon(name, sp(16), "#FFFFFF")
                tile.alpha_composite(mark, ((tile.width - mark.width) // 2, (tile.height - mark.height) // 2))
                _set_image(small, tile)

            win.nav_painters[tab] = paint
            paint()
            for widget in (nav, bg, icon, label):
                widget.configure(cursor="hand2")
                widget.bind("<Button-1>", lambda _e, k=tab: choose(k))
            nav.bind("<Enter>", lambda _e, draw=paint: draw(True))
            nav.bind("<Leave>", lambda _e, draw=paint: draw())
            nav.bind("<Return>", lambda _e, k=tab: choose(k))
        self._connection = self._frame(sidebar)
        self._connection.pack(side="bottom", fill="x", padx=sp(18), pady=sp(18))
        self._update_connection()

        win.detail = self._frame(win)
        win.detail.pack(fill="both", expand=True)
        self._draw_detail(win.detail)

    def _draw_detail(self, detail):
        sp, t = self._sp, self._t
        for child in detail.winfo_children():
            child.destroy()
        if self._settings_tab == "api":
            self._form_footer(detail)
        body = self._scroll_body(detail)
        self._label(body, t("tab_" + self._settings_tab), 19, bold=True).pack(anchor="w", pady=(sp(16), 0))
        if self._settings_tab == "api":
            self._api_fields(body)
        elif self._settings_tab == "general":
            self._general_fields(body)
        elif self._settings_tab == "microphone":
            if __package__:
                from .microphones import add_controls
            else:
                from microphones import add_controls
            add_controls(self, body)
        elif self._settings_tab == "permissions":
            self._permissions(body)
        else:
            self._shortcuts(body)
        self._frame(body, height=sp(10)).pack()

    def _update_connection(self):
        status = self._connection
        for child in status.winfo_children():
            child.destroy()
        self._label(status, "●", 10, color="emerald" if self._reachable else "amber").pack(side="left")
        self._label(status, self._t("runtime_connected" if self._reachable else "runtime_offline"),
                    12, color="secondary").pack(side="left", padx=self._sp(7))

    def _general_fields(self, body):
        sp, t = self._sp, self._t
        group = self._group(body, "grp_lang_theme")
        self._segmented(self._row(group, "lbl_ui_lang", 43),
                        [("auto", t("opt_auto")), ("en", "English"), ("zh-CN", "简体中文")],
                        self.ui_language_pref, self.set_ui_language)

        self._segmented(self._row(group, "lbl_theme", 43),
                        [("auto", t("opt_auto")), ("light", t("opt_light")), ("dark", t("opt_dark")),
                         ("glass", t("opt_glass"))],
                        self.theme_pref, self.set_theme)
        group = self._group(body, "grp_target")

        def target(value):
            self._form["device_target"].set(value)
            self._save_settings_fn({"device_target": value})
            self._post_config({}, value)
            self._draw_settings()

        self._segmented(self._row(group, "lbl_target", 43),
                        [("windows", t("opt_windows")), ("android", t("opt_android"))],
                        self._form["device_target"].get(), target)
        if self._form["device_target"].get() == "windows":
            from skydive_agent.actions.windows_executor import list_windows_displays

            disps = list_windows_displays()
            disp_opts = [("auto", t("opt_disp_auto"))] + [(str(d.get("id", idx + 1)), f"#{d.get('id', idx + 1)}") for idx, d in enumerate(disps[:4])]

            def select_disp(val):
                self._form["display_target"].set(val)
                self.display_target = val
                if hasattr(self, "executor"):
                    self.executor.display_target = val
                self._save_settings_fn({"display_target": val})
                self._post_config({"display_target": val})
                self._draw_settings()

            cur_dt = self._form["display_target"].get() or "auto"
            if cur_dt not in {k for k, _ in disp_opts}:
                cur_dt = "auto"
            self._segmented(self._row(group, "lbl_display", 43), disp_opts, cur_dt, select_disp)
        row = self._row(group, height=46)
        self._button(row, t("btn_web_mirror"), lambda: webbrowser.open(self._http_base() + "/console")).pack(side="right")
        self._label(row, self.ws_url.split("?")[0], 12, color="secondary", mono=True, anchor="w",
                    width=1).pack(side="left", fill="x", expand=True, padx=(0, sp(6)))
        group = self._group(body, "grp_behavior")
        self._switch(self._row(group, "sw_cursor", 42), "virtual_cursor_enabled")
        self._switch(self._row(group, "sw_caption", 42), "route_replies_to_captions")
        self._switch(self._row(group, "sw_tts", 42), "tts_enabled")

    def _permissions(self, body):
        sp, t = self._sp, self._t
        group = self._group(body, "perm_group")
        elevated = sys.platform == "win32" and is_windows_admin_or_high_integrity()
        affinity = ctypes.wintypes.DWORD()
        protected = False
        if sys.platform == "win32" and self.overlay_win is not None:
            hwnd = self._hwnd_of(self.overlay_win)
            protected = (hwnd and ui_glass.user32().GetWindowDisplayAffinity(hwnd, ctypes.byref(affinity))
                         and affinity.value == 0x11)

        def row(key, detail):
            holder = self._row(group, height=88)
            info = self._frame(holder)
            info.pack(side="left")
            self._label(info, t(key), 13, bold=True).pack(anchor="w")
            self._label(info, t(detail), 12, color="secondary", wraplength=sp(265),
                        justify="left").pack(anchor="w", pady=(sp(4), 0))
            return holder

        mic = row("perm_mic", "perm_mic_desc")
        self._button(mic, t("btn_open_privacy"), lambda: webbrowser.open("ms-settings:privacy-microphone")).pack(side="right")
        screen = row("perm_screen", "perm_screen_desc")
        self._label(screen, t("st_enabled" if protected else "st_unknown"), 12,
                    color="emerald" if protected else "secondary").pack(side="right")
        admin = row("perm_uipi", "perm_uipi_elev" if elevated else "perm_uipi_std")

        def restart():
            if relaunch_windows_as_admin():
                self.owns_backend = False
                self._quit_app()
            else:
                notice.configure(text=t("uac_failed"))

        if elevated:
            self._label(admin, t("st_elevated"), 12, color="emerald").pack(side="right")
        elif sys.platform == "win32":
            self._button(admin, t("btn_restart_admin"), restart).pack(side="right")
        self._button(body, t("btn_refresh"), self._draw_settings).pack(anchor="e", pady=sp(12))
        notice = self._label(body, "", 12, color="amber")
        notice.pack(anchor="w")

    def _shortcuts(self, body):
        sp, t, p = self._sp, self._t, self.p
        for title, keys in (("hk_group_bar", [("Enter", "hk_send"), ("Ctrl + Space", "hk_voice"), ("Ctrl + ,", "tip_settings")]),
                            ("hk_group_global", [("Esc", "hk_esc"), ("Esc × 2", "hk_esc2")])):
            group = self._group(body, title)
            for shortcut, key in keys:
                row = self._row(group, key, 49)
                keycap = self._label(row, shortcut, 12, mono=True, compound="center")
                _set_image(keycap, theme.rounded(keycap.winfo_reqwidth() + sp(18), sp(25), sp(6),
                                                 p["field"], edge=p["border"], background=row["bg"]))
                keycap.pack(side="right")
