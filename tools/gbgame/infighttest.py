"""Test infighting in PyBoy: a zombieman given an imp as its target (wTgt, as a stray fireball
leaves it) turns to the imp, walks and shoots at it rather than the player; the imp turns on
the zombieman; when one dies the other goes back to the player. Prints PASS or FAIL per step
and ALL PASS.
usage: infighttest.py ROM SYM CELLS THINGS.INC"""
import math
import os
import re
import sys
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbmodel"))
from sm83 import load_sym                # noqa: E402
from gbrender import World               # noqa: E402
from pyboy import PyBoy                  # noqa: E402

W = World(sys.argv[3])
sym = load_sym(sys.argv[2])
inc = open(sys.argv[4]).read()
SPR_TROO, FIRSTMISS = (int(re.search(rf"DEF {n} EQU (\d+)", inc).group(1))
                       for n in ("SPR_TROO", "FIRSTMISS"))
pb = PyBoy(sys.argv[1], window="null", cgb=True, sound_emulated=False)
pb.set_emulation_speed(0)
m = pb.memory
for _ in range(270):
    pb.tick()
WGOD, WHEALTH, WTGT = 0xB0D9, 0xB0D2, 0xDC00


def s16(v): return v - 65536 if v >= 32768 else v
def rec(i): return [m[4, 0xD000 + 16 * i + k] for k in range(16)]
def xy(i): r = rec(i); return s16(r[0] | r[1] << 8), s16(r[2] | r[3] << 8)
def tgt(i): return m[4, WTGT + i]


def put(i, px, py):
    for k, v in ((0, px), (2, py)):
        m[4, 0xD000 + 16 * i + k] = v & 255; m[4, 0xD000 + 16 * i + k + 1] = (v >> 8) & 255
    m[4, 0xD000 + 16 * i + 9] = W.locate(px, py)


def facing(a, b):
    """Is a's T_FACE within 1/16 turn of the direction from a to b?"""
    (ax, ay), (bx, by) = xy(a), xy(b)
    want = math.atan2(by - ay, bx - ax) / (2 * math.pi) * 256
    return abs((rec(a)[8] - want + 128) % 256 - 128) <= 16


ok = True


def check(c, t):
    global ok
    print(("PASS " if c else "FAIL ") + t)
    ok &= bool(c)


check(all(tgt(i) == 0 for i in range(128)), "no monster starts with a monster target")
imp = next(i for i in range(FIRSTMISS) if rec(i)[15] == SPR_TROO and rec(i)[10]
           and W.cells[W.locate(*xy(i))][0] == 74)
zom = next(i for i in range(FIRSTMISS) if rec(i)[10] and rec(i)[12] == 200 and rec(i)[15] != SPR_TROO)
ix, iy = xy(imp)
put(zom, ix, iy + 120)
was = m[4, 0xD000 + 16 * zom + 13]
m[4, 0xD000 + 16 * zom + 13] = 0x80                  # awake, shooting soon, at the imp
m[4, 0xD000 + 16 * zom + 14] = 2
if was in (0, 3):                                    # not thinking yet: onto the list (wActL)
    m[4, 0xDD00 + m[0xB0CD]] = zom; m[0xB0CD] += 1
m[4, WTGT + zom] = imp + 1
hp0 = rec(imp)[10]
turned = hurt = provoked = False
for k in range(40 * 60):
    m[WGOD] = 1                                       # the player takes no damage
    pb.tick()
    turned |= tgt(zom) == imp + 1 and rec(zom)[13] == 0x80 and facing(zom, imp)
    hurt |= rec(imp)[10] < hp0
    provoked |= tgt(imp) == zom + 1
    if hurt and provoked and turned:
        break
print("zombieman", zom, xy(zom), "imp", imp, xy(imp), "imp hp", hp0, "->", rec(imp)[10],
      "imp target", tgt(imp), "after", k, "frames")
check(turned, "the zombieman turns to face the imp")
check(hurt, "its bullets hurt the imp")
check(provoked, "the imp turns on the zombieman")
for k in range(120 * 60):
    m[WGOD] = 1
    pb.tick()
    if rec(imp)[13] == 0x80 and facing(imp, zom):
        break
check(rec(imp)[13] in (0x80, 0x81, 0x82, 2, 3) and (facing(imp, zom) or not rec(zom)[10]),
      "the imp, awake, faces the zombieman")
for k in range(120 * 60):
    m[WGOD] = 1
    pb.tick()
    if not rec(imp)[10] or not rec(zom)[10]:
        break
dead, live = (imp, zom) if not rec(imp)[10] else (zom, imp)
print("dead", dead, "after", k, "frames; survivor", live, "hp", rec(live)[10])
check(not rec(dead)[10], "one of them dies")
for k in range(20 * 60):
    m[WGOD] = 1
    pb.tick()
    if tgt(live) == 0:
        break
check(tgt(live) == 0, "the survivor goes back to the player")
print("ALL PASS" if ok else "SOME FAILED")
