"""Test ammunition and armour in PyBoy: the player starts with 50 bullets, a shot spends one, and
the pistol does not fire with none left; a medikit is left lying at full health and taken when
hurt; armour is picked up, and on a damaging floor it takes 1/3 of each hit (god mode off);
clips and boxes add bullets up to 200. Prints PASS or FAIL per step and ALL PASS at the end.
usage: ammotest.py ROM SYM CELLS THINGS.INC [OUT.png]"""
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
WGOD, WHEALTH, WAMMO, WARMOR, WARMT, WWST, WGONE = 0xB0D9, 0xB0D2, 0xB0DA, 0xB0DB, 0xB0DC, 0xB0C0, 0xA000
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
    """Pickups runs as the player moves: walk north onto (x, y) from 48 units south."""
    tele(x, y - 48, 90)
    run(12, "up")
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


# 1. The start: 50 bullets, no armour, on the HUD
run(30)
shots.append(pb.screen.image.convert("RGB"))
check(m[WAMMO] == 50 and m[WARMOR] == 0 and m[WARMT] == 0, "start: 50 bullets, no armour")
check(hud(2, 7, 4) == digits(100, True) and hud(2, 17, 3) == digits(50) and hud(4, 7, 4) == digits(0, True),
      "HUD: health 100%, ammo 50, armour 0%")

# 2. A shot spends a bullet; with none left the pistol does not fire
run(20, "a"); run(30)
check(m[WAMMO] == 49, f"a shot spends a bullet ({m[WAMMO]})")
m[WAMMO] = 0
fired = False
pb.button_press("a")
for _ in range(40):
    m[WGOD] = 3
    pb.tick()
    fired |= m[WWST] != 0
pb.button_release("a")
run(10)
check(not fired and m[WAMMO] == 0, "no bullets: the pistol does not fire")

# 3. A medikit at full health stays; hurt, the player takes it
medi = things("MEDI")[0]
x, y = xy(medi)
m[WHEALTH] = 100
walk_onto(x, y)
check(m[WGONE + medi] == 0 and m[WHEALTH] == 100, "full health: the medikit stays")
tele(x, y - 48, 90); run(10)
m[WHEALTH] = 50
walk_onto(x, y)
check(m[WGONE + medi] == 1 and m[WHEALTH] == 75, f"at 50%: the medikit is taken, 75% ({m[WHEALTH]})")

# 4. Green armour: 100%, class 1
arm = things("ARM1")[0]
x, y = xy(arm)
walk_onto(x, y)
check(m[WARMOR] == 100 and m[WARMT] == 1 and m[WGONE + arm] == 1, "green armour: 100%, class 1")

# 5. Clips and boxes: +10, +50 up to 200
clip = things("CLIP")[0]
x, y = xy(clip)
m[WAMMO] = 20
walk_onto(x, y)
check(m[WAMMO] == 30, f"a clip: 20 -> 30 ({m[WAMMO]})")
box = things("AMMO")[0]
x, y = xy(box)
m[WAMMO] = 200
walk_onto(x, y)
check(m[WGONE + box] == 0, "200 bullets: the box stays")
tele(x, y - 48, 90); run(10)
m[WAMMO] = 180
walk_onto(x, y)
check(m[WAMMO] == 200 and m[WGONE + box] == 1, f"the box: 180 -> 200 ({m[WAMMO]})")
run(10)
shots.append(pb.screen.image.convert("RGB"))

# 6. Nukage (5 points a second) with green armour and god mode off: 1 to the armour, 4 to health
for i in range(NTHINGS):                 # no monster may join in
    r = rec(i)
    if r[10]:
        m[4, 0xD000 + 16 * i + 10] = 0
cell = 47
pt = next((x, y) for x in range(-2000, 4000, 16) for y in range(-5000, 0, 16) if W.locate(x, y) == cell)
m[WHEALTH] = 100; m[WARMOR] = 100; m[WARMT] = 1
tele(*pt, 90)
run(32 * 60 // 32 * 4, god=0)            # about 4 seconds
dh, da = 100 - m[WHEALTH], 100 - m[WARMOR]
print("nukage: health", m[WHEALTH], "armour", m[WARMOR])
check(da >= 2 and dh == 4 * da, f"nukage: health -{dh}, armour -{da} (4:1)")
shots.append(pb.screen.image.convert("RGB"))
m[WARMOR] = 1; m[WARMT] = 1; h0 = m[WHEALTH]
run(80, god=0)
check(m[WARMOR] == 0 and m[WARMT] == 0, f"the last armour point goes, and its class ({m[WARMOR]}, {m[WARMT]})")

if len(sys.argv) > 5 and shots:
    from PIL import Image
    im = Image.new("RGB", (160 * len(shots), 144))
    for k, s in enumerate(shots):
        im.paste(s, (160 * k, 0))
    im.resize((im.width * 2, im.height * 2), 0).save(sys.argv[5])
print("ALL PASS" if ok else "SOME FAILED")
