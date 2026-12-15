; Wall lines and seams (tools/gbmodel/texstyle.py; the spec is gbrender.Renderer.part_lines,
; part_seams and wall_span, and Frame.cimage).
;
; A wall part's lines are horizontal rows of its texture, at fixed fractions f/32 of the part
; (top down), so on screen each is at r = yt + round(f d / 32) between the part's top and
; bottom edges (d = yb - yt): no extra edges, and stepping is free. They are not span-list
; entries: the column loops store their rows as marks (texture.inc), and MarkLines darkens
; those pixels after the raster. Its seams are columns drawn LDARK shades darker.
;
; TEXBANK holds the lists (tools/gbmodel/mkmap.py build_tex), a slot per piece at the piece
; record's own address (so a piece's slot is hPPtr - 10 with TEXBANK mapped) and the setup
; code. A slot: pointers to part 1's lines, part 1's seams, part 2's lines, part 2's seams
; (0: none), then nonzero if any. Part 1 is a wall's mid texture or a portal's upper one (a
; closed door is drawn as a wall with it), part 2 a portal's lower one. A line list: (TMULPG
; + f, thr) pairs by f, then 0. A seam list: (d, thr) by d (distance along the piece, 2
; bytes), then $FFFF. An entry is used while the piece's depth bucket is <= thr.
;
; Setup (TexHook, TexSetup) runs after the piece's edges are made, before the fast-path test:
; the lines kept (at most MAXL in all, part 1's first) and the seam columns. The column loops
; in TEXCODE draw a part's span with LSpan*.

SECTION "texture hooks", ROM0

; After MakeEdge 0 and 1 in DoPiece: the walls' hues (slot + 9: part 1 << 5 | part 2) into
; hShadeW and hShadeL, then the piece's lines and seams, wTexd = 1 if any. Uses BC, E.
TexHook:
    xor a
    ld [wTexd], a
    ld a, TEXBANK
    ld [rROMB0], a
    ldh a, [hPPtr]              ; slot + 9 = hPPtr - 1
    sub 1
    ld l, a
    ldh a, [hPPtr + 1]
    sbc 0
    ld h, a
    ld a, [hl-]
    ld b, a
    and $E0
    ld c, a
    ldh a, [hShadeW]
    ld e, a
    or c
    ldh [hShadeW], a
    ld a, b
    swap a
    add a
    and $E0
    or e
    ldh [hShadeL], a
    ld a, [hl]
    and a
    ret z
    jp TexSetup

; Lookups for the setup code in TEXBANK, mapping it back after.
LogCosT:
    call LogCos
    jr TexBank
Exp24T:
    call Exp24
    jr TexBank
LogT:                           ; DE = LOG[HL]
    LOOKUP64 LOG_LO, LOG_HI, e, d
    jr TexBank
AtanT:                          ; DE = ATAN[HL], HL < $8000
    LOOKUP32 ATAN_LO, ATAN_HI, e, d
    jr TexBank
ScolT:                          ; A = SCREENCOL column of HL < $4000
    ldh a, [hHalf]
    add SCOL_BANK
    ld [rROMB0], a
    set 6, h
    ld a, [hl]
TexBank:
    push af
    ld a, TEXBANK
    ld [rROMB0], a
    pop af
    ret



SECTION "texture lists", ROMX[TLISTS], BANK[TEXBANK]
    INCBIN "texlists.bin"
SECTION "texture slots", ROMX[$5300], BANK[TEXBANK]
    INCBIN "texslots.bin"

SECTION "texture setup", ROMX[TSETUP], BANK[TEXBANK]

TexSetup:
    ldh a, [hShadeW]            ; seams: LDARK shades darker, or lighter on dark walls
    and 7
    sub LDARK
    jr nc, .dk
    add 2 * LDARK
.dk:
    ld b, a
    ldh a, [hShadeL]
    and $E0
    or b
    ldh [hShDL], a
    ldh a, [hShadeW]
    and $E0
    or b
    ldh [hShD], a
    xor a
    ld [wCnt], a
    ld [wSaOk], a
    ld [wLF1], a
    ld [wLF2], a
    dec a
    ld [wSeam1], a
    ld [wSeam2], a
    ld a, LOW(wSeam1)
    ld [wSP1], a
    ld a, LOW(wSeam2)
    ld [wSP2], a
    ldh a, [hPPtr]
    sub 10
    ld l, a
    ldh a, [hPPtr + 1]
    sbc 0
    ld h, a
    ld de, wP1
    REPT 8
    ld a, [hl+]
    ld [de], a
    inc e
    ENDR
    ; part 1: a wall (or closed door), or a portal's upper wall
    ldh a, [hPFlags]
    and 3
    jr z, .p1
    ld a, [wVar]
    rra
    jr nc, .p2
.p1:
    ld hl, wP1
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    or h
    ld de, wLF1
    call nz, FiltLines
    ld hl, wP1 + 2
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    or h
    jr z, .p2
    ld a, LOW(wSeam1)
    ld [wDst], a
    call Seams
.p2:
    ldh a, [hPFlags]            ; part 2: a portal's lower wall
    and 3
    jr z, .parts
    ld a, [wVar]
    and 2
    jr z, .parts
    ld hl, wP1 + 4
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    or h
    ld de, wLF2
    call nz, FiltLines
    ld hl, wP1 + 6
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    or h
    jr z, .parts
    ld a, LOW(wSeam2)
    ld [wDst], a
    call Seams
.parts:
    ld a, [wSeam1]
    ldh [hNS1], a
    ld a, [wSeam2]
    ldh [hNS2], a
    ld a, [wCnt]
    ld b, a
    ld a, [wSeam1]              ; both seam lists empty: $FF & $FF
    ld c, a
    ld a, [wSeam2]
    and c
    inc a
    or b
    ret z
    ld a, 1
    ld [wTexd], a
    ret

; Copy the lines at HL kept at this depth to DE (then 0), while wCnt < MAXL.
FiltLines:
    ld a, [wBucket]
    ld c, a
.l:
    ld a, [hl+]
    and a
    jr z, .end
    ld b, a
    ld a, [hl+]                 ; thr
    cp c
    jr c, .l
    ld a, [wCnt]
    cp MAXL
    jr nc, .end
    inc a
    ld [wCnt], a
    ld a, b
    ld [de], a
    inc e
    jr .l
.end:
    xor a
    ld [de], a
    ret

; The columns (2 x, at most NSEAM, then $FF) of the seams at HL kept at this depth, to wDst.
Seams:
    ld a, [wSaOk]
    and a
    call z, SAlong
    xor a
    ld [wSCnt], a
    dec a
    ld [wLast], a
.s:
    ld a, [hl+]
    ld e, a
    ld a, [hl+]
    cp $FF
    jr z, .end
    ld d, a
    ld a, [wBucket]
    ld c, a
    ld a, [hl+]                 ; thr
    cp c
    jr c, .s
    ld a, e
    ld [wD], a
    ld a, d
    ld [wD + 1], a
    push hl
    call SeamCol
    pop hl
    jr c, .end                  ; right of the range: so are the rest
    jr z, .s
    ld a, b
    add a
    ld b, a
    ld a, [wLast]
    cp b
    jr z, .s
    ld a, b
    ld [wLast], a
    ld a, [wDst]
    ld e, a
    inc a
    ld [wDst], a
    ld d, HIGH(wSeam1)
    ld a, b
    ld [de], a
    ld a, [wSCnt]
    inc a
    ld [wSCnt], a
    cp NSEAM
    jr nz, .s
.end:
    ld a, [wDst]
    ld e, a
    ld d, HIGH(wSeam1)
    ld a, $FF
    ld [de], a
    ret

; wSa = the piece start's along-line coordinate from the foot of the perpendicular,
; round(dist(a) cos(theta_a - phi)). Keeps HL.
SAlong:
    push hl
    ld a, 1
    ld [wSaOk], a
    ld hl, hPPhi
    ld a, [wTA]
    sub [hl]
    ld e, a
    inc l
    ld a, [wTA + 1]
    sbc [hl]
    ld d, a
    call LogCosT
    and a
    jr z, .zero
    push af
    ld a, [wLA]
    ld l, a
    ld a, [wLA + 1]
    add $80
    ld h, a
    SATADD
    call Exp24T                 ; CDE (16.8)
    ld a, e
    add $80
    ld a, d
    adc 0
    ld e, a
    ld a, c
    adc 0
    ld d, a
    pop af
    inc a
    jr nz, .put                 ; sign 1
    xor a
    sub e
    ld e, a
    sbc a
    sub d
    ld d, a
    jr .put
.zero:
    ld de, 0
.put:
    ld a, e
    ld [wSa], a
    ld a, d
    ld [wSa + 1], a
    pop hl
    ret

; The column of the seam at distance wD along the piece: B = column and NZ, NC; Z: skip it (off
; the screen on the left, or left of wC1); C: stop (off the screen on the right, or at or right
; of wC2).
SeamCol:
    ld a, [wSa]                 ; sq = sa + d
    ld hl, wD
    add [hl]
    ld e, a
    inc l
    ld a, [wSa + 1]
    adc [hl]
    ld d, a
    or e
    jr z, .al0
    ld a, e
    ld [wSq], a
    ld a, d
    ld [wSq + 1], a
    bit 7, d                    ; HL = |sq|
    ld h, d
    ld l, e
    jr z, .abs
    xor a
    sub l
    ld l, a
    sbc a
    sub h
    ld h, a
.abs:
    call LogT                   ; DE = log|sq|
    ld a, [wLogc]               ; diff = logc - ls (17 bits; logc signed, ls unsigned)
    sub e
    ld l, a
    ld a, [wLogc + 1]
    ld c, a
    sbc d
    ld h, a
    sbc a                       ; -borrow
    bit 7, c
    jr z, .ext
    dec a                       ; logc < 0: its extension is $FF
.ext:
    bit 7, a
    jr nz, .neg
    call AtanT                  ; diff >= 0 (<= $7FFF): al = ATAN[diff]
    jr .al
.neg:
    inc a                       ; A = $FE: -diff > $10000
    jr nz, .clamp
    xor a                       ; -diff = $10000 - HL, at most $7FFF
    sub l
    ld l, a
    ld a, 0
    sbc h
    ld h, a
    or l
    jr z, .clamp
    bit 7, h
    jr z, .nclamp
.clamp:
    ld hl, $7FFF
.nclamp:
    call AtanT
    ld a, 0                     ; al = $4000 - ATAN[-diff]
    sub e
    ld e, a
    ld a, $40
    sbc d
    ld d, a
.al:
    ld a, [wSq + 1]             ; th = phi + $4000 - al (sq > 0), + al (sq < 0)
    bit 7, a
    jr nz, .addal
    xor a
    sub e
    ld e, a
    sbc a
    sub d
    ld d, a
    jr .addal
.al0:
    ld de, 0
.addal:
    ldh a, [hPPhi]              ; idx = th - view + $2000
    add e
    ld e, a
    ldh a, [hPPhi + 1]
    adc d
    add $60
    ld d, a
    ldh a, [hViewAngle]
    ld c, a
    ld a, e
    sub c
    ld l, a
    ldh a, [hViewAngle + 1]
    ld c, a
    ld a, d
    sbc c
    ld h, a
    cp $40                      ; A = HIGH(a + $2000)
    jr c, .on
    cp $A0
    jr c, .skip                 ; a >= 8192
    jr .right                   ; a < -8192
.on:
    call ScolT
    ld b, a
    ld a, [wC1]
    ld c, a
    ld a, b
    cp c
    jr c, .skip                 ; column < c1
    ld a, [wC2]
    ld c, a
    ld a, b
    cp c
    jr nc, .right               ; column >= c2
    ld a, 1
    and a                       ; NZ, NC
    ret
.skip:
    xor a                       ; Z, NC
    ret
.right:
    scf
    ret

TexSetupEnd:
    ASSERT TexSetupEnd <= $5300


; ---- column loops (TEXCODE): column.asm's, with the wall spans drawn by LSpan*
SECTION "texture loops", ROMX[$4000], BANK[TEXCODE]

; Seam test: Z if column C is a seam. \1: HRAM, the part's next seam column (2 x); \2: LOW
; of its entry in the seam lists. Uses A, HL.
MACRO SEAMTEST
    ldh a, [\1]
    cp c
    jr nc, .t\@                 ; next seam >= C: Z if at C
    ld a, [\2]                  ; passed (its column was not drawn): the next one >= C
    ld l, a
    ld h, HIGH(wSeam1)
.s\@:
    inc l
    ld a, [hl]
    cp c
    jr c, .s\@
    ld a, l
    ld [\2], a
    ld a, [hl]
    ldh [\1], a
    cp c
.t\@:
ENDM

; The current line's row, from table page A (TMULPG + f), E = LOW(d) (and wDh, wYt when slow):
; A = r and NZ; slow: Z when r < 0 (H = $FF) or r > 255 (H = 1). Fast: carry when r > 255.
; Fast: D = yt. Uses HL (and BC on the slow path, saved).
MACRO LINEROW
IF \1
    ld [wPg], a
    ld h, a
    ld l, e
    ld l, [hl]
    ld h, 0
    ld a, [wDh]
    and a
    jr z, .nodh\@
    push bc
    ld c, a
    ld a, [wPg]
    sub TMULPG
    add a
    add a
    add a
    ld b, a                     ; 8 f, added once per 256 of d
.dh\@:
    ld a, l
    add b
    ld l, a
    jr nc, .dn\@
    inc h
.dn\@:
    dec c
    jr nz, .dh\@
    pop bc
.nodh\@:
    ld a, [wYt]
    add l
    ld l, a
    ld a, [wYt + 1]
    adc h
    ld h, a                     ; 0: r = L
ELSE
    ld h, a
    ld l, e
    ld a, [hl]
    add d
ENDC
ENDM

; Slow: yt = edge 0's (\2) 16-bit row in wYt, d = edge \3's - yt in E (low) and wDh; jumps to
; \4 if d < 0. Fast: D = yt, E = d (bytes), to \4 if d < 0.
MACRO LINEDY
IF \1
    ld a, [wSE + 6 * \2 + 1]
    ld [wYt], a
    ld l, a
    ld a, [wSE + 6 * \2 + 2]
    ld [wYt + 1], a
    ld h, a
    ld a, [wSE + 6 * \3 + 1]
    sub l
    ld e, a
    ld a, [wSE + 6 * \3 + 2]
    sbc h
    bit 7, a
    jp nz, \4
    ld [wDh], a
ELSE
    ldh a, [hTopF + 4 * \2 + 1]
    ld d, a
    ldh a, [hTopF + 4 * \3 + 1]
    sub d
    jp c, \4
    ld e, a
ENDC
ENDM

; Store mark row L (biased) of column C (MKOFS + x) if the column has room, then loop to \1;
; to \2 when full.
MACRO MARKPUT
    ldh a, [hMP]
    cp MKR + MAXM
    jp z, \2
    ld h, a
    inc a
    ldh [hMP], a
    ld a, l
    sub YBIAS
    add a
    ld l, c
    ld [hl], a
    jr \1
ENDM

; Wall span [B, hMY1] of column C/2 for a part (\2: 0 top list, 1 bottom list; \3, \4 the
; part's top and bottom edges; \5, \6 its seam test variables, \7 its line list): its seam,
; or the wall and its lines' marks, top down. Keeps C, D, E. \1 = slow (16-bit edge rows:
; while yt and d fit in bytes, as fast).
MACRO LSPAN
    SEAMTEST \5, \6
    jr nz, .wall\@
IF \2
    BOT_EMIT hShDL
ELSE
    TOP_EMIT hShD
ENDC
    ret
.wall\@:
IF \2
    BOT_EMIT hShadeL
ELSE
    TOP_EMIT hShadeW
ENDC
    ld a, [\7]
    and a
    ret z
    ld a, b
    dec a
    ldh [hMY0], a
    push de
IF \1
    ld a, [wSE + 6 * \3 + 2]     ; both rows in 0..255: as fast
    ld h, a
    ld a, [wSE + 6 * \4 + 2]
    or h
    jr nz, .s16\@
    ld a, [wSE + 6 * \3 + 1]
    ld d, a
    ld a, [wSE + 6 * \4 + 1]
    sub d
    jp c, .done\@
    ld e, a
    jr .fast\@
.s16\@:
    LINEDY 1, \3, \4, .done\@
    ld a, [wDh]
    ld d, a
    ld a, [wYt + 1]
    or d
    jr nz, .slow\@
    ld a, [wYt]
    ld d, a
ELSE
    LINEDY 0, \3, \4, .done\@
ENDC
.fast\@:
    ld a, c                     ; D = yt, E = d
    rrca
    add MKOFS
    ld c, a                     ; C = the column's mark offset
    ld h, MKN
    ld l, a
    ld a, [hl]
    ldh [hMP], a
    ld b, LOW(\7)
.fl\@:
    ld h, HIGH(\7)
    ld l, b
    ld a, [hl]
    and a
    jp z, .end\@
    inc b
    ld h, a
    ld l, e
    ld a, [hl]
    add d
    jp c, .end\@                ; r > 255
    ld l, a
    ldh a, [hMY1]
    cp l
    jp c, .end\@                ; r > y1: so are the rest
    ldh a, [hMY0]
    cp l
    jr nc, .fl\@                ; r < y0
    MARKPUT .fl\@, .end\@
IF \1
.slow\@:
    ld a, c
    rrca
    add MKOFS
    ld c, a
    ld h, MKN
    ld l, a
    ld a, [hl]
    ldh [hMP], a
    ld b, LOW(\7)
.sl\@:
    ld h, HIGH(\7)
    ld l, b
    ld a, [hl]
    and a
    jp z, .end\@
    inc b
    LINEROW 1
    jr z, .in\@
    bit 7, h
    jr nz, .sl\@                ; r < 0
    jp .end\@                   ; r > 255
.in\@:
    ldh a, [hMY1]
    cp l
    jp c, .end\@
    ldh a, [hMY0]
    cp l
    jr nc, .sl\@
    MARKPUT .sl\@, .end\@
ENDC
.end\@:
    ld h, MKN
    ld l, c
    ldh a, [hMP]
    ld [hl], a
    ld a, c
    sub MKOFS
    add a
    ld c, a
.done\@:
    pop de
    ret
ENDM

LSpanF1:                        ; a wall (edges 0, 1)
    LSPAN 0, 0, 0, 1, hNS1, wSP1, wLF1
LSpanFU:                        ; a portal's upper wall (edges 0, 2)
    LSPAN 0, 0, 0, 2, hNS1, wSP1, wLF1
LSpanFL:                        ; its lower wall (edges 3, 1)
    LSPAN 0, 1, 3, 1, hNS2, wSP2, wLF2
LSpanS1:
    LSPAN 1, 0, 0, 1, hNS1, wSP1, wLF1
LSpanSU:
    LSPAN 1, 0, 0, 2, hNS1, wSP1, wLF1
LSpanSL:
    LSPAN 1, 1, 3, 1, hNS2, wSP2, wLF2

WallTF::
    WALL_LOOP 0, 1
WallTS::
    WALL_LOOP 1, 1
PortalTUF::
    PORTAL_LOOP 1, 0, 0, 1
PortalTLF::
    PORTAL_LOOP 0, 1, 0, 1
PortalTULF::
    PORTAL_LOOP 1, 1, 0, 1
PortalTUS::
    PORTAL_LOOP 1, 0, 1, 1
PortalTLS::
    PORTAL_LOOP 0, 1, 1, 1
PortalTULS::
    PORTAL_LOOP 1, 1, 1, 1
TexLoopsEnd:
    ASSERT TexLoopsEnd <= TMULPG * 256

; MUL[f][d] = (f d + 16) >> 5 at page TMULPG + f (f 0..31)
SECTION "texture mul", ROMX[TMULPG * 256], BANK[TEXCODE]
FOR F, 0, 32
    FOR DD, 0, 256
        db (F * DD + 16) >> 5
    ENDR
ENDR
