"""Render views with things on build/rtest.gbc in the simulator (RenderView, RasterFrame,
DrawThings) and compare the 2bpp strips pixel for pixel with the model.
usage: tcheck.py ROM SYM TABLES CELLS THINGS.BIN SAMPLES.csv N [near]
"near": instead of the samples' views, look at each thing from 60-400 units away.
Environment GBHALF=1: 40-column mode. GBMOVE=1: in each view, move some things near the
viewer up to 128 units, so they are drawn from the chains of movers of their new cells and
of the cells they reach (gbrender.mover_cells). GBDROP=1 (with GBMOVE=1): copy them into the
spare slots of dropped items instead, listed through the nodes $E0 + d + 10 k. Each view also sets the moving floors
(lifts) to random heights in their ranges and the light effects to random lights."""
import csv
import math
import os
import random
import statistics
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
from sm83 import SM83, load_sym                                    # noqa: E402
from gbrender import Tables, World, Renderer, Things, mover_cells  # noqa: E402
from mkmap import movers, ram_init, set_lights                                 # noqa: E402

STRIPS = 0xD000
FIRSTDROP, FIRSTMISS = 115, 125                  # build/map/things.inc


def strips_image(cpu):
    img = [[0] * 160 for _ in range(96)]
    for q in range(20):
        base = STRIPS + 192 * q
        for r in range(96):
            p0, p1 = cpu.rd(base + 2 * r), cpu.rd(base + 2 * r + 1)
            for px in range(8):
                img[r][8 * q + px] = ((p0 >> (7 - px)) & 1) | (((p1 >> (7 - px)) & 1) << 1)
    return img


def move_things(cpu, sym, th, W, col, orig, rng, vx, vy):
    """Put the things back, then move up to 8 near (vx, vy) to random places nearby, in the
    model and in the GB's RAM (wThings, wMovHead, wMovNext, wMovers, wNMov). Each is linked
    into its cell's chain and those of the cells it reaches (mover_cells), as Relist does."""
    drop = os.environ.get("GBDROP") == "1"
    for i, (x, y) in enumerate(orig):
        th.things[i][0], th.things[i][1] = x, y
    near = [i for i, (x, y) in enumerate(orig) if (x or y) and abs(x - vx) + abs(y - vy) < 700]
    rng.shuffle(near)
    moved, chains, nodes, copies = [], {}, {}, []
    for i in near[:8]:
        x, y = orig[i]
        nx, ny = x + rng.randint(-128, 128), y + rng.randint(-128, 128)
        c = W.locate(nx, ny)
        if c < 0:
            continue
        m = len(moved)
        if drop:                                         # a copy in drop slot m
            if m == FIRSTMISS - FIRSTDROP:
                break
            src, i = i, FIRSTDROP + m
            th.things[i] = list(th.things[src])
            copies.append((src, i))
        th.things[i][0], th.things[i][1] = nx, ny
        moved.append(i)
        for k, cc in enumerate([c] + mover_cells(col, c, nx, ny)):
            chains.setdefault(cc, []).insert(0, i)       # linked in at the head
            nodes.setdefault(cc, []).insert(0, i if k == 0 else
                                            (0xE0 + m + 10 * (k - 1) if drop else 0x80 + m + 32 * (k - 1)))
    th.moved, th.chains = frozenset(moved), chains
    bank = cpu.wram_bank
    cpu.wram_bank = 4
    for src, i in copies:
        for k in range(16):
            cpu.wr(0xD000 + 16 * i + k, cpu.rd(0xD000 + 16 * src + k))
    for i, (x, y) in enumerate(orig):
        cpu.wr16(0xD000 + 16 * i, th.things[i][0] & 0xFFFF)
        cpu.wr16(0xD002 + 16 * i, th.things[i][1] & 0xFFFF)
    for c in range(256):
        cpu.wr(0xD800 + c, 0xFF)
    for c, ids in nodes.items():
        cpu.wr(0xD800 + c, ids[0])
        for a, b in zip(ids, ids[1:] + [0xFF]):
            cpu.wr(0xD900 + a, b)
    cpu.wram_bank = bank
    cpu.wr(0xB1EC, 1 if drop else 0)                     # wDrops
    if drop:
        moved = []
    cpu.wr(0xB1C6, len(moved))
    for k, i in enumerate(moved):
        cpu.wr(0xB1C7 + k, i)


def near_views(R, W, n, seed=2):
    """n views of things from 60-400 units away, roughly facing them."""
    rng = random.Random(seed)
    views = []
    while len(views) < n:
        x, y, *_ = R.things.things[rng.randrange(len([t for t in R.things.things if t[0] or t[1]]))]
        d, a = rng.uniform(60, 400), rng.uniform(0, 2 * math.pi)
        vx, vy = round(x - d * math.cos(a)), round(y - d * math.sin(a))
        ang = round((a + rng.uniform(-0.6, 0.6)) / (2 * math.pi) * 65536) & 0xFFFF
        if W.locate(vx, vy) >= 0:
            views.append((vx, vy, ang))
    return views


