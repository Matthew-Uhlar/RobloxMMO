"""Headless previews of the §62 combat VFX (Pillow + numpy, no Studio).

Reads the rules from shared/CombatVfx.lua through tools/dump-combatvfx.luau
and draws them the way combatvfx.client.lua builds them: SurfaceGui decals
(base disc / band at the tone's alpha, the UIGradient pattern, the rim
stroke, the fill frame, the safe disc and its concentric rings, the lethal
double rim, cone rays, the beam core), cast glyph circles, bolt and trail
colours, swing trails per rarity, hit-spark palettes and hitsplat accents.
Flat 2D, top-down: no lighting, bloom or particles.

    python3 tools/render-combatvfx.py OUT_DIR

Writes OUT_DIR/combatvfx-telegraphs.png and OUT_DIR/combatvfx-palettes.png.
"""
import json
import math
import os
import subprocess
import sys

import numpy
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FONT = os.path.join(ROOT, "tools", "fonts", "FredokaOne-Regular.ttf")
PX = 8  # SurfaceGui PixelsPerStud in combatvfx.client.lua
S = 1.4  # preview scale (pixels per GUI pixel)


def dump():
    out = subprocess.run(["lune", "run", "tools/dump-combatvfx.luau"], cwd=ROOT, check=True, capture_output=True, text=True).stdout
    return json.loads(out)


def rgb(h):
    h = h.lstrip("#")
    return numpy.array([int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)], dtype=numpy.float64) / 255


def font(size):
    return ImageFont.truetype(FONT, int(size))


class Canvas:
    """A float RGB canvas with alpha compositing helpers."""

    def __init__(self, w, h, top="1C2733", bottom="0F151C"):
        self.w, self.h = w, h
        t = numpy.linspace(0, 1, h)[:, None, None]
        self.img = rgb(top)[None, None, :] * (1 - t) + rgb(bottom)[None, None, :] * t
        self.img = numpy.repeat(self.img, w, axis=1)

    def over(self, x0, y0, color, alpha):
        """Composite a (h, w) alpha mask of one colour at (x0, y0)."""
        h, w = alpha.shape
        x1, y1 = min(self.w, x0 + w), min(self.h, y0 + h)
        if x0 >= self.w or y0 >= self.h or x1 <= 0 or y1 <= 0:
            return
        ax0, ay0 = max(0, -x0), max(0, -y0)
        a = alpha[ay0:ay0 + (y1 - max(0, y0)), ax0:ax0 + (x1 - max(0, x0))][..., None]
        region = self.img[max(0, y0):y1, max(0, x0):x1]
        c = color if color.ndim == 1 else color[ay0:ay0 + a.shape[0], ax0:ax0 + a.shape[1]]
        region[:] = region * (1 - a) + c * a

    def floor(self, x0, y0, w, h, base="3A4048", seam="2E3238", cell=26):
        """Flagstone arena floor under a decal (so alphas read like in game)."""
        yy, xx = numpy.mgrid[0:h, 0:w]
        n = (numpy.sin(xx * 0.37) * numpy.cos(yy * 0.29) + numpy.sin((xx + yy) * 0.11)) * 0.03
        col = rgb(base)[None, None, :] + n[..., None]
        grid = ((xx % cell) < 2) | ((yy % cell) < 2)
        col[grid] = rgb(seam)
        self.img[y0:y0 + h, x0:x0 + w] = numpy.clip(col, 0, 1)

    def image(self):
        return Image.fromarray((numpy.clip(self.img, 0, 1) * 255).astype(numpy.uint8))


def disc_mask(size, radius, cx=None, cy=None, soft=1.2):
    cx = size / 2 if cx is None else cx
    cy = size / 2 if cy is None else cy
    yy, xx = numpy.mgrid[0:size, 0:size] + 0.5
    d = numpy.sqrt((xx - cx) ** 2 + (yy - cy) ** 2)
    return numpy.clip((radius - d) / soft + 0.5, 0, 1)


def ring_mask(size, radius, thickness):
    """A UIStroke on a round frame: drawn just outside the radius (Border mode)."""
    yy, xx = numpy.mgrid[0:size, 0:size] + 0.5
    d = numpy.sqrt((xx - size / 2) ** 2 + (yy - size / 2) ** 2)
    return numpy.clip(numpy.minimum(d - radius, radius + thickness - d) / 1.2 + 0.5, 0, 1)


