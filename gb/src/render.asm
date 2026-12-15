; Cell/portal traversal and range setup: from the player's view to per-column span lists.
;
; Bit-exact with tools/gbmodel/gbrender.py (Renderer.render). All products and quotients
; are additions of logarithms from ROM tables; log sums are kept "biased" (L + $8000,
; unsigned) and saturate instead of overflowing.
;
; Memory: map data in ROM bank MAPBANK (tools/gbmodel/mkmap.py); vertex cache in WRAMX
; bank 2 (selected while traversing); span lists and clip windows in WRAM0.
INCLUDE "consts.inc"
INCLUDE "texture.inc"

DEF MAPBANK   EQU 46
DEF MAXDEPTH  EQU 28
DEF EYE       EQU 41
DEF VXL       EQU $40           ; map bank pages: vertex x low/high, y low/high (+0..2 by id)
DEF VXH       EQU $43
DEF VYL       EQU $46
DEF VYH       EQU $49
    ASSERT VXH == VXL + 3 && VYL == VXH + 3 && VYH == VYL + 3 ; GetVertex: INC H
DEF SECTORS   EQU $4C00
DEF CELLS     EQU $4F00
DEF wVStamp   EQU $D000         ; vertex cache pages: +0 stamp, +3 theta lo, +6 theta hi,
                                ; +9 log dist lo, +12 log dist hi ($80 = degenerate)
; Window queue (bank 7). Cells are walked one queued window at a time, nearest entry portal
; first; a window that touches its cell's last queued window is merged into it. At any time
; each open column belongs to one queued window, so any walking order keeps every column front
; to back. Entries are kept as parallel arrays of MAXPEND bytes.
DEF QBANK     EQU 7
DEF MAXPEND   EQU 32
DEF MAXVISITS EQU 200
DEF wQ        EQU $DD00         ; +0 key hi, +32 key lo, +64 sequence, +96 cell, +128 xl, +160 xr,
                                ; +192 entry piece
DEF QKH       EQU 0
DEF QKL       EQU 32
DEF QSQ       EQU 64
DEF QCL       EQU 96
DEF QXL       EQU 128
DEF QXR       EQU 160
DEF QEN       EQU 192
DEF wLastQ    EQU $DF00         ; per cell: index of its last queued window, $FF = none
DEF wVPos     EQU $DFF8         ; hPX, hPY of the last render (bank 2): the vertex cache's
                                ; stamp hFrame advances only when they change
    ASSERT hPY == hPX + 2

DEF SLOWW EQU 6                 ; ranges at most this wide always use the slow (16.8) edges

