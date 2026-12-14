"""Write a copy of an IWAD whose E1M1 map lumps come from another WAD's map, e.g. the console
E1M1 of squashware (github.com/fragglet/squashware, levels/e1m1.wad, whose map is named MAP01).
Every other lump is kept, so the rest of the build reads the result as it reads DOOM1.WAD.

usage: wadswap.py IWAD PWAD PWAD_MAP OUT
"""
import struct
import sys

MAPLUMPS = 10                            # THINGS .. BLOCKMAP after the map's marker


def read(path):
    data = open(path, "rb").read()
    ident, n, off = struct.unpack_from("<4sii", data, 0)
    lumps = []
    for i in range(n):
        pos, size, name = struct.unpack_from("<ii8s", data, off + 16 * i)
        lumps.append([name.rstrip(b"\0"), data[pos:pos + size]])
    return ident, lumps


def main():
    ident, a = read(sys.argv[1])
    _, b = read(sys.argv[2])
    ia = [n for n, _ in a].index(b"E1M1")
    ib = [n for n, _ in b].index(sys.argv[3].encode())
    for k in range(1, MAPLUMPS + 1):
        assert a[ia + k][0] == b[ib + k][0], (a[ia + k][0], b[ib + k][0])
        a[ia + k][1] = b[ib + k][1]
    out, dirs = bytearray(12), b""
    for name, data in a:
        dirs += struct.pack("<ii8s", len(out), len(data), name)
        out += data
    struct.pack_into("<4sii", out, 0, ident, len(a), len(out))
    open(sys.argv[4], "wb").write(bytes(out) + dirs)


if __name__ == "__main__":
    main()
