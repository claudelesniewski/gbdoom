"""Colour: the view's BG palettes and which surfaces and things take which.

The view is drawn in 4 colour indices (0 dark .. 3 light, odd shades dithered between two). On
the GBC each 8x8 tile picks one of 8 BG palettes, so colour is per tile: a tile takes the hue
of what is drawn at its sample pixel (column 4t + 2, row 8k + 4 of the view; gbrender.Frame.attrs),
a thing's if one covers it there. Palette 1 is the HUD's, so hues are palette numbers 0, 2-7.
Each palette is a ramp from near-black to the hue's light, so shades keep their order whatever
the tile's hue, and a wall seen in a monster's tile only changes tint.
"""

GREY, TAN, BROWN, OLIVE, GREEN, BLUE, RED = 0, 2, 3, 4, 5, 6, 7

# palette number -> 4 colours (RGB, 0-255), dark to light
PALETTES = {
    GREY:  [(14, 14, 18), (78, 80, 86), (146, 148, 152), (218, 218, 214)],
    1:     [(12, 8, 8), (12, 8, 8), (150, 40, 24), (240, 196, 72)],      # the HUD (game.asm)
    TAN:   [(16, 12, 8), (98, 76, 52), (172, 146, 108), (238, 218, 178)],
    BROWN: [(18, 10, 6), (88, 54, 30), (152, 106, 66), (214, 172, 124)],
    OLIVE: [(12, 14, 10), (68, 76, 52), (132, 142, 106), (200, 208, 170)],
    GREEN: [(6, 14, 6), (34, 74, 30), (86, 136, 60), (170, 208, 126)],
    BLUE:  [(8, 10, 26), (44, 62, 124), (100, 130, 200), (190, 210, 246)],
    RED:   [(22, 6, 6), (112, 28, 22), (194, 70, 46), (248, 166, 124)],
}
HURT = [(72, 8, 4), (150, 40, 24), (210, 92, 64), (250, 176, 144)]   # every view palette when hit

# flats and wall textures (DOOM names; the console set's too) -> hue; others by prefix, then GREY
NAMES = {
    "F_SKY1": BLUE, "FLAT14": BLUE, "COMPTALL": BLUE, "COMTAL02": BLUE, "COMPUTE2": BLUE,
    "FLOOR5_4": BROWN, "FLOOR7_1": BROWN, "STEP6": BROWN, "BROWN1": BROWN, "BROWN96": BROWN,
    "BROWNGRN": GREEN, "NUKE24": GREEN, "NUKAGE1": GREEN, "NUKAGE2": GREEN, "NUKAGE3": GREEN,
    "STWAR01": TAN, "STARTAN3": TAN, "STARTAN2": TAN, "SW1STRTN": TAN, "EXITDOOR": TAN,
    "TLITE6_4": TAN, "TLITE6_5": TAN, "TLITE6_6": TAN,
    "STWAR02": OLIVE, "STARG3": OLIVE, "STARGR1": OLIVE, "STARG2": OLIVE,
    "EXITSIGN": RED,
}
PREFIX = (("NUKAGE", GREEN), ("STARTAN", TAN), ("STARG", OLIVE), ("BROWN", BROWN),
          ("FLOOR5", BROWN), ("FLOOR7", BROWN), ("COMP", BLUE))

# DOOM thing sprites (mkthings.SPRITE's lump prefixes) -> hue
SPRITES = {
    "POSS": OLIVE, "SPOS": GREY, "TROO": BROWN, "BAR1": GREEN, "BEXP": RED, "BAL1": RED,
    "BON1": BLUE, "BON2": GREEN, "STIM": RED, "MEDI": RED, "CLIP": TAN, "SHEL": RED,
    "ARM1": GREEN, "ARM2": BLUE, "SHOT": BROWN, "MGUN": GREY, "LAUN": GREEN, "BROK": BROWN,
    "AMMO": OLIVE, "SBOX": RED, "COLU": GREY, "ELEC": GREY, "CBRA": GREY, "POL5": RED,
    "PLAY": RED,
}


def name_hue(name):
    name = (name or "-").upper()
    if name in NAMES:
        return NAMES[name]
    for p, h in PREFIX:
        if name.startswith(p):
            return h
    return GREY


def sprite_hue(lump):
    return SPRITES.get(lump[:4], GREY)


def rgb555(c):
    r, g, b = (v >> 3 for v in c)        # as game.asm's RGB macro
    return r | g << 5 | b << 10
