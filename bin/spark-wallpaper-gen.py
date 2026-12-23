#!/usr/bin/python3
"""spark-wallpaper-gen.py: render a wallpaper from a spark-desktop palette.

usage: spark-wallpaper-gen.py --theme NAME --size WxH --seed N --out FILE.png [--style NAME] [-v]
       spark-wallpaper-gen.py --list-styles [-v]
       spark-wallpaper-gen.py --derive IMAGE --size WxH [--panel FILE] [--lock FILE] [-v]
       spark-wallpaper-gen.py --thumbs DIR --theme NAME --seed N --size WxH
                              [--style NAME...] [--image FILE] [-v]

Styles (`wallpaper_style` in a theme, or --style; aurora when a theme names none):

  aurora    curtains of light sweeping down to a mountain shore: a bright accent2 hem,
            accent rays that widen where the arc comes near, the sky mirrored in a lake
  dunes     backlit ranges under a setting sun: hazy far peaks around a valley, glowing
            mist, then long dark dunes; the crests near the sun catch the light
  waves     glossy ribbons of light that pinch together at a glow and fan out into the
            dark, each with a gloss line and a soft shadow on the one below
  nebula    a gas cloud across a star field: thin gas glows accent2, dense gas accent,
            the hottest knots near white, with dark dust drifting through it
  contours  a topographic map: hill-shaded relief, the summit glowing in the accent,
            thin minor lines and bolder index lines that shade from accent2 to accent

Every style uses only the theme's colours (bg_dark, bg, accent, accent2, fg, muted), has
one luminous focal point, keeps the band under the top bar dark and quiet, and stays
mostly dark, so windows and text sit calmly on top of it. Light is composited in linear
RGB, so glows add up the way light does; colour tints are mixed in sRGB, so a few
percent of a bright accent stays a few percent. The result gets a fine film grain that
also dithers away banding in the slow dark gradients.

Light themes (NAME-light) get the same scenes by day. The styles paint light onto dark; for
a light theme they do so in the colours' negatives, and the picture is inverted at the end:
the glow of the night becomes a wash of ink on pastel paper, a little darker than the
windows that lie on it. Where a scene needs more than that (no stars by day, a sun that is
not black) it asks pal.light.

Deterministic: the same theme, style, size and seed always give the same picture
(numpy's legacy RandomState stream is frozen across numpy versions), and layouts are
defined in screen heights, so a preview shows the picture the full render will. Big
fields are computed at low resolution and upscaled; the full-resolution passes run a
strip of rows at a time, so memory stays bounded at any size. 0.5-2 s at 3440x1440 on
the Spark. Needs numpy and Pillow: `spark-wallpaper` runs this with a Python that has
both (the uv venv, or /usr/bin/python3 with python3-numpy and python3-pil).
--list-styles needs neither.

--derive IMAGE writes the two pictures other parts of the desktop read (DESIGN.md 17.4):
--panel, a 640x1000 portrait crop around the focal point for the launcher's image panel,
and --lock, the picture filled to --size, softly blurred and darkened (the highlights
most; with --light washed out towards white instead) for the lock screen. The focal point comes from the PNG's `spark-focus` text chunk
(written by this script), else from where the picture is busiest.

--thumbs DIR draws the picker's cards (square crops around the focal point, rounded
corners) for every style, or the --style ones, plus --image as "image", and prints
`NAME<TAB>PATH` per card. Cards are cached under a hash of the palette, style, seed and
screen shape; the 60 most recently used survive.
"""

from __future__ import annotations

import argparse
import hashlib
import math
import os
import re
import sys
import time

SPARK = os.environ.get("SPARK_HOME") or os.path.expanduser("~/spark-desktop")
sys.path.insert(0, os.path.join(SPARK, "lib"))
import sparklib  # noqa: E402

try:
    import numpy as np
    from PIL import Image, ImageDraw
    from PIL.PngImagePlugin import PngInfo
except ImportError as exc:  # --list-styles works without them; rendering says so below
    np = None  # type: ignore[assignment]
    MISSING = str(exc)
else:
    MISSING = ""

# Bump when a style changes its look: spark-wallpaper then drops the renders an older
# version made (they are drawn again on use), and the picker's cards are keyed on it.
VERSION = 2
STRIP = 192          # rows per full-resolution pass: bounds memory at any screen size
CARD_PX = 232        # picker cards (square, = element-icon size in config/rofi/wallpaper.rasi)
CARD_RADIUS = 12     # their corner radius (the menus' block radius)

STYLES = {  # name -> one line for `spark-wallpaper styles -v`; renderers are in RENDER below
    "aurora": "curtains of light sweeping down to a mountain shore, mirrored in a lake",
    "dunes": "backlit ranges and glowing mist under a setting sun",
    "waves": "glossy ribbons that pinch together at a glow and fan out into the dark",
    "nebula": "a glowing gas cloud with drifting dust across a field of stars",
    "contours": "a topographic map with a glowing summit and accent index lines",
}
DEFAULT_STYLE = "aurora"

F32 = np.float32 if np is not None else float


# --- colour -------------------------------------------------------------------------

def hex_rgb(value: str) -> np.ndarray:
    """'#rrggbb' -> float32 sRGB array in 0..1."""
    if not re.fullmatch(r"#[0-9A-Fa-f]{6}", value or ""):
        raise ValueError(f"not a #rrggbb colour: {value!r}")
    return np.array([int(value[i:i + 2], 16) for i in (1, 3, 5)], dtype=F32) / F32(255.0)


def to_linear(c: np.ndarray) -> np.ndarray:
    c = np.asarray(c, dtype=np.float64)
    return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4).astype(F32)


def to_srgb(c: np.ndarray) -> np.ndarray:
    c = np.clip(np.asarray(c, dtype=np.float64), 0.0, 1.0)
    return np.where(c <= 0.0031308, c * 12.92, 1.055 * c ** (1 / 2.4) - 0.055).astype(F32)


def hue_apart(a: np.ndarray, b: np.ndarray) -> float:
    """Degrees between the hues of two sRGB colours."""
    def hue(c: np.ndarray) -> float:
        r, g, bl = (float(v) for v in c)
        return math.degrees(math.atan2(math.sqrt(3.0) * (g - bl), 2.0 * r - g - bl))
    return abs((hue(a) - hue(b) + 180.0) % 360.0 - 180.0)


def pastel(paper: np.ndarray, hue: np.ndarray, least: float, colour: float) -> np.ndarray:
    """PAPER tinted with HUE, just as bright: by LEAST, or as much more as an off-white paper
    needs to come out a pastel (COLOUR: the gap between its strongest and its weakest sRGB
    channel) and not a grey."""
    t = least
    while t < 0.30 and np.ptp(paper + (hue - paper) * F32(t)) < colour:
        t += 0.01
    out = paper + (hue - paper) * F32(t)
    return out * F32(paper.max() / out.max())


class Palette:
    """Theme colours as linear-light RGB, with fallbacks for sparse custom themes.

    light: the theme is a light one. Its colours are then the negatives (1 - sRGB) of what
    ends up in the picture, on a dark ground like every other theme's, and render() inverts
    the result. ink is the same palette the right way round, for what is painted as it is."""

    def __init__(self, theme: dict[str, str], negative: bool = True):
        self.srgb: dict[str, np.ndarray] = {}
        for key, value in theme.items():
            if re.fullmatch(r"#[0-9A-Fa-f]{6}", value or ""):
                self.srgb[key] = hex_rgb(value)
        name = theme.get("theme", "?")
        for need in ("bg", "accent"):
            if need not in self.srgb:
                raise KeyError(f"theme '{name}' has no {need} colour")
        self.light = bool(to_linear(self.srgb["bg"]) @ np.array([0.2126, 0.7152, 0.0722]) > 0.18)
        self.ink = self
        if self.light:
            # The paper: pastel, a step darker than the windows (bg), so they stand out on
            # it; bg is where the scenes shade it, bg_dark most of its surface. It is tinted
            # with accent2, or with the accent where accent2 would muddy it (teal on cream).
            c = self.srgb
            paper = c.get("bg_dark", c["bg"])
            hue = c.get("accent2", c["accent"])
            if np.ptp(paper) > 0.12 and hue_apart(paper, hue) > 90:
                hue = c["accent"]
            c["bg_dark"] = pastel(paper, hue, 0.07, 0.10)
            c["bg"] = pastel(paper, hue, 0.15, 0.17)
            if negative:
                self.ink = Palette(theme, negative=False)
                self.srgb = {key: F32(1.0) - value for key, value in c.items()}

    def s(self, *keys: str) -> np.ndarray:
        """sRGB of the first key the theme defines."""
        for key in keys:
            if key in self.srgb:
                return self.srgb[key]
        return self.srgb["bg"]

    def lin(self, *keys: str) -> np.ndarray:
        return to_linear(self.s(*keys))

    # the roles the styles use
    @property
    def bg_dark(self) -> np.ndarray:
        return self.lin("bg_dark", "bg")

    @property
    def bg(self) -> np.ndarray:
        return self.lin("bg")

    @property
    def accent(self) -> np.ndarray:
        return self.lin("accent")

    @property
    def accent2(self) -> np.ndarray:
        return self.lin("accent2", "accent")

    @property
    def fg(self) -> np.ndarray:
        return self.lin("fg", "fg_dim", "accent")

    @property
    def muted(self) -> np.ndarray:
        return self.lin("muted", "border", "fg_dim")


