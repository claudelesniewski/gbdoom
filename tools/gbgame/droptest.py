"""Test dropped items in PyBoy: a zombieman that dies drops a clip where it fell, which is
drawn and gives 5 bullets (half a clip); a shotgun guy drops his shotgun, which gives the
shotgun and 4 shells; when the spare slots run out, the oldest drop moves to the newest
death. Prints PASS or FAIL per step and ALL PASS at the end.
usage: droptest.py ROM SYM CELLS THINGS.INC [OUT.png]"""
import os
import re
import sys
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbmodel"))
from sm83 import load_sym                # noqa: E402
from gbrender import World, mover_cells  # noqa: E402
from pyboy import PyBoy                  # noqa: E402

W = World(sys.argv[3])
sym = load_sym(sys.argv[2])
inc = open(sys.argv[4]).read()
SPR = {k: int(v) for k, v in re.findall(r"DEF SPR_(\w+) EQU (\d+)", inc)}
NTHINGS = int(re.search(r"DEF NTHINGS EQU (\d+)", inc).group(1))
FIRSTDROP = int(re.search(r"DEF FIRSTDROP EQU (\d+)", inc).group(1))
FIRSTMISS = int(re.search(r"DEF FIRSTMISS EQU (\d+)", inc).group(1))   # (then the fireballs')
NDROP = FIRSTMISS - FIRSTDROP
pb = PyBoy(sys.argv[1], window="null", cgb=True, sound_emulated=False)
pb.set_emulation_speed(0)
m = pb.memory
for _ in range(270):
    pb.tick()
WGOD, WHEALTH, WAMMO, WWST, WGONE = 0xB0D9, 0xB0D2, 0xB0DA, 0xB0C0, 0xA000
WWEAP, WHAVE, WSHELLS, WWSW, WWLO = 0xB0DD, 0xB0DE, 0xB0DF, 0xB0B5, 0xB0B4
T_SPACE, T_ZERO, T_PCT = 241, 242, 253


def s16(v): return v - 65536 if v >= 32768 else v
def rec(i): return [m[4, 0xD000 + 16 * i + k] for k in range(16)]
def xy(i): r = rec(i); return s16(r[0] | r[1] << 8), s16(r[2] | r[3] << 8)
def things(name): return [i for i in range(NTHINGS) if rec(i)[6] == SPR[name]]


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


def walk_onto(x, y):
    """Pickups runs as the player moves: walk onto (x, y) from 48 units away, from a side
    inside the map."""
    for dx, dy, ang, key in ((0, -48, 90, "up"), (0, 48, 270, "up"), (-48, 0, 0, "up"), (48, 0, 180, "up")):
        if W.locate(x + dx, y + dy) >= 0:
            break
    tele(x + dx, y + dy, ang)
    pb.button_press(key)                 # until 48 units walked, at most 60 frames: a slow
    for _ in range(60):                  # frame can outlast a fixed hold
        m[WGOD] = 3
        pb.tick()
        px, py = s16(m[0xB001] | m[0xB002] << 8), s16(m[0xB004] | m[0xB005] << 8)
        if abs(px - x - dx) + abs(py - y - dy) >= 48:
            break
    pb.button_release(key)
    run(10)


def hud(row, col, n):
    return [m[0, 0x9C00 + 32 * row + col + k] for k in range(n)]


def digits(v, pct=False):
    s = f"{v:3d}"
    return [T_SPACE if ch == " " else T_ZERO + int(ch) for ch in s] + ([T_PCT] if pct else [])


shots = []
ok = True
WDROPN, WTHSLOT, NVIS = 0xB0BA, 0xB100, 14


def check(c, t):
    global ok
    print(("PASS " if c else "FAIL ") + t)
    ok &= bool(c)


def slotv(i):
    """Thing i's slot once a frame's projection is over: a render between ThingsBegin and the
    thing's cell leaves it $FE or $FD (not projected yet) for a tick or two."""
    for _ in range(8):
        v = m[WTHSLOT + i]
        if v not in (0xFD, 0xFE):
            break
        pb.tick()
    return v


def kill(i, dist=96):
    """Face monster i from dist units away, leave it 1 health and shoot it with the pistol."""
    x, y = xy(i)
    for dx, dy, ang in ((0, dist, 270), (0, -dist, 90), (dist, 0, 180), (-dist, 0, 0)):
        if W.locate(x + dx, y + dy) >= 0:
            break
    tele(x + dx, y + dy, ang); run(10)
    for _ in range(20):
        m[4, 0xD000 + 16 * i + 10] = 1
        run(12, "a")
        if rec(i)[13] in (2, 3):
            break
    run(60)
    return x + dx, y + dy, ang


COL = open(os.path.join(os.path.dirname(sys.argv[4]), "col.bin"), "rb").read()


