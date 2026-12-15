"""Things of a map (items, decorations, monsters) as one 16 KB ROM bank for the GBC renderer.

Sprites are the WAD's patches reduced to 2x2-unit texels in 4 colours (0 dark .. 3 light),
stored per texel column as runs. A thing is listed in every cell its footprint (a disc of
the sprite's half width) touches, so the renderer can clip it against the windows of those
cells (gb/src/things.asm, Things in gbrender.py).

Layout (bank-relative addresses, bank mapped at $4000):
  $4000 per cell: pointer to its thing list (2), $0000 = none
  $4400 things, 16 bytes: x(2) y(2) floor(2) sprite lightrow facing (256ths of a turn) cell,
        then for monsters health, first of the 3 extra sprites (hit or dying, dead, firing),
        pain chance (256ths), state, timer (0 here), its own sprite. The game copies this
        table to RAM, where things can move, be hurt and die.
  $4C00 sprites (64 at most), 8 bytes: texel columns, texel rows, left offset (units), top offset (2,
        units above the floor), pointer to the column table (2), kind: bit 0 picked up when
        touched, bit 1 counted in the level's items tally, bit 2 rotates: the next 4 sprites
        are its rotations 2-5 (DOOM's A2A8, A3A7, A4A6, A5; 6-8 are 4-2 mirrored), bit 3 its
        column table and runs are in the second sprite bank, bits 4-6 its hue (hues.py)
  $4E00 thing lists: count, thing ids; column tables: per texel column a pointer to its
        runs: count, then (first texel row + RUN_J, end texel row + RUN_J, 2 colour + RUN_C)
        per run: offsets of the row table and of the colour's row writer in the slot page
        (P_ROWS, P_BLK in things.asm), so that ThRun adds nothing
The second sprite bank (things2.bin, from $4E00) holds the same thing lists (Pickups reads them
with that bank mapped), then the column tables and runs of the sprites of BANK2. The game's second bank is a copy of the first (MIRROR in things.asm) but for
those, so the code and tables in it are the same at the same addresses: DrawSlot just maps the
bank of the sprite it draws. Its data must end before the first bank's does.
usage: mkthings.py WAD CELLS OUTDIR [PREVIEW.ppm]
"""
import math
import os
import struct
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "mapcomp"))
import wad as wadlib                     # noqa: E402
from gbrender import World, RUN_J, RUN_C  # noqa: E402
import hues                              # noqa: E402

CELLTAB, THINGS, SPRITES, DATA = 0x4000, 0x4400, 0x4C00, 0x4E00
ROTATIONS = ("A1", "A2A8", "A3A7", "A4A6", "A5")

# doomednum -> sprite lump (first frame); monsters: the lump prefix of their 5 rotations
SPRITE = {
    9: "SPOS", 3004: "POSS", 3001: "TROO", 2035: "BAR1A0",
    2014: "BON1A0", 2015: "BON2A0", 2011: "STIMA0", 2012: "MEDIA0", 2007: "CLIPA0",
    2008: "SHELA0", 2018: "ARM1A0", 2019: "ARM2A0", 2001: "SHOTA0", 2002: "MGUNA0",
    2003: "LAUNA0", 2046: "BROKA0", 2048: "AMMOA0", 2049: "SBOXA0",
    2028: "COLUA0", 48: "ELECA0", 35: "CBRAA0", 24: "POL5A0", 10: "PLAYW0", 12: "PLAYW0",
    15: "PLAYN0",
}
PICKUP = {2014, 2015, 2011, 2012, 2007, 2008, 2018, 2019, 2001, 2002, 2003, 2046, 2048, 2049}
COUNTED = {2014, 2015}                   # DOOM's "items" tally: the bonuses
MONSTER = {"POSS": (20, 200), "SPOS": (30, 170), "TROO": (60, 200)}   # health, pain chance
                                         # (256ths), from info.c
EXTRA = {"POSS": ("H0", "L0", "F1"), "SPOS": ("H0", "L0", "F1"),   # hit (pain, and the start
         "TROO": ("H1", "M0", "G1")}             # of dying), dead, firing (seen from the front:
                                         # a monster fires facing the player; second bank)
BANK2 = {"TROO"}                         # sprites in the second sprite bank
NMISSILE = 3                             # thing slots for fireballs in flight
NDROP = 10                               # ... for dropped items (their chain nodes $E0 + d + 10 k,
                                         # gb/src/things.asm, allow 10)
