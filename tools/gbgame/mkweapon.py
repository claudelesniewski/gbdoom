"""The player's pistol, shotgun and fist as CGB sprites (8x16 objects).

DOOM draws the weapon over a 320x168 view (with the status bar) at x = sx - leftoffset,
y = 84 - (100.5 - (sy - topoffset)), with sx = 1 and sy = 32 at rest (r_things.c,
R_DrawPSprite). Here each frame is scaled to the 160x96 view (x / 2, y * 96 / 168) and cut
into 8x16 objects. Every object takes whichever palette fits it best (pistol: gun metal or
skin; shotgun: also wood); the muzzle flashes have their own. Rows below the view are kept for
the bob: the HUD's tiles have priority over objects, so they hide them.

The frames take all 256 object tiles of the two VRAM banks ($8000-$87FF of each), in order:
the pistol, then the shotgun. So the shotgun's pump frame SHTGD0 is left out (C is shown for
it). The fist's frames (PUNG A-D) do not fit as well: they are cut to the first tiles of VRAM
bank 1, which the shotgun's frames use too, and the game streams them in over the shotgun's
when the fist is raised, and the shotgun's back when the shotgun is (weapondata.asm).

weapon.bin: object tiles (16 bytes each): 128 for VRAM bank 0, then 128 for bank 1.
fist.bin:   the fist's object tiles (16 bytes each), for VRAM bank 1 from tile 0.
weapon.inc: WFRAME_PA, _PB, _PC, _PF (pistol), WFRAME_SA, _SB, _SC, _SF, _SG (shotgun),
            WFRAME_FA, _FB, _FC, _FD (fist), WFRAME_NONE (no objects): per
            frame, per object (y, x, tile, attribute) relative to the screen at rest, as OAM
            wants them (y + 16, x + 8; attribute bit 3: VRAM bank), then 0.
            Palettes: OBJ palettes 0 (metal), 1 (skin), 2 (flash), 3 (wood).
            WeaponPals: the four palettes (CGB RGB555).
            FISTBLK: the fist's tiles, in 16-byte blocks.
usage: mkweapon.py WAD OUTDIR [PREVIEW.png]"""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "mapcomp"))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbmodel"))
import wad as wadlib                     # noqa: E402
from mkthings import patch               # noqa: E402

FRAMES = (("PA", "PISGA0"), ("PB", "PISGB0"), ("PC", "PISGC0"), ("PF", "PISFA0"),
          ("SA", "SHTGA0"), ("SB", "SHTGB0"), ("SC", "SHTGC0"), ("SF", "SHTFA0"), ("SG", "SHTFB0"),
          ("FA", "PUNGA0"), ("FB", "PUNGB0"), ("FC", "PUNGC0"), ("FD", "PUNGD0"))
PALS = [                                 # colours 1-3 of each OBJ palette (0 is transparent)
    [(24, 26, 20), (70, 74, 60), (132, 136, 112)],     # gun metal
    [(60, 36, 20), (150, 98, 58), (214, 160, 112)],    # skin
    [(200, 60, 16), (248, 168, 40), (255, 248, 200)],  # muzzle flash
    [(44, 24, 12), (96, 56, 28), (150, 96, 52)],       # wood
]
SY = 96 / 168
VIEW_H = 96 + 10                          # rows kept below the view, for the bob


