"""Convex cells straight from the sectors' linedef outlines, without the BSP.

Each sector's region (its outline loops, with holes) is cut into convex faces by straight cuts
from its reflex vertices, each running until it meets the outline. All cuts are parallel to one
direction (DIRS: vertical, horizontal or diagonal), or come in two crossing sets (vertical and
horizontal). The faces are then merged back into as few convex cells as possible.

The direction decides which views a sector's internal portals split into several windows, so
each sector gets the one that is cheapest for the renderer over many poses (choose.py).
Compared with the BSP leftovers (cells.py), the cells are fewer and need no BSP split points,
and there are no gaps between subsectors ("void" walls).

All geometry is exact (integers and Fractions) until the cells are written. A cut that ends on
a diagonal line ends at a fractional point; it is rounded to an integer along the cut, towards
the cut's reflex vertex, so the cell on the far side of that line only gets a slight bulge.

Output: the same Cell/Piece objects as cells.py (Piece.seg is a linedef stand-in), so
cells.export writes the usual .cells file.
"""
import collections
import math
from fractions import Fraction as Fr

from cells import WALL, PORTAL, Piece, Cell


class LineSide:
    """Stands in for a seg in cells.export: only .linedef is read."""
    __slots__ = ("linedef", "side")

    def __init__(self, linedef, side):
        self.linedef, self.side = linedef, side


def cross(ax, ay, bx, by):
    return ax * by - ay * bx


def sector_edges(m, internal_same=True):
    """Per sector, its outline as directed edges (P, Q, linedef, side, back sector or None),
    with the sector on the right. A two-sided line with the same sector on both sides is
    dropped when internal_same: it bounds nothing (E1M1 has six, impassable lines in one room)."""
    out = {s: [] for s in range(len(m.sectors))}
    V = [(v.x, v.y) for v in m.vertexes]
    for i, ld in enumerate(m.linedefs):
        fs = m.sidedefs[ld.right].sector
        bs = m.sidedefs[ld.left].sector if ld.left != -1 else None
        if internal_same and bs == fs:
            continue
        out[fs].append((V[ld.v1], V[ld.v2], i, 0, bs))
        if bs is not None:
            out[bs].append((V[ld.v2], V[ld.v1], i, 1, fs))
    return out


def _ang(dx, dy):
    return math.atan2(float(dy), float(dx))


def _same_dir(a, b):
    return cross(a[0], a[1], b[0], b[1]) == 0 and a[0] * b[0] + a[1] * b[1] > 0


def _next_rule(r, cands):
    """Among outgoing directions cands [(dx, dy, item)], the one with the smallest positive
    counter-clockwise angle from direction r (the reverse of the incoming edge): following it
    keeps the face on the right."""
    a0 = _ang(*r)
    best, bk = None, None
    for dx, dy, item in cands:
        if cross(r[0], r[1], dx, dy) == 0 and r[0] * dx + r[1] * dy > 0:
            a = 2 * math.pi                       # straight back: last resort
        else:
            a = (_ang(dx, dy) - a0) % (2 * math.pi)
            if a == 0:
                a = 2 * math.pi
        if bk is None or a < bk:
            best, bk = item, a
    return best


def trace_faces(halfedges):
    """halfedges: list of (P, Q). Returns faces (lists of points), each with the region on the
    right, following _next_rule at every vertex."""
    outs = {}
    for k, (P, Q) in enumerate(halfedges):
        outs.setdefault(P, []).append(k)
    used = [False] * len(halfedges)
    faces = []
    for k0 in range(len(halfedges)):
        if used[k0]:
            continue
        face, k = [], k0
        while not used[k]:
            used[k] = True
            P, Q = halfedges[k]
            face.append(P)
            r = (P[0] - Q[0], P[1] - Q[1])
            k = _next_rule(r, [(halfedges[j][1][0] - Q[0], halfedges[j][1][1] - Q[1], j) for j in outs[Q]])
        assert k == k0, "face did not close"
        faces.append(face)
    return faces


