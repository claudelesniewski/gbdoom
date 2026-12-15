"""DOOM beside the GBC: the same poses (tools/doomref/poses.txt), eye height and 90-degree field of
view. Run from the repository root after run.sh.

usage: sheet.py DOOMDIR OUT.png [GBCDIR ...]
  Renders the GBC model's views (build/: tables, map, things; WAD colours) into DOOMDIR/gN.png,
  then writes a sheet: per pose, DOOM's view, then the GBC's, then any GBCDIR's gN.png (e.g. a
  copy from before a change), and prints each image's mean luma (0-255) in the top, middle and
  bottom thirds. DOOM's 320 x 200 view is cropped to rows 4-195: the GBC's 160 x 96 at the same
  focal length."""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "gbmodel"))
import hues                                            # noqa: E402
from gbrender import Tables, World, Renderer, Things, rgb_image   # noqa: E402
from PIL import Image                                  # noqa: E402

D, OUT, extra = sys.argv[1], sys.argv[2], sys.argv[3:]
poses = [list(map(float, l.split()[:3])) for l in open(os.path.join(os.path.dirname(__file__), "poses.txt"))
         if l.strip() and not l.startswith("#")]
T, W = Tables("build/tables"), World("build/maps/E1M1.cells")
R = Renderer(T, W)
R.things = Things(T, "build/map/things.bin")
for i, (x, y, a) in enumerate(poses):
    f = R.render(round(x), round(y), round(a / 360 * 65536) & 0xFFFF)
    c, at = f.cimage(), f.attrs()
    R.things.draw(c, at)
    im = Image.new("RGB", (160, 96))
    im.putdata([p for row in rgb_image(c, at, hues.PALETTES) for p in row])
    im.save(os.path.join(D, f"g{i}.png"))


def thirds(im):
    px, out = im.convert("L").load(), []
    for a, b in ((0, 32), (32, 64), (64, 96)):
        out.append(sum(px[x, y] for y in range(a, b) for x in range(160)) / (160 * (b - a)))
    return out


cols = [D] + extra
S = 2
sheet = Image.new("RGB", ((len(cols) + 1) * (160 * S + 8), len(poses) * (96 * S + 8)), (24, 24, 24))
tot = [[0.0] * 3 for _ in range(len(cols) + 1)]
for i in range(len(poses)):
    ims = [Image.open(os.path.join(D, f"d{i}.ppm")).convert("RGB").crop((0, 4, 320, 196)).resize((160, 96), Image.BOX)]
    ims += [Image.open(os.path.join(c, f"g{i}.png")).convert("RGB") for c in cols]
    for k, im in enumerate(ims):
        sheet.paste(im.resize((160 * S, 96 * S), Image.NEAREST), (k * (160 * S + 8), i * (96 * S + 8)))
        tot[k] = [t + v / len(poses) for t, v in zip(tot[k], thirds(im))]
sheet.save(OUT)
for name, t in zip(["DOOM"] + cols, tot):
    print(f"{name:24s} mean luma top/middle/bottom {t[0]:5.0f} {t[1]:5.0f} {t[2]:5.0f}")
