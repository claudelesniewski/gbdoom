"""Unit tests and cycle benchmarks for the renderer's SM83 routines.

Runs the routines of build/bench.gbc in the cycle-counting simulator (sm83.py), checks
their results against Python references and prints M-cycle costs.

usage: bench.py ROM SYM [frame.ppm ...]
  frame.ppm: views rendered by tools/refrender (80x96 shades, 160 px wide) used as
             realistic span lists for the strip rasteriser.
"""
import math
import random
import statistics
import sys

from sm83 import SM83, load_sym

YBIAS, NROWS, NCOLS = 64, 96, 80
LP0, NE, WPTR, WCLIP, WSTRIPS = 0xC1, 13, 0xCE00, 0xC000, 0xD000


def s16(v):
    return v - 0x10000 if v & 0x8000 else v


def summary(name, cyc, unit=""):
    cyc = sorted(cyc)
    print(f"  {name:<28} mean {statistics.mean(cyc):8.1f}  min {cyc[0]:6d}  "
          f"p90 {cyc[int(len(cyc) * .9)]:6d}  max {cyc[-1]:6d} {unit}")


# ---------------------------------------------------------------- vertex transform
def test_vertex(cpu, sym, n=3000):
    rnd = random.Random(1)
    sa, sl, errs_a, errs_l = [], [], [], []
    deg = 0
    for _ in range(n):
        px, py = rnd.randint(-768, 3808), rnd.randint(-4864, -2048)
        r = rnd.choice([4, 32, 256, 2048])
        vx, vy = px + rnd.randint(-r, r), py + rnd.randint(-r, r)
        for a, v in (("hPX", px), ("hPY", py), ("hVX", vx), ("hVY", vy)):
            cpu.wr16(sym[a], v & 0xFFFF)
        cyc = cpu.call("VertexAngle")
        if cpu.fc:
            deg += 1
            continue
        sa.append(cyc)
        th = cpu.rd16(sym["hVTheta"])
        ld = cpu.rd16(sym["hVLdist"])
        want = math.atan2(vy - py, vx - px) / (2 * math.pi) * 65536
        errs_a.append(abs(s16((th - round(want)) & 0xFFFF)))
        errs_l.append(abs(ld - math.log2(math.hypot(vx - px, vy - py)) * 2048))
        # view transform for a random view angle that keeps the vertex in the frustum
        view = (th + rnd.randint(-8000, 8000)) & 0xFFFF
        cpu.wr16(sym["hViewAngle"], view)
        cyc2 = cpu.call("VertexView")
        if cpu.fc:
            continue
        sl.append(cyc2)
        rel = math.atan2(vy - py, vx - px) - view / 65536 * 2 * math.pi
        sx = 40 - 40 * math.tan(rel)
        z = math.hypot(vx - px, vy - py) * math.cos(rel)
        got_sx = cpu.rd16(sym["hVSX"]) / 256
        got_lz = s16(cpu.rd16(sym["hVLZ"])) / 2048
        errs_l.append(abs(got_lz - math.log2(z)) * 2048)
        assert abs(got_sx - sx) < 0.05, (px, py, vx, vy, view, got_sx, sx)
    print(f"vertex: {n} cases, {deg} degenerate")
    print(f"  angle error max {max(errs_a)} BAM; log error max {max(errs_l):.1f}/2048")
    assert max(errs_a) <= 2 and max(errs_l) < 4
    summary("VertexAngle", sa)
    summary("VertexView", sl)
    return statistics.mean(sa), statistics.mean(sl)


# ---------------------------------------------------------------- span lists
def read_column(cpu, x):
    """Decode the span lists of column x into a list of 96 shades (top to bottom)."""
    bot, top = cpu.rd(WPTR + 2 * x), cpu.rd(WPTR + 2 * x + 1)
    pages = list(range(LP0, bot)) + list(range(top, LP0 + NE))
    col = [None] * NROWS
    end = YBIAS + NROWS
    for p in pages:                               # bottom to top
        row, sh = cpu.rd(p * 256 + 2 * x), cpu.rd(p * 256 + 2 * x + 1)
        for r in range(row, end):
            col[r - YBIAS] = sh
        end = row
    return col


def write_column(cpu, x, col):
    """Store a column of shades (top to bottom) as a top list."""
    runs = []
    for r, s in enumerate(col):
        if not runs or runs[-1][1] != s:
            runs.append((r + YBIAS, s))
    assert len(runs) <= NE, len(runs)
    p = LP0 + NE
    for row, s in runs:
        p -= 1
        cpu.wr(p * 256 + 2 * x, row)
        cpu.wr(p * 256 + 2 * x + 1, s)
    cpu.wr(WPTR + 2 * x, LP0)
    cpu.wr(WPTR + 2 * x + 1, p)
    return len(runs)


