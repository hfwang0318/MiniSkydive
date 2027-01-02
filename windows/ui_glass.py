"""Windows 11 compositor backdrop for the Tk companion.

The system renders a HostBackdropBrush into a separate, non-interactive window.
This keeps native text input and Tk's color-keyed corners intact. No desktop
images or capture polling are needed. The flat material works without WinRT.
"""
from __future__ import annotations

import atexit
import ctypes as ct
import logging
import sys
import threading
from ctypes import wintypes as wt
from functools import lru_cache
from uuid import UUID

P, F, U = ct.c_void_p, ct.c_float, ct.c_uint32


class _DispatcherQueueOptions(ct.Structure):
    _fields_ = [("dwSize", U), ("threadType", ct.c_int), ("apartmentType", ct.c_int)]


@lru_cache(maxsize=3)
def _native(name):
    """Private DLLs avoid changing ctypes.windll prototypes in other modules."""
    dll = ct.WinDLL(name, use_last_error=True)
    H, D, I, B = wt.HWND, wt.DWORD, ct.c_int, wt.BOOL

    def bind(symbol, result, *args):
        fn = getattr(dll, symbol)
        fn.argtypes, fn.restype = list(args), result

    if name == "user32":
        bind("GetAncestor", H, H, wt.UINT)
        bind("IsWindow", B, H)
        bind("GetWindowLongW", wt.LONG, H, I)
        bind("SetWindowLongW", wt.LONG, H, I, wt.LONG)
        bind("SetWindowPos", B, H, H, I, I, I, I, wt.UINT)
        bind("SetWindowDisplayAffinity", B, H, D)
        bind("GetWindowDisplayAffinity", B, H, ct.POINTER(D))
        bind("SetLayeredWindowAttributes", B, H, wt.COLORREF, ct.c_ubyte, D)
        bind("CreateWindowExW", H, D, wt.LPCWSTR, wt.LPCWSTR, D, I, I, I, I, H, wt.HMENU, wt.HINSTANCE, P)
        for fn in ("IsWindowVisible", "IsIconic", "DestroyWindow"):
            bind(fn, B, H)
        for fn in ("GetWindowRect", "GetClientRect"):
            bind(fn, B, H, ct.POINTER(wt.RECT))
        bind("ClientToScreen", B, H, ct.POINTER(wt.POINT))
        bind("GetWindowTextW", I, H, wt.LPWSTR, I)
        bind("GetDC", wt.HDC, H)
        bind("ReleaseDC", I, H, wt.HDC)
        bind("PrintWindow", B, H, wt.HDC, wt.UINT)
        bind("UpdateLayeredWindow", B, H, wt.HDC, P, P, wt.HDC, P, wt.COLORREF, P, D)
        bind("SystemParametersInfoW", B, wt.UINT, wt.UINT, P, wt.UINT)
        bind("SetWindowRgn", I, H, wt.HRGN, B)
        if hasattr(dll, "GetDpiForWindow"):
            bind("GetDpiForWindow", wt.UINT, H)
        if hasattr(dll, "GetDpiForSystem"):
            bind("GetDpiForSystem", wt.UINT)
    elif name == "gdi32":
        bind("CreateCompatibleDC", wt.HDC, wt.HDC)
        bind("CreateDIBSection", P, wt.HDC, P, wt.UINT, ct.POINTER(P), wt.HANDLE, D)
        bind("SelectObject", P, wt.HDC, P)
        bind("BitBlt", B, wt.HDC, I, I, I, I, wt.HDC, I, I, D)
        bind("GdiFlush", B)
        bind("DeleteDC", B, wt.HDC)
        bind("DeleteObject", B, P)
        bind("CreateRoundRectRgn", wt.HRGN, I, I, I, I, I, I)
    else:
        bind("DwmSetWindowAttribute", wt.LONG, H, D, P, D)
        bind("DwmGetWindowAttribute", wt.LONG, H, D, P, D)
    return dll


def user32():
    # Non-Windows test hosts supply a simulated user32 without WinDLL.
    if isinstance(ct.windll, ct.LibraryLoader):
        return _native("user32")
    return ct.windll.user32


def hwnd_of(win):
    """GA_ROOT finds Tk's wrapper without following an owned popup to the bar."""
    child = win.winfo_id()
    if not child:
        return 0
    user = user32()
    owner = user.GetAncestor(child, 2)
    if not isinstance(owner, (int, type(None))):  # legacy test doubles
        owner = user.GetParent(child)
    return owner if owner and user.IsWindow(owner) else 0


