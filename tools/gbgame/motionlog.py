"""Walking smoothness on the game ROM in PyBoy: for every displayed frame, where it was rendered from
(hPX, hPY at RenderView entry) against where the player really was when it was shown.

Each route teleports the player to a point, faces a fixed direction and walks straight (Up held). Then it
teleports back and walks the same line in taps of Up (pressed TAP VBlanks, released GAP VBlanks). Hooks:
  RenderView entry   the view position, the real position wPosX/wPosY and the tick it is valid for
                     (wLastT), wLat, wFogLv, wPredOn, the snapshot VBlank
  VBlankISR.f0       the LCDC buffer flip: frame k (FIFO) is shown from here
  $0050 (timer)      the time of every 32 Hz tick
The real trajectory is the real position at each update, placed at the time of the tick it covers,
interpolated linearly. For each displayed frame, along the walking direction:
  step   displayed position - the previous one (units); vel = step / VBlanks since the previous flip
  err    displayed position - real trajectory at the flip
Steady walking skips the first STEADY_SKIP VBlanks after the press (start-up). Doors stay as they are.
usage: motionlog.py ROM SYM CELLS [route ...] [--fog off] [--csv FILE] [--tap TAP:GAP] [--quiet]
routes: names from ROUTES below (default all)."""
import math
import os
import statistics as st
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbmodel"))
from sm83 import load_sym                # noqa: E402
from gbrender import World               # noqa: E402
from pyboy import PyBoy                  # noqa: E402

WPOSX, WPOSY, WLASTT, WTICKS = 0xB000, 0xB003, 0xB01E, 0xB01D
WLIVEANG, WSHOWNANG, WLAT, WFOGLV, WFOGON, WPREDON = 0xB030, 0xB034, 0xB03B, 0xB03C, 0xB03D, 0xB077
WVIEWCELL, WSIMCELL, WSNAP, WVBL = 0xB075, 0xB076, 0xB039, 0xB038
WCOAST = 0xB0E2                         # (unused before the coast)

# name: (x, y, facing in degrees, steady walk VBlanks, number of taps, heavy?)
ROUTES = {
    "hall_n":   (1056, -3616, 90, 120, 8, "heavy: from the start into the big hall, facing north"),
    "row_e":    (-288, -3232, 0, 200, 12, "heavy: corridor west of the hall, then the hall, facing east"),
    "mid_e":    (544, -3168, 0, 140, 10, "heavy: corridor west of the hall into the hall, facing east"),
    "top_w":    (2464, -2208, 180, 130, 10, "heavy: top room, facing west"),
    "top_s":    (1888, -2144, 270, 100, 7, "top room, facing south"),
    "low_e":    (2528, -3872, 0, 70, 6, "light: south-east, facing east"),
    "west_e":   (-608, -3616, 0, 70, 5, "light: far-west room, facing east"),
}
STEADY_SKIP = 60
SETTLE = 150                            # VBlanks standing after a teleport: the fog governor settles


def s16(v):
    return v - 65536 if v > 32767 else v