def test_drawwall(cpu, sym, frames=200):
    rnd = random.Random(2)
    percol = []
    for _ in range(frames):
        cpu.call("ClearColumns")
        want = [[None] * NROWS for _ in range(NCOLS)]
        x = 0
        while x < NCOLS:
            w = min(NCOLS - x, rnd.randint(1, 30))
            top = rnd.uniform(-60, 90) + YBIAS
            bot = top + rnd.uniform(-5, 150)
            ts, bs = rnd.uniform(-2, 2), rnd.uniform(-2, 2)
            if not (0 <= top + ts * w <= 255 and 0 <= bot + bs * w <= 255 and bot < 255):
                continue
            tf, tst = round(top * 256), round(ts * 256) & 0xFFFF
            bf, bst = round(bot * 256), round(bs * 256) & 0xFFFF
            sc, sw, sf = rnd.sample(range(7), 3)
            for a, v in (("hTopF", tf), ("hTopS", tst), ("hBotF", bf), ("hBotS", bst)):
                cpu.wr16(sym[a], v)
            for a, v in (("hX", x), ("hXEnd", x + w), ("hShadeC", sc), ("hShadeW", sw),
                         ("hShadeF", sf)):
                cpu.wr(sym[a], v)
            percol.append(cpu.call("DrawWall") / w)
            for c in range(x, x + w):
                t, b = YBIAS, YBIAS + NROWS - 1
                yc = min(max(tf >> 8, t), b + 1)
                yf = max(min(bf >> 8, b), t - 1)
                for r in range(t, b + 1):
                    want[c][r - YBIAS] = sf if r > yf else (sc if r < yc else sw)  # floor wins if inverted
                tf = (tf + tst) & 0xFFFF
                bf = (bf + bst) & 0xFFFF
            x += w
        for c in range(NCOLS):
            assert read_column(cpu, c) == want[c], c
    print(f"DrawWall: {frames} frames of random walls, span lists correct")
    summary("per column (incl. setup)", [round(v) for v in percol])
    return statistics.mean(percol)


def edge_pair(rnd, w, h_hi, h_lo):
    """8.8 (biased) top and bottom edge rows of heights h_hi > h_lo over w columns."""
    iz0, iz1 = rnd.uniform(0.002, 0.03), rnd.uniform(0.002, 0.03)
    def rows(h):
        return [48 - h * 80 * iz + YBIAS for iz in (iz0, iz1)]
    (t0, t1), (b0, b1) = rows(h_hi), rows(h_lo)
    tf, bf = round(t0 * 256 + 255), round(b0 * 256)
    ts, bs = round((t1 - t0) * 256 / w), round((b1 - b0) * 256 / w)
    return tf, ts & 0xFFFF, bf, bs & 0xFFFF


def edges_ok(f, s, w):
    return all(0 <= f + i * (s - (0x10000 if s & 0x8000 else 0)) < 0xFF00 for i in range(w + 1))


def test_portal(cpu, sym, frames=150):
    rnd = random.Random(4)
    stats = {0: [], 1: [], 2: [], 3: []}
    names = ["DrawPortal", "DrawPortalU", "DrawPortalL", "DrawPortalUL"]
    nfr = 0
    while nfr < frames:
        cpu.call("ClearColumns")
        clip = [(YBIAS, YBIAS + NROWS - 1)] * NCOLS
        paint = [[None] * NROWS for _ in range(NCOLS)]
        def put(c, r0, r1, sh):
            for r in range(r0, r1 + 1):
                paint[c][r - YBIAS] = sh
        ops = 0
        for layer in range(2):
            x = rnd.randint(0, 20)
            while x < NCOLS:
                w = min(NCOLS - x, rnd.randint(1, 30))
                eye = 41
                hf, hc = rnd.randint(-40, 40), rnd.randint(60, 200)
                bf, bc = rnd.randint(-40, 100), rnd.randint(40, 240)
                if bc <= bf:
                    continue
                tf, tst, bf8, bst = edge_pair(rnd, w, hc - eye, hf - eye)
                btf, btst, bbf, bbst = edge_pair(rnd, w, bc - eye, bf - eye)
                if not all(edges_ok(f, s, w) for f, s in ((tf, tst), (bf8, bst), (btf, btst), (bbf, bbst))):
                    continue
                up, lo = bc < hc, bf > hf
                v = up + 2 * lo
                sc, sw, sf = rnd.randrange(7), rnd.randrange(7), rnd.randrange(7)
                for a, val in (("hTopF", tf), ("hTopS", tst), ("hBotF", bf8), ("hBotS", bst),
                               ("hBTopF", btf), ("hBTopS", btst), ("hBBotF", bbf), ("hBBotS", bbst)):
                    cpu.wr16(sym[a], val)
                for a, val in (("hX", x), ("hXEnd", x + w), ("hShadeC", sc), ("hShadeW", sw), ("hShadeF", sf)):
                    cpu.wr(sym[a], val)
                stats[v].append(cpu.call(names[v]) / w)
                first = last = None
                T, B, BT, BB = tf, bf8, btf, bbf
                for c in range(x, x + w):
                    t, b = clip[c]
                    if b >= t:
                        yc = min(max(T >> 8, t), b + 1)
                        yf = max(min(B >> 8, b), t - 1)
                        put(c, t, yc - 1, sc)
                        put(c, yf + 1, b, sf)
                        nt, nb = yc, yf
                        if up:
                            ybc = min(max(BT >> 8, nt), nb + 1)
                            if ybc != nt:
                                put(c, nt, ybc - 1, sw)
                                nt = ybc
                        if lo:
                            ybf = max(min(BB >> 8, nb), nt - 1)
                            if ybf != nb:
                                put(c, ybf + 1, nb, sw)
                                nb = ybf
                        clip[c] = (nt, nb)
                        if nt <= nb:
                            first = c if first is None else first
                            last = c
                    T, B = (T + tst) & 0xFFFF, (B + bst) & 0xFFFF
                    BT, BB = (BT + btst) & 0xFFFF, (BB + bbst) & 0xFFFF
                gf, gl = cpu.rd(sym["hFirst"]), cpu.rd(sym["hLast"])
                assert (gf == 0xFF and first is None) or (gf == 2 * first and gl == 2 * last), (gf, gl, first, last)
                x += w + rnd.randint(0, 10)
                ops += 1
        for c in range(NCOLS):
            t, b = cpu.rd(WCLIP + 2 * c), cpu.rd(WCLIP + 2 * c + 1)
            assert (b < t and clip[c][1] < clip[c][0]) or (t, b) == clip[c], (c, t, b, clip[c])
        # close everything with a flat wall and compare the painted image
        for a, val in (("hTopF", (YBIAS + 40) * 256), ("hTopS", 0), ("hBotF", (YBIAS + 60) * 256), ("hBotS", 0)):
            cpu.wr16(sym[a], val)
        for a, val in (("hX", 0), ("hXEnd", NCOLS), ("hShadeC", 1), ("hShadeW", 2), ("hShadeF", 3)):
            cpu.wr(sym[a], val)
        cpu.call("DrawWall")
        for c in range(NCOLS):
            t, b = clip[c]
            if b >= t:
                yc, yf = min(max(YBIAS + 40, t), b + 1), max(min(YBIAS + 60, b), t - 1)
                for r in range(t, b + 1):
                    paint[c][r - YBIAS] = 3 if r > yf else (1 if r < yc else 2)
            assert read_column(cpu, c) == paint[c], c
        nfr += 1
    print(f"DrawPortal: {frames} frames of 2 random portal layers + wall, lists/windows correct")
    for v in range(4):
        summary(names[v] + " per column", [round(c) for c in stats[v]])
    return {names[v]: statistics.mean(stats[v]) for v in range(4)}