def drop_collinear(poly):
    out = list(poly)
    changed = True
    while changed and len(out) > 3:
        changed = False
        for i in range(len(out)):
            p, q, r = out[i - 1], out[i], out[(i + 1) % len(out)]
            if cross(q[0] - p[0], q[1] - p[1], r[0] - q[0], r[1] - q[1]) == 0:
                del out[i]
                changed = True
                break
    return out


def is_convex(poly):
    n = len(poly)
    for i in range(n):
        p, q, r = poly[i - 1], poly[i], poly[(i + 1) % n]
        if cross(q[0] - p[0], q[1] - p[1], r[0] - q[0], r[1] - q[1]) > 0:
            return False
    return True


def area2(poly):
    return sum(poly[i - 1][0] * poly[i][1] - poly[i][0] * poly[i - 1][1] for i in range(len(poly)))


def decompose(edges, cutdirs):
    """Convex faces of one sector's region. edges: outline (P, Q, ...); cutdirs: directions
    (ux, uy) of the cuts; with two, both sets of cuts are made and they cross. Returns (faces,
    steiner): steiner maps each fractional cut end to the integer point it is rounded to."""
    bnd = [(e[0], e[1]) for e in edges]
    loops = trace_faces(bnd)                     # pairs each vertex's in and out edges
    cuts = set()
    steiner = {}
    for u, loop in ((u, loop) for u in cutdirs for loop in loops):
        n = len(loop)
        for i in range(n):
            p, v, q = loop[i - 1], loop[i], loop[(i + 1) % n]
            ein = (v[0] - p[0], v[1] - p[1])
            eout = (q[0] - v[0], q[1] - v[1])
            if cross(ein[0], ein[1], eout[0], eout[1]) <= 0:
                continue                         # convex or straight
            r = (-ein[0], -ein[1])
            a0, aout = _ang(*r), (_ang(*eout) - _ang(*r)) % (2 * math.pi)
            for w in (u, (-u[0], -u[1])):
                if _same_dir(w, r) or _same_dir(w, eout):
                    continue                     # along an outline edge
                aw = (_ang(*w) - a0) % (2 * math.pi)
                if not 0 < aw < aout:
                    continue
                H = _shoot(v, w, bnd)
                cuts.add((v, H) if v < H else (H, v))
                if not (float(H[0]).is_integer() and float(H[1]).is_integer()):
                    # round along the cut, towards v
                    hx = math.floor(H[0]) if v[0] < H[0] else math.ceil(H[0])
                    hy = math.floor(H[1]) if v[1] < H[1] else math.ceil(H[1])
                    steiner[H] = (hx, hy)
    # split outline edges at cut ends
    ends = {p for c in cuts for p in c}
    half = []
    for P, Q in bnd:
        on = sorted((_t(P, Q, X), X) for X in ends if X != P and X != Q and _on_open(P, Q, X))
        pts = [P] + [X for _, X in on] + [Q]
        half += list(zip(pts, pts[1:]))
    for A, B in cuts:
        on = set()
        for C, D in cuts:
            X = _cross_point(A, B, C, D)
            if X is not None:
                on.add(X)
        on = sorted((_t(A, B, X), X) for X in on if X != A and X != B and _on_open(A, B, X))
        pts = [A] + [X for _, X in on] + [B]
        for P, Q in zip(pts, pts[1:]):
            half += [(P, Q), (Q, P)]
    faces = trace_faces(half)
    for f in faces:
        assert is_convex(f) and area2(f) < 0, ("face not convex", f)
    return faces, steiner


