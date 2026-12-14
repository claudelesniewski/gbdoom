"""Choose each sector's cut directions (repart.DIRS) by the renderer's cost; write the plan.

The cost of a choice is measured, not guessed: the bit-exact model (tools/gbmodel/gbrender.py,
queued traversal) renders a grid of poses, and its operation counts are weighted with cycle
costs fitted to RenderView on the ROM (1200 heavy views over four decompositions, R^2 = 0.99).
Starting from all-horizontal cuts, each sector in turn takes the choice that lowers the total
cost over the poses, until no sector changes. Only poses that saw the sector or one of its
neighbours are re-rendered; the alternatives are tried in parallel.

The poses lie on a 64-unit grid at multiples of 64, between the points of the pose survey
(posesurvey.py, odd multiples of 32), at 8 facings, doors open, no fog.

The objective is the sum over poses of cost**POWER: POWER 2 weights heavy views more.

usage: choose.py WAD MAP TABLES OUT_PLAN [STEP [START_PLAN [POWER [WORKERS]]]]
"""
import multiprocessing as mp
import os
import sys
import tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "gbmodel"))
from wad import Wad, Map                 # noqa: E402
from cells import export                 # noqa: E402
import repart                            # noqa: E402
from gbrender import Tables, World, Renderer   # noqa: E402

# M-cycles per operation of RenderView (queued traversal), least squares over the ROM
WEIGHTS = dict(pieces=300, front=101, verts=736, ranges_wall=1253, ranges_portal=2685,
               ranges_implicit=272, cols_wall=200, cols_portal=200)

G = {"power": 1}


def cost(st):
    return sum(w * st[k] for k, w in WEIGHTS.items())


def objective(st):
    return cost(st) ** G["power"]


def world(plan):
    cells = repart.build(G["m"], plan, cache=G["cache"])
    path = os.path.join(G["tmp"], f"{os.getpid()}.cells")
    export(G["m"], cells, path)
    return World(path)


def run(W, idx):
    """{pose index: (cost, sectors walked)} for the poses idx on world W."""
    R = Renderer(G["T"], W)
    res, seen = {}, []
    orig = R.cell_

    def cell_(f, c, xl, xr, depth, entry=-1):
        seen.append(W.cells[c][0])
        return orig(f, c, xl, xr, depth, entry)
    R.cell_ = cell_
    for i in idx:
        x, y, a = G["poses"][i]
        seen.clear()
        R.render(x, y, a)
        res[i] = (objective(R.stats), frozenset(seen))
    return res


def trial(args):
    plan, idx = args
    try:
        return run(world(plan), idx)
    except AssertionError:
        return None


def main():
    wadp, name, tables, out = sys.argv[1:5]
    step = int(sys.argv[5]) if len(sys.argv) > 5 else 64
    start = repart.read_plan(sys.argv[6] if len(sys.argv) > 6 else "y")
    G["power"] = int(sys.argv[7]) if len(sys.argv) > 7 else 1
    workers = int(sys.argv[8]) if len(sys.argv) > 8 else os.cpu_count()
    m = Map(Wad(wadp), name)
    nsec = len(m.sectors)
    G.update(m=m, T=Tables(tables), tmp=tempfile.mkdtemp(), cache={})
    plan = {s: start[s] for s in range(nsec)}
    W = world(plan)
    poses = []
    for gy in range((min(W.vy) // step) * step, max(W.vy), step):
        for gx in range((min(W.vx) // step) * step, max(W.vx), step):
            c = W.locate(gx, gy)
            if c >= 0 and W.sectors[W.cells[c][0]][1] - W.sectors[W.cells[c][0]][0] >= 56:
                poses += [(gx, gy, a * 8192) for a in range(8)]
    G["poses"] = poses
    print(f"{len(poses)} poses", flush=True)
    nbrs = {s: {s} for s in range(nsec)}
    for ld in m.linedefs:
        if ld.left != -1:
            a, b = m.sidedefs[ld.right].sector, m.sidedefs[ld.left].sector
            nbrs[a].add(b)
            nbrs[b].add(a)
    cur = run(W, range(len(poses)))
    total = sum(c for c, _ in cur.values())
    print(f"start: mean objective {total / len(poses):.4g}", flush=True)
    changed, rounds = True, 0
    with mp.Pool(workers) as pool:
        while changed and rounds < 4:
            changed, rounds = False, rounds + 1
            for s in range(nsec):
                idx = [i for i, (_, sec) in cur.items() if sec & nbrs[s]]
                alts = [d for d in repart.DIRS if d != plan[s]]
                if not idx or not alts:
                    continue
                best = None
                for d, res in zip(alts, pool.map(trial, [({**plan, s: d}, idx) for d in alts])):
                    if res is None:
                        continue
                    delta = sum(res[i][0] - cur[i][0] for i in idx)
                    if delta < 0 and (best is None or delta < best[0]):
                        best = (delta, d, res)
                if best is not None:
                    delta, d, res = best
                    plan[s] = d
                    cur.update(res)
                    total += delta
                    changed = True
                    print(f"sector {s}: {d}, mean objective {total / len(poses):.4g}", flush=True)
    with open(out, "w") as f:
        f.write(f"# cut directions of {name}'s sectors (repart.DIRS), chosen by choose.py over "
                f"{len(poses)} poses, power {G['power']}; sectors not listed: y\n")
        for s in range(nsec):
            if plan[s] != "y":
                f.write(f"{s} {plan[s]}\n")


if __name__ == "__main__":
    main()
