; Floor and ceiling grids: the lines x = 64 k and y = 64 k on every floor and every ceiling but
; the sky, drawn as runs of darkened pixels over the raster like the wall line marks (the model:
; tools/gbmodel/gbrender.py Renderer.grid; docs/gbc-renderer-research.md).
;
; Column x's ray has the components Dx, Dy per unit of perpendicular depth (cos and sin of its
; angle over cos psi). On a plane H below or above the eye, the line at distance d along x
; (from the viewer, in the ray's direction) is crossed at depth d / |Dx|, which is
; 80 |Dx| H / d rows from the horizon. In logs (log2 * 64): the row offset o = 2^(v / 64) with
; v = lh + lc - ld: lh = log H (per cell, GridCtx), lc = log 80 |Dx| (per column, GridLogs) and
; ld = log d (per frame, GridBegin). A family's lines are walked nearest first from a cursor per
; column and plane, which only moves on: a column's cells are visited front to back, so each
; window lies beyond the crossings already passed. A crossing nearer than the window is hidden
; (step on); one beyond it is left for a later cell (stop); one below the plane's least offset is
; too dense to draw (stop: so are all after it). A crossing gets the run from its row towards
; the same line's row in the next drawn column, one row at least, clipped to the window.
;
; WRAMX bank GBANK, beside the queue (wAttrC .. $D17F, wQ from $DD00):
DEF gMagic  EQU $D180       ; GMAGIC once the tables and code are in place
DEF gView   EQU $D181       ; 3: the view angle and hHalf that the column logs are for
DEF gXO     EQU $D184       ; GridCol: MKOFS + x
DEF gRP     EQU $D185       ; 2: ... the column's next run
DEF gRec    EQU $D187       ; 2: GridLogs: the next run record's +14
DEF gLc     EQU $D189       ; 2: ... L80 - log2 cos psi
DEF gSt     EQU $D18B       ; ... the cursors' start for the x family
DEF gGD     EQU $D1C0       ; log2 * 64 of the distances to the next 8 lines: x up, x down,
                            ; y up, y down; 8 lo bytes, then 8 hi bytes each
DEF GEXPR   EQU $D700       ; 2^(i / 64) for i < 512, capped at 48
DEF GCODE   EQU $D900       ; GridCol, GridLogs
DEF GMAGIC  EQU $A5
DEF GRIDBANK EQU SHADEBANK
DEF LOG375  EQU 122         ; log2(3.75) * 64: the least offset is sqrt(3.75 H), where lines
                            ; 64 apart are 3 rows apart
    ASSERT GBANK == QBANK && GRUNS + 16 * NCOLS <= GEXPR && MAXR <= 7
    ASSERT wSE + 24 + 2 * (MAXL + 1) + 2 * (NSEAM + 1) <= wGOn

SECTION "grid rom0", ROM0
; The column loops, with wGOn set: B = yf, C = 2x, D = t, E = b, hYC = yc. Keeps BC, DE.
GridGate:
    ld a, [wGRF]
    dec a
    cp e
    jr c, .go                   ; b >= wGRF: the floor may have lines
    ld a, [wGRC]
    cp d
    ret c                       ; nor the ceiling
.go:
    ld a, GBANK
    ldh [rSVBK], a
    call GridCol
    ld a, 2
    ldh [rSVBK], a
    ret

; FogWall's wall: no grid
GridFogWall:
    ld hl, wGOn
    ld a, [hl]
    ld [hl], 0
    push af
    call DrawWallS
    pop af
    ld [wGOn], a
    ret

SECTION "grid glog", ROMX[$6800], BANK[GRIDBANK]
GLogSrc:                        ; log2(d) * 64, d < 1024: lo bytes, then hi bytes
    INCBIN "glog.bin"
SECTION "grid expr", ROMX[$7000], BANK[GRIDBANK]
GExprSrc:                       ; copied to GEXPR, with the code after it to GCODE
    INCBIN "gexpr.bin"
SECTION "grid sky", ROMX[$7600], BANK[GRIDBANK]
GOffSrc:                        ; per sector: bit 0 no ceiling grid (the sky), bit 1 no floor
    INCBIN "gridoff.bin"        ; grid (a liquid) (World.gridoff)

SECTION "grid far", ROMX, BANK[GRIDBANK]
; RenderView, after ThingsBegin: the distances' logs from hPX, hPY; every column's runs
; cleared. Returns with WRAMX bank GBANK, and NZ if the grid is on (wGOff = 0).
GridBegin:
    ld a, GBANK
    ldh [rSVBK], a
    ld a, [gMagic]
    cp GMAGIC
    jr z, .ready
    ld hl, GExprSrc             ; first call: the tables and code into RAM
    ld de, GEXPR
    ld bc, $600
.cp:
    ld a, [hl+]
    ld [de], a
    inc de
    dec bc
    ld a, b
    or c
    jr nz, .cp
    ld a, $FF
    ld [gView + 2], a           ; no column logs yet
    ld a, GMAGIC
    ld [gMagic], a
.ready:
    ldh a, [hPX]
    ld hl, gGD
    call .fam
    ldh a, [hPY]
    call .fam
    xor a                       ; no runs: LOW(GRUNS + 16 x)
    ld hl, GCN * 256 + MKOFS
    ld c, NCOLS
.clr:
    ld [hl+], a
    add 16
    dec c
    jr nz, .clr
    ld a, [wGOff]
    sub 1
    sbc a                       ; NZ if 0
    ret
; A = LOW(P), HL = the family's up list -> up and down lists, HL += 32
.fam:
    ld b, a
    and 63
    cpl
    add 65                      ; 64 - (P & 63)
    call .list
    ld a, b
    dec a
    and 63
    inc a                       ; ((P - 1) & 63) + 1
; A = d0, HL = list -> log2 (d0 + 64 j) * 64, j < 8; HL += 16. Keeps B.
.list:
    ld e, a
    ld d, HIGH(GLogSrc)
    ld c, 8
.l:
    ld a, [de]
    ld [hl], a
    set 3, l
    ld a, d
    add 4
    ld d, a
    ld a, [de]
    ld [hl], a
    res 3, l
    inc l
    ld a, d
    sub 4
    ld d, a
    ld a, e
    add 64
    ld e, a
    jr nc, .nc
    inc d
.nc:
    dec c
    jr nz, .l
    ld a, l
    add 8
    ld l, a
    ret

; RenderCell, after LoadSector, with this bank mapped: the cell's grid from hFH, hCH, hSec:
; wGRF, wGRC, wGOn, and log2 H and the least offset of each plane into the code.
GridCtx:
    ld a, [wGOff]
    and a
    jp nz, .offall
    ld a, GBANK
    ldh [rSVBK], a
    ld h, HIGH(GOffSrc)
    ldh a, [hSec]
    ld l, a
    xor a
    bit 1, [hl]
    jr nz, .nof                 ; a liquid floor
    ldh a, [hFH]                ; the floor: H = -hFH
    cpl
    ld l, a
    ldh a, [hFH + 1]
    cpl
    ld h, a
    inc hl
    call .plane
    jr z, .nof
    ld [GLF.sOmin + 1], a
    add 112
    ld [wGRF], a
    ld a, c
    ld [GridCol.lFXa + 1], a
    ld [GridCol.lFYa + 1], a
    ld a, b
    ld [GridCol.hFXa + 1], a
    ld [GridCol.hFYa + 1], a
    jr .ceil
.nof:
    dec a
    ld [wGRF], a
.ceil:
    ld h, HIGH(GOffSrc)         ; the ceiling: H = hCH, unless it is the sky
    ldh a, [hSec]
    ld l, a
    xor a
    bit 0, [hl]
    jr nz, .noc
    ldh a, [hCH]
    ld l, a
    ldh a, [hCH + 1]
    ld h, a
    call .plane
    jr z, .noc
    ld [GLC.sOmin + 1], a
    cpl
    add 112                     ; 111 - o
    ld [wGRC], a
    ld a, c
    ld [GridCol.lCXa + 1], a
    ld [GridCol.lCYa + 1], a
    ld a, b
    ld [GridCol.hCXa + 1], a
    ld [GridCol.hCYa + 1], a
    ld a, [wGRC]
.noc:
    ld [wGRC], a
    ld b, a
    ld a, [wGRF]
    inc a
    or b
    ld [wGOn], a
    ld a, 2
    ldh [rSVBK], a
    ret
.offall:
    xor a
    ld [wGOn], a
    ret
; HL = H -> BC = log2 H * 64, A = the least offset, NZ; Z and A = 0 unless 0 < H < 1024
.plane:
    ld a, h
    cp 4
    jr nc, .off
    or l
    ret z
    ld a, h
    add HIGH(GLogSrc)
    ld h, a
    ld c, [hl]
    add 4
    ld h, a
    ld b, [hl]
    ld hl, LOG375
    add hl, bc
    srl h
    rr l
    ld a, h
    add HIGH(GExprSrc)
    ld h, a
    ld a, [hl]
    and a
    ret
.off:
    xor a
    ret

SECTION "grid code", ROMX[$7200], BANK[GRIDBANK], LOAD[GCODE]
; A family's lines in column x's window of one plane (\1: GLF floor, GLC ceiling): \2 its cursor
; page, \3 its log page, \4 its next-column page (GKX, GKY), \5 a name for the places GridCtx
; patches.
MACRO GFAM
    ld a, [gXO]
    ld l, a
    ld h, \2
    ld a, [hl]
    bit 3, a
    jr nz, .d\@                 ; no lines left (or none: Dx = 0)
    ld c, a
    ld h, \3
    ld a, [hl]
.l\5a:
    add 0                       ; (log2 H, patched)
    ld [\1.sBase + 1], a
    inc h
    ld a, [hl]
.h\5a:
    adc 0
    ld [\1.sBaseH + 1], a
    ld h, \4
    ld a, [hl]
    ld [\1.sK + 1], a
    inc h
    ld a, [hl]
    ld [\1.sKH + 1], a
    ld l, c
    ld h, HIGH(gGD)
    call \1
    ld c, l
    ld a, [gXO]
    ld l, a
    ld h, \2
    ld [hl], c
.d\@:
ENDM

; B = yf, C = 2x, D = t, E = b, hYC = yc (GridGate): column x's runs in its floor rows
; [yf + 1, b] and ceiling rows [t, yc - 1]. Row offsets o count from the horizon: rows 112 + o
; on the floor, 111 - o on the ceiling. Keeps BC, DE.
GridCol:
    push bc
    push de
    ld a, c
    rrca
    add MKOFS
    ld [gXO], a
    ld l, a
    ld h, GCN
    ld a, [hl]
    ld [gRP], a
    ld a, l
    sub MKOFS
    swap a
    and $0F
    add HIGH(GRUNS)
    ld [gRP + 1], a
    ld a, e                     ; the floor: offsets [max(yf - 111, 0), b - 112]
    cp b
    jp z, .nofl
    ld a, [wGRF]
    dec a
    cp e
    jp nc, .nofl
    ld a, e
    sub 111
    ld [GLF.sHi1 + 1], a
    dec a
    ld [GLF.sHi2 + 1], a
    ld a, b
    sub 111
    jr nc, .lof
    xor a
.lof:
    ld [GLF.sLo + 1], a
    ld [GLF.sLo2 + 1], a
    GFAM GLF, GCFX, GLCX, GKX, FX
    GFAM GLF, GCFY, GLCY, GKY, FY
.nofl:
    pop de
    push de
    ldh a, [hYC]                ; the ceiling: offsets [max(112 - yc, 0), 111 - t]
    cp d
    jp z, .nocl
    ld a, [wGRC]
    cp d
    jp c, .nocl
    ld a, 112
    sub d
    ld [GLC.sHi1 + 1], a
    dec a
    ld [GLC.sHi2 + 1], a
    ldh a, [hYC]
    ld b, a
    ld a, 112
    sub b
    jr nc, .loc
    xor a
.loc:
    ld [GLC.sLo + 1], a
    ld [GLC.sLo2 + 1], a
    GFAM GLC, GCCX, GLCX, GKX, CX
    GFAM GLC, GCCY, GLCY, GKY, CY
.nocl:
    ld a, [gXO]
    ld l, a
    ld h, GCN
    ld a, [gRP]
    ld [hl], a
    pop de
    pop bc
    ret

; HL = the family's list + its cursor j -> L = list + the new cursor. \1: 0 floor, 1 ceiling.
MACRO GLOOP
.loop:
.sBase:
    ld a, 0                     ; v = lh + lc - ld (lh + lc patched)
    sub [hl]
    ld e, a
    set 3, l
.sBaseH:
    ld a, 0
    sbc [hl]
    res 3, l
    bit 7, a
    ret nz                      ; v < 0: offset 0, below any least offset
    cp 2
    jr nc, .hid                 ; >= 512: offset 48 up, nearer than any window
    add HIGH(GEXPR)
    ld d, a
    ld a, [de]                  ; o
.sOmin:
    cp 0
    ret c                       ; too dense from here on
.sHi1:
    cp 0
    jr nc, .hid                 ; nearer than the window: hidden
.sLo:
    cp 0
    ret c                       ; beyond it: for a later cell
    ld b, a
    ld a, e                     ; the next column's offset o2: v + k (patched), k = its lc less this one's
.sK:
    add 0
    ld e, a
    ld a, d
.sKH:
    adc 0
    cp HIGH(GEXPR)
    jr c, .o2z
    cp HIGH(GEXPR) + 2
    jr nc, .o2m
    ld d, a
    ld a, [de]
.o2:
    cp b
    jr z, .one
    jr c, .less
    dec a                       ; o2 > o: [o, min(o2 - 1, hi)]
.sHi2:
    cp 0
    jr c, .h2
    ld a, [.sHi2 + 1]
.h2:
    ld d, a
    ld c, b
    jr .emit
.o2z:
    xor a
    jr .less
.o2m:
    ld a, 48
    jr .o2
.less:                          ; o2 < o: [max(o2 + 1, lo), o]
    inc a
.sLo2:
    cp 0
    jr nc, .l2
    ld a, [.sLo2 + 1]
.l2:
    ld c, a
    ld d, b
    jr .emit
.one:
    ld c, b
    ld d, b
.emit:                          ; offsets C .. D
    push hl
    ld hl, gRP
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    and 15
    cp 2 * MAXR
    jr z, .full
IF \1
    ld a, d
    add a
    cpl
    add 2 * (111 - YBIAS) + 1   ; 2 (111 - D - YBIAS)
ELSE
    ld a, c
    add a
    add 2 * (112 - YBIAS)
ENDC
    ld [hl+], a
    ld a, d
    sub c
    inc a
    ld [hl+], a
    ld a, l
    ld [gRP], a
.full:
    pop hl
.hid:
    inc l
    bit 3, l
    jp z, .loop
    ret
ENDM

GLF:
    GLOOP 0
GLC:
    GLOOP 1

; GridLogs: E = MKOFS + x, D = the next drawn column's (or E): \3 at E = \2 at D less \2 at E
; if \1 (the cursors' start) is the same at both, else 0
MACRO NBFAM
    ld h, \1
    ld l, e
    ld a, [hl]
    ld l, d
    cp [hl]
    ld bc, 0
    jr nz, .s\@
    ld h, \2
    ld a, [hl]
    ld l, e
    sub [hl]
    ld c, a
    inc h
    ld l, d
    ld a, [hl]
    ld l, e
    sbc [hl]
    ld b, a
.s\@:
    ld h, \3
    ld l, e
    ld [hl], c
    inc h
    ld [hl], b
ENDM

; RenderView, after GridBegin: per column, the logs of |Dx|, |Dy| and of the next drawn
; column's, and the cursors' start, unless the view angle and hHalf are those of the last
; call; then (GridCursors) the cursors from their start. Maps other ROM banks.
GridLogs:
    ld hl, gView
    ldh a, [hViewAngle]
    cp [hl]
    jr nz, .new
    inc l
    ldh a, [hViewAngle + 1]
    cp [hl]
    jr nz, .new
    inc l
    ldh a, [hHalf]
    cp [hl]
    jp z, GridCursors
.new:
    ld hl, gView
    ldh a, [hViewAngle]
    ld [hl+], a
    ldh a, [hViewAngle + 1]
    ld [hl+], a
    ldh a, [hHalf]
    ld [hl], a
    ldh a, [hStr2]
    add a
    add a
    add a
    dec a
    ld [.rstep + 1], a          ; 16 stride - 1
    ld a, LOW(GRUNS + 14)
    ld [gRec], a
    ld a, HIGH(GRUNS + 14)
    ld [gRec + 1], a
    ld c, MKOFS
.col:                           ; C = MKOFS + x
    ld a, c
    sub MKOFS
    ld l, a
    ld h, 0
    add hl, hl
    add hl, hl
    ld de, ColPsi
    add hl, de
    ld a, [gView]
    sub [hl]
    ld e, a
    inc hl
    ld a, [gView + 1]
    sbc [hl]
    ld d, a                     ; view - psi
    inc hl
    ld a, LOW(L80)
    sub [hl]
    ld [gLc], a
    inc hl
    ld a, HIGH(L80)
    sbc [hl]
    ld [gLc + 1], a             ; L80 - log2 cos psi
    push de
    call LogCos                 ; (keeps C)
    ld h, GLCX
    ld b, $C0                   ; the x lists' LOW: up, down at + 16
    call .store
    ld [gSt], a
    ld h, GCFX
    ld [hl], a
    pop de
    call LogSin
    ld h, GLCY
    ld b, $E0
    call .store
    ld h, GCFY
    ld [hl], a
    ld b, a                     ; the starts into the run record: +14 x, +15 y
    ld hl, gRec
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    ld a, [gSt]
    ld [hl+], a
    ld [hl], b
    ld a, l
.rstep:
    add 0
    ld [gRec], a
    ld a, h
    adc 0
    ld [gRec + 1], a
    ldh a, [hStr2]
    rrca
    add c
    ld c, a
    cp MKOFS + NCOLS
    jr c, .col
    ld e, MKOFS                 ; the next drawn column's logs where its start is the same
.nb:
    ldh a, [hStr2]
    rrca
    add e
    ld d, a
    cp MKOFS + NCOLS
    jr c, .nbin
    ld d, e                     ; none: the column's own
.nbin:
    NBFAM GCFX, GLCX, GKX
    NBFAM GCFY, GLCY, GKY
    ldh a, [hStr2]
    rrca
    add e
    ld e, a
    cp MKOFS + NCOLS
    jr c, .nb
    jr GridCursors
; A = sign, DE = log2 |cos| or |sin| (LogSin), H = log page, B = LOW(up list), C = MKOFS + x ->
; [H][C] = (L80 - log2 cos psi + DE) >> 5 (lo, hi); A = the cursors' start (the up list, the
; down list, or none: + 8), L = C
.store:
    ld l, c
    and a
    jr z, .zero
    inc a
    ld a, b
    jr nz, .pos
    add 16
.pos:
    ld b, a
    ld a, [gLc]
    add e
    ld e, a
    ld a, [gLc + 1]
    adc d
    REPT 5
    sra a
    rr e
    ENDR
    ld [hl], e
    inc h
    ld [hl], a
    ld a, b
    ret
.zero:
    ld a, b
    add 8
    ret

; Every frame: the cursors from their start (+14, +15 in each drawn column's run record)
GridCursors:
    ldh a, [hStr2]
    add a
    add a
    add a
    dec a
    ld [.step + 1], a           ; 16 stride - 1
    ld de, GRUNS + 14
    ld l, MKOFS
.r:
    ld a, [de]
    ld h, GCFX
    ld [hl], a
    ld h, GCCX
    ld [hl], a
    inc e
    ld a, [de]
    ld h, GCFY
    ld [hl], a
    ld h, GCCY
    ld [hl], a
    ld a, e
.step:
    add 0
    ld e, a
    jr nc, .nc
    inc d
.nc:
    ldh a, [hStr2]
    rrca
    add l
    ld l, a
    cp MKOFS + NCOLS
    jr c, .r
    ret
GridCodeEnd:
    ASSERT GridCodeEnd <= $DD00