def _cross_point(A, B, C, D):
    """The point where segments AB and CD meet (an end of one on the other included), or None."""
    r, q = (B[0] - A[0], B[1] - A[1]), (D[0] - C[0], D[1] - C[1])
    den = cross(r[0], r[1], q[0], q[1])
    if den == 0:
        return None
    t = Fr(cross(C[0] - A[0], C[1] - A[1], q[0], q[1]), den)
    u = Fr(cross(C[0] - A[0], C[1] - A[1], r[0], r[1]), den)
    if 0 <= t <= 1 and 0 <= u <= 1:
        X = (A[0] + t * r[0], A[1] + t * r[1])
        assert float(X[0]).is_integer() and float(X[1]).is_integer(), ('fractional crossing', X)
        return (int(X[0]), int(X[1]))
    return None


def _t(P, Q, X):
    dx, dy = Q[0] - P[0], Q[1] - P[1]
    return Fr((X[0] - P[0]) * dx + (X[1] - P[1]) * dy, dx * dx + dy * dy)


def _on_open(P, Q, X):
    if cross(Q[0] - P[0], Q[1] - P[1], X[0] - P[0], X[1] - P[1]) != 0:
        return False
    t = _t(P, Q, X)
    return 0 < t < 1


def _shoot(v, w, bnd):
    """Nearest point where the ray v + t w (t > 0) meets the outline."""
    best = None
    for P, Q in bnd:
        dx, dy = Q[0] - P[0], Q[1] - P[1]
        den = cross(w[0], w[1], dx, dy)
        if den == 0:
            if cross(w[0], w[1], P[0] - v[0], P[1] - v[1]) != 0:
                continue                         # parallel, not on the ray's line
            ts = [Fr((X[0] - v[0]) * w[0] + (X[1] - v[1]) * w[1], w[0] * w[0] + w[1] * w[1]) for X in (P, Q)]
            ts = [t for t in ts if t > 0]
            if not ts:
                continue
            t = min(ts)
        else:
            t = Fr(cross(P[0] - v[0], P[1] - v[1], dx, dy), den)
            s = Fr(cross(P[0] - v[0], P[1] - v[1], w[0], w[1]), den)
            if t <= 0 or s < 0 or s > 1:
                continue
        if best is None or t < best:
            best = t
    assert best is not None, ("ray escapes", v, w)
    return (v[0] + best * w[0], v[1] + best * w[1])


def _perim(poly):
    return sum(math.dist(P, Q) for P, Q in _hedges(poly))


def merge_faces(faces, max_pieces=32, max_groups=3000, max_nodes=100000):
    """Merge faces into as few convex cells as possible: every connected group of faces with a
    convex union is listed, then an exact cover with the fewest groups is searched, and among
    those the one that removes the most cut length. Falls back to greedy merging when there
    are too many groups."""
    faces = [drop_collinear(f) for f in faces]
    n = len(faces)
    if n == 1:
        return faces
    adj = {i: [j for j in range(n) if j != i and shared_len(faces[i], faces[j]) > 0] for i in range(n)}
    groups = {frozenset([i]): faces[i] for i in range(n)}
    frontier = list(groups)
    while frontier:
        nf = []
        for g in frontier:
            for i in g:
                for j in adj[i]:
                    g2 = g | {j}
                    if j in g or g2 in groups:
                        continue
                    u = union(groups[g], faces[j])
                    if u is not None and len(u) <= max_pieces:
                        groups[g2] = u
                        nf.append(g2)
        frontier = nf
        if len(groups) > max_groups:
            return merge_greedy(faces, max_pieces)
    perim = [_perim(f) for f in faces]
    gain = {g: (sum(perim[i] for i in g) - _perim(u)) / 2 for g, u in groups.items()}
    by = {i: sorted((g for g in groups if i in g), key=lambda g: (-len(g), -gain[g])) for i in range(n)}
    best = [n + 1, 0, None]
    nodes = [0]

    def dfs(cov, chosen, k, gsum):
        nodes[0] += 1
        if nodes[0] > max_nodes:
            return
        if k > best[0] or (k == best[0] and gsum <= best[1]):
            if k >= best[0]:
                return
        rest = [i for i in range(n) if i not in cov]
        if not rest:
            if k < best[0] or gsum > best[1]:
                best[:] = [k, gsum, list(chosen)]
            return
        if k + 1 > best[0]:
            return
        i = min(rest, key=lambda i: len(by[i]))
        for g in by[i]:
            if not (g & cov):
                chosen.append(g)
                dfs(cov | g, chosen, k + 1, gsum + gain[g])
                chosen.pop()
    dfs(frozenset(), [], 0, 0.0)
    if nodes[0] > max_nodes:
        return merge_greedy(faces, max_pieces)
    return [groups[g] for g in best[2]]


