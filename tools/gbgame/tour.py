"""Tour E1M1 like a player: the autoplay route (autoplay.py), but turning with Left/Right
toward each waypoint before walking, and looking all the way round every few waypoints.
Reports the frame-time distribution (VBlanks between flips), fog levels and fog changes.
usage: tour.py ROM COL.BIN CELLS [SWEEP_EVERY]"""
import collections
import math
import os
import struct
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbmodel"))
from gbrender import World               # noqa: E402
from pyboy import PyBoy                  # noqa: E402

rom, col, W = sys.argv[1], open(sys.argv[2], "rb").read(), World(sys.argv[3])
SWEEP = int(sys.argv[4]) if len(sys.argv) > 4 else 5
(EX, EY0), (_, EY1) = W.exit                 # in front of the exit switch (its east side)
EXIT = (EX + 24, (EY0 + EY1) // 2)


def recs(c):
    n, _, p = struct.unpack_from("<BBH", col, 4 * c)
    return [struct.unpack_from("<hhhhHBB", col, p - 0x4000 + 12 * i) for i in range(n)]


start, goal = W.locate(*W.start[:2]), W.locate(*EXIT)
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

pb = PyBoy(rom, window="null", cgb=True, sound_emulated=False)
pb.set_emulation_speed(0)
m = pb.memory
flips, fogs, last_lcdc, since, held = [], [], None, 0, None


def s16(v):
    return v - 65536 * (v > 32767)


def pos():
    return s16(m[0xB001] | m[0xB002] << 8), s16(m[0xB004] | m[0xB005] << 8)


def ang():
    return (m[0xB030] | m[0xB031] << 8) * 360 / 65536


def hold(b):
    global held
    if b != held:
        if held:
            pb.button_release(held)
        if b:
            pb.button_press(b)
        held = b


def tick():
    global last_lcdc, since
    pb.tick()
    since += 1
    if last_lcdc is not None and m[0xFF40] != last_lcdc:
        flips.append(since)
        fogs.append(m[0xB03C])
        since = 0
    last_lcdc = m[0xFF40]


for _ in range(60):
    tick()
i, frames, stuck, last, best = 0, 0, 0, None, 1e9
while i < len(path) and frames < 60 * 900:
    m[0xB0D9] = 3                        # wGod: no harm from shots, walk through monsters
    x, y = pos()
    tx, ty = path[i]
    if math.hypot(tx - x, ty - y) < 12:
        i += 1
        best = 1e9
        if SWEEP and i % SWEEP == 0:          # look all the way round
            hold("left")
            for _ in range(195):            # 360 degrees at 1.87 degrees per VBlank
                tick()
            frames += 195
        continue
    want = math.degrees(math.atan2(ty - y, tx - x)) % 360
    diff = (want - ang() + 180) % 360 - 180
    hold("left" if diff > 4 else "right" if diff < -4 else "up")
    tick()
    frames += 1
    d = math.hypot(tx - x, ty - y)
    if held == "up" and (x, y) == last or d > best - 1:   # no closer: blocked or sliding
        stuck += 1
        if stuck > 60 * 20:
            break
        if stuck % 240 == 238 and i + 1 < len(path):   # held up at a corner: aim further on
            i += 1
            best = 1e9
    else:
        stuck = 0
    best = min(best, d)
    last = (x, y)
    if m[0xB036] == 0 and m[0xB070] | m[0xB071] << 8:
        break
for _ in range(120):                     # at the switch: the next frame sees it
    if m[0xB036] == 0:
        break
    tick()
hold(None)
done = m[0xB036] == 0
n = len(flips)
c = collections.Counter(min(f, 12) for f in flips)
print(f"{'COMPLETE' if done else 'stopped'} at waypoint {i}/{len(path)}, {frames / 60:.1f} s, {n} frames, "
      f"{frames / max(n, 1):.2f} VBlanks/frame")
print("VBlanks per frame:", " ".join(f"{k}{'+' if k == 12 else ''}:{c[k]}" for k in sorted(c)))
slow = sum(f >= 8 for f in flips)
print(f"frames of 8+ VBlanks (under 7.5 fps): {slow} ({slow / n:.1%}); of 6+: {sum(f >= 6 for f in flips) / n:.1%}")
fc = collections.Counter(fogs)
changes = sum(fogs[k] != fogs[k - 1] for k in range(1, n))
print("fog levels:", dict(sorted(fc.items())), f"changes {changes} ({changes / (frames / 60):.2f}/s)")
sl = collections.Counter(fogs[k] for k in range(n) if flips[k] >= 8)
print("8+ frames by fog level at the flip:", dict(sorted(sl.items())))