def mix(a, b, t):
    """a + (b - a) * t (colours, arrays or floats): a linear-light blend."""
    return a + (b - a) * t


def tint(a: np.ndarray, b: np.ndarray, t) -> np.ndarray:
    """Blend two linear colours as the eye sees it (in sRGB), back to linear. A few
    percent of a bright accent is a few percent here, not a glare as in linear light.
    t may be a scalar or an array (...x1) for gradients on low-resolution fields."""
    sa, sb = to_srgb(a), to_srgb(b)
    return to_linear(sa + (sb - sa) * np.asarray(t, dtype=F32))


def lift(c: np.ndarray, toward: np.ndarray, t: float) -> np.ndarray:
    """A colour moved part of the way toward another one (used to brighten cores)."""
    return (c + (toward - c) * F32(t)).astype(F32)


# --- noise and fields ---------------------------------------------------------------

class Perlin:
    """2-D gradient noise vectorised over numpy arrays (lattice period 256)."""

    def __init__(self, rng: np.random.RandomState):
        perm = rng.permutation(256)
        self.perm = np.concatenate([perm, perm]).astype(np.int32)
        angle = rng.uniform(0.0, 2.0 * np.pi, 256)
        self.gx = np.cos(angle).astype(F32)
        self.gy = np.sin(angle).astype(F32)

    def __call__(self, x: np.ndarray, y: np.ndarray) -> np.ndarray:
        x = np.asarray(x, dtype=F32)
        y = np.asarray(y, dtype=F32)
        x0, y0 = np.floor(x), np.floor(y)
        fx, fy = x - x0, y - y0
        xi, yi = x0.astype(np.int32) & 255, y0.astype(np.int32) & 255
        p, gx, gy = self.perm, self.gx, self.gy
        a, b = p[xi], p[xi + 1]
        h00, h01, h10, h11 = p[a + yi], p[a + yi + 1], p[b + yi], p[b + yi + 1]
        d00 = gx[h00] * fx + gy[h00] * fy
        d10 = gx[h10] * (fx - 1) + gy[h10] * fy
        d01 = gx[h01] * fx + gy[h01] * (fy - 1)
        d11 = gx[h11] * (fx - 1) + gy[h11] * (fy - 1)
        u = fx * fx * fx * (fx * (fx * 6 - 15) + 10)   # quintic fade: smooth slopes
        v = fy * fy * fy * (fy * (fy * 6 - 15) + 10)
        top = d00 + u * (d10 - d00)
        bottom = d01 + u * (d11 - d01)
        return (top + v * (bottom - top)) * F32(1.41421356)


def fbm(noise: Perlin, x, y, octaves: int, gain: float = 0.5, lacunarity: float = 2.0) -> np.ndarray:
    """Fractal sum of noise octaves (about -1..1), each rotated so lattice axes never line up."""
    x = np.asarray(x, dtype=F32)
    y = np.asarray(y, dtype=F32)
    total = np.zeros(np.broadcast(x, y).shape, dtype=F32)
    amp, norm = 1.0, 0.0
    for i in range(octaves):
        c, s, f = math.cos(0.61 * i), math.sin(0.61 * i), lacunarity ** i
        total += F32(amp) * noise((x * F32(c) - y * F32(s)) * F32(f) + F32(17.3 * i),
                                  (x * F32(s) + y * F32(c)) * F32(f) - F32(9.1 * i))
        norm += amp
        amp *= gain
    return total / F32(norm)


def line_noise(noise: Perlin, x: np.ndarray, freq: float, offset: float, octaves: int = 3,
               gain: float = 0.5) -> np.ndarray:
    """1-D fractal noise along x (about -1..1): a slice through the 2-D field."""
    x = np.asarray(x, dtype=F32)
    return fbm(noise, x * F32(freq) + F32(offset), np.full_like(x, F32(offset * 0.731 + 3.7)),
               octaves, gain)


def smoothstep(e0: float, e1: float, x) -> np.ndarray:
    t = np.clip((x - F32(e0)) / F32(e1 - e0), 0.0, 1.0)
    return t * t * (F32(3.0) - F32(2.0) * t)


def axes(w: int, h: int, aspect: float) -> tuple[np.ndarray, np.ndarray]:
    """Pixel-centre coordinates of a w x h grid in screen heights: x 0..aspect, y 0..1."""
    xs = (np.arange(w, dtype=F32) + F32(0.5)) * F32(aspect / w)
    ys = (np.arange(h, dtype=F32) + F32(0.5)) * F32(1.0 / h)
    return xs, ys


def low_size(width: int, height: int, rows: int) -> tuple[int, int]:
    """A grid about `rows` rows high with the screen's shape (never larger than it)."""
    h = max(8, min(height, rows))
    return max(8, round(width * h / height)), h


def box_blur(a: np.ndarray, r: int, axis: int) -> np.ndarray:
    n = a.shape[axis]
    pad = [(0, 0)] * a.ndim
    pad[axis] = (r + 1, r)
    c = np.cumsum(np.pad(a, pad, mode="edge"), axis=axis, dtype=np.float64)
    hi = np.take(c, np.arange(2 * r + 1, n + 2 * r + 1), axis=axis)
    lo = np.take(c, np.arange(0, n), axis=axis)
    return ((hi - lo) / (2 * r + 1)).astype(F32)


def blur(a: np.ndarray, sigma: float) -> np.ndarray:
    """Near-Gaussian blur of a low-resolution field over its first two axes (3 box passes)."""
    r = int(round((math.sqrt(4.0 * sigma * sigma + 1.0) - 1.0) / 2.0))
    if r < 1:
        return a.astype(F32)
    for axis in (0, 1):
        for _ in range(3):
            a = box_blur(a, r, axis)
    return a


class Field:
    """A low-resolution float field (H x W or H x W x C) upscaled bicubically on demand,
    a strip of full-resolution rows at a time (same result as upscaling it whole)."""

    def __init__(self, a: np.ndarray, width: int, height: int):
        a = np.ascontiguousarray(a, dtype=F32)
        chans = [a] if a.ndim == 2 else [a[:, :, c] for c in range(a.shape[2])]
        self.images = [Image.fromarray(np.ascontiguousarray(c)) for c in chans]
        self.h, self.w = a.shape[:2]
        self.width, self.height, self.flat = width, height, a.ndim == 2

    def rows(self, r0: int, r1: int) -> np.ndarray:
        box = (0.0, r0 * self.h / self.height, float(self.w), r1 * self.h / self.height)
        parts = [np.asarray(im.resize((self.width, r1 - r0), Image.Resampling.BICUBIC, box=box),
                            dtype=F32) for im in self.images]
        return parts[0] if self.flat else np.stack(parts, axis=-1)


class Stars:
    """Point lights splatted as small Gaussians; positions in full-resolution pixels."""

    def __init__(self, x: np.ndarray, y: np.ndarray, power: np.ndarray, sigma: np.ndarray,
                 colour: np.ndarray, width: int):
        self.x, self.y = x.astype(np.float64), y.astype(np.float64)
        self.power, self.sigma = power.astype(F32), sigma.astype(F32)
        self.colour = colour.astype(F32)
        self.width = width

    def paint(self, out: np.ndarray, r0: int, r1: int) -> None:
        """Add the stars that touch rows r0..r1 into out (those rows, full width)."""
        reach = 3
        sel = (self.y + reach >= r0) & (self.y - reach < r1)
        if not sel.any():
            return
        x, y, p, s, c = self.x[sel], self.y[sel], self.power[sel], self.sigma[sel], self.colour[sel]
        cx, cy = np.floor(x).astype(np.int64), np.floor(y).astype(np.int64)
        for dy in range(-reach, reach + 1):
            for dx in range(-reach, reach + 1):
                px, py = cx + dx, cy + dy
                ok = (px >= 0) & (px < self.width) & (py >= r0) & (py < r1)
                if not ok.any():
                    continue
                d2 = (px + 0.5 - x) ** 2 + (py + 0.5 - y) ** 2
                w = (p * np.exp(-d2 / (2.0 * s * s))).astype(F32)
                ix, iy = px[ok], py[ok] - r0
                np.add.at(out, (iy, ix), w[ok, None] * c[ok])


