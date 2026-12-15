"""Bit-exact Python model of the GBC renderer.

Everything here uses the integer formats and ROM tables of the SM83 code, so the asm
routines can be checked against it exactly (span lists, clip windows, output pixels).
tools/refrender/ref.c stays the floating-point oracle for the geometry.

Conventions
  world      16-bit signed integer map units (cell vertices rounded to integers)
  angles     BAM, 65536 = 360 degrees, counter-clockwise, 0 = east
  logs       5.11 fixed point: round(log2(v) * 2048)
  rows       biased by +64 so rows -64..191 fit a byte; screen rows 0..95 -> 64..159
  edges      16.8 fixed point (biased rows * 256), clamped per column to 0..255
  columns    80 render columns of 2 pixels; column x has centre x + 0.5
"""
import functools
import math
import os
import struct
import sys

YBIAS, NROWS, NCOLS, NE = 64, 96, 80, 27
EYE = 41
L80 = round(math.log2(80) * 2048)
L40 = round(math.log2(40) * 2048)
CEIL_Z, FLOOR_Z = 128, 192       # a sector's ceiling and floor are each one shade, as at these depths
SKY = 4                          # the sky's shade (DOOM's: grey clouds over dark hills)
LOG100 = round(math.log2(100) * 2048)
VCAP, SCAP = 0x200000, 0x10000   # edge offset and per-column step limits (16.8)
LOGC_MIN = -16384                # line distances below 1/256 unit are clamped
MAXDEPTH = 28                    # recursion limit (stack space on the GBC)
MAXVISITS = 200                  # cell walks per frame (queued traversal)
MAXPEND = 32                     # queued windows (a window that does not fit stays dark)
MAXL = 8                         # wall lines: at most this many per piece (texstyle.py)
NSEAM = 8                        # ... and seams per wall part
LDARK = 2                        # seams are this many shades darker (lighter on walls darker than it)
MAXM = 12                        # line marks per column (Frame.marks)
TMULPG = 0x60                    # texture.inc: the MUL table's first page
HUESH = 5                        # a span's shade byte: shade 0..6 | hue << HUESH (hues.py)
GRID = 64                        # floor and ceiling grid: lines every GRID units in x and y
LIQUIDS = ("NUKAGE", "FWATER", "LAVA", "BLOOD", "SLIME")   # flats without a pattern
# Floor and ceiling patterns (the pattern library, first stage): per flat, which line sets are
# drawn. Bit 0: x = 64 k, bit 1: y = 64 k (set A), bit 2: x = 64 k + 32, bit 3: y = 64 k + 32
# (set B, only with A: B has its own least offset, so a 32-unit pattern fades to its 64-unit
# lines with distance). Flats not listed get the 64-unit grid; liquids and the sky none.
GPAT = {
    "MFLR8_1": 0b1011,           # stone blocks: 64 x 32 (bricks to come)
    "FLAT5_4": 0b0101,           # streaked stone: lines 32 apart along x
    "FLOOR4_8": 0b0011,          # hexagonal tiles: the 64 grid (hexes to come)
    "FLOOR5_4": 0b0111,          # pavers: 32 x 64
    "TLITE6_6": 0b1111,          # light panels: the 32 grid
    "TLITE6_5": 0b1111,
    "FLOOR7_1": 0, "CEIL5_1": 0, # mottled rock, dark ceiling: plain (mottle to come)
    "FLAT23": 0, "FLAT14": 0,    # plain metal, carpet
    "TLITE6_4": 0,               # one diamond light
}
GJ = 8                           # ... at most this many lines each way from the viewer
MAXR = 7                         # grid runs per column (Frame.runs)
GSH = 5                          # grid logs: log2 * 64 = the 5.11 logs >> GSH
LOG375_64 = round(math.log2(3.75) * 64)   # LOD: a grid line is drawn while it is at least
                                 # sqrt(3.75 H) rows from the horizon (H: the plane's height
                                 # from the eye), where lines 64 units apart are 3 rows apart
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "gbtables"))
import gen                       # noqa: E402  (shade_of: floors and ceilings are shaded at map build)


@functools.lru_cache(maxsize=None)
def plane_shade(row, albedo, z):
    """A sector's floor or ceiling shade for light row (light >> 3), its flat's brightness factor
    (hues.FLATALB) and depth z (CEIL_Z, FLOOR_Z): made at map build, not from the shade table."""
    return gen.shade_of(row * 8 + 4, z, albedo)


EXPR = [min(255, int(2 ** (i / 64))) for i in range(512)]   # row offsets: 2^(lo / 64)


def expr(lo):
    """The row offset 2^(lo / 64) (EXPR: 0 below lo = 0, 255 from 512 up)."""
    return 0 if lo < 0 else 255 if lo >= 512 else EXPR[lo]


def satadd(B, L):
    """Saturating add of a signed log L to a biased (L + $8000) unsigned 16-bit log B."""
    return min(B + L, 0xFFFF) if L >= 0 else max(B + L, 0)


def s16(v):
    v &= 0xFFFF
    return v - 0x10000 if v & 0x8000 else v


class Tables:
    def __init__(self, d):
        def tab(name, signed=False):
            lo = open(os.path.join(d, f"{name}_lo.bin"), "rb").read()
            hi = open(os.path.join(d, f"{name}_hi.bin"), "rb").read()
            v = [a | (b << 8) for a, b in zip(lo, hi)]
            return [s16(x) for x in v] if signed else v
        self.log = tab("log")
        self.exp88 = tab("exp88")
        self.atan = tab("atan")
        self.ldist = tab("ldist")
        self.tan88 = tab("tan88")
        self.logsinq = tab("logsinq", True)
        cp = open(os.path.join(d, "colpsi.bin"), "rb").read()
        self.psi = [s16(cp[4 * x] | cp[4 * x + 1] << 8) for x in range(NCOLS)]
        self.lcpsi = [s16(cp[4 * x + 2] | cp[4 * x + 3] << 8) for x in range(NCOLS)]
        self.shadetab = open(os.path.join(d, "shadetab.bin"), "rb").read()

    def logsin(self, a):
        """(log2|sin a| * 2048, sign) for a 16-bit BAM angle."""
        a &= 0xFFFF
        sign = 1
        if a >= 0x8000:
            a -= 0x8000
            sign = -1
        if a == 0:
            return -32768, 0
        if a > 0x4000:
            a = 0x8000 - a
        return self.logsinq[min(a, 0x3FFF)], sign

    def logcos(self, a):
        return self.logsin(a + 0x4000)

    def exp24(self, B):
        """2^((B - $8000)/2048) as 16.8 fixed point for a biased log B, capped at $7FFFFF."""
        v = self.exp88[B] if B < 0xC000 else self.exp88[B - 0x4000] << 8
        return min(v, 0x7FFFFF)

    def shade(self, light, bucket):
        return self.shadetab[(min(max(light, 0), 255) >> 3) * 256 + bucket]

    def vertex_angle(self, px, py, vx, vy):
        """Mirror of gb/src/vertex.asm VertexAngle: (theta BAM, log2 dist 5.11) or None."""
        dx, dy = s16(vx - px), s16(vy - py)
        oct_ = 0
        if dx < 0:
            dx, oct_ = -dx, oct_ | 1
        if dy < 0:
            dy, oct_ = -dy, oct_ | 2
        big, small = dx, dy
        if dx < dy:
            big, small, oct_ = dy, dx, oct_ | 4
        big &= 0xFFFF
        small &= 0xFFFF
        if big == 0:
            return None
        lb = self.log[big]
        if small == 0:
            t, ld = 0, lb
        else:
            idx = (lb - self.log[small]) & 0xFFFF
            if idx & 0x8000:
                idx = 0x7FFF
            ld = (lb + self.ldist[idx]) & 0xFFFF
            t = self.atan[idx]
        if oct_ & 4:
            t = (0x4000 - t) & 0xFFFF
        if oct_ & 1:
            t = (0x8000 - t) & 0xFFFF
        if oct_ & 2:
            t = (-t) & 0xFFFF
        return t, ld

    def screen_x(self, a):
        """8.8 screen x of a view-relative angle a in [-8192, 8192]."""
        return 0 if a >= 8192 else self.tan88[a + 8192]


