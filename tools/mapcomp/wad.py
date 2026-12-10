"""Minimal reader for DOOM WAD files and vanilla map lumps."""
import struct
from dataclasses import dataclass


@dataclass
class Vertex:
    x: int
    y: int


@dataclass
class Linedef:
    v1: int
    v2: int
    flags: int
    special: int
    tag: int
    right: int  # sidedef index
    left: int   # sidedef index or -1


@dataclass
class Sidedef:
    xoff: int
    yoff: int
    upper: str
    lower: str
    mid: str
    sector: int


@dataclass
class Sector:
    floor: int
    ceil: int
    floorpic: str
    ceilpic: str
    light: int
    special: int
    tag: int


@dataclass
class Seg:
    v1: int
    v2: int
    angle: int
    linedef: int
    side: int
    offset: int


@dataclass
class Subsector:
    count: int
    first: int


@dataclass
class Node:
    x: int
    y: int
    dx: int
    dy: int
    bbox: tuple   # ((top,bottom,left,right) right child, (...) left child)
    children: tuple  # (right, left); bit 15 set = subsector


@dataclass
class Thing:
    x: int
    y: int
    angle: int
    type: int
    flags: int


NF_SUBSECTOR = 0x8000


def _name(b):
    return b.split(b"\0", 1)[0].decode("ascii", "replace").upper()


class Wad:
    def __init__(self, path):
        with open(path, "rb") as f:
            self.data = f.read()
        ident, n, off = struct.unpack_from("<4sii", self.data, 0)
        if ident not in (b"IWAD", b"PWAD"):
            raise ValueError("not a WAD file")
        self.lumps = []
        for i in range(n):
            pos, size, name = struct.unpack_from("<ii8s", self.data, off + 16 * i)
            self.lumps.append((_name(name), pos, size))

    def index(self, name, start=0):
        for i in range(start, len(self.lumps)):
            if self.lumps[i][0] == name:
                return i
        raise KeyError(name)

    def lump(self, i):
        _, pos, size = self.lumps[i]
        return self.data[pos:pos + size]

    def lump_by_name(self, name):
        return self.lump(self.index(name))


class Map:
    ORDER = ["THINGS", "LINEDEFS", "SIDEDEFS", "VERTEXES", "SEGS",
             "SSECTORS", "NODES", "SECTORS", "REJECT", "BLOCKMAP"]

    def __init__(self, wad, name="E1M1"):
        base = wad.index(name)
        raw = {}
        for k, lname in enumerate(self.ORDER):
            got = wad.lumps[base + 1 + k][0]
            if got != lname:
                raise ValueError(f"expected {lname}, got {got}")
            raw[lname] = wad.lump(base + 1 + k)
        self.raw = raw
        self.things = [Thing(*t) for t in struct.iter_unpack("<hhhhh", raw["THINGS"])]
        self.vertexes = [Vertex(*v) for v in struct.iter_unpack("<hh", raw["VERTEXES"])]
        self.linedefs = [Linedef(*l) for l in struct.iter_unpack("<hhhhhhh", raw["LINEDEFS"])]
        self.sidedefs = [Sidedef(a, b, _name(c), _name(d), _name(e), f)
                         for a, b, c, d, e, f in struct.iter_unpack("<hh8s8s8sh", raw["SIDEDEFS"])]
        self.sectors = [Sector(a, b, _name(c), _name(d), e, f, g)
                        for a, b, c, d, e, f, g in struct.iter_unpack("<hh8s8shhh", raw["SECTORS"])]
        self.segs = [Seg(*s) for s in struct.iter_unpack("<hhhhhh", raw["SEGS"])]
        self.subsectors = [Subsector(*s) for s in struct.iter_unpack("<hh", raw["SSECTORS"])]
        self.nodes = []
        for t in struct.iter_unpack("<hhhh4h4hHH", raw["NODES"]):
            self.nodes.append(Node(t[0], t[1], t[2], t[3], (t[4:8], t[8:12]), (t[12], t[13])))

    def seg_sectors(self, seg):
        """(front_sector, back_sector or None) for a seg."""
        ld = self.linedefs[seg.linedef]
        sides = (ld.right, ld.left)
        front = self.sidedefs[sides[seg.side]].sector
        other = sides[seg.side ^ 1]
        back = self.sidedefs[other].sector if other != -1 else None
        return front, back

    def subsector_sector(self, ss):
        return self.seg_sectors(self.segs[self.subsectors[ss].first])[0]
