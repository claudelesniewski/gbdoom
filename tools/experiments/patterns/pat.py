"""Pattern mock-ups: floor and ceiling patterns per WAD flat, evaluated per pixel in the model.

pat.py WT OUT.png [all]: the sheet. A pattern is a list of levels, coarse first; each level has
a feature size S (units) and a function (u, v) -> (tile id, fill). A pixel is darkened where
its tile id differs from the pixel below's or the right neighbour's (an edge), or where fill is
set. A level is used while its feature is at least MINROWS rows deep on screen
(S o^2 / (80 H) >= MINROWS, o = rows from the horizon, H = the plane's height from the eye).
"""
import sys, math, random
WT = sys.argv[1]
sys.path.insert(0, WT + "/tools/gbmodel")
import gbrender, hues
from gbrender import Tables, World, Renderer, Things, rgb_image, YBIAS, NCOLS
from PIL import Image, ImageDraw

MINROWS = 2.5

def h2(a, b, s=0):
    x = (a * 73856093) ^ (b * 19349663) ^ (s * 83492791)
    x = (x ^ (x >> 13)) * 1274126177 & 0xFFFFFFFF
    return ((x ^ (x >> 16)) & 0xFFFF) / 65536.0

def grid(S):
    return lambda u, v: ((math.floor(u / S), math.floor(v / S)), False)

def checker(S):
    return lambda u, v: (0, (math.floor(u / S) + math.floor(v / S)) & 1 == 1)

def bricks(w, h):
    def f(u, v):
        r = math.floor(v / h)
        return ((r, math.floor((u + (w / 2) * (r & 1)) / w)), False)
    return f

# irregular pavers: a 128-unit block split recursively (fixed seed) into rectangles on a 16 grid
def _split(x, y, w, h, rnd, out):
    if (w <= 32 and h <= 32) or (w <= 48 and h <= 48 and rnd.random() < 0.5):
        out.append((x, y, w, h)); return
    if w >= h:
        k = rnd.choice([c for c in range(16, w, 16) if 16 <= c <= w - 16])
        _split(x, y, k, h, rnd, out); _split(x + k, y, w - k, h, rnd, out)
    else:
        k = rnd.choice([c for c in range(16, h, 16) if 16 <= c <= h - 16])
        _split(x, y, w, k, rnd, out); _split(x, y + k, w, h - k, rnd, out)
