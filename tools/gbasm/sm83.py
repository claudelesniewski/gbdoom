"""Cycle-counting SM83 CPU simulator for unit tests and micro-benchmarks.

Only the CPU and a flat memory map with MBC5 ROM banking are modelled - no PPU,
timers or interrupts. Cycle counts are in M-cycles (1 M-cycle = 4 T-states), the
unit used for all SM83 timings in docs/gbc-renderer-research.md. In CGB
double-speed mode one M-cycle takes 0.477 us; 2 097 152 M-cycles run per second.

Typical use:
    cpu = SM83(rom_bytes, symbols)
    cpu.a = 5; cpu.hl = 1234
    cycles = cpu.call("LogLookup")      # runs until the matching RET
"""


class SM83:
    def __init__(self, rom, symbols=None):
        self.rom = bytes(rom)
        self.mem = bytearray(0x10000)
        self.mem[0:0x4000] = self.rom[0:0x4000]
        self.bank = 1
        self.wram_bank = 1
        self.wram = [bytearray(0x1000) for _ in range(8)]
        self.symbols = symbols or {}
        self.a = self.f = self.b = self.c = self.d = self.e = self.h = self.l = 0
        self.sp = 0xDFFE
        self.pc = 0
        self.cycles = 0
        self.ime = False
        self.halted = False

    # ---------- memory
    def rd(self, a):
        if 0x4000 <= a < 0x8000:
            off = self.bank * 0x4000 + a - 0x4000
            return self.rom[off] if off < len(self.rom) else 0xFF
        if 0xD000 <= a < 0xE000:
            return self.wram[self.wram_bank][a - 0xD000]
        return self.mem[a]

    def wr(self, a, v):
        v &= 0xFF
        if a < 0x8000:
            if 0x2000 <= a < 0x3000:
                self.bank = (self.bank & 0x100) | v
            elif 0x3000 <= a < 0x4000:
                self.bank = (self.bank & 0xFF) | ((v & 1) << 8)
            return
        if 0xD000 <= a < 0xE000:
            self.wram[self.wram_bank][a - 0xD000] = v
            return
        if a == 0xFF70:
            self.wram_bank = (v & 7) or 1
        self.mem[a] = v

    def rd16(self, a):
        return self.rd(a) | (self.rd((a + 1) & 0xFFFF) << 8)

    def wr16(self, a, v):
        self.wr(a, v & 0xFF)
        self.wr((a + 1) & 0xFFFF, v >> 8)

    def write_block(self, addr, data):
        for i, b in enumerate(data):
            self.wr(addr + i, b)

    def read_block(self, addr, n):
        return bytes(self.rd(addr + i) for i in range(n))

    # ---------- register pairs
    @property
    def bc(self): return (self.b << 8) | self.c
    @bc.setter
    def bc(self, v): self.b, self.c = (v >> 8) & 0xFF, v & 0xFF
    @property
    def de(self): return (self.d << 8) | self.e
    @de.setter
    def de(self, v): self.d, self.e = (v >> 8) & 0xFF, v & 0xFF
    @property
    def hl(self): return (self.h << 8) | self.l
    @hl.setter
    def hl(self, v): self.h, self.l = (v >> 8) & 0xFF, v & 0xFF
    @property
    def af(self): return (self.a << 8) | self.f
    @af.setter
    def af(self, v): self.a, self.f = (v >> 8) & 0xFF, v & 0xF0

    def flag(self, z, n, h, c):
        self.f = (z << 7) | (n << 6) | (h << 5) | (c << 4)

    @property
    def fz(self): return (self.f >> 7) & 1
    @property
    def fc(self): return (self.f >> 4) & 1

    # ---------- helpers
    def r8(self, i):
        if i == 0: return self.b
        if i == 1: return self.c
        if i == 2: return self.d
        if i == 3: return self.e
        if i == 4: return self.h
        if i == 5: return self.l
        if i == 6: return self.rd(self.hl)
        return self.a

    def w8(self, i, v):
        v &= 0xFF
        if i == 0: self.b = v
        elif i == 1: self.c = v
        elif i == 2: self.d = v
        elif i == 3: self.e = v
        elif i == 4: self.h = v
        elif i == 5: self.l = v
        elif i == 6: self.wr(self.hl, v)
        else: self.a = v

    def r16(self, i):
        return (self.bc, self.de, self.hl, self.sp)[i]

    def w16(self, i, v):
        v &= 0xFFFF
        if i == 0: self.bc = v
        elif i == 1: self.de = v
        elif i == 2: self.hl = v
        else: self.sp = v

    def fetch(self):
        v = self.rd(self.pc)
        self.pc = (self.pc + 1) & 0xFFFF
        return v

    def fetch16(self):
        lo = self.fetch()
        return lo | (self.fetch() << 8)

    def push(self, v):
        self.sp = (self.sp - 1) & 0xFFFF; self.wr(self.sp, v >> 8)
        self.sp = (self.sp - 1) & 0xFFFF; self.wr(self.sp, v & 0xFF)

    def pop(self):
        lo = self.rd(self.sp); self.sp = (self.sp + 1) & 0xFFFF
        hi = self.rd(self.sp); self.sp = (self.sp + 1) & 0xFFFF
        return lo | (hi << 8)

    def cond(self, cc):
        return (not self.fz, self.fz, not self.fc, self.fc)[cc]

    def alu(self, op, v):
        a = self.a
        if op == 0:   # add
            r = a + v; self.flag((r & 0xFF) == 0, 0, ((a & 0xF) + (v & 0xF)) > 0xF, r > 0xFF); self.a = r & 0xFF
        elif op == 1:  # adc
            c = self.fc; r = a + v + c
            self.flag((r & 0xFF) == 0, 0, ((a & 0xF) + (v & 0xF) + c) > 0xF, r > 0xFF); self.a = r & 0xFF
        elif op == 2 or op == 7:  # sub / cp
            r = a - v; self.flag((r & 0xFF) == 0, 1, (a & 0xF) < (v & 0xF), r < 0)
            if op == 2: self.a = r & 0xFF
        elif op == 3:  # sbc
            c = self.fc; r = a - v - c
            self.flag((r & 0xFF) == 0, 1, (a & 0xF) < (v & 0xF) + c, r < 0); self.a = r & 0xFF
        elif op == 4:
            self.a = a & v; self.flag(self.a == 0, 0, 1, 0)
        elif op == 5:
            self.a = a ^ v; self.flag(self.a == 0, 0, 0, 0)
        else:
            self.a = a | v; self.flag(self.a == 0, 0, 0, 0)

    # ---------- execution
    def step(self):
        op = self.fetch()
        cy = 1
        if 0x40 <= op < 0x80:
            if op == 0x76:
                self.halted = True
                return 1
            d, s = (op >> 3) & 7, op & 7
            self.w8(d, self.r8(s))
            cy = 2 if 6 in (d, s) else 1
        elif 0x80 <= op < 0xC0:
            s = op & 7
            self.alu((op >> 3) & 7, self.r8(s))
            cy = 2 if s == 6 else 1
        elif op == 0x00: pass
        elif op in (0x01, 0x11, 0x21, 0x31):
            self.w16(op >> 4, self.fetch16()); cy = 3
        elif op in (0x02, 0x12):
            self.wr(self.bc if op == 0x02 else self.de, self.a); cy = 2
        elif op == 0x22:
            self.wr(self.hl, self.a); self.hl = (self.hl + 1) & 0xFFFF; cy = 2
        elif op == 0x32:
            self.wr(self.hl, self.a); self.hl = (self.hl - 1) & 0xFFFF; cy = 2
        elif op in (0x0A, 0x1A):
            self.a = self.rd(self.bc if op == 0x0A else self.de); cy = 2
        elif op == 0x2A:
            self.a = self.rd(self.hl); self.hl = (self.hl + 1) & 0xFFFF; cy = 2
        elif op == 0x3A:
            self.a = self.rd(self.hl); self.hl = (self.hl - 1) & 0xFFFF; cy = 2
        elif op in (0x03, 0x13, 0x23, 0x33):
            i = op >> 4; self.w16(i, self.r16(i) + 1); cy = 2
        elif op in (0x0B, 0x1B, 0x2B, 0x3B):
            i = op >> 4; self.w16(i, self.r16(i) - 1); cy = 2
        elif op in (0x09, 0x19, 0x29, 0x39):
            v = self.r16(op >> 4); hl = self.hl; r = hl + v
            self.f = (self.f & 0x80) | ((((hl & 0xFFF) + (v & 0xFFF)) > 0xFFF) << 5) | ((r > 0xFFFF) << 4)
            self.hl = r & 0xFFFF; cy = 2
        elif op & 0xC7 == 0x04:   # inc r8
            i = (op >> 3) & 7; v = self.r8(i); r = (v + 1) & 0xFF
            self.w8(i, r); self.f = (self.f & 0x10) | ((r == 0) << 7) | (((v & 0xF) == 0xF) << 5)
            cy = 3 if i == 6 else 1
        elif op & 0xC7 == 0x05:   # dec r8
            i = (op >> 3) & 7; v = self.r8(i); r = (v - 1) & 0xFF
            self.w8(i, r); self.f = (self.f & 0x10) | ((r == 0) << 7) | 0x40 | (((v & 0xF) == 0) << 5)
            cy = 3 if i == 6 else 1
        elif op & 0xC7 == 0x06:   # ld r8, n
            i = (op >> 3) & 7; self.w8(i, self.fetch()); cy = 3 if i == 6 else 2
        elif op == 0x07:
            c = self.a >> 7; self.a = ((self.a << 1) | c) & 0xFF; self.flag(0, 0, 0, c)
        elif op == 0x0F:
            c = self.a & 1; self.a = (self.a >> 1) | (c << 7); self.flag(0, 0, 0, c)
        elif op == 0x17:
            c = self.a >> 7; self.a = ((self.a << 1) | self.fc) & 0xFF; self.flag(0, 0, 0, c)
        elif op == 0x1F:
            c = self.a & 1; self.a = (self.a >> 1) | (self.fc << 7); self.flag(0, 0, 0, c)
        elif op == 0x27:  # daa
            a, n, h, c = self.a, (self.f >> 6) & 1, (self.f >> 5) & 1, self.fc
            if not n:
                if c or a > 0x99: a += 0x60; c = 1
                if h or (a & 0xF) > 9: a += 6
            else:
                if c: a -= 0x60
                if h: a -= 6
            self.a = a & 0xFF; self.f = ((self.a == 0) << 7) | (n << 6) | (c << 4)
        elif op == 0x2F:
            self.a ^= 0xFF; self.f |= 0x60
        elif op == 0x37:
            self.f = (self.f & 0x80) | 0x10
        elif op == 0x3F:
            self.f = (self.f & 0x80) | ((self.fc ^ 1) << 4)
        elif op == 0x08:
            self.wr16(self.fetch16(), self.sp); cy = 5
        elif op == 0x10:
            self.fetch(); cy = 1
        elif op == 0x18:
            e = self.fetch(); self.pc = (self.pc + (e - 256 if e > 127 else e)) & 0xFFFF; cy = 3
        elif op in (0x20, 0x28, 0x30, 0x38):
            e = self.fetch()
            if self.cond((op >> 3) & 3):
                self.pc = (self.pc + (e - 256 if e > 127 else e)) & 0xFFFF; cy = 3
            else:
                cy = 2
        elif op in (0xC0, 0xC8, 0xD0, 0xD8):
            if self.cond((op >> 3) & 3):
                self.pc = self.pop(); cy = 5
            else:
                cy = 2
        elif op == 0xC9 or op == 0xD9:
            self.pc = self.pop(); cy = 4
            if op == 0xD9: self.ime = True
        elif op in (0xC1, 0xD1, 0xE1, 0xF1):
            v = self.pop(); i = (op >> 4) & 3
            if i == 3: self.af = v
            else: self.w16(i, v)
            cy = 3
        elif op in (0xC5, 0xD5, 0xE5, 0xF5):
            i = (op >> 4) & 3
            self.push(self.af if i == 3 else self.r16(i)); cy = 4
        elif op == 0xC3:
            self.pc = self.fetch16(); cy = 4
        elif op in (0xC2, 0xCA, 0xD2, 0xDA):
            t = self.fetch16()
            if self.cond((op >> 3) & 3): self.pc = t; cy = 4
            else: cy = 3
        elif op == 0xE9:
            self.pc = self.hl
        elif op == 0xCD:
            t = self.fetch16(); self.push(self.pc); self.pc = t; cy = 6
        elif op in (0xC4, 0xCC, 0xD4, 0xDC):
            t = self.fetch16()
            if self.cond((op >> 3) & 3): self.push(self.pc); self.pc = t; cy = 6
            else: cy = 3
        elif op & 0xC7 == 0xC7:
            self.push(self.pc); self.pc = op & 0x38; cy = 4
        elif op & 0xC7 == 0xC6:
            self.alu((op >> 3) & 7, self.fetch()); cy = 2
        elif op == 0xE0:
            self.wr(0xFF00 + self.fetch(), self.a); cy = 3
        elif op == 0xF0:
            self.a = self.rd(0xFF00 + self.fetch()); cy = 3
        elif op == 0xE2:
            self.wr(0xFF00 + self.c, self.a); cy = 2
        elif op == 0xF2:
            self.a = self.rd(0xFF00 + self.c); cy = 2
        elif op == 0xEA:
            self.wr(self.fetch16(), self.a); cy = 4
        elif op == 0xFA:
            self.a = self.rd(self.fetch16()); cy = 4
        elif op == 0xE8 or op == 0xF8:
            e = self.fetch(); se = e - 256 if e > 127 else e; sp = self.sp
            self.flag(0, 0, ((sp & 0xF) + (e & 0xF)) > 0xF, ((sp & 0xFF) + e) > 0xFF)
            if op == 0xE8: self.sp = (sp + se) & 0xFFFF; cy = 4
            else: self.hl = (sp + se) & 0xFFFF; cy = 3
        elif op == 0xF9:
            self.sp = self.hl; cy = 2
        elif op == 0xF3:
            self.ime = False
        elif op == 0xFB:
            self.ime = True
        elif op == 0xCB:
            cb = self.fetch(); i = cb & 7; v = self.r8(i); kind = cb >> 6; b = (cb >> 3) & 7
            if kind == 0:
                if b == 0: c = v >> 7; r = ((v << 1) | c) & 0xFF
                elif b == 1: c = v & 1; r = (v >> 1) | (c << 7)
                elif b == 2: c = v >> 7; r = ((v << 1) | self.fc) & 0xFF
                elif b == 3: c = v & 1; r = (v >> 1) | (self.fc << 7)
                elif b == 4: c = v >> 7; r = (v << 1) & 0xFF
                elif b == 5: c = v & 1; r = (v >> 1) | (v & 0x80)
                elif b == 6: c = 0; r = ((v << 4) | (v >> 4)) & 0xFF
                else: c = v & 1; r = v >> 1
                self.w8(i, r); self.flag(r == 0, 0, 0, c)
                cy = 4 if i == 6 else 2
            elif kind == 1:
                self.f = (self.f & 0x10) | ((((v >> b) & 1) == 0) << 7) | 0x20
                cy = 3 if i == 6 else 2
            elif kind == 2:
                self.w8(i, v & ~(1 << b)); cy = 4 if i == 6 else 2
            else:
                self.w8(i, v | (1 << b)); cy = 4 if i == 6 else 2
        else:
            raise RuntimeError(f"illegal opcode ${op:02X} at ${(self.pc - 1) & 0xFFFF:04X}")
        return cy

    def call(self, target, max_cycles=10_000_000):
        """Call a routine; return the M-cycles it took, including CALL and RET."""
        if isinstance(target, str):
            target = self.symbols[target]
        sentinel = 0x0000
        start_sp = self.sp
        self.push(sentinel)
        self.pc = target
        self.cycles = 6           # the CALL itself
        while True:
            if self.pc == sentinel and self.sp == start_sp:
                return self.cycles
            self.cycles += self.step()
            if self.halted:
                raise RuntimeError("HALT inside routine")
            if self.cycles > max_cycles:
                raise RuntimeError(f"routine did not return (pc=${self.pc:04X})")


def load_sym(path):
    syms = {}
    for line in open(path):
        line = line.strip()
        if not line or line.startswith(";"):
            continue
        ba, name = line.split()
        syms[name] = int(ba.split(":")[1], 16)
    return syms
