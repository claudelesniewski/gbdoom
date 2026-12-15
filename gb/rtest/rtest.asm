; Test ROM for the renderer: RenderView and RasterFrame are called from tools/gbasm/rbench.py.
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
INCLUDE "tables.asm"
INCLUDE "vertex.asm"
INCLUDE "column.asm"
INCLUDE "raster.asm"
INCLUDE "render.asm"
INCLUDE "grid.asm"

SECTION "map", ROMX[$4000], BANK[MAPBANK]
    INCBIN "map.bin"
