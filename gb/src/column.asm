; Column loops: turn a wall range into per-column span-list entries.
;
; The bottom list holds spans emitted from the bottom of the window upwards (floors,
; lower walls); the top list holds spans emitted from the top downwards (ceilings, upper
; walls, solid walls). Reading bottom list then top list in page order visits the spans
; of a column from the bottom of the screen to the top, as the strip rasteriser wants.
; An entry is (first row of the span, biased; shade 0..6).

SECTION "column", ROM0

; A = row of edge \1 (0 top, 1 bottom, 2 back top, 3 back bottom) at the current column.
; Fast: 8.8 in HRAM (hTopF + 4*\1). Slow (\2 = 1): 16.8 in wSE + 6*\1, saturated to 0..255.
MACRO EROW
IF \2
    ld a, [wSE + 6 * \1 + 2]
    and a
    jr z, .mid\@
    rla
    sbc a
    cpl
    jr .done\@
.mid\@:
    ld a, [wSE + 6 * \1 + 1]
.done\@:
ELSE
    ldh a, [hTopF + 4 * \1 + 1]
ENDC
ENDM

; Advance edge \1 by one column. \3 = 1: H is already right (an ESTEP came before).
MACRO ESTEP
IF \2
IF _NARG > 2
    ld l, LOW(wSE + 6 * \1)
ELSE
    ld hl, wSE + 6 * \1
ENDC
    ld a, [wSE + 6 * \1 + 3]
    add [hl]
    ld [hl+], a
    ld a, [wSE + 6 * \1 + 4]
    adc [hl]
    ld [hl+], a
    ld a, [wSE + 6 * \1 + 5]
    adc [hl]
    ld [hl], a
ELSE
IF _NARG > 2
    STEP88 hTopF + 4 * \1, 1
ELSE
    STEP88 hTopF + 4 * \1, 0
ENDC
ENDC
ENDM

; Step the 8.8 value at HRAM \1 by the 8.8 step stored right after it (\2: H = $FF already).
MACRO STEP88
IF \2
    ld l, LOW(\1)
ELSE
    ld hl, \1
ENDC
    ldh a, [\1 + 2]
    add [hl]
    ld [hl+], a
    ldh a, [\1 + 3]
    adc [hl]
    ld [hl], a
ENDM


; Append to the top list of column C/2: row in B, shade in HRAM \1. If the entry above
; has the same shade the span just continues. When the column's slots are full the
; entry is dropped (the span above extends down). Destroys A, HL.
MACRO TOP_EMIT
    ld h, HIGH(wPtr)
    ld l, c
    ld a, [hl+]             ; next free bottom page
    ld h, [hl]              ; last top page; HL -> its shade
    cp h                    ; full when the lists meet
    jr nc, .done\@
    ldh a, [\1]
    cp [hl]
    jr z, .done\@
    dec h
    ld [hl], a
    dec l
    ld [hl], b
    ld a, h
    ld h, HIGH(wPtr)
    inc l
    ld [hl], a
.done\@:
ENDM

; Append to the bottom list of column C/2: row in B, shade in HRAM \1. If the entry
; below has the same shade it is extended upwards instead. Destroys A, HL.
MACRO BOT_EMIT
    ld h, HIGH(wPtr)
    ld l, c
    ld a, [hl+]             ; next free bottom page
    ld h, [hl]              ; last top page
    cp h
    jr nc, .done\@          ; full
    ld h, a
    dec h                   ; previous bottom entry (page LP0-1 = wClip when empty)
    ldh a, [\1]
    cp [hl]
    jr nz, .new\@
    dec l
    ld [hl], b              ; same shade: move its first row up
    jr .done\@
.new\@:
    inc h
    ld [hl], a
    dec l
    ld [hl], b
    inc h
    ld a, h
    ld h, HIGH(wPtr)
    ld [hl], a
.done\@:
ENDM

