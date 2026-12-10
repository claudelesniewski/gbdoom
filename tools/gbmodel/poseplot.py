"""Summarise and plot build/poses.csv (from posesurvey.py).
usage: poseplot.py CELLS POSES.csv OUT.png [GAME_OVERHEAD]
fps = 2^21 M-cycles/s / (RenderView + RasterFrame + DrawThings + game overhead), capped at the
3-VBlank copy rate (19.9 fps)."""
import csv
import math
import os
import statistics
import sys
from collections import defaultdict

sys.path.insert(0, os.path.dirname(__file__))
from gbrender import World   # noqa: E402

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt                         # noqa: E402
from matplotlib.collections import LineCollection       # noqa: E402
from matplotlib.colors import BoundaryNorm, ListedColormap  # noqa: E402

CAP = 59.73 / 3


def q(v, p):
    v = sorted(v)
    return v[min(len(v) - 1, int(p * len(v)))]


def main():
    W = World(sys.argv[1])
    over = int(sys.argv[4]) if len(sys.argv) > 4 else 15000
    rows = list(csv.DictReader(open(sys.argv[2])))
    pos = defaultdict(dict)
    for r in rows:
        cyc = int(r["renderview"]) + int(r["raster"]) + int(r["things"]) + over
        pos[(int(r["x"]), int(r["y"]))][int(r["facing"])] = min(CAP, 2097152 / cyc)
    pos = {k: d for k, d in pos.items() if len(d) == 8}
    allf = [f for d in pos.values() for f in d.values()]
    best = [max(d.values()) for d in pos.values()]
    worst = [min(d.values()) for d in pos.values()]
    mean = [statistics.mean(d.values()) for d in pos.values()]
    ratio = [max(d.values()) / min(d.values()) for d in pos.values()]
    print(f"{len(pos)} positions, {len(allf)} poses")
    print(f"all poses: median {q(allf, .5):.1f} p10 {q(allf, .1):.1f} p1 {q(allf, .01):.1f} "
          f"min {min(allf):.1f} fps; >=10 fps {sum(f >= 10 for f in allf) / len(allf):.0%}")
    print(f"per position, worst facing: median {q(worst, .5):.1f} p10 {q(worst, .1):.1f}")
    print(f"per position, best facing:  median {q(best, .5):.1f}")
    print(f"best/worst facing ratio: median {q(ratio, .5):.2f} p90 {q(ratio, .9):.2f} max {max(ratio):.2f}")
    for k in range(8):
        fk = [d[k] for d in pos.values()]
        print(f"facing {k * 45:3d} deg: median {q(fk, .5):.1f} p10 {q(fk, .1):.1f}")

    segs, walls = [], []
    for _, ps in W.cells:
        for p in ps:
            s = [(W.vx[p.va], W.vy[p.va]), (W.vx[p.vb], W.vy[p.vb])]
            (walls if p.kind != 1 else segs).append(s)
    levels = [0, 4, 6, 8, 10, 12, 15, 20]
    cmap = ListedColormap(["#7a1d1d", "#c0392b", "#e67e22", "#f1c40f", "#9ccc65", "#43a047", "#1b5e20"])
    norm = BoundaryNorm(levels, cmap.N)
    gx = sorted({x for x, _ in pos})
    step = min(b - a for a, b in zip(gx, gx[1:]))
    fig, axs = plt.subplots(1, 2, figsize=(16, 8.4))
    for ax, vals, title in ((axs[0], mean, "mean over 8 facings"), (axs[1], worst, "worst facing")):
        xs = [p[0] for p in pos]
        ys = [p[1] for p in pos]
        sc = ax.scatter(xs, ys, c=vals, cmap=cmap, norm=norm, s=(8 * step / 64) ** 2, marker="s", linewidths=0)
        ax.add_collection(LineCollection(walls, colors="#222", linewidths=0.7))
        ax.set_aspect("equal")
        ax.set_title(f"E1M1 fps by position: {title}")
        ax.set_xticks([])
        ax.set_yticks([])
        for s in ax.spines.values():
            s.set_visible(False)
    # worst-facing arrows on a coarse subset
    for (x, y), d in pos.items():
        if (x - gx[0]) // step % 4 == 2 and (y - gx[0]) // step % 4 == 2:
            k = min(d, key=d.get)
            a = k * math.pi / 4
            axs[1].annotate("", (x + 90 * math.cos(a), y + 90 * math.sin(a)), (x, y),
                            arrowprops=dict(arrowstyle="->", lw=0.8, color="#111"))
    cb = fig.colorbar(sc, ax=axs, shrink=0.6, ticks=levels)
    cb.set_label("fps (render + raster + sprites + game, capped at 19.9)")
    fig.savefig(sys.argv[3], dpi=110, bbox_inches="tight")


main()
