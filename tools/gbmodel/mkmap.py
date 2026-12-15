"""Pack a compiled map (.cells, doors opened) into one 16 KB ROM bank for the GBC renderer.

Layout (bank-relative addresses, bank mapped at $4000):
  $4000 VXL  $4300 VXH  $4600 VYL  $4900 VYH    vertex coordinates, 768 entries max
  $4C00 sectors, 8 bytes: floor(2) ceil(2) ceiling shade, floor shade (each | hue << 4),
        light slot, door slot + 1
        (light slot k > 0: a light effect; the shades and a dim of the light rows are in wLight)
        (doors: the renderer reads the current ceiling from wDoorC instead; moving floors take
        the slot pair 4 + 2k, 5 + 2k: slot + 1 = 5 + 2k, the ceiling at wDoorC + 2 * (4 + 2k)
        and the current floor at wDoorC + 2 * (slot + 1))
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
        flags 0, nbr $FF for a wall, else the cell beyond (read only by the game's Relist).
        Passable portals (crossing one moves the player into cell nbr):
        T = NEAR * |b - a|, flags bit 0 set, bits 1-2 the unit step that moves a point
        away from the line into the cell (0 +x, 1 -x, 2 +y, 3 -y): the view is rendered
        from at least NEAR units inside the cell, as projection breaks down on the line.
        flags bit 3: vertical line, bit 4: horizontal; bit 5: the inward distance is
        +(x - ax) (vertical) or +(y - ay) (horizontal), else its negation. These lines
        are tested by comparing one coordinate, with no multiplication.
        flags bit 6: a door portal, passable only while the door is open (blocking like a
        wall otherwise); bit 7: the door is the neighbour cell's sector, else this cell's.
        Door lines are all axis-aligned, so T is not needed for the wall test.
        Lines next to a moving floor (movers) are dynamic: passable only while the floor is in
        a range [lo, hi] (DYNTAB, one pass byte each in wDynPass, set by the game). A cell
        holding any has $C0 + base for its door slot + 1; record i of n has pass byte
        base + n - 1 - i (TryMove's count left). Flags bit 6 as for a door (bit 7 clear). An
        axis-aligned one is one portal record; a sloped one is a portal record (skipped by the
        wall test) and an extra wall record with bit 6 (T = RADIUS * |b - a|, no wall while
        the line is open).
Clear boxes (boxes.bin, 8 tables of 256 bytes: x0, y0, x1, y1, each low bytes then high bytes,
indexed by cell): an axis-aligned box per cell whose points pass TryMove in that cell whatever
the doors and movers do: at least NEAR (by T) inside every plain portal, and RADIUS * (|dx| + |dy|)
inside every other line, a wall or a line that can shut, so no line blocks, none is crossed and
NudgeView would not move the point. TryAt tests it first and skips TryMove for a point inside.
A cell with no room for one gets an empty box (x0 = $7FFF, x1 = $8000).
Relist boxes (relbox.bin, the same layout): per cell, a box whose points reach no other cell
for Relist (gbrender.mover_cells is empty): on the cell's side of every portal by MOVR (an
axis-aligned one, whose test is its box grown by MOVR) or by the record's own MOVR |b - a| term
(a sloped one), and inside its walls. CallRelist tests it and has Relist only unlink a mover
inside.
usage: mkmap.py TABLES CELLS OUTDIR
"""
import math
import os
import struct
import sys

from gbrender import CEIL_Z, FLOOR_Z, HUESH, MOVR, SKY, Tables, World, mover_cells, plane_shade

VX, SECT, CELLS, PIECES = 0x4000, 0x4C00, 0x4F00, 0x5300


def door_slots(Wc):
    """Sectors that are closed in the WAD are doors, in slot order."""
    return [s for s, sec in enumerate(Wc.sectors) if sec[1] <= sec[0]]


# Moving floors (linuxdoom p_floor.c, p_plats.c), from the map's specials (World.movers, made by
# mapcomp's cells.specials): the kind 0 lowers once to the highest neighbouring floor + 8
# (special 36, turboLower); kind 1 is a platform that lowers to the lowest neighbouring floor (or
# its own), waits 3 s and returns (special 88, downWaitUpStay). Both move 4 units per tic.
# Triggers (World.triggers): walk-over lines (WAD line, its ends), the mover they start, and
# whether they work again (WR) or once (W1).