def scatter(rng: np.random.RandomState, n: int, aspect: float, y0: float, y1: float,
            accept=None) -> tuple[np.ndarray, np.ndarray]:
    """n random points in screen heights (x 0..aspect, y y0..y1), optionally thinned by
    accept(x, y) -> probability 0..1."""
    xs, ys = [], []
    tries = 0
    while sum(len(v) for v in xs) < n and tries < 8:
        x = rng.uniform(0.0, aspect, 2 * n)
        y = rng.uniform(y0, y1, 2 * n)
        if accept is not None:
            keep = rng.uniform(0.0, 1.0, 2 * n) < accept(x, y)
            x, y = x[keep], y[keep]
        xs.append(x)
        ys.append(y)
        tries += 1
    return np.concatenate(xs)[:n], np.concatenate(ys)[:n]


def star_field(rng: np.random.RandomState, pal: Palette, width: int, height: int, count: int,
               y0: float, y1: float, brightness: float, accept=None, hue=None) -> Stars:
    """Mostly faint stars, a few brighter, tinted from fg toward hue (default accent2). None
    by day: on paper they would be specks of dirt."""
    if pal.light:
        none = np.zeros(0, dtype=F32)
        return Stars(none, none, none, none, np.zeros((0, 3), dtype=F32), width)
    aspect = width / height
    x, y = scatter(rng, count, aspect, y0, y1, accept)
    n = len(x)
    u = rng.uniform(0.0, 1.0, n)
    power = brightness * (0.06 + 0.94 * u ** 6)
    scale = height / 1440.0
    sigma = (0.55 + 0.55 * rng.uniform(0.0, 1.0, n) ** 2 + 0.5 * u ** 6) * max(scale, 0.45)
    hue = pal.accent2 if hue is None else hue
    t = rng.uniform(0.0, 0.55, n)[:, None]
    colour = pal.fg[None, :] * (1.0 - t) + hue[None, :] * t
    return Stars(x * height, y * height, power, sigma, colour, width)


def vignette(nx: np.ndarray, ny: np.ndarray, strength: float) -> np.ndarray:
    r = np.sqrt(((nx - F32(0.5)) * F32(1.3)) ** 2 + ((ny - F32(0.5)) * F32(1.5)) ** 2)
    return F32(1.0) - F32(strength) * smoothstep(0.35, 1.1, r)


class Scene:
    """What a style hands to the renderer: a painter of full-resolution linear-RGB rows,
    the focal point (fractions of width and height), the amount of film grain, and whether
    the rows are a negative (see Palette)."""

    def __init__(self, paint, focus: tuple[float, float], grain: float, negative: bool = False):
        self.paint, self.focus, self.grain, self.negative = paint, focus, grain, negative


# --- style: aurora ------------------------------------------------------------------

def aurora(pal: Palette, width: int, height: int, seed: int) -> Scene:
    A = width / height
    rng = np.random.RandomState(seed)
    noise = Perlin(rng)
    side = -1.0 if rng.uniform() < 0.5 else 1.0          # the near (tall) end of the arc
    fx = A * 0.5 + side * A * rng.uniform(0.06, 0.12)     # where the main curtain peaks
    yf = rng.uniform(0.54, 0.58)                          # its hem height there
    wave = rng.uniform(1.0, 1.3), rng.uniform(0.0, 2.0 * math.pi)
    shore = 0.80                                          # a still lake mirrors the sky below
    sky_top = pal.bg_dark * F32(0.6)
    sky_low = tint(pal.bg_dark, pal.accent2, 0.07)
    hem = lift(pal.accent2, pal.fg, 0.20)                 # the bright lower edge
    crown = pal.accent                                    # the tall upper curtain

    # Curtains on a detail grid ~720 rows high (rays need it); the glow at 1/6 of that.
    w2, h2 = low_size(width, height, 720)
    xs, ys = axes(w2, h2, A)
    Y = ys[:, None]
    dx = A / w2
    light = np.zeros((h2, w2, 3), dtype=F32)
    ribbons = [  # (hem offset, height, strength, colour shift toward the crown)
        (0.0, 0.16, 0.52, 0.0),
        (-0.03, 0.11, 0.30, 0.25),
        (-0.08, 0.20, 0.14, 0.6),
    ]
    near = side * (xs - F32(fx)) / F32(0.5 * A)           # -1 far end .. +1 near end
    phase = F32(2.0 * math.pi / wave[0]) * (xs - F32(fx)) + F32(wave[1])
    sweep = (F32(yf) - F32(0.15) * near
             + F32(0.05) * np.sin(phase + F32(0.6) * line_noise(noise, xs, 0.6, wave[1] * 30.0, 2))
             + F32(0.018) * np.sin(F32(2.3) * phase + F32(1.3))
             + F32(0.025) * line_noise(noise, xs, 1.2, rng.uniform(0.0, 200.0), 2))
    focus = (fx / A, yf - 0.06)
    for k, (dy, tall0, amp, shift) in enumerate(ribbons):
        off = rng.uniform(0.0, 200.0)
        hem_y = (sweep + F32(dy) + F32(0.012 + 0.03 * min(k, 1)) * line_noise(noise, xs, 1.4, off, 2)
                 + F32(0.010) * line_noise(noise, xs, 4.0, off + 31.0, 2))
        tall = F32(tall0) * np.exp(F32(0.5) * near) * (
            F32(0.8) + F32(0.4) * (F32(0.5) + F32(0.5) * line_noise(noise, xs, 0.8, off + 13.0, 2)))
        tall = np.clip(tall, 0.03, np.maximum((hem_y - F32(0.12)) / F32(2.0), F32(0.03)))
        u = np.cumsum(F32(dx) / tall)                     # along the curtain, in its heights:
        rays = F32(0.38) + F32(0.62) * smoothstep(        # rays widen where it is near
            -0.5, 0.55, line_noise(noise, u, 5.0, off + 91.0, 3, 0.6))
        rays *= F32(0.50) + F32(0.50) * smoothstep(-0.3, 0.5, line_noise(noise, u, 0.9, off + 71.0, 2))
        steep = np.abs(np.gradient(hem_y, dx))            # seen edge-on, a fold glows
        fold = F32(1.0) + F32(1.2) * smoothstep(0.15, 0.7, steep)
        env = np.exp(-((near - F32(0.25)) / F32(0.95)) ** 2) * (
            F32(0.35) + F32(0.65) * smoothstep(-0.45, 0.5, line_noise(noise, xs, 0.9, off + 57.0, 2)))
        env *= F32(0.7) + F32(0.3) * smoothstep(-0.4, 0.6, line_noise(noise, u, 0.35, off + 5.0, 2))
        d = (hem_y[None, :] - Y) / tall[None, :]          # 0 at the hem, 1 one height up
        dn, dp = np.minimum(d, 0.0), np.maximum(d, 0.0)
        below = np.exp(-(dn * tall[None, :] / F32(0.010)) ** 2)
        above = (np.exp(-dp * F32(2.2)) + F32(0.30) * np.exp(-dp * F32(0.75))) / F32(1.30)
        prof = np.where(d < 0.0, below, above) * (F32(1.0) - smoothstep(1.6, 3.0, d))
        streak = F32(1.0) + (rays[None, :] - F32(1.0)) * smoothstep(-0.05, 0.45, d)
        strength = env * fold
        inten = F32(amp) * strength[None, :] * prof * streak
        t = np.clip(smoothstep(0.0, 0.9, d) + F32(shift), 0.0, 1.0)[..., None]
        light += inten[..., None] * (hem + (crown - hem) * t)
        if k == 0:
            j = int(np.argmax(strength))
            focus = (float(xs[j]) / A, float(hem_y[j] - 0.45 * tall[j]))
    light *= (smoothstep(0.07, 0.22, Y) * (F32(1.0) - smoothstep(shore - 0.02, shore, Y)))[..., None]

    w8, h8 = low_size(width, height, 120)
    glow = np.stack([np.asarray(Image.fromarray(np.ascontiguousarray(light[:, :, c])).resize(
        (w8, h8), Image.Resampling.BOX), dtype=F32) for c in range(3)], axis=-1)
    glow = blur(glow, 0.04 * h8) * F32(0.20) + blur(glow, 0.16 * h8) * F32(0.12)
    xs8, ys8 = axes(w8, h8, A)
    under = np.maximum(ys8[:, None] - np.interp(xs8, xs, sweep)[None, :] - F32(0.01), 0.0)
    glow *= np.exp(-under / F32(0.035))[..., None]       # light goes up the curtain, not down
    sky = tint(sky_top, sky_low, (smoothstep(0.0, shore, ys8) ** F32(1.5))[:, None, None]) + glow

    # The shore: hazy far peaks, a dark near ridge, both mirrored in the lake.
    xf, _ = axes(width, height, A)
    roff = rng.uniform(0.0, 200.0)
    peaks = (F32(1.0) - np.abs(line_noise(noise, xf, 1.3, roff, 5))) ** F32(2.0)
    far = F32(shore - 0.012) - F32(0.10) * peaks - F32(0.012) * line_noise(noise, xf, 4.0, roff + 3.0, 2)
    near_ridge = (F32(shore + 0.002)
                  - F32(0.03) * (F32(0.5) + F32(0.5) * line_noise(noise, xf, 1.1, roff + 40.0, 4))
                  - F32(0.012) * smoothstep(0.2, 0.9, line_noise(noise, xf, 3.0, roff + 77.0, 2)))
    far_col = tint(pal.bg_dark * F32(0.5), sky_low, 0.35)
    near_col = pal.bg_dark * F32(0.35)
    if pal.light:                                         # by day the land is darker than the sky
        far_col, near_col = tint(pal.bg, pal.accent2, 0.13), tint(pal.bg, pal.accent2, 0.30)
    ripple_x = (line_noise(noise, xf, 2.5, roff + 120.0, 3)
                + F32(0.6) * line_noise(noise, xf, 11.0, roff + 150.0, 2))[None, :]

    srng = np.random.RandomState((seed * 7919 + 101) % 2**32)
    stars = star_field(srng, pal, width, height, int(240 * A), 0.04, shore - 0.05, 0.45)
    light_f, sky_f = Field(light, width, height), Field(sky, width, height)
    star_gain = Field(1.0 - smoothstep(0.015, 0.08, light.max(axis=2)), width, height)
    nx = ((np.arange(width, dtype=F32) + F32(0.5)) / F32(width))[None, :]
    shore_row = shore * height

    def land(out: np.ndarray, y: np.ndarray) -> np.ndarray:
        """Paint the two ranges over `out` at heights y (also used mirrored)."""
        below = y - far[None, :]
        m = np.clip(below * F32(height) + F32(0.5), 0.0, 1.0)[..., None]
        col = far_col * (F32(1.0) - F32(0.45) * smoothstep(0.0, 0.09, below))[..., None]
        out = out + (col - out) * m
        m = np.clip((y - near_ridge[None, :]) * F32(height) + F32(0.5), 0.0, 1.0)[..., None]
        return out + (near_col - out) * m

    def paint(r0: int, r1: int) -> np.ndarray:
        y = ((np.arange(r0, r1, dtype=F32) + F32(0.5)) / F32(height))[:, None]
        out = sky_f.rows(r0, r1) + light_f.rows(r0, r1)
        pts = np.zeros_like(out)
        stars.paint(pts, r0, r1)
        out += pts * (star_gain.rows(r0, r1) * smoothstep(0.035, 0.1, y))[..., None]
        out = land(out, y)
        wet = y[:, 0] >= shore
        if wet.any():                                      # the lake: the scene upside down,
            i0 = int(np.argmax(wet))                       # dimmer, broken by ripples
            rows = np.arange(r0 + i0, r1)
            src = np.clip(2.0 * shore_row - rows - 1.0, 0, height - 1).astype(np.int64)
            lo_r, hi_r = int(src.min()), int(src.max()) + 1
            mir = (sky_f.rows(lo_r, hi_r) + light_f.rows(lo_r, hi_r))[src - lo_r]
            ym = ((src.astype(F32) + F32(0.5)) / F32(height))[:, None]
            mir = land(mir, ym)
            depth = y[i0:] - F32(shore)
            phase = np.sqrt(np.maximum(depth, 0.0)) * F32(2.0 * math.pi * 26.0) + F32(3.0) * ripple_x
            ripple = F32(0.84) + F32(0.16) * np.cos(phase)
            fade = F32(0.62) - F32(0.30) * smoothstep(0.0, 0.2, depth)
            out[i0:] = mir * (ripple * fade)[..., None]
        return out * vignette(nx, y, 0.35)[..., None]

    return Scene(paint, (focus[0], min(max(focus[1], 0.15), 0.85)), 1.4, pal.light)


