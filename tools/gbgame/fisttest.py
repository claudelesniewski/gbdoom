"""Test the fist in PyBoy: Select raises it, and its tiles are streamed into VRAM bank 1 over
the shotgun's; the objects shown match their tiles after each switch (the fist, the pistol,
the shotgun, whose tiles come back); with the last bullet spent the fist comes up by itself;
a punch hurts and kills a zombieman 40 units away, spends nothing and shows no ammunition;
one 100 units away is out of reach. Prints PASS or FAIL per step and ALL PASS at the end.
usage: fisttest.py ROM SYM CELLS THINGS.INC [OUT.png]
(reads weapon.bin and fist.bin from build/game, next to ROM)"""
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
SPR = {k: int(v) for k, v in re.findall(r"DEF SPR_(\w+) EQU (\d+)", inc)}
NTHINGS = int(re.search(r"DEF NTHINGS EQU (\d+)", inc).group(1))
gdir = os.path.join(os.path.dirname(sys.argv[1]), "game")
WBIN = open(os.path.join(gdir, "weapon.bin"), "rb").read()
FBIN = open(os.path.join(gdir, "fist.bin"), "rb").read()
pb = PyBoy(sys.argv[1], window="null", cgb=True, sound_emulated=False)
pb.set_emulation_speed(0)
m = pb.memory
for _ in range(270):
    pb.tick()
WGOD, WHEALTH, WAMMO, WWST = 0xB0D9, 0xB0D2, 0xB0DA, 0xB0C0
WWEAP, WHAVE, WSHELLS, WWSW, WWLO = 0xB0DD, 0xB0DE, 0xB0DF, 0xB0B5, 0xB0B4
WRGN, WTHSLOT, NVIS = 0xB0FE, 0xB100, 14
T_SPACE = 241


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


def tele(x, y, ang):
    for _ in range(3):
        tele1(x, y, ang)
        for _ in range(3):
            pb.tick()
    tele1(x, y, ang)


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


def settle(n=150):
    """Let a weapon switch finish (2 pixels a VBlank down, the tiles, 2 pixels a VBlank up)."""
    for k in range(n):
        m[WGOD] = 3
        pb.tick()
        if m[WWSW] == 0 and m[WWLO] == 0 and k > 4:
            break
    run(4)


def vram(bank, a, n): return bytes(m[bank, 0x8000 + a + k] for k in range(n))
def hud(row, col, n): return [m[0, 0x9C00 + 32 * row + col + k] for k in range(n)]


def region(): return vram(1, 0, len(FBIN))


def shown():
    """The objects on screen: (bank, tile) of each, from OAM."""
    out = []
    for i in range(40):
        y, x, t, at = (m[0xFE00 + 4 * i + k] for k in range(4))
        if y:
            out.append(((at >> 3) & 1, t))
    return out


def tiles_ok(weapon):
    """Every object shown draws the tiles its weapon was cut with."""
    objs = shown()
    for bank, t in objs:
        src = FBIN if weapon == 2 else WBIN[2048 * bank:]
        if vram(bank, 16 * t, 32) != src[16 * t:16 * t + 32]:
            return False
    return len(objs) > 0


ok = True
shots = []


def check(c, t):
    global ok
    print(("PASS " if c else "FAIL ") + t)
    ok &= bool(c)


# 1. At the start: the pistol, the shotgun's tiles in bank 1
run(20)
check(m[WWEAP] == 0 and m[WRGN] == 0 and region() == WBIN[2048:2048 + len(FBIN)], "start: the pistol, the shotgun's tiles")
check(tiles_ok(0), "the pistol's objects draw the pistol's tiles")

# 2. Select: the fist comes up with its tiles
run(4, "select")
lowest = 0
for k in range(150):
    m[WGOD] = 3
    pb.tick()
    lowest = max(lowest, m[WWLO])
    if m[WWSW] == 0 and m[WWLO] == 0 and k > 4:
        break
run(10)
check(m[WWEAP] == 2 and m[WRGN] == 1 and lowest == 56, f"Select: the fist is lowered into and raised ({m[WWEAP]})")
check(region() == FBIN, f"VRAM bank 1 holds the fist's {len(FBIN) // 16} tiles")
check(vram(0, 0, 2048) == WBIN[:2048], "bank 0 (the pistol's) is untouched")
check(tiles_ok(2), "the fist's objects draw the fist's tiles")
check(hud(2, 17, 3) == [T_SPACE] * 3, "HUD: no ammunition for the fist")
shots.append(pb.screen.image.convert("RGB"))

# 3. Select: the pistol (whose tiles were never displaced)
run(4, "select"); settle()
check(m[WWEAP] == 0 and tiles_ok(0), "Select: the pistol again, with its tiles")

