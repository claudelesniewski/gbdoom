"""TryAt's clear box (mkmap.py, boxes.bin) against the full TryMove: for random points in and
around every cell's box, with random door and moving-floor states, TryAt and TryMove from the
same state must agree on the carry (blocked), wNCell and wNearP. Also counts how often the box
answers. usage: boxcheck.py ROM SYM CELLS [POINTS_PER_CELL]"""
import os
import random
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbmodel"))
from sm83 import SM83, load_sym          # noqa: E402
from gbrender import World               # noqa: E402

rom, sym, W = open(sys.argv[1], "rb").read(), load_sym(sys.argv[2]), World(sys.argv[3])
per = int(sys.argv[4]) if len(sys.argv) > 4 else 200
lines = [ln.split() for ln in open(sys.argv[2]) if not ln.startswith(";") and ln.strip()]
bank = {n: int(ba.split(":")[0], 16) for ba, n in lines}
box = rom[bank["BoxTab"] * 0x4000:bank["BoxTab"] * 0x4000 + 2048]


def bound(k, c):
    v = box[512 * k + c] | box[512 * k + 256 + c] << 8
    return v - 65536 * (v > 32767)


rnd = random.Random(7)
cpu = SM83(rom, sym)
n = fast = 0
for c in range(len(W.cells)):
    x0, y0, x1, y1 = (bound(k, c) for k in range(4))
    if x0 > x1:                                     # no box: points about the cell's vertices
        ps = W.cells[c][1]
        x0, x1 = min(W.vx[p.va] for p in ps), max(W.vx[p.va] for p in ps)
        y0, y1 = min(W.vy[p.va] for p in ps), max(W.vy[p.va] for p in ps)
    for _ in range(per):
        m = rnd.choice((0, 0, 1, 2, 24))            # inside, on the edges, or a little outside
        x = rnd.randint(x0 - m, x1 + m) if m else rnd.choice((x0, x1, rnd.randint(x0, x1)))
        y = rnd.randint(y0 - m, y1 + m) if m else rnd.choice((y0, y1, rnd.randint(y0, y1)))
        for a in range(0xB060, 0xB068):
            cpu.wr(a, rnd.random() < 0.6)
        for a in range(0xA0C0, 0xA100):
            cpu.wr(a, rnd.random() < 0.6)
        cpu.wr16(0xB00C, x & 0xFFFF)
        cpu.wr16(0xB00E, y & 0xFFFF)
        out = []
        for name in ("TryAt", "TryMove"):
            cpu.wr(sym["hCell"], c)
            cpu.wr(0xB010, 0xEE)
            cpu.wr(0xB073, 0xEE)
            cpu.sp, cpu.bank = 0xD000, bank["TryMove"]
            if name == "TryAt":
                cpu.hl, cpu.d, cpu.e = 0xB00C, 0xB0, 0x0E
            cyc = cpu.call(name)
            assert cpu.bank == bank["TryMove"]
            blocked = cpu.fc
            out.append((blocked, None if blocked else cpu.rd(0xB010), None if blocked else cpu.rd(0xB073), cyc))
        assert out[0][:3] == out[1][:3], (c, x, y, out)
        n += 1
        fast += out[0][3] < 200
print(f"{n} points in {len(W.cells)} cells, 0 differ; the box answered {fast} ({100 * fast / n:.1f} %)")
