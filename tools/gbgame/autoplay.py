"""Play E1M1 from the start to the exit switch in PyBoy with an autopilot: a breadth-first
path through the collision cells, then walking from portal midpoint to portal midpoint (skipping one it is held
up short of). The
autopilot sets the view angle directly and holds Up; doors open by being walked into.
usage: autoplay.py ROM SYM COL.BIN CELLS [OUT.png]

With LOOPPROF=1 in the environment it also prints where each main-loop pass spends its time: PyBoy
hooks on the entries of the ROM0 routines MainLoop calls, timed by the scan line and DIV (64 M-cycles a
tick in double speed). Each row is the stretch from that routine's entry to the next hooked entry, so it includes what runs
in between. Hooks on banked routines upset the run, so only ROM0 ones are hooked.

REPLAY=Name,Name... (ROM0 routines) gives exact M-cycles per call instead: at each call's entry, PyBoy's
state is copied into the SM83 simulator (tools/gbasm/sm83.py), which runs the call to its return. Interrupts
are not replayed, and the simulator starts with ROM bank 1 mapped, so the routine must map what it reads.
REPLAY_EVERY=k samples every k-th call (default 1)."""
import collections
import math
import os
import struct
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbmodel"))
from sm83 import SM83, load_sym          # noqa: E402
from gbrender import World               # noqa: E402
from pyboy import PyBoy                  # noqa: E402

rom, sym, col, W = sys.argv[1], load_sym(sys.argv[2]), open(sys.argv[3], "rb").read(), World(sys.argv[4])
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
print(f"{len(path)} waypoints:", " ".join(f"({x:.0f},{y:.0f})" for x, y in path))

pb = PyBoy(rom, window="null", cgb=True, sound_emulated=False)
pb.set_emulation_speed(0)
m = pb.memory

PROF = ["MainLoop", "UpdatePlayer", "UpdateDoors", "Combat", "ThingThink", "MoveSome", "LevelClock",
        "RenderView", "RasterFrameEI", "DrawThings", "UpdateHud"]
prof_t, prof_n, prof_at = collections.Counter(), collections.Counter(), [None, 0]


def prof_now():
    """M-cycles since power-on: the scan line refined by DIV (64 M-cycles a tick). PyBoy counts a frame at the
    start of VBlank, so lines 144-153 belong to the count before; LY reads 0 on line 153 too."""
    ly, div = m[0xFF44], m[0xFF04] * 64
    best = None
    for line in ((0, 153) if ly == 0 else (ly,)):
        c = (pb.frame_count * 154 + line - (154 if line >= 144 else 0)) * 228
        d = (div - c) % 16384
        d = d - 16384 if d >= 8192 else d
        if best is None or abs(d) < abs(best[1]):
            best = (c, d)
    return best[0] + best[1]


def prof_hook(name):
    t = prof_now()
    if prof_at[0] is not None:
        prof_t[prof_at[0]] += t - prof_at[1]
    prof_n[name] += 1
    prof_at[0], prof_at[1] = name, t


REPLAY = [n for n in os.environ.get("REPLAY", "").split(",") if n]
REPLAY_EVERY = int(os.environ.get("REPLAY_EVERY", "1"))
rep_cyc, rep_k, rep_seen = collections.Counter(), collections.Counter(), collections.Counter()
romdata = open(rom, "rb").read()


def replay_hook(name):
    rep_seen[name] += 1
    if rep_seen[name] % REPLAY_EVERY:
        return
    r = pb.register_file
    c = SM83(romdata, sym)
    c.a, c.f, c.b, c.c, c.d, c.e = r.A, r.F & 0xF0, r.B, r.C, r.D, r.E
    c.hl, c.sp = r.HL, r.SP
    c.mem[0xA000:0xC000] = bytes(pb.memory[0xA000:0xC000])
    c.mem[0xC000:0xD000] = bytes(pb.memory[0xC000:0xD000])
    svbk = m[0xFF70]
    for b in range(1, 8):                   # (PyBoy's banked reads of $D000 fail: switch the bank)
        m[0xFF70] = b
        c.wram[b][:] = bytes(pb.memory[0xD000:0xE000])
    m[0xFF70] = svbk
    c.mem[0xFE00:0x10000] = bytes(pb.memory[0xFE00:0x10000])
    c.wram_bank = (svbk & 7) or 1
    rep_cyc[name] += c.call(sym[name] & 0xFFFF, max_cycles=2_000_000)
    rep_k[name] += 1


hooks = collections.defaultdict(list)     # PyBoy takes one hook an address
for name in REPLAY:
    hooks[name].append(replay_hook)
if os.environ.get("LOOPPROF"):
    for name in PROF:
        hooks[name].insert(0, prof_hook)
for name, fs in hooks.items():
    assert sym[name] & 0xFFFF < 0x4000, name
    pb.hook_register(0, sym[name] & 0xFFFF, lambda n, fs=fs: [f(n) for f in fs], name)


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
if os.environ.get("LOOPPROF"):
    loops = prof_n["MainLoop"]
    print(f"{loops} main-loop passes; M-cycles per pass from each entry to the next hooked one:")
    for name in PROF:
        print(f"  {name:14s} {prof_n[name]:5d} calls {prof_t[name] / loops:8.0f}")
    print(f"  {'total':14s} {'':11s} {sum(prof_t.values()) / loops:8.0f}")
if REPLAY:
    passes = max(1, prof_n["MainLoop"]) if os.environ.get("LOOPPROF") else frames / 60 * 35112 / 150000
    print("exact M-cycles (SM83 replay):" if os.environ.get("LOOPPROF") else
          "exact M-cycles (SM83 replay; per pass assumes 150 k M-cycles a pass without LOOPPROF):")
    for name in REPLAY:
        per = rep_cyc[name] / max(1, rep_k[name])
        print(f"  {name:14s} {rep_seen[name] / passes:6.2f} calls a pass, {per:7.0f} a call, "
              f"{per * rep_seen[name] / passes:7.0f} a pass ({rep_k[name]} replayed)")
sys.exit(0 if done else 1)
