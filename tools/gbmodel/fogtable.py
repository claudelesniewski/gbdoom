"""Fog budget: RenderView cost by (cell, facing, fog level), for the game's per-(cell, octant)
fog table. Samples standable points in each cell (posesurvey.standable, doors open) at 16
facings and renders each at fog levels off, 1536, 1024, 768, 512, 384 and 384 in 40-column
mode (game.asm FogTab) on build/rtest.gbc in the cycle-counting simulator, stopping at the
first level under FLOOR.
  measure: fogtable.py measure ROM SYM TABLES CELLS THINGS.BIN OUT.csv [STEP] [WORKERS]
  extend:  fogtable.py extend ROM SYM TABLES CELLS IN.csv OUT.csv [WORKERS]
           (measure the levels IN.csv lacks, for the rows that reached its last level)
  table:   fogtable.py table CELLS OUT.csv BUDGET OUT.inc
The table gives each cell and octant the lowest level whose RenderView cost stays within
BUDGET cycles (or within 5% of the least fog can do) at every sample of the octant's
three facings (centre and both edges)."""
import csv
import multiprocessing as mp
import os
import sys

sys.path.insert(0, os.path.dirname(__file__))
import posesurvey                        # noqa: E402
from posesurvey import standable         # noqa: E402
from gbrender import World               # noqa: E402

LEVELS = [(0, 0), (1536, 0), (1024, 0), (768, 0), (512, 0), (384, 0), (384, 1)]   # (fog, 40 columns)
FACINGS = 16
FLOOR = 90_000          # a level this cheap needs no farther-in level measured
PER_CELL = 8
QUANT = float(os.environ.get("FOGQ", "0.9"))   # quantile of the samples' levels


