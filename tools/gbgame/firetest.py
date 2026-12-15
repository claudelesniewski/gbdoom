"""Test the imp's attacks in PyBoy (god mode off): from 170 units an awake imp throws a fireball
that takes a spare thing slot, flies at the player, is drawn, hurts him and bursts (C, D, E),
then frees its slot; one the player steps away from bursts on a wall without hurting him;
at 50 units the imp claws instead, with no fireball. Prints PASS or FAIL per step and ALL PASS.
usage: firetest.py ROM SYM CELLS THINGS.INC [OUT.png]"""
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
SPR_TROO, SPR_BAL1, FIRSTMISS = (int(re.search(rf"DEF {n} EQU (\d+)", inc).group(1))
                                 for n in ("SPR_TROO", "SPR_BAL1", "FIRSTMISS"))
pb = PyBoy(sys.argv[1], window="null", cgb=True, sound_emulated=False)
pb.set_emulation_speed(0)
m = pb.memory
for _ in range(270):
    pb.tick()
WGOD, WHEALTH, WTHSLOT, WTHGONE, NVIS = 0xB0D9, 0xB0D2, 0xB100, 0xA000, 14


def s16(v): return v - 65536 if v >= 32768 else v
def rec(i): return [m[4, 0xD000 + 16 * i + k] for k in range(16)]
def xy(i): r = rec(i); return s16(r[0] | r[1] << 8), s16(r[2] | r[3] << 8)
def balls(): return [i for i in range(FIRSTMISS, 128) if rec(i)[13]]


COL = open(os.path.join(os.path.dirname(sys.argv[4]), "col.bin"), "rb").read()
listed = {"steps": 0, "extra": 0, "bad": 0}


def relisted(b):
    """Is fireball b a mover, listed in the chains of the cells mover_cells gives (Relist)?
    Counts the steps checked, those with extra cells, and mismatches in listed."""
    movers = [m[0xB1C7 + k] for k in range(m[0xB1C6])]
    if b not in movers:
        listed["bad"] += 1
        return
    k = movers.index(b)
    got = [m[4, 0xDA00 + 0x80 + k + 32 * j] - 1 for j in range(3)]
    got = sorted(c for c in got if c >= 0)
    x, y = xy(b)
    exp = sorted(mover_cells(COL, rec(b)[9], x, y))
    listed["steps"] += 1
    listed["extra"] += bool(exp)
    listed["bad"] += got != exp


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


def run(n, god=3):
    for _ in range(n):
        m[WGOD] = god
        pb.tick()


ok = True
shots = []


def check(c, t):
    global ok
    print(("PASS " if c else "FAIL ") + t)
    ok &= bool(c)


imps = [i for i in range(128) if rec(i)[15] == SPR_TROO and rec(i)[10]]
imp = next(i for i in imps if W.cells[W.locate(*xy(i))][0] == 6)
x, y = xy(imp)
check(all(rec(i)[6] == SPR_BAL1 and rec(i)[13] == 0 for i in range(FIRSTMISS, 128)),
      f"{128 - FIRSTMISS} fireball slots, idle")


def wake():
    was = m[4, 0xD000 + 16 * imp + 13]; m[4, 0xD000 + 16 * imp + 13] = 0x80; m[4, 0xD000 + 16 * imp + 14] = 2
    if was in (0, 3):                                    # not thinking yet: onto the list (wActL)
        m[4, 0xDD00 + m[0xB0CD]] = imp; m[0xB0CD] += 1


def throw(px, py, limit=40 * 34):
    """Hold the player at (px, py) until a fireball flies; its slot, or None."""
    for k in range(limit):
        m[WGOD] = 0
        if k % 8 == 0:
            tele1(px, py, 270)
        pb.tick()
        b = [i for i in balls() if rec(i)[13] == 4]     # flying, not a last one still bursting
        if b:
            m[4, 0xD000 + 16 * imp + 14] = 255      # no other shot meanwhile
            return b[0]
    return None


# 1. Thrown from 170 units: it flies at the player, is drawn, hits, bursts, and frees its slot
tele(x, y + 170, 270); run(20)
m[WHEALTH] = 100
wake()
b = throw(x, y + 170)
iy = xy(imp)[1]                 # the imp may have walked closer first (frame timing)
check(b is not None, "the imp throws a fireball")
track, zs, drawn, hurt, burst = [], [], False, None, False
if b is not None:
    for k in range(10 * 60):
        m[WGOD] = 0
        pb.tick()
        r = rec(b)
        if r[13] == 4:
            track.append(xy(b)); zs.append(s16(r[4] | r[5] << 8))
            relisted(b)
            if m[WTHSLOT + b] < NVIS and len(track) > 2 and not drawn:
                drawn = True
                shots.append(pb.screen.image.convert("RGB"))
        if r[13] == 5 and not burst:
            burst, hurt = True, m[WHEALTH]
            shots.append(pb.screen.image.convert("RGB"))
        if burst and r[13] == 0:
            break
    print("track", track[:1], "...", track[-1:], "health", hurt, "z", zs[:1], zs[-1:])
    check(len(track) > 0 and abs(track[-1][1] - (y + 170)) < abs(iy - (y + 170)),
          "it flies towards the player")
    check(drawn, "it is drawn")
    check(burst and hurt is not None and hurt < 100, "it hurts the player and bursts")
    check(rec(b)[13] == 0 and m[WTHGONE + b] == 1, "the slot is free again, not drawn")