# Sector light effects (linuxdoom p_lights.c; World.lights, from the map's specials): the kind 0 blinks at random
# (special 1, P_SpawnLightFlash), 1 glows (special 8, P_SpawnGlowingLight), 2 strobes slowly in
# sync (special 12, P_SpawnStrobeFlash(SLOWDARK, 1)). Sectors with the same kind and lights share
# a light slot (k + 1). The renderer dims every light row of a slot's sectors by
# max >> 3 - light >> 3, the current light, never below row 0.
WLIGHT = 0xCEC0


def light_slots(W):
    """[(kind, max light, min light, [sectors])] in slot order (slot k + 1)."""
    out = []
    for s, kind in W.lights:
        mx = W.sectors[s][2]
        mn = min([mx] + [W.sectors[n][2] for n in neighbours(W, s)])
        if kind == 2 and mn == mx:
            mn = 0
        for o in out:
            if o[:3] == (kind, mx, mn):
                o[3].append(s)
                break
        else:
            out.append((kind, mx, mn, [s]))
    return out


def light_rows(T, W, slot):
    """32 x (ceiling shade, floor shade, dim) of a light slot, by the current light >> 3."""
    kind, mx, mn, secs = slot
    F = W.sectors[secs[0]]
    assert all(W.sectors[s][2:5] == F[2:5] for s in secs) and not F[3]
    rows = [min(max(F[2] + p.axis, 0), 255) >> 3 for s in secs for sec, ps in W.cells if sec == s for p in ps]
    fa, ca = W.plight[secs[0]]
    assert all(W.plight[s] == (fa, ca) for s in secs)
    rc = rf = F[2] >> 3
    lo = min(rows + [rc, rf])
    out = []
    for r in range(32):
        d = min(max((mx >> 3) - r, 0), lo)
        out.append((plane_shade(rc - d, ca, CEIL_Z), plane_shade(rf - d, fa, FLOOR_Z), d))
    return out


def light_init(T, W, levels=None):
    """({address: byte} of wLight, {sector: dim}) with each light slot at levels[k] (default:
    its max light)."""
    ram, dim = {}, {}
    for k, slot in enumerate(light_slots(W)):
        lv = slot[1] if levels is None else levels[k]
        sc, sf, d = light_rows(T, W, slot)[lv >> 3]
        ram.update({WLIGHT + 3 * k: sc, WLIGHT + 3 * k + 1: sf, WLIGHT + 3 * k + 2: d})
        dim.update({s: d for s in slot[3]})
    return ram, dim


def set_lights(cpu, T, W, rng=None):
    """Write wLight in the simulator: every light slot at its max light, or with rng at a random
    light in its range. -> {sector: dim} for the model (Renderer.ldim)."""
    levels = None
    if rng:
        levels = [rng.choice((mn, mx, rng.randint(mn, mx))) for _, mx, mn, _ in light_slots(W)]
    ram, dim = light_init(T, W, levels)
    for a, v in ram.items():
        cpu.wr(a, v)
    return dim


def neighbours(W, s):
    return {p.back for cs, ps in W.cells if cs == s for p in ps if p.kind == 1 and p.back != s}


def movers(W):
    """Per mover: (sector, slot + 1, kind, low, high, start)."""
    out = []
    for k, (s, kind) in enumerate(W.movers):
        f = W.sectors[s][0]
        nf = [W.sectors[b][0] for b in neighbours(W, s)]
        if kind == 0:
            low = max(nf)
            low = low + 8 if low != f else low
            out.append((s, 5 + 2 * k, kind, low, f, f))
        else:
            out.append((s, 5 + 2 * k, kind, min(min(nf), f), f, f))
    return out


def ram_init(W, Wc):
    """{address: 16-bit value} of wDoorC as the game starts with doors open: the door ceilings,
    the moving floors' ceilings and floors."""
    ram = {0xCEA0 + 2 * k: W.sectors[s][1] for k, s in enumerate(door_slots(Wc))}
    for s, slot1, kind, low, high, start in movers(W):
        ram[0xCEA0 + 2 * (slot1 - 1)] = W.sectors[s][1]
        ram[0xCEA0 + 2 * slot1] = start
    return ram