def merge_greedy(faces, max_pieces=32):
    """Greedily merge faces that share a cut while the union stays convex. Merges that remove
    the longest shared cut go first."""
    while True:
        best = None
        for i in range(len(faces)):
            for j in range(i + 1, len(faces)):
                u = union(faces[i], faces[j])
                if u is None or len(u) > max_pieces:
                    continue
                L = shared_len(faces[i], faces[j])
                if best is None or L > best[0]:
                    best = (L, i, j, u)
        if best is None:
            return faces
        _, i, j, u = best
        faces = [f for k, f in enumerate(faces) if k not in (i, j)] + [u]


def _hedges(poly):
    return [(poly[k], poly[(k + 1) % len(poly)]) for k in range(len(poly))]


def _split_at(poly, pts):
    """poly with every point of pts that lies inside one of its edges inserted."""
    out = []
    for P, Q in _hedges(poly):
        on = sorted((_t(P, Q, X), X) for X in pts if X != P and X != Q and _on_open(P, Q, X))
        out += [P] + [X for _, X in on]
    return out


def shared_len(A, B):
    A2, B2 = _split_at(A, set(B)), _split_at(B, set(A))
    eb = set(_hedges(B2))
    return sum(math.dist(P, Q) for P, Q in _hedges(A2) if (Q, P) in eb)


def union(A, B):
    """Union of two convex polygons sharing part of an edge, if it is convex, else None."""
    A2, B2 = _split_at(A, set(B)), _split_at(B, set(A))
    ea, eb = _hedges(A2), _hedges(B2)
    sb = set(eb)
    shared = {(P, Q) for P, Q in ea if (Q, P) in sb}
    if not shared:
        return None
    rest = [e for e in ea if e not in shared] + [e for e in eb if (e[1], e[0]) not in shared]
    nxt = {}
    for P, Q in rest:
        if P in nxt:
            return None
        nxt[P] = Q
    start = rest[0][0]
    poly, p = [start], nxt[start]
    while p != start:
        poly.append(p)
        if len(poly) > len(rest):
            return None
        p = nxt[p]
    if len(poly) != len(rest):
        return None                              # not a single loop
    poly = drop_collinear(poly)
    return poly if is_convex(poly) else None


# cut directions: x vertical (cuts across x), y horizontal, a and b diagonal
DIRS = {"x": [(0, 1)], "y": [(1, 0)], "a": [(1, 1)], "b": [(1, -1)], "g": [(0, 1), (1, 0)]}


def read_plan(spec):
    """Cut letters per sector: spec is one of DIRS for every sector, or a file of
    'sector letter' lines (sectors not listed: y; a missing file: all y)."""
    if spec in DIRS:
        return collections.defaultdict(lambda: spec)
    plan = collections.defaultdict(lambda: "y")
    try:
        for line in open(spec):
            f = line.split("#")[0].split()
            if f:
                assert f[1] in DIRS, line
                plan[int(f[0])] = f[1]
    except FileNotFoundError:
        pass
    return plan


def sector_cells(edges, letter, max_pieces=32):
    """(cell polygons, steiner) of one sector cut with DIRS[letter]."""
    faces, steiner = decompose(edges, DIRS[letter])
    return merge_faces(faces, max_pieces), steiner


