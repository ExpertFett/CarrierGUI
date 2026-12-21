#!/usr/bin/env python3
"""
Smooth artwork for the panel's diagrams (replaces the dot-built "pixel art").

Each picture is drawn 4x oversized and scaled down to 2x the widget size, so
edges are anti-aliased and it stays sharp when the panel is scaled up.

    python Tools/gen_scope_art.py [previewdir]

writes Hooks/art_*.tga (32-bit, bottom-up, the same header as the stock
Supercarrier pictures) and, when a folder is given, PNG previews.

The dialog shows each one in a `picture` widget on layer 3: above the old
dot-built drawing (layer 2), below the live blips and labels (layer 4).  If a
picture does not load, the old drawing is still there underneath.

Geometry is the dialog's own (dialog pixel coordinates minus the widget's
top-left corner), so live blips land where they did before.
"""
import math, sys
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter, ImageFont, ImageChops

OUT_SCALE = 2          # final pixels per dialog pixel
SS = 4                 # drawing oversample on top of that
K = OUT_SCALE * SS

GREEN   = (95, 224, 138)
GREEN_D = (46, 120, 78)
AMBER   = (255, 176, 46)
TEXT    = (188, 226, 202)
BG_IN, BG_OUT = (9, 40, 26), (3, 13, 9)

def font(px, bold=True):
    for name in (('bahnschrift.ttf',) if bold else ('bahnschrift.ttf',)) + ('arialbd.ttf', 'arial.ttf'):
        try:
            f = ImageFont.truetype('C:/Windows/Fonts/' + name, int(px * K))
            try: f.set_variation_by_name('SemiBold SemiCondensed' if bold else 'SemiCondensed')
            except Exception: pass
            return f
        except Exception:
            continue
    return ImageFont.load_default()