def rect_mask(w, h, x0, y0, x1, y1):
    yy, xx = numpy.mgrid[0:h, 0:w] + 0.5
    return ((xx >= x0) & (xx <= x1) & (yy >= y0) & (yy <= y1)).astype(numpy.float64)


def pattern(w, h, stops, rotation):
    """UIGradient Transparency stops across a w x h box at `rotation` degrees -> opacity factor."""
    if not stops:
        return numpy.ones((h, w))
    r = math.radians(rotation)
    yy, xx = numpy.mgrid[0:h, 0:w] + 0.5
    ext = abs(w * math.cos(r)) + abs(h * math.sin(r))
    t = ((xx - w / 2) * math.cos(r) + (yy - h / 2) * math.sin(r)) / ext + 0.5
    t = numpy.clip(t, 0, 1)
    times = [s[0] for s in stops]
    alphas = [s[1] for s in stops]
    a = numpy.interp(t, times, alphas)
    return 1 - a


def decal(cv, d, shape, tone, progress, size_studs, flash=None, lethal=False, frac=None, rays=None):
    """Returns (w, h, layers) for a decal: layers = [(color, alpha mask)] bottom to top."""
    tones = d["tones"]
    t = tones[tone]
    layers = []
    if shape in ("circle", "ring", "safe"):
        n = int(size_studs * PX * S)
        R = n / 2
        stops = d["patterns"][tone]
        rot = d["rotation"][t["pattern"]]
        base_alpha = 1 - (0.62 if shape == "safe" else 0.6)
        if flash is not None:
            base_alpha = 1 - 0.25
        base = disc_mask(n, R) * base_alpha * pattern(n, n, stops, rot)
        color = rgb(t["fill"])
        if flash is not None and flash["white"] > 0:
            color = color * (1 - flash["white"]) + flash["white"]
        layers.append((color, base))
        layers.append((rgb(t["edge"]), ring_mask(n, R - 5 * S, 5 * S) * 0.9))
        if tone == "lethal":
            layers.append((rgb(t["edge"]), ring_mask(n, R - 7 * S - 3 * S, 3 * S) * 0.85))
        if shape == "safe":
            s = 1 - (1 - frac) * progress
            layers.append((rgb(t["edge"]), ring_mask(n, R * s, 6 * S) * 0.9))
            safe = tones["safe"]
            layers.append((rgb(safe["fill"]), disc_mask(n, R * frac) * 0.65))
            layers.append((rgb(safe["edge"]), ring_mask(n, R * frac, 5 * S)))
            for i in range(2):
                k = frac * (0.7 - 0.3 * i)
                layers.append((rgb(safe["edge"]), ring_mask(n, R * k, 3 * S) * 0.8))
        else:
            layers.append((rgb(t["fill"]), disc_mask(n, R * progress) * 0.65))
            if shape == "ring":
                ripple = (progress * 1.7) % 1
                layers.append((rgb(t["edge"]), ring_mask(n, R * ripple, 2 * S) * (0.7 - 0.7 * ripple)))
        return n, n, layers
    if shape == "cone":
        n = int(size_studs * 2 * PX * S)
        mask = numpy.zeros((n, n))
        for ray in rays:
            ln = 0.5 * progress * n
            width = ray["width"] * ln
            a = math.radians(ray["deg"])
            yy, xx = numpy.mgrid[0:n, 0:n] + 0.5
            ox, oy = xx - n / 2, yy - n / 2
            along = ox * math.sin(a) - oy * math.cos(a)
            across = ox * math.cos(a) + oy * math.sin(a)
            mask = numpy.maximum(mask, ((along >= 0) & (along <= ln) & (numpy.abs(across) <= width / 2)).astype(float))
        # The full reach as a faint outline (the rays' end).
        reach = numpy.zeros((n, n))
        for ray in rays:
            ln = 0.5 * n
            a = math.radians(ray["deg"])
            yy, xx = numpy.mgrid[0:n, 0:n] + 0.5
            ox, oy = xx - n / 2, yy - n / 2
            along = ox * math.sin(a) - oy * math.cos(a)
            across = ox * math.cos(a) + oy * math.sin(a)
            reach = numpy.maximum(reach, ((along >= 0) & (along <= ln) & (numpy.abs(across) <= ray["width"] * ln / 2)).astype(float))
        layers.append((rgb(t["fill"]), reach * 0.18 * pattern(n, n, d["patterns"][tone], 45)))
        layers.append((rgb(t["fill"]), mask * 0.55))
        return n, n, layers
    raise ValueError(shape)


