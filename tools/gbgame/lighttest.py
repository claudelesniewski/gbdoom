"""Test the map's light effects in PyBoy: the blinking, glowing (if the map has any) and strobing
sectors step by DOOM's rules (linuxdoom p_lights.c), and wLight always holds the shades and dim
of each slot's current light (the step and wLight can be a frame apart). The console E1M1 has a
blinking sector (65) and a strobing one (8), no glowing one. Prints PASS or FAIL per step and
ALL PASS at the end; with OUT.png, saves the strobe and the blink at their bright and dark lights.
usage: lighttest.py ROM SYM TABLES CELLS [OUT.png]"""
import os
import sys
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbmodel"))
from sm83 import load_sym                          # noqa: E402
from gbrender import Tables, World                 # noqa: E402
from mkmap import WLIGHT, light_rows, light_slots  # noqa: E402
from pyboy import PyBoy                            # noqa: E402

sym = load_sym(sys.argv[2])
T, W = Tables(sys.argv[3]), World(sys.argv[4])
slots = light_slots(W)
rows = [light_rows(T, W, s) for s in slots]
pb = PyBoy(sys.argv[1], window="null", cgb=True, sound_emulated=False)
pb.set_emulation_speed(0)
m = pb.memory
for _ in range(270):
    pb.tick()
WGOD, WLT = 0xB0D9, 0xB090
ok = True


def check(c, t):
    global ok
    print(("PASS " if c else "FAIL ") + t)
    ok &= bool(c)


def tele1(x, y, ang):
    c = W.locate(x, y)
    m[0xB1F3] = c
    m[0xB000] = 0; m[0xB001] = x & 255; m[0xB002] = (x >> 8) & 255
    m[0xB003] = 0; m[0xB004] = y & 255; m[0xB005] = (y >> 8) & 255
    for k, v in ((sym["hPX"], x), (sym["hPY"], y)):
        m[k] = v & 255; m[k + 1] = (v >> 8) & 255
    m[sym["hCell"]] = c; m[0xB075] = c; m[0xB076] = c
    a = int(ang / 360 * 65536) & 0xFFFF
    m[0xB030] = a & 255; m[0xB031] = a >> 8


KIND = {s[0]: k for k, s in enumerate(slots)}    # light kind -> its (first) slot
check(sorted(s[:3] for s in slots) == [(0, 255, 144), (2, 255, 128)],
      f"slots: blink 255/144, strobe 255/128 ({[s[:3] for s in slots]})")
seen = [[] for _ in slots]
bad = run = 0
for f in range(3000):
    m[WGOD] = 3
    pb.tick()
    for k in range(len(slots)):
        lv = m[WLT + 3 * k]
        if not seen[k] or seen[k][-1] != lv:
            seen[k].append(lv)
    if any(tuple(m[WLIGHT + 3 * k + j] for j in range(3)) != rows[k][m[WLT + 3 * k] >> 3]
           for k in range(len(slots))):
        run += 1                     # (a frame can end between the step and wLight)
        bad = max(bad, run)
    else:
        run = 0
check(bad <= 1, f"wLight holds each slot's shades and dim (out of step for {bad} frames at most)")
B, S = seen[KIND[0]], seen[KIND[2]]
print("blink", B[:12], "strobe", S[:8])
check(set(B) == {255, 144} and len(B) > 20, f"the blink toggles 255/144 ({len(B)} changes)")
if 1 in KIND:
    # Lights steps every tick of a pass at once, so a fast pass can skip a step: the glow's values
    # must be its 8s, reach both ends and move by at most 4 steps (a pass is under 4 VBlanks).
    G = seen[KIND[1]]
    g, gs = set(G), [v for v in G if v != 255]
    check(g - {255} <= set(range(135, 248, 8)) and {135, 247} <= g and len(g - {255}) >= 8
          and G.count(255) <= 1 and all(abs(a - b) <= 32 for a, b in zip(gs, gs[1:])),
          f"the glow runs 247 ... 135 by 8s, {len(g - {255})} of 15 seen (255 only at the start)")
check(set(S) == {255, 128} and len(S) > 20, f"the strobe toggles 255/128 ({len(S)} changes)")


def frames_at(k, levels, x, y, ang, n=600):
    """Screens with slot k at each light in levels, viewed from (x, y, ang): once the slot
    reaches a light, its ticks are set long so that it holds while frames are rendered."""
    out = {}
    for _ in range(30):
        tele1(x, y, ang)
        pb.tick()
    for lv in levels:
        for _ in range(n):
            tele1(x, y, ang)
            m[WGOD] = 3
            pb.tick()
            if m[WLT + 3 * k] == lv:
                m[WLT + 3 * k + 1] = 250
                for _ in range(40):
                    tele1(x, y, ang)
                    pb.tick()
                out[lv] = pb.screen.image.convert("RGB")
                m[WLT + 3 * k + 1] = 1
                break
    return out


shots = []
for i in range(128):                 # no monsters in the pictures
    m[0xA000 + i] = 1
for k, (x, y, ang) in ((KIND[2], (3008, -4100, 270)), (KIND[0], (1056, -3400, 270))):
    fr = frames_at(k, (255, slots[k][2]), x, y, ang)
    differ = len(fr) == 2 and fr[255].tobytes() != fr[slots[k][2]].tobytes()
    check(differ, f"slot {k} looks different at {255} and {slots[k][2]}")
    shots += [fr.get(255), fr.get(slots[k][2])]
if len(sys.argv) > 5 and all(shots):
    from PIL import Image
    w, h = shots[0].size
    img = Image.new("RGB", (2 * w + 8, 2 * h + 8), (255, 255, 255))
    for i, im in enumerate(shots):
        img.paste(im, ((i % 2) * (w + 8), (i // 2) * (h + 8)))
    img.resize((img.width * 2, img.height * 2), Image.NEAREST).save(sys.argv[5])
print("ALL PASS" if ok else "SOME FAIL")
