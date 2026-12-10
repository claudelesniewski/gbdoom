"""Log what the game does while the player stands still: per rendered frame, the fog level it
was rendered with, the VBlanks it took, the render position and the image shown. Then press Up
and measure how many VBlanks pass before a frame from a new position is on the screen.

usage: restlog.py ROM SYM CELLS [OUT.csv] [SECONDS] [--nolat] [spot ...]
  spot: X,Y,FACING (facing 0..7 = E, NE, N, ... SE) to be placed at, or a play.py-style
  script such as up:120,left:20 to walk there from the start. Default: the spots below.

Hooks (PyBoy): RenderView entry (the fog level, position, angle, cell and wPredOn used),
FogGovernor entry (VBlanks from the snapshot to the end of the traversal, which the governor
judges), MainLoop.free (VBlanks to the end of the raster) and the buffer flip in the VBlank
handler. The image is the 160x96 view on screen (the HUD below is left out), hashed each LCD frame.
"""
import collections
import csv
import hashlib
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbmodel"))
from sm83 import load_sym                # noqa: E402
from gbrender import World               # noqa: E402
from pyboy import PyBoy                  # noqa: E402

SPOTS = {
    "hall-W": "2400,-3552,4",           # big central hall, looking west
    "hall-SW": "3040,-3808,5",
    "top-NW": "2016,-2656,3",           # room at the top of the map
    "top-S": "1888,-2080,6",
    "top-W": "2272,-2400,4",
    "west-E": "-288,-3232,0",           # corridor west of the hall, the heaviest pose
    "mid-NE": "1376,-3360,1",           # near the governor's thresholds (fog flickered at these four);
    "hall-N": "1760,-3680,2",           # mid-NE is within RADIUS of a wall, so a 9-unit step from
    "hall-NW": "1504,-3232,7",          # rest is refused there and only 27-unit ones get out
    "top-S2": "1632,-2144,6",
    "walk": "up:240,left:40,up:200",    # play.py's walk from the start, then stop
}
LATWAIT = [8, 20, 45, 90, 150, 240]

rom, S, W = sys.argv[1], load_sym(sys.argv[2]), World(sys.argv[3])
out = sys.argv[4] if len(sys.argv) > 4 else None
secs = float(sys.argv[5]) if len(sys.argv) > 5 else 20
spots = [a for a in sys.argv[6:] if a != "--nolat"] or list(SPOTS)
if "--nolat" in sys.argv:
    LATWAIT = []
pb = PyBoy(rom, window="null", cgb=True, sound_emulated=False)
pb.set_emulation_speed(0)
m = pb.memory
A = {k: S[k] for k in ("hPX", "hPY", "hViewAngle", "hCell", "hFog")}
WPOSX, WPOSY, WLIVE, WVBL, WSNAP, WLAT, WFOG, WPRED = 0xB000, 0xB003, 0xB030, 0xB038, 0xB039, 0xB03B, 0xB03C, 0xB077
WVIEWCELL, WSIMCELL, WNEARR, WPENDSNAP = 0xB075, 0xB076, 0xB074, 0xB03A
WSTILL = 0xB080 if "RestCheck" in S else None      # wStill: at rest, refining


def r16(a):
    v = m[a] | m[a + 1] << 8
    return v - 65536 * (v > 32767)


st = dict(frames=[], cur=None, queued=None, flips=[], tick=0, vbl=0)


def on_render(_):
    st["cur"] = dict(tick=st["tick"], vbl0=m[WSNAP], x=r16(A["hPX"]), y=r16(A["hPY"]),
                     ang=m[A["hViewAngle"]] | m[A["hViewAngle"] + 1] << 8, cell=m[A["hCell"]],
                     pred=m[WPRED], fog=m[WFOG], lat=m[WLAT],
                     still=m[WSTILL] if WSTILL else -1)


def on_gov(_):
    if st["cur"] is not None:
        st["cur"]["trav"] = (m[WVBL] - m[WSNAP]) & 0xFF


def on_free(_):
    f = st["cur"]
    if f is not None:
        f["total"] = (m[WVBL] - m[WSNAP]) & 0xFF
        f["newfog"] = m[WFOG]
        st["frames"].append(f)
        st["queued"] = f
        st["cur"] = None


def on_flip(_):
    f = st["queued"]
    if f is not None:
        f["flipvbl"] = st["vbl"] + ((m[WVBL] - st["vbl"]) & 0xFF)
        f["fliptick"] = st["tick"]
        f["shown_lat"] = (m[WVBL] - m[WPENDSNAP]) & 0xFF
        st["queued"] = None
        st["flips"].append(f)


hashes = []                     # per LCD frame: hash of the view


def tick(n=1):
    for _ in range(n):
        pb.tick()
        st["tick"] += 1
        st["vbl"] += (m[WVBL] - st["vbl"]) & 0xFF
        hashes.append(hashlib.blake2b(pb.screen.ndarray[:96].tobytes(), digest_size=8).digest())
        f = st["flips"][-1] if st["flips"] else None
        if f is not None and f.get("fliptick") == st["tick"] - 2 and "hash" not in f:
            f["hash"] = hashes[-1]      # the first whole LCD frame after the flip


held = set()


def press(keys):
    global held
    for k in held - keys:
        pb.button_release(k)
    for k in keys - held:
        pb.button_press(k)
    held = set(keys)


