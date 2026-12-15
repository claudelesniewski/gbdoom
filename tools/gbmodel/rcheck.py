"""Run RenderView of build/rtest.gbc in the simulator and compare its span lists with the model.
usage: rcheck.py ROM SYM TABLES CELLS SAMPLES.csv N [FOG [DOORS]]
FOG: fog distance in map units (0: off). DOORS "random": each view sets every door to a random
height between closed and open, every moving floor to a random height in its range and every
light effect to a random light, else doors are open, the floors where they start and the lights
at their max. Environment GBHALF=1: 40-column mode. GBTURN=1: each view is first rendered at another
angle from the same point (0x2345 BAM away, or GBTURNBY, hex), so the compared render reuses the
vertex cache (turning in place)."""
import csv
import random
import os
import statistics
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
from sm83 import SM83, load_sym          # noqa: E402
from gbrender import Tables, World, Renderer, NE, NCOLS, YBIAS   # noqa: E402
from mkmap import door_slots, movers, ram_init, set_lights           # noqa: E402

LP0, WPTR, WCLIP = 0xB3, 0xCE00, 0xB200
MKN, MKOFS = LP0, 0xA0                   # line marks (gb/src/texture.inc)


def lists(cpu, x):
    bot, top = cpu.rd(WPTR + 2 * x), cpu.rd(WPTR + 2 * x + 1)
    b = [[cpu.rd(p * 256 + 2 * x), cpu.rd(p * 256 + 2 * x + 1)] for p in range(LP0, bot)]
    t = [[cpu.rd(p * 256 + 2 * x), cpu.rd(p * 256 + 2 * x + 1)] for p in range(LP0 + NE - 1, top - 1, -1)]
    return t, b


def marks(cpu, col):
    """Column col's line marks (gb/src/texture.inc): rows, in order."""
    n = cpu.rd(MKN * 256 + MKOFS + col) - MKN - 1
    return [cpu.rd((MKN + 1 + j) * 256 + MKOFS + col) // 2 + YBIAS for j in range(n)]


GCN, GRUNS = 0xCD, 0x200               # grid runs (gb/src/layout.inc): counts, and in WRAMX bank 7


def runs(cpu, col):
    """Column col's grid runs (gb/src/grid.asm): (first row, rows), in order."""
    n = (cpu.rd(GCN * 256 + MKOFS + col) & 15) // 2
    w = cpu.wram[7]
    return [(w[GRUNS + 16 * col + 2 * j] // 2 + YBIAS, w[GRUNS + 16 * col + 2 * j + 1]) for j in range(n)]


def main():
    rom = open(sys.argv[1], "rb").read()
    sym = load_sym(sys.argv[2])
    T, W = Tables(sys.argv[3]), World(sys.argv[4])
    R = Renderer(T, W)
    fog = T.log[int(sys.argv[7])] if len(sys.argv) > 7 and int(sys.argv[7]) else 0x7FFF
    rand_doors = len(sys.argv) > 8 and sys.argv[8] == "random"
    doors = door_slots(World(sys.argv[4], doors=False))
    door_open = [W.sectors[s][1] for s in doors]
    mv = movers(W)
    ram = ram_init(W, World(sys.argv[4], doors=False))
    rng = random.Random(1)
    R.fog = fog
    R.half = os.environ.get("GBHALF") == "1"
    rows = list(csv.DictReader(open(sys.argv[5])))[:int(sys.argv[6])]
    cpu = SM83(rom, sym)
    cyc, bad = [], 0
    for i, r in enumerate(rows):
        x, y = round(float(r["x"])), round(float(r["y"]))
        ang = round(float(r["ang"]) / 360 * 65536) & 0xFFFF
        cell = W.locate(x, y)
        if cell < 0:
            continue
        cpu.sp = 0xD000
        cpu.wram_bank = 1
        cpu.wr16(sym["hPX"], x & 0xFFFF)
        cpu.wr16(sym["hPY"], y & 0xFFFF)
        cpu.wr16(sym["hViewAngle"], ang)
        cpu.wr(sym["hCell"], cell)
        cpu.wr16(sym["hFog"], fog ^ 0x8000)
        cpu.wr(sym["hHalf"], int(R.half))
        for k, s in enumerate(doors):
            h = door_open[k]
            if rand_doors:
                h = rng.choice((W.sectors[s][0], W.sectors[s][0] + 1, rng.randint(W.sectors[s][0], h), h))
            W.sectors[s][1] = h
            cpu.wr16(0xCEA0 + 2 * k, h & 0xFFFF)
        for s, slot1, kind, low, high, start in mv:
            h = start
            if rand_doors:
                h = rng.choice((low, high, rng.randint(low, high), rng.randint(low, high)))
            W.sectors[s][0] = h
            cpu.wr16(0xCEA0 + 2 * (slot1 - 1), ram[0xCEA0 + 2 * (slot1 - 1)] & 0xFFFF)
            cpu.wr16(0xCEA0 + 2 * slot1, h & 0xFFFF)
        R.ldim = set_lights(cpu, T, W, rng if rand_doors else None)
        f = R.render(x, y, ang, cell)
        try:
            if os.environ.get("GBTURN") == "1":
                cpu.wr16(sym["hViewAngle"], (ang + int(os.environ.get("GBTURNBY", "0x2345"), 16)) & 0xFFFF)
                cpu.call("RenderView", max_cycles=3_000_000)
                cpu.sp = 0xD000
                cpu.wram_bank = 1
                cpu.wr16(sym["hViewAngle"], ang)
            c = cpu.call("RenderView", max_cycles=3_000_000)
        except RuntimeError as e:
            print(f"view {i} ({x},{y},{ang}): {e}")
            bad += 1
            continue
        cyc.append(c)
        diff = [col for col in range(NCOLS) if lists(cpu, col) != (f.top[col], f.bot[col])
                or marks(cpu, col) != f.marks[col] or runs(cpu, col) != f.runs[col]]
        if diff:
            bad += 1
            if bad <= 5:
                col = diff[0]
                print(f"view {i} ({x},{y},{ang}) cell {cell}: {len(diff)} columns differ, e.g. {col}:")
                print("   gb   ", lists(cpu, col))
                print("   model", (f.top[col], f.bot[col]))
                print("   marks", marks(cpu, col), f.marks[col])
                print("   runs ", runs(cpu, col), f.runs[col])
    n = len(cyc)
    print(f"{len(rows)} views, {bad} differ")
    if cyc:
        cyc.sort()
        print(f"RenderView M-cycles: mean {statistics.mean(cyc):.0f} p50 {cyc[n // 2]} "
              f"p90 {cyc[int(n * .9)]} max {cyc[-1]}  (= {2097152 / statistics.mean(cyc):.1f} fps traversal only)")


main()
