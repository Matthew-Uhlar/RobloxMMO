#!/usr/bin/env python3
"""§61 layout-box renderer: draws the GUI trees written by
tools/render-uipolish.luau as layout boxes (one PNG per shot) and reports
findings. It reuses the layout engine of tools/rasterize-ui.py (UDim2,
AnchorPoint, list / grid layouts, padding, size constraints, AutomaticSize,
ScrollingFrame canvases) and adds UIScale (scaled about the AnchorPoint, as
Roblox does), so fitted panels are measured at their real on-screen size.

Boxes: the §61 HUD slots are dashed grey with their names; each ScreenGui's
top-level panels are tinted per gui; descendants are outlined (buttons green,
text boxes cyan, labels faint); findings are red.

Findings (printed, and written to <out>/issues.txt):
  overflow      a visible element reaches past the screen edge (not clipped)
  touch-target  a button / text box under 44 px on a touch viewport
  small-text    copy under the floor (12 px touch, 11 px desktop; Arcade
                counters 9 px) after scaling
  slot-overlap  a HUD panel (kind "hud") covering a HUD slot it does not own
  control-overlap  a button laid over another control or a line of copy in
                the same panel
Run Python with -I (isolated mode).
"""
import argparse
import importlib.util
import json
import os
import sys

sys.dont_write_bytecode = True  # importing rasterize-ui.py must not leave a __pycache__ in tools/

from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("rasterize_ui", os.path.join(HERE, "rasterize-ui.py"))
RU = importlib.util.module_from_spec(spec)
spec.loader.exec_module(RU)

TOUCH_MIN = 44
TEXT_FLOOR = {True: 12, False: 11}
COUNTER_FLOOR = 9
BUTTONS = ("TextButton", "ImageButton")
TEXT = ("TextLabel", "TextButton", "TextBox")
GUI_TINTS = [(247, 197, 72), (111, 227, 200), (195, 139, 255), (74, 168, 232), (255, 107, 90), (142, 224, 90), (240, 206, 130)]
# Which HUD slots a feature panel may sit on (its own slot, and slots that are
# mutually exclusive with it in play: the left-column trackers / coach chip
# never show in a crypt, raid or story fight).
OWN = {
    "CryptHud": {"featureHud", "mapBlock"}, "RaidHud": {"featureHud"}, "EncounterStrip": {"featureHud"},
    "DuelHud": {"duelHud", "actionLabel"}, "CryptSetChip": {"setChip"},
}
# Slots a HUD panel must never cover.
# (Transient overlays — toasts, the XP lane, the coach card, the level banner —
# draw above the HUD by design and are not guarded.)
GUARDED = ("map", "orbs", "sidebar", "hotbar", "action", "heartChip", "pouchChip", "chatTabs")

try:
    FONT = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", 11)
    FONT_B = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", 12)
except OSError:
    FONT = FONT_B = ImageFont.load_default()


def scale_of(node):
    s = 1.0
    for comp in node.comps.get("UIScale", []):
        v = comp.get("Scale", 1)
        if isinstance(v, (int, float)):
            s *= v
    return s


def intersects(a, b):
    return a[0] < b[2] and b[0] < a[2] and a[1] < b[3] and b[1] < a[3]