def place(x, y, facing):
    """Put the player at x, y facing 0..7, at the top of the main loop, and wait for it."""
    st["place"] = (x, y, facing)
    while st.get("place"):
        tick()


def on_loop(_):
    if not st.get("place"):
        return
    x, y, facing = st.pop("place")
    cell = W.locate(x, y)
    ang = facing * 8192
    for a, v in ((WPOSX, x), (WPOSY, y)):
        m[a], m[a + 1], m[a + 2] = 0, v & 0xFF, (v >> 8) & 0xFF
    m[A["hPX"]], m[A["hPX"] + 1] = x & 0xFF, (x >> 8) & 0xFF
    m[A["hPY"]], m[A["hPY"] + 1] = y & 0xFF, (y >> 8) & 0xFF
    m[A["hCell"]] = m[WVIEWCELL] = m[WSIMCELL] = cell
    m[WLIVE], m[WLIVE + 1] = ang & 0xFF, ang >> 8
    m[WPRED] = 0
    m[WNEARR] = 0


pb.hook_register(0, S["MainLoop"], on_loop, None)
pb.hook_register(0, S["RenderView"], on_render, None)
pb.hook_register(0, S["FogGovernor"], on_gov, None)
pb.hook_register(0, S["MainLoop.free"], on_free, None)
pb.hook_register(0, S["VBlankISR.f0"], on_flip, None)


def run_script(script):
    for part in script.split(","):
        keys, n = part.split(":")
        press(set(k for k in keys.split("+") if k != "none"))
        tick(int(n))
    press(set())


def goto(spot):
    if ":" in spot:
        place(1056, -3616, 2)
        tick(30)
        run_script(spot)
    else:
        x, y, fc = map(int, spot.split(","))
        place(x, y, fc)


def changes(seq):
    """Indices where a sequence changes."""
    return [i for i in range(1, len(seq)) if seq[i] != seq[i - 1]]


SETTLE = 90                     # LCD frames after arriving before the rest window starts
rows, alllat = [], []
tick(60)
for name in spots:
    spot = SPOTS.get(name, name)
    goto(spot)
    t0, fa = st["tick"], len(st["flips"])
    tick(SETTLE)
    f0, h0 = len(st["flips"]), len(hashes)
    tick(int(secs * 59.73) + 2)
    arrive = [f for f in st["flips"][fa:f0] if "hash" in f]
    fl = [f for f in st["flips"][f0:] if "hash" in f]
    hs = hashes[h0:]
    for f in arrive + fl:
        rows.append(dict(spot=name, rest=int(f in fl), **{k: (f[k].hex() if k == "hash" else f[k]) for k in
                    ("fliptick", "x", "y", "ang", "cell", "pred", "fog", "trav", "total", "newfog", "lat",
                     "shown_lat", "still", "hash")}))
    fogch = changes([f["fog"] for f in fl])
    hch = changes(hs)
    poss = collections.Counter((f["x"], f["y"], f["ang"], f["pred"]) for f in fl)
    trav = collections.Counter(f["trav"] for f in fl)
    fogs = collections.Counter(f["fog"] for f in fl)
    nimg = len(set(hs))
    per = ""
    if len(hch) > 2:
        per = f", mean period {(hch[-1] - hch[0]) / (len(hch) - 1) * 2 / 59.73:.2f} s (2 changes)"
    seq = "".join(str(f["fog"]) for f in arrive)
    last = (arrive[-1]["fliptick"] - t0) / 59.73 if arrive else 0
    # latency: stand for a while (LCD frames after arriving), press Up (Down if Up is blocked),
    # count VBlanks until a frame rendered from a new position is on the screen
    lats = []
    for wait in LATWAIT:
        for key in ("up", "down"):
            goto(spot)
            tick(wait)
            pos0 = (r16(A["hPX"]), r16(A["hPY"]))
            n0 = len(st["flips"])
            v0 = st["vbl"]
            press({key})
            lat = None
            for _ in range(150):
                tick()
                new = [f for f in st["flips"][n0:] if (f["x"], f["y"]) != pos0]
                if new:
                    lat = new[0]["flipvbl"] - v0
                    break
            press(set())
            tick(20)
            if lat is not None:
                break
        lats.append(lat)
    alllat.extend(x for x in lats if x is not None)
    line = (f"{name:8s} {spot:18s} first {SETTLE / 59.73:.1f} s: {len(arrive)} frames, fog levels {seq}, last frame "
            f"shown at {last:.2f} s. Then {secs:.0f} s: "
            f"{len(fl) / secs:5.2f} fps; fog levels {dict(sorted(fogs.items()))}, "
            f"{len(fogch)} fog changes; traversal VBlanks {dict(sorted(trav.items()))}; "
            f"{len(poss)} render poses; {nimg} distinct images, {len(hch)} image changes{per}; "
            f"Up-to-moved-frame {lats} VBlanks after {LATWAIT} LCD frames at rest")
    print(line, flush=True)
    if fogch:
        print("   fog sequence:", "".join(str(f["fog"]) for f in fl))

if alllat:
    alllat.sort()
    print(f"Up-to-moved-frame over all trials: mean {sum(alllat) / len(alllat):.1f}, median {alllat[len(alllat) // 2]}, "
          f"max {alllat[-1]} VBlanks ({len(alllat)} trials)")
if out:
    with open(out, "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=list(rows[0]))
        w.writeheader()
        w.writerows(rows)
pb.stop(save=False)