GAIN = 1.7                               # luminance -> colour: sprites are dark, lift them
BALLGAIN = (3.2, 4.5)                    # the fireball is full bright: lift it more (flight, burst)


def patch(w, name):
    d = w.lump_by_name(name)
    wd, ht, lo, to = struct.unpack_from("<hhhh", d)
    px = [[None] * wd for _ in range(ht)]
    for x in range(wd):
        p = struct.unpack_from("<I", d, 8 + 4 * x)[0]
        while d[p] != 0xFF:
            top, n = d[p], d[p + 1]
            for i in range(n):
                if top + i < ht:
                    px[top + i][x] = d[p + 3 + i]
            p += n + 4
    return px, lo, to


def quantise(px, pal, gain=GAIN):
    """2x2 texels: opaque if at least 2 of 4 pixels are; colour from the mean luminance."""
    ht, wd = len(px), len(px[0])
    tw, th = (wd + 1) // 2, (ht + 1) // 2
    tex = [[None] * tw for _ in range(th)]
    for j in range(th):
        for k in range(tw):
            lum = [pal[px[y][x]] for y in (2 * j, 2 * j + 1) for x in (2 * k, 2 * k + 1)
                   if y < ht and x < wd and px[y][x] is not None]
            if len(lum) >= 2:
                tex[j][k] = min(3, int(sum(lum) / len(lum) / 256 * 4 * gain))
    return tex


def runs(tex, k):
    out, j = [], 0
    while j < len(tex):
        c = tex[j][k]
        if c is None:
            j += 1
            continue
        j0 = j
        while j < len(tex) and tex[j][k] == c:
            j += 1
        out.append((j0, j, c))
    return out


def disc_cells(W, x, y, r):
    """Cells whose polygon is within r of (x, y)."""
    out = []
    for c, (_, ps) in enumerate(W.cells):
        inside, near = True, False
        for p in ps:
            ax, ay, bx, by = W.vx[p.va], W.vy[p.va], W.vx[p.vb], W.vy[p.vb]
            dx, dy = bx - ax, by - ay
            if dx * (y - ay) - dy * (x - ax) > 0:
                inside = False
            L2 = dx * dx + dy * dy
            t = 0 if L2 == 0 else max(0, min(1, ((x - ax) * dx + (y - ay) * dy) / L2))
            if math.hypot(ax + t * dx - x, ay + t * dy - y) < r:
                near = True
        if inside or near:
            out.append(c)
    return out


