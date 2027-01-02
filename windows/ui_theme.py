"""Windows drawing primitives using MiniSkydiveApp's adaptive MSDesign colors."""
from __future__ import annotations

import ctypes
import math
import os
import re
import sys
import unicodedata
from functools import lru_cache
from itertools import groupby
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image, ImageDraw, ImageFont

_WINDOWS_FONTS = Path(os.environ.get("WINDIR", r"C:\Windows")) / "Fonts"
_HANGUL = re.compile(r"[\u1100-\u11FF\u3130-\u318F\uA960-\uA97F\uAC00-\uD7FF\uFFA0-\uFFDC]")


def has_hangul(text: str) -> bool:
    return _HANGUL.search(text) is not None


def tk_hangul_family(root: Any) -> str | None:
    if sys.platform != "win32" or not hasattr(root, "tk"):
        return None
    from tkinter import font

    families = set(font.families(root))
    return next((name for name in ("Malgun Gothic", "맑은 고딕", "Gulim", "굴림") if name in families), None)


# Neutral materials keep the accent confined to actions, focus and activity.
PALETTES = {
    # Black is the clear material's zero-coverage matte. Independent of the
    # Windows appearance, including when the OS changes theme at runtime.
    "glass": {
        "win_bg": "#101419", "sidebar_bg": "#24292F", "card_bg": "#31363B",
        "bar_bg": "#000000", "fg": "#FFFFFF", "secondary": "#F5F9FF", "muted": "#F1F5FC",
        "border": "#666D77", "line": "#505458", "control": "#121417", "selected": "#687586",
        "field": "#161A1E", "hover": "#4C555C", "switch_off": "#79818A",
        "cyan_text": "#C6FAFF", "blue": "#1283FF", "green": "#26CA68", "accent": "#357FFF",
        "action": "#DBF3FF", "sky": "#94F2FF", "emerald": "#ADFFE0", "amber": "#FFE8A8",
        "rose": "#FFC6C1", "caption_bg": "#000000",
    },
    "light": {
        "win_bg": "#F9FBFF", "sidebar_bg": "#F2F7FF", "card_bg": "#FFFFFF",
        "bar_bg": "#FCFEFF", "fg": "#293F59", "secondary": "#47607D", "muted": "#586D88",
        "border": "#D9E3F1", "line": "#E6EDF8", "control": "#EDF4FC", "selected": "#FFFFFF",
        "field": "#F4F8FE", "hover": "#E3F0FF", "switch_off": "#C6CDD7",
        "cyan_text": "#067CA6", "blue": "#007AFF", "green": "#24B954", "accent": "#4F46E5", "action": "#095BC6", "sky": "#06B6D4", "emerald": "#008462",
        "amber": "#B96504", "rose": "#CC2649", "caption_bg": "#FCFEFF",
    },
    "dark": {
        "win_bg": "#151820", "sidebar_bg": "#1A1E28", "card_bg": "#292E39",
        "bar_bg": "#161B24", "fg": "#FFFFFF", "secondary": "#DCE4F1", "muted": "#E1E8F4",
        "border": "#495064", "line": "#3C434F", "control": "#171C26", "selected": "#434C60",
        "field": "#1D232E", "hover": "#333D50", "switch_off": "#4D5665",
        "cyan_text": "#64F0FF", "blue": "#0A84FF", "green": "#32D563", "accent": "#6366F1", "action": "#AEDEFF", "sky": "#22D3EE", "emerald": "#57FFB4",
        "amber": "#F59E0B", "rose": "#FF99A6", "caption_bg": "#14161B",
    },
}


def hex_to_rgba(hx: str, alpha: int = 255) -> tuple[int, int, int, int]:
    s = hx.strip().lstrip("#")
    if len(s) == 3:
        s = "".join(ch * 2 for ch in s)
    return (int(s[0:2], 16), int(s[2:4], 16), int(s[4:6], 16), max(0, min(255, int(alpha))))


