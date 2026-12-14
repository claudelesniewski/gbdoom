"""The game ROM's Relist (gb/game/relist.asm) against the model's mover_cells: random movers,
and dropped items (DropRelist, nodes $E0 + d + 10 k), at random places, each relisted several times, so that unlinking is tested too. Checks the
cells each node is linked in (wXCell) and that every chain holds exactly the nodes linked
into it, then prints Relist's M-cycles. Half the places are in or near a cell's relist box (relbox.bin, next to COL.BIN), where CallRelist skips the scan.
usage: relistcheck.py ROM SYM COL.BIN CELLS N"""
import os
import random
import statistics
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbasm"))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gbmodel"))
from sm83 import SM83, load_sym          # noqa: E402
from gbrender import World, mover_cells  # noqa: E402

FIRSTDROP, COLBANK = 115, 50
WTHINGS, WMOVHEAD, WMOVNEXT, WXCELL, WMOVERS = 0xD000, 0xD800, 0xD900, 0xDA80, 0xB1C7
WRLIN = 0xDC80                            # (bank 4) CallRelist: inside the relist box


def main():
    rom, sym = open(sys.argv[1], "rb").read(), load_sym(sys.argv[2])
    col, W = open(sys.argv[3], "rb").read(), World(sys.argv[4])
    n = int(sys.argv[5])
    cpu = SM83(rom, sym)
    cpu.sp = 0xCFF0
    cpu.call("ThingsInit")
    cpu.wram_bank = 4
    rng = random.Random(7)
    xs = [x for x in W.vx]
    ys = [y for y in W.vy]
    want = {}                                    # node -> cell
    bad, cyc, counts = 0, [], []
    rel = open(os.path.join(os.path.dirname(sys.argv[3]), "relbox.bin"), "rb").read()
    boxes = [[int.from_bytes(rel[512 * k + c:512 * k + 257 + c:256], "little", signed=True)
              for k in range(4)] for c in range(len(W.cells))]
    boxes = [(c, b) for c, b in enumerate(boxes) if b[0] <= b[2]]
    inbox = 0
    for _ in range(n):
        while True:
            if rng.random() < 0.5:               # in and around a cell's relist box (CallRelist)
                bc, (x0, y0, x1, y1) = rng.choice(boxes)
                x, y = rng.randint(x0 - 3, x1 + 3), rng.randint(y0 - 3, y1 + 3)
            else:
                x, y = rng.randint(min(xs), max(xs)), rng.randint(min(ys), max(ys))
            c = W.locate(x, y)
            if c >= 0:
                break
        drop = rng.random() < 0.5
        m = rng.randrange(10 if drop else 8)
        i = FIRSTDROP + m if drop else 3 * m + 1 # some thing id
        base, stride = (0xE0 + m, 10) if drop else (0x80 + m, 32)
        if not drop:
            cpu.wr(WMOVERS + m, i)
        cpu.wr16(WTHINGS + 16 * i, x & 0xFFFF)
        cpu.wr16(WTHINGS + 16 * i + 2, y & 0xFFFF)
        cpu.wr(WTHINGS + 16 * i + 9, c)
        if drop:
            cpu.wr(0x2000, COLBANK)
            cpu.a = i
            cyc.append(cpu.call("DropRelist"))
        else:
            cpu.a = m
            cyc.append(cpu.call("CallRelist"))
        cpu.wram_bank = 4
        inbox += not drop and cpu.rd(WRLIN) != 0
        exp = mover_cells(col, c, x, y)
        counts.append(len(exp))
        for k in range(3):
            want.pop(base + stride * k, None)
        for k, cc in enumerate(exp):
            want[base + stride * k] = cc
        got = [cpu.rd(WXCELL - 0x80 + base + stride * k) - 1 for k in range(3)]
        got = [g for g in got if g >= 0]
        chains = {}
        for cell in range(256):
            node, seen = cpu.rd(WMOVHEAD + cell), 0
            while node != 0xFF and seen < 200:
                chains.setdefault(cell, set()).add(node)
                node, seen = cpu.rd(WMOVNEXT + node), seen + 1
        exp_chains = {}
        for node, cell in want.items():
            exp_chains.setdefault(cell, set()).add(node)
        if got != exp or chains != exp_chains:
            bad += 1
            if bad <= 5:
                print(f"({x},{y}) cell {c} {'drop' if drop else 'mover'} {m}: model {exp}, ROM {got}"
                      f"{'' if chains == exp_chains else ', chains differ'}")
    print(f"{n} relists, {bad} differ; other cells: "
          + ", ".join(f"{k}: {counts.count(k)}" for k in range(4)))
    print(f"Relist M-cycles: mean {statistics.mean(cyc):.0f} max {max(cyc)}; "
          f"{inbox} movers inside their relist box")


if __name__ == "__main__":
    main()
