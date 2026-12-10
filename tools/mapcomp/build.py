"""Compile a map into cells/portals: python3 build.py WAD MAP OUTDIR [--nomerge | --bsp | --repart PLAN]

Default: cells cut from the sectors' outlines (repart.py) with the per-sector cut directions of
plan_MAP.txt next to this file (made by choose.py; without one, all cuts are horizontal).
--repart PLAN: one of repart.DIRS for every sector (x vertical cuts, y horizontal, a/b diagonal,
g both x and y), or a plan file. --bsp: the BSP subsectors, merged greedily (cells.py, the
decomposition before §5.6 of the doc); --nomerge: the raw subsectors."""
import os, sys, math, collections
from wad import Wad, Map
from cells import build_cells, merge_cells, export, WALL, PORTAL

wadp, name, out = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(out, exist_ok=True)
m = Map(Wad(wadp), name)
cells = build_cells(m)

def report(tag, cells):
    np = collections.Counter()
    for c in cells:
        for p in c.pieces:
            np[(p.kind, p.seg is not None)] += 1
    # sanity: every portal piece should have a matching reverse piece
    bad = 0
    for c in cells:
        for p in c.pieces:
            if p.kind == PORTAL:
                if not any(q.kind == PORTAL and q.nbr == c.idx for q in cells[p.nbr].pieces):
                    bad += 1
    area = sum(abs(sum(p.a[0]*p.b[1]-p.b[0]*p.a[1] for p in c.pieces))/2 for c in cells)
    # convexity as the renderer sees it: vertices rounded to integers
    reflex = 0
    for c in cells:
        P = [(round(p.a[0]), round(p.a[1])) for p in c.pieces]
        for i in range(len(P)):
            a, b, d = P[i - 1], P[i], P[(i + 1) % len(P)]
            reflex += (b[0]-a[0])*(d[1]-b[1]) - (b[1]-a[1])*(d[0]-b[0]) > 0
    print(f"{tag}: cells={len(cells)} pieces={sum(np.values())} walls(seg)={np[(WALL,True)]} walls(void)={np[(WALL,False)]} "
          f"portals(2-sided seg)={np[(PORTAL,True)]} portals(implicit)={np[(PORTAL,False)]} "
          f"unmatched={bad} area={area:.0f} reflex(rounded)={reflex}")

report("subsectors", cells)
if "--nomerge" in sys.argv:
    pass
elif "--bsp" in sys.argv:
    cells = merge_cells(cells)
    report("merged", cells)
else:
    import repart
    spec = sys.argv[sys.argv.index("--repart") + 1] if "--repart" in sys.argv else \
        os.path.join(os.path.dirname(os.path.abspath(__file__)), f"plan_{name}.txt")
    cells = repart.build(m, repart.read_plan(spec))
    report("outlines", cells)
export(m, cells, os.path.join(out, f"{name}.cells"))

# SVG dump
xs=[v.x for v in m.vertexes]; ys=[v.y for v in m.vertexes]
x0,x1,y0,y1=min(xs)-32,max(xs)+32,min(ys)-32,max(ys)+32
S=0.25
with open(os.path.join(out, f"{name}.svg"),"w") as f:
    f.write(f'<svg xmlns="http://www.w3.org/2000/svg" width="{(x1-x0)*S:.0f}" height="{(y1-y0)*S:.0f}" style="background:#111">\n')
    T=lambda p:(f"{(p[0]-x0)*S:.1f}",f"{(y1-p[1])*S:.1f}")
    for c in cells:
        hue=(c.idx*137)%360
        pts=" ".join(",".join(T(p.a)) for p in c.pieces)
        f.write(f'<polygon points="{pts}" fill="hsl({hue},45%,30%)" />\n')
    for c in cells:
        for p in c.pieces:
            col = "#eee" if p.kind==WALL else ("#e44" if p.seg is not None else "#68f")
            w = 1.5 if p.kind==WALL else 0.8
            (ax,ay),(bx,by)=T(p.a),T(p.b)
            f.write(f'<line x1="{ax}" y1="{ay}" x2="{bx}" y2="{by}" stroke="{col}" stroke-width="{w}"/>\n')
    f.write("</svg>\n")
