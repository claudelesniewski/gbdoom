"""Test E1M1's barrels in PyBoy: they have 20 health and neither wake nor feel pain; shot dead,
one shows its 5 bursting frames, hurts the player near it (god mode off) by 128 less the
distance, sets off one 112 units away, and is then gone. Prints PASS or FAIL per step
and ALL PASS at the end.
usage: barreltest.py ROM SYM CELLS THINGS.INC [OUT.png]"""
import os
import sys
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbmodel"))
from sm83 import load_sym                # noqa: E402
from gbrender import World               # noqa: E402
from pyboy import PyBoy                  # noqa: E402

W = World(sys.argv[3])
sym = load_sym(sys.argv[2])
pb = PyBoy(sys.argv[1], window="null", cgb=True, sound_emulated=False)
pb.set_emulation_speed(0)
m = pb.memory
for _ in range(270):
    pb.tick()
WGOD, WHEALTH, WTHGONE, WTHSLOT, NVIS = 0xB0D9, 0xB0D2, 0xA000, 0xB100, 14


def s16(v): return v - 65536 if v >= 32768 else v
def rec(i): return [m[4, 0xD000 + 16 * i + k] for k in range(16)]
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


def run(n, key=None, god=3, each=None):
    if key:
        pb.button_press(key)
    for _ in range(n):
        m[WGOD] = god
        pb.tick()
        each and each()
    if key:
        pb.button_release(key)
    for _ in range(4):
        m[WGOD] = god
        pb.tick()
        each and each()


ok = True
shots = []


def check(c, t):
    global ok
    print(("PASS " if c else "FAIL ") + t)
    ok &= bool(c)


barrels = [i for i in range(128) if rec(i)[10] == 20 and rec(i)[12] == 0]
print(len(barrels), "barrels")
check(len(barrels) == 5 and all(rec(i)[13] == 0 for i in barrels), "barrels: 20 health, no pain chance, still")


def spot(b, d):
    """A place d units from barrel b, on the floor, in line with it on an axis; (x, y, angle)."""
    x, y = xy(b)
    for dx, dy, ang in ((0, d, 270), (0, -d, 90), (d, 0, 180), (-d, 0, 0)):
        c = W.locate(x + dx, y + dy)
        if c >= 0 and abs(W.sectors[W.cells[c][0]][0] - W.sectors[W.cells[W.locate(x, y)][0]][0]) <= 24:
            return x + dx, y + dy, ang
    return None


def pairs():
    for a in barrels:
        for b in barrels:
            if a != b and max(abs(p - q) for p, q in zip(xy(a), xy(b))) - 20 < 128 - 20:
                return a, b
    return None


# 1. A lone barrel, shot from 90 units: it bursts, hurts the player, and is gone
lone = next(b for b in barrels if spot(b, 90) and all(
    max(abs(p - q) for p, q in zip(xy(b), xy(o))) > 200 for o in barrels if o != b))
x, y, ang = spot(lone, 90)
tele(x, y, ang); run(20)
for _ in range(8):               # $FD, $FE: met or projected later in a pass that is under way
    if m[WTHSLOT + lone] < 0xFD:
        break
    pb.tick()
check(m[WTHSLOT + lone] < NVIS, "the barrel is drawn")
m[WHEALTH] = 100
frames, hurt, gone = set(), None, False


def burst():                     # the frame shown while it bursts (it can start within a shot)
    r = rec(lone)
    if r[13] == 6:
        frames.add(r[6] - r[11])


for k in range(40):
    tele1(x, y, ang)
    run(12, "a", god=0, each=burst)
    if rec(lone)[10] == 0:
        break
print("barrel hp", rec(lone)[10], "state", rec(lone)[13])
check(rec(lone)[13] == 6, "shot dead, it bursts (state 6)")
for k in range(600):
    m[WGOD] = 0
    tele1(x, y, ang) if k % 8 == 0 else None
    pb.tick()
    r = rec(lone)
    if r[13] == 6:
        frames.add(r[6] - r[11])
        if r[6] - r[11] == 2 and len(shots) < 2:
            shots.append(pb.screen.image.convert("RGB"))
    if m[WTHGONE + lone] == 1:
        gone = True
        break
print("frames", sorted(frames), "health", m[WHEALTH])
check(frames >= {0, 1, 2, 3, 4}, "its 5 frames")
check(m[WHEALTH] == 100 - (128 - (90 - 16)), f"it hurts the player at 90 units by 54 ({100 - m[WHEALTH]})")
check(gone and rec(lone)[13] == 3, "then it is gone")
run(10)
shots.append(pb.screen.image.convert("RGB"))

# 2. Two barrels 112 units apart (128 - (112 - 20) = 36 points): shooting one sets off the other
pr = pairs()
check(pr is not None, "two barrels near each other")
if pr:
    a, b = pr
    x, y, ang = spot(a, 200) or spot(a, 150)
    tele(x, y, ang); run(20)
    m[WHEALTH] = 100
    for k in range(60):
        tele1(x, y, ang)
        run(12, "a")
        if rec(a)[10] == 0:
            break
    run(200)
    print("a", a, xy(a), "state", rec(a)[13], "b", b, xy(b), "hp", rec(b)[10], "state", rec(b)[13])
    check(rec(a)[13] == 3 and rec(b)[10] == 0 and rec(b)[13] in (3, 6), "the other barrel goes off too")

if len(sys.argv) > 5 and shots:
    from PIL import Image
    im = Image.new("RGB", (160 * len(shots), 144))
    for k, s in enumerate(shots):
        im.paste(s, (160 * k, 0))
    im.resize((im.width * 2, im.height * 2), 0).save(sys.argv[5])
print("ALL PASS" if ok else "SOME FAILED")
