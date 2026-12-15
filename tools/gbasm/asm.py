#!/usr/bin/env python3
"""A small SM83 (Game Boy / Game Boy Color) assembler.

Accepts a practical subset of RGBDS syntax so sources can move to RGBDS later:

  SECTION "name", ROM0[$0150]          SECTION "x", ROMX[$4000], BANK[3]
  SECTION "v", WRAM0[$C000]            SECTION "h", HRAM[$FF80]
  (the [$addr] part is optional: the section then follows the previous one
   in the same region/bank)
  Label:  Label::  .local:             DEF NAME EQU expr   NAME EQU expr   DEF N = expr
  db / dw / ds n[, fill] / INCBIN "f" / INCLUDE "f"
  REPT n ... ENDR      FOR V, start, stop[, step] ... ENDR
  IF / ELIF / ELSE / ENDC              MACRO name ... ENDM  (\\1..\\9, \\@, _NARG)
  ASSERT expr[, "message"]             PRINTLN "text", expr
  MIRROR src, dst                      (not RGBDS) ROMX bank dst gets bank src's bytes
                                       wherever dst has no section of its own

Expressions: $hex %bin decimal 'c', + - * / % & | ^ << >> ~ ! == != < > <= >= && ||,
HIGH() LOW() BANK() SIZEOF("section") STARTOF("section").

Outputs a ROM with a valid header (like rgbfix -v), a .sym file (RGBDS format, readable by
emulators) and optionally a listing with the M-cycle cost of every instruction.

usage: asm.py main.asm -o game.gbc [--sym game.sym] [--lst game.lst] [-I dir] [--title T] [--mbc5]
"""
import os
import re
import sys

# ---------------------------------------------------------------- expressions

class AsmError(Exception):
    pass


TOKEN_RE = re.compile(r"""\s*(?:
    (?P<num>\$[0-9A-Fa-f_]+|%[01_]+|0x[0-9A-Fa-f]+|[0-9][0-9_]*)|
    (?P<chr>'(?:\\.|[^'])')|
    (?P<str>"(?:\\.|[^"])*")|
    (?P<id>[A-Za-z_.][A-Za-z0-9_.@#]*)|
    (?P<op><<|>>|<=|>=|==|!=|&&|\|\||[-+*/%&|^~!<>(),])
    )""", re.X)


def tokenize(s):
    pos, out = 0, []
    s = s.rstrip()
    while pos < len(s):
        m = TOKEN_RE.match(s, pos)
        if not m or m.end() == pos:
            raise AsmError(f"bad expression near: {s[pos:]!r}")
        pos = m.end()
        kind = m.lastgroup
        out.append((kind, m.group(kind)))
    return out