def measure(job):
    x, y, f, first = job if len(job) == 4 else job + (0,)
    G = posesurvey.G
    cpu, sym, W, T = G["cpu"], G["sym"], G["W"], G["T"]
    cell = W.locate(x, y)
    ang = (f * 65536 // FACINGS) & 0xFFFF
    out = []
    for fog, half in LEVELS[first:]:
        cpu.sp = 0xD000
        cpu.wram_bank = 1
        cpu.wr16(sym["hPX"], x & 0xFFFF)
        cpu.wr16(sym["hPY"], y & 0xFFFF)
        posesurvey.forget_position(cpu, x)
        cpu.wr16(sym["hViewAngle"], ang)
        cpu.wr(sym["hCell"], cell)
        cpu.wr16(sym["hFog"], (T.log[fog] if fog else 0x7FFF) ^ 0x8000)
        cpu.wr(sym["hHalf"], half)
        rv = cpu.call("RenderView", max_cycles=4_000_000)
        out.append(rv)
        if rv <= FLOOR:
            break
    return (x, y, f, cell, out)


def init(args):
    from gbrender import Tables
    posesurvey.init(args)
    posesurvey.G["T"] = Tables(args[2])


def samples(W, col, step):
    by = {}
    xs, ys = W.vx, W.vy
    for gy in range(min(ys) - min(ys) % step + step // 2, max(ys), step):
        for gx in range(min(xs) - min(xs) % step + step // 2, max(xs), step):
            c = W.locate(gx, gy)
            if c < 0:
                continue
            fl, ce = W.sectors[W.cells[c][0]][:2]
            if ce - fl < 56 or not standable(col, c, gx, gy):
                continue
            by.setdefault(c, []).append((gx, gy))
    pts = []
    for c, ps in by.items():
        if len(ps) > PER_CELL:                # spread: every k-th of the scan order
            k = len(ps) / PER_CELL
            ps = [ps[int(i * k)] for i in range(PER_CELL)]
        pts += ps
    return pts


def cmd_measure():
    rom, symf, tables, cells, things, out = sys.argv[2:8]
    step = int(sys.argv[8]) if len(sys.argv) > 8 else 16
    workers = int(sys.argv[9]) if len(sys.argv) > 9 else os.cpu_count()
    W = World(cells)
    col = open(os.path.join(os.path.dirname(things), "col.bin"), "rb").read()
    jobs = [(x, y, f) for x, y in samples(W, col, step) for f in range(FACINGS)]
    print(f"{len(jobs) // FACINGS} points x {FACINGS} facings", flush=True)
    with mp.Pool(workers, init, ((rom, symf, tables, cells, 0),)) as pool, open(out, "w", newline="") as fo:
        w = csv.writer(fo)
        w.writerow(["x", "y", "facing", "cell"] + [f"rv{i}" for i in range(len(LEVELS))])
        for k, (x, y, f, c, rv) in enumerate(pool.imap(measure, jobs, chunksize=4)):
            w.writerow([x, y, f, c] + rv + [""] * (len(LEVELS) - len(rv)))
            if k % 500 == 0:
                print(k, flush=True)


def cmd_extend():
    rom, symf, tables, cells, inp, out = sys.argv[2:8]
    workers = int(sys.argv[8]) if len(sys.argv) > 8 else os.cpu_count()
    rows = list(csv.DictReader(open(inp)))
    have = sum(1 for k in rows[0] if k.startswith("rv"))
    todo = [i for i, r in enumerate(rows) if r[f"rv{have - 1}"] and int(r[f"rv{have - 1}"]) > FLOOR]
    print(f"{len(todo)} rows to extend from level {have}", flush=True)
    jobs = [(int(rows[i]["x"]), int(rows[i]["y"]), int(rows[i]["facing"]), have) for i in todo]
    with mp.Pool(workers, init, ((rom, symf, tables, cells, 0),)) as pool:
        for k, (i, (x, y, f, c, rv)) in enumerate(zip(todo, pool.imap(measure, jobs, chunksize=4))):
            for j, v in enumerate(rv):
                rows[i][f"rv{have + j}"] = v
            if k % 500 == 0:
                print(k, flush=True)
    with open(out, "w", newline="") as fo:
        w = csv.DictWriter(fo, ["x", "y", "facing", "cell"] + [f"rv{i}" for i in range(len(LEVELS))])
        w.writeheader()
        for r in rows:
            w.writerow({k: r.get(k, "") for k in w.fieldnames})


def levels(csvf, budget):
    """{(cell, octant): level} from the measured costs."""
    need = {}
    for r in csv.DictReader(open(csvf)):
        rv = [int(r[f"rv{i}"]) for i in range(len(LEVELS)) if r.get(f"rv{i}")]
        # the lowest level within budget; where fog cannot reach the budget (the cost is in
        # the near walls), the lowest level within 5% of the cheapest
        lim = max(budget, min(rv) * 105 // 100)
        lv = next(i for i, v in enumerate(rv) if v <= lim)
        c, f = int(r["cell"]), int(r["facing"])
        for o in ((f // 2) % 8,) if f % 2 == 0 else ((f // 2) % 8, (f // 2 + 1) % 8):
            need.setdefault((c, o), []).append(lv)
    return {k: sorted(v)[round(QUANT * (len(v) - 1))] for k, v in need.items()}


def cmd_table():
    cells, csvf, budget, out = sys.argv[2], sys.argv[3], int(sys.argv[4]), sys.argv[5]
    W = World(cells)
    need = levels(csvf, budget)
    n = len(W.cells)
    tab = [[need.get((c, o)) for o in range(8)] for c in range(n)]
    # cells with no standable sample (a view can still be predicted into them): the highest
    # level of the cells next to them
    nbrs = {c: set() for c in range(n)}
    for c in range(n):
        for pc in W.cells[c][1]:
            if pc.nbr >= 0:
                nbrs[c].add(pc.nbr)
    for c in range(n):
        if tab[c][0] is None:
            tab[c] = [max([tab[d][o] or 0 for d in nbrs[c] if tab[d][o] is not None] or [0])
                      for o in range(8)]
    with open(out, "w") as f:
        f.write(f"; fog level by (cell, octant), RenderView budget {budget} cycles (fogtable.py)\n")
        f.write("; 4 bytes a cell; octant o (view angle + 22.5 degrees, / 45) in byte o / 2,\n")
        f.write("; low nibble for even o, high for odd\n")
        f.write("FogBudget:\n")
        for c in range(n):
            f.write("    db " + ", ".join(f"${tab[c][o + 1]:X}{tab[c][o]:X}" for o in range(0, 8, 2))
                    + f"   ; cell {c}: " + " ".join(str(v) for v in tab[c]) + "\n")
    hist = {}
    for row in tab:
        for v in row:
            hist[v] = hist.get(v, 0) + 1
    print("levels:", dict(sorted(hist.items())))


if __name__ == "__main__":
    {"measure": cmd_measure, "extend": cmd_extend, "table": cmd_table}[sys.argv[1]]()
