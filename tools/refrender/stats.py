"""Summarise ref sample CSVs: python3 stats.py a.csv [b.csv ...]"""
import csv, sys
MCYC = 2097152          # double-speed M-cycles per second
LOGIC = 25000           # simplified game logic per frame (estimate)
cols = ["cells", "pieces", "axis_pieces", "implicit", "front", "verts", "ranges_wall", "ranges_portal",
        "colsteps_wall", "colsteps_portal", "recursions", "transitions", "strip_events", "est"]
def pct(v, q): return v[min(len(v) - 1, int(q * len(v)))]
for path in sys.argv[1:]:
    rows = list(csv.DictReader(open(path)))
    print(f"\n{path}  ({len(rows)} views)")
    print(f"{'metric':16s} {'mean':>8s} {'p50':>8s} {'p90':>8s} {'p99':>8s} {'max':>8s}")
    for c in cols:
        v = sorted(float(r[c]) for r in rows)
        print(f"{c:16s} {sum(v)/len(v):8.0f} {pct(v,.5):8.0f} {pct(v,.9):8.0f} {pct(v,.99):8.0f} {v[-1]:8.0f}")
    fps = sorted(MCYC / (float(r["est"]) + LOGIC) for r in rows)
    print("fps (model, +logic): " + "  ".join(f"p{int(q*100)}={pct(fps,q):.1f}" for q in (.01, .1, .5, .9))
          + f"  min={fps[0]:.1f}")
    for f in (1.3, 1.5):
        fps2 = sorted(MCYC / (float(r["est"]) * f + LOGIC) for r in rows)
        print(f"  with {f}x asm reality factor: median {pct(fps2,.5):.1f}  p10 {pct(fps2,.1):.1f}  min {fps2[0]:.1f}")