class Expr:
    """Pratt parser that evaluates immediately against a symbol resolver."""
    BIN = {"||": 1, "&&": 2, "|": 3, "^": 4, "&": 5, "==": 6, "!=": 6, "<": 7, ">": 7,
           "<=": 7, ">=": 7, "<<": 8, ">>": 8, "+": 9, "-": 9, "*": 10, "/": 10, "%": 10}

    def __init__(self, toks, resolve, funcs):
        self.t, self.i, self.resolve, self.funcs = toks, 0, resolve, funcs

    def peek(self):
        return self.t[self.i] if self.i < len(self.t) else (None, None)

    def take(self):
        tok = self.peek()
        self.i += 1
        return tok

    def parse(self, rbp=0):
        left = self.nud(self.take())
        while True:
            kind, val = self.peek()
            if kind != "op" or val not in self.BIN or self.BIN[val] <= rbp:
                return left
            self.take()
            right = self.parse(self.BIN[val])
            left = self.apply(val, left, right)

    @staticmethod
    def apply(op, a, b):
        if op == "+": return a + b
        if op == "-": return a - b
        if op == "*": return a * b
        if op == "/":
            if b == 0: raise AsmError("division by zero")
            return int(a / b)
        if op == "%": return a % b
        if op == "&": return a & b
        if op == "|": return a | b
        if op == "^": return a ^ b
        if op == "<<": return a << b
        if op == ">>": return a >> b
        if op == "==": return int(a == b)
        if op == "!=": return int(a != b)
        if op == "<": return int(a < b)
        if op == ">": return int(a > b)
        if op == "<=": return int(a <= b)
        if op == ">=": return int(a >= b)
        if op == "&&": return int(bool(a) and bool(b))
        if op == "||": return int(bool(a) or bool(b))
        raise AsmError(op)

    def nud(self, tok):
        kind, val = tok
        if kind == "num":
            v = val.replace("_", "")
            if v.startswith("$"): return int(v[1:], 16)
            if v.startswith("%"): return int(v[1:], 2)
            if v.startswith("0x"): return int(v, 16)
            return int(v)
        if kind == "chr":
            return ord(val[1:-1].encode().decode("unicode_escape"))
        if kind == "str":
            return val[1:-1]
        if kind == "op" and val == "(":
            v = self.parse()
            if self.take() != ("op", ")"): raise AsmError("missing )")
            return v
        if kind == "op" and val == "-": return -self.parse(11)
        if kind == "op" and val == "+": return self.parse(11)
        if kind == "op" and val == "~": return ~self.parse(11)
        if kind == "op" and val == "!": return int(not self.parse(11))
        if kind == "id":
            up = val.upper()
            if up in self.funcs and self.peek() == ("op", "("):
                self.take()
                args = []
                if self.peek() != ("op", ")"):
                    while True:
                        if up in ("BANK", "DEF") and self.peek()[0] == "id":
                            args.append(self.take()[1])
                        else:
                            args.append(self.parse())
                        if self.peek() == ("op", ","):
                            self.take(); continue
                        break
                if self.take() != ("op", ")"): raise AsmError("missing ) after function")
                return self.funcs[up](*args)
            return self.resolve(val)
        raise AsmError(f"unexpected token {val!r}")


# ---------------------------------------------------------------- instruction set

R8 = {"b": 0, "c": 1, "d": 2, "e": 3, "h": 4, "l": 5, "[hl]": 6, "a": 7}
R16 = {"bc": 0, "de": 1, "hl": 2, "sp": 3}
R16STK = {"bc": 0, "de": 1, "hl": 2, "af": 3}
CC = {"nz": 0, "z": 1, "nc": 2, "c": 3}
ALU = {"add": 0, "adc": 1, "sub": 2, "sbc": 3, "and": 4, "xor": 5, "or": 6, "cp": 7}
CBOPS = {"rlc": 0, "rrc": 1, "rl": 2, "rr": 3, "sla": 4, "sra": 5, "swap": 6, "srl": 7}
SIMPLE = {"nop": (0x00, 1), "halt": (0x76, 1), "di": (0xF3, 1), "ei": (0xFB, 1), "reti": (0xD9, 4),
          "rlca": (0x07, 1), "rrca": (0x0F, 1), "rla": (0x17, 1), "rra": (0x1F, 1), "daa": (0x27, 1),
          "cpl": (0x2F, 1), "scf": (0x37, 1), "ccf": (0x3F, 1)}


def norm_operand(op):
    o = op.strip()
    low = re.sub(r"\s+", "", o.lower())
    low = low.replace("(", "[").replace(")", "]") if re.fullmatch(r"\((hl[+-id]?|bc|de|c)\)", low) else low
    alias = {"[hli]": "[hl+]", "[hld]": "[hl-]", "[$ff00+c]": "[c]", "[0xff00+c]": "[c]"}
    return alias.get(low, low), o


