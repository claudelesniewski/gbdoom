"""Wall patterns and decals for the mock (pat.py's P): (s, t) = along the wall, height."""
import math
from pat import h2, MINROWS

def hlines(S, off=0):
    return lambda s, t: ((math.floor((t - off) / S),), False)

def bricks(w, h):
    def f(s, t):
        r = math.floor(t / h)
        return ((r, math.floor((s + (w / 2) * (r & 1)) / w)), False)
    return f

def wmarks(s, t):                                   # vertical water marks: broken streaks down
    i = math.floor(s / 4)
    return (0, h2(i, 0, 11) < 0.25 and h2(i, math.floor(t / 24), 12) < 0.6)

def planks(s, t):
    return ((math.floor(s / 16),), wmarks(s, t)[1])

# decals: (period along the wall, [(s0, t0, w, h, kind)]) with t0 from the floor (from the ceiling
# when negative); kinds: box (outline), fill, vent (3 short lines)
def decal_fn(period, items):
    def f(s, t, tc):
        sm = s % period
        for s0, t0, w, h, kind in items:
            tt = t if t0 >= 0 else tc - t
            a0 = t0 if t0 >= 0 else -t0
            if s0 <= sm < s0 + w and a0 <= tt < a0 + h:
                if kind == "fill":
                    return ("in", True)
                if kind == "vent":
                    return ("in", int((tt - a0) / (h / 6)) % 2 == 1)
                edge = min(sm - s0, s0 + w - 1 - sm, tt - a0, a0 + h - 1 - tt)
                return ("in", edge < 1.5)
        return ("out", False)
    return f

WALLS = {                                            # texture -> levels (S, f(s, t))
    "BROWN1": [(16, planks)],
    "SUPPORT2": [(8, hlines(8))],
    "LITE5": [(8, hlines(8))],
    "STEP6": [(8, hlines(8))],
    "NUKE24": [(8, wmarks)],
    "BROWNGRN": [(8, wmarks)],
}
DECALS = {                                           # texture -> (size for the LOD, f(s, t, from ceiling))
    "STWAR01": (12, decal_fn(128, [(20, 24, 6, 56, "fill"), (100, 24, 6, 56, "fill")])),
    "STWAR02": (12, decal_fn(128, [(56, 40, 16, 24, "vent")])),
    "COMPTALL": (16, decal_fn(128, [(16, 40, 40, 28, "box"), (80, 48, 32, 16, "vent")])),
    "COMTAL02": (16, decal_fn(128, [(16, 40, 40, 28, "box"), (80, 48, 32, 16, "vent")])),
    "SW1STRTN": (8, decal_fn(64, [(26, 40, 12, 16, "box")])),
    "EXITDOOR": (8, decal_fn(128, [(40, 24, 48, 40, "box")])),
}