; Solid wall over columns hX .. hXEnd-1 (\1 = slow: 24-bit edges in wSE; \2 = with wall lines,
; in TEXCODE: texture.asm).
; Edges: rows (8.8 fast / 16.8 slow, biased) of the ceiling and floor edges at the first
; column plus per-column steps; hShadeC/W/F: shades.
MACRO WALL_LOOP
    ldh a, [hXEnd]
    add a
    ldh [hXEnd2], a
    ldh a, [hX]
    add a
    ld c, a                 ; C = 2x
.col\@:
    ld h, HIGH(wClip)
    ld l, c
    ld a, [hl+]
    ld d, a                 ; D = t
    ld e, [hl]              ; E = b
    ld a, e
    cp d
    jp c, .next\@             ; column already closed
    ; yc = clamp(topF, t, b+1)
    EROW 0, \1
    cp d
    jr nc, .yc_lo_ok\@
    ld a, d
.yc_lo_ok\@:
    ld b, a
    ld a, e
    inc a
    cp b
    jr nc, .yc_hi_ok\@
    ld b, a
.yc_hi_ok\@:
    ld a, b
    ldh [hYC], a
    ; ceiling span [t, yc-1]
    cp d
    jr z, .noceil\@
    ld b, d
    TOP_EMIT hShadeC
.noceil\@:
    ; yf = clamp(botF, t-1, b)
    EROW 1, \1
    cp e
    jr c, .yf_hi_ok\@
    ld a, e
.yf_hi_ok\@:
    ld b, a
    ld a, d
    dec a
    cp b
    jr c, .yf_lo_ok\@
    ld b, a
.yf_lo_ok\@:
    ld a, [wGOn]                ; floor and ceiling grid lines (grid.asm)
    and a
    call nz, GridGate
    ld a, b
    ldh [hYF], a
    ; wall span [yc, yf] (B = yf)
    ldh a, [hYC]
    dec a
    cp b
    jr nc, .nowall\@          ; yc-1 >= yf  <=>  yc > yf
IF \2
    ld a, b
    ldh [hMY1], a
    ldh a, [hYC]
    ld b, a
IF \1
    call LSpanS1
ELSE
    call LSpanF1
ENDC
ELSE
    inc a
    ld b, a
    TOP_EMIT hShadeW
ENDC
.nowall\@:
    ; floor span [yf+1, b]
    ldh a, [hYF]
    cp e
    jr z, .nofloor\@
    inc a
    ld b, a
    BOT_EMIT hShadeF
.nofloor\@:
    ; close the column
    ld h, HIGH(wClip)
    ld l, c
    ld [hl], $FF
    inc l
    ld [hl], 0
.next\@:
    ESTEP 0, \1
    ESTEP 1, \1, 1
    ldh a, [hStr2]
    add c
    ld c, a
    ldh a, [hXEnd2]
    cp c
    jp nz, .col\@
    ret
ENDM

DrawWall::
    WALL_LOOP 0, 0
DrawWallS::
    WALL_LOOP 1, 0



; Portal column loop body, specialised by \1 = has upper wall, \2 = has lower wall, \3 = slow,
; \4 = with wall lines (in TEXCODE: texture.asm).
; As DrawWall, plus the back sector's edges (hBTopF/hBBotF, steps hBTopS/hBBotS stored
; right after them). Leaves the narrowed window in wClip and the first/last open column
; in hFirst/hLast for the recursion.
MACRO PORTAL_LOOP
    ldh a, [hXEnd]
    add a
    ldh [hXEnd2], a
    ldh a, [hX]
    add a
    ld c, a
    ld a, $FF
    ldh [hFirst], a
.col\@:
    ld h, HIGH(wClip)
    ld l, c
    ld a, [hl+]
    ld d, a                 ; D = t
    ld e, [hl]              ; E = b
    ld a, e
    cp d
    jp c, .next\@
    ; yc = clamp(topF, t, b+1)
    EROW 0, \3
    cp d
    jr nc, .a\@
    ld a, d
