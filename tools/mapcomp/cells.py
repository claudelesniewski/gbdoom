"""Convex cell + portal graph from a DOOM map.

Each BSP subsector is a convex region. Its exact polygon is the map bounding
box clipped by every ancestor partition line and by its own segs' lines.
Polygon edges are then split into pieces that are either
  WALL    - a one-sided seg, or boundary with nothing on the other side
  PORTAL  - a two-sided seg or an implicit (BSP split) edge, leading to a
            neighbouring cell
Optionally, adjacent cells of the same sector are merged while the union
stays convex, which reduces the number of portals the renderer must cross.

Coordinates follow DOOM: y up, the sector lies on the RIGHT of a seg, so
cell polygons are clockwise and every edge has the cell on its right.
"""
import math
from wad import NF_SUBSECTOR

EPS = 1e-3

WALL, PORTAL = 0, 1


def cross(ax, ay, bx, by):
    return ax * by - ay * bx


def clip(poly, ox, oy, dx, dy, keep_right):
    """Keep the part of poly on the right (keep_right) or left of line o+t*d."""
    s = 1.0 if keep_right else -1.0
    out = []
    n = len(poly)
    for i in range(n):
        p = poly[i]
        q = poly[(i + 1) % n]
        fp = s * cross(dx, dy, p[0] - ox, p[1] - oy)   # <= 0 means inside
        fq = s * cross(dx, dy, q[0] - ox, q[1] - oy)
        if fp <= EPS:
            out.append(p)
        if (fp < -EPS and fq > EPS) or (fp > EPS and fq < -EPS):
            t = fp / (fp - fq)
            out.append((p[0] + t * (q[0] - p[0]), p[1] + t * (q[1] - p[1])))
    # drop near-duplicate points
    res = []
    for p in out:
        if not res or abs(p[0] - res[-1][0]) > EPS or abs(p[1] - res[-1][1]) > EPS:
            res.append(p)
    if len(res) > 1 and abs(res[0][0] - res[-1][0]) <= EPS and abs(res[0][1] - res[-1][1]) <= EPS:
        res.pop()
    return res


def area2(poly):
    a = 0.0
    for i in range(len(poly)):
        p, q = poly[i], poly[(i + 1) % len(poly)]
        a += p[0] * q[1] - q[0] * p[1]
    return a


def subsector_polygons(m):
    xs = [v.x for v in m.vertexes]
    ys = [v.y for v in m.vertexes]
    box = [(min(xs) - 64, max(ys) + 64), (max(xs) + 64, max(ys) + 64),
           (max(xs) + 64, min(ys) - 64), (min(xs) - 64, min(ys) - 64)]   # clockwise
    polys = [None] * len(m.subsectors)

    def walk(child, poly):
        if child & NF_SUBSECTOR:
            ss = child & ~NF_SUBSECTOR
            sub = m.subsectors[ss]
            for k in range(sub.count):
                sg = m.segs[sub.first + k]
                a, b = m.vertexes[sg.v1], m.vertexes[sg.v2]
                poly = clip(poly, a.x, a.y, b.x - a.x, b.y - a.y, True)
            polys[ss] = poly
            return
        nd = m.nodes[child]
        walk(nd.children[0], clip(poly, nd.x, nd.y, nd.dx, nd.dy, True))
        walk(nd.children[1], clip(poly, nd.x, nd.y, nd.dx, nd.dy, False))

    walk(len(m.nodes) - 1, box)
    return polys


def _collinear(a, b, p):
    """Distance of p from the line through a,b."""
    dx, dy = b[0] - a[0], b[1] - a[1]
    L = math.hypot(dx, dy)
    return abs(cross(dx, dy, p[0] - a[0], p[1] - a[1])) / L


def _param(a, b, p):
    dx, dy = b[0] - a[0], b[1] - a[1]
    return ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / (dx * dx + dy * dy)


class Piece:
    __slots__ = ("a", "b", "kind", "nbr", "seg", "front", "back")

    def __init__(self, a, b, kind, nbr, seg, front, back):
        self.a, self.b, self.kind, self.nbr = a, b, kind, nbr
        self.seg, self.front, self.back = seg, front, back


class Cell:
    def __init__(self, idx, sector, pieces):
        self.idx, self.sector, self.pieces = idx, sector, pieces


