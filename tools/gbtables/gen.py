"""Generate the ROM math tables used by the GBC renderer.

Tables are split into a low-byte file and a high-byte file so a lookup needs no
index shifting (see gb/src/lookup.inc):
    bank    = TABLE_LO_BANK + (index >> 14)        (high bytes: + banks-per-half)
    address = $4000 | (index & $3FFF)

Conventions
  log values  : "5.11" fixed point, round(log2(v) * 2048)
  angles (BAM): 65536 = 360 degrees, counter-clockwise, 0 = east (+x)
  screen      : 80 columns, centre 40, focal length 40 columns (90 deg FOV)

Tables (entries)
  log      65536 : x -> log2(x)                         (x = 0 maps to 0; callers avoid it)
  exp88    65536 : L -> 2^((L - $8000)/2048) * 256      (8.8 result, clamped to $FFFF)
  atan     32768 : i -> atan(2^(-i/2048)) in BAM        (octant angle 0..8192)
  ldist    32768 : i -> 0.5*log2(1 + 2^(-2i/2048))*2048 (log distance correction)
  tan88    16384 : j -> 40 - 40*tan(a), a = j - 8192 BAM (screen column, 8.8)
  logcos   16384 : j -> log2(cos a) * 2048, a = j - 8192 (signed 16-bit, <= 0)
usage: gen.py OUTDIR
"""
import math
import os
import sys

FRAC = 2048
BIAS = 0x8000
TAU = 2 * math.pi
CX, FOCAL = 40.0, 40.0


def bam_to_rad(a):
    return a * TAU / 65536


def tables():
    t = {}
    t["log"] = [0] + [round(math.log2(x) * FRAC) for x in range(1, 65536)]
    t["exp88"] = [min(round(2 ** ((L - BIAS) / FRAC) * 256), 0xFFFF) for L in range(65536)]
    t["atan"] = [round(math.atan(2 ** (-i / FRAC)) / TAU * 65536) for i in range(32768)]
    t["ldist"] = [round(0.5 * math.log2(1 + 2 ** (-2 * i / FRAC)) * FRAC) for i in range(32768)]
    t["tan88"] = []
    t["logcos"] = []
    for j in range(16384):
        a = bam_to_rad(j - 8192)
        t["tan88"].append(max(0, min(0xFFFF, round((CX - FOCAL * math.tan(a)) * 256))))
        t["logcos"].append(round(math.log2(math.cos(a)) * FRAC) & 0xFFFF)
    t["logsinq"] = logsinq()
    return t


def logsinq():
    """i -> log2(sin(i BAM)) * 2048 for i in 0..16383 (quarter wave), signed; i = 0 -> -32768."""
    return [-32768 & 0xFFFF] + [round(math.log2(math.sin(bam_to_rad(i))) * FRAC) & 0xFFFF for i in range(1, 16384)]


def colpsi():
    """Per render column x (0..79): psi = atan((x + 0.5 - 40) / 40) in BAM (signed 16-bit) and
    log2(cos psi) * 2048 (signed 16-bit), interleaved lo/hi: psi_lo, psi_hi, lcos_lo, lcos_hi."""
    out = bytearray()
    for x in range(80):
        psi = math.atan((x + 0.5 - CX) / FOCAL)
        a = round(psi / TAU * 65536) & 0xFFFF
        lc = round(math.log2(math.cos(psi)) * FRAC) & 0xFFFF
        out += bytes((a & 0xFF, a >> 8, lc & 0xFF, lc >> 8))
    return bytes(out)


# The 7 shades' brightness as seen (sRGB value): the 4 ramp lightnesses (hues.LRAMP) and the
# dithers between them, which an LCD or the eye mixes in linear light
LRAMP = (0.06, 0.30, 0.54, 0.78)


def _lin(v):
    return v ** 2.2


SHADEV = [LRAMP[s >> 1] if s % 2 == 0 else ((_lin(LRAMP[s >> 1]) + _lin(LRAMP[(s >> 1) + 1])) / 2) ** (1 / 2.2)
          for s in range(7)]
GAIN = 1.3                       # DOOM's brightness -> ours: a little brighter, for an LCD


def doom_bright(light, z):
    """DOOM's light diminishing (r_main.c scalelight, zlight): the colormap's brightness, 1 full
    .. 1/32, for sector light 0-255 at depth z. Light past 240 (texture offsets, hues.ALBEDO) may
    go a little past full brightness."""
    startmap = (15 - light / 16) * 4
    level = max(min(startmap, 0.0), min(31.0, startmap - 1280 / max(z, 1.0)))
    return (32 - level) / 32


def nearest_shade(v):
    return min(range(7), key=lambda s: abs(SHADEV[s] - v))