# --- style: dunes -------------------------------------------------------------------

def dunes(pal: Palette, width: int, height: int, seed: int) -> Scene:
    A = width / height
    rng = np.random.RandomState(seed)
    noise = Perlin(rng)
    side = -1.0 if rng.uniform() < 0.5 else 1.0
    sx = A * 0.5 + side * A * rng.uniform(0.12, 0.19)
    sy = rng.uniform(0.555, 0.575)
    radius = 0.08
    day, pal = pal.light, pal.ink
    if day:   # a coloured sun low over ranges that deepen towards you
        white = to_linear(np.ones(3, dtype=F32))
        deep = tint(pal.bg_dark, white, 0.35)
        warm = tint(tint(pal.bg_dark, white, 0.2), pal.accent, 0.26)
        cool = tint(pal.bg_dark, pal.accent2, 0.08)
        sun_hi, sun_lo = tint(pal.accent, white, 0.22), tint(pal.accent, white, 0.05)
    else:
        deep = pal.bg_dark * F32(0.6)
        warm = tint(pal.bg_dark, pal.accent, 0.32)       # horizon near the sun
        cool = tint(pal.bg_dark, pal.accent2, 0.10)      # horizon away from it
        sun_hi, sun_lo = lift(pal.accent, pal.fg, 0.75), lift(pal.accent, pal.fg, 0.3)

    # Sky, the glow along the horizon and the sun's halo, at low resolution. The land is
    # backlit: everything below is darker than the sky behind it (by day as by night).
    w4, h4 = low_size(width, height, 360)
    xs, ys = axes(w4, h4, A)
    X, Y = xs[None, :], ys[:, None]
    near_sun = np.exp(-np.abs(X - F32(sx)) / F32(0.7))[..., None]
    horizon = tint(cool, warm, near_sun)
    t = (smoothstep(0.0, 0.64, Y) ** F32(1.8))[..., None]
    sky = tint(deep, horizon, t)
    band = np.exp(-((Y - F32(0.635)) / F32(0.07)) ** 2) * np.exp(-np.abs(X - F32(sx)) / F32(0.45))
    r = np.sqrt((X - F32(sx)) ** 2 + (Y - F32(sy)) ** 2)
    halo = (F32(0.45) * np.exp(-r / F32(0.045)) + F32(0.20) * np.exp(-r / F32(0.16))
            + F32(0.06) * np.exp(-r / F32(0.55)) + F32(0.12) * band)
    halo = (halo * smoothstep(0.0, 0.4, Y))[..., None]
    if day:
        sky = tint(sky, tint(pal.accent, white, 0.25), halo * F32(0.55))
    else:
        sky = sky + halo * pal.accent * F32(0.45)
    sky_f = Field(sky, width, height)

    # Ranges, far to near: craggy peaks in sunlit haze, then hills, then long dark dunes.
    # The far ranges open a valley for the sun; glowing mist lies in the valleys.
    xf, _ = axes(width, height, A)
    shade = [tint(warm, pal.bg_dark, 0.30), tint(warm, pal.bg_dark, 0.58),
             tint(tint(pal.bg_dark, pal.accent2, 0.12), pal.bg_dark * F32(0.8), 0.35),
             tint(pal.bg_dark * F32(0.62), pal.accent2, 0.04), pal.bg_dark * F32(0.38)]
    if day:
        land = tint(pal.accent2, pal.fg, 0.35)
        haze = tint(warm, cool, 0.5)
        shade = [tint(warm, pal.accent, 0.10), tint(tint(haze, pal.accent, 0.12), land, 0.12),
                 tint(haze, land, 0.26), tint(haze, land, 0.42), tint(haze, land, 0.60)]
    specs = [  # (base, amplitude, frequency, craggy)
        (0.64, 0.17, 1.5, True),
        (0.70, 0.15, 1.1, True),
        (0.79, 0.12, 0.75, False),
        (0.89, 0.16, 0.5, False),
        (1.00, 0.20, 0.38, False),
    ]
    n = len(specs)
    sun_side = np.exp(-np.abs(xf - F32(sx)) / F32(0.45)).astype(F32)
    mist_col = tint(warm, white, 0.55) if day else tint(warm, lift(pal.accent, pal.fg, 0.2), 0.25)
    layers = []
    for i, (base, amp, freq, craggy) in enumerate(specs):
        f = i / (n - 1)
        off = rng.uniform(0.0, 200.0)
        if craggy:
            shape = (F32(1.0) - np.abs(line_noise(noise, xf, freq, off, 5))) ** F32(1.8)
            shape = shape * F32(0.8) + F32(0.2) * (F32(0.5) + F32(0.5) * line_noise(noise, xf, 0.5, off + 9.0, 2))
            gap = np.exp(-((xf - F32(sx)) / F32(0.30 + 0.15 * i)) ** 2)
            shape = shape * (F32(1.0) - F32(0.8) * gap) + F32(0.25) * np.abs(xf - F32(sx)) * gap
        else:
            shape = smoothstep(0.0, 1.0, F32(0.5) + F32(0.8) * line_noise(noise, xf, freq, off, 3, 0.3))
        ridge = (F32(base + rng.uniform(-0.01, 0.01)) - F32(amp) * shape).astype(F32)
        body = shade[i]
        fog = tint(body, warm, 0.25 * (1.0 - f))
        lit = (sun_side * F32((1.0 - f) ** 1.5)).astype(F32)
        layers.append((ridge, body, fog, lit, 0.05 + 0.05 * f, (base, 0.5 * (1.0 - f)) if i < 3 else None))

    srng = np.random.RandomState((seed * 7919 + 202) % 2**32)
    stars = star_field(srng, pal, width, height, int(120 * A), 0.05, 0.42, 0.35)
    nx = ((np.arange(width, dtype=F32) + F32(0.5)) / F32(width))[None, :]
    xpix = xf[None, :]
    rim_col = tint(pal.accent, white, 0.5) * F32(0.6) if day else lift(pal.accent, pal.fg, 0.4)
    mist_x = (F32(0.35) + F32(0.65) * sun_side)[None, :]

    def paint(r0: int, r1: int) -> np.ndarray:
        y = ((np.arange(r0, r1, dtype=F32) + F32(0.5)) / F32(height))[:, None]
        out = sky_f.rows(r0, r1)
        pts = np.zeros_like(out)
        stars.paint(pts, r0, r1)
        out += pts * (smoothstep(0.04, 0.1, y) * (F32(1.0) - smoothstep(0.25, 0.45, y)))[..., None]
        d = np.sqrt((xpix - F32(sx)) ** 2 + (y - F32(sy)) ** 2)       # the sun's disc
        disc = np.clip((F32(radius) - d) * F32(height) + F32(0.5), 0.0, 1.0)
        if disc.any():
            k = smoothstep(sy - radius, sy + radius, y)[..., None]
            out = out + (sun_hi + (sun_lo - sun_hi) * k - out) * disc[..., None]
        for ridge, body, fog, lit, depth, mist in layers:
            below = y - ridge[None, :]
            m = np.clip(below * F32(height) + F32(0.5), 0.0, 1.0)
            if m.any():
                k = smoothstep(0.0, depth, below)[..., None]    # haze gathers toward the base
                col = body + (fog - body) * k
                rim = np.exp(-np.maximum(below, 0.0) * F32(height / 1.4)) * lit[None, :]
                col = col + (rim * F32(0.55))[..., None] * rim_col   # backlit crests
                out = out + (col - out) * m[..., None]
            if mist is not None:                            # glowing mist in the valley
                band = np.exp(-((y - F32(mist[0] + 0.012)) / F32(0.024)) ** 2) * F32(mist[1]) * mist_x
                out = out + (mist_col - out) * band[..., None]
        return out * vignette(nx, y, 0.12 if day else 0.3)[..., None]

    return Scene(paint, (sx / A, sy), 2.2)