def build_cells(m, line_tol=0.05):
    polys = subsector_polygons(m)
    ncell = len(polys)
    sectors = [m.subsector_sector(i) for i in range(ncell)]
    edges = []  # (cell, a, b)
    for c, poly in enumerate(polys):
        if len(poly) < 3 or abs(area2(poly)) < 1.0:
            continue
        if area2(poly) > 0:     # make clockwise
            poly.reverse()
        for i in range(len(poly)):
            edges.append((c, poly[i], poly[(i + 1) % len(poly)]))

    # spatial hash of edges by rounded line to speed up neighbour search
    cells = []
    by_cell = {}
    for e in edges:
        by_cell.setdefault(e[0], []).append(e)

    for c in range(ncell):
        pieces = []
        sub = m.subsectors[c]
        segs = [m.segs[sub.first + k] for k in range(sub.count)]
        for (_, a, b) in by_cell.get(c, []):
            L = math.hypot(b[0] - a[0], b[1] - a[1])
            if L < EPS:
                continue
            cuts = {0.0, 1.0}
            nbrs = []
            for (c2, a2, b2) in edges:
                if c2 == c:
                    continue
                if _collinear(a, b, a2) > line_tol or _collinear(a, b, b2) > line_tol:
                    continue
                t1, t2 = _param(a, b, b2), _param(a, b, a2)   # opposite direction
                if t1 >= t2:
                    continue
                lo, hi = max(0.0, t1), min(1.0, t2)
                if (hi - lo) * L > EPS:
                    nbrs.append((lo, hi, c2))
                    cuts.update((lo, hi))
            segcov = []
            for sg in segs:
                va, vb = m.vertexes[sg.v1], m.vertexes[sg.v2]
                pa, pb = (va.x, va.y), (vb.x, vb.y)
                if _collinear(a, b, pa) > line_tol or _collinear(a, b, pb) > line_tol:
                    continue
                t1, t2 = _param(a, b, pa), _param(a, b, pb)
                if t1 >= t2:
                    continue
                lo, hi = max(0.0, t1), min(1.0, t2)
                if (hi - lo) * L > EPS:
                    segcov.append((lo, hi, sg))
                    cuts.update((lo, hi))
            cuts = sorted(cuts)
            for i in range(len(cuts) - 1):
                lo, hi = cuts[i], cuts[i + 1]
                if (hi - lo) * L < EPS:
                    continue
                mid = (lo + hi) / 2
                nbr = next((n for (l, h, n) in nbrs if l <= mid <= h), None)
                sg = next((s for (l, h, s) in segcov if l <= mid <= h), None)
                pa = (a[0] + lo * (b[0] - a[0]), a[1] + lo * (b[1] - a[1]))
                pb = (a[0] + hi * (b[0] - a[0]), a[1] + hi * (b[1] - a[1]))
                front = sectors[c]
                if sg is not None:
                    f, bk = m.seg_sectors(sg)
                    if bk is None or nbr is None:
                        pieces.append(Piece(pa, pb, WALL, -1, sg, f, None))
                    else:
                        pieces.append(Piece(pa, pb, PORTAL, nbr, sg, f, bk))
                elif nbr is not None:
                    pieces.append(Piece(pa, pb, PORTAL, nbr, None, front, sectors[nbr]))
                else:
                    pieces.append(Piece(pa, pb, WALL, -1, None, front, None))
        cells.append(Cell(c, sectors[c], pieces))
    return cells


def _is_convex(pts):
    n = len(pts)
    for i in range(n):
        p, q, r = pts[i], pts[(i + 1) % n], pts[(i + 2) % n]
        if cross(q[0] - p[0], q[1] - p[1], r[0] - q[0], r[1] - q[1]) > 1e-2:   # left turn = reflex for CW
            return False
    return True


def merge_cells(cells, max_pieces=24):
    """Greedily merge neighbouring same-sector cells joined by implicit portals."""
    alive = {c.idx: c for c in cells}
    changed = True
    while changed:
        changed = False
        for ci in sorted(alive):
            if ci not in alive:
                continue
            A = alive[ci]
            for p in A.pieces:
                if p.kind != PORTAL or p.seg is not None or p.nbr not in alive or p.nbr == ci:
                    continue
                B = alive[p.nbr]
                if B.sector != A.sector:
                    continue
                merged = _try_union(A, B)
                if merged is None or len(merged) > max_pieces:
                    continue
                A.pieces = merged
                del alive[B.idx]
                for C in alive.values():          # redirect references to B
                    for q in C.pieces:
                        if q.nbr == B.idx:
                            q.nbr = A.idx
                changed = True
                break
    # renumber
    order = sorted(alive)
    remap = {old: new for new, old in enumerate(order)}
    out = []
    for old in order:
        c = alive[old]
        for q in c.pieces:
            if q.nbr >= 0:
                q.nbr = remap[q.nbr]
        c.idx = remap[old]
        out.append(c)
    return out