class Piece:
    __slots__ = ("va", "vb", "phi", "kind", "nbr", "back", "isseg", "axis", "rev", "tex", "parts", "length", "tx", "hue")


class World:
    def __init__(self, path, doors=True):
        lines = open(path).read().split("\n")
        it = iter(lines)
        n = int(next(it).split()[1])
        self.sectors = [list(map(int, next(it).split())) for _ in range(n)]  # floor ceil light sky fmat cmat
        nc = int(next(it).split()[1])
        self.vx, self.vy, vid = [], [], {}
        self.cells = []                          # (sector, [pieces])
        for _ in range(nc):
            _, sec, np_ = next(it).split()
            ps = []
            for _ in range(int(np_)):
                f = next(it).split()
                ax, ay, bx, by = (round(float(v)) for v in f[:4])
                p = Piece()
                for attr, (x, y) in (("va", (ax, ay)), ("vb", (bx, by))):
                    if (x, y) not in vid:
                        vid[(x, y)] = len(self.vx)
                        self.vx.append(x)
                        self.vy.append(y)
                    setattr(p, attr, vid[(x, y)])
                p.phi = round(math.atan2(by - ay, bx - ax) / (2 * math.pi) * 65536) & 0xFFFF
                p.kind, p.nbr, front, p.back, p.isseg = int(f[4]), int(f[5]), int(f[6]), int(f[7]), int(f[8])
                p.axis = 16 if ax == bx else (-16 if ay == by else 0)
                p.tex, p.parts, p.tx, p.hue = None, (None, None, None, 0), (None, None), (0, 0)
                p.length = round(math.hypot(bx - ax, by - ay))
                ps.append(p)
            self.cells.append((int(sec), ps))
        self.movers, self.triggers, self.lights, self.exit, self.start = [], [], [], None, None
        self.flats = [("-", "-")] * n
        for line in it:                          # the map's specials (mapcomp cells.specials)
            if line.startswith("specials "):
                for _ in range(int(line.split()[1])):
                    f = next(it).split()
                    v = list(map(int, f[1:]))
                    if f[0] == "mover":
                        self.movers.append(tuple(v))
                    elif f[0] == "trigger":
                        self.triggers.append((v[0], (v[1], v[2]), (v[3], v[4]), v[5], bool(v[6])))
                    elif f[0] == "light":
                        self.lights.append(tuple(v))
                    elif f[0] == "exit":
                        self.exit = ((v[0], v[1]), (v[2], v[3]))
                    elif f[0] == "start":
                        self.start = tuple(v)
            elif line.startswith("walltex "):
                pieces = [p for _, ps in self.cells for p in ps]
                assert int(line.split()[1]) == len(pieces)
                for p in pieces:
                    f = next(it).split()
                    if f[1:3] != ["-", "-"] or f[0] != "-":
                        p.tex = (f[0], f[1], f[2], int(f[3]), int(f[4]), int(f[5]))
            elif line.startswith("flats "):
                self.flats = [tuple(next(it).split()) for _ in range(int(line.split()[1]))]
        self.link_reverse()
        self.texture()
        self.colour()
        if doors:
            self.open_doors()

    def texture(self, styles=None):
        """Wall line styles of the pieces (texstyle.parts; none without a walltex section)."""
        import texstyle
        if styles is None:
            styles = texstyle.load()
        for _, ps in self.cells:
            for p in ps:
                p.parts = texstyle.parts(styles, p.tex)
        texstyle.piece_lists(self)

    def colour(self):
        """Hues (hues.py): self.shue[sector] = (floor, ceiling); p.hue = (part 1, part 2) as in
        texstyle.piece_lists: a wall's mid texture, or a portal's upper and lower ones."""
        import hues
        self.shue = [(hues.name_hue(fl), hues.name_hue(ce)) for fl, ce in self.flats]
        # floor and ceiling brightness factors: the flats' in the WAD (hues.FLATALB)
        self.plight = [(hues.flat_albedo(fl), hues.flat_albedo(ce)) for fl, ce in self.flats]
        # Floor and ceiling patterns (Frame.grid_ctx): per sector, the floor's line sets (GPAT)
        # in bits 0-3, the ceiling's in bits 4-7; none for liquids (DOOM's nukage, water, lava,
        # blood and slime are not tiled) and the sky
        def pat(name):
            b = 0 if name.startswith(LIQUIDS) else GPAT.get(name, 0b0011)
            assert not b & 12 or b & 3, name           # set B only with set A
            return b
        self.gpat = [pat(fl) | (0 if F[3] else pat(ce)) << 4
                     for (fl, ce), F in zip(self.flats, self.sectors)]
        for _, ps in self.cells:
            for p in ps:
                if p.tex is not None:
                    up, mid, lo = p.tex[:3]
                    p.hue = (hues.name_hue(mid), 0) if p.kind == 0 else (hues.name_hue(up), hues.name_hue(lo))
                    # the WAD's darker and lighter textures: a light offset (hues.ALBEDO)
                    p.axis += hues.albedo(mid) if p.kind == 0 else (hues.albedo(up) + hues.albedo(lo)) // 2

    def convex(self, c):
        """Is cell c still convex with its vertices rounded to integers (no left turn)?"""
        ps = self.cells[c][1]
        for p, q in zip(ps, ps[1:] + ps[:1]):
            ax, ay, bx, by = self.vx[p.va], self.vy[p.va], self.vx[p.vb], self.vy[p.vb]
            cx, cy = self.vx[q.vb], self.vy[q.vb]
            if (bx - ax) * (cy - by) - (by - ay) * (cx - bx) > 0:
                return False
        return True

    def link_reverse(self):
        """p.rev: for a portal piece, the index of the same segment reversed (vb, va) in the
        neighbour cell, preferring a portal back to this cell; -1 if there is none (T-junctions),
        the piece has zero length, or rounding made the neighbour cell non-convex. The renderer
        starts walking the neighbour after it (Renderer.cell_)."""
        convex = [self.convex(c) for c in range(len(self.cells))]
        for c, (_, ps) in enumerate(self.cells):
            for p in ps:
                p.rev = -1
                if p.kind != 1 or p.nbr < 0 or p.va == p.vb or not convex[p.nbr]:
                    continue
                m = [j for j, q in enumerate(self.cells[p.nbr][1]) if q.va == p.vb and q.vb == p.va]
                m.sort(key=lambda j: self.cells[p.nbr][1][j].nbr != c)
                if m:
                    p.rev = m[0]

    def open_doors(self):
        for s, sec in enumerate(self.sectors):
            if sec[1] > sec[0]:
                continue
            lowest = None
            for cs, ps in self.cells:
                if cs != s:
                    continue
                for p in ps:
                    if p.kind == 1 and p.back != s:
                        c = self.sectors[p.back][1]
                        lowest = c if lowest is None else min(lowest, c)
            if lowest is not None:
                sec[1] = lowest - 4

    def locate(self, x, y):
        for c, (_, ps) in enumerate(self.cells):
            if all((self.vx[p.vb] - self.vx[p.va]) * (y - self.vy[p.va])
                   - (self.vy[p.vb] - self.vy[p.va]) * (x - self.vx[p.va]) <= 0 for p in ps):
                return c
        return -1


