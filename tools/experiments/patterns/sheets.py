"""Model mock-ups of the pattern library (research doc §5.11): gallery.png and map.png.

usage, from the repository root after a build: python3 tools/experiments/patterns/sheets.py . OUTDIR
"""
import os, sys, math
WT = sys.argv[1]; sys.path.insert(0, WT + "/tools/gbmodel"); sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gbrender
from gbrender import Tables, World, Things
from PIL import Image, ImageDraw
import pat
from pat import PW, render_sheet, PATTERNS, GRIDONLY
T = Tables(WT + "/build/tables"); W = World(WT + "/build/maps/E1M1.cells")
gbrender.MAXR = 999
R = PW(T, W); R.things = Things(T, WT + "/build/map/things.bin"); R.gstep = 1
def lab(img, labels, cols):
    d = ImageDraw.Draw(img)
    for i, s in enumerate(labels):
        d.rectangle(((i % cols) * 164 + 2, (i // cols) * 100 + 2, (i % cols) * 164 + 6 * len(s) + 6, (i // cols) * 100 + 13), fill=(0, 0, 0))
        d.text(((i % cols) * 164 + 4, (i // cols) * 100 + 2), s, fill=(255, 255, 255))
    return img
# 1. gallery: the start room's floor (FLOOR4_8) in each pattern
G = [("grid lines", [(64, pat.grid(64))]), ("checkerboard", [(64, pat.checker(64))]),
     ("diamonds (light array)", [(16, pat.diamond(64, 14))]), ("round lights", [(16, pat.lights(32, 8))]),
     ("bricks", [(32, pat.bricks(64, 32)), (16, pat.bricks(32, 16))]), ("hex grid", [(64, pat.hexes(64))]),
     ("irregular pavers", [(64, pat.pavers), (16, pat.pavers)]), ("mottled", [(32, pat.mottle(32, 0.3, 1)), (12, pat.mottle(12, 0.3, 2))]),
     ("water marks", [(40, pat.streaks)]), ("plain (no pattern)", [])]
sheets = []
for name, lv in G:
    R.table = dict(PATTERNS); R.table["FLOOR4_8"] = lv
    sheets.append(render_sheet(R, [(900, -3456, 0)], None, 1))
g = Image.new("RGB", (5 * 164, 2 * 100), (40, 40, 40))
for i, s in enumerate(sheets): g.paste(s, ((i % 5) * 164, (i // 5) * 100))
lab(g, [n for n, _ in G], 5).resize((g.width * 2, g.height * 2), Image.NEAREST).save(sys.argv[2] + "/gallery.png")
# 2. the map: grid only (left) against per-flat patterns, wall patterns and decals (right)
V = [(1088, -3400, 90), (1043, -3456, 270), (2900, -2900, 300), (3000, -4400, 90), (1200, -2900, 180),
     (1400, -2500, 90), (2592, -2648, 0), (1504, -2560, 90), (2600, -3300, 200), (2200, -3600, 45)]
R.table = PATTERNS
a = render_sheet(R, V, None)
import walls
saved = (walls.WALLS, walls.DECALS); walls.WALLS, walls.DECALS = {}, {}
R.table = GRIDONLY; b = render_sheet(R, V, None)
walls.WALLS, walls.DECALS = saved
s = Image.new("RGB", (a.width * 2 + 12, a.height), (255, 255, 255)); s.paste(b, (0, 0)); s.paste(a, (a.width + 12, 0))
s.resize((s.width * 2, s.height * 2), Image.NEAREST).save(sys.argv[2] + "/map.png")