def _try_union(A, B):
    """Union of two cells sharing a contiguous chain of portal pieces, if convex."""
    na, nb = len(A.pieces), len(B.pieces)
    sa = [i for i, p in enumerate(A.pieces) if p.kind == PORTAL and p.nbr == B.idx]
    sb = [i for i, p in enumerate(B.pieces) if p.kind == PORTAL and p.nbr == A.idx]
    if not sa or not sb or any(A.pieces[i].seg is not None for i in sa) or \
            any(B.pieces[i].seg is not None for i in sb):
        return None
    # rotate so the shared chain is at the end of A and the start of B... find runs
    def run_start(idx, n):
        s = set(idx)
        starts = [i for i in idx if (i - 1) % n not in s]
        return starts[0] if len(starts) == 1 else None
    ra, rb = run_start(sa, na), run_start(sb, nb)
    if ra is None or rb is None:
        return None
    restA = [A.pieces[(ra + len(sa) + k) % na] for k in range(na - len(sa))]
    restB = [B.pieces[(rb + len(sb) + k) % nb] for k in range(nb - len(sb))]
    # shared chain endpoints must coincide
    a_end, b_start = restA[-1].b, restB[0].a
    b_end, a_start = restB[-1].b, restA[0].a
    if math.dist(a_end, b_start) > 0.1 or math.dist(b_end, a_start) > 0.1:
        return None
    pieces = restA + restB
    if not _is_convex([p.a for p in pieces]):
        return None
    for p in restB:   # pieces of B now belong to A
        pass
    return pieces


def plain_sectors(m):
    """Sectors whose look never changes: no special or tag of their own, and not moved by a
    line special (doors, lifts, floors)."""
    fixed = {i for i, s in enumerate(m.sectors) if s.special == 0 and s.tag == 0}
    for ld in m.linedefs:
        if ld.special:
            fixed -= {i for i, s in enumerate(m.sectors) if ld.tag and s.tag == ld.tag}
            if ld.left != -1:
                fixed.discard(m.sidedefs[ld.left].sector)
    return fixed


def render_alike(m, a, b, plain):
    """Do plain sectors a and b paint the same colours on either side of a line between them?
    They have the same floor height, light row and floor material, and the same ceiling height,
    or sky on both sides (the sky's colour is the same at any height, and a sky-to-sky portal
    draws no upper wall). Then the renderer passes the window on through the portal without
    drawing it, as through a cut; each side keeps its own sector, so its walls keep their own
    heights. Between two sky sectors this differs slightly from drawing the portal: its top edge
    at the lower sky's height no longer hides taller walls beyond it (in 4 % of views, at most
    92 pixels, on the console E1M1)."""
    A, B = m.sectors[a], m.sectors[b]
    sky = A.ceilpic == "F_SKY1", B.ceilpic == "F_SKY1"
    return (a in plain and b in plain and A.floor == B.floor and A.light >> 3 == B.light >> 3
            and _flatcolor(A.floorpic) == _flatcolor(B.floorpic)
            and (all(sky) or not any(sky) and A.ceil == B.ceil))