def add_window_styles(hwnd, required):
    user = user32()
    if hasattr(ct, "set_last_error"):
        ct.set_last_error(0)
    style = user.GetWindowLongW(hwnd, -20)
    if not style and hasattr(ct, "get_last_error") and ct.get_last_error():
        raise ct.WinError(ct.get_last_error())
    if hasattr(ct, "set_last_error"):
        ct.set_last_error(0)
    previous = user.SetWindowLongW(hwnd, -20, style | required)
    if not previous and hasattr(ct, "get_last_error") and ct.get_last_error():
        raise ct.WinError(ct.get_last_error())
    if user.GetWindowLongW(hwnd, -20) & required != required:
        raise OSError("Window style verification failed")


class _Size(ct.Structure):
    _fields_ = [("x", F), ("y", F)]


class _Offset(ct.Structure):
    _fields_ = [("x", F), ("y", F), ("z", F)]


def _invoke(ptr, slot, *args):
    """Call a typed WinRT ABI method. HRESULT failures raise OSError."""
    address = ct.cast(ptr, ct.POINTER(ct.POINTER(P))).contents[slot]
    call = ct.WINFUNCTYPE(ct.HRESULT, P, *(type(arg) for arg in args))(address)
    call(ptr, *args)


def _release(ptr):
    address = ct.cast(ptr, ct.POINTER(ct.POINTER(P))).contents[2]
    ct.WINFUNCTYPE(U, P)(address)(ptr)


class _Refs:
    """Own the temporary COM references for one operation on the Tk thread."""
    def __init__(self):
        self.items = []

    def out(self):
        self.items.append(P())
        return ct.pointer(self.items[-1])

    def query(self, ptr, iid):
        guid = (ct.c_ubyte * 16).from_buffer_copy(UUID(iid).bytes_le)
        out = self.out()
        _invoke(ptr, 0, ct.pointer(guid), out)
        return out.contents

    def create(self, ptr, slot, *args):
        out = self.out()
        _invoke(ptr, slot, *args, out)
        return out.contents

    def close(self):
        for ptr in reversed(self.items):
            if ptr:
                _release(ptr)
        self.items.clear()


class _Engine:
    def __init__(self):
        self.refs = refs = _Refs()
        try:
            self._start(refs)
        except (OSError, AttributeError, ct.ArgumentError):
            refs.close()
            raise

    def _start(self, refs):
        native = ct.WinDLL("combase")
        native.RoInitialize.restype = ct.HRESULT
        native.RoInitialize(0)  # RO_INIT_SINGLETHREADED, on the Tk UI thread
        atexit.register(native.RoUninitialize)
        controller = ct.WinDLL("CoreMessaging").CreateDispatcherQueueController
        controller.restype = ct.HRESULT
        controller.argtypes = [_DispatcherQueueOptions, ct.POINTER(P)]
        options = _DispatcherQueueOptions(ct.sizeof(_DispatcherQueueOptions), 2, 2)  # current thread, STA
        controller(options, refs.out())
        name = "Windows.UI.Composition.Compositor"
        string = P()
        native.WindowsCreateString.restype = ct.HRESULT
        native.WindowsCreateString(name, len(name), ct.byref(string))
        try:
            native.RoActivateInstance.restype = ct.HRESULT
            comp = refs.out()
            native.RoActivateInstance(string, comp)
        finally:
            native.WindowsDeleteString(string)
        # Windows.UI.Composition interfaces from the Windows SDK.
        self.base = refs.query(comp.contents, "b403ca50-7f8c-4e83-985f-cc45060036d8")  # ICompositor
        self.v2 = refs.query(comp.contents, "735081dc-5e24-45da-a38f-e32cc349a9a0")
        v3 = refs.query(comp.contents, "c9dd8ef0-6eb1-4e3c-a658-675d9c64d4ab")
        self.v7 = refs.query(comp.contents, "d3483fad-9a12-53ba-bfc8-88b7ff7977c6")
        self.desktop = refs.query(comp.contents, "29e691fa-4567-4dca-b319-d0f207eb6807")
        brush = refs.create(v3, 6)  # CreateHostBackdropBrush
        self.brush = refs.query(brush, "ab0d7608-30c0-40e9-b568-b60a6bd1fb46")  # ICompositionBrush


