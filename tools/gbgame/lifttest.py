"""Test the moving floors of the console E1M1 in PyBoy: the closet that line 278 lowers, the lift
that line 178 starts, and the lines next to them (passable only at some heights). The player is teleported
between the steps; the test prints PASS or FAIL per step and ALL PASS at the end.
usage: lifttest.py ROM SYM CELLS [OUT.png]"""
import math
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
pb.set_emulation_speed(0); m = pb.memory
for _ in range(270): pb.tick()
def s16(v): return v - 65536 if v >= 32768 else v
def pos(): return s16(m[0xB001] | m[0xB002] << 8), s16(m[0xB004] | m[0xB005] << 8)
def cell(): return m[sym['hCell']]
def sec(): return W.cells[W.locate(*pos())][0]
def floor(k): return s16(m[0xCEAA + 4 * k] | m[0xCEAB + 4 * k] << 8)   # wDoorC slot 5 + 2k
def st(k): return m[0xA0B0 + k]            # wMvSt (movers.asm)
def eye(): return s16(m[sym['hEye']] | m[sym['hEye'] + 1] << 8)
def setang(ang):
    a = int(ang / 360 * 65536) & 0xFFFF
    m[0xB030] = a & 255; m[0xB031] = a >> 8
def tele(x, y, ang):
    for _ in range(3):
        tele1(x, y, ang)
        for _ in range(3): pb.tick()
    tele1(x, y, ang)
def tele1(x, y, ang):
    c = W.locate(x, y)
    m[0xB1F3] = c
    m[0xB000] = 0; m[0xB001] = x & 255; m[0xB002] = (x >> 8) & 255
    m[0xB003] = 0; m[0xB004] = y & 255; m[0xB005] = (y >> 8) & 255
    for k, v in ((sym['hPX'], x), (sym['hPY'], y)):
        m[k] = v & 255; m[k + 1] = (v >> 8) & 255
    m[sym['hCell']] = c; m[0xB075] = c; m[0xB076] = c
    # Forget the walk-over lines' sides (wTrSide, movers.asm) and the last position (wTrOld):
    # a jump across a trigger line is not a walk over it, whatever frame it lands in.
    for k in range(4): m[0xA0B8 + k] = 0xFF
    for k, v in enumerate((x & 255, (x >> 8) & 255, y & 255, (y >> 8) & 255)): m[0xB0A3 + k] = v
    setang(ang)
def run(n, key=None):
    if key: pb.button_press(key)
    for _ in range(n):
        m[0xB0D9] = 3
        pb.tick()
    if key: pb.button_release(key)
    for _ in range(4): m[0xB0D9] = 3; pb.tick()
shots = []
def shot(): shots.append(pb.screen.image.convert('RGB'))
def show(t): print(f"{t}: pos {pos()} sector {sec()} eye {eye()} floors {floor(0)},{floor(1)} st {st(0)},{st(1)}")
ok = True
def check(c, t):
    global ok
    print(('PASS ' if c else 'FAIL ') + t)
    ok &= bool(c)

# 1. The closet 19: shut from the nukage 17 before line 278 is crossed
tele(3420, -3400, 270); run(30); show('in 57, facing the closet')
run(60, 'up'); show('walked south'); check(sec() == 17, 'closet blocked before the trigger')
# 2. Cross line 278 (11 -> 8): the closet lowers to -40
tele(3008, -4100, 270); run(30); show('in 73'); check(st(0) == 0 and floor(0) == 96, 'closet still')
run(25, 'up'); show('crossed 278'); check(sec() == 8 and st(0) == 1, 'closet lowering')
run(200); show('later'); check(floor(0) == -40 and st(0) == 0, 'closet at -40')
# 3. Into the closet from 17, and on into 18
tele(3420, -3400, 270); run(30)
run(16, 'up'); show('walked into the closet'); check(sec() == 19, 'in the closet'); shot()
px, py = pos()                  # aim at a point in 58 (a fixed heading can catch the wall)
setang(math.degrees(math.atan2(-3617 - py, 3373 - px)) % 360)
pb.button_press('up')
for _ in range(20):                         # until in 18, at most 60 frames (past it lies 31)
    for _ in range(3): m[0xB0D9] = 3; pb.tick()
    if sec() == 18:
        break
pb.button_release('up')
for _ in range(4): m[0xB0D9] = 3; pb.tick()
show('on into 18'); check(sec() == 18, 'in 18')
# 4. The lift 29, up: blocked from 18
tele(3480, -3872, 0); run(30); show('18 west of the lift'); shot()
run(60, 'up'); show('walk east'); check(sec() == 18, 'lift blocked while up')
# 5. Cross line 178 (20 -> 13): the lift lowers
tele(2950, -3040, 120); run(30); show('in 20 by line 178'); check(st(1) == 0, 'lift still')
pb.button_press('up')            # walk until over the line (a fixed count is marginal: the distance
for _ in range(40):              # walked in n frames shifts with frame timing)
    m[0xB0D9] = 3; pb.tick()
    if sec() != 20: break
pb.button_release('up')
run(0); show('crossed 178'); check(st(1) == 1, 'lift lowering')
tele(3480, -3872, 0); run(60); show('back by the lift'); check(floor(1) == -48 and st(1) == 2, 'lift down, waiting')
shot()
run(25, 'up'); show('onto the lift'); check(sec() == 29, 'on the lift'); e0 = eye()
run(300); show('ridden up'); check(floor(1) == 104 and st(1) == 0 and sec() == 29 and eye() == e0 + 152, 'ridden up to 104')
shot()
run(40, 'up'); show('east onto the ledge'); check(sec() == 22, 'on the ledge 22'); shot()
# 6. WR: again; standing on the ledge, the lift goes down without us; 29 -> 22 blocked from below
tele(2950, -3040, 120); run(30); run(20, 'up'); check(st(1) == 1, 'line 178 works again')
def until(f, n=600):
    for _ in range(n):
        if f(): return True
        m[0xB0D9] = 3; pb.tick()
    return False
tele(3640, -3872, 180); run(10); show('on the ledge')
check(until(lambda: st(1) == 2), 'lift down again, waiting')
seen = []
pb.button_press('up')
for _ in range(20):                         # until in 18, at most 60 frames: how many frames the
    for _ in range(3): m[0xB0D9] = 3; pb.tick()   # walk takes depends on the frames' timing
    seen.append(sec())
    if seen[-1] == 18:
        break
pb.button_release('up')
show('walked west off the ledge'); print('sectors', seen)
check(29 in seen and seen[-1] == 18, 'stepped down onto the lift and off it into 18')
until(lambda: st(1) == 0)
tele(2950, -3040, 120); run(30); run(20, 'up'); check(st(1) == 1, 'line 178 again')
tele(3561, -3872, 0); run(10); check(until(lambda: st(1) == 2), 'lift down')
run(30, 'up'); show('walk east at the bottom'); check(sec() == 29, 'ledge blocked from the bottom')
print('ALL PASS' if ok else 'SOME FAIL')
if len(sys.argv) > 4:
    from PIL import Image
    I = Image.new('RGB', (160 * len(shots), 144))
    for k, im in enumerate(shots):
        I.paste(im, (160 * k, 0))
    I.resize((I.width * 2, I.height * 2), 0).save(sys.argv[4])
sys.exit(0 if ok else 1)
