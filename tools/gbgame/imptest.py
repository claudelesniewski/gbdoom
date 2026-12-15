"""Test E1M1's imps in PyBoy: they are placed with 60 health; the two in the closet go down with
its floor; one that is seen is drawn, wakes, shows its firing frame and hurts the player (god
mode off); the pistol kills it. Prints PASS or FAIL per step and ALL PASS at the end.
usage: imptest.py ROM SYM CELLS THINGS.INC [OUT.png]"""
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
SPR_TROO = int(re.search(r"DEF SPR_TROO EQU (\d+)", open(sys.argv[4]).read()).group(1))
pb = PyBoy(sys.argv[1], window="null", cgb=True, sound_emulated=False)
pb.set_emulation_speed(0)
m = pb.memory
for _ in range(270):
    pb.tick()
WGOD, WHEALTH, WTHSLOT, NVIS = 0xB0D9, 0xB0D2, 0xB100, 14


def s16(v): return v - 65536 if v >= 32768 else v
def rec(i): return [m[4, 0xD000 + 16 * i + k] for k in range(16)]
def floor_of(i): r = rec(i); return s16(r[4] | r[5] << 8)
def xy(i): r = rec(i); return s16(r[0] | r[1] << 8), s16(r[2] | r[3] << 8)


def tele1(x, y, ang):
    c = W.locate(x, y)
    m[0xB1F3] = c
    m[0xB000] = 0; m[0xB001] = x & 255; m[0xB002] = (x >> 8) & 255
    m[0xB003] = 0; m[0xB004] = y & 255; m[0xB005] = (y >> 8) & 255
    for k, v in ((sym["hPX"], x), (sym["hPY"], y)):
        m[k] = v & 255; m[k + 1] = (v >> 8) & 255
    m[sym["hCell"]] = c; m[0xB075] = c; m[0xB076] = c
    a = int(ang / 360 * 65536) & 0xFFFF
    m[0xB030] = a & 255; m[0xB031] = a >> 8


tele_pending = []


def tele_hook(_):
    """At MainLoop's entry, between passes: a pose written mid-render corrupts the span lists."""
    if tele_pending:
        tele1(*tele_pending[0])
        tele_pending[1] += 1


pb.hook_register(0, sym["MainLoop"], tele_hook, None)


def tele(x, y, ang):
    tele_pending[:] = [(x, y, ang), 0]
    for _ in range(60):
        pb.tick()
        if tele_pending[1] >= 3:
            break
    tele_pending.clear()


def run(n, key=None, god=3):
    if key:
        pb.button_press(key)
    for _ in range(n):
        m[WGOD] = god
        pb.tick()
    if key:
        pb.button_release(key)
    for _ in range(4):
        m[WGOD] = god
        pb.tick()


shots = []
ok = True


def check(c, t):
    global ok
    print(("PASS " if c else "FAIL ") + t)
    ok &= bool(c)


imps = [i for i in range(128) if rec(i)[15] == SPR_TROO and rec(i)[10]]
print("imps", [(i, xy(i), rec(i)[10]) for i in imps])
check(len(imps) == 4 and all(rec(i)[10] == 60 for i in imps), "4 imps, 60 health each")
closet = [i for i in imps if W.cells[W.locate(*xy(i))][0] == 19]
check(len(closet) == 2 and all(floor_of(i) == 96 for i in closet), "2 imps in the closet, at 96")
imp = next(i for i in imps if W.cells[W.locate(*xy(i))][0] == 6)   # (picked now: step 1 can wake it)

# 1. Line 278 lowers the closet: its imps go down with it (first, while they sleep: once awake,
# they walk out as it lowers)
tele(3008, -4100, 270); run(30)
run(25, "up")
for _ in range(400):             # until the closet is down (wDoorC slot 5), before the imps,
    if s16(m[0xCEAA] | m[0xCEAB] << 8) == -40:   # which may wake, walk out
        break
    m[WGOD] = 3
    pb.tick()
print("closet imps' floors", [floor_of(i) for i in closet])
check(all(floor_of(i) == -40 for i in closet), "closet imps at -40")
tele(3420, -3400, 270); run(16, "up")
shots.append(pb.screen.image.convert("RGB"))


# 2. The imp in sector 6, seen from 8: drawn
x, y = xy(imp)
tele(x, y + 170, 270); run(20)
shots.append(pb.screen.image.convert("RGB"))
for _ in range(8):               # $FD, $FE: met or projected later in a pass that is under way
    if m[WTHSLOT + imp] < 0xFD:
        break
    pb.tick()
check(m[WTHSLOT + imp] < NVIS, "the imp in 6 is drawn")

# 3. Awake and god mode off: it hurts the player
m[WHEALTH] = 100
was = m[4, 0xD000 + 16 * imp + 13]; m[4, 0xD000 + 16 * imp + 13] = 0x80; m[4, 0xD000 + 16 * imp + 14] = 2
if was in (0, 3):                                    # not thinking yet: onto the list (wActL)
    m[4, 0xDD00 + m[0xB0CD]] = imp; m[0xB0CD] += 1
fired = None
for k in range(20 * 34):
    m[WGOD] = 0
    pb.tick()
    if k % 30 == 29:
        tele1(x, y + 170, 270)
    if fired is None and rec(imp)[6] == rec(imp)[11] + 2:
        for _ in range(3):
            pb.tick()
        fired = pb.screen.image.convert("RGB")
    if m[WHEALTH] < 100 and fired:
        break
run(4, god=0)
shots.append(fired or pb.screen.image.convert("RGB"))
print("health", m[WHEALTH], "imp state", hex(rec(imp)[13]))
check(m[WHEALTH] < 100, "the imp hurts the player")
check(fired is not None, "firing: its firing frame (extra + 2)")

# 4. The pistol kills it (with bullets to spare: it is awake and moving, so shots miss)
m[0xB0DA] = 200                  # wAmmo
for k in range(60):                # from step 3's spot, aimed at the imp, which walks up
    ix, iy = xy(imp)
    tele1(x, y + 170, math.degrees(math.atan2(iy - y - 170, ix - x)) % 360)
    run(20, "a")
    if rec(imp)[10] == 0:
        break
run(60)
shots.append(pb.screen.image.convert("RGB"))
print("imp health", rec(imp)[10], "state", rec(imp)[13], "sprite", rec(imp)[6], "extra", rec(imp)[11])
check(rec(imp)[10] == 0 and rec(imp)[13] == 3 and rec(imp)[6] == rec(imp)[11] + 1, "the pistol kills it: dead sprite")

if len(sys.argv) > 5 and shots:
    from PIL import Image
    im = Image.new("RGB", (160 * len(shots), 144))
    for k, s in enumerate(shots):
        im.paste(s, (160 * k, 0))
    im.resize((im.width * 2, im.height * 2), 0).save(sys.argv[5])
print("ALL PASS" if ok else "SOME FAILED")
