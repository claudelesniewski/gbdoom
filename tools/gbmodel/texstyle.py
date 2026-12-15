"""Wall line styles (tools/mapcomp/texlines.txt) as the renderer uses them.

A style is a texture's dark horizontal lines (texture rows y, repeating every 128 units, as
DOOM's do) and vertical seams (texture columns x, repeating every WIDTH). Each line gets a
level-of-detail threshold: it is drawn while the wall's depth bucket (16 log2 z, the one that
picks the wall's shade) is at most thr. Lines are ranked by strength; a line's gap is its
distance to the nearest stronger line (the strongest: the period), and it is kept while that
gap is at least MINR rows (MINC columns for seams, at 40 columns per unit of depth). So the
lines drawn are never closer than that, and the strong ones last longest.
"""
import math
import os

PERIOD = 128                     # texture rows repeat every 128 units
PCAP = 4                         # lines per wall part (its strongest)
MINR, MINC = 3, 3                # LOD: rows / columns between lines
DEFAULT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "mapcomp", "texlines.txt")


class Style:
    __slots__ = ("name", "w", "h", "hl", "vs")

    def __init__(self, name, w, h, hl, vs):
        self.name, self.w, self.h = name, w, h
        self.hl = hl             # [(y, thr)] by y
        self.vs = vs             # [(x, thr)] by x


def _thr(items, n, k, m):
    """[(pos, thr)] sorted by pos for [(pos, strength)] cyclic with period n; k = rows
    (columns) per unit at depth 1, m = the least rows (columns) between lines."""
    order = sorted(range(len(items)), key=lambda i: (-items[i][1], items[i][0]))
    out = []
    for j, i in enumerate(order):
        gap = n
        for i2 in order[:j]:
            d = abs(items[i][0] - items[i2][0]) % n
            gap = min(gap, d, n - d)
        z = gap * k / m                                     # the deepest depth that keeps it
        thr = 0 if z < 1 else min(255, int(16 * math.log2(z)))
        out.append((items[i][0], thr))
    return sorted(out)


def load(path=DEFAULT):
    raw, alias = {}, {}
    for line in open(path):
        f = line.split()
        if not f or f[0].startswith("#"):
            continue
        if f[1] == "=":
            alias[f[0]] = f[2]
            continue
        name, w, h = f[0], int(f[1]), int(f[2])
        k = f.index("v")
        hl = [(int(a), float(b)) for a, b in (t.split(":") for t in f[4:k])]
        vs = [(int(a), float(b)) for a, b in (t.split(":") for t in f[k + 1:])]
        raw[name] = Style(name, w, h, _thr(hl, PERIOD, 80, MINR), _thr(vs, w, 40, MINC))
    for a, b in alias.items():
        if b in raw:
            s = raw[b]
            raw[a] = Style(a, s.w, s.h, s.hl, s.vs)
    return raw


# Wall parts. A part is (style, anchor, off): its texture's row 0 is at height anchor + off,
# anchor 0: the front sector's ceiling, 1: its floor, 2: the back sector's ceiling, 3: its floor
# (the current heights: doors and lifts move their lines). DOOM's pegging (linedef flags):
#   mid    top at the front ceiling; lower unpegged (16): bottom at the front floor
#   upper  bottom at the back ceiling; upper unpegged (8): top at the front ceiling
#   lower  top at the back floor; lower unpegged (16): as if from the front ceiling
FCEIL, FFLOOR, BCEIL, BFLOOR = range(4)


def parts(styles, tex):
    """tex: a piece's (upper, mid, lower, u0, yoff, flags) or None ->
    (mid, upper, lower, u0) with each part a (Style, anchor, off) or None."""
    if tex is None:
        return None, None, None, 0
    up, mid, lo, u0, yoff, fl = tex

    def part(name, anchor, base):
        s = styles.get(name)
        if s is None or not (s.hl or s.vs):
            return None
        return (s, anchor, (s.h if base else 0) + yoff)
    pm = part(mid, FFLOOR, True) if fl & 16 else part(mid, FCEIL, False)
    pu = part(up, FCEIL, False) if fl & 8 else part(up, BCEIL, True)
    pl = part(lo, FCEIL, False) if fl & 16 else part(lo, BFLOOR, False)
    return pm, pu, pl, u0


def line_fracs(s, lo, hi, R):
    """[(f, thr)] of style s's lines on a part between heights lo and hi with texture row 0 at
    height R: every height h = R - y (mod 128) strictly inside (lo, hi), at
    f = round(32 (hi - h) / (hi - lo)) (halves up), kept if 1 <= f <= 31; by f, the strongest
    thr where two meet; at most PCAP, the strongest."""
    H = hi - lo
    out = {}
    if H <= 0:
        return []
    for y, t in s.hl:
        h = R - y + PERIOD * ((hi - (R - y)) // PERIOD)      # the highest at or below hi
        if h == hi:
            h -= PERIOD
        while h > lo:
            q, r = divmod(32 * (hi - h), H)
            q += 2 * r >= H
            if 1 <= q <= 31:
                out[q] = max(out.get(q, 0), t)
            h -= PERIOD
    out = sorted(out.items())
    if len(out) > PCAP:                                      # the strongest PCAP
        keep = sorted(out, key=lambda ft: (-ft[1], ft[0]))[:PCAP]
        out = sorted(keep)
    return out


def seam_dists(s, u0, length):
    """[(d, thr)] of style s's seams along a piece of this length starting at texture column
    u0: d = (x - u0) mod w + n w, 0 <= d <= length, by d."""
    out = []
    for x, t in s.vs:
        d = (x - u0) % s.w
        while d <= length:
            out.append((d, t))
            d += s.w
    return sorted(out)


def piece_lists(W):
    """p.tx = (part 1, part 2) per piece, each None or (lines [(f, thr)], seams [(d, thr)]):
    part 1 a wall's mid texture or a portal's upper one (a closed door is drawn as a wall with
    it), part 2 a portal's lower one. Lines are fixed fractions of the part, so a part whose
    heights move (doors' ceilings, moving floors) gets none. Call with the doors closed, as in
    the map (closed sectors are the doors)."""
    dyn = {(s, 1) for s, sec in enumerate(W.sectors) if sec[1] <= sec[0]}
    dyn |= {(s, 0) for s, kind in W.movers}
    for sec, ps in W.cells:
        F = W.sectors[sec]
        for p in ps:
            pm, pu, pl, u0 = p.parts
            implicit = p.kind == 1 and (p.isseg == 2 or not p.isseg and p.back == sec)
            if implicit:
                p.tx = (None, None)
                continue
            h = {(sec, 0): F[0], (sec, 1): F[1]}
            anchors = [(sec, 1), (sec, 0)]
            if p.kind == 1:
                B = W.sectors[p.back]
                h[(p.back, 0)], h[(p.back, 1)] = B[0], B[1]
                anchors += [(p.back, 1), (p.back, 0)]
                hc = (p.back, 1) if F[3] and B[3] else (sec, 1)
                spans = [(pu, (p.back, 1), hc), (pl, (sec, 0), (p.back, 0))]
            else:
                spans = [(pm, (sec, 0), (sec, 1)), (None, None, None)]
            tx = []
            for part, lo, hi in spans:
                if part is None:
                    tx.append(None)
                    continue
                s, anchor, off = part
                a = anchors[anchor]
                L = [] if {lo, hi, a} & dyn else line_fracs(s, h[lo], h[hi], h[a] + off)
                S = seam_dists(s, u0, p.length)
                tx.append((L, S) if L or S else None)
            p.tx = tuple(tx)