class _Lens:
    """Refract a live, blurred DWM surface. No desktop pixels enter the app."""

    def __init__(self, panel, source, children, shadow):
        self.shadow = shadow
        refs, engine = panel.refs, panel.engine
        self.surface = refs.create(source, 6)
        _invoke(self.surface, 7, panel.visual)
        image = refs.query(self.surface, "1527540d-42c7-47a6-a408-668f79a90dfb")
        self.layers = []
        self.tints = []
        self.phase = 0
        self.bend = (0., 0.)
        self.extra = max(3, round(panel.radius * .135))

        def sprite(brush):
            node = refs.create(engine.base, 22)
            _invoke(node, 7, refs.query(brush, "ab0d7608-30c0-40e9-b568-b60a6bd1fb46"))
            visual = refs.query(node, "117e202d-a859-4c89-873b-c2aa566788e3")
            _invoke(children, 9, visual)
            return visual

        # Only the first few bands are exposed outside the hit-tested Tk area.
        # The last band is the unmodified, continuously updating host backdrop.
        outer = min(self.extra, 6)
        steps = outer + 6
        for i in range(steps + 1):
            transform = None
            brush = engine.brush
            if i < steps:
                brush = refs.create(engine.base, 24, image)
                _invoke(brush, 11, U(1))  # CompositionStretch.Fill
                transform = refs.query(brush, "d27174d5-64f5-4692-9dc7-71b61d7e5880")
            nodes = [sprite(brush)]
            if i == outer:
                _invoke(nodes[0], 11, U(2))  # Hard border matches the Tk color key
            if i == 0:
                self.glints = self._glints(engine, refs)
                nodes.append(sprite(self.glints))
            elif i < outer:
                color = refs.create(engine.base, 8, U(0))
                self.tints.append(color)
                nodes.append(sprite(color))
            self.layers.append((nodes, transform, i / steps))
        self.center = self.layers[-1][0][0]

    @staticmethod
    def _glints(engine, refs):
        # Project two narrow patches of sky light across opposite shoulders.
        v4 = refs.query(engine.base, "ae47e78a-7910-4425-a482-a05b758adce9")
        brush = refs.create(v4, 8)  # CreateLinearGradientBrush
        gradient = refs.query(brush, "1d9709e0-ffc6-4c0e-a9ab-34144d4c9098")
        stops = refs.create(gradient, 10)
        vector = refs.query(stops, "bf2e107e-f3db-56cd-91ed-c1129406d552")
        for pos, strength in ((0, .57), (.055, .73), (.18, .08), (.36, .02),
                              (.56, .065), (.75, .025), (.93, .37), (1, .72)):
            _invoke(vector, 13, refs.create(v4, 7, F(pos), U(0xfffffc00 | round(255 * strength))))
        return brush

    def tint(self, fill, opacity):
        red, green, blue = bytes.fromhex(fill[1:])
        # A full-strength drop shadow leaves a grey band under white glass.
        _invoke(self.shadow, 15, F(.14 if min(red, green, blue) > 180 else .22))
        rgb = red << 8 | green << 16 | blue << 24
        for i, color in enumerate(self.tints, 1):
            k = i / len(self.tints)
            alpha = round(255 * opacity * (.10 + .90 * (1 - (1 - k)**1.32)))
            _invoke(color, 7, U(rgb | alpha))

    def resize(self, panel, refs, w, h, r):
        _invoke(self.surface, 11, _Size(w, h))
        # Gradient endpoints are relative, but projection uses physical pixels.
        # Weight x and y equally on both the wide bar and the shorter cards.
        dx = 2 * h**2 / (w**2 + h**2)
        _invoke(self.glints, 7, _Size(dx, 2 - dx))
        for i, (nodes, transform, t) in enumerate(self.layers):
            # Use the exact Tk boundary for the transition to the inner layers.
            outer = len(self.tints) + 1
            if i <= outer:
                inset = self.extra * i / outer
            else:
                inset = self.extra + min(r * .22, (r - self.extra) * .7) * (i - outer) / (len(self.layers) - 1 - outer)
            width, height = w - 2 * inset, h - 2 * inset
            corner = _Size(r - inset, r - inset)
            clip = refs.create(panel.engine.v7, 10, F(0), F(0), F(width), F(height),
                               corner, corner, corner, corner)
            geometry = refs.query(clip, "1ccd2a52-cfc7-4ace-9983-146bb8eb6a3c")
            for visual in nodes:
                _invoke(visual, 15, geometry)
                _invoke(visual, 36, _Size(width, height))
                _invoke(visual, 21, _Offset(inset, inset, 0))
            if transform:
                # A quadratic profile flattens to 1:1 scale at the frosted center.
                curve = (1 - t)**2
                _invoke(transform, 9, _Size(width / 2, height / 2))
                _invoke(transform, 17, _Size((w + min(w * .45, r * 7.8) * curve) / width,
                                             (h + r * 4 * curve) / height))

    def refresh(self):
        # VisualSurface caches the previous desktop until its source changes.
        # A subpixel origin change invalidates that cache without reading pixels.
        self.phase = 1 - self.phase
        _invoke(self.surface, 9, _Size(self.phase / 64, 0))

    def tilt(self, x, y):
        if (x, y) == self.bend:
            return
        self.bend = x, y
        # Let the light patches travel over the curved surface with the tilt.
        _invoke(self.glints, 9, _Size(0, min(.23, max(-.23, (x + y) / 170))))
        for _, transform, t in self.layers:
            if transform:
                weight = (1 - t)**2
                _invoke(transform, 11, _Size(x * weight, y * weight))


