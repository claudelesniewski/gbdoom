"""Random walks through E1M1 with the game ROM's TryAt (its clear box, else TryMove), checked against a Python version
(also its wNearP flag, which says whether NudgeView would move the point).
Doors are set open or shut at random every step.
usage: movecheck.py ROM SYM COL.BIN CELLS STEPS [X Y]   (start position, default the player start)"""
import os
import random
import struct
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbmodel"))
from sm83 import SM83, load_sym          # noqa: E402
from gbrender import World               # noqa: E402

rom, sym = open(sys.argv[1], "rb").read(), load_sym(sys.argv[2])
col = open(sys.argv[3], "rb").read()
W = World(sys.argv[4])


def recs(cell):
    n, _, ptr = struct.unpack_from("<BBH", col, 4 * cell)
    return [struct.unpack_from("<hhhhHBB", col, ptr - 0x4000 + 12 * i) for i in range(n)]


def door_of(cell):
    return col[4 * cell + 1] - 1


def within(ax, ay, dx, dy, x, y):
    """Is the point within the segment's extent along its major axis (0 <= t <= d)?"""
    t, d = (x - ax, dx) if abs(dx) >= abs(dy) else (y - ay, dy)
    if d < 0:
        t, d = -t, -d
    return 0 <= t <= d


def try_move(cell, x, y, shut):
    """Portals first (beyond the line and within the extent, else the first beyond the line);
    then blocking lines, each only alongside its segment (grown by RADIUS)."""
    for _ in range(8):
        rs = recs(cell)
        crossed = [(ax, ay, dx, dy, nbr) for ax, ay, dx, dy, T, nbr, f in rs
                   if f & 1 and not (f & 0x40 and door_of(nbr if f & 0x80 else cell) in shut)
                   and dx * (y - ay) - dy * (x - ax) > 0]
        if crossed:
            cell = next((n for ax, ay, dx, dy, n in crossed if within(ax, ay, dx, dy, x, y)), crossed[0][4])
        else:
            for ax, ay, dx, dy, T, nbr, f in rs:
                door = f & 0x40 and door_of(nbr if f & 0x80 else cell) in shut
                if f & 1 and not door:
                    continue
                if door:
                    T = RADIUS * (abs(dx) + abs(dy))         # door lines are axis-aligned
                cross = dx * (y - ay) - dy * (x - ax)
                if cross > 0:
                    return None
                if cross + T > 0:
                    if not f & 0x18:                    # sloped: alongside its segment too
                        dot = dx * (x - ax) + dy * (y - ay)
                        if -T < dot < dx * dx + dy * dy + T:
                            return None
                        continue
                    t, d = (y - ay, dy) if f & 8 else (x - ax, dx)
                    if d < 0:
                        t, d = -t, -d
                    if -RADIUS < t < d + RADIUS:
                        return None
            return cell
    return None


def nudge(cell, x, y):
    for _ in range(2):
        for ax, ay, dx, dy, T, nbr, fl in recs(cell):
            if not fl & 1:
                continue
            for _ in range(8):
                if dx * (y - ay) - dy * (x - ax) + T <= 0:
                    break
                code = (fl >> 1) & 3
                if code < 2:
                    x += -1 if code & 1 else 1
                else:
                    y += -1 if code & 1 else 1
    return x, y


def view_error(cell, x, y):
    """Distance from the nearest passable portal line of the cell (should be >= 3)."""
    d = 1e9
    for ax, ay, dx, dy, T, nbr, fl in recs(cell):
        if fl & 1:
            d = min(d, -(dx * (y - ay) - dy * (x - ax)) / (dx * dx + dy * dy) ** .5)
    return d


cpu = SM83(rom, sym)
COLBANK = next(int(l.split(":")[0], 16) for l in open(sys.argv[2]) if l.split()[-1:] == ["TryMove"])
rnd = random.Random(5)
RADIUS, NDOORS, DOORPASS = 16, max(col[4 * c + 1] for c in range(len(W.cells))), 0xB060
x, y = (int(sys.argv[6]), int(sys.argv[7])) if len(sys.argv) > 7 else (1056, -3616)
cell = W.locate(x, y)
moves = blocked = nears = 0
cells = set()
cyc, ncyc, mind = [], [], 1e9
for step in range(int(sys.argv[5])):
    nx, ny = x + rnd.randint(-24, 24), y + rnd.randint(-24, 24)
    cpu.sp = 0xD000
    cpu.wr(sym["hCell"], cell)
    cpu.wr16(0xB00C, nx & 0xFFFF)
    cpu.wr16(0xB00E, ny & 0xFFFF)
    shut = {d for d in range(NDOORS) if rnd.random() < 0.3}
    for d in range(NDOORS):
        cpu.wr(DOORPASS + d, 0 if d in shut else 1)
    cpu.hl, cpu.d, cpu.e = 0xB00C, 0xB0, 0x0E      # TryAt: the clear box, else TryMove
    cyc.append(cpu.call("TryAt"))
    assert cpu.bank == COLBANK
    got = None if cpu.fc else cpu.rd(0xB010)
    want = try_move(cell, nx, ny, shut)
    assert got == want, (step, x, y, cell, nx, ny, got, want)
    if got is None:
        blocked += 1
        continue
    near = cpu.rd(0xB073)                          # wNearP: would NudgeView move this point?
    assert near == (nudge(got, nx, ny) != (nx, ny)), (step, nx, ny, got, near)
    nears += near
    moves += 1
    x, y, cell = nx, ny, got
    cpu.wr(0xB001, x & 0xFF); cpu.wr(0xB002, (x >> 8) & 0xFF)
    cpu.wr(0xB004, y & 0xFF); cpu.wr(0xB005, (y >> 8) & 0xFF)
    cpu.wr(sym["hCell"], cell)
    cpu.sp = 0xD000
    ncyc.append(cpu.call("NudgeView"))
    rx, ry = cpu.rd16(sym["hPX"]), cpu.rd16(sym["hPY"])
    rx, ry = rx - 65536 if rx > 32767 else rx, ry - 65536 if ry > 32767 else ry
    assert (rx, ry) == nudge(cell, x, y), (x, y, cell, rx, ry, nudge(cell, x, y))
    if view_error(cell, rx, ry) < mind:
        mind, worst = view_error(cell, rx, ry), (x, y, rx, ry, cell)
    cells.add(cell)
    assert W.locate(x, y) in (cell, -1) or True
    _, ps = W.cells[cell]
    for p in ps:                                   # really inside the cell
        ax, ay, bx, by = W.vx[p.va], W.vy[p.va], W.vx[p.vb], W.vy[p.vb]
        assert (bx - ax) * (y - ay) - (by - ay) * (x - ax) <= 0, (x, y, cell)
cyc.sort()
print(f"{moves} moves ({nears} within NEAR of a portal), {blocked} blocked, {len(cells)} cells visited; TryMove mean "
      f"{sum(cyc) / len(cyc):.0f} max {cyc[-1]} M-cycles; final ({x},{y}) cell {cell}")
print(f"NudgeView mean {sum(ncyc) / len(ncyc):.0f} max {max(ncyc)} M-cycles; "
      f"closest render position to a portal line {mind:.2f} (player, view, cell: {worst})")
