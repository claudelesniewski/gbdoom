"""Play E1M1 from the start to the exit switch in PyBoy with an autopilot: a breadth-first
path through the collision cells, then walking from portal midpoint to portal midpoint (skipping one it is held
up short of). The
autopilot sets the view angle directly and holds Up; doors open by being walked into.
usage: autoplay.py ROM SYM COL.BIN CELLS [OUT.png]"""
import collections
import math
import os
import struct
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbmodel"))
from sm83 import load_sym                # noqa: E402
from gbrender import World               # noqa: E402
from pyboy import PyBoy                  # noqa: E402

rom, sym, col, W = sys.argv[1], load_sym(sys.argv[2]), open(sys.argv[3], "rb").read(), World(sys.argv[4])
EXIT = (2936, -4768)


def recs(c):
    n, _, p = struct.unpack_from("<BBH", col, 4 * c)
    return [struct.unpack_from("<hhhhHBB", col, p - 0x4000 + 12 * i) for i in range(n)]


start, goal = W.locate(1056, -3616), W.locate(*EXIT)
prev, q = {start: None}, collections.deque([start])
while q:
    c = q.popleft()
    for ax, ay, dx, dy, T, nbr, fl in recs(c):
        if fl & 1 and nbr not in prev:
            prev[nbr] = (c, (ax + dx / 2, ay + dy / 2))
            q.append(nbr)
path, c = [EXIT], goal
while prev[c]:
    c, mid = prev[c]
    path.append(mid)
path.reverse()
print(f"{len(path)} waypoints:", " ".join(f"({x:.0f},{y:.0f})" for x, y in path))

pb = PyBoy(rom, window="null", cgb=True, sound_emulated=False)
pb.set_emulation_speed(0)
m = pb.memory


def pos():
    x, y = m[0xB001] | m[0xB002] << 8, m[0xB004] | m[0xB005] << 8
    return x - 65536 * (x > 32767), y - 65536 * (y > 32767)


for _ in range(60):
    pb.tick()
pb.button_press("up")
i, frames, stuck, last = 0, 0, 0, None
while i < len(path) and frames < 60 * 600:
    m[0xB0D9] = 3                        # wGod: no harm from shots, walk through monsters
    x, y = pos()
    tx, ty = path[i]
    if math.hypot(tx - x, ty - y) < 12:
        i += 1
        continue
    a = round(math.atan2(ty - y, tx - x) / (2 * math.pi) * 65536) & 0xFFFF
    m[0xB030], m[0xB031] = a & 0xFF, a >> 8
    for _ in range(4):
        pb.tick()
    frames += 4
    if (x, y) == last:
        stuck += 4
        if stuck > 60 * 20:
            break
        if stuck % 90 == 88 and i + 1 < len(path):   # held up at a corner: aim further on
            i += 1
    else:
        stuck = 0
    last = (x, y)
    if m[0xB036] == 0 and m[0xB070] | m[0xB071] << 8:    # timewarp switched off: level complete
        break
pb.button_release("up")
for _ in range(30):
    pb.tick()
secs = m[0xB070] | m[0xB071] << 8
done = m[0xB036] == 0
print(f"{'COMPLETE' if done else 'stopped'} at waypoint {i}/{len(path)}, position {pos()}, "
      f"{frames / 60:.1f} s emulated, level clock {secs // 60}:{secs % 60:02d}")
if len(sys.argv) > 5:
    pb.screen.image.convert("RGB").save(sys.argv[5])
sys.exit(0 if done else 1)
