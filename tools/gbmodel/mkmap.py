"""Pack a compiled map (.cells, doors opened) into one 16 KB ROM bank for the GBC renderer.

Layout (bank-relative addresses, bank mapped at $4000):
  $4000 VXL  $4300 VXH  $4600 VYL  $4900 VYH    vertex coordinates, 768 entries max
  $4C00 sectors, 8 bytes: floor(2) ceil(2) ceiling shade, floor shade, sky, door slot + 1
        (doors: the renderer reads the current ceiling from wDoorC instead)
  $4F00 cells, 4 bytes: sector, piece count, piece pointer (2)
  $5300 pieces, 10 bytes: va(2) vb(2) phi(2) nbr rev flags lightrow
        rev (portals): index of the same segment reversed in cell nbr, where the renderer
        starts walking nbr ($FF: none, walk all of it); the back sector is nbr's sector
        flags bits 0-1: 0 wall, 1 portal, 2 implicit portal; bit 2: sky hack;
        bit 3: vertical line, bit 4: horizontal line; bit 5: faces the viewer iff the
        viewer's x (vertical) or y (horizontal) is greater than the line's
        lightrow: (light + axis bonus) >> 3, the row of the shade table
Collision bank (col.bin), for player movement:
  $4000 cells, 4 bytes: piece count, door slot + 1 of the cell's sector (0: none), record pointer (2)
  $4400 records, 12 bytes: ax(2) ay(2) dx(2) dy(2) T(2) nbr flags
        blocking lines (walls, steps over STEP, gaps under HEIGHT): T = RADIUS * |b - a|,
        flags 0. Passable portals (crossing one moves the player into cell nbr):
        T = NEAR * |b - a|, flags bit 0 set, bits 1-2 the unit step that moves a point
        away from the line into the cell (0 +x, 1 -x, 2 +y, 3 -y): the view is rendered
        from at least NEAR units inside the cell, as projection breaks down on the line.
        flags bit 3: vertical line, bit 4: horizontal; bit 5: the inward distance is
        +(x - ax) (vertical) or +(y - ay) (horizontal), else its negation. These lines
        are tested by comparing one coordinate, with no multiplication.
        flags bit 6: a door portal, passable only while the door is open (blocking like a
        wall otherwise); bit 7: the door is the neighbour cell's sector, else this cell's.
        Door lines are all axis-aligned, so T is not needed for the wall test.
usage: mkmap.py TABLES CELLS OUTDIR
"""
import math
import os
import struct
import sys

from gbrender import LOG_CEIL_Z, LOG_FLOOR_Z, Tables, World

VX, SECT, CELLS, PIECES = 0x4000, 0x4C00, 0x4F00, 0x5300


def door_slots(Wc):
    """Sectors that are closed in the WAD are doors, in slot order."""
    return [s for s, sec in enumerate(Wc.sectors) if sec[1] <= sec[0]]


def build(T, W, doors=()):
    rom = bytearray(0x4000)
    assert all(c > f for f, c, *_ in W.sectors), "the map is built with doors open"
    assert len(W.vx) <= 768 and len(W.sectors) * 8 <= CELLS - SECT
    for i, (x, y) in enumerate(zip(W.vx, W.vy)):
        for base, v in ((0x0000, x), (0x0600, y)):
            rom[base + i] = v & 0xFF
            rom[base + 0x300 + i] = (v >> 8) & 0xFF
    for s, (fl, ce, light, sky, fmat, cmat) in enumerate(W.sectors):
        sc = 5 if sky else T.shade(light, LOG_CEIL_Z >> 7)
        sf = T.shade(light + (48 if fmat == 1 else 0), LOG_FLOOR_Z >> 7)
        rom[SECT - 0x4000 + 8 * s:SECT - 0x4000 + 8 * s + 8] = struct.pack(
            "<hhBBBB", fl, ce, sc, sf, 1 if sky else 0, doors.index(s) + 1 if s in doors else 0)
    ptr = PIECES
    assert len(W.cells) * 4 <= PIECES - CELLS
    for c, (sec, ps) in enumerate(W.cells):
        rom[CELLS - 0x4000 + 4 * c:CELLS - 0x4000 + 4 * c + 4] = struct.pack("<BBH", sec, len(ps), ptr)
        F = W.sectors[sec]
        for p in ps:
            if p.kind == 1:
                kind = 2 if (not p.isseg and p.back == sec) else 1
                sky = 4 if (F[3] and W.sectors[p.back][3]) else 0
                assert W.cells[p.nbr][0] == p.back
                rev = p.rev & 0xFF
            else:
                kind, sky, rev = 0, 0, 0
            lightrow = min(max(F[2] + p.axis, 0), 255) >> 3
            ax, ay, bx, by = W.vx[p.va], W.vy[p.va], W.vx[p.vb], W.vy[p.vb]
            if ax == bx:                         # vertical: front iff px > ax (b above a)
                axis = 0x08 | (0x20 if by > ay else 0)
            elif ay == by:                       # horizontal: front iff py > ay (b left of a)
                axis = 0x10 | (0x20 if bx < ax else 0)
            else:
                axis = 0
            rec = struct.pack("<HHHBBBB", p.va, p.vb, p.phi, max(p.nbr, 0), rev, kind | sky | axis, lightrow)
            rom[ptr - 0x4000:ptr - 0x4000 + 10] = rec
            ptr += 10
    assert ptr <= 0x8000, hex(ptr)
    return bytes(rom), ptr