def _ink_alpha(image):
    """Extract coverage from Tk's black matte. Add contrast only under the ink."""
    from PIL import ImageChops, ImageFilter

    blue, green, red, _ = image.split()
    coverage = ImageChops.lighter(ImageChops.lighter(blue, green), red)
    # Concentrate a small contact shadow around glyphs. A uniform dimming
    # layer would wash out the background even where there are no controls.
    shadow = coverage.point(lambda v: min(255, max(0, (v - 72) * 2)))
    # A short contact shadow preserves the fine strokes of white text.
    # Offset it slightly downwards, with no dark halo above a line of type.
    shadow = shadow.filter(ImageFilter.GaussianBlur(1.4)).point(lambda v: min(150, v * 1.28))
    lower = ImageChops.offset(shadow, 0, 1)
    lower.paste(0, (0, 0, image.width, 1))
    return ImageChops.screen(coverage, ImageChops.blend(shadow, lower, .4))


class _Ink:
    """Keep Tk's input window in front, at low opacity, for native hit testing.

    The non-interactive layer directly beneath it restores the controls at
    per-pixel opacity. Only the app's own layered window DC is used as a source.
    """
    def __init__(self, owner, exclude, framed):
        self.framed = framed
        self.owner = owner
        self.size = self.previous = self.bitmap = self.hwnd = None
        self.bits = P()
        user, gdi = user32(), _native("gdi32")
        self.user, self.gdi = user, gdi
        self.dc = P(gdi.CreateCompatibleDC(None))
        if not self.dc:
            raise ct.WinError(ct.get_last_error())
        # WS_EX_LAYERED | TRANSPARENT | TOOLWINDOW | NOACTIVATE | TOPMOST
        self.hwnd = user.CreateWindowExW(0x080800A8, "Static", "", 0x80000000,
                                         0, 0, 1, 1, None, None, None, None)
        if not self.hwnd or (exclude and not user.SetWindowDisplayAffinity(P(self.hwnd), 0x11)):
            self.close()
            raise ct.WinError(ct.get_last_error())

    def sync(self, x, y, w, h):
        rect, point = wt.RECT(), wt.POINT()
        if not self.user.GetWindowRect(P(self.owner), ct.byref(rect)):
            raise ct.WinError(ct.get_last_error())
        if not self.user.ClientToScreen(P(self.owner), ct.byref(point)):
            raise ct.WinError(ct.get_last_error())
        self.client = point.x - rect.left, point.y - rect.top
        self.origin = wt.POINT(x - rect.left, y - rect.top)
        self.visible = wt.SIZE(w, h)
        width, height = rect.right - rect.left, rect.bottom - rect.top
        if self.size != (width, height):
            header = (ct.c_int32 * 10)(40, width, -height, 0x200001)  # top-down, 32 bpp
            bitmap = P(self.gdi.CreateDIBSection(self.dc, ct.byref(header), 0, ct.byref(self.bits), None, 0))
            if not bitmap:
                raise ct.WinError(ct.get_last_error())
            old = self.gdi.SelectObject(self.dc, bitmap)
            if not old:
                self.gdi.DeleteObject(bitmap)
                raise ct.WinError(ct.get_last_error())
            if self.bitmap:
                self.gdi.DeleteObject(P(old))
            self.bitmap = bitmap
            self.size = width, height
            self.previous = None
        if not self.user.SetWindowPos(P(self.hwnd), P(self.owner), x, y, w, h, 0x50):
            raise ct.WinError(ct.get_last_error())

    def title_changed(self):
        title = ct.create_unicode_buffer(256)
        self.user.GetWindowTextW(P(self.owner), title, len(title))
        changed = getattr(self, "title", None) != title.value
        self.title = title.value
        return changed

    def paint(self):
        from PIL import Image

        user, gdi = self.user, self.gdi
        owner = P(self.owner)
        if not owner or not user.IsWindowVisible(owner) or user.IsIconic(owner):
            raise OSError("Clear glass owner is not visible")
        if not user.GetWindowLongW(owner, -20) & 0x80000:  # Only read our redirected, layered client.
            raise OSError("Window is not layered")
        if self.framed and (self.title_changed() or self.previous is None):
            # PW_RENDERFULLCONTENT includes the native caption controls. Keep
            # the frame cached, and refresh only the Tk client on subsequent ticks.
            if not self.user.PrintWindow(P(self.owner), self.dc, 2):
                raise ct.WinError(ct.get_last_error())
        client = wt.RECT()
        if not user.GetClientRect(owner, ct.byref(client)):
            raise ct.WinError(ct.get_last_error())
        source = P(user.GetDC(owner))
        if not source:
            raise ct.WinError(ct.get_last_error())
        w, h = self.size
        try:
            if not gdi.BitBlt(self.dc, *self.client, client.right, client.bottom, source, 0, 0, 0x00CC0020):
                raise ct.WinError(ct.get_last_error())
            if not gdi.GdiFlush():
                raise ct.WinError(ct.get_last_error())
        finally:
            user.ReleaseDC(owner, source)
        pixels = ct.string_at(self.bits, w * h * 4)
        if pixels == self.previous:
            return
        self.previous = pixels
        # The channels are already premultiplied on black. Preserve DIB order.
        layer = Image.frombytes("RGBA", (w, h), pixels)
        alpha = _ink_alpha(layer)
        if alpha.getextrema()[1] < 32 or alpha.getextrema()[0] == 255:
            raise OSError("Clear glass controls are blank")
        layer.putalpha(alpha)
        ct.memmove(self.bits, layer.tobytes(), len(pixels))
        mix = (ct.c_ubyte * 4)(0, 0, 255, 1)
        if not user.UpdateLayeredWindow(P(self.hwnd), None, None, ct.byref(self.visible),
                                        self.dc, ct.byref(self.origin), 0, ct.byref(mix), 2):
            raise ct.WinError(ct.get_last_error())
        if self.framed:
            # Preserve the original frame bytes for the next dirty check.
            ct.memmove(self.bits, pixels, len(pixels))

    def close(self):
        if self.hwnd:
            self.user.DestroyWindow(P(self.hwnd))
        self.gdi.DeleteDC(self.dc)
        if self.bitmap:
            self.gdi.DeleteObject(self.bitmap)
        self.previous = None