# ---------------------------------------------------------------- raster
def expected_strip(img, s):
    out = bytearray(NROWS * 2)
    for r in range(NROWS):
        p0 = p1 = 0
        for px in range(8):
            v = img[r][s * 4 + px // 2]
            lo, hi = v // 2, (v + 1) // 2
            c = lo if v % 2 == 0 else (hi if (px + r) & 1 else lo)
            p0 |= (c & 1) << (7 - px)
            p1 |= (c >> 1) << (7 - px)
        out[r * 2], out[r * 2 + 1] = p0, p1
    return bytes(out)


def read_ppm(path):
    data = open(path, "rb").read()
    parts = data.split(b"\n", 3)
    w, h = map(int, parts[1].split())
    px = parts[3]
    pal = {(16, 12, 8): 0, (92, 66, 42): 1, (168, 136, 96): 2, (236, 214, 172): 3}
    img = []
    for y in range(h):
        row = []
        for x in range(0, w, 2):
            a = pal.get(tuple(px[(y * w + x) * 3:(y * w + x) * 3 + 3]), 0)
            b = pal.get(tuple(px[(y * w + x + 1) * 3:(y * w + x + 1) * 3 + 3]), 0)
            row.append(2 * a if a == b else 2 * min(a, b) + 1)
        img.append(row)
    return img


def test_raster(cpu, sym, imgs):
    res = []
    for name, img in imgs:
        trans = sum(write_column(cpu, x, [img[r][x] for r in range(NROWS)]) for x in range(NCOLS))
        cyc = cpu.call("RasterFrame")
        for s in range(NCOLS // 4):
            got = cpu.read_block(WSTRIPS + s * 192, 192)
            assert got == expected_strip(img, s), (name, s)
        res.append((name, trans, cyc))
        print(f"  {name:<28} spans {trans:5d}  cycles {cyc:7d}  ({cyc / trans:.1f}/span)")
    return res


def main():
    rom = open(sys.argv[1], "rb").read()
    sym = load_sym(sys.argv[2])
    cpu = SM83(rom, sym)
    cpu.sp = 0xD000
    va, vv = test_vertex(cpu, sym)
    dw = test_drawwall(cpu, sym)
    dp = test_portal(cpu, sym)
    imgs = []
    rnd = random.Random(3)
    flat = [[rnd.choice([0, 6]) for _ in range(NCOLS)]] * NROWS
    imgs.append(("flat rows (3 spans/col)", [[2] * NCOLS] * 32 + [[4] * NCOLS] * 32 + [[6] * NCOLS] * 32))
    for p in sys.argv[3:]:
        imgs.append((p.split("/")[-1], read_ppm(p)))
    print("raster: tile data correct for every strip")
    test_raster(cpu, sym, imgs)


if __name__ == "__main__":
    main()