class Frame:
    """Per-column span lists and clip windows, with the exact append rules of column.asm."""
    def __init__(self):
        self.top = [[] for _ in range(NCOLS)]    # [row, shade] in append order (downwards)
        self.bot = [[] for _ in range(NCOLS)]    # [row, shade] in append order (upwards)
        self.clip = [[YBIAS, YBIAS + NROWS - 1] for _ in range(NCOLS)]
        self.marks = [[] for _ in range(NCOLS)]  # wall line rows, drawn over the raster
        self.runs = [[] for _ in range(NCOLS)]   # grid runs (first row, rows), drawn likewise
        self.gcur = [[0] * 8 for _ in range(NCOLS)]  # grid cursors: floor x, y, ceiling x, y; set A, then B
        self.gstep = 2                           # the grid's column step (Renderer.gstep)

    def mark(self, x, r):
        if len(self.marks[x]) < MAXM:
            self.marks[x].append(r)

    def top_emit(self, x, row, sh):
        t, b = self.top[x], self.bot[x]
        if len(t) + len(b) >= NE or (t and t[-1][1] == sh):
            return
        t.append([row, sh])

    def bot_emit(self, x, row, sh):
        t, b = self.top[x], self.bot[x]
        if len(t) + len(b) >= NE:
            return
        if b and b[-1][1] == sh:
            b[-1][0] = row
        else:
            b.append([row, sh])

    def image(self, half=False):
        """Shades per render column. half: 40-column mode, odd columns repeat the even ones."""
        img = [[None] * NCOLS for _ in range(NROWS)]
        for x in range(NCOLS):
            end = YBIAS + NROWS
            xs = x & ~1 if half else x
            for row, sh in self.bot[xs] + self.top[xs][::-1]:
                for r in range(max(row, YBIAS), end):
                    img[r - YBIAS][x] = sh
                end = min(end, row)
        return img

    def attrs(self, half=False):
        """Per 8x8 tile (12 rows of 20), the hue at its sample pixel: render column 4t + 2, view
        row 8k + 4 (gb/src/raster.asm AttrPass). Things (Things.draw) then take the tiles they cover
        there."""
        img = self.image(half)
        return [[0 if img[8 * k + 4][4 * t + 2] is None else img[8 * k + 4][4 * t + 2] >> HUESH & 7
                 for t in range(NCOLS // 4)] for k in range(NROWS // 8)]

    def cimage(self, half=False):
        """160 x 96 colour indices: image() with the raster's dither, then the line marks
        (gb/src/raster.asm MarkLines): each darkens its column's two pixels at its row, colour
        c to c - 1 (black to 1). In 40-column mode odd columns repeat the even ones' marks; the
        grid's runs are found in the even columns and cover the odd ones too (GSTEP)."""
        out = colour_image(self.image(half))
        for x in range(NCOLS):
            xs = x & ~1 if half else x
            rows = list(self.marks[xs])
            for r0, n in self.runs[x - x % self.gstep]:  # (GSTEP: the drawn column's, GSTEP wide)
                rows += range(r0, r0 + n)
            for r in rows:
                row = out[r - YBIAS]
                for X in (2 * x, 2 * x + 1):
                    row[X] = (1, 0, 1, 2)[row[X]]
        return out


def edge_row(e, i):
    start, step = e
    return min(max((start + i * step) >> 8, 0), 255)


def raw_row(e, i):
    """The edge's row, not clamped (the ROM's 16-bit row; the fast path's byte)."""
    start, step = e
    return (start + i * step) >> 8


def line_rows(fr, yt, yb):
    """Rows of wall lines at fractions fr (/32 of the wall, top down) between the top and
    bottom edge rows: yt + round(f d / 32), d = yb - yt (none if d < 0). For d >= 256 this is
    8 f (d >> 8) + MUL[f][d & 255], exactly: the ROM's table (texture.asm)."""
    d = yb - yt
    if d < 0:
        return []
    return [yt + 8 * f * (d >> 8) + ((f * (d & 255) + 16) >> 5) for f in fr]


class Renderer:
    def __init__(self, tables, world):
        self.T, self.W = tables, world

    # ---- column loops (mirror of DrawWall / DrawPortal*)
    def draw_wall(self, f, x1, x2, top, bot, sc, sw, sf, tl=None, g=None):
        """tl: wall lines (part, dark shade): part = (line fractions, seam columns). g: the
        cell's grid context (grid_ctx), or None."""
        for x in range(x1, x2, self.stride):
            i = x - x1
            t, b = f.clip[x]
            if b < t:
                continue
            yc = min(max(edge_row(top, i), t), b + 1)
            yf = max(min(edge_row(bot, i), b), t - 1)
            if g is not None:
                self.grid(f, x, g, t, yc - 1, yf + 1, b)
            if yc != t:
                f.top_emit(x, t, sc)
            if yc <= yf:
                self.wall_top(f, x, i, yc, yf, sw, tl and tl[0], tl and tl[1], top, bot)
            if yf != b:
                f.bot_emit(x, yf + 1, sf)
            f.clip[x] = [0xFF, 0]

    def wall_top(self, f, x, i, y0, y1, sw, part, sd, et=None, eb=None):
        """A wall span [y0, y1] in the top list: its seam, or the wall and the marks of its lines.
        et, eb: the edges of the part's top and bottom."""
        self.wall_span(f.top_emit, f, x, i, y0, y1, sw, part, sd, et, eb)

    def wall_bot(self, f, x, i, y0, y1, sw, part, sd, et=None, eb=None):
        """The same in the bottom list."""
        self.wall_span(f.bot_emit, f, x, i, y0, y1, sw, part, sd, et, eb)

    def wall_span(self, emit, f, x, i, y0, y1, sw, part, sd, et, eb):
        if part is None:
            emit(x, y0, sw)
            return
        lines, seams = part
        if x in seams:
            emit(x, y0, sd)
            return
        emit(x, y0, sw)
        for r in line_rows(lines, raw_row(et, i), raw_row(eb, i)):
            if r > y1:
                break
            if r >= y0:
                f.mark(x, r)

    def draw_portal(self, f, x1, x2, top, bot, btop, bbot, sc, sw, sf, tl=None, swl=None, g=None):
        """sw, swl: the upper and lower walls' shades; tl: (upper lines, lower lines, their seam
        shades); g as in draw_wall."""
        swl = sw if swl is None else swl
        first = last = None
        for x in range(x1, x2, self.stride):
            i = x - x1
            t, b = f.clip[x]
            if b < t:
                continue
            yc = min(max(edge_row(top, i), t), b + 1)
            yf = max(min(edge_row(bot, i), b), t - 1)
            if g is not None:
                self.grid(f, x, g, t, yc - 1, yf + 1, b)
            if yc != t:
                f.top_emit(x, t, sc)
            if yf != b:
                f.bot_emit(x, yf + 1, sf)
            nt, nb = yc, yf
            if btop is not None:
                ybc = min(max(edge_row(btop, i), nt), nb + 1)
                if ybc != nt:
                    self.wall_top(f, x, i, nt, ybc - 1, sw, tl and tl[0], tl and tl[2], top, btop)
                    nt = ybc
            if bbot is not None:
                ybf = max(min(edge_row(bbot, i), nb), nt - 1)
                if ybf != nb:
                    self.wall_bot(f, x, i, ybf + 1, nb, swl, tl and tl[1], tl and tl[3], bbot, bot)
                    nb = ybf
            f.clip[x] = [nt, nb]
            if nt <= nb:
                first = x if first is None else first
                last = x
        return first, last

    # ---- range setup (mirrors the saturating log arithmetic of render.asm)
    def edge(self, h, BA1, s1, BA2, s2, top):
        """16.8 biased edge (start at the range's first column, step) for height h. top: True
        rounds rows up, False down."""
        rnd = 255 if top else 0
        if h == 0:
            return ((48 + YBIAS) * 256 + rnd, 0)
        sh = 1 if h > 0 else -1
        lh = self.T.log[abs(h)]
        v = min(self.T.exp24(satadd(BA1, lh)), VCAP) if s1 else 0
        st = min(self.T.exp24(satadd(BA2, lh)), SCAP) if s2 else 0
        return ((48 + YBIAS) * 256 - sh * s1 * v + rnd, sh * s2 * st)

    half = False                     # 40-column mode: even columns only, each shown 4 pixels wide

    @property
    def stride(self):
        return 2 if self.half else 1

    def col(self, sx):
        """First column whose centre is right of 8.8 screen x sx (ScreenCol); in 40-column mode,
        the first even one."""
        c = (sx + 127) >> 8
        return (c + 1) & ~1 if self.half else c

    ldim = {}                        # {sector: dim}: light effects lower the sector's shade rows

    def shade(self, sec, light, bucket):
        """T.shade with sector sec's light rows dimmed by its light effect (never below 0)."""
        row = (min(max(light, 0), 255) >> 3) - self.ldim.get(sec, 0)
        return self.T.shadetab[max(row, 0) * 256 + bucket]

    def pshade(self, sec, light, albedo, z):
        """plane_shade with sector sec's light row dimmed likewise (the light slots' rows)."""
        row = (min(max(light, 0), 255) >> 3) - self.ldim.get(sec, 0)
        return plane_shade(max(row, 0), albedo, z)

    fog = 0x7FFF                     # log2(distance) * 2048 beyond which portals are not entered
    things = None                    # a Things set: sprites are projected and clipped during traversal

    def render(self, px, py, view, cell=None):
        T, W = self.T, self.W
        self.px, self.py, self.view = px, py, view & 0xFFFF
        if cell is None:
            cell = W.locate(px, py)
        self.eye = W.sectors[W.cells[cell][0]][0] + EYE
        self.vcache = {}
        self.stats = dict(cells=0, pieces=0, axis_front=0, front=0, verts=0, ranges_wall=0, ranges_portal=0,
                          ranges_implicit=0, cols_wall=0, cols_portal=0, recursions=0, maxdepth=0,
                          visits=0, merges=0, arc_stops=0, arc_stops_wrapped=0, arc_skipped=0,
                          arc_viol=0, holes=0)
        f = Frame()
        f.gstep = self.gstep
        if self.gridon:
            self.grid_frame()
        if self.things is not None:
            self.things.begin(self)
        if self.queued:
            self.pend = [[0, 0, cell, 0, NCOLS, 0, -1]]  # key, order, cell, xl, xr, depth, entry
            self.lastpend = {cell: self.pend[0]}
            self.seq = 1
            while self.pend and self.stats["visits"] < MAXVISITS:
                e = min(self.pend)                       # nearest entry portal first, then oldest
                self.pend.remove(e)
                if self.lastpend.get(e[2]) is e:
                    del self.lastpend[e[2]]
                self.stats["visits"] += 1
                self.cell_(f, e[2], e[3], e[4], e[5], e[6])
        else:
            self.cell_(f, cell, 0, NCOLS, 0)
        for x in range(0, NCOLS, self.stride):       # holes (should not happen): fill black
            t, b = f.clip[x]
            if t <= b:
                self.stats["holes"] += 1
                f.top_emit(x, t, 0)
                f.clip[x] = [0xFF, 0]
        self.frame = f
        return f

    queued = True                    # False: the old depth-first walk (one cell walk per window)
    arc = True                       # walk only the visible arc of a cell (queued traversal only)
    arccheck = False                 # analysis: test the pieces skipped by the arc stop (arc_viol)
    fogseg = True                    # False: the old fog test (line distance, real portals only)

    backdrop = True                  # False: a fogged portal's window is left black (FillHoles)

    def fog_wall(self, f, c1, c2, S, p, sec_i, hs=None):
        """Fog: what lies beyond portal p is drawn as a wall at the fog distance, with the back
        sector S's ceiling and floor above and below it and the wall in the shade of that depth.
        So far rooms fade to their own colours instead of to black."""
        T, F = self.T, self.W.sectors[sec_i]
        K = (0x8000 + L80 - self.fog) & 0xFFFF       # biased log of rows per unit at the fog depth
        top = self.edge(S[1] - self.eye, K, 1, 0, 0, True)
        bot = self.edge(S[0] - self.eye, K, 1, 0, 0, False)
        fh, ch = self.W.shue[p.back if hs is None else hs]   # hues: the sector whose record
                                                             # gives the shades (render.asm)
        fa, ca = self.W.plight[p.back]
        sc = (SKY if S[3] else self.pshade(p.back, S[2], ca, CEIL_Z)) | ch << HUESH
        sf = self.pshade(p.back, S[2], fa, FLOOR_Z) | fh << HUESH
        sw = self.shade(sec_i, F[2] + p.axis, (max(self.fog, 0) >> 7) & 0xFF) | fh << HUESH
        self.stats["fog_walls"] = self.stats.get("fog_walls", 0) + 1
        self.draw_wall(f, c1, c2, top, bot, sc, sw, sf)

    def fogged(self, A, B, p, logc=None):
        """Is portal piece p (vertices A, B) entirely beyond the fog distance? Its nearest point
        is the foot of the perpendicular from the viewer if that lies between A and B (the two
        ends' along-line offsets, cos(theta - phi), differ in sign), otherwise the nearer end."""
        if self.fog >= 0x7FFF:
            return False
        if ((A[0] - p.phi + 0x4000) ^ (B[0] - p.phi + 0x4000)) & 0x8000:
            if logc is None:
                ls, _ = self.T.logsin(A[0] - p.phi)
                logc = max(s16(A[1] + ls), LOGC_MIN)
            return logc > self.fog
        return min(A[1], B[1]) > self.fog

    def enter(self, f, c, xl, xr, depth, key=0, entry=-1):
        """Pass window [xl, xr) on to cell c through a portal whose nearer vertex is at log
        distance key (gb/src/render.asm Enqueue). Each open column belongs to exactly one queued
        window, and a window is only made when the cell in front of it is walked, so any order
        of walking queued windows keeps every column front to back. Nearest portal first makes a
        cell's windows tend to arrive before it is walked: a window that touches the cell's last
        queued window is merged into it, and the cell is walked once for both. entry is the index
        of the portal's reverse piece in c (-1: none); a merged window keeps the entry it has, as
        any entry portal is on the near side."""
        if not self.queued:
            self.cell_(f, c, xl, xr, depth)
            return
        e = self.lastpend.get(c)
        if e is not None and xl <= e[4] and xr >= e[3]:
            e[3], e[4] = min(e[3], xl), max(e[4], xr)
            e[0] = min(e[0], key)
            self.stats["merges"] += 1
            return
        if len(self.pend) >= MAXPEND:
            return
        e = [key, self.seq, c, xl, xr, depth, entry if self.arc else -1]
        self.pend.append(e)
        self.lastpend[c] = e
        self.seq += 1

    def visible(self, p, xl, xr):
        """Would piece p pass the back-face and window tests in [xl, xr)? (analysis only)"""
        W = self.W
        ax, ay, bx, by = W.vx[p.va], W.vy[p.va], W.vx[p.vb], W.vy[p.vb]
        if ax == bx:
            if not ((by > ay and self.px > ax) or (by < ay and self.px < ax)):
                return False
        elif ay == by:
            if not ((bx > ax and self.py < ay) or (bx < ax and self.py > ay)):
                return False
        A, B = self.vert(p.va), self.vert(p.vb)
        if A is None or B is None:
            return False
        d = s16(A[0] - B[0])
        if d <= 0:
            return False
        r = s16(B[0] - self.view)
        e = r + d
        if r >= 0 and e >= 65536 - 8192:
            r -= 65536
            e -= 65536
        lo, hi = max(r, -8192), min(e, 8192)
        if lo >= hi:
            return False
        c1 = max(self.col(self.T.screen_x(hi)), xl)
        c2 = min(self.col(self.T.screen_x(lo)), xr)
        return c1 < c2

    lines = True                     # False: walls flat, no lines (the renderer before texstyle)

    def part_lines(self, part, ctx, cap):
        """A wall part's lists (texstyle.piece_lists: [(f, thr)], [(d, thr)]) at this depth:
        (line fractions, seam columns), or None. Lines: those with thr >= bucket, top down, at
        most cap."""
        if part is None:
            return None
        L, S = part
        bucket = ctx[2]
        fr = [f for f, t in L if t >= bucket][:max(cap, 0)]
        seams = self.part_seams(S, ctx)
        return (fr, seams) if fr or seams else None

    def part_seams(self, S, ctx):
        """Columns in [c1, c2) of the part's seams kept at this depth, left to right, at most
        NSEAM. A seam at distance d along the piece: its angle from the viewer comes from its
        along-line coordinate s_a + d (s_a: the start's, from the perpendicular foot) and the
        line's distance c."""
        F, B, bucket, BA1, s1, BA2, s2, A, p, logc, c1, c2, u0 = ctx
        T = self.T
        out = []
        S = [d for d, t in S if t >= bucket]
        if not S:
            return out
        lc, sg = T.logcos(A[0] - p.phi)
        sa = 0 if not sg else sg * ((T.exp24(satadd(0x8000 + A[1], lc)) + 128) >> 8)
        for d in S:
            if len(out) >= NSEAM:
                break
            sq = s16(sa + d)
            if sq == 0:
                al = 0
            else:
                diff = logc - T.log[abs(sq)]
                al = T.atan[min(diff, 0x7FFF)] if diff >= 0 else 0x4000 - T.atan[min(-diff, 0x7FFF)]
            th = (p.phi + 0x4000 - (al if sq > 0 else -al)) & 0xFFFF
            a = s16(th - self.view)
            if a >= 8192:
                continue
            if a < -8192:
                break
            col = self.col(T.screen_x(a))
            if col < c1:
                continue
            if col >= c2:
                break
            if not out or out[-1] != col:
                out.append(col)
        return out

    gridon = True                    # floor and ceiling grids
    gstep = 2                        # ... on every gstep-th column

    def grid_frame(self):
        """Per frame: for each column, log2(80 |D|) * 64 for the x and y components D of its ray
        (per unit of perpendicular depth: cos and sin of its angle over cos psi), with their
        signs; for x and y, log2 * 64 of the distances to the next GJ grid lines either side:
        self.gdist[set][family] = (up, down), set A's lines at 64 k, set B's at 64 k + 32."""
        T = self.T
        self.gcol = []
        for x in range(NCOLS):
            th = (self.view - T.psi[x]) & 0xFFFF
            lc, sc_ = T.logcos(th)
            ls, ss = T.logsin(th)
            self.gcol.append((((L80 + lc - T.lcpsi[x]) >> GSH, sc_), ((L80 + ls - T.lcpsi[x]) >> GSH, ss)))
        self.gdist = []
        for ph in (0, GRID // 2):
            fams = []
            for P in (self.px - ph, self.py - ph):
                up = [T.log[GRID * ((P >> 6) + 1 + j) - P] >> GSH for j in range(GJ)]
                dn = [T.log[P - GRID * (((P - 1) >> 6) - j)] >> GSH for j in range(GJ)]
                fams.append((up, dn))
            self.gdist.append(fams)

    def grid_ctx(self, F, pat):
        """A cell's grid: for its floor and its ceiling (None: no pattern (World.gpat), or H not
        in 1..1023), (log2 H * 64, the least row offset drawn for set A and for set B, the line
        sets): H is the plane's height from the eye. Set B halves the lines' spacing, so its
        least offset is sqrt(2) times set A's."""
        out = []
        for h, b in ((self.eye - F[0], pat & 15), (F[1] - self.eye, pat >> 4)):
            if not b or not 0 < h < 1024:
                out.append(None)
                continue
            lh = self.T.log[h] >> GSH
            out.append((lh, expr((LOG375_64 + lh) >> 1), expr((LOG375_64 + 64 + lh) >> 1), b))
        return out if out[0] or out[1] else None

    def grid(self, f, x, g, c0, c1, f0, f1):
        """Grid runs of column x in the cell's ceiling rows [c0, c1] and floor rows [f0, f1]
        (gb/src/grid.asm GridCol). Each family (x = const and y = const lines) keeps a cursor
        per column and plane into its lines, nearest first, which only moves on: a column's
        cells are walked front to back, so a later window lies beyond every crossing already
        passed. A crossing at row r gets the run from r towards the same line's row in the next
        drawn column (one row at least), clipped to the window."""
        if x % self.gstep:
            return                                # found in every gstep-th column only
        xn = x + max(self.stride, self.gstep)
        cur = f.gcur[x]
        hor = 48 + YBIAS                          # rows from it: floor down, ceiling up
        for k, (win0, win1, ctx) in enumerate(((f0, f1, g[0]), (c0, c1, g[1]))):
            if ctx is None or win0 > win1:
                continue
            lh, omin_a, omin_b, bits = ctx
            if (win1 - hor if k == 0 else hor - 1 - win0) < omin_a:
                continue                          # the window's nearest row is beyond the LOD
            for st, fam in ((0, 0), (0, 1), (1, 0), (1, 1)):
                if not bits >> (2 * st + fam) & 1:
                    continue
                omin = omin_b if st else omin_a
                lc, sg = self.gcol[x][fam]
                if not sg:
                    continue
                L = self.gdist[st][fam][0 if sg > 0 else 1]
                base = lh + lc
                nb = None
                if xn < NCOLS:
                    lc2, sg2 = self.gcol[xn][fam]
                    if sg2 == sg:
                        nb = lh + lc2
                ci = 4 * st + 2 * k + fam
                j = cur[ci]
                while j < GJ:
                    o = expr(base - L[j])
                    if o < omin:
                        break                     # too dense from here on
                    r = hor + o if k == 0 else hor - 1 - o
                    if (r > win1) if k == 0 else (r < win0):
                        j += 1                    # nearer than the window: hidden
                        continue
                    if (r < win0) if k == 0 else (r > win1):
                        break                     # beyond it: for a later cell
                    r2 = r
                    if nb is not None:
                        o2 = expr(nb - L[j])
                        r2 = hor + o2 if k == 0 else hor - 1 - o2
                    a, n = (r, max(r2 - r, 1)) if r2 >= r else (r2 + 1, r - r2)
                    a0, a1 = max(a, win0), min(a + n - 1, win1)
                    if len(f.runs[x]) < MAXR:
                        f.runs[x].append((a0, a1 - a0 + 1))
                    j += 1
                cur[ci] = j

    def vert(self, v):
        if v not in self.vcache:
            self.stats["verts"] += 1
            self.vcache[v] = self.T.vertex_angle(self.px, self.py, self.W.vx[v], self.W.vy[v])
        return self.vcache[v]

    def cell_(self, f, c, xl, xr, depth, entry=-1):
        """Walk cell c in window [xl, xr). With an entry piece (the reverse of the portal the
        window came through, so seen from behind), walk the cell's chain from the piece after it:
        first more back-facing pieces of the near side, then the front-facing far side from left
        to right (each piece starts where the last one ended), then the near side again. So once
        a front-facing piece reaches xr on the right (its right column before the clamp to xr),
        every later piece is right of the window or back-facing, and the walk stops. This holds
        for pieces that wrap past +-180 degrees too: the angle range of a front-facing piece is
        exact either way, and the later far pieces lie within 180 degrees to its right. Cells that
        rounding made non-convex get no entry piece (World.link_reverse)."""
        T, W, st = self.T, self.W, self.stats
        st["cells"] += 1
        st["maxdepth"] = max(st["maxdepth"], depth)
        sec_i, pieces = W.cells[c]
        F = W.sectors[sec_i]
        g = self.grid_ctx(F, W.gpat[sec_i]) if self.gridon else None
        if self.things is not None:
            self.things.visit(f, c, xl, xr)
        n = len(pieces)
        order = range(n) if entry < 0 else [(entry + 1 + i) % n for i in range(n - 1)]
        stopped = False
        for k in order:
            p = pieces[k]
            if stopped:
                st["arc_skipped"] += 1
                if self.arccheck and self.visible(p, xl, xr):
                    st["arc_viol"] += 1
                continue
            st["pieces"] += 1
            ax, ay, bx, by = W.vx[p.va], W.vy[p.va], W.vx[p.vb], W.vy[p.vb]
            if ax == bx:                             # axis-aligned: exact side test first
                if not ((by > ay and self.px > ax) or (by < ay and self.px < ax)):
                    continue
            elif ay == by:
                if not ((bx > ax and self.py < ay) or (bx < ax and self.py > ay)):
                    continue
            st["axis_front"] += ax == bx or ay == by
            A, B = self.vert(p.va), self.vert(p.vb)
            if A is None or B is None:
                continue
            d = s16(A[0] - B[0])                     # angle swept from b (right) to a (left)
            if d <= 0:
                continue                             # back-facing (or edge-on)
            st["front"] += 1
            r = s16(B[0] - self.view)
            e = r + d
            if r >= 0 and e >= 65536 - 8192:
                r -= 65536
                e -= 65536
            lo, hi = max(r, -8192), min(e, 8192)
            if lo >= hi:
                continue
            c1 = self.col(T.screen_x(hi))
            c2 = self.col(T.screen_x(lo))
            if entry >= 0 and c2 >= xr:
                stopped = True                       # the rest is right of the window or behind
                st["arc_stops"] += 1
                st["arc_stops_wrapped"] += r < s16(B[0] - self.view)
            c1, c2 = max(c1, xl), min(c2, xr)
            if c1 >= c2:
                continue
            Bs = W.sectors[p.back] if p.kind == 1 else None
            if Bs is not None and (p.isseg == 2 or not p.isseg and p.back == sec_i):
                st["ranges_implicit"] += 1           # a cut, or a portal between alike sectors
                if self.fogseg and self.fogged(A, B, p):
                    if self.backdrop:                # fog: a wall at the fog distance, this sector's
                        self.fog_wall(f, c1, c2, W.sectors[sec_i], p, sec_i, sec_i)
                    continue
                if self.queued or depth + 1 < MAXDEPTH:
                    st["recursions"] += 1
                    self.enter(f, p.nbr, c1, c2, depth + 1, min(A[1], B[1]), p.rev)
                continue
            if Bs is not None and Bs[1] <= Bs[0]:
                Bs = None                            # a closed door is drawn as a wall
            # line distance and orientation
            ls, sg = T.logsin(A[0] - p.phi)
            if not sg:
                continue
            logc = max(s16(A[1] + ls), LOGC_MIN)
            logK0 = L80 - logc
            gamma = (self.view - p.phi) & 0xFFFF
            Ls1, s1 = T.logsin(gamma - T.psi[c1])
            BA1 = satadd(satadd(satadd(0x8000, logK0), Ls1), -T.lcpsi[c1])
            logcg, s2 = T.logcos(gamma)
            BA2 = satadd(satadd(satadd(0x8000, logK0), logcg), -L40)
            fceil = F[1]
            if Bs is not None and F[3] and Bs[3]:
                fceil = Bs[1]
            # wall shade from the depth at the middle column
            xm = (c1 + c2) >> 1
            lsm, sm = T.logsin(gamma - T.psi[xm])
            if sm:
                Bz = satadd(satadd(satadd(0x8000, logc), -lsm), T.lcpsi[xm])
                bucket = 0 if Bz < 0x8000 else (Bz - 0x8000) >> 7
            else:
                bucket = 255
            fh, ch = W.shue[sec_i]
            hw, hl = p.hue
            sw0 = self.shade(sec_i, F[2] + p.axis, bucket)
            sw, swl = sw0 | hw << HUESH, sw0 | hl << HUESH
            fa, ca = self.W.plight[sec_i]
            sc = (SKY if F[3] else self.pshade(sec_i, F[2], ca, CEIL_Z)) | ch << HUESH
            sf = self.pshade(sec_i, F[2], fa, FLOOR_Z) | fh << HUESH
            top = self.edge(fceil - self.eye, BA1, s1, BA2, s2, True)
            bot = self.edge(F[0] - self.eye, BA1, s1, BA2, s2, False)
            p1, p2 = p.tx if self.lines else (None, None)
            u0 = 0
            B0 = W.sectors[p.back] if p.kind == 1 else None
            sd0 = sw0 - LDARK if sw0 >= LDARK else sw0 + LDARK
            sd, sdl = sd0 | hw << HUESH, sd0 | hl << HUESH
            ctx = (F, B0, bucket, BA1, s1, BA2, s2, A, p, logc, c1, c2, u0)
            if Bs is None:
                st["ranges_wall"] += 1
                st["cols_wall"] += c2 - c1
                lw = self.part_lines(p1, ctx, MAXL)  # (a closed door: its upper part)
                tl = (lw, sd) if lw is not None else None
                self.draw_wall(f, c1, c2, top, bot, sc, sw, sf, tl, g)
                continue
            st["ranges_portal"] += 1
            st["cols_portal"] += c2 - c1
            btop = self.edge(Bs[1] - self.eye, BA1, s1, BA2, s2, True) if Bs[1] < fceil else None
            bbot = self.edge(Bs[0] - self.eye, BA1, s1, BA2, s2, False) if Bs[0] > F[0] else None
            if Bs[1] <= Bs[0]:                       # closed door: the back is never visible
                btop = ((48 + YBIAS) * 256, 0) if btop is None else btop
                bbot = (-(1 << 20), 0)
            lu = self.part_lines(p1, ctx, MAXL) if btop is not None and Bs[1] > Bs[0] else None
                                                     # (closed door: no upper part)
            lb = self.part_lines(p2, ctx, MAXL - len(lu[0]) if lu else MAXL) \
                if bbot is not None and Bs[1] > Bs[0] else None
            tl = (lu, lb, sd, sdl) if lu or lb else None
            first, last = self.draw_portal(f, c1, c2, top, bot, btop, bbot, sc, sw, sf, tl, swl, g)
            if (self.fogged(A, B, p, logc) if self.fogseg else logc > self.fog):
                if self.backdrop and first is not None:
                    self.fog_wall(f, c1, c2, Bs, p, sec_i)
                continue                             # fog: the far side is not entered
            if first is not None and (self.queued or depth + 1 < MAXDEPTH):
                st["recursions"] += 1
                self.enter(f, p.nbr, first, last + self.stride, depth + 1, min(A[1], B[1]), p.rev)


LZMIN = 4 * 2048                     # things nearer than 16 units are not drawn
XOFFMAX = 96 * 256                   # ... nor those centred more than 96 columns off-centre
XBIAS = 64                           # sprite columns are biased by 64 (unsigned 8.8)
NVIS = 14                            # at most this many things per frame
RUN_J, RUN_C = 0xB0, 0xF2            # a run's bytes: j0 + RUN_J, j1 + RUN_J, 2 colour + RUN_C
                                     # (things.asm's slot page offsets P_ROWS, P_BLK)
MOVR = 24                            # a mover's footprint: its sprite's half width, about
NXCELL = 3                           # ... listed in at most this many cells besides its own


def mover_cells(col, c, x, y):
    """The cells besides its own, c, whose chains also list a mover at (x, y), so that its
    clip window is the union of theirs, as a fixed thing's is (Relist in gb/game/combat.asm).
    From the collision bank (col.bin): the neighbours across the lines of c (portals,
    passable or not; walls have nbr $FF) that pass within about MOVR of the point. A line
    counts if the point is strictly inside its segment's bounding box grown by MOVR, and, for
    a sloped line, if cross(b - a, p - a) + MOVR |b - a| > 0, where MOVR |b - a| comes from
    the record's T: 8 T for a passable portal (T = 3 |b - a|), else T + T / 2 (T = 16 |b - a|).
    At most NXCELL, in record order, each cell once."""
    n, _, ptr = struct.unpack_from("<BBH", col, 4 * c)
    out = []
    for i in range(n):
        ax, ay, dx, dy, T, nbr, f = struct.unpack_from("<hhhhHBB", col, ptr - 0x4000 + 12 * i)
        if nbr == 0xFF or nbr in out:
            continue
        if any(not -MOVR < t < d + MOVR for t, d in ((x - ax if dx >= 0 else ax - x, abs(dx)),
                                                     (y - ay if dy >= 0 else ay - y, abs(dy)))):
            continue
        if not f & 0x18 and dx * (y - ay) - dy * (x - ax) + (8 * T if f & 1 else T + (T >> 1)) <= 0:
            continue
        out.append(nbr)
        if len(out) == NXCELL:
            break
    return out


class Things:
    """Things (gb/src/things.asm): projected when a cell listing them is first entered, clipped
    against the union of the windows of the cells they were seen through, drawn back to front
    over the rasterised frame."""
    def __init__(self, tables, path):
        T, rom = tables, open(path, "rb").read()
        self.T, self.rom = T, rom
        u16 = lambda a: rom[a - 0x4000] | rom[a - 0x4000 + 1] << 8
        self.n = 0
        self.things = []
        for i in range(128):
            a = 0x4400 + 16 * i
            x, y, fl = (s16(u16(a + k)) for k in (0, 2, 4))
            self.things.append([x, y, fl, rom[a + 6 - 0x4000], rom[a + 7 - 0x4000], rom[a + 8 - 0x4000]])
        self.lists = {}
        for c in range(0x200):
            p = u16(0x4000 + 2 * c)
            if p:
                self.lists[c] = list(rom[p - 0x4000 + 1:p - 0x4000 + 1 + rom[p - 0x4000]])
        p2 = os.path.join(os.path.dirname(path), "things2.bin")   # the second sprite bank's data
        d2 = open(p2, "rb").read() if os.path.exists(p2) else b""
        rom2 = rom[:0xE00] + d2 + rom[0xE00 + len(d2):]           # (from $4E00; see mkthings.py)
        self.sprites = []
        for s in range(64):
            a = 0x4C00 + 8 * s - 0x4000
            tw, th, lo = rom[a], rom[a + 1], rom[a + 2]
            if not tw:
                break
            to, ctab = s16(u16(0x4C00 + 8 * s + 3)), u16(0x4C00 + 8 * s + 5)
            b = rom2 if rom[a + 7] & 8 else rom
            cols = []
            for k in range(tw):
                p = (b[ctab - 0x4000 + 2 * k] | b[ctab - 0x4000 + 2 * k + 1] << 8) - 0x4000
                cols.append([(b[p + 1 + 3 * i] - RUN_J, b[p + 2 + 3 * i] - RUN_J,
                              (b[p + 3 + 3 * i] - RUN_C) // 2) for i in range(b[p])])
            self.sprites.append((tw, th, lo, to, cols, rom[a + 7]))

    gone = frozenset()                   # things picked up: never drawn
    moved = frozenset()                  # movers: drawn from their cells' chains, not the lists
    chains = {}                          # cell -> movers listed in it, in chain order: those
                                         # in it, and those within reach (mover_cells)

    def begin(self, R):
        self.R = R
        self.slot = {i: -1 for i in self.gone}   # thing -> slot index, or -1: not visible
        self.vis = []                    # slots: dict of projection results and clip windows

    def visit(self, f, c, xl, xr):
        for i in [i for i in self.lists.get(c, ()) if i not in self.moved] + self.chains.get(c, []):
            if i not in self.slot:
                self.slot[i] = self.project(i)
            k = self.slot[i]
            if k < 0:
                continue
            v = self.vis[k]
            for x in range(max(v["x0"], xl), min(v["x1"], xr)):
                t, b = f.clip[x & ~1 if self.R.half else x]
                if b >= t:
                    v["clip"][x] = [min(v["clip"][x][0], t), max(v["clip"][x][1], b)]

    def project(self, i):
        T, R = self.T, self.R
        x, y, fl, s, lr, facing = self.things[i]
        va = T.vertex_angle(R.px, R.py, x, y)
        if va is None:
            return -1
        theta, ld = va
        flip = 0
        if self.sprites[s][5] & 4:                   # DOOM's rotation: the side facing the viewer
            rot = ((theta + 0x9000 - (facing << 8)) & 0xFFFF) >> 13
            s += (0, 1, 2, 3, 4, 3, 2, 1)[rot]
            flip = rot > 4
        tw, th, lo, to, cols, _ = self.sprites[s]
        a = s16(theta - R.view)
        if a >= 0x4000 or a <= -0x4000:
            return -1
        lc = T.logcos(a)[0]
        lz = s16(ld + lc)
        if lz < LZMIN:
            return -1
        ls, sg = T.logsin(a)
        xoff = 0 if not sg else T.exp24(satadd(satadd(0x8000 + L40, ls), -lc))
        if xoff >= XOFFMAX:
            return -1
        xcb = (40 + XBIAS) * 256 - sg * xoff
        BKc = 0x8000 + L40 - lz                      # columns per unit
        hl_ = min(T.exp24(satadd(BKc, T.log[lo])), 0xFFFF)
        hr_ = min(T.exp24(satadd(BKc, T.log[2 * tw - lo])), 0xFFFF)
        x0 = min(max(((xcb - hl_ + 127) >> 8) - XBIAS, 0), NCOLS)
        x1 = min(max(((xcb + hr_ + 127) >> 8) - XBIAS, 0), NCOLS)
        if x0 >= x1 or len(self.vis) >= NVIS:
            return -1
        Bu = 0x8000 - L40 + lz                       # units per column
        ustep = min(T.exp24(Bu), 0xFFFF)
        d = (x0 + XBIAS) * 256 + 128 - xcb
        du = 0 if d == 0 else T.exp24(satadd(Bu, T.log[abs(d)] - 8 * 2048))
        u0 = s16(lo * 256 + (du if d > 0 else -du))
        BK = 0x8000 + L80 - lz                       # rows per unit
        h = fl + to - R.eye
        yo = 0 if h == 0 else T.exp24(satadd(BK, T.log[abs(h)]))
        Y0 = (48 + YBIAS) * 256 - (yo if h > 0 else -yo)
        K2 = min(T.exp24(BK + 2048), 0xFFFF)
        rows = [min(max((Y0 + j * K2) >> 8, 0), 255) for j in range(th + 1)]
        smax = T.shadetab[lr * 256 + min(lz >> 7, 255)]
        cmap = [(c * smax + 3) // 6 for c in range(4)]
        self.vis.append(dict(i=i, s=s, flip=flip, lz=lz, x0=x0, x1=x1, u0=u0, ustep=ustep, rows=rows, cmap=cmap,
                             clip={x: [0xFF, 0] for x in range(x0, x1)}))
        return len(self.vis) - 1

    def draw(self, img, attrs=None):
        """Overlay the visible things on a 160 x 96 colour image (lists of colour indices). attrs
        (Frame.attrs): a thing takes the tiles whose sample pixel it covers, its sprite's hue."""
        order = sorted(range(len(self.vis)), key=lambda k: (-self.vis[k]["lz"], k))
        for k in order:
            v = self.vis[k]
            tw, th, lo, to, cols, _ = self.sprites[v["s"]]
            u = v["u0"]
            for x in range(v["x0"], v["x1"]):
                uu, u = u, s16(u + v["ustep"])
                t, b = v["clip"][x]
                if b < t or uu < 0 or (uu >> 9) >= tw:
                    continue
                for j0, j1, c in cols[tw - 1 - (uu >> 9) if v["flip"] else uu >> 9]:
                    r0, r1 = max(v["rows"][j0], t), min(v["rows"][j1], b + 1)
                    for r in range(r0, r1):
                        img[r - YBIAS][2 * x] = img[r - YBIAS][2 * x + 1] = v["cmap"][c]
                    if attrs is not None and x & 3 == 2:
                        for k in range(NROWS // 8):
                            if r0 <= YBIAS + 8 * k + 4 < r1:
                                attrs[k][x >> 2] = self.sprites[v["s"]][5] >> 4 & 7


def colour_image(img):
    """Shade image (per render column) -> 160 x 96 colour indices, with the raster's dither."""
    out = []
    for y in range(NROWS):
        row = []
        for X in range(160):
            v = img[y][X // 2]
            v = None if v is None else v & 7
            row.append(None if v is None else (((v >> 1) + ((X + y) & 1)) if v & 1 else v >> 1))
        out.append(row)
    return out


def rgb_image(cimg, attrs, pal=None):
    """Colour indices and tile hues -> 160 x 96 rows of RGB triples (hues.PALETTES)."""
    import hues
    pal = pal or hues.PALETTES
    return [[(255, 0, 255) if v is None else pal[attrs[y >> 3][X >> 3]][v] for X, v in enumerate(row)]
            for y, row in enumerate(cimg)]


def write_colour_ppm(cimg, path):
    pal = [(16, 12, 8), (92, 66, 42), (168, 136, 96), (236, 214, 172)]
    with open(path, "wb") as fo:
        fo.write(b"P6\n160 96\n255\n")
        for row in cimg:
            fo.write(b"".join(bytes(pal[v] if v is not None else (255, 0, 255)) for v in row))


def write_ppm(img, path):
    pal = [(16, 12, 8), (92, 66, 42), (168, 136, 96), (236, 214, 172)]
    with open(path, "wb") as fo:
        fo.write(b"P6\n160 96\n255\n")
        for y in range(NROWS):
            for X in range(160):
                v = img[y][X // 2]
                if v is None:
                    fo.write(bytes((255, 0, 255)))
                    continue
                idx = ((v >> 1) + ((X + y) & 1)) if v & 1 else v >> 1
                fo.write(bytes(pal[idx]))


if __name__ == "__main__":
    import sys
    T = Tables(sys.argv[1])
    W = World(sys.argv[2])
    x, y, a = float(sys.argv[3]), float(sys.argv[4]), float(sys.argv[5])
    R = Renderer(T, W)
    if len(sys.argv) > 7:
        R.things = Things(T, sys.argv[7])
    f = R.render(round(x), round(y), round(a / 360 * 65536))
    cimg = f.cimage()
    if R.things is not None:
        R.things.draw(cimg)
    write_colour_ppm(cimg, sys.argv[6])
    print(R.stats)