def build(T, W, doors=()):
    rom = bytearray(0x4000)
    assert all(c > f for f, c, *_ in W.sectors), "the map is built with doors open"
    assert len(W.vx) <= 768 and len(W.sectors) * 8 <= CELLS - SECT
    for i, (x, y) in enumerate(zip(W.vx, W.vy)):
        for base, v in ((0x0000, x), (0x0600, y)):
            rom[base + i] = v & 0xFF
            rom[base + 0x300 + i] = (v >> 8) & 0xFF
    slot1 = {s: doors.index(s) + 1 for s in doors}
    slot1.update({m[0]: m[1] for m in movers(W)})
    assert len(doors) <= 4 and not set(doors) & {m[0] for m in movers(W)}
    lslot = {s: k + 1 for k, sl in enumerate(light_slots(W)) for s in sl[3]}
    assert len(lslot) == len(W.lights)
    for s, (fl, ce, light, sky, fmat, cmat) in enumerate(W.sectors):
        fh, ch = W.shue[s]
        fa, ca = W.plight[s]
        sc = (SKY if sky else plane_shade(light >> 3, ca, CEIL_Z)) | ch << HUESH
        sf = plane_shade(light >> 3, fa, FLOOR_Z) | fh << HUESH
        rom[SECT - 0x4000 + 8 * s:SECT - 0x4000 + 8 * s + 8] = struct.pack(
            "<hhBBBB", fl, ce, sc, sf, lslot.get(s, 0), slot1.get(s, 0))
    ptr = PIECES
    assert len(W.cells) * 4 <= PIECES - CELLS
    for c, (sec, ps) in enumerate(W.cells):
        rom[CELLS - 0x4000 + 4 * c:CELLS - 0x4000 + 4 * c + 4] = struct.pack("<BBH", sec, len(ps), ptr)
        F = W.sectors[sec]
        for p in ps:
            if p.kind == 1:
                kind = 2 if (p.isseg == 2 or not p.isseg and p.back == sec) else 1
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


TLISTS, TSETUP = 0x4000, 0x4C00


def build_tex(W):
    """Wall line and seam lists and per-piece texture slots for TEXBANK (gb/src/texture.asm):
    the lists from TLISTS (shared where equal), the slots at the pieces' own addresses."""
    import gbrender
    body, index = bytearray(), {}

    def put(key, data):
        if not key[1]:
            return 0
        if key not in index:
            index[key] = TLISTS + len(body)
            body.extend(data)
        return index[key]

    slots = bytearray()
    for c, (sec, ps) in enumerate(W.cells):
        for p in ps:
            rec = bytearray(10)
            for k, part in enumerate(p.tx):
                if part is None:
                    continue
                L, S = part
                ln = bytearray()
                for f, t in L:
                    ln += bytes([gbrender.TMULPG + f, t])
                sm = bytearray()
                for d, t in S:
                    assert d < 0xFF00
                    sm += bytes([d & 0xFF, d >> 8, t])
                a1 = put(("l", tuple(L)), ln + b"\0")
                a2 = put(("s", tuple(S)), sm + b"\xff\xff")
                rec[4 * k:4 * k + 4] = a1.to_bytes(2, "little") + a2.to_bytes(2, "little")
            rec[8] = int(any(rec[:8]))
            rec[9] = p.hue[0] << 5 | p.hue[1]    # the walls' hues (TexHook)
            slots += rec
    assert TLISTS + len(body) <= TSETUP, hex(len(body))
    assert PIECES + len(slots) <= 0x8000
    return bytes(body), bytes(slots)


RADIUS, STEP, HEIGHT, NEAR = 16, 24, 56, 3
TRIGHALF = 52                   # half the longest move in one frame (game.asm: MAXTICKS x WALK x sqrt 2 / 2)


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


def pass_range(W, sec, p):
    """For a portal between a moving floor and another sector: None if passability does not
    depend on the floor's height, else the (lo, hi) range of heights where it is passable
    (empty: never)."""
    mv = {m[0]: m for m in movers(W)}
    if p.kind != 1 or p.back == sec or not ({sec, p.back} & set(mv)):
        return None
    assert not {sec, p.back} <= set(mv)
    s, _, _, low, high, _ = mv[sec if sec in mv else p.back]
    ok = []
    for m in range(low, high + 1):
        F, B = list(W.sectors[sec]), list(W.sectors[p.back])
        (F if sec == s else B)[0] = m
        ok.append(B[0] - F[0] <= STEP and min(B[1], F[1]) - max(B[0], F[0]) >= HEIGHT)
    if all(ok):
        return None
    hs = [low + i for i, v in enumerate(ok) if v]
    if not hs:
        return (1, 0)
    assert hs == list(range(hs[0], hs[-1] + 1)), "the passable heights must form one range"
    return (hs[0], hs[-1])


