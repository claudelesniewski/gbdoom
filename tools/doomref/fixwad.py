"""fixwad.py IN.wad OUT.wad: rename the console E1M1's textures that shareware DOOM lacks (texlines.ALIAS)
and report any texture or flat still missing."""
import os, struct, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "mapcomp"))
from texlines import ALIAS
d = bytearray(open(sys.argv[1], "rb").read())
ident, n, off = struct.unpack_from("<4sii", d, 0)
lumps = [(nm.rstrip(b"\0").decode(), pos, sz) for pos, sz, nm in (struct.unpack_from("<ii8s", d, off + 16 * k) for k in range(n))]
names = [l[0] for l in lumps]
def lump(name, start=0):
    i = names.index(name, start); return lumps[i]
tex = set()
for tn in ("TEXTURE1", "TEXTURE2"):
    if tn in names:
        _, p, s = lump(tn); cnt = struct.unpack_from("<i", d, p)[0]
        for k in range(cnt):
            o = struct.unpack_from("<i", d, p + 4 + 4 * k)[0]
            tex.add(bytes(d[p + o:p + o + 8]).rstrip(b"\0").decode().upper())
f0, f1 = names.index("F_START"), names.index("F_END")
flats = {names[k].upper() for k in range(f0, f1)}
m = names.index("E1M1")
_, p, s = lumps[m + 3]; assert lumps[m + 3][0] == "SIDEDEFS"
miss = set(); fixed = 0
for k in range(s // 30):
    for fo in (4, 12, 20):
        a = p + 30 * k + fo
        t = bytes(d[a:a + 8]).rstrip(b"\0").decode().upper()
        if t in ALIAS:
            d[a:a + 8] = ALIAS[t].encode().ljust(8, b"\0"); fixed += 1; t = ALIAS[t]
        if t != "-" and t not in tex: miss.add(t)
_, p, s = lumps[m + 8]; assert lumps[m + 8][0] == "SECTORS"
for k in range(s // 26):
    for fo in (4, 12):
        t = bytes(d[p + 26 * k + fo:p + 26 * k + fo + 8]).rstrip(b"\0").decode().upper()
        if t not in flats: miss.add("flat " + t)
open(sys.argv[2], "wb").write(d)
print(f"{fixed} renamed; missing: {sorted(miss)}")