# --- style: waves -------------------------------------------------------------------

def waves(pal: Palette, width: int, height: int, seed: int) -> Scene:
    A = width / height
    rng = np.random.RandomState(seed)
    noise = Perlin(rng)
    side = -1.0 if rng.uniform() < 0.5 else 1.0
    fx = A * 0.5 + side * A * rng.uniform(0.08, 0.15)       # where the ribbons pinch and shine
    fy = rng.uniform(0.60, 0.66)
    slope = rng.uniform(0.04, 0.08) * (1.0 if rng.uniform() < 0.5 else -1.0)
    lam, ph = rng.uniform(1.5, 2.1), rng.uniform(0.0, 2.0 * math.pi)
    n = 6

    # Background: night with a soft glow behind the pinch.
    w8, h8 = low_size(width, height, 160)
    xs8, ys8 = axes(w8, h8, A)
    X8, Y8 = xs8[None, :], ys8[:, None]
    base = tint(pal.bg_dark * F32(0.55), pal.bg, (smoothstep(0.1, 1.1, Y8) * F32(0.55))[..., None])
    r2 = ((X8 - F32(fx)) / F32(0.7)) ** 2 + ((Y8 - F32(fy)) / F32(0.32)) ** 2
    base = base + (np.exp(-r2) * F32(0.045))[..., None] * pal.accent
    base_f = Field(base, width, height)

    # Ribbons: one flow (a shared wave), fanning out from the pinch; full-width 1-D curves.
    xf, _ = axes(width, height, A)
    dxs = xf - F32(fx)
    flow = (F32(fy) + F32(slope) * dxs
            + F32(0.06) * np.sin(F32(2.0 * math.pi / lam) * dxs + F32(ph))
            + F32(0.025) * line_noise(noise, xf, 0.9, rng.uniform(0.0, 200.0), 2))
    flow = np.clip(flow, 0.42, 0.80)
    spread = F32(0.03) + F32(0.04) * np.sqrt(dxs * dxs + F32(0.04))     # smooth at the pinch
    light = np.exp(-(dxs / F32(0.65)) ** 2).astype(F32)          # the ribbons are lit at the pinch
    ribbons = []
    for i in range(n):
        k = i - (n - 1) / 2.0
        off = rng.uniform(0.0, 200.0)
        centre = flow + F32(k) * spread + F32(0.012) * line_noise(noise, xf, 1.6, off, 2)
        thick = spread * F32(0.62 + 0.25 * rng.uniform()) * (
            F32(0.85) + F32(0.3) * (F32(0.5) + F32(0.5) * line_noise(noise, xf, 0.8, off + 7.0, 2)))
        hue = smoothstep(-1.4, 1.4, dxs * F32(side) + F32(0.25 * k))[:, None]
        col = tint(pal.accent2, pal.accent, hue)                 # W x 3, accent2 -> accent
        gain = F32(0.55 + 0.45 * (1.0 - abs(k) / ((n - 1) / 2.0)))
        body = col * (F32(0.07) + F32(0.62) * light[:, None]) * gain
        shine = lift(pal.accent, pal.fg, 0.5) * (F32(0.05) + F32(1.1) * light[:, None]) * gain
        ribbons.append(((centre - thick).astype(F32), (centre + thick).astype(F32), body, shine))
    top_any = min(float(r[0].min()) for r in ribbons)
    crest = ribbons[0][0]                                        # light spills above the top one
    spill_col = lift(pal.accent, pal.fg, 0.2) * light[:, None] * F32(0.10)
    nx = ((np.arange(width, dtype=F32) + F32(0.5)) / F32(width))[None, :]

    def paint(r0: int, r1: int) -> np.ndarray:
        y = ((np.arange(r0, r1, dtype=F32) + F32(0.5)) / F32(height))[:, None]
        out = base_f.rows(r0, r1)
        fade = smoothstep(0.06, 0.30, y)[..., None]             # ribbons melt into the dark up top
        above = np.maximum(crest[None, :] - y, 0.0)
        out += (np.exp(-above / F32(0.05)) * (above > 0))[..., None] * spill_col[None, :, :] * fade
        if float(y[-1, 0]) + 0.05 >= top_any:
            for top, bot, body, shine in reversed(ribbons):     # lower ribbons first: each
                below = y - bot[None, :]                        # one above overlaps it and
                shadow = np.exp(-np.maximum(below, 0.0) / F32(0.022)) * (below > 0)  # shades it
                out *= (F32(1.0) - F32(0.55) * shadow)[..., None]
                th = np.maximum(bot - top, F32(1e-4))[None, :]
                v = np.clip((y - top[None, :]) / th, 0.0, 1.0)
                inside = (np.clip((y - top[None, :]) * F32(height) + F32(0.5), 0.0, 1.0)
                          * np.clip((bot[None, :] - y) * F32(height) + F32(0.5), 0.0, 1.0))
                if not inside.any():
                    continue
                shade = F32(1.0) - F32(0.75) * v ** F32(0.8)        # lit from above
                spec = np.exp(-((v - F32(0.06)) / F32(0.05)) ** 2)  # a gloss line near the top
                col = body[None, :, :] * shade[..., None] + shine[None, :, :] * spec[..., None]
                out = out + (col * fade - out) * inside[..., None]
        return out * vignette(nx, y, 0.35)[..., None]

    return Scene(paint, (fx / A, fy), 2.2, pal.light)