def lerp_rgba(c1: tuple[int, int, int, int], c2: tuple[int, int, int, int], t: float) -> tuple[int, int, int, int]:
    t = max(0.0, min(1.0, float(t)))
    return tuple(int(round(a + (b - a) * t)) for a, b in zip(c1, c2))  # type: ignore[return-value]


def blend_hex(fg_hex: str, bg_hex: str, alpha: float) -> str:
    a = max(0.0, min(1.0, float(alpha)))
    f = hex_to_rgba(fg_hex)
    b = hex_to_rgba(bg_hex)
    r = int(round(f[0] * a + b[0] * (1.0 - a)))
    g = int(round(f[1] * a + b[1] * (1.0 - a)))
    bl = int(round(f[2] * a + b[2] * (1.0 - a)))
    return f"#{r:02X}{g:02X}{bl:02X}"


def detect_windows_theme() -> str:
    if sys.platform == "win32":
        try:
            import winreg

            with winreg.OpenKey(
                winreg.HKEY_CURRENT_USER,
                r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
            ) as key:
                val, _ = winreg.QueryValueEx(key, "AppsUseLightTheme")
                return "light" if int(val) == 1 else "dark"
        except Exception:
            pass
    return "dark"


def resolve_theme(pref: str | None) -> str:
    norm = str(pref or "dark").strip().lower()
    if norm in PALETTES:
        return norm
    if norm == "auto":
        return detect_windows_theme()
    return "dark"


def get_palette(pref: str | None) -> dict[str, str]:
    return PALETTES[resolve_theme(pref)]


def is_rich_tk(tk_mod: Any) -> bool:
    """Return True only when running with a real Tkinter backend supporting RGBA PhotoImage."""
    if tk_mod is None:
        return False
    return callable(getattr(tk_mod, "PhotoImage", None)) and getattr(tk_mod, "__name__", "") == "tkinter"


def apply_win32_window_chrome(hwnd: int, *, dark: bool = True, round_corners: bool = True) -> None:
    """Enable Win10/11 dark immersive titlebar, Win11 rounded corners, and subtle Mica backdrop."""
    if sys.platform != "win32" or not hwnd:
        return
    try:
        if __package__:
            from . import ui_glass
        else:
            import ui_glass
        dwm = ui_glass._native("dwmapi")
        val = ctypes.c_int(1 if dark else 0)
        for attr in (20, 19):  # DWMWA_USE_IMMERSIVE_DARK_MODE
            dwm.DwmSetWindowAttribute(ctypes.c_void_p(hwnd), attr, ctypes.byref(val), ctypes.sizeof(val))
        if round_corners:
            corner = ctypes.c_int(2)  # DWMWCP_ROUND
            dwm.DwmSetWindowAttribute(ctypes.c_void_p(hwnd), 33, ctypes.byref(corner), ctypes.sizeof(corner))
        backdrop = ctypes.c_int(2)  # DWMSBT_MAINWINDOW (Mica) on Win11 22H2+
        dwm.DwmSetWindowAttribute(ctypes.c_void_p(hwnd), 38, ctypes.byref(backdrop), ctypes.sizeof(backdrop))
    except Exception:
        pass