def run(rom, sym, W, name, fog=True, tap=(6, 10), keep=False):
    x0, y0, deg, walk, ntaps, _ = ROUTES[name]
    ux, uy = math.cos(math.radians(deg)), math.sin(math.radians(deg))
    pb = PyBoy(rom, window="null", cgb=True, sound_emulated=False)
    pb.set_emulation_speed(0)
    m = pb.memory
    S = {"f": 0, "tele": False, "renders": [], "flips": [], "tick": {}}

    def now():
        return S["f"] + ((m[0xFF44] - 144) % 154) / 154

    def on_tick(_):
        S["tick"][(m[WTICKS] + 1) & 255] = now()

    def on_flip(_):
        S["flips"].append(now())

    def rd24(a):
        v = m[a] | m[a + 1] << 8 | m[a + 2] << 16
        return (v - (1 << 24) if v & 0x800000 else v) / 256

    def tick_time(b, t):
        """When wTicks reached b (an update can count a tick its interrupt has not yet run)."""
        rt = S["tick"].get(b)
        return t if rt is None or not t - 60 < rt <= t else rt

    def on_render(_):
        t = now()
        S["renders"].append(dict(
            t=t, vx=s16(m[sym["hPX"]] | m[sym["hPX"] + 1] << 8),
            vy=s16(m[sym["hPY"]] | m[sym["hPY"] + 1] << 8),
            rx=rd24(WPOSX), ry=rd24(WPOSY), rt=tick_time(m[WLASTT], t),
            lat=m[WLAT], fog=m[WFOGLV], pred=m[WPREDON], snap=(m[WVBL] - m[WSNAP]) & 255))

    def on_main(_):
        if not S["tele"]:
            return
        S["tele"] = False
        cell = W.locate(x0, y0)
        for a, v in ((WPOSX, x0), (WPOSY, y0)):
            m[a], m[a + 1], m[a + 2] = 0, v & 0xFF, (v >> 8) & 0xFF
        m[sym["hPX"]], m[sym["hPX"] + 1] = x0 & 0xFF, (x0 >> 8) & 0xFF
        m[sym["hPY"]], m[sym["hPY"] + 1] = y0 & 0xFF, (y0 >> 8) & 0xFF
        m[sym["hCell"]] = cell
        m[WVIEWCELL] = m[WSIMCELL] = cell
        m[WPREDON] = 0
        m[WCOAST] = 0
        m[WFOGON] = int(fog)
        a = round(deg / 360 * 65536) & 0xFFFF
        for b in (WLIVEANG, WSHOWNANG):
            m[b], m[b + 1] = a & 0xFF, a >> 8

    pb.hook_register(0, 0x0050, on_tick, None)
    pb.hook_register(0, sym["VBlankISR.f0"], on_flip, None)
    pb.hook_register(0, sym["RenderView"], on_render, None)
    pb.hook_register(0, sym["MainLoop"], on_main, None)

    def tick(n):
        for _ in range(n):
            pb.tick()
            S["f"] += 1

    tick(60)
    S["tele"] = True
    tick(SETTLE)
    ev = []                                 # (VBlank, pressed?)
    pb.button_press("up"); ev.append((S["f"], 1))
    tick(walk)
    pb.button_release("up"); ev.append((S["f"], 0))
    tick(60)
    S["tele"] = True                        # back to the start for the taps
    tick(SETTLE)
    for _ in range(ntaps):
        pb.button_press("up"); ev.append((S["f"], 1))
        tick(tap[0])
        pb.button_release("up"); ev.append((S["f"], 0))
        tick(tap[1])
    tick(60)
    pb.stop(save=False)
    R, F = S["renders"], S["flips"]
    shown = [dict(r, show=fl) for r, fl in zip(R, F)]
    return analyse(shown, R, ev, ux, uy, x0, y0, name, fog, tap)


def interp(pts, t):
    """pts: sorted (t, value); linear, clamped."""
    if t <= pts[0][0]:
        return pts[0][1]
    for (ta, va), (tb, vb) in zip(pts, pts[1:]):
        if ta <= t <= tb:
            return va if tb == ta else va + (vb - va) * (t - ta) / (tb - ta)
    return pts[-1][1]


def stats(xs):
    if not xs:
        return dict(n=0, mean=0, std=0, min=0, max=0)
    return dict(n=len(xs), mean=st.fmean(xs), std=st.pstdev(xs), min=min(xs), max=max(xs))


def analyse(shown, R, ev, ux, uy, x0, y0, name, fog, tap):
    along = lambda x, y: (x - x0) * ux + (y - y0) * uy   # noqa: E731
    ref = []
    for r in R:                                   # real trajectory, by the tick each update covers
        s = along(r["rx"], r["ry"])
        if ref and r["rt"] < ref[-1][0]:
            continue
        ref.append((r["rt"], s))
    rows = []
    for k, r in enumerate(shown):
        d = along(r["vx"], r["vy"])
        rows.append(dict(r, d=d, real=interp(ref, r["show"]),
                         err=d - interp(ref, r["show"])))
    walk0, walk1, tap0 = ev[0][0], ev[1][0], ev[2][0]
    out = {}
    for part, lo, hi in (("steady", walk0 + STEADY_SKIP, walk1), ("release", walk1, walk1 + 60),
                         ("tapping", tap0, ev[-1][0] + 60)):
        sel = [i for i, r in enumerate(rows) if lo <= r["show"] < hi]
        steps, vels, errs, lats = [], [], [], []
        for i in sel:
            if i == 0:
                continue
            a, b = rows[i - 1], rows[i]
            steps.append(b["d"] - a["d"])
            vels.append((b["d"] - a["d"]) / max(b["show"] - a["show"], 1e-9))
            errs.append(b["err"])
            lats.append(round(b["show"] - b["t"] + b["snap"]))
        out[part] = dict(step=stats(steps), vel=stats(vels), err=stats(errs), lat=stats(lats),
                         back=sum(1 for s in steps if s < -0.5), backsum=-sum(s for s in steps if s < -0.5),
                         frames=len(sel), fog=sorted(set(rows[i]["fog"] for i in sel)),
                         errabs=max((abs(e) for e in errs), default=0))
    span = [r for r in rows if walk0 + STEADY_SKIP <= r["show"] < walk1]
    if len(span) > 1:
        fps = (len(span) - 1) / (span[-1]["show"] - span[0]["show"]) * 59.73
        out["steady"]["fps"] = fps
        # real speed against 9 units per tick (H3: the 3-tick cap per frame)
        rr = [r for r in R if walk0 + STEADY_SKIP <= r["t"] < walk1]
        if len(rr) > 1:
            dist = along(rr[-1]["rx"], rr[-1]["ry"]) - along(rr[0]["rx"], rr[0]["ry"])
            out["steady"]["speed"] = dist / ((rr[-1]["rt"] - rr[0]["rt"]) / 59.73 * 32 * 9)
    out["rows"] = rows
    out["dist"] = along(R[-1]["rx"], R[-1]["ry"])
    return out