def build(m, plan, internal_same=True, cache=None):
    """Cells of the whole map. plan[sector]: a key of DIRS. cache: a dict that keeps each
    sector's cells across calls."""
    sedges = sector_edges(m, internal_same)
    cache = {} if cache is None else cache
    cellpolys, steiner = [], {}
    for s in range(len(m.sectors)):
        if not sedges[s]:
            continue
        if (s, plan[s]) not in cache:
            cache[(s, plan[s])] = sector_cells(sedges[s], plan[s])
        polys, st = cache[(s, plan[s])]
        steiner.update(st)
        cellpolys += [(s, f) for f in polys]
    return assemble(m, cellpolys, sedges, steiner)


def assemble(m, cellpolys, sedges, steiner):
    """Pieces for exact cell polygons: split every edge where a neighbour's vertex lies on it,
    find each piece's neighbour and line, round to integers, merge collinear pieces that have
    the same neighbour and line type."""
    allpts = {p for _, poly in cellpolys for p in poly}
    polys = []
    for s, poly in cellpolys:
        xs = [p[0] for p in poly]
        ys = [p[1] for p in poly]
        box = (min(xs), max(xs), min(ys), max(ys))
        near = {p for p in allpts if box[0] <= p[0] <= box[1] and box[2] <= p[1] <= box[3]}
        near |= {e[k] for e in sedges[s] for k in (0, 1)}      # line ends: the line may change
        polys.append((s, _split_at(poly, near)))
    owner = {}
    for c, (s, poly) in enumerate(polys):
        for e in _hedges(poly):
            owner[e] = c
    rnd = lambda p: steiner.get(p, (int(p[0]), int(p[1])))
    cells = []
    for c, (s, poly) in enumerate(polys):
        pieces = []
        for P, Q in _hedges(poly):
            nbr = owner.get((Q, P), -1)
            line = next(((ld, side, bs) for (A, B, ld, side, bs) in sedges[s]
                         if _covers(A, B, P, Q)), None)
            if line is None:                     # a cut inside the sector
                assert nbr >= 0 and polys[nbr][0] == s, ("cut without a neighbour", P, Q)
                pc = Piece(rnd(P), rnd(Q), PORTAL, nbr, None, s, s)
            else:
                ld, side, bs = line
                if bs is None or nbr < 0:
                    pc = Piece(rnd(P), rnd(Q), WALL, -1, LineSide(ld, side), s, None)
                else:
                    assert polys[nbr][0] == bs
                    pc = Piece(rnd(P), rnd(Q), PORTAL, nbr, LineSide(ld, side), s, bs)
            if pc.a != pc.b:
                pieces.append(pc)
        cells.append(Cell(c, s, merge_pieces(pieces)))
    return cells


def _covers(A, B, P, Q):
    """Edge P->Q lies on outline edge A->B, same direction."""
    if cross(B[0] - A[0], B[1] - A[1], P[0] - A[0], P[1] - A[1]) != 0 or \
            cross(B[0] - A[0], B[1] - A[1], Q[0] - A[0], Q[1] - A[1]) != 0:
        return False
    tp, tq = _t(A, B, P), _t(A, B, Q)
    return 0 <= tp < tq <= 1


def merge_pieces(ps):
    """Join consecutive collinear pieces of the same kind, neighbour and back sector."""
    def same(p, q):
        return (p.kind == q.kind and p.nbr == q.nbr and p.back == q.back
                and (p.seg is None) == (q.seg is None)
                and cross(p.b[0] - p.a[0], p.b[1] - p.a[1], q.b[0] - q.a[0], q.b[1] - q.a[1]) == 0)
    ps = list(ps)
    changed = True
    while changed and len(ps) > 3:
        changed = False
        for i in range(len(ps)):
            j = (i + 1) % len(ps)
            if same(ps[i], ps[j]):
                ps[i].b = ps[j].b
                del ps[j]
                changed = True
                break
    return ps