def build(w, m, W):
    pl = w.lump_by_name("PLAYPAL")
    pal = [0.299 * pl[3 * i] + 0.587 * pl[3 * i + 1] + 0.114 * pl[3 * i + 2] for i in range(256)]
    rom = bytearray(0x4000)
    names, sprites, things, extra = [], [], [], {}
    for t in m.things:
        if t.type not in SPRITE or not t.flags & 4 or t.flags & 16:
            continue
        name = SPRITE[t.type]
        if name not in names:
            kind = (1 if t.type in PICKUP else 0) | (2 if t.type in COUNTED else 0)
            b2 = 8 if name[:4] in BANK2 else 0
            lumps = [name] if len(name) > 4 else [name + r for r in ROTATIONS]
            if len(lumps) > 1:
                kind |= 4                        # rotates: the next 4 sprites are rotations 2-5
            for k, lump in enumerate(lumps):
                names.append(name if k == 0 else lump)
                px, lo, to = patch(w, lump)
                sprites.append((quantise(px, pal), lo, to, (kind if k == 0 else 0) | b2))
            if name in MONSTER:
                extra[name] = len(sprites)
                for k, f in enumerate(EXTRA[name]):
                    names.append(name + f)
                    px, lo, to = patch(w, name + f)
                    sprites.append((quantise(px, pal), lo, to, 8 if k == 2 else b2))
        c = W.locate(t.x, t.y)
        if c < 0:                        # on a cell boundary after rounding: nearest cell
            c = next(iter(disc_cells(W, t.x, t.y, 2)), -1)
            if c < 0:
                print("skipped: outside the map", t)
                continue
        if name == "BAR1A0" and name not in extra:   # barrels: shootable, they explode
            extra[name] = len(sprites)               # (BEXP A-E, combatfar.asm Barrel)
            for f in "ABCDE":
                names.append("BEXP" + f + "0")
                px, lo, to = patch(w, "BEXP" + f + "0")
                sprites.append((quantise(px, pal, GAIN if f < "C" else BALLGAIN[1]), lo, to, 8))
        sec = W.sectors[W.cells[c][0]]
        hp, pain = MONSTER.get(name, (20, 0) if name == "BAR1A0" else (0, 0))
        things.append((t.x, t.y, sec[0], names.index(name), min(max(sec[2], 0), 255) >> 3, c,
                       round(t.angle / 360 * 256) & 0xFF, hp, extra.get(name, 0), pain))
    missile = len(sprites)               # the imp's fireball: flight A B, bursting C D E (combatfar.asm)
    for f in "ABCDE":
        names.append("BAL1" + f + "0")
        px, lo, to = patch(w, "BAL1" + f + "0")
        sprites.append((quantise(px, pal, BALLGAIN[f > "B"]), lo, to, 8))
    assert len(things) <= 128 - NMISSILE and len(sprites) <= 64
    ptr = DATA
    rom2, ptr2 = bytearray(0x4000), DATA
    lists = {}
    for i, (x, y, _, s, _, c, *_) in enumerate(things):
        tex, lo, to, _ = sprites[s]
        r = max(lo, 2 * len(tex[0]) - lo)
        for cc in disc_cells(W, x, y, r):
            lists.setdefault(cc, []).append(i)
    for c in sorted(lists):
        struct.pack_into("<H", rom, CELLTAB - 0x4000 + 2 * c, ptr)
        ids = lists[c]
        rom[ptr - 0x4000] = len(ids)
        rom[ptr - 0x4000 + 1:ptr - 0x4000 + 1 + len(ids)] = bytes(ids)
        ptr += 1 + len(ids)
    nplaced = len(things)                # NDROP slots before the fireballs are for dropped items
    clip = names.index(SPRITE[2007])     # (combatfar.asm, Drop): at 0, 0, in no list, marked
    assert nplaced <= 128 - NMISSILE - NDROP   # dropped (extra 1), as are the spare slots before
    things += [(0, 0, 0, clip, 0, 0, 0, 0, 1, 0)] * (128 - NMISSILE - nplaced)   # them; the last
    things += [(0, 0, 0, missile, 31, 0, 0, 0, 0, 0)] * NMISSILE           # NMISSILE: fireballs
    rom2[DATA - 0x4000:ptr - 0x4000] = rom[DATA - 0x4000:ptr - 0x4000]   # the lists, in both banks
    ptr2 = ptr                           # (Pickups reads them with the second bank mapped)
    for i, (x, y, fl, s, lr, c, ang, hp, ex, pain) in enumerate(things):
        struct.pack_into("<hhhBBBBBBBBBB", rom, THINGS - 0x4000 + 16 * i, x, y, fl, s, lr, ang, c,
                         hp, ex, pain, 0, 0, s)
    for s, (tex, lo, to, kind) in enumerate(sprites):
        tw, th = len(tex[0]), len(tex)
        b, p = (rom2, ptr2) if kind & 8 else (rom, ptr)
        ctab = p
        p += 2 * tw
        for k in range(tw):
            struct.pack_into("<H", b, ctab - 0x4000 + 2 * k, p)
            rs = runs(tex, k)
            b[p - 0x4000] = len(rs)
            p += 1
            for j0, j1, c in rs:
                assert j1 + RUN_J < RUN_C, (s, j1)        # the rows fit below P_BLK
                b[p - 0x4000:p - 0x4000 + 3] = bytes((j0 + RUN_J, j1 + RUN_J, 2 * c + RUN_C))
                p += 3
        if kind & 8:
            ptr2 = p
        else:
            ptr = p
        struct.pack_into("<BBBhHB", rom, SPRITES - 0x4000 + 8 * s, tw, th, lo, to, ctab,
                         kind | hues.sprite_hue(names[s]) << 4)
    assert ptr <= 0x8000 and ptr2 <= ptr, (hex(ptr), hex(ptr2))   # (bank 2 ends first: MIRROR)
    return bytes(rom), ptr, names, sprites, things, lists, bytes(rom2[DATA - 0x4000:ptr2 - 0x4000]), nplaced