_PAV = []
_split(0, 0, 128, 128, random.Random(5), _PAV)
_PAVID = {}
for i, (x, y, w, h) in enumerate(_PAV):
    for a in range(x // 16, (x + w) // 16):
        for b in range(y // 16, (y + h) // 16):
            _PAVID[a, b] = i
def pavers(u, v):
    bu, bv = math.floor(u / 128), math.floor(v / 128)
    return ((bu, bv, _PAVID[int(u - 128 * bu) // 16, int(v - 128 * bv) // 16]), False)

def hexes(S):
    def f(u, v):                                   # pointy hexes, centres S apart
        q = (math.sqrt(3) / 3 * u - v / 3) / (S / math.sqrt(3))
        r = (2 / 3 * v) / (S / math.sqrt(3))
        x, z = q, r; y = -x - z
        rx, ry, rz = round(x), round(y), round(z)
        dx, dy, dz = abs(rx - x), abs(ry - y), abs(rz - z)
        if dx > dy and dx > dz: rx = -ry - rz
        elif dy > dz: ry = -rx - rz
        else: rz = -rx - ry
        return ((rx, rz), False)
    return f

def mottle(S, p, seed):
    return lambda u, v: (0, h2(math.floor(u / S), math.floor(v / S), seed) < p)

def streaks(u, v):                                 # thin broken streaks along v ("water marks")
    i = math.floor(u / 8)
    on = h2(i, 0, 7) < 0.35 and h2(i, math.floor(v / 48), 8) < 0.7
    return (0, on)

def lights(S, rad):                                # dark except round lights (S apart)
    return lambda u, v: (0, math.hypot(u % S - S / 2, v % S - S / 2) > rad)

def diamond(S, rad):
    return lambda u, v: (0, abs(u % S - S / 2) + abs(v % S - S / 2) > rad)

PATTERNS = {                                       # flat -> levels (S, f), coarse first
    "MFLR8_1": [(64, grid(64))],
    "FLAT5_4": [(40, streaks)],
    "FLOOR4_8": [(64, hexes(64))],
    "FLOOR5_4": [(64, pavers), (16, pavers)],
    "FLOOR7_1": [(32, mottle(32, 0.3, 1)), (12, mottle(12, 0.3, 2))],
    "CEIL5_1": [(24, mottle(24, 0.35, 3))],
    "TLITE6_6": [(16, lights(32, 8))],
    "TLITE6_4": [(16, diamond(64, 14))],
    "FLAT23": [(64, checker(64))],
    "FLAT14": [],
}
GRIDONLY = {k: [(64, grid(64))] for k in PATTERNS}

class P(Renderer):
    table = PATTERNS
    def cell_(self, f, c, *a, **k):
        self.cursec = self.W.cells[c][0]
        return Renderer.cell_(self, f, c, *a, **k)
    def grid(self, f, x, g, c0, c1, f0, f1):
        hor = 48 + YBIAS
        psi = self.T.psi[x] / 65536 * 2 * math.pi
        th = self.view / 65536 * 2 * math.pi - psi
        D = [(math.cos(th + s) / math.cos(psi + s), math.sin(th + s) / math.cos(psi + s)) for s in (0, -0.025)]
        names = self.W.flats[self.cursec]
        for k, (w0, w1, ctx) in enumerate(((f0, f1, g[0]), (c0, c1, g[1]))):
            if ctx is None or w0 > w1:
                continue
            levels = self.table.get(names[k].upper(), [(64, grid(64))])
            if not levels:
                continue
            H = 2 ** (ctx[0] / 64)
            def at(o, d):
                z = 80 * H / o
                return self.px + z * D[d][0], self.py + z * D[d][1]
            for r in range(w0, w1 + 1):
                o = (r - hor + 0.5) if k == 0 else (hor - 1 - r + 0.5)
                if o <= 0: continue
                lv = [fn for S, fn in levels if S * o * o / (80 * H) >= MINROWS]
                if not lv: continue
                fn = lv[-1]
                u, v = at(o, 0)
                idn, fill = fn(u, v)
                dark = fill
                if not dark:
                    on = o + 1 if k == 0 else o + 1      # the row nearer the horizon has o - 1
                    if fn(*at(o - 1, 0))[0] != idn if o > 1 else False: dark = True
                    elif fn(*at(o, 1))[0] != idn: dark = True
                if dark:
                    f.runs[x].append((r, 1))

def render_sheet(R, views, out, cols=2):
    sheet = Image.new("RGB", (cols * 164, ((len(views) + cols - 1) // cols) * 100), (40, 40, 40))
    for i, (x, y, a) in enumerate(views):
        f = R.render(x, y, round(a / 360 * 65536))
        c = f.cimage(); at = f.attrs()
        R.things.draw(c, at)
        rgb = rgb_image(c, at, hues.PALETTES)
        im = Image.new("RGB", (160, 96)); im.putdata([p for row in rgb for p in row])
        sheet.paste(im, ((i % cols) * 164, (i // cols) * 100))
    return sheet

if __name__ == "__main__":
    T = Tables(WT + "/build/tables"); W = World(WT + "/build/maps/E1M1.cells")
    gbrender.MAXR = 999
    R = P(T, W); R.things = Things(T, WT + "/build/map/things.bin"); R.gstep = 1
    VIEWS = [(1088, -3400, 90), (1500, -3200, 0), (2900, -2900, 300), (3000, -4400, 90), (1200, -2900, 180),
             (-300, -3250, 0), (1400, -2500, 90), (2200, -3600, 45), (2600, -3300, 200), (600, -3300, 270)]
    VIEWS = [tuple(map(int, s.split(","))) for s in sys.argv[3].split(";")] if len(sys.argv) > 3 else VIEWS
    a = render_sheet(R, VIEWS, None)
    R.table = GRIDONLY
    b = render_sheet(R, VIEWS, None)
    s = Image.new("RGB", (a.width * 2 + 12, a.height), (255, 255, 255)); s.paste(b, (0, 0)); s.paste(a, (a.width + 12, 0))
    s.resize((s.width * 2, s.height * 2), Image.NEAREST).save(sys.argv[2])

class PW(P):
    """P with wall patterns and decals (walls.py)."""
    def part_lines(self, part, ctx, cap):
        self.wctx = ctx
        return P.part_lines(self, part, ctx, cap)
    def wall_top(self, f, x, i, y0, y1, sw, part, sd, et=None, eb=None):
        P.wall_top(self, f, x, i, y0, y1, sw, part, sd, et, eb)
        p = self.wctx[8]
        self.wall_pat(f, x, y0, y1, p.tex[1] if p.kind == 0 else p.tex[0], p) if p.tex else None
    def wall_bot(self, f, x, i, y0, y1, sw, part, sd, et=None, eb=None):
        P.wall_bot(self, f, x, i, y0, y1, sw, part, sd, et, eb)
        p = self.wctx[8]
        self.wall_pat(f, x, y0, y1, p.tex[2], p) if p.tex else None
    def wall_pat(self, f, x, y0, y1, name, p):
        import walls
        name = name.upper()
        lv = walls.WALLS.get(name); dc = walls.DECALS.get(name)
        if not lv and not dc:
            return
        W = self.W; F = self.wctx[0]
        ax, ay, bx, by = W.vx[p.va], W.vy[p.va], W.vx[p.vb], W.vy[p.vb]
        L = math.hypot(bx - ax, by - ay)
        def hit(xx):
            psi = self.T.psi[min(xx, NCOLS - 1)] / 65536 * 2 * math.pi + (0.025 if xx >= NCOLS else 0)
            th = self.view / 65536 * 2 * math.pi - psi
            dx, dy = math.cos(th), math.sin(th)
            ex, ey = bx - ax, by - ay
            den = dx * ey - dy * ex
            if abs(den) < 1e-9: return None
            d = ((ax - self.px) * ey - (ay - self.py) * ex) / den
            s = ((ax - self.px) * dy - (ay - self.py) * dx) / den * L
            return d * math.cos(psi), s
        a, b = hit(x), hit(x + 1)
        if a is None or b is None or a[0] <= 0:
            return
        z, s = a
        hor = 48 + YBIAS
        ht = lambda r: self.eye + (hor - r - 0.5) * z / 80 - F[0]
        tc = F[1] - F[0]
        for r in range(y0, y1 + 1):
            t = ht(r)
            dark = False
            if lv:
                fl = [fn for S, fn in lv if S * 80 / z >= MINROWS]
                if fl:
                    fn = fl[-1]
                    idn, fill = fn(s, t)
                    dark = fill or fn(s, ht(r + 1))[0] != idn or fn(b[1], t)[0] != idn
            if not dark and dc and dc[0] * 80 / z >= MINROWS:
                dark = dc[1](s, t, tc)[1]
            if dark:
                f.runs[x].append((r, 1))