def build_col(W, doors=()):
    """The collision bank, and the dynamic lines: (pass byte, mover, lo, hi) each."""
    rom = bytearray(0x4000)
    ptr = 0x4400
    assert len(W.cells) * 4 <= 0x400
    mk = {m[0]: k for k, m in enumerate(movers(W))}
    dyn, base = [], 0
    for c, (sec, ps) in enumerate(W.cells):
        # pieces that rounded to zero length bound nothing (and would read as axis-aligned lines)
        ps = [p for p in ps if (W.vx[p.va], W.vy[p.va]) != (W.vx[p.vb], W.vy[p.vb])]
        recs, dranges = [], []
        F = W.sectors[sec]
        for p in ps:
            ax, ay, bx, by = W.vx[p.va], W.vy[p.va], W.vx[p.vb], W.vy[p.vb]
            L = math.hypot(bx - ax, by - ay)
            T, nbr, flags = min(round(RADIUS * L), 0xFFFF), 0xFF, 0
            rng = pass_range(W, sec, p)
            dr = None
            if p.kind == 1:
                nbr = p.nbr if p.nbr >= 0 else 0xFF   # (also for portals that block: Relist)
                B = W.sectors[p.back]
                if rng is not None and rng[0] <= rng[1]:
                    dr = (mk[sec if sec in mk else p.back], *rng)
                if dr or (rng is None and (p.back == sec or (B[0] - F[0] <= STEP and min(B[1], F[1]) - max(B[0], F[0]) >= HEIGHT))):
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
                        assert not dr
                        flags |= 0x40 | (0x80 if p.back in doors else 0)
                    if dr:
                        flags |= 0x40
            if ax == bx:                         # inward distance = +-(x - ax): bit 5 when +
                flags |= 0x08 | (0x20 if by > ay else 0)
            elif ay == by:
                flags |= 0x10 | (0x20 if bx < ax else 0)
            recs.append(struct.pack("<hhhhHBB", ax, ay, bx - ax, by - ay, T, nbr, flags))
            dranges.append(dr)
            if dr and ax != bx and ay != by:     # sloped: its wall is a second record
                recs.append(struct.pack("<hhhhHBB", ax, ay, bx - ax, by - ay,
                                        min(round(RADIUS * L), 0xFFFF), p.nbr, 0x40))
                dranges.append(dr)
        slot = doors.index(sec) + 1 if sec in doors else 0
        if any(dranges):
            assert not slot and base + len(recs) <= 0x40
            slot = 0xC0 + base
            n = len(recs)
            dyn += [(base + n - 1 - i, *d) for i, d in enumerate(dranges) if d]
            base += n
        rom[4 * c:4 * c + 4] = struct.pack("<BBH", len(recs), slot, ptr)
        for r in recs:
            rom[ptr - 0x4000:ptr - 0x4000 + 12] = r
            ptr += 12
    assert ptr <= 0x7600, hex(ptr)                # the game's code from $7600 (Relist, TryMove)
    return bytes(rom), dyn


def clear_lines(col, c):
    """Cell c's records as (ax, ay, dx, dy, T): the point is clear iff cross + T <= 0 for all."""
    n, _, ptr = struct.unpack_from("<BBH", col, 4 * c)
    out = []
    for i in range(n):
        ax, ay, dx, dy, T, nbr, f = struct.unpack_from("<hhhhHBB", col, ptr - 0x4000 + 12 * i)
        if not (f & 1 and not f & 0x40):
            T = max(T, RADIUS * (abs(dx) + abs(dy)))
        out.append((ax, ay, dx, dy, T))
    return out


def box_ok(lines, x0, y0, x1, y1):
    return x0 <= x1 and y0 <= y1 and all(
        dx * (y - ay) - dy * (x - ax) + T <= 0
        for ax, ay, dx, dy, T in lines for x in (x0, x1) for y in (y0, y1))


