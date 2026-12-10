"""Record and plot the fps distribution of each pose survey (docs/optimization-log.md).

usage: fpscdf.py add NAME POSES.csv [OVERHEAD]   add or replace round NAME, print its table row
       fpscdf.py plot [OUT.png]                  draw every recorded round's CDF

fps is computed as in poseplot.py: 2^21 / (RenderView + RasterFrame + DrawThings + OVERHEAD cycles,
15000 by default), capped at the 3-VBlank copy rate (19.9 fps). Each round keeps its fps at every
whole percentile (p0..p100) and its share of poses at 10 fps or more, and at the cap, in
docs/data/fps-cdf.csv."""
import csv
import os
import sys

ROOT = os.path.join(os.path.dirname(__file__), "..", "..")
DATA = os.path.join(ROOT, "docs", "data", "fps-cdf.csv")
IMG = os.path.join(ROOT, "docs", "img", "gbc-fps-cdf.png")
CAP = 59.73 / 3


def load():
    if not os.path.exists(DATA):
        return []
    return list(csv.DictReader(open(DATA)))


def add(name, path, over):
    fps = sorted(min(CAP, 2097152 / (int(r["renderview"]) + int(r["raster"]) + int(r["things"]) + over))
                 for r in csv.DictReader(open(path)))
    n = len(fps)
    row = {"round": name, "poses": n,
           "ge10": f"{sum(f >= 10 for f in fps) / n:.4f}",
           "ge15": f"{sum(f >= 15 for f in fps) / n:.4f}",
           "capped": f"{sum(f >= CAP - 1e-9 for f in fps) / n:.4f}"}
    for p in range(101):
        row[f"q{p}"] = f"{fps[min(n - 1, p * n // 100)]:.2f}"
    rows = [r for r in load() if r["round"] != name] + [row]
    os.makedirs(os.path.dirname(DATA), exist_ok=True)
    with open(DATA, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(row))
        w.writeheader()
        w.writerows(rows)
    print("| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |")
    print("|---|---|---|---|---|---|---|---|")
    for r in rows:
        print(table_row(r))


def table_row(r):
    q = lambda p: float(r[f"q{p}"])
    return (f"| {r['round']} | {q(1):.1f} | {q(5):.1f} | {q(10):.1f} | {q(25):.1f} | {q(50):.1f} | "
            f"{float(r['ge10']):.0%} | {float(r['ge15']):.0%} |")


def plot(out):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    rows = load()
    # one blue ramp, oldest lightest: rounds are ordered, so colour carries order, not identity
    ramp = ["#84b9f3", "#6aabf1", "#519ced", "#338ced", "#257de0", "#2370cd", "#1b64be", "#1757ac",
            "#0f4a96", "#0e3d7e"]
    rows = rows[:1] + rows[1:][-(len(ramp) - 1):]          # the first round and the latest ones
    k = len(rows)
    cols = [ramp[round(i * (len(ramp) - 1) / (k - 1))] if k > 1 else ramp[-1] for i in range(k)]
    fig, ax = plt.subplots(figsize=(6.4, 4.0), dpi=150)
    for r, c in zip(rows, cols):
        xs = [float(r[f"q{p}"]) for p in range(101)]
        ys = [p / 100 for p in range(101)]
        latest = r is rows[-1]
        # a round marked * lacks later features (cheaper than a like-for-like run): dashed
        ax.step(xs, ys, where="post", color=c, lw=2.4 if latest else 1.6, label=r["round"],
                zorder=3 if latest else 2, ls="--" if r["round"].endswith("*") else "-")
    ax.axvline(CAP, color="#9c9c9c", lw=1, ls=":")
    ax.text(CAP - 0.15, 0.02, "19.9 fps cap\n(3-VBlank copy)", ha="right", va="bottom", fontsize=7, color="#555")
    ax.set_xlim(0, 20.5)
    ax.set_ylim(0, 1)
    ax.set_xlabel("fps")
    ax.set_ylabel("share of poses at or below")
    ax.set_title("E1M1 frame rate over every pose of a 64-unit grid × 8 facings, no fog", fontsize=9)
    ax.grid(color="#e6e6e6", lw=0.8)
    for s in ("top", "right"):
        ax.spines[s].set_visible(False)
    ax.legend(loc="upper left", fontsize=6.5, frameon=False)
    if any(r["round"].endswith("*") for r in rows):
        ax.text(10.3, 0.06, "* dashed: before sprites and doors,\n  so cheaper than a like-for-like run", fontsize=6.5, color="#555")
    fig.tight_layout()
    fig.savefig(out)
    print(f"wrote {out}")


def main():
    if len(sys.argv) >= 4 and sys.argv[1] == "add":
        add(sys.argv[2], sys.argv[3], int(sys.argv[4]) if len(sys.argv) > 4 else 15000)
    elif len(sys.argv) >= 2 and sys.argv[1] == "plot":
        plot(sys.argv[2] if len(sys.argv) > 2 else IMG)
    else:
        print(__doc__)
        sys.exit(1)


if __name__ == "__main__":
    main()