# --- style: nebula ------------------------------------------------------------------

def nebula(pal: Palette, width: int, height: int, seed: int) -> Scene:
    A = width / height
    rng = np.random.RandomState(seed)
    noise = Perlin(rng)
    side = -1.0 if rng.uniform() < 0.5 else 1.0
    fx = A * 0.5 + side * A * rng.uniform(0.10, 0.17)
    fy = rng.uniform(0.52, 0.60)
    tilt = rng.uniform(0.10, 0.22) * (1.0 if rng.uniform() < 0.5 else -1.0)
    boff = rng.uniform(0.0, 200.0)

    def band(x, y):
        centre = fy + tilt * (x - fx) + 0.07 * line_noise(noise, x, 0.5, boff, 2)
        wide = 0.20 + 0.07 * line_noise(noise, x, 0.7, boff + 5.0, 2)
        return np.exp(-((y - centre) / wide) ** 2)

    w3, h3 = low_size(width, height, 600)
    xs, ys = axes(w3, h3, A)
    X, Y = np.meshgrid(xs, ys)
    o = rng.uniform(0.0, 100.0, 10)
    p, q = X * F32(1.3), Y * F32(1.3)
    wx = fbm(noise, p + F32(o[0]), q + F32(o[1]), 4)
    wy = fbm(noise, p + F32(o[2]), q + F32(o[3]), 4)
    pp, qq = p + F32(0.45) * wx, q + F32(0.45) * wy
    cloud = F32(0.5) + F32(0.5) * fbm(noise, pp * F32(1.4) + F32(o[4]), qq * F32(1.4) + F32(o[5]), 7, 0.55)
    fil = (F32(1.0) - np.abs(fbm(noise, pp * F32(2.2) + F32(o[6]), qq * F32(2.2) + F32(o[7]), 5))) ** F32(4.0)
    mask = band(X, Y).astype(F32) * smoothstep(0.08, 0.35, Y)
    core = np.exp(-(((X - F32(fx)) / F32(0.5)) ** 2 + ((Y - F32(fy)) / F32(0.26)) ** 2))
    dens = smoothstep(0.34, 0.86, cloud * (F32(0.42) + F32(0.8) * mask)) * mask
    dens = dens * (F32(0.5) + F32(0.8) * core) + fil * mask * smoothstep(0.3, 0.7, cloud) * F32(0.55)
    dust = smoothstep(0.52, 0.72, F32(0.5) + F32(0.5) * fbm(noise, pp * F32(1.9) + F32(o[8]), qq * F32(1.9) + F32(o[9]), 5))
    dust = dust * smoothstep(0.15, 0.6, mask)
    # thin gas glows accent2, dense gas accent, the hottest knots near white
    c_hi = pal.accent if pal.light else lift(pal.accent, pal.fg, 0.6)   # (no burnt knots by day)
    ramp = pal.accent2 + (pal.accent - pal.accent2) * smoothstep(0.15, 0.55, dens)[..., None]
    ramp = ramp + (c_hi - ramp) * smoothstep(0.6, 1.1, dens * core)[..., None]
    emit = ramp * (dens ** F32(1.3) * F32(0.20 if pal.light else 0.42))[..., None]   # a lighter wash by day
    emit += pal.accent2 * (smoothstep(0.2, 0.8, cloud * mask) * F32(0.035))[..., None]
    emit *= (F32(1.0) - F32(0.75) * dust)[..., None]
    glow = blur(emit, 0.04 * h3) * F32(0.40) + blur(emit, 0.15 * h3) * F32(0.30)
    space = tint(pal.bg_dark * F32(0.6), pal.bg, (smoothstep(0.2, 1.2, Y) * F32(0.5))[..., None])
    img = space + emit + glow * smoothstep(0.03, 0.2, Y)[..., None]
    field = Field(img, width, height)

    srng = np.random.RandomState((seed * 7919 + 303) % 2**32)
    dim = star_field(srng, pal, width, height, int(900 * A), 0.04, 1.0, 0.6,
                     accept=lambda x, y: 0.3 + 0.7 * band(x, y))
    bright = star_field(srng, pal, width, height, int(9 * A), 0.15, 0.95, 1.2,
                        accept=lambda x, y: band(x, y), hue=pal.accent)
    bright.sigma = bright.sigma * F32(1.5)
    nx = ((np.arange(width, dtype=F32) + F32(0.5)) / F32(width))[None, :]

    def paint(r0: int, r1: int) -> np.ndarray:
        y = ((np.arange(r0, r1, dtype=F32) + F32(0.5)) / F32(height))[:, None]
        out = field.rows(r0, r1)
        pts = np.zeros_like(out)
        dim.paint(pts, r0, r1)
        bright.paint(pts, r0, r1)
        out += pts * smoothstep(0.03, 0.09, y)[..., None]
        return out * vignette(nx, y, 0.3)[..., None]

    return Scene(paint, (fx / A, fy), 1.5, pal.light)


# --- style: contours ----------------------------------------------------------------

def terrain(rng: np.random.RandomState, w: int, h: int) -> np.ndarray:
    """Height field in 0..1 at low resolution; x and y are in screen heights."""
    noise = Perlin(rng)
    xs, ys = axes(w, h, w / h)
    x, y = np.meshgrid(xs, ys)
    aspect = w / h
    ox, oy = rng.uniform(0.0, 64.0, 2)
    px, py = x * F32(0.9) + F32(ox), y * F32(0.9) + F32(oy)   # ~1 landform per screen height
    wx = fbm(noise, px + F32(5.2), py + F32(1.3), 2)
    wy = fbm(noise, px + F32(1.7), py + F32(9.2), 2)
    field = F32(0.55) * fbm(noise, px + F32(0.45) * wx, py + F32(0.45) * wy, 3, gain=0.45)
    for i in range(3):
        cx, cy = rng.uniform(0.12, 0.88) * aspect, rng.uniform(0.18, 0.82)
        sigma = rng.uniform(0.22, 0.42)
        amp = rng.uniform(0.6, 1.0) * (1.0 if i % 2 == 0 else -0.8)
        dx, dy = x + F32(0.12) * wx - F32(cx), y + F32(0.12) * wy - F32(cy)
        field += F32(amp) * np.exp(-(dx * dx + dy * dy) / F32(2.0 * sigma * sigma))
    lo, hi = float(field.min()), float(field.max())
    return ((field - F32(lo)) / F32(max(hi - lo, 1e-6))).astype(F32)


