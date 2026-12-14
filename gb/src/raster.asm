; Strip rasteriser: per-column span lists -> 2bpp tile data.
;
; The 3D view is 20 strips of 8 pixels (4 render columns of 2 pixels each). Each strip is
; 96 rows x 2 bytes = 192 bytes of tile data, stored column-major in wStrips so it can be
; DMA'd straight into 12 consecutive VRAM tiles.
;
; A strip is produced from the bottom row upwards, one "event" per row where any of its
; four columns changes span. Between events all rows of the strip are identical except
; for the dither parity, so they are written with PUSH (4 cycles per 8-pixel row) by
; jumping into an unrolled block. BC holds the even-row pattern (C = plane 0, B = plane 1),
; DE the odd-row pattern; both come from one lookup in PatTab, indexed by the shades of
; the four columns. Interrupts must be off: SP is the write pointer.

DEF PATBANK EQU 44
SECTION "pattab", ROMX[$4000], BANK[PATBANK]
PatTab:
    INCBIN "pattab.bin"

SECTION "raster", ROM0

; Prepare the iterator of strip column \1 and load its first span (in 40-column mode, an odd
; column reads the even column's lists). The bottom list is
; read first (pages LP0 .. bottom ptr - 1), then the top list (top ptr .. LP0+NE-1).
MACRO COL_SETUP
IF \1 % 2
    ldh a, [hHalf]          ; 40-column mode: odd columns repeat the even ones
    add a
    ld b, a
    ldh a, [hX2]
    add 2 * \1
    sub b
ELSE
    ldh a, [hX2]
    add 2 * \1
ENDC
    ldh [hL + \1], a
    ld l, a
    ld h, HIGH(wPtr)
    ld a, [hl+]
    ldh [hE + \1], a
    ld b, a
    ld a, [hl-]
    ldh [hT + \1], a
    ld h, a
    ld a, b
    cp LP0
    jr z, .go\@             ; bottom list empty: start with the top list
    ld h, LP0
.go\@:
    ld a, h
    ldh [hP + \1], a
    ld a, [hl+]
    ldh [hR + \1], a
    ld a, [hl]
IF \1 % 2 == 0
    add a
    add a
    add a
ENDC
    ldh [hS + \1], a
ENDM

; Advance column \1 if its current span starts at row B (= hCur). Uses A, HL.
MACRO ADVANCE
    ldh a, [hR + \1]
    cp b
    jr nz, .skip\@
    ldh a, [hP + \1]
    inc a
    ld h, a
    ldh a, [hE + \1]
    cp h
    jr nz, .nojump\@
    ldh a, [hT + \1]
    ld h, a
.nojump\@:
    ld a, h
    ldh [hP + \1], a
    ldh a, [hL + \1]
    ld l, a
    ld a, [hl+]
    ldh [hR + \1], a
    ld a, [hl]
IF \1 % 2 == 0
    add a
    add a
    add a
ENDC
    ldh [hS + \1], a
.skip\@:
ENDM

; Rasterise strip hX (0..19) into wStrips + hX*192. Interrupts disabled, PATBANK mapped.
RasterStrip::
    ld [hSPSave], sp
    ldh a, [hX]
    ld l, a
    add a
    add a
    add a
    ldh [hX2], a
    ; SP = end of this strip's buffer = wStrips + (strip+1)*192
    ld h, 0
    inc l
    ld e, l
    ld d, h
    add hl, hl
    add hl, de              ; *3
    add hl, hl
    add hl, hl
    add hl, hl
    add hl, hl
    add hl, hl
    add hl, hl              ; *192
IF DEF(STRIPS_HRAM)
    ldh a, [hStripHi]       ; the caller picks the buffer (page-aligned)
    ld d, a
    ld e, 0
ELSE
    ld de, wStrips
ENDC
    add hl, de
    ld sp, hl
    COL_SETUP 0
    COL_SETUP 1
    COL_SETUP 2
    COL_SETUP 3
    ld a, YBIAS + NROWS
    ldh [hCur], a
RasterEvent:
    ; patterns for the current shades of the four columns
    ldh a, [hS + 0]
    ld b, a
    ldh a, [hS + 1]
    add b
    add HIGH(PatTab)
    ld h, a
    ldh a, [hS + 2]
    ld b, a
    ldh a, [hS + 3]
    add b
    ld l, a
    ld c, [hl]
    set 6, l
    ld e, [hl]
    set 7, l
    ld d, [hl]
    res 6, l
    ld b, [hl]
    ; next event row r = max(hR[0..3])
    ldh a, [hR + 0]
    ld l, a
    ldh a, [hR + 1]
    cp l
    jr c, .m1
    ld l, a
.m1:
    ldh a, [hR + 2]
    cp l
    jr c, .m2
    ld l, a
.m2:
    ldh a, [hR + 3]
    cp l
    jr c, .m3
    ld l, a
.m3:
    ldh a, [hCur]
    sub l                   ; n = cur - r rows to push
    ld h, a
    ld a, l
    ldh [hCur], a
    bit 0, a
    jr nz, .odd
    ld a, LOW(PushEvenEnd)
    sub h
    ld l, a
    ld a, HIGH(PushEvenEnd)
    sbc 0
    ld h, a
    jp hl
.odd:
    ld a, LOW(PushOddEnd)
    sub h
    ld l, a
    ld a, HIGH(PushOddEnd)
    sbc 0
    ld h, a
    jp hl
RasterPushed:
    ldh a, [hCur]
    cp YBIAS
    jp z, .done
    ld b, a
    ADVANCE 0
    ADVANCE 1
    ADVANCE 2
    ADVANCE 3
    jp RasterEvent
.done:
    ld hl, hSPSave
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    ld sp, hl
    ret

SECTION "pushblocks", ROM0
PushEven:                   ; ends with the even pattern (BC)
REPT NROWS / 2
    push de
    push bc
ENDR
PushEvenEnd:
    jp RasterPushed
PushOdd:                    ; ends with the odd pattern (DE)
REPT NROWS / 2
    push bc
    push de
ENDR
PushOddEnd:
    jp RasterPushed

; Rasterise all 20 strips.
; Strips go from the highest address down, so with interrupts enabled an interrupt's pushes
; land only on bytes not written yet. RasterFrameEI needs 32 free bytes below the buffer.
RasterFrame::
    di
RasterFrameEI::
    ld a, PATBANK
    ld [rROMB0], a
    ld a, NCOLS / 4 - 1
.s: ldh [hX], a
    call RasterStrip
    ldh a, [hX]
    sub 1
    jr nc, .s
    ret