; WRAM0 range-setup temporaries
DEF wTA    EQU wRange + 0       ; theta of vertex a
DEF wLA    EQU wRange + 2       ; log distance of vertex a
DEF wC1    EQU wRange + 4
DEF wC2    EQU wRange + 5
DEF wLogc  EQU wRange + 6       ; log of the line's distance from the viewer
DEF wK0b   EQU wRange + 8       ; biased log(80 / c)
DEF wGam   EQU wRange + 10      ; view - phi
DEF wBA1   EQU wRange + 12      ; biased log(80/c * sin(gam - psi1) / cos psi1)
DEF wS1    EQU wRange + 14
DEF wBA2   EQU wRange + 15      ; biased log(80/c * cos gam / 40)
DEF wS2    EQU wRange + 17
DEF wBA1e  EQU wRange + 18      ; as wBA1 at the last column (fast-path test only)
DEF wMaxLh EQU wRange + 20
DEF wTmpL  EQU wRange + 22
DEF wBackF EQU wRange + 24      ; back sector floor - eye
DEF wBackC EQU wRange + 26      ; back sector ceiling - eye
DEF wFCeil EQU wRange + 28      ; front ceiling - eye, after the sky hack
DEF wVar   EQU wRange + 30      ; portal variant: bit0 upper wall, bit1 lower wall
DEF wPrevT EQU wRange + 36      ; vertex b (hPVb): theta, log distance (a cell's pieces
    ASSERT wK0b == wLogc + 2 && wGam == wLogc + 4 && HIGH(wLogc) == HIGH(wGam + 1), "DoPiece steps L through them"
    ASSERT HIGH(wTA) == HIGH(wLA + 1) && HIGH(wTA) == HIGH(wPrevT + 3) && wLA == wTA + 2, "DoPiece steps L through them"
                                ; chain: the next piece's a is usually this b)
DEF wQN    EQU wRange + 40      ; queued windows
DEF wQSeq  EQU wRange + 41      ; windows queued so far this frame
DEF wQVis  EQU wRange + 42      ; cell walks so far this frame

SECTION "render hram", HRAM
hFrame::    ds 1
hEye::      ds 2
hCell::     ds 1        ; in: the viewer's cell
hFog::      ds 2        ; in: fog limit, log2(distance)*2048 ^ $8000; portals beyond are not entered ($FFFF: off)
hDepth:     ds 1
hXL:        ds 1        ; current window [hXL, hXR)
hXR:        ds 1
hPCnt:      ds 1        ; pieces left in the current run of the current cell
hPCnt2:     ds 1        ; pieces in the second run (from the cell's first piece)
hPBase:     ds 2        ; the current cell's first piece record
hStop:      ds 1        ; nonzero: stop the walk at the first front piece reaching hXR
hEntry:     ds 1        ; entry piece of the window PopMin took ($FF: none)
hPPtr:      ds 2        ; next piece record
hSec:       ds 1        ; current cell's sector
hFH:        ds 2        ; floor - eye
hCH:        ds 2        ; ceiling - eye
hSC:        ds 1        ; ceiling and floor shades
hSF:        ds 1
hLDim:      ds 1        ; the front sector's light dim, in shade rows (sector light effects)
hPc:                    ; copy of the current piece record
hPVa:       ds 2
hPVb:       ds 2
hPPhi:      ds 2
hPNbr:      ds 1
hPRev:      ds 1        ; portals: the reverse piece's index in cell hPNbr ($FF: none)
hPFlags:    ds 1
hPLight:    ds 1
hEi:        ds 1        ; MakeEdge: LOW(wSE + 6 * edge)
hSh:        ds 1
hWm1:       ds 1        ; range width - 1
hHalf::     ds 1        ; in: 1 = 40-column mode (even columns only, each shown 4 pixels wide)
hStr2::     ds 1        ; 2 * column stride: 2, or 4 in 40-column mode

SECTION "render", ROM0

; HL += DE (DE signed), saturating to $0000..$FFFF. Keeps A.
MACRO SATADD
    bit 7, d
    add hl, de                  ; (keeps Z)
    jr nz, .neg\@
    jr nc, .done\@
    ld hl, $FFFF
    jr .done\@
.neg\@:
    jr c, .done\@
    ld hl, 0
.done\@:
ENDM

; HL = address of the record of cell A
MACRO CELLADDR
    ld l, a
    ld h, 0
    add hl, hl
    add hl, hl
    ld a, h
    add HIGH(CELLS)
    ld h, a
ENDM

; HL = address of the record of sector A
MACRO SECTADDR
    ld l, a
    ld h, 0
    add hl, hl
    add hl, hl
    add hl, hl
    ld a, h
    add HIGH(SECTORS)
    ld h, a
ENDM

; Render the view from hPX, hPY, hViewAngle in cell hCell into the span lists.
RenderView::
    ldh a, [hHalf]
    inc a
    add a
    ldh [hStr2], a
    ld a, BANK(ClearColumns)
    ld [rROMB0], a
    call ClearColumns
    call ThingsBegin
    call GridBegin              ; (same bank)
    call nz, GridLogs
    ld a, $FF
    ldh [hPVb + 1], a           ; no vertex remembered (indices are < $FF00)
    ld a, 2
    ldh [rSVBK], a
    ld hl, wVPos                ; same position as the last render (turning only): theta and
    ld c, LOW(hPX)              ; log distance depend only on it, so the cache stays valid
    ld b, 4
    ld d, 0
.pos:
    ldh a, [c]
    cp [hl]
    jr z, .same
    ld [hl], a
    inc d
.same:
    inc c
    inc l
    dec b
    jr nz, .pos
    ldh a, [hFrame]
    dec d
    inc d
    jr z, .stamp
    inc a
    jr nz, .stamp
    ld hl, wVStamp              ; stamp wrapped: invalidate the whole cache
    ld bc, 3 * 256
.clr:
    xor a
    ld [hl+], a
    dec bc
    ld a, b
    or c
    jr nz, .clr
    inc a
.stamp:
    ldh [hFrame], a
    ld a, MAPBANK
    ld [rROMB0], a
    ldh a, [hCell]
    CELLADDR
    ld a, [hl]
    SECTADDR
    ld a, l
    or 7
    ld l, a
    ld a, [hl]                  ; door slot + 1: from 5 on, a moving floor, read from RAM
    cp 5
    jr c, .romfloor
    add a
    add LOW(wDoorC)
    ld l, a
    ld h, HIGH(wDoorC)
    jr .eye
.romfloor:
    ld a, l
    and $F8
    ld l, a
.eye:
    ld a, [hl+]
    add EYE
    ldh [hEye], a
    ld a, [hl]
    adc 0
    ldh [hEye + 1], a
    xor a
    ldh [hDepth], a
    ld [wQN], a
    ld [wQSeq], a
    ld [wQVis], a
    ld a, QBANK
    ldh [rSVBK], a
    ld hl, wLastQ
    ld a, $FF
    ld c, 256 / 16
.clq:
    REPT 16
    ld [hl+], a
    ENDR
    dec c
    jr nz, .clq
    ld a, $FF                   ; the viewer's cell, all columns, walked whole
    ldh [hPRev], a
    ld hl, 0
    ld bc, NCOLS
    ldh a, [hCell]
    call Enqueue7
.walk:
    ld a, [wQN]
    and a
    jr z, .walked
    ld a, [wQVis]
    cp MAXVISITS
    jr z, .walked
    inc a
    ld [wQVis], a
    ld a, QBANK
    ldh [rSVBK], a
    call PopMin
    ld e, a
    ld a, 2
    ldh [rSVBK], a
    ld a, e
    call RenderCell
    jr .walk
.walked:
    ld a, 2
    ldh [rSVBK], a
    ld a, BANK(FillHoles)
    ld [rROMB0], a
    call FillHoles
    ld a, 1
    ldh [rSVBK], a
    ret

; A = cell, B = xl, C = xr, hEntry = entry piece. A cell's pieces form one closed chain. Entered
; through a portal, the walk starts after the portal's reverse piece k (seen from behind): more
; back-facing pieces of the near side, then the front-facing far side from left to right, then
; the near side again. So it stops at the first front piece whose right column reaches xr
; (DoPiece), and pieces k+1..n-1 are walked, then 0..k-1. With no entry, all n from piece 0.
RenderCell:
    ld e, a
    ld a, b
    ldh [hXL], a
    ld a, c
    ldh [hXR], a
    ld a, e
    call ThingsInCell
    ld a, MAPBANK
    ld [rROMB0], a
    ld a, e
    CELLADDR
    ld a, [hl+]
    ldh [hSec], a
    ld a, [hl+]
    ld d, a                     ; n
    ld a, [hl+]
    ldh [hPBase], a
    ld e, a
    ld a, [hl]
    ldh [hPBase + 1], a
    ld h, a
    ld l, e
    ldh a, [hEntry]
    cp $FF
    jr z, .whole
    ldh [hPCnt2], a             ; second run: k pieces from the first
    cpl
    add d
    ldh [hPCnt], a              ; first run: n - 1 - k pieces from k + 1
    ld a, 1
    ldh [hStop], a
    ldh a, [hEntry]
    inc a
    ld e, a
    add a
    add a
    add e
    add a                       ; 10 * (k + 1)
    add l
    ld l, a
    jr nc, .ptr
    inc h
    jr .ptr
.whole:
    ld a, d
    ldh [hPCnt], a
    xor a
    ldh [hPCnt2], a
    ldh [hStop], a
.ptr:
    ld a, l
    ldh [hPPtr], a
    ld a, h
    ldh [hPPtr + 1], a
    call LoadSector
    ld a, GRIDBANK              ; (DoPiece maps MAPBANK again)
    ld [rROMB0], a
    call GridCtx
.piece:
    ldh a, [hPCnt]
    and a
    jr z, .run2
    dec a
    ldh [hPCnt], a
    call DoPiece
    jr .piece
.run2:
    ldh a, [hPCnt2]
    and a
    ret z
    ldh [hPCnt], a
    xor a
    ldh [hPCnt2], a
    ldh a, [hPBase]
    ldh [hPPtr], a
    ldh a, [hPBase + 1]
    ldh [hPPtr + 1], a
    jr .piece

; Front sector variables from hSec. MAPBANK must be mapped.
LoadSector:
    ldh a, [hSec]
    SECTADDR
    ldh a, [hEye]
    ld c, a
    ldh a, [hEye + 1]
    ld b, a
    ld a, [hl+]
    sub c
    ldh [hFH], a
    ld a, [hl+]
    sbc b
    ldh [hFH + 1], a
    ld a, [hl+]
    ld e, a
    ld a, [hl+]
    ld d, a
    ld a, [hl+]
    ldh [hSC], a
    ld a, [hl+]
    ldh [hSF], a
    ld a, [hl+]                 ; light slot: 0 none, else its shades and dim are in RAM
    and a
    call nz, LightSlot
    ldh [hLDim], a
    ld a, [hl]                  ; door slot + 1: the ceiling moves, read it from RAM
    and a
    call nz, DoorCeil
    call c, .floor              ; a moving floor
    ld a, e
    sub c
    ldh [hCH], a
    ld a, d
    sbc b
    ldh [hCH + 1], a
    ret
.floor:
    ld a, [hl+]
    sub c
    ldh [hFH], a
    ld a, [hl]
    sbc b
    ldh [hFH + 1], a
    ret

; A = light slot (1..), HL = the sector record + 7 -> hSC, hSF from wLight with the record's
; hues; A = the dim. Keeps BC, DE, HL.
LightSlot:
    push hl
    push bc
    ld b, a
    dec l                       ; (records are 8-aligned)
    dec l
    ld a, [hl-]
    and $E0
    ldh [hSF], a
    ld a, [hl]
    and $E0
    ldh [hSC], a
    ld a, b
    call SlotAddr
    ldh a, [hSC]
    or [hl]
    ldh [hSC], a
    inc l
    ldh a, [hSF]
    or [hl]
    ldh [hSF], a
    inc l
    ld a, [hl]
    pop bc
    pop hl
    ret

; A = light slot, HL = the sector record + 6 -> hShadeC, hShadeF from wLight with the
; record's hues
FogSlot:
    ld b, a
    dec l
    ld a, [hl-]
    and $E0
    ldh [hShadeF], a
    ld a, [hl]
    and $E0
    ldh [hShadeC], a
    ld a, b
    call SlotAddr
    ldh a, [hShadeC]
    or [hl]
    ldh [hShadeC], a
    inc l
    ldh a, [hShadeF]
    or [hl]
    ldh [hShadeF], a
    ret

; A = light slot (1..) -> HL = its wLight entry (ceiling shade, floor shade, dim)
SlotAddr:
    ld l, a
    add a
    add l
    add LOW(wLight) - 3
    ld l, a
    ld h, HIGH(wLight)
    ret

; A = door slot + 1 -> DE = the door's current ceiling. Keeps BC. For a moving floor
; (slot + 1 = 5 + 2k: the slots 4 + 2k, 5 + 2k hold its ceiling and floor), carry set and
; HL = its current floor.
DoorCeil:
    add a
    add LOW(wDoorC) - 2
    ld l, a
    ld h, HIGH(wDoorC)
    ld a, [hl+]
    ld e, a
    ld d, [hl]
    inc l
    ld a, LOW(wDoorC) + 9
    cp l
    ret

; Carry if the current portal piece lies wholly beyond the fog distance hFog. Its nearest point
; is the foot of the perpendicular from the viewer if that falls between its ends (their
; along-line offsets, cos(theta - phi), differ in sign), else its nearer end. A = 0: wLogc
; holds the line distance; else it is worked out here. Keeps BC.
FogFar:
    ld e, a
    ldh a, [hFog + 1]
    cp $FF
    ret z                       ; fog off (carry clear)
    ld hl, hPPhi
    ld a, [wTA]
    sub [hl]
    inc l
    ld a, [wTA + 1]
    sbc [hl]
    add $40
    ld d, a
    dec l
    ld a, [wPrevT]
    sub [hl]
    inc l
    ld a, [wPrevT + 1]
    sbc [hl]
    add $40
    xor d
    bit 7, a
    jr z, .ends
    ld a, e                     ; the foot: line distance
    and a
    jr z, .known
    push bc
    ld hl, hPPhi
    ld a, [wTA]
    sub [hl]
    ld e, a
    inc l
    ld a, [wTA + 1]
    sbc [hl]
    ld d, a
    call LogSin
    pop bc
    and a
    ret z                       ; through the viewer: near (carry clear)
    ld a, [wLA]
    add e
    ld e, a
    ld a, [wLA + 1]
    adc d
    ld d, a
    bit 7, d
    jr z, .cmp
    cp $C0
    jr nc, .cmp
    ld de, $C000
    jr .cmp
.known:
    ld a, [wLogc]
    ld e, a
    ld a, [wLogc + 1]
    ld d, a
    jr .cmp
.ends:                          ; the nearer end (signed compare)
    ld a, [wLA]
    ld e, a
    ld a, [wLA + 1]
    ld d, a
    xor $80
    ld h, a
    ld a, [wPrevT + 3]
    xor $80
    ld l, a
    ld a, [wPrevT + 2]
    sub e
    ld a, l
    sbc h
    jr nc, .cmp
    ld a, [wPrevT + 2]
    ld e, a
    ld a, [wPrevT + 3]
    ld d, a
.cmp:                           ; carry iff DE (signed log) > fog
    ld a, d
    xor $80
    ld d, a
    ldh a, [hFog + 1]
    cp d
    ret nz
    ldh a, [hFog]
    cp e
    ret

; Queue window [B, C) of cell A, entered through the current piece: its key is the nearer of
; the piece's vertex distances (log). Called from DoPiece (bank 2), returns in bank 2.
Enqueue:
    ld e, a
    ld a, [wLA]
    ld l, a
    ld a, [wLA + 1]
    ld h, a
    ld a, [wPrevT + 2]          ; vertex b nearer?
    sub l
    ld a, [wPrevT + 3]
    sbc h
    jr nc, .ka
    ld a, [wPrevT + 2]
    ld l, a
    ld a, [wPrevT + 3]
    ld h, a
.ka:
    ld a, QBANK
    ldh [rSVBK], a
    ld a, e
    call Enqueue7
    ld a, 2
    ldh [rSVBK], a
    ret

; Queue window [B, C) of cell A with key HL and entry piece hPRev. A window merged into the
; cell's last queued window keeps that one's entry (any entry portal is on the near side).
; Bank 7 is mapped.
Enqueue7:
    ld e, a
    ld d, h                     ; key hi
    ld a, l
    ldh [hTmp], a               ; key lo
    ld h, HIGH(wLastQ)
    ld l, e
    ld a, [hl]
    cp $FF
    jr z, .new
    ld h, HIGH(wQ)              ; does it touch the cell's last queued window?
    add QXR
    ld l, a
    ld a, [hl]
    cp b
    jr c, .new                  ; ends before xl
    ld a, l
    sub QXR - QXL
    ld l, a
    ld a, c
    cp [hl]
    jr c, .new                  ; starts after xr
    ld a, b                     ; merge: xl = min, xr = max, key = min
    cp [hl]
    jr nc, .m1
    ld [hl], b
.m1:
    ld a, l
    add QXR - QXL
    ld l, a
    ld a, [hl]
    cp c
    jr nc, .m2
    ld [hl], c
.m2:
    ld a, l
    sub QXR - QKH
    ld l, a
    ld a, d
    cp [hl]
    jr c, .mk                   ; new key hi smaller
    ret nz
    ld a, l
    add QKL
    ld l, a
    ldh a, [hTmp]
    cp [hl]
    ret nc
    ld [hl], a
    ret
.mk:
    ld [hl], d
    ld a, l
    add QKL
    ld l, a
    ldh a, [hTmp]
    ld [hl], a
    ret
.new:
    ld a, [wQN]
    cp MAXPEND
    ret z                       ; full (never seen): the window stays dark
    ld l, a
    inc a
    ld [wQN], a
    ld h, HIGH(wLastQ)
    ld a, l
    ld l, e
    ld [hl], a
    ld l, a
    ld h, HIGH(wQ)
    ld [hl], d                  ; key hi
    ld a, l
    add QKL
    ld l, a
    ldh a, [hTmp]
    ld [hl], a
    ld a, l
    add QSQ - QKL
    ld l, a
    ld a, [wQSeq]
    ld [hl], a
    inc a
    ld [wQSeq], a
    ld a, l
    add QCL - QSQ
    ld l, a
    ld [hl], e
    ld a, l
    add QXL - QCL
    ld l, a
    ld [hl], b
    ld a, l
    add QXR - QXL
    ld l, a
    ld [hl], c
    add QEN - QXR
    ld l, a
    ldh a, [hPRev]
    ld [hl], a
    ret

; Take the queued window with the smallest (key, sequence): A = cell, B = xl, C = xr,
; hEntry = entry piece. Bank 7 is mapped.
PopMin:
    ld h, HIGH(wQ)
    ld c, 0                     ; best
    ld e, 1                     ; candidate
.scan:
    ld a, [wQN]
    cp e
    jr z, .found
    jr c, .found
    ld l, c
    ld a, [hl]
    ld l, e
    cp [hl]
    jr c, .next                 ; best key hi smaller
    jr nz, .take
    ld a, c
    add QKL
    ld l, a
    ld d, [hl]
    ld a, e
    add QKL
    ld l, a
    ld a, d
    cp [hl]
    jr c, .next
    jr nz, .take
    ld a, c
    add QSQ
    ld l, a
    ld d, [hl]
    ld a, e
    add QSQ
    ld l, a
    ld a, d
    cp [hl]
    jr c, .next
.take:
    ld c, e
.next:
    inc e
    jr .scan
.found:
    ld a, c                     ; read the window
    add QEN
    ld l, a
    ld a, [hl]
    ldh [hEntry], a
    ld a, c
    add QCL
    ld l, a
    ld e, [hl]
    add QXL - QCL
    ld l, a
    ld a, [hl]
    ldh [hTmp], a
    ld a, l
    add QXR - QXL
    ld l, a
    ld a, [hl]
    ldh [hTmp + 1], a
    ld h, HIGH(wLastQ)          ; no longer queued
    ld l, e
    ld a, [hl]
    cp c
    jr nz, .nl
    ld [hl], $FF
.nl:
    ld a, [wQN]                 ; move the last entry into its place
    dec a
    ld [wQN], a
    cp c
    jr z, .done
    ld b, a                     ; B = last index, C = freed index
    ld h, HIGH(wQ)
    ld a, b
    add 0
    ld l, a
    ld d, [hl]
    ld a, c
    add 0
    ld l, a
    ld [hl], d
    ld a, b
    add 32
    ld l, a
    ld d, [hl]
    ld a, c
    add 32
    ld l, a
    ld [hl], d
    ld a, b
    add 64
    ld l, a
    ld d, [hl]
    ld a, c
    add 64
    ld l, a
    ld [hl], d
    ld a, b
    add 96
    ld l, a
    ld d, [hl]
    ld a, c
    add 96
    ld l, a
    ld [hl], d
    ld a, b
    add 128
    ld l, a
    ld d, [hl]
    ld a, c
    add 128
    ld l, a
    ld [hl], d
    ld a, b
    add 160
    ld l, a
    ld d, [hl]
    ld a, c
    add 160
    ld l, a
    ld [hl], d
    ld a, b
    add 192
    ld l, a
    ld d, [hl]
    ld a, c
    add 192
    ld l, a
    ld [hl], d
    ld a, c
    add QCL
    ld l, a
    ld l, [hl]                  ; the moved window's cell: its last-queued index moves too
    ld h, HIGH(wLastQ)
    ld a, [hl]
    cp b
    jr nz, .done
    ld [hl], c
.done:
    ldh a, [hTmp]
    ld b, a
    ldh a, [hTmp + 1]
    ld c, a
    ld a, e
    ret

; HL = vertex id -> DE = theta, BC = log distance; carry set if the vertex is at the viewer.
GetVertex:
    ld a, h
    add HIGH(wVStamp)
    ld h, a
    ldh a, [hFrame]
    cp [hl]
    jr z, .cached
    ld [hl], a
    push hl
    ld a, MAPBANK
    ld [rROMB0], a
    ld a, h                     ; the vertex's x and y pages are 3 apart: INC H keeps the carry
    sub HIGH(wVStamp) - VXL
    ld h, a
    ldh a, [hPX]                ; BC = x - px
    ld c, a
    ld a, [hl]
    sub c
    ld c, a
    inc h
    inc h
    inc h
    ldh a, [hPX + 1]
    ld b, a
    ld a, [hl]
    sbc b
    ld b, a
    inc h
    inc h
    inc h
    ldh a, [hPY]                ; DE = y - py
    ld e, a
    ld a, [hl]
    sub e
    ld e, a
    inc h
    inc h
    inc h
    ldh a, [hPY + 1]
    ld d, a
    ld a, [hl]
    sbc d
    ld d, a
    call VertexAngleD           ; DE = theta, BC = log distance (all 0 and carry: degenerate)
    pop hl
    jr nc, .ok
    ld b, $80
.ok:
    inc h
    inc h
    inc h
    ld [hl], e
    inc h
    inc h
    inc h
    ld [hl], d
    inc h
    inc h
    inc h
    ld [hl], c
    inc h
    inc h
    inc h
    ld [hl], b
    ld a, b
    rla                         ; carry = degenerate marker
    ret
.cached:
    ld a, h
    add 3
    ld h, a
    ld e, [hl]
    add 3
    ld h, a
    ld d, [hl]
    add 3
    ld h, a
    ld c, [hl]
    add 3
    ld h, a
    ld b, [hl]
    ld a, b
    rla                         ; carry = degenerate marker
    ret

; DE = angle -> DE = log2|sin| (5.11, signed), A = sign (1, $FF, 0 when sin = 0). Uses HL, B.
LogCos:
    ld a, d
    add $40
    ld d, a
    jr LogSin

; A = column -> DE = log2|sin(gam - psi)| (5.11), A = its sign, wTmpL = log2 cos psi.
; Uses HL, BC. Falls into LogSin.
ColLogSin:
    ld l, a
    ld h, 0
    add hl, hl
    add hl, hl
    ld de, ColPsi
    add hl, de
    ld a, [hl+]
    ld c, a
    ld a, [hl+]
    ld b, a
    ld a, [hl+]
    ld [wTmpL], a
    ld a, [hl]
    ld [wTmpL + 1], a
    ld hl, wGam
    ld a, [hl+]
    sub c
    ld e, a
    ld a, [hl]
    sbc b
    ld d, a
LogSin:
    ld b, 1
    bit 7, d
    jr z, .pos
    res 7, d
    ld b, $FF
.pos:
    ld a, d
    or e
    jr nz, .nz
    ld de, $8000
    xor a
    ret
.nz:
    ld a, d
    cp $40
    jr c, .look                 ; < $4000
    jr nz, .fold
    ld a, e
    and a
    jr nz, .fold
    ld de, $3FFF                ; exactly 90 degrees
    jr .look
.fold:
    xor a                       ; DE = $8000 - DE
    sub e
    ld e, a
    ld a, $80
    sbc d
    ld d, a
.look:
    ld h, d
    ld l, e
    LOOKUP16 LOGSINQ_LO, LOGSINQ_HI, e, d
    ld a, b
    ret

; Exp24 inline: on its small path (C = 0) it jumps to \1; the big path falls through.
MACRO EXP24
    ld a, h
    cp $C0
    jr nc, .big\@
    LOOKUP64 EXP88_LO, EXP88_HI, e, d
    ld c, 0
    jr \1
.big\@:
    sub $40
    ld h, a
    LOOKUP64 EXP88_LO, EXP88_HI, d, c
    ld e, 0
    bit 7, c
    jr z, .end\@
    ld c, $7F
    ld de, $FFFF
.end\@:
ENDM

; HL = biased log B -> CDE = 2^((B - $8000)/2048) in 16.8, capped at $7FFFFF.
Exp24:
    ld a, h
    cp $C0
    jr nc, .big
    LOOKUP64 EXP88_LO, EXP88_HI, e, d
    ld c, 0
    ret
.big:
    sub $40
    ld h, a
    LOOKUP64 EXP88_LO, EXP88_HI, d, c
    ld e, 0
    bit 7, c
    ret z
    ld c, $7F
    ld de, $FFFF
    ret

; \1\2 = j (0..$4000, view angle + 8192) -> A = first column whose centre is right of it
; (in 40-column mode, the first even one): a table per mode (gen.py). \1 is changed.
MACRO SCREENCOL
    xor a
    bit 6, \1
    jr nz, .edge\@
    ldh a, [hHalf]
    add SCOL_BANK
    ld [rROMB0], a
    set 6, \1
    ld a, [\1\2]
.edge\@:
ENDM


; DE = log|sin(gam - psi)|, wTmpL = log cos psi (ColLogSin) -> HL = biased log of
; 80/c * |sin(gam - psi)| / cos psi. Keeps BC.
MACRO BA_FROM_LS
    ld a, [wK0b]
    ld l, a
    ld a, [wK0b + 1]
    ld h, a
    SATADD
    ld a, [wTmpL]
    cpl
    ld e, a
    ld a, [wTmpL + 1]
    cpl
    ld d, a
    inc de
    SATADD
ENDM

; A = sign, DE = log|sin(gam - psi)|, wTmpL = log cos psi (ColLogSin) of a column ->
; hShadeW = the wall's shade at that column's depth.
MACRO SHADE_FROM_LS
    and a
    ld a, 255
    jr z, .bucket\@
    ld a, [wLogc]               ; Bz = (logc ^ $8000) - lsm + lcpsi
    ld l, a
    ld a, [wLogc + 1]
    xor $80
    ld h, a
    xor a
    sub e
    ld e, a
    ld a, 0
    sbc d
    ld d, a
    SATADD
    ld a, [wTmpL]
    ld e, a
    ld a, [wTmpL + 1]
    ld d, a
    SATADD
    xor a
    bit 7, h
    jr z, .bucket\@
    ld a, l
    rla
    ld a, h
    rla                         ; A = ((HL - $8000) >> 7) & $FF
.bucket\@:
    ld [wBucket], a
    ld l, a
    ldh a, [hPLight]
    add HIGH(ShadeTab)
    ld h, a
    ld a, SHADEBANK
    ld [rROMB0], a
    ld a, [hl]
    ldh [hShadeW], a
ENDM

; MakeEdge's start value: DE = log|h| -> wSE + 6*edge, first 3 bytes; HL = that + 2.
; Destroys all.
MACRO EDGE_START
    ; v = min(exp(BA1 + lh), VCAP) * sign
    ld a, [wS1]
    and a
    jr z, .v0\@
    ld a, [wBA1]
    ld l, a
    ld a, [wBA1 + 1]
    ld h, a
    SATADD
    EXP24 .vok\@
    ld a, c
    cp $20
    jr c, .vok\@
    ld c, $20
    ld de, 0
    jr .vok\@
.v0\@:
    ld c, 0
    ld de, 0
.vok\@:
    ; start = base - sh*s1*v: subtract when the signs agree. base = (48 + YBIAS) * 256 + r,
    ; r = $FF for edges 0 and 2, 0 for 1 and 3 (24 bits, as negating v and adding base)
    ld a, [wS1]
    ld b, a
    ldh a, [hSh]
    xor b
    add a                       ; carry: the signs differ
    ldh a, [hEi]
    ld l, a                     ; HL = this edge in wSE
    ld h, HIGH(wSE)
    jr c, .vadd\@
    rra                         ; bit 1: the edge index's bit 0
    rra
    sbc a
    cpl                         ; r
    sub e
    ld e, a
    ld a, 48 + YBIAS
    sbc d
    ld d, a
    ld a, 0
    sbc c
    ld c, a
    jr .vput\@
.vadd\@:
    rra
    rra
    sbc a
    cpl                         ; r
    add e
    ld e, a
    ld a, d
    adc 48 + YBIAS
    ld d, a
    ld a, c
    adc 0
    ld c, a
.vput\@:
    ld [hl], e
    inc l
    ld [hl], d
    inc l
    ld [hl], c
ENDM

; Edge A (0 top, 1 bottom, 2 back top, 3 back bottom) for height DE (relative to the eye)
; -> wSE + 6*A: 16.8 start at the first column and 16.8 step.
MakeEdge:
    ld l, a
    add a
    add l
    add a
    add LOW(wSE)
    ldh [hEi], a                ; LOW(wSE + 6*A)
    ld a, d
    or e
    jr nz, .nz
    ldh a, [hEi]
    ld l, a
    ld h, HIGH(wSE)
    rra                         ; bit 1: A's bit 0
    rra
    ld a, $FF
    jr nc, .r0
    xor a
.r0:
    ld [hl+], a
    ld a, (48 + YBIAS)
    ld [hl+], a
    xor a
    ld [hl+], a
    ld [hl+], a
    ld [hl+], a
    ld [hl], a
    ret
.nz:
    ld a, d
    ldh [hSh], a
    bit 7, d
    jr z, .pos
    xor a
    sub e
    ld e, a
    sbc a
    sub d
    ld d, a
.pos:
    ld h, d
    ld l, e
    LOOKUP64 LOG_LO, LOG_HI, e, d       ; DE = log|h|
    ldh a, [hWm1]                       ; one column wide: no step, and always the slow
    and a                               ; path (no max for the fast-path test)
    jp z, .one
.wide:
    cp SLOWW                            ; narrow ranges take the slow path: no max either
    jr c, .nomax
    ld hl, wMaxLh                       ; track the largest log|h| for the fast-path test
    ld a, e
    sub [hl]
    inc l
    ld a, d
    sbc [hl]
    jr c, .nomax
    ld [hl], d
    dec l
    ld [hl], e
.nomax:
    push de
    EDGE_START                          ; HL = this edge + 2
    ; step = sh*s2*min(exp(BA2 + lh), SCAP)
    pop de
    push hl
    ld a, [wS2]
    and a
    jr z, .s0
    ld a, [wBA2]
    ld l, a
    ld a, [wBA2 + 1]
    ld h, a
    SATADD
    EXP24 .sok
    ld a, c
    and a
    jr z, .sok
    ld c, 1
    ld de, 0
    jr .sok
.s0:
    ld c, 0
    ld de, 0
.sok:
    ld a, [wS2]
    ld b, a
    ldh a, [hSh]
    xor b
    add a
    jr nc, .spos
    xor a
    sub e
    ld e, a
    ld a, 0
    sbc d
    ld d, a
    sbc a                       ; -borrow - C (no borrow out needed)
    sub c
    ld c, a
.spos:
    ldh a, [hHalf]              ; 40-column mode: the step is per two columns
    and a
    jr z, .sput
    sla e
    rl d
    rl c
.sput:
    pop hl
    inc l
    ld [hl], e
    inc l
    ld [hl], d
    inc l
    ld [hl], c
    ret
.one:
    EDGE_START
    ret

    ASSERT LOW(wSE) % 8 == 0 && LOW(wSE) <= 256 - 24, "hEi: bit 1 is the edge's bit 0"

; Copy edge \1 from wSE (16.8) to the fast-path HRAM edge (8.8).
MACRO EDGE_FAST
    ld a, [wSE + 6 * \1]
    ldh [hTopF + 4 * \1], a
    ld a, [wSE + 6 * \1 + 1]
    ldh [hTopF + 4 * \1 + 1], a
    ld a, [wSE + 6 * \1 + 3]
    ldh [hTopF + 4 * \1 + 2], a
    ld a, [wSE + 6 * \1 + 4]
    ldh [hTopF + 4 * \1 + 3], a
ENDM

; One piece of the current cell: back-face test, column range, then wall or portal.
DoPiece:
    ld a, MAPBANK
    ld [rROMB0], a
    ; axis-aligned lines: exact side test on one coordinate, before any vertex work
    ldh a, [hPPtr]
    add 8
    ld l, a
    ldh a, [hPPtr + 1]
    adc 0
    ld h, a
    ld b, [hl]                  ; flags
    ld a, b
    and %00011000
    jr z, .full
    ld a, l
    sub 8
    ld l, a
    jr nc, .va
    dec h
.va:
    ld e, [hl]                  ; vertex a
    inc hl
    ld d, [hl]
    ld a, VXL
    ld c, LOW(hPX)
    bit 3, b
    jr nz, .ax
    ld a, VYL
    ld c, LOW(hPY)
.ax:
    add d
    ld h, a
    ld l, e
    add 3
    ld d, a                     ; page of the coordinate's high byte
    ldh a, [c]                  ; viewer - line
    sub [hl]
    ld e, a
    inc c
    ld h, d
    ldh a, [c]
    sbc [hl]
    bit 7, a
    jr nz, .less
    or e
    jr z, .cull                 ; on the line
    bit 5, b
    jr nz, .full
    jr .cull
.less:
    bit 5, b
    jr z, .full
.cull:
    ldh a, [hPPtr]
    add 10
    ldh [hPPtr], a
    ret nc
    ldh a, [hPPtr + 1]
    inc a
    ldh [hPPtr + 1], a
    ret
.nob:                           ; a degenerate vertex: wPrevT does not hold b
    ld a, $FF
    ldh [hPVb + 1], a
    ret
.full:
    ldh a, [hPPtr]
    ld l, a
    ldh a, [hPPtr + 1]
    ld h, a
    ld a, [hl+]                 ; DE = vertex a
    ld e, a
    ld a, [hl+]
    ld d, a
    ld a, [hl+]                 ; BC = vertex b
    ld c, a
    ld a, [hl+]
    ld b, a
    ld a, l                     ; the rest of the record (hPPtr - 6) is copied once the
    add 6                       ; piece is known to be in the window
    ldh [hPPtr], a
    ld a, h
    adc 0
    ldh [hPPtr + 1], a
    ldh a, [hPVb]               ; a is the last piece's b, whose data is in wPrevT?
    cp e                        ; (not if that piece was culled early)
    jr nz, .fetcha
    ldh a, [hPVb + 1]
    cp d
    jr nz, .fetcha
    ld a, c
    ldh [hPVb], a
    ld a, b
    ldh [hPVb + 1], a
    ld hl, wPrevT
    ld de, wTA                  ; wTA, then wLA
    REPT 4
    ld a, [hl+]
    ld [de], a
    inc e
    ENDR
    ld h, b
    ld l, c
    jr .gota
.nobp:
    pop bc
    jr .nob
.fetcha:
    ld a, c
    ldh [hPVb], a
    ld a, b
    ldh [hPVb + 1], a
    push bc
    ld h, d
    ld l, e
    call GetVertex
    jr c, .nobp
    ld hl, wTA                  ; wTA, then wLA
    ld [hl], e
    inc l
    ld [hl], d
    inc l
    ld [hl], c
    inc l
    ld [hl], b
    pop hl
.gota:                          ; HL = vertex b
    call GetVertex
    jr c, .nob
    ld hl, wPrevT
    ld [hl], e
    inc l
    ld [hl], d
    inc l
    ld [hl], c
    inc l
    ld [hl], b
    ; back-face test: d = theta_a - theta_b must be in 1..32767
    ld l, LOW(wTA)              ; (the same page)
    ld a, [hl+]
    sub e
    ld c, a
    ld a, [hl]
    sbc d
    ld b, a
    bit 7, b
    ret nz
    or c
    ret z
    ; R = (theta_b - view) biased by $8000; HL = R + d
    ld hl, hViewAngle
    ld a, e
    sub [hl]
    ld e, a
    inc l
    ld a, d
    sbc [hl]
    xor $80
    ld d, a
    ld h, d
    ld l, e
    add hl, bc
    jr nc, .nowrap
    ld a, h                     ; wrapped past +180 degrees
    cp $60
    jr c, .w2
    jr nz, .w1
    ld a, l
    and a
    jr z, .w2
.w1:
    ld de, $6000                ; the visible part is the wrapped end
    jr .clamped
.w2:
    ld hl, $A000
    jr .clamped
.nowrap:
    ld a, d
    cp $60
    jr nc, .lok
    ld de, $6000
.lok:
    ld a, h
    cp $A0
    jr c, .clamped
    ld hl, $A000
.clamped:
    ld a, e                     ; visible iff lo (DE) < hi (HL)
    sub l
    ld a, d
    sbc h
    ret nc
    ld a, d
    sub $60
    ld d, a
    ld a, h
    sub $60
    ld h, a
    SCREENCOL d, e              ; right end (lo angle)
    ld b, a
    ldh a, [hXL]
    cp b
    ret nc                      ; it ends at or left of xl
    ldh a, [hXR]
    cp b
    jr z, .stop
    jr nc, .c2ok
    ld b, a
.stop:                          ; the right end reaches xr: the rest of the walk is right of
    ldh a, [hStop]              ; the window or back-facing (RenderCell)
    and a
    jr z, .c2ok
    xor a
    ldh [hPCnt], a
    ldh [hPCnt2], a
.c2ok:
    SCREENCOL h, l              ; left end (hi angle)
    ld c, a
    ldh a, [hXL]
    cp c
    jr c, .c1ok
    ld c, a
.c1ok:
    ld a, c
    cp b
    ret nc
    ld [wC1], a
    ld a, b
    ld [wC2], a
    ld a, MAPBANK               ; copy phi, nbr, rev, flags, light
    ld [rROMB0], a
    ldh a, [hPPtr]              ; the record + 4
    sub 6
    ld l, a
    ldh a, [hPPtr + 1]
    sbc 0
    ld h, a
    ld a, [hl+]
    ldh [hPPhi], a
    ld a, [hl+]
    ldh [hPPhi + 1], a
    ld a, [hl+]
    ldh [hPNbr], a
    ld a, [hl+]
    ldh [hPRev], a
    ld a, [hl+]
    ldh [hPFlags], a
    ld a, [hl]
    ld hl, hLDim                ; dimmed by a light effect (never below row 0: mkmap)
    sub [hl]
    ldh [hPLight], a
    ldh a, [hPFlags]
    and 3
    cp 2
    jr nz, .notimplicit
    ld a, b
    ld b, c
    ld c, a
    ld a, 1
    call FogFar
    jr c, .fogimp
    ldh a, [hPNbr]
    jp Enqueue                  ; same-sector split: nothing to draw, pass the window on
.fogimp:                        ; fog: a wall at the fog distance, in this sector's colours
    ld a, b
    ldh [hX], a
    ld a, c
    ldh [hXEnd], a
    ldh a, [hSC]
    ldh [hShadeC], a
    ldh a, [hSF]
    ldh [hShadeF], a
    ldh a, [hCH]
    ld e, a
    ldh a, [hCH + 1]
    ld d, a
    ldh a, [hFH]
    ld c, a
    ldh a, [hFH + 1]
    ld b, a
    jp FogWall
.notimplicit:
    ; log c = log dist(a) + log|sin(theta_a - phi)|, clamped to >= -16384
    ld hl, hPPhi
    ld a, [wTA]
    sub [hl]
    ld e, a
    inc l
    ld a, [wTA + 1]
    sbc [hl]
    ld d, a
    call LogSin
    and a
    ret z
    ld a, [wLA]
    add e
    ld e, a
    ld a, [wLA + 1]
    adc d
    ld d, a
    bit 7, d
    jr z, .cok
    cp $C0
    jr nc, .cok
    ld de, $C000
.cok:
    ld hl, wLogc                ; wLogc, wK0b, wGam in a row
    ld [hl], e
    inc l
    ld [hl], d
    inc l
    ld a, LOW(L80)              ; K0b = (L80 - logc) ^ $8000
    sub e
    ld [hl+], a
    ld a, HIGH(L80)
    sbc d
    xor $80
    ld [hl+], a
    ldh a, [hPPhi]              ; gamma = view - phi
    ld b, a
    ldh a, [hViewAngle]
    sub b
    ld [hl+], a
    ldh a, [hPPhi + 1]
    ld b, a
    ldh a, [hViewAngle + 1]
    sbc b
    ld [hl], a
    ; BA1 at the first column, and the wall shade from the depth at the middle column (one
    ; column wide: the same column, so the same log sine). BA1e at the last column only for
    ; ranges wide enough to try the fast path: narrower ones always take the slow edges.
    ld a, [wC1]
    ld b, a
    ld a, [wC2]
    sub b
    dec a
    ldh [hWm1], a               ; 0: one column wide: no step either
    ld a, b
    call ColLogSin
    ld [wS1], a
    ldh a, [hWm1]
    and a
    jp nz, .wide
    push de
    BA_FROM_LS
    ld a, l
    ld [wBA1], a
    ld a, h
    ld [wBA1 + 1], a
    pop de
    ld a, [wS1]
    SHADE_FROM_LS
    jp .shaded
.wide:
    BA_FROM_LS
    ld a, l
    ld [wBA1], a
    ld a, h
    ld [wBA1 + 1], a
    ldh a, [hWm1]
    cp SLOWW
    jr c, .mid                  ; slow edges: no fast-path test, so no BA1e
    ld a, [wC2]
    dec a
    call ColLogSin
    BA_FROM_LS
    ld a, l
    ld [wBA1e], a
    ld a, h
    ld [wBA1e + 1], a
.mid:
    ld a, [wC1]
    ld b, a
    ld a, [wC2]
    add b
    rra
    call ColLogSin
    SHADE_FROM_LS
.ba2:
    ; BA2 = K0b + log|cos gam| - L40
    ld a, [wGam]
    ld e, a
    ld a, [wGam + 1]
    ld d, a
    call LogCos
    ld [wS2], a
    ld a, [wK0b]
    ld l, a
    ld a, [wK0b + 1]
    ld h, a
    SATADD
    ld de, -L40
    SATADD
    ld a, l
    ld [wBA2], a
    ld a, h
    ld [wBA2 + 1], a
.shaded:
    ldh a, [hSC]
    ldh [hShadeC], a
    ldh a, [hSF]
    ldh [hShadeF], a
    ld a, [wC1]
    ldh [hX], a
    ld a, [wC2]
    ldh [hXEnd], a
    xor a
    ld [wMaxLh], a
    ld [wMaxLh + 1], a
    ld [wVar], a
    ; heights: front ceiling (sky hack for portals between two sky sectors), front floor
    ldh a, [hCH]
    ld [wFCeil], a
    ldh a, [hCH + 1]
    ld [wFCeil + 1], a
    ldh a, [hPFlags]
    and 3
    jp z, .heights
    ld a, MAPBANK               ; back sector heights
    ld [rROMB0], a
    ldh a, [hPNbr]              ; the back sector is the neighbour cell's
    CELLADDR
    ld a, [hl]
    SECTADDR
    ldh a, [hEye]
    ld c, a
    ldh a, [hEye + 1]
    ld b, a
    ld a, [hl+]
    sub c
    ld [wBackF], a
    ld a, [hl+]
    sbc b
    ld [wBackF + 1], a
    ld a, [hl+]
    ld e, a
    ld a, [hl+]
    ld d, a
    inc l                       ; records are 8-aligned: no carry
    inc l
    inc l
    ld a, [hl]
    and a
    call nz, DoorCeil
    call c, .mfloor             ; a moving floor
    ld a, e
    sub c
    ld [wBackC], a
    ld a, d
    sbc b
    ld [wBackC + 1], a
    ; a closed door (back ceiling at or below its floor) is drawn as a wall
    ld a, [wBackF]
    ld e, a
    ld a, [wBackF + 1]
    ld d, a
    ld a, [wBackC]
    sub e
    ld l, a
    ld a, [wBackC + 1]
    sbc d
    bit 7, a
    jr nz, .closed
    or l
    jr nz, .open
.closed:
    ldh a, [hPFlags]
    and $FC
    ldh [hPFlags], a
    ld a, 4                     ; (a closed door: its wall lines are its upper texture's)
    ld [wVar], a
    jp .heights
.open:
    ldh a, [hPFlags]
    bit 2, a
    jr z, .nosky
    ld a, [wBackC]
    ld [wFCeil], a
    ld a, [wBackC + 1]
    ld [wFCeil + 1], a
.nosky:
    ; upper wall if back ceiling < front ceiling
    ld a, [wFCeil]
    ld e, a
    ld a, [wFCeil + 1]
    ld d, a
    ld a, [wBackC]
    sub e
    ld a, [wBackC + 1]
    sbc d
    bit 7, a
    jr z, .noup
    ld a, 1
    ld [wVar], a
    ld a, [wBackC]
    ld e, a
    ld a, [wBackC + 1]
    ld d, a
    ld a, 2
    call MakeEdge
.noup:
    ; lower wall if back floor > front floor
    ldh a, [hFH]
    ld e, a
    ldh a, [hFH + 1]
    ld d, a
    ld a, [wBackF]
    ld c, a
    ld a, [wBackF + 1]
    ld b, a
    ld a, e
    sub c
    ld a, d
    sbc b
    bit 7, a
    jr z, .heights
    ld a, [wVar]
    or 2
    ld [wVar], a
    ld e, c
    ld d, b
    ld a, 3
    call MakeEdge
.heights:
    ld a, [wFCeil]
    ld e, a
    ld a, [wFCeil + 1]
    ld d, a
    xor a
    call MakeEdge
    ldh a, [hFH]
    ld e, a
    ldh a, [hFH + 1]
    ld d, a
    ld a, 1
    call MakeEdge
    call TexHook                ; wall lines (texture.asm): wTexd = 1 if any
    ; fast path when every edge stays well inside 0..255 at both ends of the range (and the
    ; range is wider than SLOWW columns: below that the test costs more than it saves)
    ldh a, [hWm1]
    cp SLOWW
    ld a, [wVar]
    jp c, .slow
    ld a, [wBA1]
    ld e, a
    ld a, [wBA1 + 1]
    ld d, a
    ld a, [wBA1e]
    ld l, a
    ld a, [wBA1e + 1]
    ld h, a
    ld a, e
    sub l
    ld a, d
    sbc h
    jr c, .maxok
    ld h, d
    ld l, e
.maxok:
    ld a, [wMaxLh]
    ld e, a
    ld a, [wMaxLh + 1]
    ld d, a
    SATADD
    ld a, l
    sub LOW($8000 + LOG100)
    ld a, h
    sbc HIGH($8000 + LOG100)
    ld a, [wVar]
    jr nc, .slow
    ld b, a
    EDGE_FAST 0
    EDGE_FAST 1
    ld a, [wTexd]
    and a
    jp nz, .texfast
    ldh a, [hPFlags]
    and 3
    jp z, DrawWall
.fport:
    bit 0, b
    jr z, .f1
    EDGE_FAST 2
.f1:
    bit 1, b
    jr z, .f2
    EDGE_FAST 3
.f2:
    ld a, b
    add a
    ld e, a
    ld d, 0
    ld hl, PortalFast
    jr .portal
.slow:
    ld b, a
    ld a, [wTexd]
    and a
    jp nz, .texslow
    ldh a, [hPFlags]
    and 3
    jp z, DrawWallS
    ld a, b
    add a
    ld e, a
    ld d, 0
    ld hl, PortalSlow
.portal:
    add hl, de
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    rst $00                     ; call HL (rst $00 = jp hl)
.drawn:
    ldh a, [hFirst]
    cp $FF
    ret z
    xor a                       ; fog: the portal is farther than hFog: not entered
    call FogFar
    jr c, .fogreal
    ldh a, [hFirst]
    srl a
    ld b, a
    ldh a, [hLast]
    srl a
    ld c, a
    ldh a, [hHalf]              ; the window ends one column (two in 40-column mode) after
    inc a                       ; the last open one
    add c
    ld c, a
    ldh a, [hPNbr]
    jp Enqueue

.texfast:                       ; wall lines: the column loops in TEXCODE
    ld a, TEXCODE
    ld [rROMB0], a
    ldh a, [hPFlags]
    and 3
    jp z, WallTF
    bit 0, b
    jr z, .t1
    EDGE_FAST 2
.t1:
    bit 1, b
    jr z, .t2
    EDGE_FAST 3
.t2:
    ld hl, PortalTF
    jr .tport
.texslow:
    ld a, TEXCODE
    ld [rROMB0], a
    ldh a, [hPFlags]
    and 3
    jp z, WallTS
    ld hl, PortalTS
.tport:
    ld a, b
    and 3
    add a
    ld e, a
    ld d, 0
    add hl, de
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    rst $00
    jp .drawn

.mfloor:                        ; HL = the back sector's current floor (DoorCeil)
    ld a, [hl+]
    sub c
    ld [wBackF], a
    ld a, [hl]
    sbc b
    ld [wBackF + 1], a
    ret

.fogreal:                       ; a wall at the fog distance, in the back sector's colours
    ld a, MAPBANK
    ld [rROMB0], a
    ldh a, [hPNbr]
    CELLADDR
    ld a, [hl]
    SECTADDR
    inc l                       ; records are 8-aligned: no carry
    inc l
    inc l
    inc l
    ld a, [hl+]
    ldh [hShadeC], a
    ld a, [hl+]
    ldh [hShadeF], a
    ld a, [hl]                  ; a light effect: its shades are in RAM
    and a
    call nz, FogSlot
    ld a, [wBackC]
    ld e, a
    ld a, [wBackC + 1]
    ld d, a
    ld a, [wBackF]
    ld c, a
    ld a, [wBackF + 1]
    ld b, a
    ; fall through

; Fog: the window over [hX, hXEnd) beyond the current portal is drawn as a wall at the fog
; distance hFog, so far rooms fade to their own colours rather than to black. DE, BC: the
; ceiling and floor heights beyond, relative to the eye; hShadeC, hShadeF: their shades. The
; wall takes the shade of that depth (hPLight's row of ShadeTab).
FogWall:
    push bc
    push de
    ldh a, [hFog]               ; rows per unit at the fog depth: BA1 = L80 - log D (biased)
    ld c, a
    ld a, LOW(L80)
    sub c
    ld [wBA1], a
    ldh a, [hFog + 1]
    ld c, a
    ld a, HIGH(L80)
    sbc c
    ld [wBA1 + 1], a
    ld a, 1
    ld [wS1], a
    ldh [hWm1], a               ; MakeEdge: not the one-column shortcut
    xor a
    ld [wS2], a                 ; no step: the same rows in every column
    ldh a, [hFog + 1]           ; shade bucket: (log D) >> 7, 0 below 1 unit
    sub $80
    jr c, .b0
    ld b, a
    ldh a, [hFog]
    rla
    ld a, b
    rla
    jr .b
.b0:
    xor a
.b:
    ld l, a
    ldh a, [hPLight]
    add HIGH(ShadeTab)
    ld h, a
    ld a, SHADEBANK
    ld [rROMB0], a
    ld b, [hl]
    ldh a, [hShadeF]            ; the floor's hue
    and $E0
    or b
    ldh [hShadeW], a
    pop de
    xor a
    call MakeEdge               ; ceiling
    pop de
    ld a, 1
    call MakeEdge               ; floor
    jp GridFogWall              ; DrawWallS, without the grid

PortalTF:                       ; (in TEXCODE; entry 0 is never used)
    dw PortalTUF, PortalTUF, PortalTLF, PortalTULF
PortalTS:
    dw PortalTUS, PortalTUS, PortalTLS, PortalTULS
PortalFast:
    dw DrawPortal, DrawPortalU, DrawPortalL, DrawPortalUL
PortalSlow:
    dw DrawPortalS, DrawPortalUS, DrawPortalLS, DrawPortalULS

INCLUDE "texture.asm"
INCLUDE "things.asm"

SECTION "rst00", ROM0[$0000]
    jp hl


; Once-a-frame parts of RenderView, out of ROM0 (they read no ROM: any bank can follow).
SECTION "render far", ROMX, BANK[SHADEBANK]

; Reset clip windows and span lists for a new frame. With PUSH, from the top down, so that an
; interrupt's pushes land only on bytes not written yet. wClip's first 16 columns are stored
; plainly, so that SP stays 32 bytes above cartridge RAM (as RasterFrameEI's buffers).
ClearColumns::
    ld hl, MKN << 8 | MKOFS     ; no line marks (texture.inc)
    ld a, MKR
    REPT NCOLS
    ld [hl+], a
    ENDR
    ld [hSPSave], sp
    ld sp, wPtr + 2 * NCOLS
    ld bc, (LP0 + NE) << 8 | LP0
    ld e, NCOLS / 8
.p:
    REPT 8
    push bc
    ENDR
    dec e
    jr nz, .p
    ld sp, wClip + 2 * NCOLS
    ld bc, (YBIAS + NROWS - 1) << 8 | YBIAS
    ld e, (NCOLS - 16) / 8
.c:
    REPT 8
    push bc
    ENDR
    dec e
    jr nz, .c
    ld hl, hSPSave
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    ld sp, hl
    ld hl, wClip
    ld e, 16
.c16:
    ld a, c
    ld [hl+], a
    ld a, b
    ld [hl+], a
    dec e
    jr nz, .c16
    ret
    ASSERT NCOLS % 8 == 0

; Mark every thing as not projected yet, or not visible if it was picked up. Called by
; RenderView.
ThingsBegin:
    ld hl, wThSlot
    ld de, wThGone
    ld b, NTHINGS / 8
.c:
    REPT 8
    ld a, [de]
    inc e
    add $FE                     ; 0 -> $FE, 1 -> $FF
    ld [hl+], a
    ENDR
    dec b
    jr nz, .c
    ASSERT NTHINGS % 8 == 0 && LOW(wThGone) + NTHINGS <= 256
    xor a
    ld [wNVis], a
    ld a, [wDrops]              ; dropped items: $FD, drawn from the chains as movers are
    and a
    jr z, .nodrop
    ld hl, wThSlot + FIRSTDROP
    ld b, NTHINGS - FIRSTDROP
.d: ld a, [hl]
    cp $FE
    jr nz, .dn
    dec [hl]
.dn:
    inc l
    dec b
    jr nz, .d
.nodrop:
    ld a, [wNMov]               ; movers: $FD, skipped in the ROM lists
    and a
    ret z
    ld b, a
    ld de, wMovers
.m: ld a, [de]
    inc e
    ld l, a
    ld h, HIGH(wThSlot)
    ld a, [hl]
    inc a
    jr z, .mg                   ; gone (a spent fireball): not drawn
    ld [hl], $FD
.mg:
    dec b
    jr nz, .m
    ret

; Close any column the traversal left open (only if the visit limit or the queue runs out) with a
; black span.
FillHoles:
    xor a
    ldh [hShadeC], a
    ldh a, [hStr2]
    dec a
    ld e, a                     ; E = column stride - 1
    ld hl, wClip
.col:
    ld a, [hl+]                 ; open if t <= b
    cp [hl]
    jr c, .open
    jr z, .open
.next:
    ld a, l
    add e
    ld l, a
    cp 2 * NCOLS
    jr nz, .col
    ret
.open:
    ld b, a
    dec l
    ld c, l
    TOP_EMIT hShadeC
    ld h, HIGH(wClip)
    ld l, c
    ld [hl], $FF
    inc l
    ld [hl], 0
    jr .next