def clear_box(lines, N=64):
    """The largest box (by area, on a grid of N + 1 rows) in the region all lines leave clear."""
    ys = [ay for ax, ay, *_ in lines] + [ay + dy for ax, ay, dx, dy, T in lines]
    ylo, yhi = min(ys), max(ys)

    def xs(y):
        lo, hi = -1e9, 1e9
        for ax, ay, dx, dy, T in lines:         # dy * (x - ax) >= dx * (y - ay) + T
            r = dx * (y - ay) + T
            if dy > 0:
                lo = max(lo, ax + r / dy)
            elif dy < 0:
                hi = min(hi, ax + r / dy)
            elif r > 0:
                return None
        return (lo, hi) if lo <= hi else None
    Y = [ylo + (yhi - ylo) * i / N for i in range(N + 1)]
    X = [xs(y) for y in Y]
    best = None
    for i in range(N + 1):
        if X[i] is None:
            continue
        lo, hi = X[i]
        for j in range(i, N + 1):
            if X[j] is None:
                break
            lo, hi = max(lo, X[j][0]), min(hi, X[j][1])
            if lo > hi:
                break
            b = (math.ceil(lo), math.ceil(Y[i]), math.floor(hi), math.floor(Y[j]))
            for k in range(4):                  # rounding: shrink until exactly clear
                if box_ok(lines, *b):
                    break
                b = (b[0] + 1, b[1] + 1, b[2] - 1, b[3] - 1)
            else:
                continue
            a = (b[2] - b[0] + 1) * (b[3] - b[1] + 1)
            if b[0] <= b[2] and b[1] <= b[3] and (best is None or a > best[0]):
                best = (a, b)
    return best[1] if best else None


def relist_lines(col, c):
    """Cell c's records as (ax, ay, dx, dy, T) for Relist: a point with cross + T <= 0 for all
    is MOVR clear of every portal line's test (mover_cells), and inside the walls."""
    n, _, ptr = struct.unpack_from("<BBH", col, 4 * c)
    out = []
    for i in range(n):
        ax, ay, dx, dy, T, nbr, f = struct.unpack_from("<hhhhHBB", col, ptr - 0x4000 + 12 * i)
        if nbr == 0xFF:
            T = 0
        elif f & 0x18:
            assert dx == 0 or dy == 0
            T = MOVR * (abs(dx) + abs(dy))
        else:
            T = 8 * T if f & 1 else T + (T >> 1)
        out.append((ax, ay, dx, dy, T))
    return out


def build_boxes(col, ncells, lines=None):
    lines = lines or clear_lines
    out = bytearray(8 * 256)
    for c in range(256):
        b = clear_box(lines(col, c)) if c < ncells else None
        if b is None:
            b = (0x7FFF, 0x7FFF, -0x8000, -0x8000)
        else:
            assert box_ok(lines(col, c), *b)
        for k, v in enumerate(b):
            out[512 * k + c], out[512 * k + 256 + c] = v & 0xFF, (v >> 8) & 0xFF
    return bytes(out)


