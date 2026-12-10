"""Build the web demo: page.html with the WasmBoy core, the gzipped game ROM and a map for
the page's minimap and guide arrow embedded.
usage: mkpage.py WASMBOY_CORE_JS ROM OUT.html [COL.BIN CELLS]
  WASMBOY_CORE_JS: dist/core/getWasmBoyWasmCore.umd.js from the wasmboy 0.7.1 npm package
                   (npm pack wasmboy@0.7.1); its wasm binary is embedded unmodified.
  COL.BIN, CELLS:  the collision cells (default build/map/col.bin, build/maps/E1M1.cells)."""
import base64
import gzip
import heapq
import json
import math
import os
import re
import struct
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbmodel"))
from gbrender import World               # noqa: E402

EXIT = (2936, -4768)                     # in front of the exit switch


def level_map(col_path, cells_path):
    """Walls, doors, and for each cell the next portal on the shortest way to the exit."""
    col, W = open(col_path, "rb").read(), World(cells_path)
    recs = []
    for c in range(len(W.cells)):
        n, _, p = struct.unpack_from("<BBH", col, 4 * c)
        recs.append([struct.unpack_from("<hhhhHBB", col, p - 0x4000 + 12 * i) for i in range(n)])
    cen = [(sum(r[0] for r in rs) / len(rs), sum(r[1] for r in rs) / len(rs)) for rs in recs]
    goal = W.locate(*EXIT)
    dist, via, q = {goal: 0.0}, {}, [(0.0, goal)]
    back = [[] for _ in recs]                     # back[n]: (c, midpoint) with a portal c -> n
    for c, rs in enumerate(recs):
        for ax, ay, dx, dy, T, nbr, f in rs:
            if f & 1:
                back[nbr].append((c, (ax + dx / 2, ay + dy / 2)))
    while q:
        d, n = heapq.heappop(q)
        if d > dist[n]:
            continue
        for c, (mx, my) in back[n]:
            nd = d + math.dist(cen[c], (mx, my)) + math.dist((mx, my), cen[n])
            if nd < dist.get(c, 1e18):
                dist[c], via[c] = nd, (round(mx), round(my), n)
                heapq.heappush(q, (nd, c))
    walls, doors = [], []
    for rs in recs:
        for ax, ay, dx, dy, T, nbr, f in rs:
            if f & 0x40:
                doors.append([ax, ay, ax + dx, ay + dy])
            elif not f & 1:
                walls.append([ax, ay, ax + dx, ay + dy])
    cells = [[[r[0], r[1], r[2], r[3]] for r in rs] for rs in recs]
    return {"walls": walls, "doors": doors, "cells": cells, "exit": EXIT,
            "via": [via.get(c) for c in range(len(recs))]}


core = open(sys.argv[1]).read()
wasm = re.search(r"data:application/wasm;base64,([A-Za-z0-9+/=]+)", core).group(1)
rom = base64.b64encode(gzip.compress(open(sys.argv[2], "rb").read(), 9, mtime=0)).decode()
root = os.path.join(os.path.dirname(__file__), "..", "..")
col_path = sys.argv[4] if len(sys.argv) > 5 else os.path.join(root, "build", "map", "col.bin")
cells_path = sys.argv[5] if len(sys.argv) > 5 else os.path.join(root, "build", "maps", "E1M1.cells")
lmap = json.dumps(level_map(col_path, cells_path), separators=(",", ":"))
page = open(os.path.join(os.path.dirname(__file__), "page.html")).read()
page = page.replace("__WASM_B64__", wasm).replace("__ROM_GZ_B64__", rom).replace("__MAP_JSON__", lmap)
open(sys.argv[3], "w").write(page)
print(f"{sys.argv[3]}: {len(page)} bytes")