def preview(sprites, path):
    """Contact sheet of the quantised sprites, 2x2 pixels per texel (magenta = transparent)."""
    pal = [(16, 12, 8), (92, 66, 42), (168, 136, 96), (236, 214, 172)]
    W_, H_ = 400, 200
    img = [[(255, 0, 255)] * W_ for _ in range(H_)]
    x0 = y0 = 0
    rowh = 0
    for tex, *_ in sprites:
        tw, th = len(tex[0]) * 2, len(tex) * 2
        if x0 + tw > W_:
            x0, y0, rowh = 0, y0 + rowh + 2, 0
        for j, row in enumerate(tex):
            for k, c in enumerate(row):
                if c is not None:
                    for dy in (0, 1):
                        for dx in range(2):
                            if y0 + 2 * j + dy < H_:
                                img[y0 + 2 * j + dy][x0 + 2 * k + dx] = pal[c]
        x0 += tw + 2
        rowh = max(rowh, th)
    with open(path, "wb") as f:
        f.write(f"P6\n{W_} {H_}\n255\n".encode())
        for row in img:
            f.write(bytes(v for p in row for v in p))


if __name__ == "__main__":
    w = wadlib.Wad(sys.argv[1])
    m = wadlib.Map(w, "E1M1")
    W = World(sys.argv[2])
    rom, end, names, sprites, things, lists, data2, nplaced = build(w, m, W)
    os.makedirs(sys.argv[3], exist_ok=True)
    open(os.path.join(sys.argv[3], "things.bin"), "wb").write(rom[:end - 0x4000])
    open(os.path.join(sys.argv[3], "things2.bin"), "wb").write(data2)
    info = bytearray(1024)               # per cell: floor(2) lightrow damage, for things that move
    hurt = {5: 10, 7: 5, 16: 20, 4: 20}  # damaging floors: DOOM's points per 32 tics (p_spec.c)
    secrets = sorted(i for i, sc in enumerate(m.sectors) if sc.special == 9)
    assert len(secrets) <= 3 and max(hurt.values()) < 32   # damage: bits 0-4 of the 4th byte;
    # bits 5-7: one per secret sector (special 9), for the secrets count (combatfar.asm, Secret)
    for c, cell in enumerate(W.cells[:256]):
        sec = W.sectors[cell[0]]         # (the cells' sectors are the WAD's)
        sp = m.sectors[cell[0]].special
        bit = 0x20 << secrets.index(cell[0]) if cell[0] in secrets else 0
        struct.pack_into("<hBB", info, 4 * c, sec[0], min(max(sec[2], 0), 255) >> 3,
                         hurt.get(sp, 0) | bit)
    open(os.path.join(sys.argv[3], "cellinfo.bin"), "wb").write(info)
    from mkmap import movers             # per cell: its moving floor + 1, 0 none (movers.asm)
    mv = {mo[0]: k + 1 for k, mo in enumerate(movers(W))}
    open(os.path.join(sys.argv[3], "cellmover.bin"), "wb").write(
        bytes(mv.get(cell[0], 0) for cell in W.cells[:256]).ljust(256, b"\0"))
    with open(os.path.join(sys.argv[3], "things.inc"), "w") as f:
        for t in sorted(PICKUP | {3001}):        # pickups' and the imp's sprite numbers (255: none)
            f.write(f"DEF SPR_{SPRITE[t][:4]} EQU {names.index(SPRITE[t]) if SPRITE[t] in names else 255}\n")
        f.write(f"DEF NTHINGS EQU {len(things)}\nDEF FIRSTDROP EQU {len(things) - NMISSILE - NDROP}\nDEF NSPRITES EQU {len(sprites)}\n"
                f"DEF FIRSTMISS EQU {len(things) - NMISSILE}\nDEF SPR_BAL1 EQU {names.index('BAL1A0')}\n"
                f"DEF NITEMS EQU {sum(1 for t in things if sprites[t[3]][3] & 2)}\n"
                f"DEF NSECRETS EQU {len(secrets)}\n"
                f"DEF RUN_J EQU {RUN_J}\nDEF RUN_C EQU {RUN_C}\n")
    if len(sys.argv) > 4:
        preview(sprites, sys.argv[4])
    print(f"{len(things)} things, {len(sprites)} sprites, {sum(map(len, lists.values()))} cell entries "
          f"in {len(lists)} cells; bank used up to ${end:04X}, second bank to ${DATA + len(data2):04X}")