def contours(pal: Palette, width: int, height: int, seed: int) -> Scene:
    A = width / height
    rng = np.random.RandomState(seed)
    w, h = low_size(width, height, 360)
    lo = terrain(rng, w, h)
    gy, gx = np.gradient(lo)
    sx, sy = width / w, height / h
    slope = np.sqrt((gx / F32(sx)) ** 2 + (gy / F32(sy)) ** 2).astype(F32)
    levels = F32(36.0)

    # Relief: dark valleys, a lit summit whose glow follows the terrain, soft hill shade.
    xs, ys = axes(w, h, A)
    Y = ys[:, None]
    deep = pal.bg_dark * F32(0.65)
    mid = mix(pal.bg_dark, pal.bg, F32(0.8))
    relief = deep + (mid - deep) * smoothstep(0.0, 0.7, lo[..., None])
    shade = F32(1.0) + F32(0.25) * np.tanh((gx + gy) * F32(-0.8 * w))     # light from the upper left
    glow = (smoothstep(0.45, 1.0, lo) ** F32(2.6))[..., None] * pal.accent * F32(0.20)
    glow += (smoothstep(0.30, 0.85, lo) ** F32(1.5) * F32(0.045))[..., None] * pal.accent2
    peak = np.unravel_index(int(np.argmax(lo)), lo.shape)
    pyy, pxx = float(ys[peak[0]]), float(xs[peak[1]])
    base = relief * shade[..., None] + glow
    base = base * (F32(0.7) + F32(0.3) * smoothstep(0.0, 0.25, Y))[..., None]
    base_f = Field(base, width, height)
    field_f = Field(lo, width, height)
    grad_f = Field(np.maximum(slope * levels, F32(1e-6)), width, height)

    scale = height / 1440.0
    w_minor = max(1.0, 1.1 * scale)
    w_index = max(1.3, 1.8 * scale)
    minor_ink = mix(pal.muted, pal.lin("fg_dim", "fg"), F32(0.25))
    ink_lo, ink_hi = pal.accent2, lift(pal.accent, pal.fg, 0.15)
    nx = ((np.arange(width, dtype=F32) + F32(0.5)) / F32(width))[None, :]

    def paint(r0: int, r1: int) -> np.ndarray:
        y = ((np.arange(r0, r1, dtype=F32) + F32(0.5)) / F32(height))[:, None]
        f, g = field_f.rows(r0, r1), grad_f.rows(r0, r1)
        t = f * levels
        dist = np.abs((t + F32(0.5)) % F32(1.0) - F32(0.5)) / g                 # px to a contour
        minor = np.clip(F32(0.5 * w_minor + 0.5) - dist, 0.0, 1.0)
        t5 = t * F32(0.2)
        dist5 = np.abs((t5 + F32(0.5)) % F32(1.0) - F32(0.5)) / (g * F32(0.2))
        index = np.clip(F32(0.5 * w_index + 0.5) - dist5, 0.0, 1.0)
        halo = np.exp(-(dist5 / F32(4.0 * scale + 1.0)) ** 2) * smoothstep(0.45, 1.0, f)
        minor = np.maximum(minor - index, 0.0)
        spacing = F32(1.0) / g
        minor *= smoothstep(4.0 * scale, 9.0 * scale, spacing)
        keep = (F32(1.0) - smoothstep(500.0 * scale, 1000.0 * scale, spacing)) * smoothstep(0.035, 0.12, y)
        hue = smoothstep(0.3, 0.9, f)[..., None]
        ink = ink_lo + (ink_hi - ink_lo) * hue
        out = base_f.rows(r0, r1)
        out = out + (minor_ink - out) * (minor * F32(0.20) * keep)[..., None]
        a = (index * F32(0.55) * keep)[..., None]
        out = out + (ink - out) * a + ink * (halo * keep * F32(0.12))[..., None]
        return out * vignette(nx, y, 0.35)[..., None]

    return Scene(paint, (pxx / A, pyy), 1.3, pal.light)


RENDER = {"aurora": aurora, "dunes": dunes, "waves": waves, "nebula": nebula, "contours": contours}


# --- rendering ----------------------------------------------------------------------

_LUT: np.ndarray | None = None


def srgb8_lut() -> np.ndarray:
    """Linear 0..1 in 65536 steps -> sRGB 0..255 (float, before dithering)."""
    global _LUT
    if _LUT is None:
        v = np.linspace(0.0, 1.0, 65536)
        _LUT = (np.where(v <= 0.0031308, v * 12.92, 1.055 * v ** (1 / 2.4) - 0.055) * 255.0).astype(F32)
    return _LUT


def finish(lin: np.ndarray, grain: float, rng: np.random.RandomState, negative: bool = False) -> np.ndarray:
    """Linear float rows (or their negative) -> sRGB uint8 with luminance grain (which also dithers)."""
    lut = srgb8_lut()
    idx = (np.clip(lin, 0.0, 1.0) * F32(65535.0) + F32(0.5)).astype(np.uint16)
    s = F32(255.0) - lut[idx] if negative else lut[idx]
    n = lin.shape[:2]
    noise = (rng.random_sample(n) + rng.random_sample(n) - 1.0).astype(F32)   # triangular
    s += (noise * F32(grain / 0.408))[..., None]
    return np.clip(np.floor(s + F32(0.5)), 0, 255).astype(np.uint8)


def render(style: str, theme: dict[str, str], width: int, height: int, seed: int):
    """-> (HxWx3 uint8 image, focus (fx, fy) as fractions)."""
    pal = Palette(theme)
    scene = RENDER[style](pal, width, height, seed)
    out = np.empty((height, width, 3), dtype=np.uint8)
    grain_rng = np.random.RandomState((seed * 7919 + 977) % 2**32)
    for r0 in range(0, height, STRIP):
        r1 = min(height, r0 + STRIP)
        out[r0:r1] = finish(scene.paint(r0, r1), scene.grain, grain_rng, scene.negative)
    return out, scene.focus


# --- files --------------------------------------------------------------------------

def save_png(img, path: str, text: dict[str, str], level: int = 1) -> None:
    """Write atomically, so a running feh/rofi/i3lock never reads half a file."""
    path = os.path.abspath(path)
    folder = os.path.dirname(path)
    os.makedirs(folder, exist_ok=True)
    tmp = os.path.join(folder, f".{os.path.basename(path)}.{os.getpid()}.tmp")
    info = PngInfo()
    info.add_text("Software", "spark-desktop spark-wallpaper-gen.py")
    for key, value in text.items():
        info.add_text(key, value)
    pic = img if isinstance(img, Image.Image) else Image.fromarray(img)
    try:
        pic.save(tmp, format="PNG", pnginfo=info, compress_level=level)
        os.chmod(tmp, 0o644)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def parse_size(text: str) -> tuple[int, int]:
    m = re.fullmatch(r"(\d+)x(\d+)", text.strip().lower())
    if not m:
        raise argparse.ArgumentTypeError(f"size must look like 3440x1440, not {text!r}")
    width, height = int(m.group(1)), int(m.group(2))
    if not (16 <= width <= 16384 and 16 <= height <= 16384):
        raise argparse.ArgumentTypeError(f"size out of range (16..16384): {text}")
    return width, height


def focus_text(focus: tuple[float, float]) -> str:
    return f"{focus[0]:.4f},{focus[1]:.4f}"


# --- derived images: launcher panel and lock screen ---------------------------------

def fill(img: Image.Image, width: int, height: int, focus=(0.5, 0.5)) -> Image.Image:
    """Scale to cover width x height and crop the rest (feh --bg-fill), keeping focus in view."""
    sw, sh = img.size
    k = max(width / sw, height / sh)
    cw, ch = width / k, height / k
    left = min(max(focus[0] * sw - cw / 2, 0.0), sw - cw)
    top = min(max(focus[1] * sh - ch / 2, 0.0), sh - ch)
    return img.resize((width, height), Image.Resampling.LANCZOS, box=(left, top, left + cw, top + ch))


def busiest(img: Image.Image, aspect: float) -> tuple[float, float]:
    """Where a crop of this aspect (w/h) finds the most going on: light, colour, edges."""
    small = img.convert("RGB").resize((192, max(8, round(192 * img.height / img.width))),
                                      Image.Resampling.BOX)
    a = np.asarray(small, dtype=F32) / F32(255.0)
    lum = a.mean(axis=2)
    sat = a.max(axis=2) - a.min(axis=2)
    gy, gx = np.gradient(lum)
    score = lum + F32(0.8) * sat + F32(3.0) * np.sqrt(gx * gx + gy * gy)
    col = score.mean(axis=0)
    h, w = lum.shape
    win = max(1, min(w, round(h * aspect)))
    sums = np.convolve(col, np.ones(win, dtype=F32), mode="valid")
    x = (int(np.argmax(sums)) + win / 2) / w
    return (x, 0.5)


