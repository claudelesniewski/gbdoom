"""Pack a compiled map (.cells, doors opened) into one 16 KB ROM bank for the GBC renderer.

Layout (bank-relative addresses, bank mapped at $4000):
  $4000 VXL  $4300 VXH  $4600 VYL  $4900 VYH    vertex coordinates, 768 entries max
  $4C00 sectors, 8 bytes: floor(2) ceil(2) ceiling shade, floor shade, sky, 0
  $4F00 cells, 4 bytes: sector, piece count, piece pointer (2)
  $5300 pieces, 10 bytes: va(2) vb(2) phi(2) nbr back flags lightrow
        flags bits 0-1: 0 wall, 1 portal, 2 implicit portal; bit 2: sky hack
        lightrow: (light + axis bonus) >> 3, the row of the shade table
usage: mkmap.py TABLES CELLS OUTDIR
"""
import os
import struct
import sys

from gbrender import LOG_FLAT_Z, Tables, World

VX, SECT, CELLS, PIECES = 0x4000, 0x4C00, 0x4F00, 0x5300


def build(T, W):
    rom = bytearray(0x4000)
    assert all(c > f for f, c, *_ in W.sectors), "closed doors are not supported"
    assert len(W.vx) <= 768 and len(W.sectors) * 8 <= CELLS - SECT
    for i, (x, y) in enumerate(zip(W.vx, W.vy)):
        for base, v in ((0x0000, x), (0x0600, y)):
            rom[base + i] = v & 0xFF
            rom[base + 0x300 + i] = (v >> 8) & 0xFF
    for s, (fl, ce, light, sky, fmat, cmat) in enumerate(W.sectors):
        sc = 5 if sky else T.shade(light, LOG_FLAT_Z >> 7)
        sf = T.shade(light + (48 if fmat == 1 else 0), LOG_FLAT_Z >> 7)
        rom[SECT - 0x4000 + 8 * s:SECT - 0x4000 + 8 * s + 8] = struct.pack("<hhBBBB", fl, ce, sc, sf, 1 if sky else 0, 0)
    ptr = PIECES
    assert len(W.cells) * 4 <= PIECES - CELLS
    for c, (sec, ps) in enumerate(W.cells):
        rom[CELLS - 0x4000 + 4 * c:CELLS - 0x4000 + 4 * c + 4] = struct.pack("<BBH", sec, len(ps), ptr)
        F = W.sectors[sec]
        for p in ps:
            if p.kind == 1:
                kind = 2 if (not p.isseg and p.back == sec) else 1
                sky = 4 if (F[3] and W.sectors[p.back][3]) else 0
                back = p.back
            else:
                kind, sky, back = 0, 0, 0
            lightrow = min(max(F[2] + p.axis, 0), 255) >> 3
            rec = struct.pack("<HHHBBBB", p.va, p.vb, p.phi, max(p.nbr, 0), back, kind | sky, lightrow)
            rom[ptr - 0x4000:ptr - 0x4000 + 10] = rec
            ptr += 10
    assert ptr <= 0x8000, hex(ptr)
    return bytes(rom), ptr


if __name__ == "__main__":
    T, W = Tables(sys.argv[1]), World(sys.argv[2])
    rom, end = build(T, W)
    os.makedirs(sys.argv[3], exist_ok=True)
    open(os.path.join(sys.argv[3], "map.bin"), "wb").write(rom)
    with open(os.path.join(sys.argv[3], "map.inc"), "w") as f:
        f.write(f"DEF NVERTS EQU {len(W.vx)}\nDEF NCELLS EQU {len(W.cells)}\nDEF NSECTORS EQU {len(W.sectors)}\n")
    print(f"{len(W.vx)} vertices, {len(W.cells)} cells, {sum(len(p) for _, p in W.cells)} pieces; "
          f"bank used up to ${end:04X}")
