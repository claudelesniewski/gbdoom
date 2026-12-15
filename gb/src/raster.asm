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
    INCBIN "pattab.bin", 0, $3700   ; pages $40 + 8 s0 + s1, s0 and s1 <= 6

; Wall line marks (texture.inc) over the rastered frame: each darkens the two pixels of its
; column at its row, colour c to c - 1 (black to 1): plane 0 flips, plane 1 keeps a pixel's
; bit only where plane 0's was set. The grid's runs (grid.asm) likewise, row by row, from the
; even columns over 2 columns (GSTEP). In 40-column mode odd columns repeat the even ones' marks.
SECTION "marklines", ROMX[$7700], BANK[PATBANK]

; Column \1 (0..3) of the strip whose first byte is DE; C = MKOFS + its column.
MACRO MARKCOL
IF \1 % 2
    ldh a, [hHalf]
    and a
    jr z, .f\@
    dec c
.f\@:
ENDC
    ld h, MKN
    ld l, c
    ld a, [hl]
    cp MKR
    jr z, .none\@
    ld b, a
.m\@:
    dec b
    ld a, [bc]                  ; 2 (r - YBIAS)
    add e
    ld l, a
    adc d
    sub l
    ld h, a
    ld a, [hl+]
    or $FF ^ ($C0 >> (2 * \1))
    and [hl]
    ld [hl-], a
    ld a, [hl]
    xor $C0 >> (2 * \1)
    ld [hl], a
    ld a, b
    cp MKR
    jr nz, .m\@
.none\@:
IF \1 % 2 == 0                  ; the grid's runs: in the even columns, over 2 columns (GSTEP)
    ld h, GCN                   ; the grid's runs (grid.asm), in WRAMX bank GBANK
    ld l, c
    ld a, [hl]
    and 15
    jr z, .nor\@
    rrca
    ld b, a
    ld a, c
    sub MKOFS
    swap a
    ld l, a
    and $0F
    add HIGH(GRUNS)
    ld h, a
    ld a, l
    and $F0
    ld l, a
.r\@:
    push bc
    ld a, GBANK
    ldh [rSVBK], a
    ld a, [hl+]                 ; 2 (first row - YBIAS)
    ld b, [hl]                  ; rows
    inc l
    push hl
    add e
    ld l, a
    adc d
    sub l
    ld h, a
    ld a, [wGBk]
    ldh [rSVBK], a
.row\@:
    ld a, [hl+]
    or $FF ^ ($F0 >> (2 * \1))
    and [hl]
    ld [hl-], a
    ld a, [hl]
    xor $F0 >> (2 * \1)
    ld [hl+], a
    inc hl
    dec b
    jr nz, .row\@
    pop hl
    pop bc
    dec b
    jr nz, .r\@
.nor\@:
ENDC
IF \1 % 2
    ldh a, [hHalf]
    and a
    jr z, .g\@
    inc c
.g\@:
ENDC
    inc c
ENDM

MarkLines:
    ldh a, [rSVBK]
    ld [wGBk], a
IF DEF(STRIPS_HRAM)
    ldh a, [hStripHi]
    ld d, a
    ld e, 0
ELSE
    ld de, wStrips
ENDC
    ld c, MKOFS
.strip:
    MARKCOL 0
    MARKCOL 1
    MARKCOL 2
    MARKCOL 3
    ld a, e
    add 192
    ld e, a
    jr nc, .nc
    inc d
.nc:
    ld a, c
    cp MKOFS + NCOLS
    jp nz, .strip
    ; fall through

; Tile palettes (gbrender.Frame.attrs): wAttr[12t + k] = the hue (bits 5-7 of the shade byte) of
; the span at row 8k + 4 of render column 4t + 2, from its lists bottom up: a span from row r covers
; the tile rows from (r - 61) / 8 up to the last one not yet filled. Rows no span covers: hue 0.
AttrPass:
    ld hl, wAttr + 11           ; strip 0, tile row 11
    ld e, 2 * 2                 ; the list offset of column 4t + 2
.strip:
    ld d, HIGH(wPtr)
    ld a, [de]
    ldh [hYC], a                ; one past the bottom list's last page
    inc e
    ld a, [de]
    ldh [hYF], a                ; the top list's first page
    dec e
    ld b, 11                    ; the next tile row to fill
    ld d, LP0
    ldh a, [hYC]
    cp d
    jr nz, .ent
.totop:
    ldh a, [hYF]
    ld d, a
    cp LP0 + NE
    jr z, .rest
.ent:                           ; DE = the entry
    ld a, [de]                  ; r
    sub YBIAS - 3
    rrca
    rrca
    rrca
    and $1F                     ; its first tile row, (r - 61) / 8
    ld c, a
    ld a, b
    sub c
    jr c, .adv                  ; none
    ld c, a
    ld a, b
    sub c
    dec a
    ld b, a                     ; the next row to fill ($FF: none)
    inc c                       ; tiles
    inc e
    ld a, [de]
    dec e
    rlca
    rlca
    rlca
    and 7                       ; the hue
.s: ld [hl-], a
    dec c
    jr nz, .s
    bit 7, b
    jr nz, .sdone
.adv:
    inc d
    ldh a, [hYC]
    cp d
    jr z, .totop
    ld a, d
    cp LP0 + NE
    jr nz, .ent
.rest:
    inc b
    xor a
.r: ld [hl-], a
    dec b
    jr nz, .r
.sdone:
    ld bc, 24                   ; HL = 12t - 1: the next strip's row 11
    add hl, bc
    ld a, e
    add 8
    ld e, a
    cp 2 * NCOLS + 4
    jp nz, .strip
    ret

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
    add a                   ; (8 x: the hue in bits 5-7, for the tile palettes, goes)
    add a
    add a
ELSE
    and 7                   ; the shade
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
    add a                   ; (8 x: the hue in bits 5-7, for the tile palettes, goes)
    add a
    add a
ELSE
    and 7                   ; the shade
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
    jp MarkLines
