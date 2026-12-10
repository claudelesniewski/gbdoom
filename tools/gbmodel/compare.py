"""Compare the bit-exact GBC model with the float reference renderer over sampled views.
usage: compare.py TABLES CELLS REF SAMPLES.csv N"""
import csv
import os
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
from bench import read_ppm               # noqa: E402
from gbrender import Tables, World, Renderer, write_ppm   # noqa: E402

T, W = Tables(sys.argv[1]), World(sys.argv[2])
R = Renderer(T, W)
rows = list(csv.DictReader(open(sys.argv[4])))[:int(sys.argv[5])]
tmp = tempfile.mkdtemp()
tot, worst, bad_views, maxent = 0, (0, None), 0, 0
for i, r in enumerate(rows):
    x, y, a = round(float(r["x"])), round(float(r["y"])), float(r["ang"])
    ang = round(a / 360 * 65536)
    a_deg = ang * 360 / 65536
    rp = os.path.join(tmp, "r.ppm")
    subprocess.run([sys.argv[3], sys.argv[2], "render", str(x), str(y), repr(a_deg), rp, "-doors", "-gbshade"],
                   check=True, capture_output=True)
    f = R.render(x, y, ang)
    maxent = max(maxent, max(len(f.top[c]) + len(f.bot[c]) for c in range(80)))
    img = f.image()
    ref = read_ppm(rp)
    bad = sum(img[yy][xx] != ref[yy][xx] for yy in range(96) for xx in range(80))
    tot += bad
    bad_views += bad > 0
    if bad > worst[0]:
        worst = (bad, (x, y, a_deg))
        write_ppm(img, os.path.join(tmp, "worst_gb.ppm"))
        os.replace(rp, os.path.join(tmp, "worst_ref.ppm"))
print(f"{len(rows)} views: {bad_views} differ; mismatch {tot / (len(rows) * 7680) * 100:.4f}% of cells; "
      f"worst {worst}; max list entries {maxent}; files in {tmp}")