if __name__ == "__main__":
    T, W, Wc = Tables(sys.argv[1]), World(sys.argv[2]), World(sys.argv[2], doors=False)
    doors = door_slots(Wc)
    assert len(doors) <= 8
    rom, end = build(T, W, doors)
    os.makedirs(sys.argv[3], exist_ok=True)
    open(os.path.join(sys.argv[3], "map.bin"), "wb").write(rom)
    import hues                          # the view's BG palettes, then the hurt set (game.asm)
    pal = bytearray()
    for hurt in (False, True):
        for k in range(8):
            for c in (hues.HURT if hurt and k != 1 else hues.PALETTES[k]):
                pal += hues.rgb555(c).to_bytes(2, "little")
    open(os.path.join(sys.argv[3], "palettes.bin"), "wb").write(pal)
    # floor and ceiling grids (gb/src/grid.asm): per sector, World.gridoff (bit 0: no ceiling
    # grid, the sky; bit 1: no floor grid, a liquid)
    open(os.path.join(sys.argv[3], "gridoff.bin"), "wb").write(bytes(W.gridoff).ljust(256, b"\0"))
    tst, tsl = build_tex(W)
    open(os.path.join(sys.argv[3], "texlists.bin"), "wb").write(tst)
    open(os.path.join(sys.argv[3], "texslots.bin"), "wb").write(tsl)
    col, dyn = build_col(W, doors)
    open(os.path.join(sys.argv[3], "col.bin"), "wb").write(col)
    open(os.path.join(sys.argv[3], "boxes.bin"), "wb").write(build_boxes(col, len(W.cells)))
    rel = build_boxes(col, len(W.cells), relist_lines)
    for c in range(len(W.cells)):                  # (belt and braces: the corners and centre)
        x0, y0, x1, y1 = (int.from_bytes(rel[512 * k + c:512 * k + 257 + c:256], "little", signed=True)
                          for k in range(4))
        if x0 <= x1:
            for x, y in ((x0, y0), (x1, y0), (x0, y1), (x1, y1), ((x0 + x1) // 2, (y0 + y1) // 2)):
                assert not mover_cells(col, c, x, y), (c, x, y)
    open(os.path.join(sys.argv[3], "relbox.bin"), "wb").write(rel)
    with open(os.path.join(sys.argv[3], "map.inc"), "w") as f:
        f.write(f"DEF NVERTS EQU {len(W.vx)}\nDEF NCELLS EQU {len(W.cells)}\nDEF NSECTORS EQU {len(W.sectors)}\n")
        f.write(f"DEF NDOORS EQU {len(doors)}\n")
        f.write("MACRO DOORTAB                  ; per door: closed ceiling (= floor), open ceiling\n")
        for s in doors:
            f.write(f"    dw {Wc.sectors[s][1]}, {W.sectors[s][1]}   ; sector {s}\n")
        f.write("ENDM\n")
        mv = movers(W)
        f.write(f"DEF NMOVERS EQU {len(mv)}\n")
        f.write("MACRO MOVERTAB                 ; per mover: ceiling, start floor, low, high (^ $8000), kind, 0\n")
        for s, slot1, kind, low, high, start in mv:
            f.write(f"    dw {W.sectors[s][1]}, {start}, {low} ^ $8000, {high} ^ $8000\n    db {kind}, 0   ; sector {s}\n")
        f.write("ENDM\n")
        f.write(f"DEF NDYN EQU {len(dyn)}\n")
        f.write("MACRO DYNTAB                   ; per dynamic line: pass byte ($C0 + i), mover, lo, hi (^ $8000)\n")
        for i, k, lo, hi in dyn:
            f.write(f"    db $C0 + {i}, {k}\n    dw {lo} ^ $8000, {hi} ^ $8000\n")
        f.write("ENDM\n")
        f.write(f"DEF NTRIG EQU {len(W.triggers)}\n")
        f.write("MACRO TRIGTAB                  ; per trigger: ax ay dx dy, mover, repeat, 0, 0 (flags for\n"
                "                               ; Cross), bounding box + RADIUS (+ TRIGHALF across): x0 x1 y0 y1 (^ $8000)\n")
        for line, (ax, ay), (bx, by), k, rep in W.triggers:
            # Across the line, the box reaches TRIGHALF further: the halfway point of a frame's
            # move over it lies up to half that move from it (8 ticks of 9 units, diagonally).
            ln = math.hypot(bx - ax, by - ay)
            sx = RADIUS + round(TRIGHALF * abs(by - ay) / ln)
            sy = RADIUS + round(TRIGHALF * abs(bx - ax) / ln)
            f.write(f"    dw {ax}, {ay}, {bx - ax}, {by - ay}   ; line {line}\n    db {k}, {int(rep)}, 0, 0\n"
                    f"    dw {min(ax, bx) - sx} ^ $8000, {max(ax, bx) + sx} ^ $8000, "
                    f"{min(ay, by) - sy} ^ $8000, {max(ay, by) + sy} ^ $8000\n")
        f.write("ENDM\n")
        ls = light_slots(W)
        f.write(f"DEF NLIGHTS EQU {len(ls)}\n")
        f.write("MACRO LIGHTTAB                 ; per light slot: kind, max light, min light, 0\n")
        for kind, mx, mn, secs in ls:
            f.write(f"    db {kind}, {mx}, {mn}, 0   ; sectors {secs}\n")
        f.write("ENDM\n")
        f.write("MACRO LIGHTROWS                ; per light slot, by light >> 3: ceiling shade, floor shade, dim\n")
        for sl in ls:
            for r in light_rows(T, W, sl):
                f.write(f"    db {r[0]}, {r[1]}, {r[2]}\n")
        f.write("ENDM\n")
        sx, sy, sa = W.start                     # player 1's start (angle in degrees)
        sa = round(sa * 65536 / 360) & 0xFFFF
        f.write(f"DEF START_X EQU {sx}\nDEF START_Y EQU {sy}\nDEF START_ANG EQU {sa}\n"
                f"DEF START_CELL EQU {W.locate(sx, sy)}\n")
        (ax, ay), (bx, by) = W.exit              # the exit switch: a box pressed against its
        assert ax == bx, "a vertical exit line"  # front (right) side, as deep as the player's
        x0 = ax + 1 if by > ay else ax - 32      # centre can come (RADIUS) plus slack
        f.write(f"DEF EXIT_X0 EQU {x0}\nDEF EXIT_W EQU 32\nDEF EXIT_Y0 EQU {min(ay, by)}\n"
                f"DEF EXIT_H EQU {abs(by - ay)}\n")
    print(f"{len(W.vx)} vertices, {len(W.cells)} cells, {sum(len(p) for _, p in W.cells)} pieces; "
          f"bank used up to ${end:04X}")
