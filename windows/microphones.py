"""Windows companion microphone selection, local metering and isolated input test."""
import threading
from contextlib import contextmanager

import numpy as np


def inputs(rows, hosts):
    result = {}
    ambiguous = set()
    for i, row in enumerate(rows):
        if row["max_input_channels"] < 1:
            continue
        name = f'{row["name"]} · {hosts[row["hostapi"]]["name"]}'
        # PortAudio indices and duplicate-name suffixes can change after hotplug.
        # Expose only unambiguous routes alongside the explicit system default.
        if name in result:
            ambiguous.add(name)
        result[name] = i
    return {name: index for name, index in result.items() if name not in ambiguous}


def resolve(devices, selected):
    # Never fall back to another microphone when an explicitly selected device disappears.
    return devices[selected] if selected else None


def rates(row):
    default = int(round(row.get("default_samplerate") or 0))
    return list(dict.fromkeys(r for r in (24000, default, 48000, 44100, 16000) if r > 0))


def level(pcm):
    samples = np.frombuffer(pcm, dtype="<i2")
    if not samples.size:
        return 0
    peak = max(abs(int(samples.min())), abs(int(samples.max())))
    return round(100 * peak / 32768)


def can_send(live, muted, testing):
    return live and not muted and not testing


class Microphone:
    level = staticmethod(level)

    def __init__(self, saved):
        self.selected = str(saved.get("mic_input") or "")
        self.muted = bool(saved.get("mic_muted", False))
        self.generation = 0
        self.busy = False
        self.devices = {}
        self.status = ""
        self.peak = 0
        self._exclusive = threading.Lock()
        self._cancel = threading.Event()
        self._refresh = False

    def enabled(self, live):
        return can_send(live, self.muted, self.busy)

    def current(self, live, generation):
        return self.enabled(live) and generation == self.generation

    def update(self, selected, muted):
        self.selected, self.muted = selected, muted
        self.generation += 1
        self.peak = 0
        self.status = ""
        self._cancel.set()

    def _scan(self, sd):
        # PortAudio caches endpoints at initialization. Refresh only between streams
        # in the standalone companion, which owns the sole sounddevice input.
        if (self._refresh and getattr(sd, "_initialized", None) in (0, 1)
                and hasattr(sd, "_terminate") and hasattr(sd, "_initialize")):
            if sd._initialized == 1:
                sd._terminate()
            sd._initialize()
        self.devices = inputs(sd.query_devices(), sd.query_hostapis())
        self._refresh = False

    def route(self, sd):
        with self._exclusive:
            if self.selected or self._refresh or (not self.devices and hasattr(sd, 'query_hostapis')):
                self._scan(sd)
            index = resolve(self.devices, self.selected)
            try:
                info = sd.query_devices(index, kind="input")
            except Exception:
                info = {}
            return index, rates(info)

    @contextmanager
    def stream(self, sd, index, rate, callback, generation):
        if not self._exclusive.acquire(blocking=False):
            raise OSError("Local test in progress")
        try:
            if self.busy or generation != self.generation:
                raise OSError("Input changed")
            with sd.RawInputStream(device=index, samplerate=rate, blocksize=max(256, round(rate * 0.04)),
                                   channels=1, dtype="int16", callback=callback) as opened:
                yield opened
        finally:
            self.peak = 0
            self._exclusive.release()

    def retry(self):
        self._refresh = True
        self.status = "mic_retry"

    def local(self, test=False):
        if self.busy:
            if test:
                self._cancel.set()
            return
        self.busy = True
        self.generation += 1
        self._cancel.clear()
        self.status = "mic_testing" if test else "mic_scan"

        def worker():
            try:
                import sounddevice as sd
                with self._exclusive:
                    self._refresh = True
                    self._scan(sd)
                    if test and not self._cancel.is_set():
                        self._test(sd)
                    elif not test:
                        self.status = "" if not self.selected or self.selected in self.devices else "mic_missing"
            except Exception:
                self.status = "mic_missing"
            finally:
                self.peak = 0
                self.busy = False

        threading.Thread(target=worker, daemon=True).start()

    def _test(self, sd):
        index = resolve(self.devices, self.selected)
        highest = 0

        def meter(data, *_):
            nonlocal highest
            self.peak = level(data)
            highest = max(highest, self.peak)

        for rate in rates(sd.query_devices(index, kind="input")):
            if self._cancel.is_set():
                break
            try:
                with sd.RawInputStream(device=index, samplerate=rate, channels=1, dtype="int16", callback=meter):
                    self._cancel.wait(5)
                self.status = "mic_signal" if highest else "mic_silent"
                break
            except Exception:
                self.status = "mic_missing"
        if self._cancel.is_set():
            self.status = ""


