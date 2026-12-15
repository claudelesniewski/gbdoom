"""Test the shotgun in PyBoy: shells are kept before it is found; picking it up gives 8 shells
and raises it; one shot spends a shell and its pellets do more than a pistol bullet; Select
cycles pistol, shotgun, fist; with no shells left the pistol comes up, and Select skips the
empty shotgun. Prints PASS or FAIL per step and
ALL PASS at the end.
usage: shotguntest.py ROM SYM CELLS THINGS.INC [OUT.png]"""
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
    run(12, key)
    run(10)


def hud(row, col, n):
    return [m[0, 0x9C00 + 32 * row + col + k] for k in range(n)]


def digits(v, pct=False):
    s = f"{v:3d}"
    return [T_SPACE if ch == " " else T_ZERO + int(ch) for ch in s] + ([T_PCT] if pct else [])


shots = []
ok = True


def check(c, t):
    global ok
    print(("PASS " if c else "FAIL ") + t)
    ok &= bool(c)


def settle(n=90):
    """Let a weapon switch finish (2 pixels a VBlank, down and up)."""
    for _ in range(n):
        m[WGOD] = 3
        pb.tick()
        if m[WWSW] == 0 and m[WWLO] == 0 and _ > 4:
            break


# 1. Without the shotgun, Select goes between the pistol and the fist, and shells are kept for it
run(10); run(4, "select"); settle()
check(m[WWEAP] == 2 and m[WWSW] == 0, "no shotgun: Select raises the fist")
run(4, "select"); settle()
check(m[WWEAP] == 0 and m[WWSW] == 0, "... and Select the pistol again")
shel = things("SHEL")[0]
walk_onto(*xy(shel))
check(m[WSHELLS] == 4 and m[WGONE + shel] == 1 and m[WWEAP] == 0, f"shells without the shotgun: 4 ({m[WSHELLS]})")

# 2. The shotgun: taken, 8 more shells, raised at once
gun = things("SHOT")[0]
walk_onto(*xy(gun))
check(m[WHAVE] == 1 and m[WSHELLS] == 12 and m[WGONE + gun] == 1, f"the shotgun: taken, 4 + 8 shells ({m[WSHELLS]})")
settle()
check(m[WWEAP] == 1 and m[WWSW] == 0 and m[WWLO] == 0, "the shotgun is up")
for _ in range(60):              # UpdateHud runs at the end of a main-loop pass
    if hud(2, 17, 3) == digits(12):
        break
    m[WGOD] = 3
    pb.tick()
check(hud(2, 17, 3) == digits(12), "HUD: 12 shells")

# 3. One shot at an imp 112 units away: several pellets hit (more than a pistol bullet's 15)
imp = next(i for i in range(NTHINGS) if rec(i)[15] == SPR["TROO"] and W.cells[W.locate(*xy(i))][0] == 6)
x, y = xy(imp)
tele(x, y + 112, 270); run(20)
hp0 = rec(imp)[10]
pb.button_press("a")
flash = pump = None
for k in range(40):
    m[WGOD] = 3
    pb.tick()
    if k == 10:
        flash = pb.screen.image.convert("RGB")
    if k == 34:
        pump = pb.screen.image.convert("RGB")
pb.button_release("a")
run(80)
hp1 = rec(imp)[10]
shots += [flash, pump]
print("imp health", hp0, "->", hp1, "shells", m[WSHELLS])
check(m[WSHELLS] == 11, "a shot spends one shell")
check(hp0 - hp1 > 15 or (hp1 == 0 and hp0 > 15), f"pellets: {hp0 - hp1} damage from one shot")
shots.append(pb.screen.image.convert("RGB"))

# 4. Select: the fist, the pistol, then the shotgun again
run(4, "select"); settle()
check(m[WWEAP] == 2 and hud(2, 17, 3) == [T_SPACE] * 3, "Select: the fist, no ammunition on the HUD")
run(4, "select"); settle()
check(m[WWEAP] == 0 and hud(2, 17, 3) == digits(m[WAMMO]), "Select: the pistol, its bullets on the HUD")
run(4, "select"); settle()
check(m[WWEAP] == 1, "Select: the shotgun again")

# 5. No shells left: the pistol comes up by itself
m[WSHELLS] = 0
settle(10); settle()
check(m[WWEAP] == 0, "no shells: the pistol comes up")
run(4, "select"); settle()
check(m[WWEAP] == 2, "... and Select skips it while it is empty (the fist)")

if len(sys.argv) > 5 and shots:
    from PIL import Image
    im = Image.new("RGB", (160 * len(shots), 144))
    for k, s in enumerate(shots):
        im.paste(s, (160 * k, 0))
    im.resize((im.width * 2, im.height * 2), 0).save(sys.argv[5])
print("ALL PASS" if ok else "SOME FAILED")
