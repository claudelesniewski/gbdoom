"""Render demo views with the reference renderer and pack them as span-list blobs.

Each view becomes, per render column: a count n, then n (first row + YBIAS, shade)
pairs from the top of the screen down - exactly what the GBC's column loops leave in the
span lists. The demo ROM loads a blob into the lists and runs the real rasteriser on it.

usage: mkframes.py REF CELLS OUTDIR
"""
import os
import subprocess
import sys

from bench import NE, NROWS, NCOLS, YBIAS, read_ppm

# (x, y, angle): the player start, then views at the 50th..99.9th percentile of modelled
# frame cost over 4000 random E1M1 views (build/m_doors.csv), cheapest first
VIEWS = [(1056, -3616, 90), (1451, -3285, 200), (1973, -3514, 311), (2967, -2751, 294),
         (1896, -3445, 192), (1819, -2408, 231), (2870, -2988, 252), (2314, -3513, 174),
         (1570, -3269, 336), (1066, -3213, 193), (3224, -3049, 215), (801, -3155, 327),
         (-304, -3278, 22)]


def runs_of(col):
    runs = []
    for r, s in enumerate(col):
        if not runs or runs[-1][1] != s:
            runs.append([r, s])
    while len(runs) > NE:                 # too many spans: merge the shortest into its upper neighbour
        lens = [(runs[i + 1][0] if i + 1 < len(runs) else NROWS) - runs[i][0] for i in range(len(runs))]
        i = min(range(1, len(runs)), key=lambda k: lens[k])
        del runs[i]
    return runs


def main(ref, cells, out):
    os.makedirs(out, exist_ok=True)
    blob, offs, merged = bytearray(), [], 0
    for i, (x, y, a) in enumerate(VIEWS):
        ppm = os.path.join(out, f"view{i}.ppm")
        subprocess.run([ref, cells, "render", str(x), str(y), str(a), ppm, "-doors"], check=True,
                       capture_output=True)
        img = read_ppm(ppm)
        offs.append(len(blob))
        for c in range(NCOLS):
            col = [img[r][c] for r in range(NROWS)]
            runs = runs_of(col)
            merged += len(set(col)) and (1 + sum(col[r] != col[r - 1] for r in range(1, NROWS))) - len(runs)
            blob.append(len(runs))
            for r, s in runs:
                blob += bytes((r + YBIAS, s))
    with open(os.path.join(out, "frames.bin"), "wb") as f:
        f.write(blob)
    with open(os.path.join(out, "frames.inc"), "w") as f:
        f.write(f"DEF NVIEWS EQU {len(VIEWS)}\nViewTable:\n")
        for o in offs:
            f.write(f"    dw Frames + {o}\n")
    print(f"{len(VIEWS)} views, {len(blob)} bytes, {merged} spans merged to fit {NE} slots")


if __name__ == "__main__":
    main(*sys.argv[1:4])