class _Surface:
    def __init__(self, engine, owner, radius, pad=0, *, refract=False):
        self.engine = engine
        self.ink = self.opacity = self.fill = None
        self.frost = None
        self.frost_enabled = False
        self.owner = owner
        self.radius = radius
        self.pad = pad
        self.refs = refs = _Refs()
        user = user32()
        # NOREDIRECTIONBITMAP, NOACTIVATE, TOOLWINDOW, TRANSPARENT, TOPMOST.
        self.hwnd = user.CreateWindowExW(0x082000A8, "Static", "", 0x80000000, 0, 0, 1, 1,
                                         None, None, None, None)
        if not self.hwnd:
            raise ct.WinError(ct.get_last_error())
        try:
            # Hit testing must also pass through the area outside the rounded clip.
            add_window_styles(self.hwnd, 0x80020)
            if not user.SetLayeredWindowAttributes(P(self.hwnd), 0, 255, 2):
                raise ct.WinError(ct.get_last_error())
            enable = wt.BOOL(1)
            if _native("dwmapi").DwmSetWindowAttribute(self.hwnd, 17, ct.byref(enable), 4):
                raise OSError("DWMWA_USE_HOSTBACKDROPBRUSH failed")
            # CreateDesktopWindowTarget and its child sprite on the Tk message loop.
            desktop_target = refs.create(engine.desktop, 3, P(self.hwnd), wt.BOOL(0))
            self.target = refs.query(desktop_target, "a1bea8ba-d726-4663-8129-6b5e7927ffa6")
            sprite = refs.create(engine.base, 22)  # CreateSpriteVisual
            self.visual = refs.query(sprite, "117e202d-a859-4c89-873b-c2aa566788e3")
            _invoke(sprite, 7, engine.brush)  # ISpriteVisual.Brush
            root = refs.create(engine.base, 22)
            self.root = refs.query(root, "117e202d-a859-4c89-873b-c2aa566788e3")
            _invoke(self.root, 21, _Offset(pad, pad, 0))
            container = refs.query(root, "02f6bc74-ed20-4773-afe6-d49b4a93db32")
            children = refs.create(container, 6)
            # Use a clipped white-alpha visual as the shadow mask. A default drop
            # shadow follows the rectangular HWND, including the transparent corners.
            mask = refs.create(engine.base, 22)
            color = refs.create(engine.base, 8, U(0x000000ff))
            _invoke(mask, 7, refs.query(color, "ab0d7608-30c0-40e9-b568-b60a6bd1fb46"))
            self.mask = refs.query(mask, "117e202d-a859-4c89-873b-c2aa566788e3")
            source = refs.query(engine.base, "cfa1658b-0123-4551-8891-89bdcc40322b")
            self.silhouette = refs.create(source, 6)
            _invoke(self.silhouette, 7, self.mask)
            image = refs.query(self.silhouette, "1527540d-42c7-47a6-a408-668f79a90dfb")
            brush = refs.create(engine.base, 24, image)
            _invoke(children, 9, self.visual)
            shadow = refs.create(engine.v2, 10)
            _invoke(shadow, 7, F(pad * .80))  # BlurRadius
            _invoke(shadow, 13, _Offset(0, pad * .26, 0))
            _invoke(shadow, 15, F(.22))
            self.lens = _Lens(self, source, children, shadow) if refract else None
            _invoke(shadow, 11, refs.query(brush, "ab0d7608-30c0-40e9-b568-b60a6bd1fb46"))
            _invoke(refs.query(root, "588c9664-997a-4850-91fe-53cb58f81ce9"), 7,
                    refs.query(shadow, "329e52e2-4335-49cc-b14a-37782d10f0c4"))
            _invoke(self.target, 7, self.root)  # ICompositionTarget.Root
            self.size = None
        except (OSError, AttributeError, ct.ArgumentError):
            self.close()
            raise

    def _create_frost(self):
        """Diffuse only the clear material, inside its existing rounded clip."""
        refs = self.refs
        center = self.lens.center if self.lens else self.visual
        container = refs.query(center, "02f6bc74-ed20-4773-afe6-d49b4a93db32")
        children = refs.create(container, 6)
        group = refs.create(self.engine.base, 9)
        self.frost = refs.query(group, "117e202d-a859-4c89-873b-c2aa566788e3")
        members = refs.create(group, 6)
        # The host blur uses physical pixels. Sample just beyond the clip so
        # shifted copies cover even the corners without darkening the edges.
        spread = 19
        self.frost_pad = pad = spread + 1
        base = refs.create(self.engine.base, 22)
        _invoke(base, 7, self.engine.brush)
        self.frost_base = refs.query(base, "117e202d-a859-4c89-873b-c2aa566788e3")
        _invoke(self.frost_base, 21, _Offset(-pad, -pad, 0))
        _invoke(members, 9, self.frost_base)
        source = refs.query(self.engine.base, "cfa1658b-0123-4551-8891-89bdcc40322b")
        self.frost_source = refs.create(source, 6)
        _invoke(self.frost_source, 7, self.frost_base)
        self.phase = 0
        image = refs.query(self.frost_source, "1527540d-42c7-47a6-a408-668f79a90dfb")
        brush = refs.create(self.engine.base, 24, image)
        texture = refs.query(brush, "ab0d7608-30c0-40e9-b568-b60a6bd1fb46")
        self.samples = []
        # Successive 1/n source-over blends give the center and all four
        # diagonal samples equal weight. A uniform color stays unchanged.
        for n, (dx, dy) in enumerate(((-1, -1), (1, 1), (-1, 1), (1, -1)), 2):
            sprite = refs.create(self.engine.base, 22)
            _invoke(sprite, 7, texture)
            visual = refs.query(sprite, "117e202d-a859-4c89-873b-c2aa566788e3")
            _invoke(visual, 21, _Offset(dx * spread - pad, dy * spread - pad, 0))
            _invoke(visual, 23, F(1 / n))
            _invoke(members, 9, visual)
            self.samples.append(visual)
        _invoke(children, 9, self.frost)

    def refresh(self):
        if self.lens:
            self.lens.refresh()
        if self.frost_enabled:
            self.phase = 1 - self.phase
            _invoke(self.frost_source, 9, _Size(self.phase / 64, 0))

    def sync(self, x, y, w, h):
        if self.ink:
            self.ink.sync(x, y, w, h)
        if bool(self.ink) != self.frost_enabled:
            if not self.frost:
                self._create_frost()
            self.frost_enabled = bool(self.ink)
            _invoke(self.frost, 19, ct.c_bool(self.frost_enabled))
            self.size = None
        extra = self.lens.extra if self.lens else 0
        x, y, w, h = x - extra, y - extra, w + 2*extra, h + 2*extra
        if (w, h) != self.size:
            refs = _Refs()
            try:
                _invoke(self.root, 36, _Size(w, h))
                _invoke(self.visual, 36, _Size(w, h))  # IVisual.Size
                r = min(self.radius + extra, h / 2, w / 2)
                v = _Size(r, r)
                clip = refs.create(self.engine.v7, 10, F(0), F(0), F(w), F(h), v, v, v, v)
                geometry = refs.query(clip, "1ccd2a52-cfc7-4ace-9983-146bb8eb6a3c")
                _invoke(self.visual, 15, geometry)  # IVisual.Clip
                _invoke(self.mask, 36, _Size(w, h))
                _invoke(self.mask, 15, geometry)
                _invoke(self.silhouette, 11, _Size(w, h))
                if self.lens:
                    self.lens.resize(self, refs, w, h, r)
                if self.frost_enabled:
                    extent = _Size(w + 2 * self.frost_pad, h + 2 * self.frost_pad)
                    _invoke(self.frost_base, 36, extent)
                    _invoke(self.frost_source, 11, extent)
                    _invoke(self.frost, 36, _Size(w, h))
                    for sample in self.samples:
                        _invoke(sample, 36, extent)
                self.size = w, h
            finally:
                refs.close()
        self.refresh()
        p = self.pad
        # Directly below the matching foreground, without activating or raising it.
        if not user32().SetWindowPos(P(self.hwnd), P(self.ink.hwnd if self.ink else self.owner), x - p, y - p,
                                             w + 2*p, h + 2*p, 0x50):
            raise ct.WinError(ct.get_last_error())

    def close(self):
        if self.ink:
            self.ink.close()
            self.ink = None
        self.refs.close()
        if self.hwnd:
            user32().DestroyWindow(P(self.hwnd))
            self.hwnd = None


