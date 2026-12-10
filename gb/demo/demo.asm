; Display skeleton: shows E1M1 views on a GBC through the real span-list rasteriser.
;
; The views are rendered offline by tools/refrender and packed by tools/gbasm/mkframes.py
; as the span lists the GBC column loops would produce. For each view the ROM loads the
; lists, times RasterFrame with the hardware timer, copies the 160x96 tile buffer into the
; back VRAM bank with general-purpose DMA during VBlank and flips the BG map.
;
; Screen: 3D view = BG map rows 0-11 (20x12 tiles, tile index = strip*12 + row, i.e. the
; column-major strip buffer DMA'd as is). Map $9800 shows tiles from VRAM bank 0, map
; $9C00 the same indices from bank 1: flipping LCDC bit 3 swaps buffers. Rows 12-17: HUD.
INCLUDE "hardware.inc"
INCLUDE "layout.inc"

DEF FRAMEBANK EQU 45
DEF wTicks    EQU wMisc      ; per view: raster time in timer ticks (256 M-cycles each)
DEF HUDTILE   EQU 240

MACRO RGB
    dw (\1 >> 3) | ((\2 >> 3) << 5) | ((\3 >> 3) << 10)
ENDM

SECTION "entry", ROM0[$0100]
    nop
    jp Start

SECTION "main", ROM0[$0150]
Start:
    di
    ld sp, wStackTop
    call DoubleSpeed
    ld a, 1
    ldh [rSVBK], a
    call WaitVBlank
    xor a
    ldh [rLCDC], a
    ; palettes: 0 = view, 1 = HUD
    ld a, BCPSF_AUTOINC
    ldh [rBCPS], a
    ld hl, Palettes
    ld b, 16
.pal:
    ld a, [hl+]
    ldh [rBCPD], a
    dec b
    jr nz, .pal
    ; clear both VRAM banks
    ld a, 1
    call ClearVRAM
    xor a
    call ClearVRAM
    ; HUD tile: colour 1 with a dark top line
    ld hl, $8000 + HUDTILE * 16
    xor a
    ld [hl+], a
    ld [hl+], a
    ld b, 15                ; ... and tile HUDTILE+1 solid colour 1
.hud:
    ld a, $FF
    ld [hl+], a
    xor a
    ld [hl+], a
    dec b
    jr nz, .hud
    ; tile maps (bank 0) and attributes (bank 1)
    xor a
    ldh [rVBK], a
    ld hl, $9800
    call MapIndices
    ld hl, $9C00
    call MapIndices
    ld a, 1
    ldh [rVBK], a
    ld hl, $9800
    ld b, 0                 ; view tiles from bank 0
    call MapAttrs
    ld hl, $9C00
    ld b, $08               ; view tiles from bank 1
    call MapAttrs
    xor a
    ldh [rVBK], a
    ldh [hBuf], a
    ldh [hView], a
    ldh [rTMA], a
    ld a, %100              ; timer on, 4096 Hz (8192 Hz in double speed)
    ldh [rTAC], a
    ld a, LCDCF_ON | LCDCF_BGON | LCDCF_BG8000
    ldh [rLCDC], a

MainLoop:
    ; load the view's span lists
    ld a, FRAMEBANK
    ld [rROMB0], a
    ldh a, [hView]
    add a
    ld l, a
    ld h, 0
    ld de, ViewTable
    add hl, de
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    call LoadFrame
    ; rasterise and time it
    xor a
    ldh [rTIMA], a
    call RasterFrame
    ldh a, [rTIMA]
    ld b, a
    ldh a, [hView]
    ld l, a
    ld h, HIGH(wTicks)
    ld a, l
    add LOW(wTicks)
    ld l, a
    ld [hl], b
    ; DMA into the back buffer's VRAM bank, then flip at the next VBlank
    ldh a, [hBuf]
    xor 1
    ldh [rVBK], a
    call CopyStrips
    call WaitVBlank
    ldh a, [hBuf]
    xor 1
    ldh [hBuf], a
    ld a, LCDCF_ON | LCDCF_BGON | LCDCF_BG8000
    jr z, .front0
    or LCDCF_BG9C00
.front0:
    ldh [rLCDC], a
    ; hold the view for a while
    ld b, 40
.hold:
    call WaitVBlank
    call WaitNotVBlank
    dec b
    jr nz, .hold
    ldh a, [hView]
    inc a
    cp NVIEWS
    jr nz, .next
    xor a
.next:
    ldh [hView], a
    jp MainLoop

; HL = view blob -> span lists (each column as a top list, top entry first)
LoadFrame:
    ld c, 0
.col:
    ld a, [hl+]
    ld b, a
    ld d, LP0 + NE
.e:
    dec d
    ld e, c
    ld a, [hl+]
    ld [de], a
    inc e
    ld a, [hl+]
    ld [de], a
    dec b
    jr nz, .e
    push hl
    ld h, HIGH(wPtr)
    ld l, c
    ld [hl], LP0
    inc l
    ld [hl], d
    pop hl
    inc c
    inc c
    ld a, c
    cp 2 * NCOLS
    jr nz, .col
    ret

; GDMA the 3840-byte strip buffer to $8000 of the selected VRAM bank, in two VBlanks.
CopyStrips:
    call WaitVBlank
    ld hl, wStrips
    ld de, $8000
    call Gdma120
    call WaitNotVBlank
    call WaitVBlank
    ld hl, wStrips + 1920
    ld de, $8000 + 1920
    ; fall through
Gdma120:                    ; 120 blocks of 16 bytes from HL to DE
    ld a, h
    ldh [rHDMA1], a
    ld a, l
    ldh [rHDMA2], a
    ld a, d
    ldh [rHDMA3], a
    ld a, e
    ldh [rHDMA4], a
    ld a, 119
    ldh [rHDMA5], a
    ret

; A = VRAM bank to clear
ClearVRAM:
    ldh [rVBK], a
    ld hl, $8000
    ld bc, $2000
.c: xor a
    ld [hl+], a
    dec bc
    ld a, b
    or c
    jr nz, .c
    ret

; HL = map; rows 0-11 get strip-major view tile indices, rows 12-17 the HUD tile
MapIndices:
    ld c, 0                 ; row
.row:
    ld b, 0                 ; column
    ld a, c
    cp 12
    jr nc, .hudrow
    ld e, c                 ; index = col*12 + row
.v: ld a, e
    ld [hl+], a
    add 12
    ld e, a
    inc b
    ld a, b
    cp 20
    jr nz, .v
    jr .rowend
.hudrow:
    ld a, HUDTILE
    jr z, .top              ; row 12: border tile
    inc a
.top:
    ld b, 20
.h: ld [hl+], a
    dec b
    jr nz, .h
.rowend:
    ld de, 32 - 20
    add hl, de
    inc c
    ld a, c
    cp 18
    jr nz, .row
    ret

; HL = map (VBK=1), B = attribute for view rows; HUD rows use palette 1, bank 0
MapAttrs:
    ld c, 0
.row:
    ld e, 20
    ld a, c
    cp 12
    ld a, b
    jr c, .a
    ld a, 1
.a: ld [hl+], a
    dec e
    jr nz, .a
    ld de, 32 - 20
    add hl, de
    inc c
    ld a, c
    cp 18
    jr nz, .row
    ret

WaitVBlank:
    ldh a, [rLY]
    cp 144
    jr nz, WaitVBlank
    ret

WaitNotVBlank:
    ldh a, [rLY]
    cp 144
    jr z, WaitNotVBlank
    ret

DoubleSpeed:
    ldh a, [rKEY1]
    bit 7, a
    ret nz
    ld a, 1
    ldh [rKEY1], a
    xor a
    ldh [rIE], a
    ld a, $30
    ldh [rP1], a
    stop
    ret

Palettes:
    RGB 16, 12, 8
    RGB 92, 66, 42
    RGB 168, 136, 96
    RGB 236, 214, 172
    RGB 40, 40, 40
    RGB 120, 24, 16
    RGB 200, 160, 40
    RGB 255, 255, 255

INCLUDE "frames.inc"

SECTION "frames", ROMX[$4000], BANK[FRAMEBANK]
Frames:
    INCBIN "frames.bin"

INCLUDE "hram.asm"
INCLUDE "raster.asm"

SECTION "demo hram", HRAM
hBuf:   ds 1
hView:  ds 1