def band(d, tone, w_studs, l_studs, progress, from_centre=False, core=False, flash=None):
    t = d["tones"][tone]
    w, h = int(w_studs * PX * S * 0.5), int(l_studs * PX * S * 0.5)  # bands are long: draw at half scale
    stops = d["patterns"][tone]
    rot = d["rotation"][t["pattern"]]
    layers = []
    color = rgb(t["fill"])
    alpha = 0.4 if flash is None else 0.75
    if flash is not None and flash["white"] > 0:
        color = color * (1 - flash["white"]) + flash["white"]
    layers.append((color, numpy.ones((h, w)) * alpha * pattern(w, h, stops, rot)))
    edge = numpy.zeros((h, w))
    e = max(2, int(5 * S * 0.5))
    edge[:e, :] = 1
    edge[-e:, :] = 1
    edge[:, :e] = 1
    edge[:, -e:] = 1
    layers.append((rgb(t["edge"]), edge * 0.9))
    if from_centre:
        fh = h * progress
        layers.append((rgb(t["fill"]), rect_mask(w, h, 0, h / 2 - fh / 2, w, h / 2 + fh / 2) * 0.65))
    else:
        layers.append((rgb(t["fill"]), rect_mask(w, h, 0, h - h * progress, w, h) * 0.65))
    if core:
        layers.append((rgb(t["edge"]), rect_mask(w, h, w / 2 - 1.5, 0, w / 2 + 1.5, h) * 0.8))
    if tone == "lethal":
        inset = numpy.zeros((h, w))
        k = e + 3
        inset[k:k + 2, k:w - k] = 1
        inset[h - k - 2:h - k, k:w - k] = 1
        inset[k:h - k, k:k + 2] = 1
        inset[k:h - k, w - k - 2:w - k] = 1
        layers.append((rgb(t["edge"]), inset * 0.85))
    return w, h, layers


def put(canvas, x, y, w, h, layers):
    for color, alpha in layers:
        canvas.over(x, y, color, alpha)


def label(draw, x, y, text, size=15, fill=(235, 228, 210), anchor="la"):
    draw.text((x, y), text, font=font(size), fill=fill, anchor=anchor, stroke_width=2, stroke_fill=(12, 16, 22))