def shade_of(light, z, albedo=1.0):
    """The shade (0 black .. 6 white; odd = dither) nearest DOOM's look at depth z: texels of
    albedo x the median (luminance 95 of 255) under DOOM's light diminishing, times GAIN."""
    return nearest_shade(GAIN * albedo * 95 / 255 * doom_bright(light, z))


def shadetab():
    """[l * 256 + b]: shade for light level l*8+4 (l = light >> 3, 0..31) at depth
    z = 2^((b * 128 + 64) / 2048) (b = log2(z)*2048 >> 7, 0..255)."""
    return bytes(shade_of(l * 8 + 4, 2 ** ((b * 128 + 64) / FRAC)) for l in range(32) for b in range(256))


def vtab():
    """Raster pattern contributions: [k*32 + s*4 + i] for column k (0..3), shade s (0..6),
    i = plane0 even row, plane1 even row, plane0 odd row, plane1 odd row."""
    out = bytearray(128)
    for k in range(4):
        for s in range(7):
            lo, hi = s // 2, (s + 1) // 2
            for parity in (0, 1):
                p0 = p1 = 0
                for px in (2 * k, 2 * k + 1):
                    c = lo if s % 2 == 0 else (hi if (px + parity) & 1 else lo)
                    p0 |= (c & 1) << (7 - px)
                    p1 |= (c >> 1) << (7 - px)
                out[k * 32 + s * 4 + parity * 2] = p0
                out[k * 32 + s * 4 + parity * 2 + 1] = p1
    return bytes(out)


def pattab():
    """4-column pattern table, one 16 KB ROM bank. Page $40 + s0*8 + s1, offset
    sub*64 + s2*8 + s3 (shades 0..6 of the strip's 4 render columns) holds byte `sub` of
    the strip row pattern: 0 even-row plane 0, 1 odd-row plane 0, 2 even-row plane 1,
    3 odd-row plane 1."""
    v = vtab()
    out = bytearray(0x4000)
    for s0 in range(7):
        for s1 in range(7):
            for s2 in range(7):
                for s3 in range(7):
                    for sub, i in ((0, 0), (1, 2), (2, 1), (3, 3)):
                        b = 0
                        for k, sh in enumerate((s0, s1, s2, s3)):
                            b |= v[k * 32 + sh * 4 + i]
                        out[(s0 * 8 + s1) * 256 + sub * 64 + s2 * 8 + s3] = b
    return bytes(out)


def main(out):
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "consts.inc"), "w") as f:
        for name, v in (("L80", 80), ("L40", 40), ("LOG100", 100)):
            f.write(f"DEF {name} EQU {round(math.log2(v) * FRAC)}\n")
    with open(os.path.join(out, "colpsi.bin"), "wb") as f:
        f.write(colpsi())
    with open(os.path.join(out, "shadetab.bin"), "wb") as f:
        f.write(shadetab())
    with open(os.path.join(out, "pattab.bin"), "wb") as f:
        f.write(pattab())
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "vtab.bin"), "wb") as f:
        f.write(vtab())
    t = tables()
    with open(os.path.join(out, "scol.bin"), "wb") as f:     # ScreenCol: round(tan88 / 256)
        f.write(bytes(((v + 127) >> 8) & 0xFF for v in t["tan88"]))
    with open(os.path.join(out, "scol2.bin"), "wb") as f:    # ... in 40-column mode: the first even column
        f.write(bytes(((((v + 127) >> 8) & 0xFF) + 1) & 0xFE for v in t["tan88"]))
    # floor and ceiling grids (gb/src/grid.asm): row offsets 2^(i / 64) for i < 512, capped at 48
    # (a window is at most 48 rows from the horizon, so any larger offset acts the same), and
    # log2(d) * 64 = the log table >> 5 for d < 1024 (lo bytes, then hi bytes)
    with open(os.path.join(out, "gexpr.bin"), "wb") as f:
        f.write(bytes(min(48, int(2 ** (i / 64))) for i in range(512)))
    lg = [v >> 5 for v in t["log"][:1024]]
    with open(os.path.join(out, "glog.bin"), "wb") as f:
        f.write(bytes(v & 0xFF for v in lg) + bytes((v >> 8) & 0xFF for v in lg))
    for name, vals in t.items():
        with open(os.path.join(out, f"{name}_lo.bin"), "wb") as f:
            f.write(bytes(v & 0xFF for v in vals))
        with open(os.path.join(out, f"{name}_hi.bin"), "wb") as f:
            f.write(bytes((v >> 8) & 0xFF for v in vals))


if __name__ == "__main__":
    main(sys.argv[1])
