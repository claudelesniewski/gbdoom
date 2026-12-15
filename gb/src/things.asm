; Things: sprites projected during traversal and drawn over the rasterised frame.
;
; Bit-exact with Things in tools/gbmodel/gbrender.py. Data: tools/gbmodel/mkthings.py.
;  * RenderCell calls ThingsInCell when it enters a cell. Each thing listed for the cell is
;    projected the first time (ProjectThing), then the cell's window (wClip over [hXL, hXR))
;    is merged into the thing's own clip window: the union of the windows of all the cells
;    it was seen through.
;  * After the raster, DrawThings draws the visible things back to front into the strip
;    buffer at page hStripHi, as runs of 2-pixel columns in their 4 colours.
; State lives in cartridge RAM: slot k (0..NVIS-1) of a visible thing uses page $A1+k:
; [2x], [2x+1] clip window of column x (as wClip), then the projection at $A0.
INCLUDE "things.inc"

DEF SPRBANK   EQU 51
DEF SCELLTAB  EQU $4000         ; per cell: pointer to its thing list
DEF STHINGS   EQU $4400         ; things, 16 bytes: x y floor sprite lightrow facing cell
DEF SSPRITES  EQU $4C00         ; sprites (64), 8 bytes: tw th lo to(2) ctab(2) kind
DEF SPR2BANK  EQU 53            ; sprites of kind bit 3: their runs (MIRROR of SPRBANK)

; A = sprite (0-63): HL = its entry in SSPRITES + \1 (0-7). Uses A.
MACRO SPRHL
    rlca
    rlca
    rlca
    ld l, a
    and 7
    add HIGH(SSPRITES)
    ld h, a
    ld a, l
    and $F8
IF \1
    or \1
ENDC
    ld l, a
