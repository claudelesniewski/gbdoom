"""Line styles for wall textures: the strongest dark rows and columns of each DOOM texture.

At the GBC's 80 x 96 the WAD's textures are noise, so walls are drawn flat with a few dark
lines instead: horizontal trims at texture rows and vertical seams at texture columns, both
repeating with the texture (the renderer: gbrender.Renderer, texstyle.py). This tool finds
them: a row (column) is dark when its mean luminance is LT standard deviations below the
texture's; runs of dark rows give one line at their centre, and lines closer than MG texels
merge. Each line keeps its strength (how dark, in standard deviations), which orders them
for the level of detail.

usage: texlines.py OUT.txt WAD [WAD...]   (later WADs override earlier ones)
The output is meant to be edited by hand: see the header it writes.
"""
import struct
import sys

from wad import Wad

LT, MG = 0.8, 12
ALIAS = {"STWAR01": "STARTAN3", "STWAR02": "STARG3", "COMTAL02": "COMPTALL"}   # console textures


def lump_any(ws, name):
    for w in reversed(ws):
        try:
            return w.lump_by_name(name)
        except KeyError:
            pass
    raise KeyError(name)


def textures(ws):
    """{name: rows of palette indices (None: transparent)}, PLAYPAL luminance."""
    pal = lump_any(ws, "PLAYPAL")[:768]
    lum = [0.299 * pal[3 * i] + 0.587 * pal[3 * i + 1] + 0.114 * pal[3 * i + 2] for i in range(256)]
    tex = {}
    for w in ws:
        try:
            pn, t1 = w.lump_by_name("PNAMES"), w.lump_by_name("TEXTURE1")
        except KeyError:
            continue
        names = [pn[4 + 8 * i:12 + 8 * i].split(b"\0")[0].decode().upper()
                 for i in range(struct.unpack_from("<i", pn)[0])]
        for i in range(struct.unpack_from("<i", t1)[0]):
            off = struct.unpack_from("<i", t1, 4 + 4 * i)[0]
            name = t1[off:off + 8].split(b"\0")[0].decode().upper()
            tw, th = struct.unpack_from("<hh", t1, off + 12)
            img = [[None] * tw for _ in range(th)]
            for k in range(struct.unpack_from("<h", t1, off + 20)[0]):
                ox, oy, pi = struct.unpack_from("<hhh", t1, off + 22 + 10 * k)
                try:
                    p = lump_any(ws, names[pi])
                except KeyError:
                    continue
                pw = struct.unpack_from("<h", p)[0]
                for cx in range(pw):
                    if not 0 <= ox + cx < tw:
                        continue
                    q = struct.unpack_from("<i", p, 8 + 4 * cx)[0]
                    while p[q] != 0xFF:
                        top, ln = p[q], p[q + 1]
                        for j in range(ln):
                            if 0 <= oy + top + j < th:
                                img[oy + top + j][ox + cx] = p[q + 3 + j]
                        q += ln + 4
            tex[name] = img
    return tex, lum


def darkruns(prof, mean, sd):
    """(centre, strength) of the cyclic runs of entries darker than mean - LT * sd."""
    n = len(prof)
    dark = [p < mean - LT * sd for p in prof]
    if all(dark) or not any(dark):
        return []
    s0 = dark.index(False)
    out, i = [], 0
    while i < n:
        if dark[(s0 + i) % n]:
            k = i
            while k < n and dark[(s0 + k) % n]:
                k += 1
            depth = max((mean - prof[(s0 + j) % n]) / sd for j in range(i, k))
            out.append((((s0 + (i + k - 1) / 2.0) % n) + 0.5, depth))
            i = k
        else:
            i += 1
    return out


def merge(xs, n, d):
    """Merge cyclic (position, strength) closer than d into their strongest."""
    xs = sorted(xs)
    while len(xs) > 1:
        gaps = [((xs[(i + 1) % len(xs)][0] - xs[i][0]) % n) for i in range(len(xs))]
        i = min(range(len(xs)), key=lambda k: gaps[k])
        if gaps[i] >= d:
            break
        a, b = xs[i], xs[(i + 1) % len(xs)]
        keep = a if a[1] >= b[1] else b
        xs = [x for k, x in enumerate(xs) if k not in (i, (i + 1) % len(xs))] + [keep]
        xs.sort()
    return xs


def lines(img, lum):
    th, tw = len(img), len(img[0])
    L = [[lum[p] for p in row if p is not None] for row in img]
    v = [x for r in L for x in r]
    mean = sum(v) / len(v)
    sd = max((sum((x - mean) ** 2 for x in v) / len(v)) ** .5, 8)
    rows = [sum(r) / len(r) if r else mean for r in L]
    cols = []
    for x in range(tw):
        c = [lum[img[y][x]] for y in range(th) if img[y][x] is not None]
        cols.append(sum(c) / len(c) if c else mean)
    return merge(darkruns(rows, mean, sd), th, MG), merge(darkruns(cols, mean, sd), tw, MG)


HEADER = """\
# Wall line styles (tools/mapcomp/texlines.py; edit by hand freely).
# NAME WIDTH HEIGHT h Y:S ... v X:S ...
#   h: horizontal lines at texture row Y (0 = the texture's top), v: vertical seams at texture
#   column X; S is the line's strength, which orders them for the level of detail (texstyle.py).
#   The renderer repeats rows every 128 units (as DOOM does) and columns every WIDTH.
# NAME = OTHER: the same lines as OTHER (textures missing from the WADs at hand).
"""


def main():
    out, paths = sys.argv[1], sys.argv[2:]
    tex, lum = textures([Wad(p) for p in paths])
    with open(out, "w") as f:
        f.write(HEADER)
        for name in sorted(tex):
            h, v = lines(tex[name], lum)
            tw, th = len(tex[name][0]), len(tex[name])
            f.write(f"{name} {tw} {th} h"
                    + "".join(f" {int(y) % th}:{s:.1f}" for y, s in sorted(h, key=lambda t: int(t[0]) % th)) + " v"
                    + "".join(f" {int(x) % tw}:{s:.1f}" for x, s in sorted(v, key=lambda t: int(t[0]) % tw)) + "\n")
        for a, b in sorted(ALIAS.items()):
            if a not in tex:
                f.write(f"{a} = {b}\n")


if __name__ == "__main__":
    main()