class Walker:
    def __init__(self, sw, sh, touch):
        self.sw, self.sh, self.touch = sw, sh, touch
        self.layout = RU.Layout()
        self.boxes = []  # (rect, node, depth, gui_index, clip, S)
        self.issues = []
        self.overlaps = []

    def walk_gui(self, gui, gi):
        if gui.get("Enabled", True) is False:
            return
        _, _, placements = self.layout.children(gui, self.sw, self.sh)
        for k, x, y, w, h in placements:
            self.walk(k, x, y, w, h, 1.0, 0, gi, (0, 0, self.sw, self.sh), k)

    def walk(self, node, px, py, pw, ph, S, depth, gi, clip, top):
        if not node.visible:
            return
        s = scale_of(node)
        if s != 1:
            a = node.get("AnchorPoint", [0, 0])
            ax, ay = px + pw * a[0], py + ph * a[1]
            pw, ph = pw * s, ph * s
            px, py = ax - pw * a[0], ay - ph * a[1]
            S = S * s
        rect = (px, py, px + pw, py + ph)
        self.boxes.append((rect, node, depth, gi, clip, S, top))
        lw, lh = (pw / S if S else pw), (ph / S if S else ph)
        pl, pt, pr, pb = RU.padding(node, lw, lh)
        inner = clip
        if node.cls == "ScrollingFrame" or node.get("ClipsDescendants") is True:
            inner = (max(clip[0], rect[0]), max(clip[1], rect[1]), min(clip[2], rect[2]), min(clip[3], rect[3]))
        if node.cls == "ScrollingFrame":
            cs = RU.udim2(node, "CanvasSize")
            canvas_w = max(lw, cs[0] * lw + cs[1])
            _, _, placements = self.layout.children(node, canvas_w - pl - pr, lh - pt - pb)
            cp = node.get("CanvasPosition", [0, 0])
            for k, x, y, w, h in placements:
                self.walk(k, px + (pl + x - cp[0]) * S, py + (pt + y - cp[1]) * S, w * S, h * S, S, depth + 1, gi, inner, top)
            return
        _, _, placements = self.layout.children(node, lw - pl - pr, lh - pt - pb)
        self.siblings(node, placements)
        for k, x, y, w, h in placements:
            self.walk(k, px + (pl + x) * S, py + (pt + y) * S, w * S, h * S, S, depth + 1, gi, inner, top)

    def siblings(self, parent, placements):
        """Text and buttons laid over each other inside one panel (absolute
        positioning gone wrong): a control over another control's copy."""
        kids = []
        for k, x, y, w, h in placements:
            if not k.visible or k.cls not in TEXT or w <= 1 or h <= 1:
                continue
            text = RU.text_of(k)[0]
            if k.cls != "TextButton" and not str(text).strip():
                continue
            kids.append((k, (x, y, x + w, y + h)))
        for i in range(len(kids)):
            for j in range(i + 1, len(kids)):
                a, ra = kids[i]
                b, rb = kids[j]
                if a.cls != "TextButton" and b.cls != "TextButton":
                    continue
                ix = min(ra[2], rb[2]) - max(ra[0], rb[0])
                iy = min(ra[3], rb[3]) - max(ra[1], rb[1])
                if ix > 4 and iy > 4:
                    self.overlaps.append(("control-overlap", a.name, b.name))

    def findings(self, slots, kind):
        out = []
        for rect, node, depth, gi, clip, S, top in self.boxes:
            w, h = rect[2] - rect[0], rect[3] - rect[1]
            if w <= 0.5 or h <= 0.5:
                continue
            # Only what is on screen counts (inside its clipping parents).
            vis = (max(rect[0], clip[0]), max(rect[1], clip[1]), min(rect[2], clip[2]), min(rect[3], clip[3]))
            if vis[2] - vis[0] <= 0.5 or vis[3] - vis[1] <= 0.5:
                continue
            name = node.name
            if clip == (0, 0, self.sw, self.sh) and (rect[0] < -0.5 or rect[1] < -0.5 or rect[2] > self.sw + 0.5 or rect[3] > self.sh + 0.5):
                if node.name != "Shadow" and (node.get("BackgroundTransparency", 0) < 1 or node.cls in TEXT or depth == 0):
                    out.append(("overflow", name, "%d,%d %dx%d" % (rect[0], rect[1], w, h)))
            if self.touch and node.cls in BUTTONS + ("TextBox",) and node.get("Active", True) is not False:
                if w < TOUCH_MIN - 0.5 or h < TOUCH_MIN - 0.5:
                    out.append(("touch-target", name, "%dx%d" % (round(w), round(h))))
            if node.cls in TEXT and not node.get("TextScaled", False):
                text = RU.text_of(node)[0]
                if text and str(text).strip():
                    size = node.get("TextSize", 14) * S
                    font = str(node.get("Font", ""))
                    # Arcade counters and 1-2 character glyph badges (initials, tier letters) use the counter floor.
                    floor = COUNTER_FLOOR if font == "Arcade" or len(str(text).strip()) <= 2 else TEXT_FLOOR[self.touch]
                    if size < floor - 0.05:
                        out.append(("small-text", name, "%.1fpx < %d" % (size, floor)))
            scrim = w >= self.sw * 0.95 and h >= self.sh * 0.95
            if kind == "hud" and depth == 0 and slots and not scrim:
                own = OWN.get(name, set())
                for sname in GUARDED:
                    r = slots.get(sname)
                    if not r or sname in own:
                        continue
                    if intersects(rect, (r["x"], r["y"], r["x"] + r["w"], r["y"] + r["h"])):
                        out.append(("slot-overlap", name, sname))
        out.extend(self.overlaps)
        seen, uniq = set(), []
        for i in out:
            if i not in seen:
                seen.add(i)
                uniq.append(i)
        return uniq


def dashed(draw, r, color, dash=6):
    x0, y0, x1, y1 = r
    for x in range(int(x0), int(x1), dash * 2):
        draw.line([(x, y0), (min(x + dash, x1), y0)], fill=color)
        draw.line([(x, y1), (min(x + dash, x1), y1)], fill=color)
    for y in range(int(y0), int(y1), dash * 2):
        draw.line([(x0, y), (x0, min(y + dash, y1))], fill=color)
        draw.line([(x1, y), (x1, min(y + dash, y1))], fill=color)