def listed(slot):
    """The other cells whose chains list drop slot (nodes $E0 + d + 10 k, DropRelist), and
    those mover_cells gives."""
    d = slot - FIRSTDROP
    got = []
    for k in range(3):
        node, cell = 0xE0 + d + 10 * k, m[4, 0xDA00 + 0xE0 + d + 10 * k] - 1
        if cell < 0:
            continue
        n, seen = m[4, 0xD800 + cell], 0
        while n not in (node, 0xFF) and seen < 300:
            n, seen = m[4, 0xD900 + n], seen + 1
        got.append(cell if n == node else -1)
    return sorted(got), sorted(mover_cells(COL, rec(slot)[9], *xy(slot)))


zombies = [i for i in range(FIRSTDROP) if rec(i)[10] == 20 and rec(i)[12]]   # (barrels: pain 0)
sgts = [i for i in range(FIRSTDROP) if rec(i)[10] == 30]
check(len(zombies) == 9 and len(sgts) == 16 and NTHINGS == 128 and NDROP == 10,
      f"9 zombiemen, 16 shotgun guys, {NDROP} slots for drops")

# 1. A zombieman drops a clip where it fell: drawn, half a clip
z = zombies[0]
zx, zy = xy(z)
vx, vy, va = kill(z)
slot = FIRSTDROP + m[WDROPN]
r = rec(slot)
print("zombie", z, "at", (zx, zy), "now", xy(z), "drop slot", slot, "at", xy(slot), "sprite", r[6], "gone", m[WGONE + slot])
check(rec(z)[13] in (2, 3) and r[6] == SPR["CLIP"] and xy(slot) == xy(z) and m[WGONE + slot] == 0,
      "the zombieman dies and drops a clip where it fell")
tele(vx, vy, va); run(20)
shots.append(pb.screen.image.convert("RGB"))
check(slotv(slot) < NVIS, "the clip is drawn")
print("listed", listed(slot))
check(listed(slot)[0] == listed(slot)[1], "it is listed in the cells mover_cells gives")
m[WAMMO] = 20
walk_onto(*xy(slot))
check(m[WAMMO] == 25 and m[WGONE + slot] == 1, f"the dropped clip gives 5 ({m[WAMMO]})")

# 2. A shotgun guy drops his shotgun: the shotgun and 4 shells
s = sgts[0]
kill(s)
slot = FIRSTDROP + m[WDROPN]
check(rec(slot)[6] == SPR["SHOT"] and xy(slot) == xy(s), "the shotgun guy drops a shotgun")
m[WSHELLS] = 0
walk_onto(*xy(slot))
check(m[WHAVE] == 1 and m[WSHELLS] == 4, f"it gives the shotgun and 4 shells ({m[WSHELLS]})")

# 3. Out of slots: the oldest drop (still lying) moves to the newest death
m[WDROPN] = NDROP - 2
z2 = zombies[1]
kill(z2)
slot = FIRSTDROP + NDROP - 1
check(xy(slot) == xy(z2) and m[WGONE + slot] == 0, "the last slot holds the clip of the second zombieman")
m[WDROPN] = NDROP - 2
z3 = zombies[2]
vx, vy, va = kill(z3)
check(xy(slot) == xy(z3), "the next death takes the last slot over")
tele(vx, vy, va); run(20)
for _ in range(8):                       # (wThSlot is rebuilt by each render, so a read can land
    if m[WTHSLOT + slot] < NVIS:         # in the middle of one, more often while frames are slow)
        break
    tele(vx, vy, va); run(20)
shots.append(pb.screen.image.convert("RGB"))
check(slotv(slot) < NVIS, "... and it is drawn there")
m[WAMMO] = 20
walk_onto(*xy(slot))
check(m[WAMMO] == 25, "... and picked up there")

# 4. A drop by a portal: listed in the chains of the cells across it too
z4 = zombies[3]
x0, y0 = xy(z4)
spot = next(((x0 + dx, y0 + dy) for r in range(8, 200, 8) for dx in range(-r, r + 1, 8)
             for dy in (-r, r) if W.locate(x0 + dx, y0 + dy) >= 0
             and len(mover_cells(COL, W.locate(x0 + dx, y0 + dy), x0 + dx, y0 + dy)) == 1), None)
check(spot is not None, "a place by a portal near the third zombieman")
if spot:
    for k, v in ((0, spot[0]), (2, spot[1])):
        m[4, 0xD000 + 16 * z4 + k] = v & 255; m[4, 0xD000 + 16 * z4 + k + 1] = (v >> 8) & 255
    m[4, 0xD000 + 16 * z4 + 9] = W.locate(*spot)
    m[WDROPN] = 3
    kill(z4)
    slot = FIRSTDROP + 4
    got, exp = listed(slot)
    print("drop at", xy(slot), "cell", rec(slot)[9], "listed", got, "model", exp)
    check(xy(slot) == spot and len(exp) == 1 and got == exp,
          "a drop by a portal is listed across it, in the cell mover_cells gives")

if len(sys.argv) > 5 and shots:
    from PIL import Image
    im = Image.new("RGB", (160 * len(shots), 144))
    for k, s in enumerate(shots):
        im.paste(s, (160 * k, 0))
    im.resize((im.width * 2, im.height * 2), 0).save(sys.argv[5])
print("ALL PASS" if ok else "SOME FAILED")