@lru_cache(maxsize=48)
def load_pil_font(size: int, *, bold: bool = False, mono: bool = False, latin: bool = False,
                  hangul: bool = False) -> ImageFont.ImageFont:
    if mono:
        names = [
            "CascadiaMono.ttf",
            "consolab.ttf" if bold else "consola.ttf",
            "msyhbd.ttc" if bold else "msyh.ttc",
        ]
    else:
        names = [
            "msyhbd.ttc" if bold else "msyh.ttc",
            "seguisb.ttf" if bold else "segoeui.ttf",
        ]
    if latin and not mono:
        names.reverse()
    if hangul:
        korean = ["malgunbd.ttf", "malgun.ttf", "gulim.ttc"] if bold else ["malgun.ttf", "gulim.ttc"]
        names[:0] = korean
    candidates = [str(_WINDOWS_FONTS / name) for name in names]
    if sys.platform != "win32":
        if hangul:
            noto = ["/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
                    "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc"]
            candidates[:0] = [
                "/System/Library/Fonts/AppleSDGothicNeo.ttc",
                *(reversed(noto) if bold else noto),
                "/usr/share/fonts/google-noto-cjk/NotoSansCJK-Regular.ttc",
                "/usr/share/fonts/truetype/nanum/NanumGothic.ttf",
            ]
        if mono:
            candidates.extend([
                "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf" if bold else "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
                "/System/Library/Fonts/Menlo.ttc",
            ])
        else:
            candidates.extend([
                "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc" if bold else "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
                "/usr/share/fonts/truetype/wqy/wqy-microhei.ttc",
                "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf" if bold else "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
                "/System/Library/Fonts/PingFang.ttc",
                "/System/Library/Fonts/STHeiti Medium.ttc" if bold else "/System/Library/Fonts/STHeiti Light.ttc",
                "/System/Library/Fonts/SFNS.ttf",
            ])
    target_px = max(8, int(size))
    for path in candidates:
        if Path(path).is_file():
            try:
                return ImageFont.truetype(path, target_px)
            except Exception:
                continue
    try:
        return ImageFont.load_default(size=target_px)
    except TypeError:
        return ImageFont.load_default()


@lru_cache(maxsize=64)
def _text_face(size: int, weight: int, latin: bool, mono: bool, hangul: bool = False):
    """Keep separate instances for each weight. FreeType variation axes are mutable."""
    if hangul:
        return load_pil_font(size, bold=weight >= 580, hangul=True)
    if mono:
        filename, axes = "CascadiaMono.ttf", [weight]
    elif latin:
        filename, axes = "SegUIVar.ttf", [weight, 11]
    else:
        filename, axes = "NotoSansSC-VF.ttf", [weight]
    try:
        face = ImageFont.truetype(str(_WINDOWS_FONTS / filename), size)
        face.set_variation_by_axes(axes)
        return face
    except (OSError, ValueError, AttributeError):
        return load_pil_font(size, bold=weight >= 580, mono=mono, latin=latin)


class _MixedCJKFont:
    """Use the same script runs and shared baseline for wrapping and drawing."""

    def __init__(self, chinese, korean):
        self.chinese = chinese
        self.korean = korean

    def runs(self, text):
        x = 0.0
        for hangul, chars in groupby(text, key=has_hangul):
            face = self.korean if hangul else self.chinese
            run = "".join(chars)
            yield round(x), run, face
            x += face.getlength(run)

    def getbbox(self, text):
        left = right = 0
        top, bottom = math.inf, -math.inf
        for x, run, face in self.runs(text):
            x0, y0, x1, y1 = face.getbbox(run, anchor="ls")
            left, right = min(left, x + x0), max(right, x + x1)
            top, bottom = min(top, y0), max(bottom, y1)
        return (left, top, right, bottom) if text else (0, 0, 0, 0)


