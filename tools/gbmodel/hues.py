"""Colour: the view's BG palettes and which surfaces and things take which.

The view is drawn in 4 colour indices (0 dark .. 3 light, odd shades dithered between two). On
the GBC each 8x8 tile picks one of 8 BG palettes, so colour is per tile: a tile takes the hue
of what is drawn at its sample pixel (column 4t + 2, row 8k + 4 of the view; gbrender.Frame.attrs),
a thing's if one covers it there. Palette 1 is the HUD's, so hues are palette numbers 0, 2-7.
Each palette is a ramp from near-black to the hue's light, so shades keep their order whatever
the tile's hue, and a wall seen in a monster's tile only changes tint.
"""

GREY, TAN, BROWN, OLIVE, GREEN, BLUE, RED = 0, 2, 3, 4, 5, 6, 7

import colorsys

# Each hue's (degrees, saturation) is the usage-weighted mean of its surfaces' texels in the WAD
# (PLAYPAL; walls by length, flats by sector), with the saturation lifted (x 1.25 + 0.05, at most
# 0.7) so a tint survives the GBC's 15-bit colour and dithering. The ramps keep one lightness
# per index (LRAMP) whatever the hue, so a shade reads the same in every palette.
WADHUE = {GREY: (40, 0.0), TAN: (29, 0.13), BROWN: (32, 0.33), OLIVE: (68, 0.07),
          GREEN: (92, 0.45), BLUE: (232, 0.33), RED: (6, 0.6)}
LRAMP = (0.06, 0.30, 0.54, 0.78)


def ramp(h, s):
    s = min(0.7, 1.25 * s + 0.05) if s else 0.0
    out = []
    for i, l in enumerate(LRAMP):
        si = s * (0.8 if i == 0 else 1.0)
        out.append(tuple(round(255 * v) for v in colorsys.hls_to_rgb(h / 360, l, si)))
    return out


# palette number -> 4 colours (RGB, 0-255), dark to light
PALETTES = {k: ramp(*v) for k, v in WADHUE.items()}
PALETTES[1] = [(12, 8, 8), (12, 8, 8), (150, 40, 24), (240, 196, 72)]     # the HUD (game.asm)
HURT = [(72, 8, 4), (150, 40, 24), (210, 92, 64), (250, 176, 144)]   # every view palette when hit

# flats and wall textures (DOOM names; the console set's too) -> hue; others by prefix, then GREY.
# The computer panels and the sky are grey in the WAD (dark panels with a few lights; an overcast
# sky over brown hills).
NAMES = {
    "FLAT14": BLUE, "STEP6": BROWN, "BROWN1": BROWN, "BROWN96": BROWN, "TLITE6_4": BROWN,
    "TLITE6_5": BROWN, "TLITE6_6": BROWN, "BROWNGRN": GREEN, "NUKE24": GREEN,
    "STWAR01": TAN, "SW1STRTN": TAN, "EXITDOOR": TAN, "STWAR02": OLIVE, "EXITSIGN": RED,
}
PREFIX = (("NUKAGE", GREEN), ("STARTAN", TAN), ("STARG", OLIVE), ("BROWN", BROWN),
          ("FLOOR5", BROWN), ("FLOOR7", BROWN))

# Wall textures much darker or lighter than the WAD's typical wall (median texel luminance about
# 95): light offset of the pieces they cover (World.colour), about 64 log2(lum / 95), clamped.
# 64 light units halve DOOM's brightness near full light (gen.doom_bright), so the offset scales
# a surface's brightness by its texels'.
ALBEDO = {"COMPTALL": -43, "COMTAL02": -43, "COMPSPAN": -43, "COMPUTE2": -32, "NUKE24": -32,
          "BROWNGRN": -43, "DOORTRAK": -21, "LITE5": 32}

# DOOM thing sprites (mkthings.SPRITE's lump prefixes) -> hue, from their mean colours in the WAD
# (medikits, stimpacks and shell boxes keep red for their crosses and shells)
SPRITES = {
    "POSS": TAN, "SPOS": GREY, "TROO": BROWN, "BAR1": OLIVE, "BEXP": RED, "BAL1": RED,
    "BON1": BLUE, "BON2": GREEN, "STIM": RED, "MEDI": RED, "CLIP": GREY, "SHEL": RED,
    "ARM1": GREEN, "ARM2": BLUE, "SHOT": BROWN, "MGUN": GREY, "LAUN": GREY, "BROK": BROWN,
    "AMMO": OLIVE, "SBOX": RED, "COLU": GREY, "ELEC": GREY, "CBRA": BROWN, "POL5": RED,
    "PLAY": OLIVE,
}


def name_hue(name):
    name = (name or "-").upper()
    if name in NAMES:
        return NAMES[name]
    for p, h in PREFIX:
        if name.startswith(p):
            return h
    return GREY


# Flats: brightness factors, each flat's median texel luminance in the WAD over the typical
# wall's 95 (FLAT14, pure blue, by eye, as luminance undercounts blue). DOOM's floors and
# ceilings are about half as bright as its walls. Floor and ceiling shades are constant per
# sector, made at map build (gen.shade_of), so the factor multiplies the brightness directly.
# Liquids glow (x GLOW) so that nukage stays visible.
FLATALB = {"MFLR8_1": 59, "FLOOR4_8": 47, "FLOOR7_1": 53, "FLOOR5_4": 72, "FLAT5_4": 91,
           "CEIL5_1": 27, "TLITE6_6": 43, "TLITE6_4": 43, "TLITE6_5": 43, "FLAT23": 111,
           "FLAT14": 72, "NUKAGE1": 39, "NUKAGE2": 39, "NUKAGE3": 39}
GLOW = 1.6


def flat_albedo(name):
    name = (name or "-").upper()
    a = FLATALB.get(name, 95) / 95
    return a * GLOW if name.startswith(("NUKAGE", "FWATER", "LAVA", "BLOOD", "SLIME")) else a


def albedo(name):
    return ALBEDO.get((name or "-").upper(), 0)


def sprite_hue(lump):
    return SPRITES.get(lump[:4], GREY)


def rgb555(c):
    r, g, b = (v >> 3 for v in c)        # as game.asm's RGB macro
    return r | g << 5 | b << 10