class Assembler:
    def __init__(self, include_dirs=()):
        self.include_dirs = list(include_dirs)
        self.symbols = {}            # name -> value
        self.sym_bank = {}           # name -> bank (for labels)
        self.sym_section = {}
        self.macros = {}
        self.sections = {}           # name -> dict(region, bank, org, data, listing)
        self.region_ptr = {}         # (region, bank) -> next free address
        self.pass_no = 0
        self.unique = 0
        self.errors = []
        self.prints = []
        self.mirrors = {}            # dst bank -> src bank (MIRROR)

    # ---------------- symbol handling
    def full_name(self, name):
        if name.startswith("."):
            if not self.last_global:
                raise AsmError(f"local label {name} without global label")
            return self.last_global + name
        return name

    def resolve(self, name):
        if name == "@":
            return self.cur_addr()
        if name == "_NARG":
            return self.narg
        full = self.full_name(name) if name.startswith(".") else name
        if full in self.symbols:
            return self.symbols[full]
        if self.pass_no == 1:
            return 0
        raise AsmError(f"undefined symbol {full}")

    def funcs(self):
        def bank(name):
            full = self.full_name(name) if isinstance(name, str) and name.startswith(".") else name
            if isinstance(full, str):
                if full in self.sym_bank:
                    return self.sym_bank[full]
                if self.pass_no == 1:
                    return 0
                raise AsmError(f"BANK of unknown {full}")
            return 0
        def sizeof(sec):
            s = self.sections.get(sec)
            return len(s["data"]) if s else 0
        def startof(sec):
            s = self.sections.get(sec)
            return s["org"] if s else 0
        def isdef(name):
            return int(name in self.symbols or name in self.macros)
        return {"HIGH": lambda v: (v >> 8) & 0xFF, "LOW": lambda v: v & 0xFF, "BANK": bank,
                "SIZEOF": sizeof, "STARTOF": startof, "DEF": isdef}

    def eval(self, s):
        toks = tokenize(s)
        p = Expr(toks, self.resolve, self.funcs())
        v = p.parse()
        if p.i != len(toks):
            raise AsmError(f"trailing junk in expression: {s!r}")
        return v

    # ---------------- output
    def cur_addr(self):
        if self.cur is None:
            raise AsmError("no SECTION active")
        return self.cur.get("load", self.cur["org"]) + len(self.cur["data"])

    def emit(self, bs, cycles=None, text=None):
        if self.cur is None:
            raise AsmError("code outside of SECTION")
        if self.cur["region"] in ("WRAM0", "WRAMX", "HRAM", "VRAM", "SRAM") and any(bs):
            raise AsmError("data in a RAM section (use ds)")
        addr = self.cur_addr()
        self.cur["data"].extend(b & 0xFF for b in bs)
        if text is not None:
            self.cur["listing"].append((addr, bytes(b & 0xFF for b in bs), cycles, text))

    # ---------------- instructions
    def imm8(self, e):
        v = self.eval(e)
        if self.pass_no == 2 and not -256 <= v <= 255:
            raise AsmError(f"value {v} does not fit in 8 bits")
        return v & 0xFF

    def imm16(self, e):
        v = self.eval(e)
        if self.pass_no == 2 and not -32768 <= v <= 65535:
            raise AsmError(f"value {v} does not fit in 16 bits")
        return [v & 0xFF, (v >> 8) & 0xFF]

    def hram(self, e):
        v = self.eval(e)
        if 0xFF00 <= v <= 0xFFFF:
            v -= 0xFF00
        if self.pass_no == 2 and not 0 <= v <= 0xFF:
            raise AsmError(f"ldh address ${v:04X} not in $FF00-$FFFF")
        return v & 0xFF

    def instr(self, mn, ops):
        """Return (bytes, cycles-string)."""
        n = [norm_operand(o) for o in ops]
        k = [a for a, _ in n]
        raw = [b for _, b in n]
        mem = lambda s: s.startswith("[") and s.endswith("]")
        inner = lambda s: raw_inner(s)

        def raw_inner(s):
            t = s.strip()
            return t[1:-1]

        if mn in SIMPLE and not ops:
            op, cy = SIMPLE[mn]
            return [op], str(cy)
        if mn == "stop":
            return [0x10, 0x00], "1"
        if mn == "ret":
            if not ops: return [0xC9], "4"
            return [0xC0 + 8 * CC[k[0]]], "5/2"
        if mn in ("jp", "call"):
            if mn == "jp" and len(ops) == 1 and k[0] == "hl":
                return [0xE9], "1"
            if len(ops) == 2:
                base = 0xC2 if mn == "jp" else 0xC4
                return [base + 8 * CC[k[0]]] + self.imm16(raw[1]), ("4/3" if mn == "jp" else "6/3")
            return [0xC3 if mn == "jp" else 0xCD] + self.imm16(raw[0]), ("4" if mn == "jp" else "6")
        if mn == "jr":
            if len(ops) == 2:
                op, tgt, cy = 0x20 + 8 * CC[k[0]], raw[1], "3/2"
            else:
                op, tgt, cy = 0x18, raw[0], "3"
            d = self.eval(tgt) - (self.cur_addr() + 2)
            if self.pass_no == 2 and not -128 <= d <= 127:
                raise AsmError(f"jr target out of range ({d})")
            return [op, d & 0xFF], cy
        if mn == "rst":
            v = self.eval(raw[0])
            return [0xC7 + v], "4"
        if mn in ("push", "pop"):
            return [(0xC5 if mn == "push" else 0xC1) + 16 * R16STK[k[0]]], ("4" if mn == "push" else "3")
        if mn in ("inc", "dec"):
            if k[0] in R16:
                return [(0x03 if mn == "inc" else 0x0B) + 16 * R16[k[0]]], "2"
            r = R8[k[0]]
            return [(0x04 if mn == "inc" else 0x05) + 8 * r], ("3" if r == 6 else "1")
        if mn in ALU:
            if mn == "add" and len(ops) == 2 and k[0] == "hl":
                return [0x09 + 16 * R16[k[1]]], "2"
            if mn == "add" and len(ops) == 2 and k[0] == "sp":
                return [0xE8, self.imm8(raw[1])], "4"
            src = k[-1] if len(ops) == 2 and k[0] == "a" or len(ops) == 1 else None
            if src is None:
                raise AsmError(f"bad operands for {mn}")
            srcraw = raw[-1]
            if src in R8:
                return [0x80 + 8 * ALU[mn] + R8[src]], ("2" if src == "[hl]" else "1")
            return [0xC6 + 8 * ALU[mn], self.imm8(srcraw)], "2"
        if mn in CBOPS:
            r = R8[k[0]]
            return [0xCB, 8 * CBOPS[mn] + r], ("4" if r == 6 else "2")
        if mn in ("bit", "res", "set"):
            b = self.eval(raw[0]); r = R8[k[1]]
            base = {"bit": 0x40, "res": 0x80, "set": 0xC0}[mn]
            cy = ("3" if mn == "bit" else "4") if r == 6 else "2"
            return [0xCB, base + 8 * b + r], cy
        if mn == "ldh":
            if k[0] == "a":
                if k[1] == "[c]": return [0xF2], "2"
                return [0xF0, self.hram(inner(raw[1]))], "3"
            if k[0] == "[c]": return [0xE2], "2"
            return [0xE0, self.hram(inner(raw[0]))], "3"
        if mn in ("ldi", "ldd"):
            suf = "+" if mn == "ldi" else "-"
            if k[0] == "a": return self.instr("ld", ["a", f"[hl{suf}]"])
            return self.instr("ld", [f"[hl{suf}]", "a"])
        if mn == "ld":
            d, s = k
            if d in R8 and s in R8:
                if d == "[hl]" and s == "[hl]": raise AsmError("ld [hl],[hl] is halt")
                return [0x40 + 8 * R8[d] + R8[s]], ("2" if "[hl]" in (d, s) else "1")
            if d in R16 and s not in R16 and not mem(s) and not s.startswith("sp+") and not s.startswith("sp-"):
                return [0x01 + 16 * R16[d]] + self.imm16(raw[1]), "3"
            if d == "sp" and s == "hl": return [0xF9], "2"
            if d == "hl" and (s.startswith("sp+") or s.startswith("sp-")):
                e = raw[1].strip()[2:]
                return [0xF8, self.imm8(e)], "3"
            if d == "a" and s in ("[bc]", "[de]", "[hl+]", "[hl-]"):
                return [{"[bc]": 0x0A, "[de]": 0x1A, "[hl+]": 0x2A, "[hl-]": 0x3A}[s]], "2"
            if s == "a" and d in ("[bc]", "[de]", "[hl+]", "[hl-]"):
                return [{"[bc]": 0x02, "[de]": 0x12, "[hl+]": 0x22, "[hl-]": 0x32}[d]], "2"
            if d == "a" and s == "[c]": return [0xF2], "2"
            if d == "[c]" and s == "a": return [0xE2], "2"
            if d == "a" and mem(s): return [0xFA] + self.imm16(inner(raw[1])), "4"
            if s == "a" and mem(d): return [0xEA] + self.imm16(inner(raw[0])), "4"
            if mem(d) and s == "sp": return [0x08] + self.imm16(inner(raw[0])), "5"
            if d in R8:
                return [0x06 + 8 * R8[d], self.imm8(raw[1])], ("3" if d == "[hl]" else "2")
        raise AsmError(f"unknown instruction: {mn} {', '.join(ops)}")

    # ---------------- source handling
    def read_file(self, path, rel_dir):
        for d in [rel_dir] + self.include_dirs + ["."]:
            p = os.path.join(d, path)
            if os.path.exists(p):
                with open(p, encoding="utf-8") as f:
                    return f.read().split("\n"), os.path.dirname(p)
        raise AsmError(f"cannot find {path}")

    def run(self, path):
        for self.pass_no in (1, 2):
            for s in self.sections.values():
                s["data"] = bytearray(); s["listing"] = []
            self.region_ptr = {}
            self.cur = None
            self.last_global = None
            self.narg = 0
            self.unique = 0
            self.prints = []
            self.cond = []
            lines, d = self.read_file(path, ".")
            self.process(lines, d, path)
            if self.errors:
                return False
        return True

    def split_args(self, s):
        out, depth, cur, q = [], 0, "", None
        for ch in s:
            if q:
                cur += ch
                if ch == q: q = None
                continue
            if ch in "\"'":
                q = ch; cur += ch; continue
            if ch in "([": depth += 1
            if ch in ")]": depth -= 1
            if ch == "," and depth == 0:
                out.append(cur.strip()); cur = ""
            else:
                cur += ch
        if cur.strip():
            out.append(cur.strip())
        return out

    @staticmethod
    def strip_comment(line):
        q = None
        for i, ch in enumerate(line):
            if q:
                if ch == q: q = None
                continue
            if ch in "\"'":
                q = ch
            elif ch == ";":
                return line[:i]
        return line

    def collect_block(self, lines, i, openers, closer):
        """Return (body_lines, index after closer). Handles nesting."""
        depth, body = 1, []
        while i < len(lines):
            w = self.strip_comment(lines[i]).strip().split()
            word = w[0].upper() if w else ""
            if word in openers: depth += 1
            if word == closer:
                depth -= 1
                if depth == 0:
                    return body, i + 1
            body.append(lines[i]); i += 1
        raise AsmError(f"missing {closer}")

    def process(self, lines, d, fname):
        i = 0
        while i < len(lines):
            line, lineno = lines[i], i + 1
            i += 1
            try:
                i = self.line(line, lines, i, d)
            except AsmError as e:
                if self.pass_no == 2 or "undefined" not in str(e):
                    self.errors.append(f"{fname}:{lineno}: {e}\n    {line.strip()}")
                    if len(self.errors) > 30:
                        raise SystemExit("\n".join(self.errors))

    def active(self):
        return all(c[0] for c in self.cond)

    def line(self, line, lines, i, d):
        text = self.strip_comment(line).rstrip()
        if not text.strip():
            return i
        stripped = text.strip()
        first = stripped.split()[0].upper()

        # conditional assembly
        if first in ("IF", "ELIF", "ELSE", "ENDC"):
            arg = stripped[len(first):].strip()
            if first == "IF":
                if self.active():
                    v = bool(self.eval(arg)); self.cond.append([v, v])
                else:
                    self.cond.append([False, True])
            elif first == "ELIF":
                c = self.cond[-1]
                if c[1]: c[0] = False
                else:
                    v = bool(self.eval(arg)); c[0] = v; c[1] = v
            elif first == "ELSE":
                c = self.cond[-1]; c[0] = not c[1]; c[1] = True
            else:
                self.cond.pop()
            return i
        if not self.active():
            return i

        # labels
        m = re.match(r"^\s*(\.?[A-Za-z_][A-Za-z0-9_.@#]*)(::?)(.*)$", text)
        if m:
            name, rest = m.group(1), m.group(3)
            if True:
                full = name
                if name.startswith("."):
                    full = self.full_name(name)
                else:
                    self.last_global = name
                self.define(full, self.cur_addr(), label=True)
                if not rest.strip():
                    return i
                text = rest
                stripped = text.strip()
                first = stripped.split()[0].upper()

        if first == "MACRO":
            name = stripped.split()[1].rstrip(",")
            body, i = self.collect_block(lines, i, ("MACRO",), "ENDM")
            self.macros[name] = body
            return i
        if first == "REPT":
            n = self.eval(stripped[4:].strip())
            body, i = self.collect_block(lines, i, ("REPT", "FOR"), "ENDR")
            for _ in range(n):
                self.process(body, d, "<rept>")
            return i
        if first == "FOR":
            args = self.split_args(stripped[3:].strip())
            var = args[0]
            nums = [self.eval(a) for a in args[1:]]
            start, stop, step = (0, nums[0], 1) if len(nums) == 1 else (nums[0], nums[1], nums[2] if len(nums) > 2 else 1)
            body, i = self.collect_block(lines, i, ("REPT", "FOR"), "ENDR")
            v = start
            while (step > 0 and v < stop) or (step < 0 and v > stop):
                self.symbols[var] = v
                self.process([re.sub(r"\{" + re.escape(var) + r"\}", str(v), l) for l in body], d, "<for>")
                v += step
            return i
        if first == "SECTION":
            self.section(stripped[7:].strip())
            return i
        if first == "INCLUDE":
            path = self.eval(stripped[7:].strip())
            sub, sd = self.read_file(path, d)
            self.process(sub, sd, path)
            return i
        if first == "MIRROR":
            src, dst = (self.eval(a) for a in self.split_args(stripped[6:].strip()))
            self.mirrors[dst] = src
            return i
        if first == "INCBIN":
            args = self.split_args(stripped[6:].strip())
            path = self.eval(args[0])
            for dd in [d] + self.include_dirs + ["."]:
                p = os.path.join(dd, path)
                if os.path.exists(p):
                    data = open(p, "rb").read()
                    break
            else:
                raise AsmError(f"cannot find {path}")
            if len(args) > 1:
                st = self.eval(args[1]); ln = self.eval(args[2]) if len(args) > 2 else len(data) - st
                data = data[st:st + ln]
            self.emit(data)
            return i
        if first == "DEF" or re.match(r"^[A-Za-z_][A-Za-z0-9_]*\s+(EQU|=)\s", stripped, re.I):
            body = stripped[3:].strip() if first == "DEF" else stripped
            mm = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)\s+(EQU|=|EQUS)\s+(.*)$", body, re.I)
            if not mm:
                raise AsmError("bad DEF")
            name, kind, expr = mm.groups()
            if kind.upper() == "EQUS":
                raise AsmError("EQUS not supported")
            self.symbols[name] = self.eval(expr)
            return i
        if first == "ASSERT":
            args = self.split_args(stripped[6:].strip())
            if self.pass_no == 2 and not self.eval(args[0]):
                raise AsmError("assertion failed" + (": " + self.eval(args[1]) if len(args) > 1 else ""))
            return i
        if first in ("PRINTLN", "PRINT"):
            if self.pass_no == 2:
                parts = [self.eval(a) for a in self.split_args(stripped[len(first):].strip())]
                print("".join(str(p) if isinstance(p, str) else f"{p} (${p & 0xFFFF:04X})" for p in parts))
            return i
        if first in ("DB", "DW", "DS"):
            args = self.split_args(stripped[2:].strip())
            if first == "DS":
                n = self.eval(args[0]); fill = self.eval(args[1]) if len(args) > 1 else 0
                if self.cur["region"] in ("WRAM0", "WRAMX", "HRAM", "VRAM", "SRAM"):
                    self.cur["data"].extend([0] * n)
                else:
                    self.emit([fill] * n)
                return i
            out = []
            for a in args:
                v = self.eval(a)
                if isinstance(v, str):
                    out.extend(v.encode("latin-1"))
                elif first == "DB":
                    out.append(v & 0xFF)
                else:
                    out.extend([v & 0xFF, (v >> 8) & 0xFF])
            self.emit(out)
            return i

        word = stripped.split()[0]
        if word in self.macros:
            args = self.split_args(stripped[len(word):].strip())
            self.unique += 1
            u = self.unique
            body = []
            for l in self.macros[word]:
                for k in range(9, 0, -1):
                    l = l.replace(f"\\{k}", args[k - 1] if k <= len(args) else "")
                body.append(l.replace("\\@", f"_u{u}"))
            saved_narg, self.narg = self.narg, len(args)
            self.process(body, d, f"<macro {word}>")
            self.narg = saved_narg
            return i

        mn = word.lower()
        ops = self.split_args(stripped[len(word):].strip())
        bs, cy = self.instr(mn, ops)
        self.emit(bs, cy, stripped)
        return i

    def define(self, name, value, label=False):
        if self.pass_no == 1 and name in self.symbols and label:
            raise AsmError(f"duplicate label {name}")
        self.symbols[name] = value
        if label:
            self.sym_bank[name] = self.cur["bank"]
            self.sym_section[name] = self.cur["name"]

    def section(self, spec):
        m = re.match(r'^"([^"]+)"\s*,\s*([A-Z0-9]+)(?:\[([^\]]+)\])?(?:\s*,\s*BANK\[([^\]]+)\])?(?:\s*,\s*ALIGN\[([^\]]+)\])?(?:\s*,\s*LOAD\[([^\]]+)\])?\s*$', spec, re.I)
        if not m:
            raise AsmError(f"bad SECTION: {spec}")
        name, region, org, bank, align, load = m.groups()
        region = region.upper()
        bank = self.eval(bank) if bank else (1 if region in ("ROMX", "WRAMX") else 0)
        defaults = {"ROM0": 0x0000, "ROMX": 0x4000, "WRAM0": 0xC000, "WRAMX": 0xD000,
                    "HRAM": 0xFF80, "VRAM": 0x8000, "SRAM": 0xA000}
        if self.cur is not None:
            self.region_ptr[(self.cur["region"], self.cur["bank"])] = self.cur["org"] + len(self.cur["data"])
        key = (region, bank)
        if org is not None:
            org = self.eval(org)
        else:
            org = self.region_ptr.get(key, defaults[region] if region != "ROM0" else 0x150)
            if align is not None:
                a = 1 << self.eval(align)
                org = (org + a - 1) // a * a
        if name not in self.sections:
            self.sections[name] = {"name": name, "region": region, "bank": bank, "org": org,
                                   "data": bytearray(), "listing": []}
        s = self.sections[name]
        s.update(region=region, bank=bank, org=org)
        if load is not None:          # stored here, but run at the LOAD address (labels, jr, @)
            s["load"] = self.eval(load)
        if self.pass_no in (1, 2) and len(s["data"]):
            raise AsmError(f"section {name} defined twice")
        self.cur = s

    # ---------------- linking
    def build_rom(self, title="GBDOOM", cgb=True, mbc5=True):
        limits = {"ROM0": (0x0000, 0x4000), "ROMX": (0x4000, 0x8000), "WRAM0": (0xC000, 0xD000),
                  "WRAMX": (0xD000, 0xE000), "HRAM": (0xFF80, 0xFFFF), "VRAM": (0x8000, 0xA000),
                  "SRAM": (0xA000, 0xC000)}
        used = {}
        maxbank = 1
        for s in self.sections.values():
            lo, hi = limits[s["region"]]
            if s["org"] < lo or s["org"] + len(s["data"]) > hi:
                raise AsmError(f"section {s['name']} (${s['org']:04X}+{len(s['data'])}) outside {s['region']}")
            key = (s["region"], s["bank"])
            for a, b in used.get(key, []):
                if s["org"] < b and a < s["org"] + len(s["data"]) and len(s["data"]):
                    raise AsmError(f"section {s['name']} ${s['org']:04X}+{len(s['data'])} overlaps ${a:04X}-${b:04X} in {s['region']} bank {s['bank']}")
            used.setdefault(key, []).append((s["org"], s["org"] + len(s["data"])))
            if s["region"] == "ROMX":
                maxbank = max(maxbank, s["bank"])
        maxbank = max([maxbank] + list(self.mirrors))
        nbanks = 2
        while nbanks <= maxbank:
            nbanks *= 2
        rom = bytearray([0xFF]) * (nbanks * 0x4000)
        for s in self.sections.values():
            if s["region"] == "ROM0":
                rom[s["org"]:s["org"] + len(s["data"])] = s["data"]
            elif s["region"] == "ROMX":
                off = s["bank"] * 0x4000 + s["org"] - 0x4000
                rom[off:off + len(s["data"])] = s["data"]
        for dst, src in self.mirrors.items():   # a copy of bank src, but for dst's own sections
            own = used.get(("ROMX", dst), [])
            for a in range(0x4000, 0x8000):
                if not any(lo <= a < hi for lo, hi in own):
                    rom[dst * 0x4000 + a - 0x4000] = rom[src * 0x4000 + a - 0x4000]
        # header
        logo = bytes.fromhex("CEED6666CC0D000B03730083000C000D0008111F8889000EDCCC6EE6DDDDD999BBBB67636E0EECCCDDDC999FBBB9333E")
        rom[0x104:0x134] = logo
        t = title.encode()[:11].ljust(11, b"\0")
        rom[0x134:0x13F] = t
        rom[0x13F:0x143] = b"\0\0\0\0"
        rom[0x143] = 0xC0 if cgb else 0x00
        rom[0x144:0x146] = b"\0\0"
        rom[0x146] = 0
        rom[0x147] = 0x1B if mbc5 else 0x00       # MBC5+RAM+BATTERY
        rom[0x148] = {2: 0, 4: 1, 8: 2, 16: 3, 32: 4, 64: 5, 128: 6, 256: 7, 512: 8}[nbanks]
        rom[0x149] = 0x03 if mbc5 else 0          # 32 KB SRAM
        rom[0x14A] = 1
        rom[0x14B] = 0x33
        rom[0x14C] = 0
        c = 0
        for b in rom[0x134:0x14D]:
            c = (c - b - 1) & 0xFF
        rom[0x14D] = c
        g = (sum(rom) - rom[0x14E] - rom[0x14F]) & 0xFFFF
        rom[0x14E], rom[0x14F] = g >> 8, g & 0xFF
        return bytes(rom)

    def write_sym(self, path):
        with open(path, "w") as f:
            f.write("; generated by gbasm\n")
            for name, v in sorted(self.symbols.items(), key=lambda kv: (self.sym_bank.get(kv[0], 0), kv[1] if isinstance(kv[1], int) else 0)):
                if name in self.sym_bank:
                    f.write(f"{self.sym_bank[name]:02x}:{v & 0xFFFF:04x} {name}\n")

    def write_lst(self, path):
        with open(path, "w") as f:
            for s in sorted(self.sections.values(), key=lambda s: (s["region"], s["bank"], s["org"])):
                if not s["listing"]:
                    continue
                f.write(f"\n; SECTION \"{s['name']}\" {s['region']} bank {s['bank']}\n")
                labels = {}
                for n, v in self.symbols.items():
                    if self.sym_section.get(n) == s["name"]:
                        labels.setdefault(v, []).append(n)
                for addr, bs, cy, text in s["listing"]:
                    for n in labels.get(addr, []):
                        f.write(f"{n}:\n")
                    f.write(f"  {s['bank']:02X}:{addr:04X}  {bs.hex(' '):<9s} {cy or '':>4s}  {text}\n")


def main(argv):
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument("src")
    ap.add_argument("-o", required=True)
    ap.add_argument("--sym")
    ap.add_argument("--lst")
    ap.add_argument("-I", action="append", default=[])
    ap.add_argument("--title", default="GBDOOM")
    a = ap.parse_args(argv)
    asm = Assembler(a.I)
    ok = asm.run(a.src)
    if not ok:
        print("\n".join(asm.errors), file=sys.stderr)
        return 1
    try:
        rom = asm.build_rom(a.title)
    except AsmError as e:
        print(f"link error: {e}", file=sys.stderr)
        return 1
    with open(a.o, "wb") as f:
        f.write(rom)
    if a.sym:
        asm.write_sym(a.sym)
    if a.lst:
        asm.write_lst(a.lst)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
