"""Print basic statistics for a map: python3 stats.py WAD [MAP]"""
import sys
from wad import Wad, Map

w = Wad(sys.argv[1]); name = sys.argv[2] if len(sys.argv) > 2 else "E1M1"
m = Map(w, name)
print(f"{name}: things={len(m.things)} linedefs={len(m.linedefs)} sidedefs={len(m.sidedefs)} "
      f"vertexes={len(m.vertexes)} segs={len(m.segs)} subsectors={len(m.subsectors)} "
      f"nodes={len(m.nodes)} sectors={len(m.sectors)}")
xs = [v.x for v in m.vertexes]; ys = [v.y for v in m.vertexes]
print(f"bbox x[{min(xs)},{max(xs)}] y[{min(ys)},{max(ys)}] size {max(xs)-min(xs)}x{max(ys)-min(ys)}")
two = sum(1 for l in m.linedefs if l.left != -1)
trig = 0
for l in m.linedefs:
    if l.left == -1: continue
    a = m.sectors[m.sidedefs[l.right].sector]; b = m.sectors[m.sidedefs[l.left].sector]
    if (a.floor, a.ceil, a.floorpic, a.ceilpic, a.light) == (b.floor, b.ceil, b.floorpic, b.ceilpic, b.light) \
       and m.sidedefs[l.right].mid == "-" and m.sidedefs[l.left].mid == "-":
        trig += 1
print(f"two-sided linedefs={two}  invisible (identical both sides)={trig}")
hs = sorted(set(s.floor for s in m.sectors) | set(s.ceil for s in m.sectors))
print(f"distinct heights: {len(hs)} range [{hs[0]},{hs[-1]}]  light levels: {sorted(set(s.light for s in m.sectors))}")
print("ss segs per subsector avg %.2f max %d" % (len(m.segs)/len(m.subsectors), max(s.count for s in m.subsectors)))
