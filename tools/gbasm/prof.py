"""Per-region cycle profile of a routine in the simulator (regions = labels in .sym)."""
import bisect
import collections


def profile(cpu, sym, routine):
    prof = collections.Counter()
    visits = collections.Counter()
    orig = cpu.step

    def step():
        pc = cpu.pc
        c = orig()
        prof[pc] += c
        visits[pc] += 1
        return c
    cpu.step = step
    try:
        tot = cpu.call(routine)
    finally:
        del cpu.step
    labs = sorted((v, k) for k, v in sym.items() if v < 0x4000)
    addrs = [a for a, _ in labs]
    reg = collections.Counter()
    entry = {}
    for pc, c in prof.items():
        i = bisect.bisect_right(addrs, pc) - 1
        reg[labs[i][1]] += c
        if labs[i][0] == pc:
            entry[labs[i][1]] = visits[pc]
    return tot, [(k, v, entry.get(k, 0)) for k, v in reg.most_common()]