_local = threading.local()


def _enabled():
    if sys.platform != "win32" or not hasattr(sys, "getwindowsversion"):
        return False
    if sys.getwindowsversion().build < 22000 or ct.sizeof(P) != 8:
        return False
    import winreg

    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER,
                            r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize") as key:
            if not winreg.QueryValueEx(key, "EnableTransparency")[0]:
                return False
    except OSError:
        pass
    # SPI_GETHIGHCONTRAST. Do not soften text when high contrast is requested.
    contrast = (U * 4)(16)
    user32().SystemParametersInfoW(0x42, 16, ct.byref(contrast), 0)
    return not (contrast[1] & 1)


def motion_enabled():
    if sys.platform != "win32":
        return False
    enabled = wt.BOOL()
    # SPI_GETCLIENTAREAANIMATION respects the system's reduced-motion setting.
    return bool(user32().SystemParametersInfoW(0x1042, 0, ct.byref(enabled), 0) and enabled.value)


def tint(win, fill, *, clear=False, opacity=None):
    """Switch material without replacing the Tk window or losing focus."""
    if not hasattr(win, "glass_sync"):
        return
    if opacity is None:
        opacity = win.glass_opacity
    if (win.glass_fill, win.glass_clear, win.glass_opacity) != (fill, clear, opacity):
        win.glass_fill, win.glass_clear, win.glass_opacity = fill, clear, opacity
        win.glass_sync()