def derive(src: str, size: tuple[int, int], panel: str | None, lock: str | None, light: bool = False) -> None:
    with Image.open(src) as im:
        focus = None
        raw = im.info.get("spark-focus") if hasattr(im, "info") else None
        if raw and re.fullmatch(r"[0-9.]+,[0-9.]+", raw):
            fx, fy = (float(v) for v in raw.split(","))
            focus = (min(max(fx, 0.0), 1.0), min(max(fy, 0.0), 1.0))
        img = im.convert("RGB")
    if focus is None:
        focus = busiest(img, 0.64)
    if panel:
        sw, sh = img.size
        ch = sh * 0.9                                    # a little closer than the full height
        cw = min(sw, ch * 0.64)
        ch = cw / 0.64
        left = min(max(focus[0] * sw - cw / 2, 0.0), sw - cw)
        top = min(max(focus[1] * sh - ch * 0.45, 0.0), sh - ch)   # above the panel's scrim
        pic = img.resize((640, 1000), Image.Resampling.LANCZOS, box=(left, top, left + cw, top + ch))
        save_png(pic, panel, {"spark-source": os.path.abspath(src)}, level=6)
    if lock:
        width, height = size
        k = max(4, round(height / 180))                  # blur at low resolution, then upscale
        small = fill(img, max(8, width // k), max(8, height // k), focus)
        a = to_linear(np.asarray(small, dtype=F32) / F32(255.0))
        h, w = a.shape[:2]
        a = blur(a, 0.016 * h)                           # soft: shapes stay, detail goes
        if light:                                        # washed out, for a clock in dark ink
            c = to_srgb(a)
            grey = c.mean(axis=-1, keepdims=True)        # the hues first go up, or only grey is left
            c = np.clip(grey + F32(2.2) * (c - grey), F32(0), F32(1))
            a = to_linear(F32(0.62) + F32(0.38) * c)
        else:
            a = a * F32(0.6)
            a = a / (F32(1.0) + F32(1.5) * a)            # darker, and the highlights most:
        xs, ys = axes(w, h, 1.0)                         # a clock in fg reads anywhere on it
        a = a * vignette(xs[None, :], ys[:, None], 0.10 if light else 0.45)[..., None]
        field = Field(a, width, height)
        out = np.empty((height, width, 3), dtype=np.uint8)
        rng = np.random.RandomState(1234)
        for r0 in range(0, height, STRIP):
            r1 = min(height, r0 + STRIP)
            out[r0:r1] = finish(field.rows(r0, r1), 0.9, rng)
        save_png(out, lock, {"spark-source": os.path.abspath(src)}, level=1)


# --- thumbnails ---------------------------------------------------------------------

def card(img: Image.Image, focus: tuple[float, float], side: int) -> Image.Image:
    """A preview card: a square crop around the focal point (as tall as the picture, so
    the calm top and the ground both show), with rounded, antialiased corners."""
    w, h = img.size
    s = min(w, h)
    left = min(max(focus[0] * w - s / 2.0, 0.0), w - s)
    top = min(max(focus[1] * h - s / 2.0, 0.0), h - s)
    pic = img.convert("RGB").resize((side, side), Image.Resampling.LANCZOS,
                                    box=(left, top, left + s, top + s))
    big = Image.new("L", (side * 4, side * 4), 0)
    ImageDraw.Draw(big).rounded_rectangle((0, 0, side * 4 - 1, side * 4 - 1), radius=CARD_RADIUS * 4, fill=255)
    pic.putalpha(big.resize((side, side), Image.Resampling.LANCZOS))
    return pic


def thumbs(folder: str, theme_name: str, theme: dict[str, str], seed: int, size: tuple[int, int],
           styles: list[str], image: str | None) -> list[tuple[str, str]]:
    """Preview cards for the picker, cached by content; returns (name, path) pairs."""
    width, height = size
    side = CARD_PX
    rh = side * 2                                    # render at 2x, then down: crisp and calm
    rw = max(rh, round(rh * width / height))
    key = "|".join(f"{k}={theme[k]}" for k in sorted(theme))
    os.makedirs(folder, exist_ok=True)
    made = []
    if image:
        st = os.stat(image)
        tag = f"{VERSION}|image|{os.path.abspath(image)}|{st.st_mtime_ns}|{st.st_size}|{side}"
        path = os.path.join(folder, f"{theme_name}-image-{hashlib.sha1(tag.encode()).hexdigest()[:12]}.png")
        if not os.path.exists(path):
            with Image.open(image) as im:
                pic = im.convert("RGB")
            save_png(card(pic, busiest(pic, 1.0), side), path, {}, level=6)
        made.append(("image", path))
    for style in styles:
        tag = f"{VERSION}|{style}|{seed}|{rw}x{rh}|{key}"
        path = os.path.join(folder, f"{theme_name}-{style}-{hashlib.sha1(tag.encode()).hexdigest()[:12]}.png")
        if not os.path.exists(path):
            big, focus = render(style, theme, rw, rh, seed)
            save_png(card(Image.fromarray(big), focus, side), path, {}, level=6)
        made.append((style, path))
    now = time.time()
    for _, path in made:
        try:
            os.utime(path, (now, now))
        except OSError:
            pass
    # Keep the folder small: the 60 newest previews survive. Only our own cards
    # (<theme>-<style>-<12 hex>.png) are ever pruned: --thumbs may point at a folder of
    # the user's own pictures.
    own = re.compile(r".+-(image|" + "|".join(map(re.escape, STYLES)) + r")-[0-9a-f]{12}\.png")
    try:
        files = sorted((os.path.join(folder, f) for f in os.listdir(folder) if own.fullmatch(f)),
                       key=os.path.getmtime, reverse=True)
        for old in files[60:]:
            os.unlink(old)
    except OSError:
        pass
    return made


# --- main ---------------------------------------------------------------------------

def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(
        prog="spark-wallpaper-gen.py",
        description="Render a wallpaper from a spark-desktop theme palette.")
    ap.add_argument("--theme", help="theme id from themes/: midnight, midnight-light (default: the one on screen)")
    ap.add_argument("--size", type=parse_size, default=(3840, 2160), help="WxH in pixels (default 3840x2160)")
    ap.add_argument("--seed", type=int, default=1, help="layout seed (default 1)")
    ap.add_argument("--out", help="output PNG path")
    ap.add_argument("--style", action="append",
                    help=f"style (default: the theme's wallpaper_style); one of: {', '.join(STYLES)}")
    ap.add_argument("--list-styles", action="store_true", help="print the style names and exit")
    ap.add_argument("--derive", metavar="IMAGE", help="write --panel and --lock from IMAGE")
    ap.add_argument("--panel", help="with --derive: the launcher's 640x1000 portrait crop")
    ap.add_argument("--lock", help="with --derive: the darkened, blurred lock-screen picture (--size)")
    ap.add_argument("--light", action="store_true", help="with --lock: washed out instead of darkened, for a light theme")
    ap.add_argument("--thumbs", metavar="DIR", help="render style previews into DIR")
    ap.add_argument("--image", help="with --thumbs: also preview this picture as 'image'")
    ap.add_argument("-v", "--verbose", action="store_true", help="timings (and descriptions with --list-styles)")
    args = ap.parse_args(argv)

    if args.list_styles:
        for name, text in STYLES.items():
            print(f"{name}\t{text}" if args.verbose else name)
        return 0
    if MISSING:
        print(f"spark-wallpaper-gen: needs numpy and Pillow ({MISSING})", file=sys.stderr)
        return 1
    start = time.perf_counter()

    if args.derive:
        if not (args.panel or args.lock):
            print("spark-wallpaper-gen: --derive needs --panel and/or --lock", file=sys.stderr)
            return 2
        try:
            derive(args.derive, args.size, args.panel, args.lock, args.light)
        except (OSError, ValueError, Image.DecompressionBombError) as exc:
            print(f"spark-wallpaper-gen: cannot derive from {args.derive}: {exc}", file=sys.stderr)
            return 1
        if args.verbose:
            print(f"derive {args.derive}: {time.perf_counter() - start:.2f}s", file=sys.stderr)
        return 0

    name = args.theme or sparklib.theme_id()
    try:
        theme = sparklib.read_theme(name)
    except OSError:
        print(f"spark-wallpaper-gen: no such theme '{name}' "
              f"(have: {', '.join(sparklib.theme_names())})", file=sys.stderr)
        return 1
    wanted = args.style or []
    for style in wanted:
        if style not in STYLES:
            print(f"spark-wallpaper-gen: unknown style '{style}' (have: {', '.join(STYLES)})", file=sys.stderr)
            return 2
    seed = args.seed % 2**32

    if args.thumbs:
        try:
            made = thumbs(args.thumbs, name, theme, seed, args.size, wanted or list(STYLES), args.image)
        except (OSError, KeyError, ValueError, Image.DecompressionBombError) as exc:
            print(f"spark-wallpaper-gen: previews: {exc}", file=sys.stderr)
            return 1
        for style, path in made:
            print(f"{style}\t{path}")
        if args.verbose:
            print(f"thumbs: {time.perf_counter() - start:.2f}s", file=sys.stderr)
        return 0

    if not args.out:
        print("spark-wallpaper-gen: --out is required", file=sys.stderr)
        return 2
    style = wanted[0] if wanted else theme.get("wallpaper_style") or DEFAULT_STYLE
    if style not in STYLES:
        print(f"spark-wallpaper-gen: unknown style '{style}', using {DEFAULT_STYLE}", file=sys.stderr)
        style = DEFAULT_STYLE
    width, height = args.size
    try:
        img, focus = render(style, theme, width, height, seed)
    except (KeyError, ValueError) as exc:
        print(f"spark-wallpaper-gen: theme '{name}': {exc}", file=sys.stderr)
        return 1
    rendered = time.perf_counter()
    try:
        save_png(img, args.out, {
            "Comment": f"theme={name} style={style} seed={seed} size={width}x{height} v{VERSION}",
            "spark-focus": focus_text(focus),
        })
    except OSError as exc:
        print(f"spark-wallpaper-gen: cannot write {args.out}: {exc}", file=sys.stderr)
        return 1
    if args.verbose:
        print(f"{name} {style} {width}x{height} seed {seed}: render {rendered - start:.2f}s, "
              f"save {time.perf_counter() - rendered:.2f}s -> {args.out}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