# 2. Dodged: the player steps aside, it bursts on a wall and does not hurt him
m[WHEALTH] = 100
b = throw(x, y + 170)
check(b is not None, "a second fireball")
if b is not None:
    info = open(os.path.join(os.path.dirname(sys.argv[4]), "cellinfo.bin"), "rb").read()
    dx = next(d for d in (150, -150, 250, -250, 300, -300)          # dry floor, away from its path
              if W.locate(x + d, y + 170) >= 0 and not info[4 * W.locate(x + d, y + 170) + 3] & 31)
    tele(x + dx, y + 170, 270)
    for k in range(10 * 60):
        m[WGOD] = 0
        pb.tick()
        if rec(b)[13] != 4:
            break
        relisted(b)
    print("burst at", xy(b), "health", m[WHEALTH])
    check(rec(b)[13] == 5 and m[WHEALTH] == 100, "it bursts on a wall, the player unhurt")
    run(200, god=0)

print("relisted", listed)
check(listed["steps"] > 20 and listed["extra"] > 0 and listed["bad"] <= 2,
      "in flight it is a mover, listed in the cells mover_cells gives (out of step at most twice)")
spent = [i for i in range(FIRSTMISS, 128) if m[WTHGONE + i] == 1]
check(spent and all(m[WTHSLOT + i] == 255 for i in spent), "a spent fireball is not drawn")

# 3. At 50 units: the claw, no fireball
ix, iy = xy(imp)
tele(ix, iy + 50, 270); run(10)
m[WHEALTH] = 100
m[4, 0xD000 + 16 * imp + 14] = 2
for k in range(40 * 34):
    m[WGOD] = 0
    if k % 4 == 0:
        ix, iy = xy(imp)
        tele1(ix, iy + 50, 270)
    pb.tick()
    if m[WHEALTH] < 100 or balls():
        break
print("health", m[WHEALTH], "fireballs", balls())
check(m[WHEALTH] < 100 and not balls(), "the claw hurts the player, no fireball")

# 4. A zombieman in its path takes the hit and the fireball bursts there; another imp is spared
def put(i, px, py):
    for k, v in ((0, px), (2, py)):
        m[4, 0xD000 + 16 * i + k] = v & 255; m[4, 0xD000 + 16 * i + k + 1] = (v >> 8) & 255
    m[4, 0xD000 + 16 * i + 9] = W.locate(px, py)


for kind_imp in (False, True):
    t = next(i for i in range(FIRSTMISS) if i != imp and rec(i)[10] and rec(i)[12]
             and (rec(i)[15] == SPR_TROO) == kind_imp)
    hp0, home = rec(t)[10], xy(t)
    ix, iy = xy(imp)
    tele(ix, iy + 170, 270); run(10)
    m[WHEALTH] = 100
    b = throw(ix, iy + 170)
    if b is None:
        check(False, "a fireball for the blocking test")
        continue
    bx, by = xy(b)
    tx, ty = bx, by + 50                      # in its path, towards the player
    put(t, tx, ty)
    py = ty + 60 if W.locate(ix, ty + 60) >= 0 else iy + 170   # the player well behind it: the
    for k in range(10 * 60):                  # ball's step can land within his reach and the
        m[WGOD] = 0                           # blocker's at once (he is tested first)
        if k % 8 == 0:
            put(t, tx, ty); tele1(ix, max(py, iy + 170), 270)
        pb.tick()
        if rec(b)[13] != 4:
            break
    hp1, (ex, ey) = rec(t)[10], xy(b)
    print("blocker", t, "imp" if kind_imp else "zombie", "hp", hp0, "->", hp1, "burst at", (ex, ey),
          "target", (tx, ty), "health", m[WHEALTH])
    # it bursts within one step (FLYSTEP 22) of where it would touch: a zombie is hit at 26
    # (its radius 20 + the ball's 6); an imp stops it as a wall of SOLIDR 36 (Solid) does
    near = rec(b)[13] == 5 and abs(ey - ty) <= (36 if kind_imp else 26) + 22
    if kind_imp:
        check(near and hp1 == hp0, "another imp stops the fireball, unhurt")
    else:
        check(near and hp1 < hp0 and hp0 - hp1 in range(3, 25, 3) or (near and hp1 == 0),
              "a zombieman in the way takes 3-24 and the fireball bursts on it")
        check(abs(ey - by) < abs(ty - by), "it bursts short of the zombieman, not past it")
        check(m[4, 0xDC00 + t] == imp + 1, "the zombieman turns on the imp (wTgt)")
    put(t, *home)                             # out of the next one's way
    run(120)

if len(sys.argv) > 5 and shots:
    from PIL import Image
    im = Image.new("RGB", (160 * len(shots), 144))
    for k, s in enumerate(shots):
        im.paste(s, (160 * k, 0))
    im.resize((im.width * 2, im.height * 2), 0).save(sys.argv[5])
print("ALL PASS" if ok else "SOME FAILED")