def sample_views(path, n):
    """The first n views (x, y, 16-bit angle) of a samples CSV."""
    return [(round(float(r["x"])), round(float(r["y"])), round(float(r["ang"]) / 360 * 65536) & 0xFFFF)
            for r in list(csv.DictReader(open(path)))[:n]]


def setup_cpu(rom, sym, cells, W, T):
    """The simulator with all doors open, the moving floors where they start, and ThingsInit
    done."""
    cpu = SM83(rom, sym)
    for a, v in ram_init(W, World(cells, doors=False)).items():
        cpu.wr16(a, v & 0xFFFF)
    set_lights(cpu, T, W)
    cpu.call("ThingsInit")
    cpu.wram_bank = 1
    return cpu


def random_floors(cpu, W, rng, mv):
    """Every moving floor (mv: mkmap.movers) at a random height in its range, in the model and
    in wDoorC."""
    for s, slot1, kind, low, high, start in mv:
        h = rng.choice((low, high, rng.randint(low, high), rng.randint(low, high)))
        W.sectors[s][0] = h
        cpu.wr16(0xCEA0 + 2 * slot1, h & 0xFFFF)


def set_view(cpu, sym, x, y, ang, cell, half):
    cpu.sp = 0xD000
    cpu.wram_bank = 1
    cpu.wr16(sym["hPX"], x & 0xFFFF)
    cpu.wr16(sym["hPY"], y & 0xFFFF)
    cpu.wr16(sym["hViewAngle"], ang)
    cpu.wr(sym["hCell"], cell)
    cpu.wr16(sym["hFog"], 0x7FFF ^ 0x8000)
    cpu.wr(sym["hHalf"], int(half))


def run_view(cpu, sym):
    """RenderView, RasterFrame and DrawThings into the strips; their M-cycles."""
    a = cpu.call("RenderView", max_cycles=4_000_000)
    b = cpu.call("RasterFrame", max_cycles=4_000_000)
    cpu.wr(sym["hStripHi"], STRIPS >> 8)
    cpu.wram_bank = 1
    c = cpu.call("DrawThings", max_cycles=4_000_000)
    return a, b, c


WATTR = 0xAF00                       # gb/src/layout.inc wAttr: the tile palettes


def main():
    rom = open(sys.argv[1], "rb").read()
    sym = load_sym(sys.argv[2])
    T, W = Tables(sys.argv[3]), World(sys.argv[4])
    R = Renderer(T, W)
    R.things = Things(T, sys.argv[5])
    R.half = os.environ.get("GBHALF") == "1"
    if len(sys.argv) > 8 and sys.argv[8] == "near":
        views = near_views(R, W, int(sys.argv[7]))
    else:
        views = sample_views(sys.argv[6], int(sys.argv[7]))
    cpu = setup_cpu(rom, sym, sys.argv[4], W, T)
    bad, cyc, nvis = 0, [], []
    orig = [t[:2] for t in R.things.things]
    col = open(os.path.join(os.path.dirname(sys.argv[5]), "col.bin"), "rb").read()
    rng_m, rng_f, mv = random.Random(5), random.Random(7), movers(W)
    for i, (x, y, ang) in enumerate(views):
        cell = W.locate(x, y)
        if cell < 0:
            continue
        random_floors(cpu, W, rng_f, mv)
        R.ldim = set_lights(cpu, T, W, rng_f)
        set_view(cpu, sym, x, y, ang, cell, R.half)
        if os.environ.get("GBMOVE") == "1":
            move_things(cpu, sym, R.things, W, col, orig, rng_m, x, y)
        f = R.render(x, y, ang, cell)
        cimg = f.cimage(R.half)
        attrs = f.attrs(R.half)
        R.things.draw(cimg, attrs)
        c = run_view(cpu, sym)[2]
        cyc.append(c)
        nvis.append(len(R.things.vis))
        got = strips_image(cpu)
        diff = [(yy, xx) for yy in range(96) for xx in range(160) if got[yy][xx] != cimg[yy][xx]]
        gat = [[cpu.rd(WATTR + 12 * tt + k) for tt in range(20)] for k in range(12)]
        diff += [("attr", k, tt) for k in range(12) for tt in range(20) if gat[k][tt] != attrs[k][tt]]
        if diff:
            bad += 1
            if bad <= 5:
                print(f"view {i} ({x},{y},{ang}): {len(diff)} pixels differ, first {diff[:4]}; "
                      f"model vis {[(v['i'], v['x0'], v['x1']) for v in R.things.vis]}, "
                      f"gb nvis {cpu.rd(0xB180)}")
    print(f"{len(views)} views, {bad} differ; things per view mean {statistics.mean(nvis):.1f} max {max(nvis)}")
    print(f"DrawThings M-cycles: mean {statistics.mean(cyc):.0f} max {max(cyc)}")


if __name__ == "__main__":
    main()
