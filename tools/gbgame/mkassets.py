"""Assets for the game ROM.
font.bin: HUD tiles, two sets of 16 (VRAM bank 0 and 1, tile indices 240-255). Bank 0 holds
          what changes at run time (digits, sign), bank 1 the fixed labels.
complete.bin: the HUD's rows 2-4 once the level is done ("E1M1 COMPLETE", "TIME m:ss",
          "ITEMS nn/nn"), each as 20 tile indices then 20 attributes; the digits are filled in
          at run time.
sin.bin:  320 signed 16-bit entries, round(256 * sin(2 pi i / 256)); cos(i) = entry i + 64.
bob.bin:  320 signed bytes, round(8 * sin(2 pi i / 256)): the weapon's bob at full amplitude.
usage: mkassets.py OUTDIR"""
import math
import os
import struct
import sys

G = {
    " ": [], "0": ["01110", "10001", "10011", "10101", "11001", "10001", "01110"],
    "1": ["00100", "01100", "00100", "00100", "00100", "00100", "01110"],
    "2": ["01110", "10001", "00001", "00110", "01000", "10000", "11111"],
    "3": ["11110", "00001", "00001", "01110", "00001", "00001", "11110"],
    "4": ["00010", "00110", "01010", "10010", "11111", "00010", "00010"],
    "5": ["11111", "10000", "11110", "00001", "00001", "10001", "01110"],
    "6": ["00110", "01000", "10000", "11110", "10001", "10001", "01110"],
    "7": ["11111", "00001", "00010", "00100", "01000", "01000", "01000"],
    "8": ["01110", "10001", "10001", "01110", "10001", "10001", "01110"],
    "9": ["01110", "10001", "10001", "01111", "00001", "00010", "01100"],
    ".": ["", "", "", "", "", "01100", "01100"],
    "%": ["11001", "11010", "00010", "00100", "01000", "01011", "10011"],
    "H": ["10001", "10001", "10001", "11111", "10001", "10001", "10001"],
    "F": ["11111", "10000", "10000", "11110", "10000", "10000", "10000"],
    "P": ["11110", "10001", "10001", "11110", "10000", "10000", "10000"],
    "S": ["01111", "10000", "10000", "01110", "00001", "00001", "11110"],
    "X": ["10001", "10001", "01010", "00100", "01010", "10001", "10001"],
    "Y": ["10001", "10001", "01010", "00100", "00100", "00100", "00100"],
    "G": ["01110", "10001", "10000", "10111", "10001", "10001", "01111"],
    "B": ["11110", "10001", "10001", "11110", "10001", "10001", "11110"],
    "D": ["11100", "10010", "10001", "10001", "10001", "10010", "11100"],
    "O": ["01110", "10001", "10001", "10001", "10001", "10001", "01110"],
    "M": ["10001", "11011", "10101", "10101", "10001", "10001", "10001"],
    "E": ["11111", "10000", "10000", "11110", "10000", "10000", "11111"],
    "C": ["01110", "10001", "10000", "10000", "10000", "10001", "01110"],
    "A": ["01110", "10001", "10001", "11111", "10001", "10001", "10001"],
    "T": ["11111", "00100", "00100", "00100", "00100", "00100", "00100"],
    "I": ["01110", "00100", "00100", "00100", "00100", "00100", "01110"],
    "L": ["10000", "10000", "10000", "10000", "10000", "10000", "11111"],
    "N": ["10001", "11001", "10101", "10011", "10001", "10001", "10001"],
    ":": ["", "01100", "01100", "", "01100", "01100", ""],
    "/": ["00001", "00010", "00010", "00100", "01000", "01000", "10000"],
}
BANK0 = ["border", " ", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", ".", "%", ":", "/"]
BANK1 = ["F", "P", "S", "H", "A", "T", "I", "L", "O", "M", "E", "1", "C", "N", "D", " "]


def hud_row(text):
    """Tile indices and attributes (palette 1, over sprites; bank 1 for letters) for a HUD row."""
    tiles, attrs = bytearray(), bytearray()
    for ch in text.ljust(20):
        if ch in BANK0[1:]:
            tiles.append(240 + BANK0.index(ch, 1))
            attrs.append(0x81)
        else:
            tiles.append(240 + BANK1.index(ch))
            attrs.append(0x89)
    return bytes(tiles + attrs)


def tile(ch):
    out = bytearray()
    if ch == "border":
        for r in range(8):
            out += bytes((0, 0xFF)) if r == 1 else bytes((0xFF, 0))   # colour 2 line on colour 1
        return out
    rows = [""] + G[ch] + [""]
    for r in range(8):
        bits = rows[r] if r < len(rows) else ""
        v = 0
        for i, b in enumerate(bits):
            if b == "1":
                v |= 0x80 >> (i + 1)
        out += bytes((0xFF, v))                                      # colour 3 on colour 1
    return out


os.makedirs(sys.argv[1], exist_ok=True)
with open(os.path.join(sys.argv[1], "font.bin"), "wb") as f:
    for ch in BANK0 + BANK1:
        f.write(tile(ch))
with open(os.path.join(sys.argv[1], "complete.bin"), "wb") as f:
    f.write(hud_row(" E1M1 COMPLETE") + hud_row(" TIME 0:00") + hud_row(" ITEMS 00/00"))
with open(os.path.join(sys.argv[1], "sin.bin"), "wb") as f:
    for i in range(320):
        f.write(struct.pack("<h", round(256 * math.sin(2 * math.pi * i / 256))))
with open(os.path.join(sys.argv[1], "bob.bin"), "wb") as f:
    f.write(bytes(round(8 * math.sin(2 * math.pi * i / 256)) & 0xFF for i in range(320)))