.a\@:
    ld b, a
    ld a, e
    inc a
    cp b
    jr nc, .b\@
    ld b, a
.b\@:
    ld a, b
    ldh [hYC], a
    ; ceiling [t, yc-1]
    cp d
    jr z, .noceil\@
    ld b, d
    TOP_EMIT hShadeC
.noceil\@:
    ; yf = clamp(botF, t-1, b)
    EROW 1, \3
    cp e
    jr c, .c\@
    ld a, e
.c\@:
    ld b, a
    ld a, d
    dec a
    cp b
    jr c, .d\@
    ld b, a
.d\@:
    ld a, [wGOn]
    and a
    call nz, GridGate
    ld a, b
    ldh [hYF], a
    ; floor [yf+1, b]
    cp e
    jr z, .nofloor\@
    inc a
    ld b, a
    BOT_EMIT hShadeF
.nofloor\@:
    ldh a, [hYC]
    ld d, a                 ; window is now [yc, yf]
    ldh a, [hYF]
    ld e, a
IF \1
    ; ybc = clamp(btopF, nt, nb+1); upper wall [nt, ybc-1]
    EROW 2, \3
    cp d
    jr nc, .e\@
    ld a, d
.e\@:
    ld b, a
    ld a, e
    inc a
    cp b
    jr nc, .f\@
    ld b, a
.f\@:
    ld a, b
    cp d
    jr z, .noup\@
    ld b, d
    ld d, a                 ; nt = ybc
IF \4
    dec a
    ldh [hMY1], a
IF \3
    call LSpanSU
ELSE
    call LSpanFU
ENDC
ELSE
    TOP_EMIT hShadeW
ENDC
.noup\@:
ENDC
IF \2
    ; ybf = clamp(bbotF, nt-1, nb); lower wall [ybf+1, nb]
    EROW 3, \3
    cp e
    jr c, .g\@
    ld a, e
.g\@:
    ld b, a
    ld a, d
    dec a
    cp b
    jr c, .h\@
    ld b, a
.h\@:
    ld a, b
    cp e
    jr z, .nolow\@
IF \4
    ld h, a
    ld a, e
    ldh [hMY1], a
    ld a, h
ENDC
    ld e, a                 ; nb = ybf
    inc a
    ld b, a
IF \4
IF \3
    call LSpanSL
ELSE
    call LSpanFL
ENDC
ELSE
    BOT_EMIT hShadeL
ENDC
.nolow\@:
ENDC
    ld h, HIGH(wClip)
    ld l, c
    ld [hl], d
    inc l
    ld [hl], e
    ld a, e
    cp d
    jr c, .next\@           ; closed
    ld a, c
    ldh [hLast], a
    ldh a, [hFirst]
    inc a
    jr nz, .next\@
    ld a, c
    ldh [hFirst], a
.next\@:
    ESTEP 0, \3
    ESTEP 1, \3, 1
IF \1
    ESTEP 2, \3, 1
ENDC
IF \2
    ESTEP 3, \3, 1
ENDC
    ldh a, [hStr2]
    add c
    ld c, a
    ldh a, [hXEnd2]
    cp c
    jp nz, .col\@
    ret
ENDM

DrawPortal::                ; no upper or lower wall
    PORTAL_LOOP 0, 0, 0, 0
DrawPortalU::               ; upper wall only
    PORTAL_LOOP 1, 0, 0, 0
DrawPortalL::               ; lower wall only
    PORTAL_LOOP 0, 1, 0, 0
DrawPortalUL::              ; both
    PORTAL_LOOP 1, 1, 0, 0
DrawPortalS::               ; slow (24-bit edge) variants
    PORTAL_LOOP 0, 0, 1, 0
DrawPortalUS::
    PORTAL_LOOP 1, 0, 1, 0
DrawPortalLS::
    PORTAL_LOOP 0, 1, 1, 0
DrawPortalULS::
    PORTAL_LOOP 1, 1, 1, 0