def telegraphs(d, path):
    cols = [("0.3 of the windup", 0.3, None), ("0.7: urgent", 0.7, None), ("impact (Flashing on)", 1.0, d["flash"]["on"]),
            ("impact (Flashing off)", 1.0, d["flash"]["off"]), ("signature (lethal), 0.7", 0.7, "lethal")]
    rows = d["shapeOrder"]
    cw, ch = 250, 240
    W, H = 190 + cw * len(cols), 90 + ch * len(rows) + 300
    cv = Canvas(W, H)
    img = None
    layouts = []
    for r, shape in enumerate(rows):
        y0 = 90 + r * ch
        for c, (title, progress, flash) in enumerate(cols):
            x0 = 190 + c * cw
            cv.floor(x0 + 8, y0 + 8, cw - 16, ch - 16)
            tone = d["shapes"][shape]["tone"]
            fl = None
            if flash == "lethal":
                if tone == "danger":
                    tone = "lethal"
            elif flash is not None:
                fl = flash
            cx, cy = x0 + cw // 2, y0 + ch // 2
            if shape in ("circle", "ring"):
                w, h, layers = decal(cv, d, shape, tone, progress, 20, flash=fl)
            elif shape == "safe":
                outer = "lethal" if flash == "lethal" else "danger"
                w, h, layers = decal(cv, d, "safe", outer, progress, 19, flash=fl, frac=8 / 22)
            elif shape == "cone":
                w, h, layers = decal(cv, d, "cone", tone, progress, 10, rays=d["coneRays"])
                layers = [(c, a) for c, a in layers]
                cy += h // 4
            elif shape in ("line", "beam"):
                w, h, layers = band(d, tone, 6 if shape == "beam" else 3, 40, progress, core=shape == "beam", flash=fl)
            elif shape == "cross":
                w1, h1, l1 = band(d, tone, 7, 40, progress, from_centre=True, flash=fl)
                put(cv, cx - w1 // 2, cy - h1 // 2, w1, h1, l1)
                # The second arm: the same band turned 90 degrees.
                l2 = [(col, numpy.rot90(a)) for col, a in l1]
                put(cv, cx - h1 // 2, cy - w1 // 2, h1, w1, l2)
                layouts.append((x0, y0))
                continue
            elif shape == "half":
                w, h, layers = band(d, tone, 40, 34, progress, flash=fl)
            elif shape == "tiles":
                cell = 34
                for i in range(5):
                    for j in range(5):
                        charged = (i * 7 + j * 3) % 5 in (0, 2)
                        x = cx - int(2.5 * cell) + i * cell
                        y = cy - int(2.5 * cell) + j * cell
                        if charged:
                            w, h, layers = band(d, "lethal" if flash == "lethal" else "danger", cell / (PX * S * 0.5) - 0.3, cell / (PX * S * 0.5) - 0.3,
                                                progress, from_centre=True, flash=fl)
                            put(cv, x + 1, y + 1, w, h, layers)
                continue
            put(cv, cx - w // 2, cy - h // 2, w, h, layers)
    # Colour-blind strip: each tone with its own pattern under three simulations.
    y0 = 90 + len(rows) * ch + 40
    sims = [("normal vision", None), ("protanopia", "protanopia"), ("deuteranopia", "deuteranopia"), ("tritanopia", "tritanopia")]
    for c, (title, kind) in enumerate(sims):
        x0 = 190 + c * 300
        for k, tone in enumerate(["danger", "safe", "lethal"]):
            t = d["tones"][tone] if kind is None else d["cvd"][kind][tone]
            sub = dict(d)
            sub["tones"] = dict(d["tones"])
            sub["tones"][tone] = dict(d["tones"][tone], fill=t["fill"], edge=t["edge"], deep=t["deep"])
            if tone == "safe":
                sub["tones"]["danger"] = dict(d["tones"]["danger"], **({} if kind is None else d["cvd"][kind]["danger"]))
                w, h, layers = decal(cv, sub, "safe", "danger", 0.5, 12, frac=0.5)
            else:
                w, h, layers = decal(cv, sub, "circle", tone, 0.5, 11)
            cv.floor(x0 + k * 95, y0 + 20, 92, 120)
            put(cv, x0 + k * 95 + 46 - w // 2, y0 + 80 - h // 2, w, h, layers)
    img = cv.image()
    draw = ImageDraw.Draw(img)
    label(draw, 20, 18, "Telegraph decals (§62): every shape, fill to the server's impact, Flashing on / off, lethal signature tone", 22, (255, 216, 107))
    label(draw, 20, 50, "danger = orange-red diagonal stripes   ·   safe = sky blue concentric rings   ·   lethal = crimson bars + gold double rim", 15)
    for c, (title, _, _) in enumerate(cols):
        label(draw, 190 + c * cw + cw // 2, 76, title, 15, anchor="mm")
    for r, shape in enumerate(rows):
        server = d["shapes"][shape]["server"]
        label(draw, 20, 90 + r * ch + ch // 2 - 22, shape, 20, (255, 216, 107))
        label(draw, 20, 90 + r * ch + ch // 2 + 4, "server: " + server, 13)
        label(draw, 20, 90 + r * ch + ch // 2 + 24, d["shapes"][shape]["hint"][:22], 11, (169, 189, 193))
    y0 = 90 + len(rows) * ch + 40
    label(draw, 20, y0 - 30, "Colour-blind check: danger · safe · lethal under simulated colour-vision deficiency (patterns carry the meaning too)", 16, (255, 216, 107))
    for c, (title, _) in enumerate(sims):
        label(draw, 190 + c * 300 + 140, y0 + 160, title, 15, anchor="mm")
    img.save(path)
    return img


def palettes(d, path):
    order = [e for e in d["order"]]
    W = 1700
    cell = 132
    H = 120 + 250 + 60 + len(d["weapons"]) * 58 + 300 + 220
    cv = Canvas(W, H)
    texts = []
    # 1. Schools: glyph circle, bolt, impact decal, swatches.
    x0, y0 = 30, 110
    for i, name in enumerate(order):
        e = d["elements"][name]
        col, row = i % 12, i // 12
        x, y = x0 + col * 138, y0 + row * 250
        cv.floor(x, y, cell, 230, base="2C3138", seam="24282E", cell=22)
        n = 110
        glyph = e["cast"]["glyph"]
        tier = d["tiers"]["Cascade"]
        accent = d["elements"][tier["accent"]]
        layers = [(rgb(e["deep"]), disc_mask(n, n / 2) * 0.25), (rgb(e["glow"]), ring_mask(n, n / 2 - 4 * S, 4 * S) * 0.9)]
        for k in range(min(2, glyph["rings"] + tier["rings"] - 1)):
            rr = n / 2 * (0.78 - 0.2 * k)
            layers.append((rgb(accent["glow"] if k == 0 else e["glow"]), ring_mask(n, rr, 3 * S) * 0.85))
        yy, xx = numpy.mgrid[0:n, 0:n] + 0.5
        for k in range(min(7, glyph["spokes"])):
            a = math.radians(k * 180 / glyph["spokes"])
            across = numpy.abs((xx - n / 2) * math.sin(a) - (yy - n / 2) * math.cos(a))
            along = numpy.abs((xx - n / 2) * math.cos(a) + (yy - n / 2) * math.sin(a))
            layers.append((rgb(e["core"]), ((across <= 1.4) & (along <= n * 0.46)).astype(float) * 0.75))
        layers.append((rgb(accent["core"]), disc_mask(n, n * 0.11) * 0.8))
        put(cv, x + 11, y + 8, n, n, layers)
        # Bolt: core + glow + a trail that fades to the left.
        bw, bh = 120, 34
        tx = numpy.linspace(1, 0, bw)[None, :]
        yy, xx = numpy.mgrid[0:bh, 0:bw] + 0.5
        width = (bh / 2 - 2) * tx
        trail = (numpy.abs(yy - bh / 2) <= width).astype(float) * (1 - tx) ** 0.0 * tx ** 0.8
        trail_col = rgb(e["glow"])[None, None, :] * (1 - tx[..., None]) + rgb(e["trail"])[None, None, :] * tx[..., None]
        trail_col = numpy.repeat(trail_col, bh, axis=0)
        cv.over(x + 6, y + 126, trail_col, trail * 0.85)
        size = e["bolt"]["size"] * 22
        cv.over(x + 6, y + 126, rgb(e["glow"]), disc_mask(bh, size * 0.9, cx=bw - 14, cy=bh / 2, soft=4)[:, :bh] * 0 if False else numpy.zeros((bh, bw)))
        glow = numpy.clip((size * 1.1 - numpy.sqrt((xx - (bw - 16)) ** 2 + (yy - bh / 2) ** 2)) / 6, 0, 1)
        core = numpy.clip((size * 0.55 - numpy.sqrt((xx - (bw - 16)) ** 2 + (yy - bh / 2) ** 2)) / 1.2, 0, 1)
        cv.over(x + 6, y + 126, rgb(e["glow"]), glow * 0.7)
        cv.over(x + 6, y + 126, rgb(e["core"]), core)
        # Impact decal.
        spec = d["decals"][e["impact"]["decal"]]
        n2 = 56
        layers = [(rgb(spec["color"]), disc_mask(n2, n2 / 2) * (1 - spec["alpha"])), (rgb(e["glow"] if spec["pattern"] == "runes" else spec["rim"]), ring_mask(n2, n2 / 2 - 3 * S, 3 * S) * 0.7)]
        if spec["pattern"] not in ("char", "spiral"):
            yy2, xx2 = numpy.mgrid[0:n2, 0:n2] + 0.5
            for k in range(1, 6):
                a = math.radians(k / 5 * 360 + 17 * k)
                across = numpy.abs((xx2 - n2 / 2) * math.sin(a) - (yy2 - n2 / 2) * math.cos(a))
                along = numpy.abs((xx2 - n2 / 2) * math.cos(a) + (yy2 - n2 / 2) * math.sin(a))
                th = 1 if spec["pattern"] == "fracture" else 2
                layers.append((rgb(e["glow"] if spec["pattern"] == "runes" else spec["rim"]), ((across <= th) & (along <= n2 * (0.9 - 0.08 * k) / 2)).astype(float) * 0.65))
        put(cv, x + 70, y + 166, n2, n2, layers)
        # Swatches.
        for k, key in enumerate(["core", "glow", "trail", "deep"]):
            cv.over(x + 8 + k * 15, y + 176, rgb(e[key]), numpy.ones((14, 13)))
        texts.append((x + cell // 2, y + 124, name, 15, (255, 216, 107)))
        texts.append((x + 8, y + 196, e["bolt"]["shape"], 11, (200, 210, 214)))
        texts.append((x + 8, y + 211, e["impact"]["decal"], 11, (200, 210, 214)))
    # 2. Weapons: swing trail ribbons per rarity + crit.
    y0 = 120 + 250 + 30
    texts.append((30, y0 - 26, "Swing trails per weapon class · rarity tint Common to Mythic · Epic crit", 18, (255, 216, 107)))
    classes = sorted(d["weapons"].keys(), key=lambda c: (d["weapons"][c]["spec"]["weight"], c))
    for r, cls in enumerate(classes):
        w = d["weapons"][cls]
        y = y0 + r * 58
        texts.append((30, y + 14, cls, 16, (235, 228, 210)))
        texts.append((30, y + 34, w["spec"]["trail"] + " · " + w["spec"]["weight"], 11, (169, 189, 193)))
        if w["spec"]["trail"] in ("snap", "channel"):
            # No blade ribbon in game: bows snap the string at the loose, staves / wands channel the cast.
            cv.floor(200, y, 1430, 52, base="2C3138", seam="24282E", cell=22)
            texts.append((215, y + 18, "no blade ribbon: " + ("a string-snap puff at the loose, then the arrow's vane trail"
                          if w["spec"]["trail"] == "snap" else "the hand glow + glyph circle above, released at the thrust / flick"), 14, (200, 210, 214)))
            continue
        for k, rar in enumerate(d["rarities"] + ["crit"]):
            look = w["looks"][rar]
            x = 200 + k * 205
            cv.floor(x, y, 196, 52, base="2C3138", seam="24282E", cell=22)
            bw, bh = 180, 44
            yy, xx = numpy.mgrid[0:bh, 0:bw] + 0.5
            # A crescent: the arc of the swing with the trail fading toward its start.
            cx, cy, rad = bw / 2, bh * 2.6, bh * 2.4
            dist = numpy.sqrt((xx - cx) ** 2 + (yy - cy) ** 2)
            thick = look["width"] * 9
            ang = numpy.arctan2(xx - cx, cy - yy)
            k_t = numpy.clip((ang + 0.42) / 0.84, 0, 1)
            m = ((dist <= rad) & (dist >= rad - thick * k_t)).astype(float) * k_t ** 1.2
            colr = rgb(look["edge"])[None, None, :] * k_t[..., None] + rgb(look["color"])[None, None, :] * (1 - k_t[..., None])
            cv.over(x + 8, y + 4, colr, m * 0.95)
            texts.append((x + 98, y + 46, rar, 10, (200, 210, 214)))
    # 3. Materials.
    y0 = y0 + len(classes) * 58 + 40
    texts.append((30, y0 - 10, "Hit sparks by target material", 18, (255, 216, 107)))
    rng = numpy.random.default_rng(7)
    for i, (mat, spec) in enumerate(sorted(d["materials"].items())):
        x = 30 + i * 300
        cv.floor(x, y0 + 20, 280, 150, base="2C3138", seam="24282E", cell=22)
        for k in range(int(spec["count"] * 3)):
            ang = rng.uniform(0, 2 * math.pi)
            dist = rng.uniform(6, 60) * spec["speed"] / 22 + 8
            px, py = x + 140 + math.cos(ang) * dist, y0 + 95 + math.sin(ang) * dist * 0.7 + (spec["gravity"] / 50) * dist * 0.4
            col = rgb(spec["colors"][k % 2])
            n = 12
            if spec["streak"]:
                yy, xx = numpy.mgrid[0:n, 0:n] + 0.5
                along = (xx - n / 2) * math.cos(ang) + (yy - n / 2) * math.sin(ang)
                across = -(xx - n / 2) * math.sin(ang) + (yy - n / 2) * math.cos(ang)
                m = ((numpy.abs(along) <= 5) & (numpy.abs(across) <= 0.9)).astype(float)
            elif spec["kind"] == "wisps":
                m = disc_mask(n, 4.5, soft=3) * 0.7
            elif spec["kind"] == "chips":
                m = rect_mask(n, n, 3, 3, 8, 7)
            else:
                m = disc_mask(n, 3)
            cv.over(int(px), int(py), col, m)
        texts.append((x + 140, y0 + 180, mat + " (" + spec["kind"] + ")", 15, (235, 228, 210)))
    # 4. Splat accents.
    y0 = y0 + 230
    texts.append((30, y0 - 10, "Damage numbers by type (§34 badge + §62 accents)", 18, (255, 216, 107)))
    splats = [("hit", "C8282C", "4E0A0C", "24", None, None), ("crit", "FF9A1F", "FFD86B", "88", None, None),
              ("Ember", "C8282C", d["elements"]["Ember"]["glow"], "31", d["elements"]["Ember"]["trail"], None),
              ("Tide", "C8282C", d["elements"]["Tide"]["glow"], "29", d["elements"]["Tide"]["trail"], None),
              ("Gale", "C8282C", d["elements"]["Gale"]["glow"], "27", d["elements"]["Gale"]["trail"], None),
              ("Stone", "C8282C", d["elements"]["Stone"]["glow"], "33", d["elements"]["Stone"]["trail"], None),
              ("poison", d["splat"]["poison"]["fill"], d["splat"]["poison"]["edge"], "7", None, "poison"),
              ("heal", d["splat"]["heal"]["fill"], d["splat"]["heal"]["edge"], "+25", None, None)]
    for i, (name, fill, edge, text, pip, tag) in enumerate(splats):
        x = 40 + i * 200
        n = 56
        yy, xx = numpy.mgrid[0:n, 0:n] + 0.5
        diamond = (numpy.abs(xx - n / 2) + numpy.abs(yy - n / 2) <= n / 2 - 4).astype(float)
        rim = ((numpy.abs(xx - n / 2) + numpy.abs(yy - n / 2) <= n / 2) & ~(numpy.abs(xx - n / 2) + numpy.abs(yy - n / 2) <= n / 2 - 4)).astype(float)
        if name == "crit":
            star = numpy.zeros((n, n))
            ang = numpy.arctan2(yy - n / 2, xx - n / 2)
            dd = numpy.sqrt((xx - n / 2) ** 2 + (yy - n / 2) ** 2)
            star = (dd <= n / 2 * (0.75 + 0.25 * numpy.cos(ang * 8))).astype(float)
            cv.over(x + 70, y0 + 20, rgb(fill) * 0.65 + 0.35, star * 0.85)
        shade = numpy.linspace(1, 0.6, n)[:, None, None] * rgb(fill)[None, None, :]
        cv.over(x + 70, y0 + 20, numpy.repeat(shade, n, axis=1), diamond)
        cv.over(x + 70, y0 + 20, rgb(edge), rim)
        if pip:
            pn = 14
            pm = (numpy.abs(numpy.mgrid[0:pn, 0:pn][1] + 0.5 - pn / 2) + numpy.abs(numpy.mgrid[0:pn, 0:pn][0] + 0.5 - pn / 2) <= pn / 2).astype(float)
            cv.over(x + 70 + 44, y0 + 14, rgb(pip), pm)
        texts.append((x + 98, y0 + 48, text, 18, (255, 255, 255)))
        if tag:
            texts.append((x + 98, y0 + 88, tag, 13, (200, 242, 122)))
        texts.append((x + 98, y0 + 110, name, 14, (235, 228, 210)))
    img = cv.image()
    draw = ImageDraw.Draw(img)
    label(draw, 20, 18, "Combat VFX palettes (§62): spell schools — glyph circle (Cascade tier) · bolt · impact decal · swatches", 22, (255, 216, 107))
    label(draw, 20, 52, "Inner glyph ring and centre = the tier's catalyst rune (Spark / Void / Torrent); spokes / rings / spin differ per school", 15)
    for x, y, text, size, fill in texts:
        label(draw, x, y, text, size, fill, anchor="mm" if size >= 15 and x > 60 else "la")
    img.save(path)
    return img


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "docs", "screenshots")
    os.makedirs(out, exist_ok=True)
    d = dump()
    telegraphs(d, os.path.join(out, "combatvfx-telegraphs.png"))
    palettes(d, os.path.join(out, "combatvfx-palettes.png"))
    print("wrote", os.path.join(out, "combatvfx-telegraphs.png"), os.path.join(out, "combatvfx-palettes.png"))


if __name__ == "__main__":
    main()
