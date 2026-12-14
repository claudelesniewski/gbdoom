"""Frame cost by pose: render a grid of E1M1 positions x 8 facings on build/rtest.gbc in the
cycle-counting simulator (RenderView + RasterFrame + DrawThings, doors open, things in place)
and write one CSV row per pose. Only positions where the player can stand are surveyed: the
cell is tall enough, and the game's collision test (TryMove, with col.bin from the THINGS.BIN
folder, doors open) accepts the point.
usage: posesurvey.py ROM SYM TABLES CELLS THINGS.BIN OUT.csv [STEP] [FOG] [WORKERS]
Environment GBHALF=1: 40-column mode."""
import csv
import multiprocessing as mp
import os
import struct
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
from sm83 import SM83, load_sym          # noqa: E402
from gbrender import Tables, World       # noqa: E402
from mkmap import ram_init, set_lights               # noqa: E402

ANGLES = 8
RADIUS = 16                                   # the player's collision radius (game.asm)
G = {}


def standable(col, cell, x, y):
    """TryMove's test for a move to (x, y) from cell, doors open (tools/gbgame/movecheck.py):
    follow crossed portals (the one whose extent holds the point, else the first), then
    reject points beyond a blocking line or within RADIUS of one."""
    def recs(c):
        n, _, ptr = struct.unpack_from("<BBH", col, 4 * c)
        return [struct.unpack_from("<hhhhHBB", col, ptr - 0x4000 + 12 * i) for i in range(n)]

    def within(ax, ay, dx, dy):
        t, d = (x - ax, dx) if abs(dx) >= abs(dy) else (y - ay, dy)
        if d < 0:
            t, d = -t, -d
        return 0 <= t <= d

    for _ in range(8):
        rs = recs(cell)
        crossed = [(ax, ay, dx, dy, nbr) for ax, ay, dx, dy, T, nbr, f in rs
                   if f & 1 and dx * (y - ay) - dy * (x - ax) > 0]
        if crossed:
            cell = next((n for ax, ay, dx, dy, n in crossed if within(ax, ay, dx, dy)), crossed[0][4])
            continue
        for ax, ay, dx, dy, T, nbr, f in rs:
            if f & 1:
                continue
            cross = dx * (y - ay) - dy * (x - ax)
            if cross > 0:
                return False
            if cross + T > 0:
                if not f & 0x18:
                    return False
                t, d = (y - ay, dy) if f & 8 else (x - ax, dx)
                if d < 0:
                    t, d = -t, -d
                if -RADIUS < t < d + RADIUS:
                    return False
        return True
    return False


def init(args):
    rom, symf, tables, cells, fog = args
    T, W = Tables(tables), World(cells)
    sym = load_sym(symf)
    cpu = SM83(open(rom, "rb").read(), sym)
    for a, v in ram_init(W, World(cells, doors=False)).items():
        cpu.wr16(a, v & 0xFFFF)
    set_lights(cpu, T, W)
    cpu.call("ThingsInit")
    G.update(cpu=cpu, sym=sym, W=W, fog=(T.log[fog] if fog else 0x7FFF))


def forget_position(cpu, x):
    """Make RenderView see a new position (wVPos, $DFF8 in WRAMX bank 2, != hPX), so its vertex
    cache starts cold: each pose costs what a frame after a move costs, not a turn in place."""
    cpu.wram[2][0xFF8] = ~x & 0xFF


def measure(pose):
    x, y, a = pose
    cpu, sym, W = G["cpu"], G["sym"], G["W"]
    cell = W.locate(x, y)
    ang = (a * 65536 // ANGLES) & 0xFFFF
    cpu.sp = 0xD000
    cpu.wram_bank = 1
    cpu.wr16(sym["hPX"], x & 0xFFFF)
    cpu.wr16(sym["hPY"], y & 0xFFFF)
    forget_position(cpu, x)
    cpu.wr16(sym["hViewAngle"], ang)
    cpu.wr(sym["hCell"], cell)
    cpu.wr16(sym["hFog"], G["fog"] ^ 0x8000)
    cpu.wr(sym["hHalf"], int(os.environ.get("GBHALF") == "1"))
    rv = cpu.call("RenderView", max_cycles=4_000_000)
    ra = cpu.call("RasterFrame", max_cycles=4_000_000)
    cpu.wr(sym["hStripHi"], 0xD0)
    cpu.wram_bank = 1
    th = cpu.call("DrawThings", max_cycles=4_000_000)
    return (x, y, a, cell, rv, ra, th)


def main():
    rom, symf, tables, cells, things, out = sys.argv[1:7]
    step = int(sys.argv[7]) if len(sys.argv) > 7 else 64
    fog = int(sys.argv[8]) if len(sys.argv) > 8 else 0
    workers = int(sys.argv[9]) if len(sys.argv) > 9 else os.cpu_count()
    W = World(cells)
    col = open(os.path.join(os.path.dirname(things), "col.bin"), "rb").read()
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
            if not standable(col, c, gx, gy):     # in a wall or within RADIUS of one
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
