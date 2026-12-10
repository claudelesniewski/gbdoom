"""Frame cost by pose: render a grid of E1M1 positions x 8 facings on build/rtest.gbc in the
cycle-counting simulator (RenderView + RasterFrame + DrawThings, doors open, things in place)
and write one CSV row per pose.
usage: posesurvey.py ROM SYM TABLES CELLS THINGS.BIN OUT.csv [STEP] [FOG] [WORKERS]"""
import csv
import multiprocessing as mp
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
from sm83 import SM83, load_sym          # noqa: E402
from gbrender import Tables, World       # noqa: E402
from mkmap import door_slots             # noqa: E402

ANGLES = 8
G = {}


def init(args):
    rom, symf, tables, cells, fog = args
    T, W = Tables(tables), World(cells)
    sym = load_sym(symf)
    cpu = SM83(open(rom, "rb").read(), sym)
    for k, s in enumerate(door_slots(World(cells, doors=False))):
        cpu.wr16(0xCEA0 + 2 * k, W.sectors[s][1] & 0xFFFF)
    cpu.call("ThingsInit")
    G.update(cpu=cpu, sym=sym, W=W, fog=(T.log[fog] if fog else 0x7FFF))


def measure(pose):
    x, y, a = pose
    cpu, sym, W = G["cpu"], G["sym"], G["W"]
    cell = W.locate(x, y)
    ang = (a * 65536 // ANGLES) & 0xFFFF
    cpu.sp = 0xD000
    cpu.wram_bank = 1
    cpu.wr16(sym["hPX"], x & 0xFFFF)
    cpu.wr16(sym["hPY"], y & 0xFFFF)
    cpu.wr16(sym["hViewAngle"], ang)
    cpu.wr(sym["hCell"], cell)
    cpu.wr16(sym["hFog"], G["fog"] ^ 0x8000)
    rv = cpu.call("RenderView", max_cycles=4_000_000)
    ra = cpu.call("RasterFrame", max_cycles=4_000_000)
    cpu.wr(sym["hStripHi"], 0xD0)
    cpu.wram_bank = 1
    th = cpu.call("DrawThings", max_cycles=4_000_000)
    return (x, y, a, cell, rv, ra, th)


def main():
    rom, symf, tables, cells, _things, out = sys.argv[1:7]
    step = int(sys.argv[7]) if len(sys.argv) > 7 else 64
    fog = int(sys.argv[8]) if len(sys.argv) > 8 else 0
    workers = int(sys.argv[9]) if len(sys.argv) > 9 else os.cpu_count()
    W = World(cells)
    xs = [W.vx[i] for i in range(len(W.vx))]
    ys = [W.vy[i] for i in range(len(W.vy))]
    poses = []
    for gy in range((min(ys) // step) * step + step // 2, max(ys), step):
        for gx in range((min(xs) // step) * step + step // 2, max(xs), step):
            c = W.locate(gx, gy)
            if c < 0:
                continue
            fl, ce = W.sectors[W.cells[c][0]][:2]
            if ce - fl < 56:                      # player does not fit
                continue
            poses += [(gx, gy, a) for a in range(ANGLES)]
    print(f"{len(poses) // ANGLES} positions x {ANGLES} facings", flush=True)
    with mp.Pool(workers, init, ((rom, symf, tables, cells, fog),)) as pool, open(out, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["x", "y", "facing", "cell", "renderview", "raster", "things"])
        for k, r in enumerate(pool.imap(measure, poses, chunksize=8)):
            w.writerow(r)
            if k % 500 == 0:
                print(k, flush=True)


if __name__ == "__main__":
    main()