RADIUS, STEP, HEIGHT, NEAR = 16, 24, 56, 3
START = (1056, -3616, 0x4000)


STEPS = ((1, 0), (-1, 0), (0, 1), (0, -1))     # NudgeView's unit steps, by push code


def passable(W, sec, p):
    if p.kind != 1:
        return False
    F, B = W.sectors[sec], W.sectors[p.back]
    return p.back == sec or (B[0] - F[0] <= STEP and min(B[1], F[1]) - max(B[0], F[0]) >= HEIGHT)


def toward(W, sec, ps, p, k):
    """How many passable portals meeting p at a corner a step along push code k moves toward."""
    sx, sy = STEPS[k]
    n = 0
    for q in ps:
        if q is p or not passable(W, sec, q) or not {q.va, q.vb} & {p.va, p.vb}:
            continue
        dx, dy = W.vx[q.vb] - W.vx[q.va], W.vy[q.vb] - W.vy[q.va]
        n += sx * dy - sy * dx < 0                       # against q's inward normal (dy, -dx)
    return n


def build_col(W, doors=()):
    rom = bytearray(0x4000)
    ptr = 0x4400
    assert len(W.cells) * 4 <= 0x400
    for c, (sec, ps) in enumerate(W.cells):
        # pieces that rounded to zero length bound nothing (and would read as axis-aligned lines)
        ps = [p for p in ps if (W.vx[p.va], W.vy[p.va]) != (W.vx[p.vb], W.vy[p.vb])]
        rom[4 * c:4 * c + 4] = struct.pack("<BBH", len(ps), doors.index(sec) + 1 if sec in doors else 0, ptr)
        F = W.sectors[sec]
        for p in ps:
            ax, ay, bx, by = W.vx[p.va], W.vy[p.va], W.vx[p.vb], W.vy[p.vb]
            L = math.hypot(bx - ax, by - ay)
            T, nbr, flags = min(round(RADIUS * L), 0xFFFF), 0, 0
            if p.kind == 1:
                B = W.sectors[p.back]
                if p.back == sec or (B[0] - F[0] <= STEP and min(B[1], F[1]) - max(B[0], F[0]) >= HEIGHT):
                    dx, dy = bx - ax, by - ay            # inward normal is (dy, -dx)
                    push = (0 if dy > 0 else 1) if abs(dy) >= abs(dx) else (2 if dx < 0 else 3)
                    if dx and dy:
                        # a sloped portal can be left along either axis: take the one that does
                        # not lead into another passable portal of the cell (a narrow corner)
                        push = min((0 if dy > 0 else 1, 2 if dx < 0 else 3),
                                   key=lambda k: (toward(W, sec, ps, p, k), k != push))
                    T, nbr, flags = round(NEAR * L), p.nbr, 1 | push << 1
                    if sec in doors or p.back in doors:
                        assert ax == bx or ay == by, "door lines must be axis-aligned"
                        flags |= 0x40 | (0x80 if p.back in doors else 0)
            if ax == bx:                         # inward distance = +-(x - ax): bit 5 when +
                flags |= 0x08 | (0x20 if by > ay else 0)
            elif ay == by:
                flags |= 0x10 | (0x20 if bx < ax else 0)
            rom[ptr - 0x4000:ptr - 0x4000 + 12] = struct.pack("<hhhhHBB", ax, ay, bx - ax, by - ay, T, nbr, flags)
            ptr += 12
    assert ptr <= 0x8000, hex(ptr)
    return bytes(rom)


if __name__ == "__main__":
    T, W, Wc = Tables(sys.argv[1]), World(sys.argv[2]), World(sys.argv[2], doors=False)
    doors = door_slots(Wc)
    assert len(doors) <= 8
    rom, end = build(T, W, doors)
    os.makedirs(sys.argv[3], exist_ok=True)
    open(os.path.join(sys.argv[3], "map.bin"), "wb").write(rom)
    open(os.path.join(sys.argv[3], "col.bin"), "wb").write(build_col(W, doors))
    with open(os.path.join(sys.argv[3], "map.inc"), "w") as f:
        f.write(f"DEF NVERTS EQU {len(W.vx)}\nDEF NCELLS EQU {len(W.cells)}\nDEF NSECTORS EQU {len(W.sectors)}\n")
        f.write(f"DEF NDOORS EQU {len(doors)}\n")
        f.write("MACRO DOORTAB                  ; per door: closed ceiling (= floor), open ceiling\n")
        for s in doors:
            f.write(f"    dw {Wc.sectors[s][1]}, {W.sectors[s][1]}   ; sector {s}\n")
        f.write("ENDM\n")
        sx, sy, sa = START                       # E1M1 player 1 start
        f.write(f"DEF START_X EQU {sx}\nDEF START_Y EQU {sy}\nDEF START_ANG EQU {sa}\n"
                f"DEF START_CELL EQU {W.locate(sx, sy)}\n")
    print(f"{len(W.vx)} vertices, {len(W.cells)} cells, {sum(len(p) for _, p in W.cells)} pieces; "
          f"bank used up to ${end:04X}")