def _exclude_tk_window(win):
    """Keep the interactive Tk owner out of captures even without glass."""
    def apply(event=None):
        if event is not None and event.widget is not win:
            return
        try:
            owner = hwnd_of(win)
            if not owner:
                return
            # WDA_EXCLUDEFROMCAPTURE leaves normal input and focus intact.
            user32().SetWindowDisplayAffinity(P(owner), 0x11)
        except (AttributeError, OSError):
            pass  # Best effort on systems without display affinity.

    win.bind("<Map>", apply, add="+")
    if win.winfo_ismapped():
        apply()


def attach(win, radius, pad, opacity, *, framed=False, exclude=False, fill=None, clear=False, native=True, on_fallback=None):
    """Keep the native glass and optional ink layer in step with a Tk window."""
    if exclude and sys.platform == "win32":
        _exclude_tk_window(win)
    if not native or not _enabled():
        if on_fallback:
            on_fallback()
        return
    user = user32()
    win.glass_surface = None
    win.glass_fill, win.glass_clear, win.glass_opacity = fill, clear, opacity
    disabled = False
    owner = None
    timer = None

    def release(event=None):
        nonlocal timer
        if event is not None and event.widget is not win:
            return
        if timer is not None:
            win.after_cancel(timer)
            timer = None
        if win.glass_surface:
            surface, win.glass_surface = win.glass_surface, None
            if event is not None and getattr(event, "type", None) == "18":  # Unmap
                win.attributes("-alpha", 1.0)
            surface.close()

    def fallback(exc):
        nonlocal disabled
        if disabled:
            return
        disabled = True
        logging.getLogger(__name__).warning("Native glass disabled (HWND %s): %s", owner, exc)
        win.attributes("-alpha", 1.0)
        release()
        if on_fallback:
            on_fallback()

    if not hasattr(_local, "engine"):
        try:
            _local.engine = _Engine()
            atexit.register(_local.engine.refs.close)
        except (OSError, AttributeError, ct.ArgumentError) as exc:
            _local.engine = None
            fallback(exc)
            return
    if _local.engine is None:
        if on_fallback:
            on_fallback()
        return

    def refresh():
        nonlocal timer
        timer = None
        surface = win.glass_surface
        if not surface:
            return
        try:
            if hwnd_of(win) != owner:
                raise OSError("Tk wrapper changed")
            surface.refresh()
            if win.glass_clear:
                surface.ink.paint()
            if win.glass_fill or win.glass_clear:
                interval = 60 if framed else 32
                timer = win.after(interval if win.glass_clear else 96, refresh)
        except (OSError, AttributeError, ct.ArgumentError) as exc:
            fallback(exc)

    def align(event=None):
        nonlocal timer, owner
        if disabled or (event is not None and event.widget is not win) or not win.winfo_ismapped():
            return
        try:
            current = hwnd_of(win)
            if not current or (win.glass_surface is not None and owner != current):
                raise OSError("Invalid or replaced Tk wrapper")
            owner = current
            bounds = wt.RECT()
            if framed:
                if _native("dwmapi").DwmGetWindowAttribute(owner, 9, ct.byref(bounds), ct.sizeof(bounds)):
                    raise OSError("DWM frame bounds unavailable")
            elif not user.GetWindowRect(owner, ct.byref(bounds)):
                raise OSError("GetWindowRect failed")
            w, h = bounds.right - bounds.left, bounds.bottom - bounds.top
            if min(w, h) < 2:
                if win.glass_surface:
                    raise OSError("Empty Tk window bounds")
                return
            if win.glass_surface is None:
                win.glass_surface = _Surface(_local.engine, owner, radius, pad, refract=bool(win.glass_fill))
                if exclude and not user.SetWindowDisplayAffinity(win.glass_surface.hwnd, 0x11):
                    raise OSError("Display affinity unavailable")
            surface = win.glass_surface
            alpha = .055 if win.glass_clear else win.glass_opacity
            if win.glass_fill and (surface.fill != win.glass_fill or surface.opacity != alpha):
                surface.lens.tint(win.glass_fill, alpha)
                surface.fill = win.glass_fill
            if win.glass_clear and not surface.ink:
                surface.ink = _Ink(owner, exclude, framed)
            elif not win.glass_clear and surface.ink is not None:
                surface.ink.close()
                surface.ink = None
            surface.sync(bounds.left, bounds.top, w, h)
            if win.glass_clear and surface.opacity != alpha:
                surface.ink.paint()
            if surface.opacity != alpha:
                surface.opacity = alpha
                win.attributes("-alpha", alpha)
                if timer is not None:
                    win.after_cancel(timer)
                    timer = None
            if timer is None and (win.glass_fill or win.glass_clear):
                refresh()
        except (OSError, AttributeError, ct.ArgumentError) as exc:
            fallback(exc)

    win.glass_sync = align
    for sequence in ("<Map>", "<Configure>", "<FocusIn>"):
        win.bind(sequence, align, add="+")
    for sequence in ("<Unmap>", "<Destroy>"):
        win.bind(sequence, release, add="+")
