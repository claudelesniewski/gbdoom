"""Cycle-count regression check: run a fixed set of views through RenderView, RasterFrame
and DrawThings on build/rtest.gbc in the simulator, and compare the M-cycles with a baseline.
usage: cyclecheck.py [--half] [--save FILE] [--baseline FILE] [--build DIR]
  default      run the views stored in the baseline (docs/data/cycles-baseline.csv, or
               docs/data/cycles-baseline-half.csv with --half) and compare; exit 1 if the
               total rises by more than 1 % or any view by more than 5 %
  --save FILE  pick the views (40 from build/s_doors.csv, every 100th row, and 10 near
               things as in tcheck.py's near mode, seed 2), run them and write FILE
  --half       40-column mode (hHalf = 1)
The baseline stores the views, so the check needs only the ROM, its symbols and the map's
cells (and, for --save, the samples and things.bin). Doors are open, fog off, as in tcheck.py."""
import argparse
import csv
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
from sm83 import load_sym                                            # noqa: E402
from gbrender import Tables, World, Renderer, Things                # noqa: E402
from tcheck import near_views, sample_views, setup_cpu, set_view, run_view  # noqa: E402

ROOT = os.path.join(os.path.dirname(__file__), "..", "..")
FIELDS = ["name", "x", "y", "ang", "renderview", "raster", "things", "total"]
TOTAL_TOL, VIEW_TOL = 0.01, 0.05


def pick_views(b):
    W = World(os.path.join(b, "maps", "E1M1.cells"))
    views = [(f"s{k:04d}", *v) for k, v in enumerate(sample_views(os.path.join(b, "s_doors.csv"), 4000))
             if k % 100 == 0 and W.locate(v[0], v[1]) >= 0]
    T = Tables(os.path.join(b, "tables"))
    R = Renderer(T, W)
    R.things = Things(T, os.path.join(b, "map", "things.bin"))
    views += [(f"n{k:02d}", *v) for k, v in enumerate(near_views(R, W, 10, seed=2))]
    return views


def measure(b, views, half):
    rom = open(os.path.join(b, "rtest.gbc"), "rb").read()
    sym = load_sym(os.path.join(b, "rtest.sym"))
    cells = os.path.join(b, "maps", "E1M1.cells")
    W = World(cells)
    cpu = setup_cpu(rom, sym, cells, W, Tables(os.path.join(b, "tables")))
    rows = []
    for name, x, y, ang in views:
        cell = W.locate(x, y)
        if cell < 0:
            sys.exit(f"view {name} ({x},{y}) is outside the map")
        set_view(cpu, sym, x, y, ang, cell, half)
        cpu.wram[2][0xFF8] = ~x & 0xFF          # wVPos: a new position, so the vertex cache is cold
        a, r, t = run_view(cpu, sym)
        rows.append({"name": name, "x": x, "y": y, "ang": ang,
                     "renderview": a, "raster": r, "things": t, "total": a + r + t})
    return rows


def sums(rows):
    return {k: sum(r[k] for r in rows) for k in ("renderview", "raster", "things", "total")}


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--half", action="store_true", help="40-column mode")
    ap.add_argument("--save", metavar="FILE", help="write a new baseline")
    ap.add_argument("--baseline", metavar="FILE", help="baseline to compare with")
    ap.add_argument("--build", default=os.path.join(ROOT, "build"), help="build directory")
    o = ap.parse_args()
    t0 = time.time()
    if o.save:
        rows = measure(o.build, pick_views(o.build), o.half)
        with open(o.save, "w", newline="") as f:
            w = csv.DictWriter(f, FIELDS)
            w.writeheader()
            w.writerows(rows)
        for r in rows:
            print(f"{r['name']:6} {r['renderview']:8} {r['raster']:8} {r['things']:7} {r['total']:8}")
        s = sums(rows)
        print(f"{len(rows)} views: RenderView {s['renderview']}, RasterFrame {s['raster']}, "
              f"DrawThings {s['things']}, total {s['total']} M-cycles; wrote {o.save} "
              f"({time.time() - t0:.0f} s)")
        return
    path = o.baseline or os.path.join(ROOT, "docs", "data",
                                      "cycles-baseline-half.csv" if o.half else "cycles-baseline.csv")
    base = [{k: (v if k == "name" else int(v)) for k, v in r.items()} for r in csv.DictReader(open(path))]
    rows = measure(o.build, [(r["name"], r["x"], r["y"], r["ang"]) for r in base], o.half)
    bad = []
    print(f"{'view':6} {'RenderView':>10} {'Raster':>8} {'Things':>7} {'total':>8} {'base':>8} {'change':>7}")
    for b, r in zip(base, rows):
        d = r["total"] / b["total"] - 1
        flag = " <--" if d > VIEW_TOL else ""
        if d > VIEW_TOL:
            bad.append((d, b["name"]))
        print(f"{r['name']:6} {r['renderview']:10} {r['raster']:8} {r['things']:7} {r['total']:8} "
              f"{b['total']:8} {100 * d:+6.2f}%{flag}")
    sb, sr = sums(base), sums(rows)
    for k, label in (("renderview", "RenderView"), ("raster", "RasterFrame"),
                     ("things", "DrawThings"), ("total", "total")):
        print(f"{label:12} {sr[k]:9} vs {sb[k]:9}  {100 * (sr[k] / sb[k] - 1):+.2f}%")
    dt = sr["total"] / sb["total"] - 1
    worst = sorted(((r["total"] / b["total"] - 1, b["name"]) for b, r in zip(base, rows)), reverse=True)[:5]
    print("worst views: " + ", ".join(f"{n} {100 * d:+.2f}%" for d, n in worst)
          + f"  ({len(rows)} views, {time.time() - t0:.0f} s)")
    fail = []
    if dt > TOTAL_TOL:
        fail.append(f"total up {100 * dt:.2f}% (limit {100 * TOTAL_TOL:.0f}%)")
    if bad:
        fail.append(f"{len(bad)} views up more than {100 * VIEW_TOL:.0f}%: "
                    + ", ".join(f"{n} {100 * d:+.2f}%" for d, n in sorted(bad, reverse=True)))
    if fail:
        print("FAIL: " + "; ".join(fail))
        sys.exit(1)
    print("OK" + (" (faster than the baseline: consider --save)" if dt < -TOTAL_TOL else ""))


if __name__ == "__main__":
    main()