class Art:
    def __init__(self, w, h, centre=None):
        self.w, self.h = w, h
        self.W, self.H = w * K, h * K
        cx, cy = centre or (w / 2, h / 2)
        # background: soft radial falloff from the centre of interest
        g = Image.new('L', (w, h))
        px = g.load()
        rmax = math.hypot(max(cx, w - cx), max(cy, h - cy))
        for y in range(h):
            for x in range(w):
                px[x, y] = int(255 * min(1.0, math.hypot(x - cx, y - cy) / rmax) ** 1.3)
        g = g.resize((self.W, self.H), Image.BICUBIC)
        self.img = Image.composite(Image.new('RGB', (self.W, self.H), BG_OUT), Image.new('RGB', (self.W, self.H), BG_IN), g)
        self.glow = Image.new('RGB', (self.W, self.H), (0, 0, 0))     # bright strokes, blurred and added
        self.ink = Image.new('RGBA', (self.W, self.H), (0, 0, 0, 0))  # crisp strokes and text
        self.di, self.dg = ImageDraw.Draw(self.ink), ImageDraw.Draw(self.glow)

    def P(self, pts): return [(x * K, y * K) for x, y in pts]

    def line(self, pts, col, width=1.5, alpha=255, glow=True, dash=None):
        pts = list(pts)
        if dash:
            on, off = dash; segs = []; acc = 0.0; draw = True; cur = [pts[0]]
            for a, b in zip(pts, pts[1:]):
                d = math.hypot(b[0] - a[0], b[1] - a[1]); t = 0.0
                while d - t > 1e-9:
                    step = min((on if draw else off) - acc, d - t); t += step; acc += step
                    p = (a[0] + (b[0] - a[0]) * t / d, a[1] + (b[1] - a[1]) * t / d)
                    if draw: cur.append(p)
                    if acc >= (on if draw else off) - 1e-9:
                        if draw and len(cur) > 1: segs.append(cur)
                        draw = not draw; acc = 0.0; cur = [p]
            if draw and len(cur) > 1: segs.append(cur)
        else:
            segs = [pts]
        for s in segs:
            self.di.line(self.P(s), fill=col + (alpha,), width=max(1, int(width * K)), joint='curve')
            if glow: self.dg.line(self.P(s), fill=tuple(int(c * alpha / 255) for c in col), width=max(1, int(width * K * 2.2)), joint='curve')

    def circle(self, cx, cy, r, col, width=1.5, alpha=255, glow=True, dash=None):
        n = max(48, int(r * 6))
        self.line([(cx + r * math.cos(2 * math.pi * i / n), cy + r * math.sin(2 * math.pi * i / n)) for i in range(n + 1)], col, width, alpha, glow, dash)

    def poly(self, pts, fill, outline=None, width=1.0):
        self.di.polygon(self.P(pts), fill=fill)
        if outline: self.line(list(pts) + [pts[0]], outline, width, glow=False)

    def dot(self, x, y, r, fill, outline=None, width=1.2):
        self.di.ellipse([(x - r) * K, (y - r) * K, (x + r) * K, (y + r) * K], fill=fill)
        if outline: self.circle(x, y, r, outline, width, glow=False)

    def text(self, x, y, s, size=11, col=TEXT, anchor='mm', alpha=255, bold=True):
        self.di.text((x * K, y * K), s, font=font(size, bold), fill=col + (alpha,), anchor=anchor)

    def finish(self):
        g = self.glow.filter(ImageFilter.GaussianBlur(2.2 * K))
        out = ImageChops.add(self.img, g.point(lambda v: int(v * 0.55)))
        out = Image.alpha_composite(out.convert('RGBA'), self.ink).convert('RGB')
        # vignette + hairline frame
        v = Image.new('L', (self.W, self.H), 0)
        ImageDraw.Draw(v).rectangle([6 * K, 6 * K, self.W - 6 * K, self.H - 6 * K], fill=255)
        v = v.filter(ImageFilter.GaussianBlur(10 * K))
        out = Image.composite(out, Image.new('RGB', out.size, (1, 6, 4)), v.point(lambda p: 150 + p * 105 // 255))
        out = out.resize((self.w * OUT_SCALE, self.h * OUT_SCALE), Image.LANCZOS)
        ImageDraw.Draw(out).rectangle([0, 0, out.size[0] - 1, out.size[1] - 1], outline=(46, 110, 74))
        return out

# ---------------------------------------------------------------- shared pieces
HULL = [(-166, -16), (-150, -21), (-92, -23), (-44, -37), (38, -40), (70, -34), (90, -22), (150, -12), (166, -4), (166, 4),
        (150, 12), (104, 19), (82, 30), (-58, 34), (-98, 30), (-120, 22), (-150, 20), (-166, 13)]
ISLAND = [(-34, 19), (-6, 19), (-6, 29), (-34, 29)]
DECK_ANGLE = 9.0

def ship(a, x, y, length=70.0, rot=0.0):
    """Top-down carrier centred on (x, y).  rot 0 = bow right (starboard down); positive turns clockwise."""
    s = length / 333.0
    c, sn = math.cos(math.radians(rot)), math.sin(math.radians(rot))
    T = lambda px, py: (x + (px * c - py * sn) * s, y + (px * sn + py * c) * s)
    a.poly([T(*p) for p in HULL], (84, 90, 96, 255), (218, 224, 228), 0.9)
    da = math.radians(DECK_ANGLE)
    a.line([T(-160, 6), T(-160 + 250 * math.cos(da), 6 - 250 * math.sin(da))], (255, 214, 92), 0.9, glow=False, dash=(3, 2))
    a.poly([T(*p) for p in ISLAND], (156, 162, 166, 255))

def chevron(a, px, py, ang, col=GREEN, size=7.0, width=1.5):
    """Arrow head at (px, py) pointing along ang (degrees, 0 = right, 90 = down)."""
    t = math.radians(ang)
    for s in (-1, 1):
        a.line([(px, py), (px - size * math.cos(t) + s * size * 0.57 * math.sin(t), py - size * math.sin(t) - s * size * 0.57 * math.cos(t))],
               col, width, glow=False)

def station(a, x, y, col=GREEN, r=3.2):
    a.dot(x, y, r, (6, 26, 16, 255), col, 1.3)

# ---------------------------------------------------------------- MARSHALL scope
def marshall():
    """Dialog rect x16 y54 508x304; centre (270,206); 148 px = 60 nm; rings at 10 / 25 / 50 nm; north up."""
    W, H, CX, CY = 508, 304, 254, 152
    PX_NM = 148 / 60.0
    a = Art(W, H, (CX, CY))
    for nm in (20, 30, 40, 60):
        a.circle(CX, CY, nm * PX_NM, GREEN_D, 0.8, alpha=110, glow=False, dash=(2, 4) if nm != 60 else None)
    a.line([(0, CY), (W, CY)], GREEN_D, 0.8, alpha=120, glow=False)
    a.line([(CX, 0), (CX, H)], GREEN_D, 0.8, alpha=120, glow=False)
    for nm in (10, 25, 50):
        a.circle(CX, CY, nm * PX_NM, GREEN, 1.6)
    r50 = 50 * PX_NM
    for deg in range(0, 360, 10):
        t = math.radians(deg - 90); big = deg % 30 == 0
        r1 = r50 + (9 if big else 5)
        a.line([(CX + r50 * math.cos(t), CY + r50 * math.sin(t)), (CX + r1 * math.cos(t), CY + r1 * math.sin(t))],
               GREEN, 1.2 if big else 0.9, alpha=255 if big else 170, glow=False)
        if big and deg % 90:
            a.text(CX + (r50 + 17) * math.cos(t), CY + (r50 + 17) * math.sin(t), '%03d' % deg, 9, TEXT, alpha=200, bold=False)
    for s, dx, dy in (('N', 0, -1), ('E', 1, 0), ('S', 0, 1), ('W', -1, 0)):
        a.text(CX + dx * (r50 + 19), CY + dy * (r50 + 18), s, 13, (232, 246, 238))
    for nm in (10, 25, 50):
        t = math.radians(20 - 90); r = nm * PX_NM
        a.text(CX + r * math.cos(t) + 4, CY + r * math.sin(t) - 7, str(nm), 10, TEXT, anchor='lm', alpha=225)
    a.dot(CX, CY, 4.2, (20, 14, 4, 255), AMBER, 1.6)           # own ship
    a.dot(CX, CY, 1.5, AMBER + (255,))
    a.text(CX + 8, CY + 9, 'CV', 10, AMBER, anchor='lm')
    a.text(8, H - 9, 'RANGE RINGS 10 / 25 / 50 NM  ·  NORTH UP', 9, TEXT, anchor='lm', alpha=130, bold=False)
    return a.finish()

# ---------------------------------------------------------------- LSO, CASE I / II
def lso_case1():
    """Dialog rect x16 y48 508x230.  Live plot: px = 290 + ahead*0.06, py = 193 + stbd*0.06 (metres)."""
    W, H, OX, OY = 508, 230, 16, 48
    LX, RX, YT, YB, CY, R = 170 - OX, 368 - OX, 91 - OY, 193 - OY, 142 - OY, 51
    # The angled deck points 9 deg to port, so the groove comes from astern and to STARBOARD:
    # below the ship here (the live plot puts +stbd down), rising into the landing area.
    BOAT = (290 - OX, 193 - OY); TAIL = (200 - OX, 193 + 90 * math.tan(math.radians(DECK_ANGLE)) - OY)
    a = Art(W, H, BOAT)
    dx, dy = BOAT[0] - TAIL[0], BOAT[1] - TAIL[1]
    a.line([(TAIL[0] - dx * 1.7, TAIL[1] - dy * 1.7), TAIL], GREEN_D, 0.9, alpha=150, glow=False, dash=(3, 4))   # final bearing astern
    arcR = [(RX + R * math.cos(math.radians(t)), CY + R * math.sin(math.radians(t))) for t in range(90, -91, -3)]
    arcT = [(LX + R * math.cos(math.radians(t)), CY + R * math.sin(math.radians(t))) for t in range(270, 179, -3)]   # the 180 round to the 90
    # from the 90, the final turn rolls out on the extended landing-area centreline (the groove)
    ux, uy = dx / math.hypot(dx, dy), dy / math.hypot(dx, dy)
    roll = (TAIL[0] - 34 * ux, TAIL[1] - 34 * uy)
    fin = spline([(LX - R, CY), (LX - R + 5, CY + 28), (LX - R + 26, roll[1] - 6), roll, TAIL], False)
    a.line([(LX, YB), (RX, YB)] + arcR + [(RX, YT), (LX, YT)] + arcT, GREEN, 1.7)          # initial, break, downwind, 180
    a.line(fin, GREEN, 1.7)
    chevron(a, RX - 22, YB, 0); chevron(a, RX + R, CY - 6, -90); chevron(a, (LX + RX) / 2 + 30, YT, 180)
    chevron(a, LX + 30, YT, 180); chevron(a, LX - R + 2, CY + 14, 80)
    a.line([TAIL, BOAT], AMBER, 1.8, dash=(6, 3))                   # groove
    chevron(a, (TAIL[0] + BOAT[0]) / 2 + 6, (TAIL[1] + BOAT[1]) / 2 + 1, math.degrees(math.atan2(dy, dx)), AMBER)
    ship(a, BOAT[0], BOAT[1])
    # BREAK: where the jet rolls into the break turn, i.e. where the turn starts
    gx = 250; gy = 193 + (290 - gx) * math.tan(math.radians(DECK_ANGLE))
    ST = {'INITIAL': (210, 216, 0, 12, 'mt'), 'BREAK': (368, 193, 0, 12, 'mt'), 'DOWNWIND': (320, 91, 0, -11, 'mb'),
          'ABEAM': (262, 91, 0, -11, 'mb'), '180': (170, 91, -4, -11, 'mb'), '90': (170 - R, 142, -10, 0, 'rm'), 'GROOVE': (gx, gy, 4, 7, 'lt')}
    for name, (sx, sy, tx, ty, anc) in ST.items():
        x, y = sx - OX, sy - OY
        station(a, x, y, GREEN if name != 'GROOVE' else AMBER)
        a.text(x + tx, y + ty, name, 10.5, TEXT if name != 'GROOVE' else (255, 208, 120), anchor=anc)
    bx, by = RX + R + 12, YB + 14
    a.text(bx, by, 'BRC', 9, TEXT, anchor='lm', alpha=170)
    a.line([(bx + 18, by), (bx + 40, by)], TEXT, 1.0, alpha=170, glow=False)
    chevron(a, bx + 40, by, 0, TEXT, 5, 1.0)
    nm = 1852 * 0.06                                                # scale bar: the plot is 0.06 px per metre both ways
    x0, y0 = W - 16 - nm, H - 14
    a.line([(x0, y0), (x0 + nm, y0)], TEXT, 1.0, alpha=170, glow=False)
    for xx in (x0, x0 + nm): a.line([(xx, y0 - 3), (xx, y0 + 3)], TEXT, 1.0, alpha=170, glow=False)
    a.text(x0 + nm / 2, y0 - 8, '1 NM', 9, TEXT, alpha=170, bold=False)
    a.text(8, 11, 'BREAK 800 FT  ·  DOWNWIND 600 FT', 9, TEXT, anchor='lm', alpha=130, bold=False)
    return a.finish()

# ---------------------------------------------------------------- LSO, CASE III
def lso_case3():
    """Dialog rect x16 y48 508x230.  Live plot: px = 498 - nm_to_go*45.4, py = 150 + lineup_nm*38 (starboard down)."""
    W, H, OX, OY = 508, 230, 16, 48
    CL = 150 - OY
    X = lambda nm: 498 - OX - nm * 45.4
    a = Art(W, H, (X(0), CL))
    for deg, alpha in ((3.0, 120),):                                # lineup funnel either side of the final bearing
        yy = 10.3 * math.tan(math.radians(deg)) * 38
        a.poly([(X(0), CL), (X(10.3), CL - yy), (X(10.3), CL + yy)], (95, 224, 138, 16))
        for s in (-1, 1):
            a.line([(X(0), CL), (X(10.3), CL + s * yy)], GREEN_D, 0.9, alpha=alpha, glow=False, dash=(4, 4))
        a.text(X(4.5), CL - 4.5 * math.tan(math.radians(deg)) * 38 - 9, '3° LEFT', 9, TEXT, alpha=150, bold=False)
        a.text(X(4.5), CL + 4.5 * math.tan(math.radians(deg)) * 38 + 9, '3° RIGHT', 9, TEXT, alpha=150, bold=False)
    a.line([(X(10.3), CL), (X(0.1), CL)], GREEN, 1.6)
    for nm in range(1, 11):
        a.line([(X(nm), CL - 3), (X(nm), CL + 3)], GREEN, 1.0, alpha=200, glow=False)
    GATES = [(10, '10', 'LEVEL 1200'), (8, '8', 'DIRTY UP'), (6, '6', 'BULLSEYE / NDLS'), (3, '3', 'TIPOVER / GS'), (0.75, '3/4', 'CALL BALL')]
    for nm, num, what in GATES:
        x = X(nm); hot = nm <= 3
        a.line([(x, CL - 17), (x, CL + 17)], AMBER if hot else GREEN, 1.3, glow=hot)
        station(a, x, CL, AMBER if hot else GREEN, 2.8)
        left = nm == 10
        a.text(x - (6 if left else 0), CL - 27, num, 12, (255, 220, 150) if hot else (232, 246, 238), anchor='lm' if left else 'mm')
        a.text(x - (6 if left else 0), CL + 28, what, 9.5, (255, 208, 120) if hot else TEXT, anchor='lm' if left else 'mm')
    s = 46 / 333.0; r = math.radians(DECK_ANGLE)                    # ship turned so its landing area lies on the final bearing
    off = (-160 * math.sin(r) + 6 * math.cos(r)) * s
    ship(a, X(0) + 2, CL - off, 46, DECK_ANGLE)
    a.text(10, 14, 'NM TO GO', 9.5, TEXT, anchor='lm', alpha=190)
    a.text(W - 10, 14, 'LINEUP: LEFT OF COURSE UP, RIGHT DOWN', 9, TEXT, anchor='rm', alpha=130, bold=False)
    return a.finish()

# ---------------------------------------------------------------- TOWER, CASE I
def tower_case1():
    """Dialog rect x14 y44 258x258.  Holding circle centre (143,173), radius 116; ship at point 1 (east), bow up."""
    W = H = 258; CX = CY = 129; R = 116
    a = Art(W, H, (CX, CY))
    a.line([(8, CY), (W - 8, CY)], GREEN_D, 0.8, alpha=120, glow=False)
    a.line([(CX, 8), (CX, H - 8)], GREEN_D, 0.8, alpha=120, glow=False)
    a.circle(CX, CY, R / 2.0, GREEN_D, 0.8, alpha=100, glow=False, dash=(2, 4))
    a.circle(CX, CY, R, GREEN, 1.7)
    for deg in (45, 135, 225, 315):                                 # left-hand pattern: anticlockwise on screen
        t = math.radians(deg)
        chevron(a, CX + R * math.cos(t), CY - R * math.sin(t), -deg - 90)
    ship(a, CX + R, CY, 40, -90)
    for n, deg in ((1, 0), (2, 90), (3, 180), (4, 270)):
        t = math.radians(deg); x, y = CX + R * math.cos(t), CY - R * math.sin(t)
        if n != 1: station(a, x, y, GREEN, 3.6)
        a.text(CX + (R - 17) * math.cos(t), CY - (R - 17) * math.sin(t), str(n), 14, (232, 246, 238))
    a.text(CX, CY + 12, 'LEFT-HAND HOLDING', 9, TEXT, alpha=130, bold=False)
    return a.finish()

# ---------------------------------------------------------------- TOWER, CASE II / III
# The game's own night marshal, measured on the test server 2026-12-15 (DCS 2.9.33): every aircraft gets its own
# level, the fix is angels + 15 nm on the reciprocal of the final bearing, the hold is left-hand and ASTRIDE the
# radial (inbound 1.5 nm on one side, outbound 1.3 nm on the other), the turn at the ship end goes 1.45 nm inside
# the fix, and the far turn is wherever the push time needs it (seen out to 38 nm).  One push a minute from the
# bottom; platform 5,000 ft 1.3 nm inside the fix, then 600 ft per nm to 1,200 ft at 13.5 nm.
HOLD_OUT, HOLD_IN, HOLD_R = 1.3, -1.5, 1.45          # nm; + = clockwise of the radial = a pilot's left when inbound
HOLD_MID, HOLD_HW = (HOLD_OUT + HOLD_IN) / 2.0, (HOLD_OUT - HOLD_IN) / 2.0
HOLD_LEVELS = range(6, 15)                           # angels 6 .. 14 -> fix 21 .. 29 nm
APPROACH = ((21.0, 6000), (19.8, 5000), (13.5, 1200), (3.0, 1200), (0.0, 60))

def tower_case3():
    """MARSHALL stack radar, CASE II / III.  Dialog rect x14 y44 258x258.  A true view from above with the ship off
    the top: the marshal radial runs down the picture at x=143, 15 nm at y=58 and 40 nm at y=294 (9.44 px per nm
    both ways), and a jet clockwise of the radial is to the LEFT."""
    W = H = 258; OX, OY = 14, 44
    PX = (294 - 58) / 25.0
    XR = 143 - OX
    Y = lambda nm: 58 - OY + (nm - 15) * PX
    X = lambda cross: XR - cross * PX
    BOAT = (XR, Y(0))                                               # off the top of the picture
    a = Art(W, H, (XR, Y(24)))
    AMB_T = (255, 208, 120)
    for nm in range(15, 41, 5):                                     # range arcs from the ship
        r = nm * PX; half = math.asin(min(1.0, 124.0 / r))
        pts = [(BOAT[0] + r * math.sin(-half + 2 * half * i / 60.0), BOAT[1] + r * math.cos(-half + 2 * half * i / 60.0)) for i in range(61)]
        a.line(pts, GREEN_D, 0.8, alpha=120, glow=False)
    a.line([(XR, 2), (XR, H - 3)], GREEN_D, 1.0, alpha=200, glow=False)          # the radial
    for nm in range(15, 41):
        w = 4 if nm % 5 == 0 else 2
        a.line([(XR - w, Y(nm)), (XR + w, Y(nm))], GREEN_D, 0.9, alpha=220, glow=False)
    # the two legs: up the right-hand line to the fix, left turn, down the left-hand line
    a.line([(X(HOLD_IN), Y(40)), (X(HOLD_IN), Y(21))], GREEN, 1.5, alpha=235)
    a.line([(X(HOLD_OUT), Y(21)), (X(HOLD_OUT), Y(40))], GREEN, 1.5, alpha=235)
    for nm in (26, 33):
        chevron(a, X(HOLD_IN), Y(nm) - 3, -90, GREEN, 6, 1.4); chevron(a, X(HOLD_OUT), Y(nm) + 3, 90, GREEN, 6, 1.4)
    for n in HOLD_LEVELS:                                           # the turn at each level's fix
        fix = n + 15
        arc = [(X(HOLD_MID - HOLD_HW * math.cos(math.pi * i / 32.0)), Y(fix) - HOLD_R * PX * math.sin(math.pi * i / 32.0)) for i in range(33)]
        a.line(arc, GREEN, 1.4 if n == 6 else 0.9, alpha=235 if n == 6 else 110, glow=(n == 6))
        a.line([(X(HOLD_IN) + 2, Y(fix)), (X(HOLD_IN) + 7, Y(fix))], GREEN, 1.0, alpha=230, glow=False)
        if n % 2 == 0:
            a.text(X(HOLD_IN) + 10, Y(fix), '%dK' % n, 8.5, TEXT, anchor='lm', alpha=215)
    a.text(X(HOLD_IN) + 10, Y(30.6), 'FIX = ANGELS + 15', 8.5, TEXT, anchor='lm', alpha=150, bold=False)
    for nm in range(20, 40, 5):
        a.text(X(HOLD_OUT) - 8, Y(nm), str(nm), 9.5, TEXT, anchor='rm', alpha=215)
    a.text(X(HOLD_OUT) - 30, Y(32.4), 'OUTBOUND AS FAR AS', 7.5, TEXT, anchor='rm', alpha=140, bold=False)
    a.text(X(HOLD_OUT) - 30, Y(33.6), 'THE PUSH TIME NEEDS', 7.5, TEXT, anchor='rm', alpha=140, bold=False)
    a.text(X(HOLD_OUT) - 8, Y(18.6), 'DME', 8, TEXT, anchor='rm', alpha=140, bold=False)
    # the push: from the bottom fix straight at the ship
    a.line([(X(HOLD_IN), Y(21)), (X(HOLD_IN * 15.5 / 21.0), Y(15.5)), (X(HOLD_IN * 14.4 / 21.0), 2)], AMBER, 1.4, alpha=235, dash=(5, 4))
    chevron(a, X(HOLD_IN * 16.5 / 21.0), Y(16.5), -92, AMBER, 6.5, 1.5)
    a.text(X(HOLD_IN) + 12, Y(17), 'PUSH  ·  TO THE SHIP', 9, AMB_T, anchor='lm')
    a.text(8, H - 9, 'FROM ABOVE  ·  LEFT-HAND', 8.5, TEXT, anchor='lm', alpha=130, bold=False)
    return a.finish()

def stack_case3():
    """STACK tab, CASE II / III.  Dialog rect x14 y54 512x372.  Plan view over side view on one DME scale: ship at
    x=488, 10.6 px per nm, 45 nm at the left edge.  PLAN: radial along y=70, a pilot's left (clockwise of the
    radial) is up.  SIDE: 0 ft at y=362, 14.8 px per 1,000 ft.  carrier.readStackTab in the hook uses the same numbers."""
    W, H = 512, 372
    XS, PX, YR, Y0, PK = 488.0, 10.6, 70.0, 362.0, 14.8
    X = lambda d: XS - d * PX
    YP = lambda cross: YR - cross * PX
    YA = lambda ft: Y0 - ft / 1000.0 * PK
    a = Art(W, H, (X(22), 150))
    AMB_T = (255, 208, 120)
    # shared DME grid
    for nm in range(5, 46, 5):
        a.line([(X(nm), 4), (X(nm), 126)], GREEN_D, 0.7, alpha=70, glow=False, dash=(2, 4))
        a.line([(X(nm), 136), (X(nm), Y0)], GREEN_D, 0.7, alpha=70, glow=False, dash=(2, 4))
        a.text(X(nm), 131, str(nm), 9, TEXT, alpha=200)
    a.text(X(1.6), 131, 'DME', 8.5, TEXT, alpha=150, bold=False)
    a.line([(4, 131), (X(45) - 8, 131)], GREEN_D, 0.7, alpha=0, glow=False)
    # ---- PLAN
    a.line([(4, YR), (XS - 12, YR)], GREEN_D, 1.0, alpha=200, glow=False)                 # the radial
    for nm in range(1, 46):
        w = 3 if nm % 5 == 0 else 1.5
        a.line([(X(nm), YR - w), (X(nm), YR + w)], GREEN_D, 0.9, alpha=210, glow=False)
    a.line([(X(45.6), YP(HOLD_IN)), (X(21), YP(HOLD_IN))], GREEN, 1.5, alpha=235)         # inbound leg
    a.line([(X(21), YP(HOLD_OUT)), (X(45.6), YP(HOLD_OUT))], GREEN, 1.5, alpha=235)       # outbound leg
    for nm in (33, 41):
        chevron(a, X(nm) + 3, YP(HOLD_IN), 0, GREEN, 6, 1.4); chevron(a, X(nm) - 3, YP(HOLD_OUT), 180, GREEN, 6, 1.4)
    for n in HOLD_LEVELS:
        fix = n + 15
        arc = [(X(fix) + HOLD_R * PX * math.sin(math.pi * i / 32.0), YP(HOLD_MID - HOLD_HW * math.cos(math.pi * i / 32.0))) for i in range(33)]
        a.line(arc, GREEN, 1.4 if n == 6 else 0.9, alpha=235 if n == 6 else 110, glow=(n == 6))
        a.line([(X(fix), YP(HOLD_IN) + 2), (X(fix), YP(HOLD_IN) + 6)], GREEN, 1.0, alpha=230, glow=False)
        a.text(X(fix), YP(HOLD_IN) + 12, str(n), 8.5, TEXT, alpha=215)
    a.text(X(30.4), YP(HOLD_IN) + 12, 'ANGELS AT EACH FIX  (FIX = ANGELS + 15)', 8.5, TEXT, anchor='rm', alpha=150, bold=False)
    a.text(X(37), YP(HOLD_OUT) - 9, 'OUTBOUND  ·  AS FAR AS THE PUSH TIME NEEDS', 8.5, TEXT, alpha=150, bold=False)
    a.text(X(37), YP(HOLD_IN) + 26, 'INBOUND', 8.5, TEXT, alpha=150, bold=False)
    a.line([(X(21), YP(HOLD_IN)), (X(5), YP(HOLD_IN * 5 / 21.0)), (X(3), YP(0)), (XS - 14, YP(0))], AMBER, 1.4, alpha=235, dash=(5, 4))   # the push
    for nm in (16.5, 9.5):
        chevron(a, X(nm), YP(HOLD_IN * nm / 21.0), -4, AMBER, 6.5, 1.5)
    ship(a, XS + 4, YR, 34.0)
    a.text(8, 13, 'FROM ABOVE', 10, TEXT, anchor='lm', alpha=220)
    a.text(8, 25, 'LEFT-HAND HOLDING  ·  A LEVEL PER AIRCRAFT', 8.5, TEXT, anchor='lm', alpha=140, bold=False)
    a.text(X(13), YP(0) - 12, 'PUSH  ·  STRAIGHT IN ON THE FINAL BEARING', 8.5, AMB_T, alpha=220, bold=False)
    a.line([(4, 128.5), (W - 4, 128.5)], GREEN_D, 0.0, alpha=0, glow=False)
    # ---- SIDE
    for n in range(1, 15):
        major = n in (5, 10)
        a.line([(X(45.6), YA(n * 1000)), (XS, YA(n * 1000))], GREEN_D, 0.7, alpha=95 if major else 40, glow=False, dash=None if major else (2, 5))
    for n in HOLD_LEVELS:                                                                   # each level's holding line, to its turn
        fix = n + 15
        a.line([(X(45.6), YA(n * 1000)), (X(fix - HOLD_R), YA(n * 1000))], GREEN, 1.1 if n == 6 else 0.9, alpha=215 if n == 6 else 125, glow=False)
        station(a, X(fix), YA(n * 1000), GREEN, 2.6)
        a.text(5, YA(n * 1000) - 5.5, str(n), 8.5, TEXT, anchor='lm', alpha=215)
    a.text(X(28.2), YA(14000) - 1, 'THE FIXES', 8.5, TEXT, anchor='lm', alpha=160, bold=False)
    for ft in (5000, 10000):
        a.text(XS + 3, YA(ft) - 6, '%dK' % (ft // 1000), 8.5, TEXT, anchor='lm', alpha=170, bold=False)
    prof = [(X(d), YA(ft)) for d, ft in APPROACH]
    a.line(prof, AMBER, 1.5, alpha=240, dash=(6, 4))
    a.text(X(19.6), YA(5000) - 8, 'PLATFORM 5,000', 8.5, AMB_T, anchor='lm', alpha=220, bold=False)
    a.text(X(8.2), YA(1200) - 8, '1,200 FT FROM 13.5 NM', 8.5, AMB_T, alpha=220, bold=False)
    a.text(X(1.5), YA(1200) - 8, '3 NM', 8.5, AMB_T, alpha=200, bold=False)
    a.line([(X(3), YA(1200) - 3), (X(3), YA(1200) + 3)], AMBER, 1.0, glow=False)
    a.line([(X(13.5), YA(1200) - 3), (X(13.5), YA(1200) + 3)], AMBER, 1.0, glow=False)
    # the ship from the side
    hull = [(XS - 12, Y0 - 3), (XS + 20, Y0 - 3), (XS + 17, Y0 + 3), (XS - 9, Y0 + 3)]
    a.poly(hull, (84, 90, 96, 255), (218, 224, 228), 0.8)
    a.poly([(XS + 4, Y0 - 3), (XS + 4, Y0 - 9), (XS + 10, Y0 - 9), (XS + 10, Y0 - 3)], (156, 162, 166, 255))
    a.text(X(17.5), 148, 'FROM THE SIDE', 10, TEXT, anchor='lm', alpha=220)
    a.text(X(17.5), 160, 'ANGELS AT THE LEFT', 8.5, TEXT, anchor='lm', alpha=140, bold=False)
    a.text(X(17.5), 171, 'ONE PUSH A MINUTE FROM THE BOTTOM', 8.5, TEXT, anchor='lm', alpha=140, bold=False)
    return a.finish()

# ---------------------------------------------------------------- TOWER pattern scope (beta70)
def tower_pattern(case3=False):
    """Dialog rect x14 y44 512x358.  Live plot: px = 312 + ahead_nm*46, py = 320 + stbd_nm*46: bow to the right,
    port up (the view from the tower), ship at (312,320).  Shapes are the standard ones, checked against the AI
    in the 2026-12-14 recordings: initial 3 nm astern at 800 ft just to starboard, break 1.4 to 3 nm ahead, downwind
    600 ft (the AI flies it 0.7 nm abeam, people nearer 1.1), the 180 about 1.2 nm astern."""
    W, H, OX, OY = 512, 358, 14, 44
    S = 46.0; BX, BY = 312 - OX, 320 - OY
    P = lambda ah, st: (BX + ah * S, BY + st * S)
    a = Art(W, H, (BX, BY))
    AMB_T = (255, 208, 120)
    for nm, al in ((1, 60), (3, 105), (5, 70)):                     # range rings from the ship
        a.circle(BX, BY, nm * S, GREEN_D, 0.8, alpha=al, glow=False, dash=(2, 4))
    for nm in (3, 5):                                                # ring captions, up and to the right (60 deg)
        a.text(BX + (nm * S + 9) * 0.5, BY - (nm * S + 9) * 0.866, '%d NM' % nm, 8.5, TEXT, alpha=120, bold=False)
    a.line([(6, BY), (W - 6, BY)], GREEN_D, 0.8, alpha=120, glow=False)          # the BRC through the ship
    for n in range(-6, 5):
        if n: a.line([(BX + n * S, BY - 2.5), (BX + n * S, BY + 2.5)], GREEN_D, 0.9, alpha=170, glow=False)
    fb = math.radians(9.1359)                                        # final bearing: astern and to starboard
    F = lambda d: P(-d * math.cos(fb), d * math.sin(fb))
    if not case3:
        # the holding circle the jets come down from (the stack radar on MARSHALL shows who is in it)
        hc = P(0, -2.5); R = 2.5 * S
        a.circle(hc[0], hc[1], R, GREEN_D, 1.2, alpha=215, glow=False, dash=(6, 4))
        for deg in (20, 150, 215, 325):
            t = math.radians(deg)
            chevron(a, hc[0] + R * math.cos(t), hc[1] - R * math.sin(t), -deg - 90, GREEN_D, 6, 1.2)
        for n, deg in ((2, 0), (3, 90), (4, 180)):
            t = math.radians(deg); x, y = hc[0] + R * math.cos(t), hc[1] - R * math.sin(t)
            station(a, x, y, GREEN if n == 3 else GREEN_D, 3.4)
            a.text(hc[0] + (R - 14) * math.cos(t), hc[1] - (R - 14) * math.sin(t), str(n), 12, (200, 226, 210), alpha=210)
        a.text(hc[0], hc[1] - 8, 'HOLDING', 9.5, TEXT, alpha=120)
        a.text(hc[0], hc[1] + 5, 'LEFT-HAND  ·  2,000 FT AND UP', 8.5, TEXT, alpha=105, bold=False)
        # the commence: off point 3, down to 800 ft, round to the initial
        com = spline([P(0, -5), P(-2.6, -4.55), P(-4.55, -2.7), P(-4.6, -0.95), P(-3, 0.1)], False)
        a.line(com, AMBER, 1.5, alpha=235, dash=(6, 4))
        for i in (int(len(com) * 0.3), int(len(com) * 0.72)):
            chevron(a, com[i][0], com[i][1], math.degrees(math.atan2(com[i + 1][1] - com[i][1], com[i + 1][0] - com[i][0])), AMBER, 6.5, 1.5)
        a.text(10, 16, 'COMMENCE FROM POINT 3', 9.5, AMB_T, anchor='lm')
        a.text(10, 28, 'DESCEND TO 800 FT', 8.5, AMB_T, anchor='lm', alpha=200, bold=False)
        # the pattern
        RB = 0.6                                                     # turn radius, nm
        brk = [(P(1.4, 0.1 - RB)[0] + RB * S * math.sin(math.radians(u)), P(1.4, 0.1 - RB)[1] + RB * S * math.cos(math.radians(u))) for u in range(0, 181, 5)]
        dw = brk[-1][1]                                              # the downwind's y: 1.1 nm to port
        apc = P(-1.0, 0)[0]; apr = (F(1.0)[1] - dw) / 2.0; apy = dw + apr
        app = [(apc - apr * math.sin(math.radians(u)), apy - apr * math.cos(math.radians(u))) for u in range(0, 181, 5)]
        a.line([P(-3, 0.1), P(1.4, 0.1)] + brk + [(apc, dw)] + app, GREEN, 1.6)
        a.line([P(1.4, 0.1), P(3.0, 0.1)], GREEN, 1.0, alpha=150, glow=False, dash=(3, 4))      # a later break
        chevron(a, P(-1.4, 0.1)[0], P(-1.4, 0.1)[1], 0); chevron(a, P(0.4, 0)[0], dw, 180); chevron(a, apc - apr, apy + 4, 90)
        a.line([app[-1], P(-0.05, 0)], AMBER, 1.6, dash=(5, 3))      # the groove
        for name, (x, y), (tx, ty), anc in (
                ('INITIAL  ·  3 NM  ·  800 FT', P(-3, 0.1), (0, 12), 'mt'), ('BREAK', (brk[0][0], brk[0][1]), (0, 12), 'mt'),
                ('DOWNWIND  ·  600 FT', (P(0.75, 0)[0], dw), (0, -10), 'mb'), ('ABEAM', (P(0, 0)[0], dw), (0, 10), 'mt'),
                ('180', (apc, dw), (-2, -10), 'mb'), ('90', (apc - apr, apy), (-9, 0), 'rm')):
            station(a, x, y, GREEN, 3.0)
            a.text(x + tx, y + ty, name, 9.5, TEXT, anchor=anc)
        g = F(0.55); station(a, g[0], g[1], AMBER, 3.0); a.text(g[0] - 2, g[1] + 11, 'GROOVE', 9.5, AMB_T, anchor='mt')
        a.text(P(0.45, 0)[0], BY + 30, 'BOLTER / WAVE-OFF:  CLIMB AHEAD,', 8.5, AMB_T, anchor='lm', alpha=215)
        a.text(P(0.45, 0)[0], BY + 41, 'TURN DOWNWIND AND COME ROUND AGAIN', 8.5, AMB_T, anchor='lm', alpha=215)
    else:
        # CASE III: straight in on the final bearing; a bolter or wave-off goes round at 1,200 ft
        a.line([F(0.05), F(6.5)], AMBER, 1.6, dash=(7, 4))
        for d in range(1, 7):
            x, y = F(d)
            a.line([(x - 0.8, y - 5), (x + 0.8, y + 5)], AMBER, 1.2, glow=False)
            a.text(x + 2, y + 14, '%d' % d, 9.5, AMB_T)
        x, y = F(0.75); station(a, x, y, AMBER, 3.0); a.text(x - 2, y - 11, '3/4 NM', 8.5, AMB_T, anchor='mb')
        a.text(F(3.5)[0], F(3.5)[1] - 12, 'FINAL BEARING  ·  NM TO GO', 9.5, AMB_T, anchor='mb')
        chevron(a, F(2.5)[0], F(2.5)[1], -9.1359, AMBER, 6.5, 1.5); chevron(a, F(5.5)[0], F(5.5)[1], -9.1359, AMBER, 6.5, 1.5)
        dwy = P(0, -2.0)[1]; r1 = S * 1.0
        up = [(P(2.0, 0)[0] + r1 * math.sin(math.radians(u)), P(0, -1.0)[1] + r1 * math.cos(math.radians(u))) for u in range(0, 181, 5)]
        inx = F(4.0); r2 = (inx[1] - dwy) / 2.0
        tin = [(inx[0] - r2 * math.sin(math.radians(u)), dwy + r2 - r2 * math.cos(math.radians(u))) for u in range(0, 181, 5)]
        a.line([P(0.2, 0), P(2.0, 0)] + up + [(inx[0], dwy)] + tin, GREEN, 1.5, alpha=230, dash=(8, 4))
        chevron(a, P(1.2, 0)[0], BY, 0); chevron(a, P(-1.0, 0)[0], dwy, 180); chevron(a, inx[0] - r2, dwy + r2 + 4, 90)
        a.text(P(-1.0, 0)[0], dwy - 10, 'BOLTER / WAVE-OFF PATTERN  ·  1,200 FT', 9.5, TEXT, anchor='mb')
        a.text(P(-1.0, 0)[0], dwy + 11, 'TURN DOWNWIND WHEN CLEARED', 8.5, TEXT, anchor='mt', alpha=150, bold=False)
        a.text(10, 16, 'CASE III  ·  STRAIGHT IN', 9.5, AMB_T, anchor='lm')
    ship(a, BX, BY, 30)
    a.text(W - 62, BY - 12, 'BRC', 9, TEXT, anchor='lm', alpha=170)
    a.line([(W - 42, BY - 12), (W - 20, BY - 12)], TEXT, 1.0, alpha=170, glow=False)
    chevron(a, W - 20, BY - 12, 0, TEXT, 5, 1.0)
    x0, y0 = W - 16 - S, H - 13                                      # scale bar
    a.line([(x0, y0), (x0 + S, y0)], TEXT, 1.0, alpha=170, glow=False)
    for xx in (x0, x0 + S): a.line([(xx, y0 - 3), (xx, y0 + 3)], TEXT, 1.0, alpha=170, glow=False)
    a.text(x0 + S / 2, y0 - 8, '1 NM', 9, TEXT, alpha=170, bold=False)
    a.text(8, H - 10, 'VIEW FROM THE TOWER  ·  BOW RIGHT, PORT UP', 9, TEXT, anchor='lm', alpha=130, bold=False)
    return a.finish()

def tower_pattern1(): return tower_pattern(False)
def tower_pattern3(): return tower_pattern(True)

# ---------------------------------------------------------------- DECKBOSS, conga route
# Dialog pixels (deck picture at x10 y54, 520x139; bow left, starboard top).  Keep in step with
# CONGA_ANCHORS in carrier-gui-hook.lua, which still draws the route as dots when this picture is missing.
CONGA_LOOP = [(186, 104), (238, 98), (293, 97), (337, 100), (381, 102), (425, 104), (465, 103), (483, 112), (480, 126),
              (440, 131), (398, 129), (363, 133), (320, 131), (280, 131), (240, 129), (207, 130), (190, 118)]
CONGA_SPUR = [(363, 133), (385, 157)]
TAXI = (255, 224, 0)

def spline(pts, closed, per=14):
    """Catmull-Rom through the points."""
    n = len(pts); out = []
    P = (lambda i: pts[i % n]) if closed else (lambda i: pts[max(0, min(n - 1, i))])
    for i in range(n if closed else n - 1):
        p0, p1, p2, p3 = P(i - 1), P(i), P(i + 1), P(i + 2)
        for k in range(per):
            t = k / per
            out.append(tuple(0.5 * (2 * p1[d] + (p2[d] - p0[d]) * t + (2 * p0[d] - 5 * p1[d] + 4 * p2[d] - p3[d]) * t * t
                                    + (3 * p1[d] - p0[d] - 3 * p2[d] + p3[d]) * t ** 3) for d in (0, 1)))
    out.append(pts[0] if closed else pts[-1])
    return out

def deck_conga():
    """The deck picture (Hooks/deck_overhead.tga) at twice the size with the taxi flow drawn on it."""
    W, H, OX, OY = 520, 139, 10, 54
    src = Image.open(Path(__file__).resolve().parent.parent / 'Hooks' / 'deck_overhead.tga').convert('RGBA')
    assert src.size == (W, H), src.size
    src = src.resize((W * K, H * K), Image.LANCZOS)
    alpha = src.getchannel('A')                     # the deck picture is see-through outside the hull: keep that
    big = Image.composite(src.convert('RGB'), Image.new('RGB', src.size, (14, 18, 22)), alpha)
    ink = Image.new('RGBA', big.size, (0, 0, 0, 0)); d = ImageDraw.Draw(ink)
    loc = lambda pts: [((x - OX) * K, (y - OY) * K) for x, y in pts]
    def stroke(pts, col, width):
        d.line(loc(pts), fill=col, width=int(width * K), joint='curve')
        r = width * K / 2
        for x, y in (loc(pts)[0], loc(pts)[-1]): d.ellipse([x - r, y - r, x + r, y + r], fill=col)
    def arrow(p, q, size=6.0):
        ang = math.atan2(q[1] - p[1], q[0] - p[0]); tip = (p[0] + q[0]) / 2, (p[1] + q[1]) / 2
        pts = [(tip[0] + size * math.cos(ang), tip[1] + size * math.sin(ang)),
               (tip[0] - size * 0.7 * math.cos(ang) + size * 0.75 * math.sin(ang), tip[1] - size * 0.7 * math.sin(ang) - size * 0.75 * math.cos(ang)),
               (tip[0] - size * 0.7 * math.cos(ang) - size * 0.75 * math.sin(ang), tip[1] - size * 0.7 * math.sin(ang) + size * 0.75 * math.cos(ang))]
        big_pts = loc(pts)
        d.line(big_pts + [big_pts[0]], fill=(20, 20, 20, 255), width=int(1.6 * K), joint='curve')
        d.polygon(big_pts, fill=TAXI + (255,))
    loop, spur = spline(CONGA_LOOP, True), CONGA_SPUR
    for pts in (loop, spur): stroke(pts, (20, 20, 20, 235), 4.6)          # dark casing so it reads on any deck colour
    for pts in (loop, spur): stroke(pts, TAXI + (255,), 2.4)
    step = 0.0; acc = 0.0                                                  # an arrow head every ~46 px along the flow
    for p, q in zip(loop, loop[1:]):
        acc += math.hypot(q[0] - p[0], q[1] - p[1])
        if acc >= 46:
            acc = 0.0; arrow(p, q)
    arrow(spur[0], spur[1])
    glow = Image.new('RGB', big.size, (0, 0, 0)); g = ImageDraw.Draw(glow)
    for pts in (loop, spur): g.line(loc(pts), fill=(120, 100, 0), width=int(5 * K), joint='curve')
    out = ImageChops.add(big, glow.filter(ImageFilter.GaussianBlur(2.0 * K)).point(lambda v: int(v * 0.45)))
    out = Image.alpha_composite(out.convert('RGBA'), ink)
    out.putalpha(ImageChops.lighter(alpha, ink.getchannel('A')))
    return out.resize((W * OUT_SCALE, H * OUT_SCALE), Image.LANCZOS)

# ---------------------------------------------------------------- output
ART = (('art_marshall', marshall), ('art_lso_case1', lso_case1), ('art_lso_case3', lso_case3),
       ('art_tower_case1', tower_case1), ('art_tower_case3', tower_case3), ('art_deck_conga', deck_conga),
       ('art_tower_pattern1', tower_pattern1), ('art_tower_pattern3', tower_pattern3), ('art_stack_case3', stack_case3))

def write_tga(im, path):
    """32-bit uncompressed, bottom-up, 8 alpha bits: the header the stock PLATCameraUI pictures use."""
    w, h = im.size
    data = im.convert('RGBA').transpose(Image.FLIP_TOP_BOTTOM).tobytes('raw', 'BGRA')
    hdr = bytes([0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, w & 255, w >> 8, h & 255, h >> 8, 32, 8])
    Path(path).write_bytes(hdr + data)

if __name__ == '__main__':
    hooks = Path(__file__).resolve().parent.parent / 'Hooks'
    prev = Path(sys.argv[1]) if len(sys.argv) > 1 else None
    if prev: prev.mkdir(parents=True, exist_ok=True)
    for name, fn in ART:
        im = fn()
        write_tga(im, hooks / (name + '.tga'))
        if prev: im.save(prev / (name + '.png'))
        print(name, im.size)