def frame_image(w, name, pal):
    """The patch scaled to the view: {(x, y): (r, g, b)} in screen pixels, opaque only."""
    px, lo, to = patch(w, name)
    ht, wd = len(px), len(px[0])
    x1, y1 = 1 - lo, 15.5 - to            # DOOM view coordinates of the patch's top left
    X0, X1 = int(x1 / 2), int((x1 + wd) / 2 + 1)
    Y0, Y1 = int(y1 * SY), min(int((y1 + ht) * SY + 1), VIEW_H)
    out = {}
    for Y in range(Y0, Y1):
        for X in range(X0, X1):
            acc, n, tot = [0, 0, 0], 0, 0
            # DOOM pixels covering screen pixel (X, Y): x in [2X, 2X + 2), y in [Y / SY, (Y + 1) / SY)
            for yy in range(int(Y / SY), int((Y + 1) / SY + 0.999)):
                for xx in range(2 * X, 2 * X + 2):
                    u, v = int(xx - x1), int(yy - y1)
                    tot += 1
                    if 0 <= u < wd and 0 <= v < ht and px[v][u] is not None:
                        c = pal[px[v][u]]
                        acc = [a + b for a, b in zip(acc, c)]
                        n += 1
            if tot and n * 2 >= tot:
                out[X, Y] = tuple(a // n for a in acc)
    return out


def nearest(c, cols):
    return min(range(len(cols)), key=lambda i: sum((a - b) ** 2 for a, b in zip(c, cols[i])))


def err(c, cols):
    return min(sum((a - b) ** 2 for a, b in zip(c, k)) for k in cols)


def main():
    w = wadlib.Wad(sys.argv[1])
    pl = w.lump_by_name("PLAYPAL")
    pal = [(pl[3 * i], pl[3 * i + 1], pl[3 * i + 2]) for i in range(256)]
    tiles, fist, inc, preview = [], [], [], []
    for tag, name in FRAMES:
        img = frame_image(w, name, pal)
        xs = [x for x, y in img]
        ys = [y for x, y in img]
        x0, y0 = min(xs), min(ys)
        objs = []
        for by in range(y0, max(ys) + 1, 16):
            for bx in range(x0, max(xs) + 1, 8):
                cells = {(x - bx, y - by): c for (x, y), c in img.items() if bx <= x < bx + 8 and by <= y < by + 16}
                if not cells:
                    continue
                choices = (2,) if tag[0] != "F" and tag[1] in "FG" else (0, 1) if tag[0] == "P" else (0, 1, 3)
                p = min(choices, key=lambda k: sum(err(c, PALS[k]) for c in cells.values()))
                t = bytearray(32)
                for (x, y), c in cells.items():
                    v = 1 + nearest(c, PALS[p])
                    if v & 1:
                        t[2 * y] |= 0x80 >> x
                    if v & 2:
                        t[2 * y + 1] |= 0x80 >> x
                    preview.append((bx + x, by + y, PALS[p][v - 1], tag))
                if tag[0] == "F":           # bank 1, from tile 0, over the shotgun's
                    objs.append((by + 16, bx + 8, 2 * len(fist), p | 1 << 3))
                    fist.append(bytes(t))
                    continue
                bank, t0 = divmod(2 * len(tiles), 128)
                objs.append((by + 16, bx + 8, t0, p | bank << 3))
                tiles.append(bytes(t))
        inc.append(f"WFRAME_{tag}:   ; {name}, {len(objs)} objects, then 0\n")
        for y, x, tl, p in objs:
            inc.append(f"    db {y}, {x}, {tl}, {p}\n")
        inc.append("    db 0\n")
    assert 2 * len(tiles) <= 256, len(tiles)
    assert 2 * len(fist) <= 128, len(fist)
    inc.append("WFRAME_NONE:\n    db 0\n")
    inc.append(f"DEF FISTBLK EQU {2 * len(fist)}\n")
    inc.append("WeaponPals:\n")
    for cols in PALS:
        inc.append("    dw $0000, " + ", ".join(f"${(r >> 3) | (g >> 3) << 5 | (b >> 3) << 10:04X}" for r, g, b in cols) + "\n")
    os.makedirs(sys.argv[2], exist_ok=True)
    with open(os.path.join(sys.argv[2], "weapon.bin"), "wb") as f:
        for t in tiles:
            f.write(t)
        f.write(bytes(32 * (128 - len(tiles))))
    with open(os.path.join(sys.argv[2], "fist.bin"), "wb") as f:
        for t in fist:
            f.write(t)
    with open(os.path.join(sys.argv[2], "weapon.inc"), "w") as f:
        f.write("; made by tools/gbgame/mkweapon.py\n" + "".join(inc))
    print(f"{len(tiles)} objects, {2 * len(tiles)} tiles; the fist {len(fist)} objects, {2 * len(fist)} tiles")
    if len(sys.argv) > 3:
        from PIL import Image
        im = Image.new("RGB", (len(FRAMES) * 160, 110), (90, 70, 50))
        for k, (tag, _) in enumerate(FRAMES):
            for x, y, c, t in preview:
                if t == tag and 0 <= x < 160 and y < 110:
                    im.putpixel((160 * k + x, y), c)
        im.resize((im.width * 2, im.height * 2), Image.NEAREST).save(sys.argv[3])


if __name__ == "__main__":
    main()
