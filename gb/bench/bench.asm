; Benchmark / unit-test ROM: the renderer's core routines, called individually from
; tools/gbasm/bench.py (cycle-counting simulator) or run as a demo frame in PyBoy.
INCLUDE "hardware.inc"
INCLUDE "layout.inc"
INCLUDE "lookup.inc"

SECTION "entry", ROM0[$0100]
    nop
    jp Start

SECTION "main", ROM0[$0150]
Start:
    di
    ld sp, wStackTop
.halt:
    halt
    jr .halt

INCLUDE "hram.asm"
INCLUDE "vertex.asm"
INCLUDE "column.asm"
INCLUDE "raster.asm"
INCLUDE "tables.asm"