def export(m, cells, path):
    """Plain-text export for the C reference renderer. A piece's seg field is 1 for a piece of
    a linedef and 0 for a cut; 2 marks a linedef's portal between sectors that render alike
    (render_alike), which the renderers treat as implicit."""
    plain = plain_sectors(m)
    with open(path, "w") as f:
        f.write(f"sectors {len(m.sectors)}\n")
        for s in m.sectors:
            f.write(f"{s.floor} {s.ceil} {s.light} {1 if s.ceilpic == 'F_SKY1' else 0} "
                    f"{_flatcolor(s.floorpic)} {_flatcolor(s.ceilpic)}\n")
        f.write(f"cells {len(cells)}\n")
        for c in cells:
            f.write(f"cell {c.sector} {len(c.pieces)}\n")
            for p in c.pieces:
                ld = m.linedefs[p.seg.linedef] if p.seg is not None else None
                flags = ld.flags if ld else 0
                back = p.back if p.back is not None else -1
                seg = 0 if p.seg is None else 1
                if seg and p.kind == PORTAL and back != p.front and render_alike(m, p.front, back, plain):
                    seg = 2
                f.write(f"{p.a[0]:.4f} {p.a[1]:.4f} {p.b[0]:.4f} {p.b[1]:.4f} {p.kind} {p.nbr} "
                        f"{p.front} {back} {seg} {flags}\n")
        f.write(f"nodes {len(m.nodes)}\n")
        for n in m.nodes:
            f.write(f"{n.x} {n.y} {n.dx} {n.dy} {n.children[0]} {n.children[1]}\n")
        f.write(f"things {len(m.things)}\n")
        for t in m.things:
            f.write(f"{t.x} {t.y} {t.angle} {t.type} {t.flags}\n")
        sp = specials(m)
        f.write(f"specials {len(sp)}\n")
        for r in sp:
            f.write(" ".join(map(str, r)) + "\n")
        tx = [walltex(m, p) for c in cells for p in c.pieces]
        f.write(f"walltex {len(tx)}\n")
        for r in tx:
            f.write(" ".join(map(str, r)) + "\n")
        f.write(f"flats {len(m.sectors)}\n")       # each sector's floor and ceiling flat
        for s in m.sectors:
            f.write(f"{s.floorpic} {s.ceilpic}\n")


def walltex(m, p):
    """A piece's wall textures (upper, mid, lower; - for none), the texture column at its
    start (DOOM's: distance from the side's first vertex plus the sidedef's x offset), the
    sidedef's y offset and the linedef's flags (pegging, bits 3 and 4)."""
    if p.seg is None:
        return ("-", "-", "-", 0, 0, 0)
    ld = m.linedefs[p.seg.linedef]
    sd = m.sidedefs[ld.left if p.seg.side else ld.right]
    v = m.vertexes[ld.v2 if p.seg.side else ld.v1]
    u0 = round(math.hypot(p.a[0] - v.x, p.a[1] - v.y)) + sd.xoff
    return (sd.upper or "-", sd.mid or "-", sd.lower or "-", u0, sd.yoff, ld.flags)


MOVERLINES = {36: (0, 0), 88: (1, 1)}   # line special: (mover kind, works again)
LIGHTKINDS = {1: 0, 8: 1, 12: 2}        # sector special: light kind


def specials(m):
    """What the game hard-codes per map, from the WAD (gbrender.World reads it back):
    mover SECTOR KIND: moving floors, kind 0 lowers once (line special 36, W1 turbo lower),
    kind 1 is a platform (88, WR down-wait-up); in kind, then sector order.
    trigger LINE AX AY BX BY MOVER REPEAT: the walk-over lines that start them.
    light SECTOR KIND: light effects, kind 0 blinks (sector special 1), 1 glows (8), 2 strobes (12).
    exit AX AY BX BY: the exit switch (line special 11). start X Y ANGLE: player 1's start."""
    out, mv, trig = [], [], []
    for i, ld in enumerate(m.linedefs):
        if ld.special in MOVERLINES:
            kind, rep = MOVERLINES[ld.special]
            for s, sec in enumerate(m.sectors):
                if sec.tag == ld.tag and (s, kind) not in mv:
                    mv.append((s, kind))
            trig.append((i, ld, kind, rep))
    mv.sort(key=lambda t: (t[1], t[0]))
    out += [("mover", s, kind) for s, kind in mv]
    tr = []
    for i, ld, kind, rep in trig:
        a, b = m.vertexes[ld.v1], m.vertexes[ld.v2]
        for k, (s, kd) in enumerate(mv):
            if kd == kind and m.sectors[s].tag == ld.tag:
                tr.append(("trigger", i, a.x, a.y, b.x, b.y, k, rep))
    out += sorted(tr, key=lambda t: (t[6], t[1]))     # in mover order
    out += [("light", s, LIGHTKINDS[sec.special]) for s, sec in enumerate(m.sectors)
            if sec.special in LIGHTKINDS]
    for ld in m.linedefs:
        if ld.special == 11:
            a, b = m.vertexes[ld.v1], m.vertexes[ld.v2]
            out.append(("exit", a.x, a.y, b.x, b.y))
    t = next(t for t in m.things if t.type == 1)
    out.append(("start", t.x, t.y, t.angle))
    return out


def _flatcolor(name):
    """Coarse material class for colouring flats (refined later)."""
    if name.startswith("NUKAGE"):
        return 1
    if name == "F_SKY1":
        return 2
    return 0