def add_controls(app, body):
    if __package__:
        from . import ui_theme as theme
        from .ui_components import _bind_click, _set_image
    else:
        import ui_theme as theme
        from ui_components import _bind_click, _set_image

    mic, t, sp, p = app.microphone, app._t, app._sp, app.p
    panel = app._group(body, "mic_title")
    row = app._row(panel, height=54)
    app._button(row, t("mic_refresh"), mic.local, kind="link").pack(side="right", padx=(sp(8), 0))
    picker = app._label(row)
    picker.pack(side="left", fill="x", expand=True)
    mute_row = app._row(panel, "mic_mute", 44)
    switch = app._label(mute_row)
    switch.pack(side="right")
    app._label(panel, t("mic_mute_hint"), 12, color="secondary", wraplength=sp(400),
               justify="left").pack(anchor="w", pady=(0, sp(9)))

    def paint(_=None):
        w, h = picker.winfo_width(), sp(31)
        if w < sp(70):
            return
        image = theme.rounded(w, h, sp(10), p["field"], background=row["bg"],
                              edge=p["accent"] if picker.focus_get() == picker else p["border"])
        for icon, x, color in (("waveform", sp(10), "action"), ("chevron", w - sp(24), "secondary")):
            mark = theme.render_icon(icon, sp(15), p[color])
            image.alpha_composite(mark, (x, (h - mark.height) // 2))
        name = mic.selected or t("mic_default")
        text = app._type(name, 12, p["fg"])
        if text.width > w - sp(64):
            font = app._font(12)
            while name and int(app.root.tk.call("font", "measure", font, name + "…")) > w - sp(64):
                name = name[:-1]
            text = app._type(name + "…", 12, p["fg"])
        image.alpha_composite(text, (sp(33), (h - text.height) // 2))
        _set_image(picker, image)
        _set_image(switch, theme.render_switch(sp(39), sp(23), is_on=mic.muted, accent_hex=p["green"],
                                              off_hex=p["switch_off"], bg_hex=mute_row["bg"]))

    def change(selected, muted):
        settings = {"mic_input": selected, "mic_muted": muted}
        written = app._save_settings_fn(settings)
        saved = app._load_settings_fn()
        if written is False or any(saved.get(k) != v for k, v in settings.items()):
            mic.status = "mic_save_failed"
            return
        mic.update(selected, muted)
        paint()
        app._wake_live_event()
        app._redraw_rich_bar()

    menu = app.tk.Menu(picker, tearoff=False, font=app._font(12), bg=p["card_bg"],
                       fg=p["fg"], activebackground=p["blue"], activeforeground="white")
    current = app.tk.StringVar(picker, mic.selected)

    def choose():
        menu.delete(0, "end")
        current.set(mic.selected)
        for name in ["", *mic.devices]:
            menu.add_radiobutton(label=name or t("mic_default"), value=name, variable=current,
                                 command=lambda n=name: change(n, mic.muted))
        try:
            menu.tk_popup(picker.winfo_rootx(), picker.winfo_rooty() + picker.winfo_height())
        finally:
            menu.grab_release()

    _bind_click(picker, choose)
    picker.bind("<Down>", lambda _: choose())
    for event in ("<Configure>", "<FocusIn>", "<FocusOut>"):
        picker.bind(event, paint)
    _bind_click(switch, lambda: change(mic.selected, not mic.muted))
    test = app._group(body, "mic_check")
    meter_row = app._row(test, "mic_level", 50)
    value = app._label(meter_row, size=12, mono=True, width=5, anchor="e", color="secondary")
    value.pack(side="right")
    meter = app.tk.Canvas(meter_row, width=1, height=sp(14), highlightthickness=0, bg=meter_row["bg"])
    meter.pack(side="left", fill="x", expand=True, padx=sp(4))
    controls = app._row(test, height=52)
    start = app._button(controls, t("mic_start"), lambda: mic.local(True), kind="primary")
    stop = app._button(controls, t("btn_stop"), lambda: mic.local(True), kind="danger")
    notice = app._label(controls, size=12, anchor="w", justify="left", wraplength=sp(278))
    notice.pack(side="left")
    app._label(body, t("mic_hint"), 12, color="secondary", wraplength=sp(430),
               justify="left").pack(anchor="w", padx=sp(4), pady=sp(10))
    previous = None

    def tick():
        nonlocal previous
        if not panel.winfo_exists():
            return
        state = (mic.peak, meter.winfo_width(), mic.status, mic.busy)
        if previous != state:
            previous = state
            peak, width, status, busy = state
            value.configure(text=f"{peak}%")
            meter.delete("all")
            for i in range(32):
                color = "green" if i < 24 else "amber" if i < 29 else "rose"
                x = round(i * width / 32)
                meter.create_rectangle(x, 0, max(x, round((i + 1) * width / 32) - sp(2)), sp(14),
                                       fill=p[color if i * 100 < peak * 32 else "switch_off"], outline="")
            testing = busy and status == "mic_testing"
            active, hidden = (stop, start) if testing else (start, stop)
            hidden.pack_forget()
            active.pack(side="right")
            color = "amber" if status in ("mic_missing", "mic_save_failed", "mic_retry", "mic_silent") else "secondary"
            notice.configure(text=t(status or "mic_ready"), fg=p[color])
        app.root.after(100, tick)

    panel.bind("<Destroy>", lambda _: mic._cancel.set())
    if not mic.devices and not mic.busy:
        mic.local()
    tick()