ENDM
DEF THBANK    EQU 4             ; WRAMX bank of the things' RAM copy, where they can move
DEF wThings   EQU $D000
DEF wMovHead  EQU $D800         ; (THBANK) per cell: first node of its chain of movers, $FF none
DEF wMovNext  EQU $D900         ; (THBANK) per node: the next node in the same chain. A node is
                                ; a thing id (the mover in its own cell's chain), or $80 + m
                                ; + 32 k (k = 0..2): mover wMovers[m] in its k-th other cell,
                                ; or $E0 + d + 10 k: the dropped item FIRSTDROP + d in its k-th
DEF wXCell    EQU $DA80         ; (THBANK) per node $80..$FD: its cell + 1, 0 not linked
DEF wTNode    EQU $B1EB         ; ThingsInCell: the chain node
DEF wNMov     EQU $B1C6         ; movers: things that have left their place. They are drawn
DEF wMovers   EQU $B1C7         ; from their cell's chain, not the ROM lists (32 at most)
DEF NMOVMAX   EQU 32
DEF wTCell    EQU $B1E7         ; ThingsInCell: the cell
DEF wPicked   EQU $B1E8         ; Pickups: sprite + 1 of a thing picked up, else 0
DEF wDrops    EQU $B1EC         ; nonzero once an item was dropped (things FIRSTDROP and up)
DEF wPickE    EQU $B1ED         ; Pickups: T_EXTRA of the thing being tested (1: dropped)
DEF wPickHalf EQU $B1EE         ; ... of the thing picked up (the game halves a dropped one's ammo)
DEF wPickS    EQU $B1EA
DEF wMovAcc   EQU $DA00         ; (THBANK) per thing: bit 7 a mover; ticks of walking owed
DEF NVIS      EQU 14
    ASSERT HIGH(wTSlot) + NVIS <= HIGH(wThSlot) - 1  ; (below $B000's variables)
DEF LZMIN     EQU 4 * 2048      ; nearer than 16 units: not drawn
DEF XOFFMAX   EQU 96 * 256      ; centre more than 96 columns off the screen centre: not drawn
DEF XBIAS     EQU 64            ; sprite columns are 8.8, biased by 64 columns

DEF wThGone   EQU $A000         ; per thing: 1 once picked up (cartridge RAM)
DEF wTSlot    EQU $A100         ; visible thing slot k: page $A1 + k (NVIS pages)
DEF wItems    EQU $A080         ; bonuses picked up
DEF wSecFound EQU $A081         ; (game) secret sectors entered: CellInfo's bits 5-7
DEF wSecrets  EQU $A082         ; (game) ... how many
DEF wThSlot   EQU $B100         ; per thing: slot, $FF not visible, $FE not projected yet
DEF wNVis     EQU $B180
DEF wOrder    EQU $B181         ; draw order (NVIS bytes)
DEF wTFace    EQU $B1C2
DEF wTKind    EQU $B1C3
DEF wTFlip    EQU $B1C4
DEF wTI       EQU $B190         ; ProjectThing temporaries
DEF wTFl      EQU $B191
DEF wTSpr     EQU $B193
DEF wTLr      EQU $B194
DEF wTTw      EQU $B195
DEF wTTh      EQU $B196
DEF wTLo      EQU $B197
DEF wTTo      EQU $B198
DEF wTA       EQU $B19A
DEF wTLc      EQU $B19C
DEF wTLz      EQU $B19E
DEF wTSg      EQU $B1A0
DEF wTXcb     EQU $B1A1
DEF wTBKc     EQU $B1A3
DEF wTBu      EQU $B1A5
DEF wTX0      EQU $B1A7
DEF wTX1      EQU $B1A8
DEF wTPg      EQU $B1A9
DEF wTCnt     EQU $B1AC         ; ThingsInCell: entries left, list pointer
DEF wTPtr     EQU $B1AD
DEF wDPg      EQU $B1B0         ; DrawThings temporaries
DEF wDX       EQU $B1B1
DEF wDX1      EQU $B1B2
DEF wDU       EQU $B1B3
DEF wDUS      EQU $B1B5
DEF wDTw      EQU $B1B7
DEF wDFm      EQU $B1B8         ; column = (texel column ^ wDFm) + wDFk: $FF, tw when mirrored
DEF wDFk      EQU $B1B9         ; (wDTw, wDFm, wDFk, wDCtab in this order: ThCol steps through them)
DEF wDCtab    EQU $B1BA
DEF wDHue     EQU $B1BE         ; DrawSlot: the sprite's hue (kind bits 4-6)
DEF wTEnd     EQU $B1BC         ; ProjectThing: P_ROWS + wTTh, the last row's offset

DEF P_ID      EQU $A0           ; slot page fields
DEF P_SPR     EQU $A1
DEF P_LZ      EQU $A2
DEF P_X0      EQU $A4
DEF P_X1      EQU $A5
DEF P_U0      EQU $A6
DEF P_US      EQU $A8
DEF P_FLIP    EQU $AE
DEF P_MOV     EQU $AF           ; 1: a mover, projected from a chain (ThingsInCell skips it in lists)
DEF P_ROWS    EQU $B0
DEF P_BLK     EQU $F2           ; per sprite colour: its row writer (RowEnd of its colour)
    ASSERT RUN_J == P_ROWS && RUN_C == P_BLK    ; the runs' offsets (mkthings.py)

SECTION "things", ROM0

; Level start: every thing is there, where the map puts it.
ThingsInit::
    ldh a, [rSVBK]
    push af
    ld a, THBANK
    ldh [rSVBK], a
    ld a, SPRBANK
    ld [rROMB0], a
    ld hl, STHINGS
    ld de, wThings
    ld bc, NTHINGS * 16
.cp:
    ld a, [hl+]
    ld [de], a
    inc de
    dec bc
    ld a, b
    or c
    jr nz, .cp
    ld hl, wMovHead             ; no movers
    ld b, 0
    ld a, $FF
.mh:
    ld [hl+], a
    dec b
    jr nz, .mh
    ld hl, wMovAcc
    xor a
.ma:
    ld [hl+], a
    dec b
    jr nz, .ma
    pop af
    ldh [rSVBK], a
    xor a
    ld [wNMov], a
    ld [wPicked], a
    ld hl, wThGone
    ld b, NTHINGS
.c: ld [hl+], a
    dec b
    jr nz, .c
    ld [wItems], a
    ld [wDrops], a
    ret

; A = cell being entered, with window [hXL, hXR) in wClip. Keeps DE. Maps SPRBANK and others.
ThingsInCell:
    push de
    ld [wTCell], a
    ld l, a
    ld h, 0
    add hl, hl
    ld a, SPRBANK
    ld [rROMB0], a
    ld a, h
    add HIGH(SCELLTAB)
    ld h, a
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    or h
    jr z, .done
    ld a, [hl+]
    ld [wTCnt], a
.next:
    ld a, l
    ld [wTPtr], a
    ld a, h
    ld [wTPtr + 1], a
    ld a, [hl]
    ld [wTI], a
    ld e, a
    ld d, HIGH(wThSlot)
    ld a, [de]
    cp $FE
    jr nz, .have
    call ProjectThing
    ld b, a
    ld a, SPRBANK
    ld [rROMB0], a
    ld a, b
.have:
    cp NVIS                     ; (not $FF: not visible, nor $FD: a mover)
    jr nc, .skip
    ld b, a                     ; nor a mover already met in a chain: it is still listed
    add HIGH(wTSlot)       ; where it was placed, but drawn only where it is
    ld h, a
    ld l, P_MOV
    ld a, [hl]
    and a
    ld a, b
    call z, MergeClip
.skip:
    ld hl, wTPtr
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    inc hl
    ld a, [wTCnt]
    dec a
    ld [wTCnt], a
    jr nz, .next
.done:
    ld a, [wDrops]
    ld b, a
    ld a, [wNMov]
    or b
    jr nz, .movers
    pop de
    ret
.movers:                        ; then the cell's chain of movers
    ld a, [wTCell]
    ld l, a
    ld h, HIGH(wMovHead)
.chain:
    ldh a, [rSVBK]
    ld b, a
    ld a, THBANK
    ldh [rSVBK], a
    ld c, [hl]
    ld a, b
    ldh [rSVBK], a
    ld a, c
    cp $FF
    jr z, .cdone
    ld [wTNode], a
    bit 7, a
    jr z, .own
    cp $E0
    jr nc, .drop
    and $1F                     ; a node in another cell: the mover's id
    add LOW(wMovers)
    ld l, a
    ld h, HIGH(wMovers)
    ld a, [hl]
    jr .own
.drop:                          ; $E0 + d + 10 k: the dropped item FIRSTDROP + d
    sub 10
    cp $E0
    jr nc, .drop
    add LOW(FIRSTDROP - $E0 + 10)
.own:
    ld [wTI], a
    ld e, a
    ld d, HIGH(wThSlot)
    ld a, [de]
    cp $FD
    jr nz, .mhave
    ld a, SPRBANK
    ld [rROMB0], a
    call ProjectThing
.mhave:
    cp NVIS
    call c, MergeClip
    ld a, [wTNode]
    ld l, a
    ld h, HIGH(wMovNext)
    jr .chain
.cdone:
    pop de
    ret

; A = slot: merge wClip over [max(x0, hXL), min(x1, hXR)) into the slot's window. In 40-column
; mode a column's window is its even column's.
MergeClip:
    add HIGH(wTSlot)
    ld d, a
    ld e, P_X0
    ld a, [de]
    ld b, a
    ldh a, [hXL]
    cp b
    jr nc, .l1
    ld a, b
.l1:
    ld b, a                     ; B = first column
    inc e
    ld a, [de]
    ld c, a
    ldh a, [hXR]
    cp c
    jr c, .l2
    ld a, c
.l2:                            ; A = end column
    cp b
    ret z
    ret c
    add a
    ld c, a                     ; C = 2 * end
    ld a, b
    add a
    ld l, a
    ld h, HIGH(wClip)
    ldh a, [hHalf]
    and a
    jr nz, .half
.col:
    ld e, l
    ld a, [hl+]                 ; t
    ld b, a
    ld a, [hl-]                 ; b
    cp b
    jr c, .skip                 ; closed
    ld a, [de]
    cp b
    jr c, .kt
    ld a, b
    ld [de], a
.kt:
    inc l
    inc e
    ld a, [de]
    cp [hl]
    jr nc, .kb
    ld a, [hl]
    ld [de], a
.kb:
    inc l
    ld a, l
    cp c
    jr nz, .col
    ret
.skip:
    inc l
    inc l
    ld a, l
    cp c
    jr nz, .col
    ret

.half:                          ; 40-column mode: odd columns take the even column's window
    ld e, l
    ld a, l
    and $FC
    ld l, a
    ld a, [hl+]                 ; t
    ld b, a
    ld a, [hl]                  ; b
    cp b
    jr c, .hskip                ; closed
    ld a, [de]
    cp b
    jr c, .hkt
    ld a, b
    ld [de], a
.hkt:
    inc e
    ld a, [de]
    cp [hl]
    jr nc, .hkb
    ld a, [hl]
    ld [de], a
.hkb:
    inc e
    ld l, e
    ld a, l
    cp c
    jr nz, .half
    ret
.hskip:
    inc e
    inc e
    ld l, e
    ld a, l
    cp c
    jr nz, .half
    ret

; A = small positive value -> DE = log2(A) * 2048
LogA:
    ld l, a
    ld h, 0
    LOOKUP64 LOG_LO, LOG_HI, e, d
    ret

; CDE (16.8) -> DE, capped at $FFFF
Cap16:
    ld a, c
    and a
    ret z
    ld de, $FFFF
    ret

; HL = [wTBKc]
LdBKc:
    ld a, [wTBKc]
    ld l, a
    ld a, [wTBKc + 1]
    ld h, a
    ret

; Project thing wTI (SPRBANK mapped). Out: A = its slot, or $FF if it is not visible;
; wThSlot updated.
ProjectThing:
    ld a, [wTI]
    ld l, a
    ld h, 0
    add hl, hl
    add hl, hl
    add hl, hl
    add hl, hl
    ld de, wThings
    add hl, de
    ldh a, [rSVBK]
    ld b, a
    ld a, THBANK
    ldh [rSVBK], a
    ld a, [hl+]
    ldh [hVX], a
    ld a, [hl+]
    ldh [hVX + 1], a
    ld a, [hl+]
    ldh [hVY], a
    ld a, [hl+]
    ldh [hVY + 1], a
    ld a, [hl+]
    ld [wTFl], a
    ld a, [hl+]
    ld [wTFl + 1], a
    ld a, [hl+]
    ld [wTSpr], a
    ld a, [hl+]
    ld [wTLr], a
    ld a, [hl]
    ld [wTFace], a
    ld a, b
    ldh [rSVBK], a
    ld a, [wTSpr]
    SPRHL 7
    ld a, [hl]
    ld [wTKind], a
    call VertexAngle
    jp c, .invisible
    xor a
    ld [wTFlip], a
    ld a, [wTKind]
    bit 2, a
    jr z, .norot
    ldh a, [hVTheta + 1]        ; DOOM's rotation: (theta + 202.5 deg - facing) / 45 deg
    add $90
    ld hl, wTFace
    sub [hl]
    swap a
    srl a
    and 7
    cp 5
    jr c, .nf
    ld b, a
    ld a, 1
    ld [wTFlip], a              ; rotations 6-8 are 4-2 mirrored
    ld a, b
.nf:
    add LOW(RotTab)
    ld l, a
    ld a, 0
    adc HIGH(RotTab)
    ld h, a
    ld a, [hl]
    ld hl, wTSpr
    add [hl]
    ld [hl], a
.norot:
    ld a, SPRBANK
    ld [rROMB0], a
    ld a, [wTSpr]
    SPRHL 0
    ld a, [hl+]
    ld [wTTw], a
    ld a, [hl+]
    ld [wTTh], a
    ld a, [hl+]
    ld [wTLo], a
    ld a, [hl+]
    ld [wTTo], a
    ld a, [hl]
    ld [wTTo + 1], a
    ld hl, hViewAngle           ; a = theta - view, |a| < $4000
    ldh a, [hVTheta]
    sub [hl]
    ld e, a
    ld [wTA], a
    inc l
    ldh a, [hVTheta + 1]
    sbc [hl]
    ld d, a
    ld [wTA + 1], a
    add $40
    bit 7, a
    jp nz, .invisible
    or e
    jp z, .invisible
    call LogCos                 ; DE = log cos a
    ld a, e
    ld [wTLc], a
    ld a, d
    ld [wTLc + 1], a
    ldh a, [hVLdist]
    add e
    ld e, a
    ld [wTLz], a
    ldh a, [hVLdist + 1]
    adc d
    ld d, a
    ld [wTLz + 1], a            ; lz = log depth
    bit 7, d
    jp nz, .invisible
    cp HIGH(LZMIN)
    jp c, .invisible
    ld a, LOW($8000 + L40)      ; BKc = log(40 / z), biased
    sub e
    ld [wTBKc], a
    ld a, HIGH($8000 + L40)
    sbc d
    ld [wTBKc + 1], a
    ld hl, $8000 - L40          ; Bu = log(z / 40), biased
    add hl, de
    ld a, l
    ld [wTBu], a
    ld a, h
    ld [wTBu + 1], a
    ; xoff = 40 * |tan a| in 8.8 columns
    ld a, [wTA]
    ld e, a
    ld a, [wTA + 1]
    ld d, a
    call LogSin
    ld [wTSg], a
    and a
    jr nz, .tan
    ld d, a
    ld e, a
    jr .xoff
.tan:
    ld hl, $8000 + L40
    SATADD
    ld a, [wTLc]
    cpl
    ld e, a
    ld a, [wTLc + 1]
    cpl
    ld d, a
    inc de
    SATADD
    EXP24 .x24v
    ld a, c
    and a
    jp nz, .invisible
.x24v:
    ld a, d
    cp HIGH(XOFFMAX)
    jp nc, .invisible
.xoff:                          ; xcb = (40 + XBIAS) * 256 - sign * xoff
    ld a, [wTSg]
    cp 1
    jr nz, .plus
    xor a
    sub e
    ld l, a
    ld a, 40 + XBIAS
    sbc d
    ld h, a
    jr .xc
.plus:
    ld hl, (40 + XBIAS) * 256
    add hl, de
.xc:
    ld a, l
    ld [wTXcb], a
    ld a, h
    ld [wTXcb + 1], a
    ; x0 = first column, from the left extent lo * 40 / z
    ld a, [wTLo]
    call LogA
    call LdBKc
    SATADD
    call Exp24
    call Cap16
    ld a, [wTXcb]
    sub e
    ld l, a
    ld a, [wTXcb + 1]
    sbc d
    ld h, a
    jr c, .x0zero
    ld de, 127
    add hl, de
    ld a, h
    sub XBIAS
    jr nc, .x0pos
.x0zero:
    xor a
.x0pos:
    cp NCOLS + 1
    jr c, .x0ok
    ld a, NCOLS
.x0ok:
    ld [wTX0], a
    ; x1 = end column, from the right extent (2 tw - lo) * 40 / z
    ld a, [wTTw]
    add a
    ld hl, wTLo
    sub [hl]
    call LogA
    call LdBKc
    SATADD
    call Exp24
    call Cap16
    ld a, [wTXcb]
    ld l, a
    ld a, [wTXcb + 1]
    ld h, a
    add hl, de
    jr c, .x1max
    ld de, 127
    add hl, de
    jr c, .x1max
    ld a, h
    sub XBIAS
    jr nc, .x1pos
    xor a
.x1pos:
    cp NCOLS + 1
    jr c, .x1ok
.x1max:
    ld a, NCOLS
.x1ok:
    ld [wTX1], a
    ld b, a
    ld a, [wTX0]
    cp b
    jp nc, .invisible
    ld a, [wNVis]
    cp NVIS
    jp nc, .invisible
    ; allocate slot A
    ld b, a
    inc a
    ld [wNVis], a
    ld a, [wTI]
    ld l, a
    ld h, HIGH(wThSlot)
    ld a, [hl]                  ; $FD: a mover, met in a chain; $FE: met in a list
    ld [hl], b
    and 1
    push af
    ld a, b
    add HIGH(wTSlot)
    ld [wTPg], a
    ld h, a
    ld l, P_ID
    ld a, [wTI]
    ld [hl+], a
    ld a, [wTSpr]
    ld [hl+], a
    ld a, [wTLz]
    ld [hl+], a
    ld a, [wTLz + 1]
    ld [hl+], a
    ld a, [wTX0]
    ld [hl+], a
    ld a, [wTX1]
    ld [hl], a
    ld l, P_FLIP
    ld a, [wTFlip]
    ld [hl+], a
    pop af
    ld [hl], a                  ; P_MOV
    ; clip windows of [x0, x1) closed
    ld a, [wTX0]
    add a
    ld l, a
    ld a, [wTX1]
    add a
    ld c, a
.cl:
    ld a, $FF
    ld [hl+], a
    xor a
    ld [hl+], a
    ld a, l
    cp c
    jr nz, .cl
    ; ustep = z / 40 units per column (8.8)
    ld a, [wTBu]
    ld l, a
    ld a, [wTBu + 1]
    ld h, a
    call Exp24
    call Cap16
    ld a, [wTPg]
    ld h, a
    ld l, P_US
    ld a, e
    ld [hl+], a
    ld [hl], d
    ; u0 = lo * 256 + d * z / 40, d = centre of column x0 - xcb (8.8 columns)
    ld a, [wTXcb]
    ld e, a
    ld a, [wTXcb + 1]
    ld d, a
    ld a, [wTX0]
    add XBIAS
    ld h, a
    ld a, $80
    sub e
    ld l, a
    ld a, h
    sbc d
    ld h, a
    ld b, 1
    jr nc, .dpos
    xor a
    sub l
    ld l, a
    sbc a
    sub h
    ld h, a
    ld b, $FF
.dpos:
    ld a, h
    or l
    ld d, a
    ld e, a
    jr z, .du
    push bc
    LOOKUP64 LOG_LO, LOG_HI, e, d
    ld a, d
    sub $40                     ; / 256
    ld d, a
    ld a, [wTBu]
    ld l, a
    ld a, [wTBu + 1]
    ld h, a
    SATADD
    call Exp24
    pop bc
.du:
    ld a, [wTLo]
    ld h, a
    ld l, 0
    bit 7, b
    jr nz, .uneg
    add hl, de
    jr .u
.uneg:
    ld a, l
    sub e
    ld l, a
    ld a, h
    sbc d
    ld h, a
.u:
    ld a, [wTPg]
    ld d, a
    ld e, P_U0
    ld a, l
    ld [de], a
    inc e
    ld a, h
    ld [de], a
    ; rows of the texel row boundaries: Y0 = (48 + YBIAS) * 256 - h * 80 / z,
    ; h = floor + top offset - eye; K2 = 2 * 80 / z rows per texel row
    ld a, [wTLz]
    ld e, a
    ld a, [wTLz + 1]
    ld d, a
    ld a, LOW($8000 + L80)
    sub e
    ld [wTBKc], a               ; reused: BK = log(80 / z), biased
    ld a, HIGH($8000 + L80)
    sbc d
    ld [wTBKc + 1], a
    ld a, [wTFl]
    ld l, a
    ld a, [wTFl + 1]
    ld h, a
    ld a, [wTTo]
    ld e, a
    ld a, [wTTo + 1]
    ld d, a
    add hl, de
    ldh a, [hEye]
    ld e, a
    ldh a, [hEye + 1]
    ld d, a
    ld a, l
    sub e
    ld l, a
    ld a, h
    sbc d
    ld h, a
    ld b, 1
    bit 7, h
    jr z, .hpos
    xor a
    sub l
    ld l, a
    sbc a
    sub h
    ld h, a
    ld b, $FF
.hpos:
    ld a, h
    or l
    ld c, a
    ld d, a
    ld e, a
    jr z, .yo
    push bc
    LOOKUP64 LOG_LO, LOG_HI, e, d
    call LdBKc
    SATADD
    call Exp24
    pop af                      ; A = sign
    ld b, a
.yo:                            ; Y0 (24 bits) into C:H:L
    bit 7, b
    jr nz, .yneg
    xor a
    sub e
    ld l, a
    ld a, (48 + YBIAS)
    sbc d
    ld h, a
    ld a, 0
    sbc c
    ld c, a
    jr .y0
.yneg:
    ld a, e
    ld l, a
    ld a, (48 + YBIAS)
    add d
    ld h, a
    ld a, 0
    adc c
    ld c, a
.y0:
    push hl
    push bc
    call LdBKc
    ld de, 2048
    add hl, de
    call Exp24
    call Cap16
    ld a, e
    ldh [hYC], a                ; K2 (free between the column loops)
    ld a, d
    ldh [hYF], a
    pop bc
    pop hl
    ld a, [wTPg]
    ld d, a
    ld e, P_ROWS
    ld a, [wTTh]
    add P_ROWS
    ld [wTEnd], a
    sub P_ROWS - 1
    ld b, a
.row:                           ; rows[j] = clamp(Y >> 8, 0, 255), Y += K2
    ld a, c
    and a
    jr z, .tofast
    rla                         ; negative: 0, else 255
    sbc a
    cpl
    ld [de], a
    inc e
    ldh a, [hYC]
    add l
    ld l, a
    ldh a, [hYF]
    adc h
    ld h, a
    jr nc, .nc
.inc:
    inc c
.nc:
    dec b
    jr nz, .row
    jr .rowsdone
.tofast:                        ; C = 0: until Y carries, rows[j] = Y >> 8, 4 rows a pass with
    ldh a, [hYC]                ; K2 in BC. Up to 3 rows past the last are written; P_BLK
    ld c, a                     ; (after the rows) is written after them
    ldh a, [hYF]
    ld b, a
.fast:
    REPT 4
    ld a, h
    ld [de], a
    inc e
    add hl, bc
    jr c, .fill
    ENDR
    ld a, [wTEnd]
    cp e
    jr nc, .fast
    jr .rowsdone
.fill:                          ; Y carried: every row left is 255
    ld a, [wTEnd]
    sub e
    jr c, .rowsdone
    inc a
    ld b, a
    ld a, $FF
.fillrow:
    ld [de], a
    inc e
    dec b
    jr nz, .fillrow
.rowsdone:
    ; colours: the shade a wall would have here, scaled onto the sprite's 4 colours, as
    ; the row writers of those colours (BlkTab)
    ld a, [wTLz]
    rla
    ld a, [wTLz + 1]
    rla
    ld l, a
    ld a, [wTLr]
    add HIGH(ShadeTab)
    ld h, a
    ld a, SHADEBANK
    ld [rROMB0], a
    ld a, [hl]
    add a
    add a
    add a
    add LOW(BlkTab)
    ld l, a
    ld h, HIGH(BlkTab)
    ld a, [wTPg]
    ld d, a
    ld e, P_BLK
    REPT 8
    ld a, [hl+]
    ld [de], a
    inc e
    ENDR
    ld a, [wTPg]
    sub HIGH(wTSlot)
    ret
.invisible:
    ld a, [wTI]
    ld l, a
    ld h, HIGH(wThSlot)
    ld a, $FF
    ld [hl], a
    ret

RotTab:                         ; rotation 1-8 -> sprite offset (6-8 mirrored)
    db 0, 1, 2, 3, 4, 3, 2, 1

; Draw the visible things back to front into the strip buffer at page hStripHi
; (its WRAM bank mapped). Maps SPRBANK.
DrawThings::
    ld a, [wNVis]
    and a
    ret z
    ld a, SPRBANK
    ld [rROMB0], a
    ; insertion sort of the slots by depth, farthest first (stable)
    ld c, 0
.ins:
    ld a, c
    add HIGH(wTSlot)
    ld h, a
    ld l, P_LZ
    ld a, [hl+]
    ld [wTLz], a
    ld a, [hl]
    ld [wTLz + 1], a
    ld b, c                     ; j
.shift:
    ld a, b
    and a
    jr z, .place
    add LOW(wOrder) - 1
    ld l, a
    ld h, HIGH(wOrder)
    ld a, [hl]                  ; m = order[j - 1]
    add HIGH(wTSlot)
    ld h, a
    ld l, P_LZ
    ld a, [wTLz]                ; lz_m - lz_k: shift m up while lz_m < lz_k
    ld e, a
    ld a, [hl+]
    sub e
    ld a, [wTLz + 1]
    ld e, a
    ld a, [hl]
    sbc e
    jr nc, .place
    ld a, b
    add LOW(wOrder) - 1
    ld l, a
    ld h, HIGH(wOrder)
    ld a, [hl+]
    ld [hl], a
    dec b
    jr .shift
.place:
    ld a, b
    add LOW(wOrder)
    ld l, a
    ld h, HIGH(wOrder)
    ld [hl], c
    inc c
    ld a, [wNVis]
    cp c
    jr nz, .ins
    ; draw in order
    ld c, 0
.draw:
    ld a, c
    add LOW(wOrder)
    ld l, a
    ld h, HIGH(wOrder)
    ld a, [hl]
    push bc
    call DrawSlot
    pop bc
    inc c
    ld a, [wNVis]
    cp c
    jr nz, .draw
    ret

; A = slot: draw it, clipped by its window.
DrawSlot:
    add HIGH(wTSlot)
    ldh [hShadeF], a            ; slot page (hShadeF is free during DrawThings)
    ld h, a
    ld l, P_SPR
    ld e, [hl]
    ld l, P_FLIP
    ld a, [hl]
    and a
    jr z, .nflip
    ld a, $FF
.nflip:
    ld [wDFm], a
    ld l, P_X0
    ld a, [hl+]
    ld [wDX], a
    ld a, [hl+]
    ld [wDX1], a
    ld a, [hl+]
    ld [wDU], a
    ld a, [hl+]
    ld [wDU + 1], a
    ld a, [hl+]
    ld [wDUS], a
    ld a, [hl]
    ld [wDUS + 1], a
    ld a, e
    SPRHL 0
    ld a, [hl]
    ld [wDTw], a
    ld b, a
    ld a, [wDFm]
    and b
    ld [wDFk], a
    ld a, l
    add 5
    ld l, a
    ld a, [hl+]
    ld [wDCtab], a
    ld a, [hl+]
    ld [wDCtab + 1], a
    ld a, [hl]
    swap a
    and 7
    ld [wDHue], a
    bit 3, [hl]                 ; kind: the bank of its runs (the code and tables there are the
    ld a, SPRBANK               ; same: MIRROR)
    jr z, .bank
    ld a, SPR2BANK
.bank:
    ld [rROMB0], a
ThCol:
    ld a, [wDX]
    ld hl, wDX1
ThColX:                         ; (from ThNextCol: A = wDX, HL = wDX1)
    cp [hl]
    ret nc
    add a
    ld l, a
    ldh a, [hShadeF]            ; slot page
    ld h, a
    ld a, [hl+]                 ; t
    ldh [hYC], a
    ld b, a
    ld a, [hl]                  ; b
    cp b
    jp c, ThNextCol
    inc a
    ldh [hYF], a
    ld a, [wDU + 1]
    bit 7, a
    jp nz, ThNextCol
    srl a                       ; texel column = u >> 9
    ld hl, wDTw
    cp [hl]
    jp nc, ThNextCol
    inc l
    xor [hl]                    ; mirrored: (column ^ $FF) + tw = tw - 1 - column
    inc l
    add [hl]
    inc l                       ; wDCtab (INC keeps the carry)
    add a
    add [hl]
    ld c, a
    inc l
    ld a, [hl]
    adc 0
    ld h, a
    ld l, c
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    ld a, [hl+]                 ; runs
    and a
    jp z, ThNextCol
    ld d, a                     ; D = runs left in this column
    push hl
    ld a, [wDX]                 ; strip base - 2 * YBIAS, and the column's bits
    ld c, a
    and $FC
    srl a
    add LOW(StripOff)
    ld l, a
    ld h, HIGH(StripOff)
    ld a, [hl+]
    ldh [hTmp], a
    ldh a, [hStripHi]
    add [hl]
    ldh [hTmp + 1], a
    ld a, c
    and 3
    add LOW(MaskTab)            ; (H: the same page as StripOff)
    ld l, a
    ld a, [hl]
    ldh [hShadeC], a
    cpl
    ldh [hShadeW], a
    ld a, [wDUS + 1]            ; magnified (step under a texel): the next columns of the
    cp 2                        ; byte may show the same runs
    call c, MergeCols
    pop hl
ThRun:                         ; HL = run: P_ROWS + first texel row, P_ROWS + end texel
    ld a, [hl+]                 ; row, P_BLK + 2 * colour (mkthings.py)
    ld e, a
    ld a, [hl+]
    ld c, a
    ld a, [hl+]
    push hl
    ld b, a
    ldh a, [hShadeF]            ; slot page
    ld h, a
    ld l, e
    ld e, [hl]                  ; rows[j0]
    ldh a, [hYC]                ; r0 = max(rows[j0], t)
    cp e
    jr nc, .r0t
    ld a, e
.r0t:
    ld e, a
    ld l, c
    ldh a, [hYF]                ; r1 = min(rows[j1], b + 1)
    cp [hl]
    jr c, .r1b
    ld a, [hl]
.r1b:
    sub e
    jr z, .none
    jr c, .none
    ld c, a
    ldh a, [hShadeW]            ; the columns drawn: column 2 of the strip among them?
    and $0C
    jr z, .nomark
    push hl
    call ThMark
    pop hl
.nomark:
    ld a, c
    add a                       ; 2 * rows -> Mul6 index (same page as StripOff)
    add LOW(Mul6)
    ld c, a
    ld l, b
    ld a, [hl+]
    ld h, [hl]
    ld l, a                     ; HL = end of the row writer
    ld b, HIGH(Mul6)
    ld a, [bc]                  ; HL += -6 * rows (INC C keeps the carry)
    add l
    ld l, a
    inc c
    ld a, [bc]
    adc h
    ld h, a
    push hl                     ; entry point, taken by the RET below
    ld l, e
    ld h, 0
    add hl, hl
    ldh a, [hTmp]
    ld c, a
    ldh a, [hTmp + 1]
    ld b, a
    add hl, bc                  ; strip base - 2 * YBIAS + 2 * r0
    ldh a, [hShadeC]
    ld b, a
    ldh a, [hShadeW]
    ld c, a
    ret                         ; into the row writer (SPRBANK), which returns to ThRowDone
.none:                          ; no rows. A run that starts below the window: so do the rest
    ldh a, [hYF]
    dec a
    cp e
    jr nc, ThRowDone
    pop hl
    jr ThNextCol
ThRowDone:
    pop hl
    dec d
    jp nz, ThRun
ThNextCol:
    ld a, [wDUS]
    ld hl, wDU
    add [hl]
    ld [hl+], a
    ld a, [wDUS + 1]
    adc [hl]
    ld [hl], a
    ld hl, wDX
    inc [hl]
    ld a, [hl+]                 ; HL = wDX1
    jp ThColX

; The run covers rows [E, E + C) of the strip's column 2: the tiles whose sample row
; (8k + 4) it covers take its hue (gbrender.Things.draw). Keeps BC, DE; uses HL.
ThMark:
    ld a, e
    add c
    sub YBIAS + 5               ; its last row - (YBIAS + 4)
    ret c
    and $F8
    ld l, a                     ; 8 k1
    ld a, e
    sub YBIAS + 4
    jr nc, .lo
    xor a
.lo:
    add 7
    and $F8
    ld h, a                     ; 8 k0
    ld a, l
    sub h
    ret c
    push bc
    rrca
    rrca
    rrca
    inc a
    ld b, a                     ; tiles
    ld a, h
    rrca
    rrca
    rrca
    ld c, a                     ; k0
    ld a, [wDX]                 ; 12 t + k0
    and $FC
    ld l, a                     ; 4 t
    add a
    add l
    add c
    ld l, a
    ld h, HIGH(wAttr)
    ld a, [wDHue]
.m: ld [hl+], a
    dec b
    jr nz, .m
    pop bc
    ret

SECTION "stripoff", ROM0, ALIGN[8]
StripOff:                       ; strip q -> q * 192 - 2 * YBIAS
FOR Q, 20
    dw (Q * 192 - 2 * YBIAS) & $FFFF
ENDR
Mul6:                           ; [2n] = -6n: minus the bytes of row writer code for n rows
FOR N, NROWS + 1
    dw (-6 * N) & $FFFF
ENDR
MaskTab:                        ; the column's 2 bits in a byte, cleared (ThCol reads it with H
    db $3F, $CF, $F3, $FC       ; still on StripOff's page)
    ASSERT HIGH(MaskTab + 3) == HIGH(StripOff)

SECTION "blktab", ROMX[$6000], BANK[SHADEBANK]    ; after ShadeTab
    ASSERT SIZEOF("shadetab") <= $2000
BlkTab:                         ; [8 smax + 2c] = the row writer of colour (c * smax + 3) / 6
FOR S, 7
FOR C, 4
    dw RowEnd0 + (C * S + 3) / 6 * (RowEnd1 - RowEnd0)
ENDR
ENDR

SECTION "sprites", ROMX[$4000], BANK[SPRBANK]
    INCBIN "things.bin"
SprDataEnd:

; The second sprite bank: a copy of this one (code and tables at the same addresses), but
; for the runs of the sprites of kind bit 3 (mkthings.py), which must end before ours.
SECTION "sprites2", ROMX[$4E00], BANK[SPR2BANK]
    INCBIN "things2.bin"
    ASSERT $4E00 + SIZEOF("sprites2") <= SprDataEnd, "second sprite bank too full"
    MIRROR SPRBANK, SPR2BANK

; Unrolled row writers per colour, entered at RowEnd<c> - 6 * rows with HL = first byte,
; B = mask of the column's bits, C = its bits. Each bitplane is either cleared (AND) or
; set (OR), never both: 10 cycles per row.
SECTION "rowblocks", ROMX, BANK[SPRBANK]
MACRO ROWBLK
REPT NROWS
    ld a, [hl]
IF \1 & 1
    or c
ELSE
    and b
ENDC
    ld [hl+], a
    ld a, [hl]
IF \1 & 2
    or c
ELSE
    and b
ENDC
    ld [hl+], a
ENDR
ENDM
    ROWBLK 0
RowEnd0:
    jp ThRowDone
    ROWBLK 1
RowEnd1:
    jp ThRowDone
    ROWBLK 2
RowEnd2:
    jp ThRowDone
    ROWBLK 3
RowEnd3:
    jp ThRowDone
    ASSERT RowEnd2 - RowEnd1 == RowEnd1 - RowEnd0 && RowEnd3 - RowEnd2 == RowEnd1 - RowEnd0

; C = column x of a magnified sprite (D, the runs, and HL's push are kept). The next
; columns of the same strip byte that sample the same texel column through the same clip
; window get the same pixels, so they join this column's pass: their bits are added to
; hShadeW / hShadeC, and wDX, wDU move to the last column joined.
MergeCols:
    ld e, c
.next:
    ld a, e
    inc a
    and 3
    ret z                       ; the next column is in the next strip
    ld a, [wDX1]
    dec a
    cp e
    ret z                       ; the sprite's last column
    ld hl, wDU                  ; BC = u of column E + 1
    ld a, [wDUS]
    add [hl]
    ld b, a
    inc l
    ld a, [wDUS + 1]
    adc [hl]
    ld c, a
    xor [hl]
    and $FE
    ret nz                      ; another texel column (or sign)
    ldh a, [hShadeF]            ; slot page: the clip windows of E and E + 1
    ld h, a
    ld a, e
    add a
    ld l, a
    ld a, [hl+]
    inc l
    cp [hl]
    ret nz                      ; another top
    dec l
    ld a, [hl+]
    inc l
    cp [hl]
    ret nz                      ; another bottom
    ld hl, wDU
    ld a, b
    ld [hl+], a
    ld [hl], c
    inc e
    ld a, e
    ld [wDX], a
    ldh a, [hShadeW]            ; bits of a run of columns ending at E - 1: add E's
    ld b, a
    srl a
    srl a
    or b
    ldh [hShadeW], a
    cpl
    ldh [hShadeC], a
    jr .next

SECTION "pickups", ROMX, BANK[SPR2BANK]   ; after the second bank's runs, where the first
                                ; bank has runs of its own (not the mirrored code)
; Pick up the things listed for the player's cell that the player touches (centres
; within 31 units on both axes) and that can be picked up. Counts bonuses in wItems.
; The game passes the point in wPickX (game.asm PickMove: halfway along the frame's move, then
; the player's real position; its render position may be a predicted one).
; In SPR2BANK, whose tables are SPRBANK's: the caller maps it.
IF DEF(wPickX)
DEF PICK_X EQU wPickX
DEF PICK_Y EQU wPickX + 2
ELSE
DEF PICK_X EQU hPX
DEF PICK_Y EQU hPY
ENDC
; Pickups at the point halfway along this frame's move (from wTrOld, where Triggers left the
; player last frame), then at the player's position: a slow frame moves up to MAXTICKS x WALK
; units, more than an item's reach (31 each way), and could step over it. The halfway point is
; tried in the cell of the last render (wSimCell) as well as hCell. A move of 128 units
; or more on an axis (a respawn) skips the halfway point; so does a frame without a move,
; harmlessly. One pickup a frame (wPicked): the position is tried again next frame.
; In SPR2BANK, with Pickups: the caller maps it.
IF DEF(wPickX)
PickMove::
    ld a, [wTrOld]
    ld e, a
    ld a, [wTrOld + 1]
    ld d, a
    ld a, [wPosX + 1]
    ld l, a
    ld a, [wPosX + 2]
    ld h, a
    call .mid
    jr nz, .pos
    ld a, l
    ld [wPickX], a
    ld a, h
    ld [wPickX + 1], a
    ld a, [wTrOld + 2]
    ld e, a
    ld a, [wTrOld + 3]
    ld d, a
    ld a, [wPosY + 1]
    ld l, a
    ld a, [wPosY + 2]
    ld h, a
    call .mid
    jr nz, .pos
    ld a, l
    ld [wPickX + 2], a
    ld a, h
    ld [wPickX + 3], a
    ld a, [wSimCell]            ; in the cell of the last render too, if the move left it
    ld b, a
    ldh a, [hCell]
    cp b
    jr z, .here
    push af
    ld a, b
    ldh [hCell], a
    call Pickups
    pop af
    ldh [hCell], a
    ld a, [wPicked]
    and a
    ret nz
.here:
    call Pickups
    ld a, [wPicked]
    and a
    ret nz
.pos:
    ld hl, wPickX
    ld a, [wPosX + 1]
    ld [hl+], a
    ld a, [wPosX + 2]
    ld [hl+], a
    ld a, [wPosY + 1]
    ld [hl+], a
    ld a, [wPosY + 2]
    ld [hl], a
    jp Pickups
.mid:                           ; HL = new, DE = old -> HL = (new + old) / 2; Z if new - old
    push hl                     ; is within -128..127
    ld a, l
    sub e
    ld c, a
    ld a, h
    sbc d
    ld b, a
    ld a, c
    rlca
    ld a, b
    adc 0
    pop hl
    push af
    add hl, de
    sra h
    rr l
    pop af
    ret
ENDC

Pickups::
    ldh a, [hCell]
    ld l, a
    ld h, 0
    add hl, hl
    ld a, h
    add HIGH(SCELLTAB)
    ld h, a
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    or h
    jr z, .chain
    ld a, [hl+]
    ld c, a
.next:
    ld a, [hl+]
    push hl
    push bc
    call .one
    pop bc
    pop hl
    dec c
    jr nz, .next
.chain:                         ; then the cell's chain of movers: dropped items
    ld a, THBANK
    ldh [rSVBK], a
    ldh a, [hCell]
    ld l, a
    ld h, HIGH(wMovHead)
.link:
    ld a, [hl]                  ; the next node, $FF: the end
    cp $FF
    jr z, .end
    ld l, a
    ld h, HIGH(wMovNext)
    cp $80
    jr nc, .link                ; a node of a mover listed from another cell
    push hl
    call .one
    pop hl
    ld a, THBANK
    ldh [rSVBK], a
    jr .link
.end:
    ld a, 1
    ldh [rSVBK], a
    ret

.one:                           ; thing A: picked up if near and wanted
    ld e, a
    ld d, HIGH(wThGone)
    ld a, [de]
    and a
    ret nz
    ld l, e
    ld h, 0
    add hl, hl
    add hl, hl
    add hl, hl
    add hl, hl
    ld bc, wThings
    add hl, bc
    ld a, THBANK
    ldh [rSVBK], a
    ld a, [hl+]                 ; |x - px| <= 31
    ld c, a
    ld a, [hl+]
    ld b, a
    call .near
    ret nc
    ld a, [hl+]
    ld c, a
    ld a, [hl+]
    ld b, a
    push hl
    ld hl, PICK_Y
    call .near2
    pop hl
    ret nc
    inc l
    inc l
    ld a, [hl]                  ; sprite -> kind
    ld [wPickS], a
    ld a, l
    add 11 - 6                  ; T_EXTRA
    ld l, a
    ld a, [hl]
    ld [wPickE], a
    ld a, [wPickS]
    SPRHL 7
    ld a, [hl]
    bit 0, a
    ret z
    ld b, a
IF DEF(PICKLEN)
    call .want
    ret nc
ENDC
    ld a, 1
    ld [de], a                  ; gone
    ld a, [wPickE]
    ld [wPickHalf], a
    ld a, [wPickS]              ; for the game: the sprite + 1
    inc a
    ld [wPicked], a
    bit 1, b
    ret z
    ld hl, wItems
    inc [hl]
    ret
.near:                          ; BC = coordinate; carry if |BC - [PICK_X]| <= 31. Keeps HL, DE.
    push hl
    ld hl, PICK_X
    call .near2
    pop hl
    ret
.near2:                         ; ... against [HL]
    ld a, c
    sub [hl]
    ld c, a
    inc l
    ld a, b
    sbc [hl]
    ld b, a
    ld a, c
    add 31
    ld c, a
    ld a, b
    adc 0
    ret nz                      ; carry clear
    ld a, c
    cp 63
    ret
IF DEF(PICKLEN)
.want:                          ; carry if the player can use sprite [wPickS] (game: PickTab)
    ld a, [wPickS]
    ld c, a
    ld hl, PickTab
.w: ld a, [hl+]
    cp $FF
    scf
    ret z                       ; not listed: taken
    cp c
    jr z, .need
    ld a, l
    add PICKLEN - 1
    ld l, a
    jr nc, .w
    inc h
    jr .w
.need:
    push de
    ld e, [hl]
    ld d, HIGH(wHealth)
    inc hl
    inc hl
    inc hl
    bit 6, [hl]                 ; a weapon the player does not have: taken
    jr z, .n
    ld a, [wHave]
    and a
    jr nz, .n
    pop de
    scf
    ret
.n: inc hl
    ld a, [de]
    cp [hl]
    pop de
    ret
ENDC
PickupsEnd:
    ASSERT PickupsEnd <= SprDataEnd, "Pickups would overwrite the mirrored code"