def _caption_lines(text: str, font, limit: int) -> list[str]:
    """Wrap at the rendered width, keeping explicit breaks and ordinary words intact."""
    lines = []
    for line in text.split("\n"):
        line = line.strip()
        while len(line) > 1:
            left, _, right, _ = font.getbbox(line)
            width = right - min(0, left)
            if width <= limit:
                break
            lo, hi = 1, len(line)
            while lo + 1 < hi:
                mid = (lo + hi) // 2
                left, _, right, _ = font.getbbox(line[:mid])
                if right - min(0, left) <= limit:
                    lo = mid
                else:
                    hi = mid
            # Prefer a nearby pause, and leave room for a short final phrase.
            end = min(lo, math.ceil(len(line) * 2 / 3)) if lo >= 8 else lo
            for i in range(lo, max(1, lo * 2 // 3), -1):
                if line[i - 1] in "。！？；，、.!?;," and len(line) - i >= 4:
                    end = i
                    break
            if end < lo:
                # A preferred pause should not add another row to the floating window.
                left, _, right, _ = font.getbbox(line[end:])
                if right - min(0, left) > (math.ceil(width / limit) - 1) * limit:
                    end = lo
            while end > 0:
                before, after = line[end - 1], line[end]
                if (after not in "，。！？、：；…）】》」”.,!?;:)]" and before not in "（【《「“(["
                        and not (before.isascii() and before.isalnum() and after.isascii() and after.isalnum())):
                    break
                end -= 1
            end = end or lo  # A single word can be wider than the entire window.
            lines.append(line[:end].rstrip())
            line = line[end:].lstrip()
        lines.append(line)
    return lines


def typography(text: str, px: int, color: str, *, bold: bool = False, mono: bool = False,
               appearance: str = "dark", max_width: int | None = None) -> Image.Image:
    """Align labels by the script's optical center, independent of descenders."""
    ss = 4
    text = unicodedata.normalize("NFC", text)
    hangul = has_hangul(text)
    latin = all(ord(c) < 0x250 or c in "…—–•●" for c in text)
    regular, emphasis = {"light": (425, 580), "dark": (445, 590), "glass": (500, 625)}[appearance]
    weight = emphasis if bold else regular
    if px <= 13:
        weight += 15
    font = _text_face(px * ss, weight, latin, mono and latin, hangul)
    if hangul and re.search(r"[\u4e00-\u9fff]", text):
        chinese = _text_face(px * ss, weight, False, False, hangul=False)
        if isinstance(chinese, ImageFont.FreeTypeFont):
            font = _MixedCJKFont(chinese, font) if isinstance(font, ImageFont.FreeTypeFont) else chinese
    reference = "한" if hangul else (text if text == "●" else "H" if latin else "国")
    if not isinstance(font, (ImageFont.FreeTypeFont, _MixedCJKFont)):
        # Pillow 10.0's built-in bitmap font only accepts Latin-1.
        text = text.encode("latin-1", "replace").decode("latin-1")
        reference = "H"
    lines = _caption_lines(text, font, max(1, max_width - 2) * ss) if max_width else [text]
    bounds = [font.getbbox(line) for line in lines]
    width = max(math.ceil((right - min(0, left)) / ss) for left, _, right, _ in bounds) + 2
    height = max(round(px * 1.38), max(math.ceil((bottom - top) / ss) for _, top, _, bottom in bounds) + 2)
    step = height + round(px * .12)
    mask = Image.new("L", (width * ss, (height + (len(lines) - 1) * step) * ss))
    _, cap_top, _, cap_bottom = font.getbbox(reference)
    center = (height * ss - cap_top - cap_bottom) // 2
    draw = ImageDraw.Draw(mask)
    for i, (line, (left, top, _, bottom)) in enumerate(zip(lines, bounds)):
        y = max(ss - top, min(center, height * ss - bottom - ss))
        origin = (ss - min(0, left), y + i * step * ss)
        if isinstance(font, _MixedCJKFont):
            for x, run, face in font.runs(line):
                draw.text((origin[0] + x, origin[1]), run, font=face, fill=255, anchor="ls")
        else:
            draw.text(origin, line, font=font, fill=255)
    mask = mask.resize((width, mask.height // ss), Image.Resampling.LANCZOS)
    # Resample coverage alone to keep the foreground color at antialiased edges.
    image = Image.new("RGBA", mask.size, color)
    image.putalpha(mask)
    return image


def rounded(width: int, height: int, radius: int, fill: str, *,
            edge: str | tuple[str, str] | None = None, stroke: float = 1,
            gradient: str | None = None, background: str | None = None) -> Image.Image:
    """Antialias the inner edge and corners before compositing against a Tk surface."""
    ss = 3
    w, h, r = width * ss, height * ss, radius * ss
    bounds = (0, 0, w - 1, h - 1)
    img = Image.new("RGBA", (w, h), background or (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)

    def gradient_layer(left: str, right: str) -> Image.Image:
        ramp = Image.new("RGBA", (256, 1))
        start, end = hex_to_rgba(left), hex_to_rgba(right)
        ramp.putdata([lerp_rgba(start, end, x / 255) for x in range(256)])
        return ramp.resize((w, h), Image.Resampling.BILINEAR)

    if gradient or isinstance(edge, tuple):
        mask = Image.new("L", (w, h))
        ImageDraw.Draw(mask).rounded_rectangle(bounds, r, fill=255)
        colors = (fill, gradient) if gradient else edge
        img.paste(gradient_layer(*colors), (0, 0), mask)
    else:
        draw.rounded_rectangle(bounds, r, fill=edge or fill)
    if edge:
        inset = max(1, round(stroke * ss))
        draw.rounded_rectangle((inset, inset, w - 1 - inset, h - 1 - inset),
                               max(0, r - inset), fill=fill)
    return img.resize((width, height), Image.Resampling.LANCZOS)


def glass(width: int, height: int, radius: float, fill: str, *, scale: float,
          strength: float = 1.0,
          tint: str | None = None) -> Image.Image:
    """Shade the curved perimeter only. DWM supplies the refracted scene."""
    r = min(float(radius), width / 2, height / 2)
    x = np.arange(width, dtype=np.float32)[None, :] + .5 - width / 2
    y = np.arange(height, dtype=np.float32)[:, None] + .5 - height / 2
    qx, qy = np.abs(x) - width / 2 + r, np.abs(y) - height / 2 + r
    dx, dy = np.maximum(qx, 0), np.maximum(qy, 0)
    length = np.hypot(dx, dy)
    depth = r - length - np.minimum(np.maximum(qx, qy), 0)
    nx = np.sign(x) * dx / np.maximum(length, .001)
    ny = np.sign(y) * dy / np.maximum(length, .001)
    d = np.maximum(depth, 0) / scale
    base = np.array(hex_to_rgba(fill)[:3], dtype=np.float32)
    light = base.mean() > 180
    # The two light sources are grazing the shoulders. They catch only short
    # arcs of the outline, with wider, softer transmitted light opposite each.
    sun = np.maximum(-.73 * nx - .684 * ny, 0)**10
    bounce = np.maximum(.86 * nx + .51 * ny, 0)**9
    key = sun + .77 * bounce
    across = .5 + x / width
    softbox = np.exp(-((across - .18) / .14)**2) * np.maximum(0, -ny)
    pool = np.maximum(ny, 0) * (.22 + .78 * np.exp(-((across - .72) / .23)**2))
    # Ease in from the transparent outer shell, so no seam is visible where
    # the antialiased native edge meets Tk's color-keyed foreground.
    focus = np.exp(-((d - 2.0 - 1.1 * pool) / (1.5 + pool))**2)
    haze = np.maximum(0, 1 - d / 10)**2
    gleam = (.021 + .19 * pool + .16 * key + .085 * softbox) * haze
    gleam += focus * (.081 * pool + .064 * np.abs(nx))
    gleam *= np.minimum(d / 2.1, 1.)
    shadow = (.036 if light else .42) * focus * (1 - .74 * pool)
    shine = np.array(hex_to_rgba(tint or "#D6EDFF")[:3], dtype=np.float32)
    shine = 255 + (shine - 255) * (.29 if tint else .52)
    rgb = base * (1 - shadow[..., None])
    rgb += (shine - rgb) * np.clip(gleam * strength, 0, 1)[..., None]
    rgba = np.empty((height, width, 4), dtype=np.uint8)
    rgba[..., :3] = np.clip(rgb + .5, 0, 255)
    # Match the compositor's hard inner clip. A circular mask leaves isolated
    # double-tinted pixels where Tk overlaps DWM's flattened cubic corners.
    t = np.linspace(0, 1, 9)
    arc = r * (t**3 + 3 * t**2 * (1 - t) + 4 * (math.sqrt(2) - 1) * t * (1 - t)**2)
    rgba[..., 3] = np.where(dy <= np.interp(dx, arc, arc[::-1]), 255, 0)
    return Image.fromarray(rgba)


def reflection(bar: Image.Image, x: float, scale: float, amount: float = 1.,
               tilt: float = 0.) -> Image.Image:
    """Two offset, soft pools of light move in opposite depth planes."""
    width, height = bar.size
    y = (np.arange(height, dtype=np.float32)[:, None] + .5) / scale
    dx = (np.arange(width, dtype=np.float32)[None, :] - x) / scale
    top = (.19 - .075 * tilt) * np.exp(-(dx / 65)**2 - (y / 3.8)**2)
    bottom = (.12 + .08 * tilt) * np.exp(-((dx + 32) / 84)**2 - ((height / scale - y) / 4.5)**2)
    falloff = np.minimum(1., np.minimum(y, height / scale - y) / 2.)
    mask = Image.fromarray(np.clip((top + bottom) * falloff * (255 * amount), 0, 255).astype(np.uint8))
    # Against the light material a blue reflection can darken the rim.
    highlight = "#FFFFFF" if bar.getpixel((width // 2, height // 2))[0] > 180 else "#F0FAFF"
    result = Image.composite(Image.new("RGBA", bar.size, highlight), bar, mask)
    result.putalpha(bar.getchannel("A"))
    return result


def render_switch(width: int, height: int, *, is_on: bool, accent_hex: str,
                  off_hex: str, bg_hex: str) -> Image.Image:
    track = rounded(width, height, height // 2, accent_hex if is_on else off_hex, background=bg_hex)
    pad = max(1, round(height * .1))
    knob = height - pad * 2
    long = min(knob + round(height * .18), width - pad * 2)
    track.alpha_composite(rounded(long, knob, knob // 2, "#FFFFFF"),
                          (width - long - pad if is_on else pad, pad))
    return track


def render_icon(name: str, size: int, color_hex: str, *, bg_hex: str | None = None, scale: int = 4) -> Image.Image:
    """Draw crisp geometric vector icons matching SF Symbols without Emoji blur."""
    sz = max(10, int(size))
    ss = sz * scale
    bg = hex_to_rgba(bg_hex, 255) if bg_hex else (0, 0, 0, 0)
    img = Image.new("RGBA", (ss, ss), bg)
    d = ImageDraw.Draw(img)
    col = hex_to_rgba(color_hex, 255)
    lw = max(2, int(round(ss * 0.085)))

    def p(x: float, y: float) -> tuple[float, float]:
        return (x * ss, y * ss)

    if name == "pen":
        d.line([p(.14, .86), p(.20, .61), p(.68, .13), p(.77, .13), p(.88, .24),
                p(.88, .32), p(.40, .80), p(.14, .86)], fill=col, width=lw, joint="curve")
        d.line([p(.57, .25), p(.76, .44)], fill=col, width=lw)
    elif name == "key":
        d.ellipse([p(.03, .26), p(.50, .73)], outline=col, width=lw)
        d.line([p(.46, .50), p(.93, .50), p(.93, .68)], fill=col, width=lw)
        d.line([p(.74, .50), p(.74, .66)], fill=col, width=lw)
    elif name == "chevron":
        d.line([p(.18, .36), p(.5, .67), p(.82, .36)], fill=col, width=lw, joint="curve")
    elif name == "list":
        d.rounded_rectangle([p(.055, .13), p(.945, .87)], radius=ss * .14, outline=col, width=lw)
        for yy in (.39, .61):
            d.ellipse([p(.21, yy - .05), p(.31, yy + .05)], fill=col)
            d.line([p(.40, yy), p(.78, yy)], fill=col, width=lw)
    elif name == "gear":
        pts = []
        for i in range(8):
            for offset, radius in ((-.5, .355), (-.26, .355), (-.18, .455), (.18, .455), (.26, .355)):
                a = math.pi * (i + offset) / 4
                pts.append(p(.5 + math.cos(a) * radius, .5 + math.sin(a) * radius))
        d.line(pts + [pts[0]], width=lw, fill=col, joint="curve")
        d.ellipse([p(.34, .34), p(.66, .66)], outline=col, width=lw)
    elif name in ("history", "rerun"):
        d.arc([p(.12, .12), p(.88, .88)], start=-135, end=179, width=lw, fill=col)
        d.line([p(.12, .24), p(.12, .51), p(.36, .51)], fill=col, width=lw)
        if name == "history":
            d.line([p(.50, .29), p(.50, .53), p(.64, .63)], fill=col, width=lw)
    elif name == "lock":
        d.arc([p(.28, .06), p(.72, .58)], start=180, end=360, width=lw, fill=col)
        d.line([p(.32, .30), p(.32, .44)], fill=col, width=lw)
        d.line([p(.68, .30), p(.68, .44)], fill=col, width=lw)
        d.rounded_rectangle([p(.16, .40), p(.84, .92)], ss * .11, fill=col)
    elif name == "send":
        d.line([p(0.50, 0.78), p(0.50, 0.24)], fill=col, width=max(2, int(lw * 1.35)))
        d.line([p(0.26, 0.46), p(0.50, 0.22), p(0.74, 0.46)], fill=col, width=max(2, int(lw * 1.35)), joint="curve")
    elif name == "stop":
        d.rounded_rectangle([ss * 0.24, ss * 0.24, ss * 0.76, ss * 0.76], radius=int(ss * 0.10), fill=col)
    elif name == "waveform":
        for i, h in enumerate((.26, .58, .84, .46, .24)):
            x = .14 + .18 * i
            d.rounded_rectangle([p(x - .05, .5 - h / 2), p(x + .05, .5 + h / 2)], ss * .05, fill=col)
    elif name == "mic_off":
        d.rounded_rectangle([ss * 0.37, ss * 0.16, ss * 0.63, ss * 0.56], radius=int(ss * 0.13), outline=col, width=lw)
        d.arc([ss * 0.24, ss * 0.32, ss * 0.76, ss * 0.70], start=0, end=180, fill=col, width=lw)
        d.line([p(0.50, 0.70), p(0.50, 0.85)], fill=col, width=lw)
        d.line([p(0.20, 0.20), p(0.82, 0.82)], fill=col, width=max(2, int(lw * 1.1)))
    elif name == "shield":
        d.polygon([p(0.50, 0.14), p(0.82, 0.26), p(0.78, 0.58), p(0.50, 0.86), p(0.22, 0.58), p(0.18, 0.26)], outline=col, width=lw)
    elif name == "keyboard":
        d.rounded_rectangle([ss * 0.10, ss * 0.26, ss * 0.90, ss * 0.74], radius=int(ss * 0.10), outline=col, width=lw)
        for xx in (0.24, 0.40, 0.56, 0.72):
            d.rectangle([ss * xx, ss * 0.40, ss * (xx + 0.08), ss * 0.48], fill=col)
        d.rectangle([ss * 0.28, ss * 0.56, ss * 0.72, ss * 0.64], fill=col)
    elif name == "close":
        d.line([p(0.28, 0.28), p(0.72, 0.72)], fill=col, width=max(2, int(lw * 1.15)))
        d.line([p(0.72, 0.28), p(0.28, 0.72)], fill=col, width=max(2, int(lw * 1.15)))
    elif name == "warning":
        d.polygon([p(0.50, 0.16), p(0.88, 0.82), p(0.12, 0.82)], outline=col, width=lw)
        d.line([p(0.50, 0.40), p(0.50, 0.62)], fill=col, width=lw)
        d.ellipse([ss * 0.46, ss * 0.68, ss * 0.54, ss * 0.76], fill=col)

    return img.resize((sz, sz), Image.Resampling.LANCZOS)


def render_status_orb(
    diameter: int,
    *,
    done: bool = False,
    monochrome: bool = False,
    dark: bool = True,
    bg_hex: str | None = None,
    scale: int = 3,
) -> Image.Image:
    """Glacier or monochrome black/white frosted glass orb mirroring macOS SkydiveCaptions StatusOrb."""
    d_px = max(16, int(diameter))
    ss = d_px * scale
    img = Image.new("RGBA", (ss, ss), hex_to_rgba(bg_hex, 255) if bg_hex else (0, 0, 0, 0))
    px = img.load()
    cx, cy = ss * 0.34, ss * 0.26
    r_max = ss * 0.50
    if monochrome:
        stops = (
            [(0.0, (255, 255, 255, 255)), (0.45, (205, 210, 218, 255)), (0.78, (118, 124, 134, 255)), (1.0, (54, 58, 66, 255))]
            if dark
            else [(0.0, (255, 255, 255, 255)), (0.38, (218, 222, 228, 255)), (0.74, (132, 138, 148, 255)), (1.0, (36, 40, 48, 255))]
        )
    else:
        stops = (
            [(0.0, (167, 243, 208, 255)), (0.45, (52, 211, 153, 255)), (1.0, (5, 150, 105, 255))]
            if done
            else [(0.0, (240, 253, 255, 255)), (0.38, (125, 211, 252, 255)), (0.76, (14, 165, 233, 255)), (1.0, (3, 105, 161, 255))]
        )
    center = ss * 0.5
    for y in range(ss):
        for x in range(ss):
            dist_c = math.hypot(x - center, y - center)
            if dist_c > r_max:
                continue
            t = min(1.0, math.hypot(x - cx, y - cy) / (ss * 0.85))
            col = stops[-1][1]
            for (t0, c0), (t1, c1) in zip(stops, stops[1:]):
                if t0 <= t <= t1:
                    col = lerp_rgba(c0, c1, (t - t0) / max(1e-6, t1 - t0))
                    break
            if dist_c > r_max - 1.5:
                alpha = max(0.0, min(1.0, r_max - dist_c))
                col = (col[0], col[1], col[2], int(round(col[3] * alpha)))
            px[x, y] = col
    if done:
        dr = ImageDraw.Draw(img)
        lw = max(2, int(round(ss * 0.10)))
        dr.line([(ss * 0.28, ss * 0.52), (ss * 0.43, ss * 0.67), (ss * 0.73, ss * 0.35)], fill=(255, 255, 255, 255), width=lw, joint="curve")
    return img.resize((d_px, d_px), Image.Resampling.LANCZOS)


def render_virtual_cursor(scale_f: float = 1.0, *, is_click: bool = False) -> Image.Image:
    """Draw a virtual pointer with a click halo and an indigo AI badge."""
    ss = 3
    w = max(56, int(round(62 * scale_f)))
    h = max(44, int(round(46 * scale_f)))
    sw, sh = w * ss, h * ss
    img = Image.new("RGBA", (sw, sh))
    d = ImageDraw.Draw(img)
    s = scale_f * ss

    if is_click:
        d.ellipse([2 * s, 2 * s, 28 * s, 28 * s], outline=hex_to_rgba("#6366F1", 255), width=max(2, int(2 * s)))

    ox, oy = 14 * s, 14 * s
    pts = [(ox, oy), (ox + 16 * s, oy + 9.5 * s), (ox + 8.8 * s, oy + 11 * s), (ox + 6 * s, oy + 18 * s)]
    d.polygon(pts, fill=hex_to_rgba("#38BDF8" if is_click else "#6366F1", 255), outline=(255, 255, 255, 255))

    bx0, by0, bx1, by1 = int(28 * s), int(24 * s), int(54 * s), int(40 * s)
    d.rounded_rectangle([bx0, by0, bx1, by1], radius=(by1 - by0) // 2, fill="#4F46E5")
    font = load_pil_font(max(9, int(round(9.5 * s))), bold=True)
    bbox = d.textbbox((0, 0), "AI", font=font)
    tw, th = bbox[2] - bbox[0], bbox[3] - bbox[1]
    d.text((bx0 + (bx1 - bx0 - tw) / 2, by0 + (by1 - by0 - th) / 2 - bbox[1]), "AI", fill=(255, 255, 255, 255), font=font)
    return img.resize((w, h), Image.Resampling.LANCZOS)


def load_brand_logo(size: int, *, bg_hex: str | None = None) -> Image.Image:
    sz = max(16, int(size))
    here = Path(__file__).resolve().parent
    for cand in (here.parent / "assets" / "logo.png", here / "logo.png"):
        if cand.is_file():
            try:
                im = Image.open(cand).convert("RGBA").resize((sz, sz), Image.Resampling.LANCZOS)
                if bg_hex:
                    base = Image.new("RGBA", (sz, sz), hex_to_rgba(bg_hex, 255))
                    base.alpha_composite(im)
                    return base
                return im
            except Exception:
                pass
    return render_status_orb(sz, done=False, bg_hex=bg_hex)