def draw_shot(doc, shot, out_dir):
    sw, sh = doc["screen"]
    touch = shot.get("touch", doc.get("touch", False))
    img = Image.new("RGB", (sw, sh), (18, 24, 32))
    d = ImageDraw.Draw(img, "RGBA")
    # 8 / 16 px safe margins.
    m = 8 if sh < 520 else 16
    d.rectangle([m, m, sw - m, sh - m], outline=(60, 72, 88, 255))
    slots = shot.get("slots") or {}
    popup = shot.get("kind") == "popup"
    for name, r in slots.items():
        rect = (r["x"], r["y"], r["x"] + r["w"], r["y"] + r["h"])
        if shot.get("kind") == "slots":
            d.rectangle(rect, fill=(120, 140, 160, 40))
        if popup and name not in GUARDED:
            continue
        dashed(d, rect, (110, 122, 136, 140) if popup else (150, 165, 180, 220))
        if not popup:
            d.text((rect[0] + 3, rect[1] + 2), name, fill=(190, 200, 210, 255), font=FONT)
    guis = [RU.Node(g) for g in shot["guis"]]
    walker = Walker(sw, sh, touch)
    for gi, g in enumerate(guis):
        walker.walk_gui(g, gi)
    issues = walker.findings(slots, shot.get("kind"))
    bad = {(i[1]) for i in issues}
    for rect, node, depth, gi, clip, S, top in walker.boxes:
        w, h = rect[2] - rect[0], rect[3] - rect[1]
        if w <= 0.5 or h <= 0.5:
            continue
        r = (max(rect[0], clip[0]), max(rect[1], clip[1]), min(rect[2], clip[2]), min(rect[3], clip[3]))
        if r[2] <= r[0] or r[3] <= r[1]:
            continue
        tint = GUI_TINTS[gi % len(GUI_TINTS)]
        if depth == 0:
            d.rectangle(r, fill=tint + (46,), outline=tint + (255,), width=2)
            d.text((r[0] + 4, r[1] + 3), node.name, fill=tint + (255,), font=FONT_B)
        elif node.cls in BUTTONS:
            small = touch and (w < TOUCH_MIN - 0.5 or h < TOUCH_MIN - 0.5)
            d.rectangle(r, fill=(80, 200, 120, 40), outline=(255, 80, 70, 255) if small else (90, 220, 130, 230), width=2 if small else 1)
        elif node.cls == "TextBox":
            d.rectangle(r, fill=(80, 200, 230, 40), outline=(90, 210, 240, 230))
        elif node.cls in TEXT:
            text = node.get("Text", "")
            if text:
                d.rectangle(r, outline=(200, 205, 215, 70))
                d.line([(r[0], r[3] - 1), (r[0] + min(w, 6 + len(str(text)) * node.get("TextSize", 12) * S * 0.5), r[3] - 1)], fill=(230, 232, 236, 130))
        elif node.cls in ("Frame", "ScrollingFrame", "ViewportFrame", "CanvasGroup", "ImageLabel"):
            if node.get("BackgroundTransparency", 0) < 0.95 or node.cls == "ScrollingFrame":
                d.rectangle(r, outline=tint + (110,))
        if node.name in bad and depth <= 2:
            d.rectangle(r, outline=(255, 60, 60, 255), width=2)
    # Legend.
    label = "%s  %dx%d  %s  ·  %d finding%s" % (shot["id"], sw, sh, "touch" if touch else "mouse", len(issues), "" if len(issues) == 1 else "s")
    d.rectangle([0, sh - 18, sw, sh], fill=(0, 0, 0, 170))
    d.text((6, sh - 16), label, fill=(240, 240, 240, 255), font=FONT)
    folder = os.path.join(out_dir, doc["label"])
    os.makedirs(folder, exist_ok=True)
    img.save(os.path.join(folder, shot["id"] + ".png"), optimize=True)
    return issues


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("trees", nargs="+")
    args = ap.parse_args()
    lines = []
    total = 0
    for path in args.trees:
        with open(path) as fh:
            doc = json.load(fh)
        for shot in doc["shots"]:
            issues = draw_shot(doc, shot, args.out)
            total += len(issues)
            for i in issues:
                lines.append("\t".join([doc["label"], shot["id"]] + [str(x) for x in i]))
        print("drew %d shots at %s" % (len(doc["shots"]), doc["label"]))
    with open(os.path.join(args.out, "issues.txt"), "w") as fh:
        fh.write("\n".join(lines) + ("\n" if lines else ""))
    print("findings: %d (see %s)" % (total, os.path.join(args.out, "issues.txt")))


if __name__ == "__main__":
    main()