def fmt(name, fog, o):
    s = o["steady"]
    line = (f"{name:8s} fog {'on ' if fog else 'off'} | steady {s.get('fps', 0):5.1f} fps lat {s['lat']['mean']:4.1f}"
            f"±{s['lat']['std']:3.1f} speed {s.get('speed', 0):4.2f} step {s['step']['mean']:5.1f}±{s['step']['std']:4.1f}"
            f" vel {s['vel']['mean']:4.2f}±{s['vel']['std']:4.2f} err {s['err']['mean']:5.1f}±{s['err']['std']:4.1f}"
            f" |e|max {s['errabs']:4.0f} back {s['back']}")
    t, r = o["tapping"], o["release"]
    line += (f" | release back {r['back']} ({r['backsum']:.0f}u) | taps step {t['step']['mean']:4.1f}±{t['step']['std']:4.1f}"
             f" max {t['step']['max']:3.0f} err ±{t['err']['std']:4.1f} |e|max {t['errabs']:3.0f} back {t['back']}"
             f" ({t['backsum']:.0f}u) dist {o['dist']:.0f}")
    return line


def main():
    args = sys.argv[1:]
    fogs, csvf, tap, quiet = [True, False], None, (6, 10), False
    if "--fog" in args:
        i = args.index("--fog")
        fogs = [args[i + 1] == "on"]
        del args[i:i + 2]
    if "--csv" in args:
        i = args.index("--csv")
        csvf = args[i + 1]
        del args[i:i + 2]
    if "--tap" in args:
        i = args.index("--tap")
        tap = tuple(int(v) for v in args[i + 1].split(":"))
        del args[i:i + 2]
    if "--quiet" in args:
        args.remove("--quiet")
        quiet = True
    rom, sym, W = args[0], load_sym(args[1]), World(args[2])
    names = args[3:] or list(ROUTES)
    agg = {f: {"sstd": [], "vstd": [], "estd": [], "back": 0, "rback": 0, "tback": 0, "testd": [], "tstd": [],
               "fps": [], "emax": 0, "temax": 0} for f in fogs}
    out = open(csvf, "w") if csvf else None
    if out:
        out.write("route,fog,k,t,show,vx,vy,d,real,err,lat,fog_lv,pred\n")
    for fog in fogs:
        for name in names:
            o = run(rom, sym, W, name, fog, tap)
            if not quiet:
                print(fmt(name, fog, o), flush=True)
            a, s, t = agg[fog], o["steady"], o["tapping"]
            a["sstd"].append(s["step"]["std"]); a["vstd"].append(s["vel"]["std"]); a["estd"].append(s["err"]["std"])
            a["back"] += s["back"]; a["rback"] += o["release"]["back"]; a["tback"] += t["back"]
            a["testd"].append(t["err"]["std"]); a["tstd"].append(t["step"]["std"]); a["fps"].append(s.get("fps", 0))
            a["emax"] = max(a["emax"], s["errabs"]); a["temax"] = max(a["temax"], t["errabs"])
            if out:
                for k, r in enumerate(o["rows"]):
                    out.write(f"{name},{int(fog)},{k},{r['t']:.2f},{r['show']:.2f},{r['vx']},{r['vy']},{r['d']:.1f},"
                              f"{r['real']:.1f},{r['err']:.1f},{r['lat']},{r['fog']},{r['pred']}\n")
    for fog, a in agg.items():
        print(f"ALL fog {'on ' if fog else 'off'}: steady fps {st.fmean(a['fps']):.1f}, step std {st.fmean(a['sstd']):.1f}, "
              f"vel std {st.fmean(a['vstd']):.2f}, err std {st.fmean(a['estd']):.1f} (|max| {a['emax']:.0f}), "
              f"backward steps: steady {a['back']}, release {a['rback']}, tapping {a['tback']}; "
              f"tapping step std {st.fmean(a['tstd']):.1f}, err std {st.fmean(a['testd']):.1f} (|max| {a['temax']:.0f})")


if __name__ == "__main__":
    main()