# 4. With the shotgun, Select raises it, and its tiles come back over the fist's
m[WHAVE] = 1; m[WSHELLS] = 10
run(4, "select"); settle()
check(m[WWEAP] == 1 and m[WRGN] == 0 and region() == WBIN[2048:2048 + len(FBIN)], "Select: the shotgun, its tiles streamed back")
check(tiles_ok(1), "the shotgun's objects draw the shotgun's tiles")
run(4, "select"); settle()
check(m[WWEAP] == 2 and region() == FBIN and tiles_ok(2), "Select: the fist again, over the shotgun's tiles")
run(4, "select"); settle()
check(m[WWEAP] == 0, "Select: the pistol")
m[WHAVE] = 0; m[WSHELLS] = 0

# 5. The last bullet: the fist comes up by itself
m[WAMMO] = 1
run(12, "a"); run(20)
settle()
check(m[WAMMO] == 0 and m[WWEAP] == 2 and region() == FBIN and tiles_ok(2), "no bullets: the fist comes up by itself")


# 6. A zombieman 100 units away is out of reach; 40 units away a punch hurts it, then kills it
def place(i, d):
    x, y = xy(i)
    for dx, dy, ang in ((0, d, 270), (0, -d, 90), (d, 0, 180), (-d, 0, 0)):
        c = W.locate(x + dx, y + dy)
        if c >= 0 and W.locate(x + dx // 2, y + dy // 2) >= 0 and \
                abs(W.sectors[W.cells[c][0]][0] - W.sectors[W.cells[W.locate(x, y)][0]][0]) <= 16:
            return x + dx, y + dy, ang
    return None


def punch(i, d, n):
    """n punches at thing i from d units, the player kept there; health after each."""
    hp = []
    for _ in range(n):
        tele1(*place(i, d))
        run(4)
        pb.button_press("a")
        for k in range(38):
            m[WGOD] = 3
            tele1(*place(i, d))
            pb.tick()
            if m[WWST] == 3 and len(shots) < 2 and rec(i)[10] < 20:
                shots.append(pb.screen.image.convert("RGB"))
        pb.button_release("a")
        run(4)
        hp.append(rec(i)[10])
        if hp[-1] == 0:
            break
    return hp


zombies = [i for i in range(NTHINGS) if rec(i)[10] == 20 and rec(i)[12] and place(i, 100) and place(i, 40)]   # (barrels: pain 0)
z = zombies[0]
tele(*place(z, 100)); run(20)
for _ in range(10):                      # (wThSlot is rebuilt by each render: a read can land in one)
    sl = m[WTHSLOT + z]
    x0, x1 = (m[(0xB2 + sl) * 256 + 0xA4], m[(0xB2 + sl) * 256 + 0xA5]) if sl < NVIS else (0, 0)
    if sl < NVIS:
        break
    run(5)
check(sl < NVIS and x0 <= 41 and x1 >= 38, f"zombieman {z} seen from 100 units, under the crosshair ({x0}..{x1})")
hp = punch(z, 100, 3)
check(hp == [20, 20, 20] and m[WAMMO] == 0, f"100 units: out of reach ({hp})")
tele(*place(z, 40)); run(20)
hp = punch(z, 40, 12)
print("health after each punch", hp)
check(hp[0] < 20 and (20 - hp[0]) % 2 == 0 and 20 - hp[0] <= 20, f"40 units: a punch hurts it by 2-20 ({20 - hp[0]})")
check(hp[-1] == 0, "... and punches kill it")
check(m[WAMMO] == 0 and m[WSHELLS] == 0, "punches spend nothing")
run(30)
shots.append(pb.screen.image.convert("RGB"))

# 7. A clip picked up with no bullets raises the pistol (DOOM's P_GiveAmmo)
clip = next(i for i in range(NTHINGS) if rec(i)[6] == SPR["CLIP"] and m[0xA000 + i] == 0 and place(i, 48))
x, y, ang = place(clip, 48)
tele(x, y, ang); run(12, "up"); run(10)
settle()
check(m[WAMMO] > 0 and m[WWEAP] == 0, f"a clip with no bullets: the pistol comes up ({m[WAMMO]}, {m[WWEAP]})")

if len(sys.argv) > 5 and shots:
    from PIL import Image
    im = Image.new("RGB", (160 * len(shots), 144))
    for k, s in enumerate(shots):
        im.paste(s, (160 * k, 0))
    im.resize((im.width * 2, im.height * 2), 0).save(sys.argv[5])
print("ALL PASS" if ok else "SOME FAILED")
