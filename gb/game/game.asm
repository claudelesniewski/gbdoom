; GB DOOM: walk around E1M1, rendered live on a Game Boy Color.
;
; Controls: Up/Down move, Left/Right turn, A + Left/Right strafe, hold B to run.
;
; Each frame: read the pad, move the player (with collision against the map's convex cells),
; RenderView (cell/portal traversal into per-column span lists), RasterFrame (span lists ->
; 2bpp tiles in cartridge RAM), then the VBlank interrupt copies the 3840 bytes of tiles into
; the back VRAM bank with general-purpose DMA over three VBlanks, writes the HUD and flips
; the BG map. Rendering of the next frame overlaps the copy.
;
; Screen: BG map rows 0-11 = 160x96 view (tile index = strip*12 + row); map $9800 shows VRAM
; bank 0, map $9C00 bank 1, so flipping LCDC bit 3 swaps buffers. Rows 12-17: HUD.
DEF wStrips EQU $A000           ; cartridge RAM: unaffected by the WRAMX bank RenderView selects

INCLUDE "hardware.inc"
INCLUDE "layout.inc"
INCLUDE "lookup.inc"
INCLUDE "map.inc"

DEF COLBANK EQU 50
DEF TURN    EQU 640             ; BAM per tick (32 ticks per second)
DEF WALK    EQU 9               ; map units per tick
DEF RUN     EQU 18
DEF LCDC_BASE EQU LCDCF_ON | LCDCF_BGON | LCDCF_BG8000
DEF T_BORDER EQU 240            ; HUD tiles, bank 0
DEF T_SPACE  EQU 241
DEF T_ZERO   EQU 242
DEF T_DOT    EQU 252
DEF T_MINUS  EQU 253
DEF L_F EQU 240                 ; HUD tiles, bank 1
DEF L_P EQU 241
DEF L_S EQU 242
DEF L_X EQU 243
DEF L_Y EQU 244
DEF L_E EQU 250
DEF L_1 EQU 251
DEF L_M EQU 249

; game variables, in cartridge RAM
DEF wPosX   EQU $B000           ; 16.8 position (fraction, low, high)
DEF wPosY   EQU $B003
DEF wNPX    EQU $B006           ; candidate position
DEF wNPY    EQU $B009
DEF wNX     EQU $B00C           ; TryMove input: integer candidate position
DEF wNY     EQU $B00E
DEF wNCell  EQU $B010           ; TryMove output: the candidate's cell
DEF wIter   EQU $B011
DEF wCnt    EQU $B012
DEF wRec    EQU $B013
DEF wP1     EQU $B015
DEF wEx     EQU $B019
DEF wEy     EQU $B01B
DEF wTicks  EQU $B01D           ; incremented 32 times a second by the timer interrupt
DEF wLastT  EQU $B01E
DEF wPend   EQU $B01F           ; 0 idle, 1-3: VBlank copies chunk n-1, then flips
DEF wBack   EQU $B020           ; VRAM bank being drawn into
DEF wPad    EQU $B021           ; Down Up Left Right Start Select B A
DEF wFrames EQU $B022
DEF wFpsT   EQU $B023
DEF wDx     EQU $B024
DEF wDy     EQU $B026
DEF wDist   EQU $B028
DEF wDt     EQU $B029
DEF wPass   EQU $B02A
DEF wPushed EQU $B02C
DEF wAx     EQU $B02B           ; Cross: 1 if the line was axis-aligned
DEF RADIUS  EQU 16
DEF NEAR    EQU 3
DEF wHud    EQU $B030           ; 14 tiles: fps (4), x (5), y (5)

SECTION "vblank vector", ROM0[$0040]
    jp VBlankISR

SECTION "timer vector", ROM0[$0050]
    push af
    ld a, [wTicks]
    inc a
    ld [wTicks], a
    pop af
    reti

SECTION "entry", ROM0[$0100]
    nop
    jp Start

SECTION "main", ROM0[$0150]
Start:
    di
    ld sp, wStackTop
    call DoubleSpeed
    ld a, $0A                   ; enable cartridge RAM
    ld [$0000], a
    xor a
    ld [rRAMB], a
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
    ; VRAM: clear both banks, HUD tiles at 240-255 of each
    ld a, 1
    call ClearVRAM
    ld hl, Font + 256
    call CopyFont
    xor a
    call ClearVRAM
    ld hl, Font
    call CopyFont
    ; tile maps (bank 0) and attributes (bank 1)
    ld hl, $9800
    call MapIndices
    ld hl, $9C00
    call MapIndices
    ld a, 1
    ldh [rVBK], a
    ld hl, $9800
    ld b, 0                     ; view tiles from bank 0
    call MapAttrs
    ld hl, $9C00
    ld b, $08                   ; view tiles from bank 1
    call MapAttrs
    xor a
    ldh [rVBK], a
    ; game state
    ld hl, wPosX
    xor a
    ld [hl+], a
    ld a, LOW(START_X)
    ld [hl+], a
    ldh [hPX], a
    ld a, HIGH(START_X)
    ld [hl+], a
    ldh [hPX + 1], a
    xor a
    ld [hl+], a
    ld a, LOW(START_Y)
    ld [hl+], a
    ldh [hPY], a
    ld a, HIGH(START_Y)
    ld [hl], a
    ldh [hPY + 1], a
    ld a, LOW(START_ANG)
    ldh [hViewAngle], a
    ld a, HIGH(START_ANG)
    ldh [hViewAngle + 1], a
    ld a, START_CELL
    ldh [hCell], a
    call NudgeView
    xor a
    ldh [hFrame], a
    ld [wTicks], a
    ld [wLastT], a
    ld [wPend], a
    ld [wFrames], a
    ld [wFpsT], a
    ld [wPad], a
    inc a
    ld [wBack], a               ; bank 0 is shown first
    ld hl, wHud
    ld b, 14
    ld a, T_SPACE
.hud:
    ld [hl+], a
    dec b
    jr nz, .hud
    ; 32 Hz timer, interrupts
    xor a
    ldh [rTMA], a
    ldh [rTIMA], a
    ld a, %100
    ldh [rTAC], a
    xor a
    ldh [rIF], a
    ld a, IEF_VBLANK | IEF_TIMER
    ldh [rIE], a
    ld a, LCDC_BASE
    ldh [rLCDC], a
    ei

MainLoop:
    call ReadPad
    call UpdatePlayer
    call RenderView
.wait:                          ; the tile buffer is free once the last frame is copied
    ld a, [wPend]
    and a
    jr z, .free
    halt
    jr .wait
.free:
    call RasterFrame
    ei
    call UpdateHud
    ld a, 1
    ld [wPend], a
    jp MainLoop

; ---------------------------------------------------------------- VBlank: copy and flip
VBlankISR:
    push af
    push bc
    push hl
    ld a, [wPend]
    and a
    jr z, .out
    ldh a, [rLY]                ; a late interrupt (after RasterFrame's DI) may have
    sub 144                     ; missed most of VBlank: wait for the next one
    cp 4
    jr nc, .out
    ld a, [wBack]
    ldh [rVBK], a
    ld a, [wPend]
    dec a                       ; chunk k = 0..2 of 1280 bytes
    ld b, a
    add a
    add a
    add b
    ld b, a                     ; k * 5 pages
    add HIGH(wStrips)
    ldh [rHDMA1], a
    xor a
    ldh [rHDMA2], a
    ld a, b
    add $80
    ldh [rHDMA3], a
    xor a
    ldh [rHDMA4], a
    ld a, 79                    ; 80 blocks of 16 bytes
    ldh [rHDMA5], a
    ld a, [wPend]
    inc a
    ld [wPend], a
    cp 4
    jr nz, .out
    ; all copied: HUD into the back map, flip
    xor a
    ld [wPend], a
    ldh [rVBK], a
    ld a, [wBack]
    and a
    ld h, $98
    jr z, .m0
    ld h, $9C
.m0:
    ld bc, wHud
    ld l, LOW(14 * 32 + 5)
    inc h
    ld a, 4
    call .copy
    ld l, LOW(16 * 32 + 3)
    inc h
    ld a, 5
    call .copy
    ld l, LOW(16 * 32 + 12)
    ld a, 5
    call .copy
    ld a, [wBack]
    and a
    ld a, LCDC_BASE
    jr z, .f0
    or LCDCF_BG9C00
.f0:
    ldh [rLCDC], a
    ld a, [wBack]
    xor 1
    ld [wBack], a
.out:
    pop hl
    pop bc
    pop af
    reti
.copy:                          ; A bytes from [BC] to [HL]
    push af
    ld a, [bc]
    inc bc
    ld [hl+], a
    pop af
    dec a
    jr nz, .copy
    ret

; ---------------------------------------------------------------- input and movement
ReadPad:
    ld a, $20                   ; direction keys
    ldh [rP1], a
    ldh a, [rP1]
    ldh a, [rP1]
    cpl
    and $0F
    swap a
    ld b, a
    ld a, $10                   ; buttons
    ldh [rP1], a
    ldh a, [rP1]
    ldh a, [rP1]
    ldh a, [rP1]
    ldh a, [rP1]
    cpl
    and $0F
    or b
    ld [wPad], a
    ld a, $30
    ldh [rP1], a
    ret

UpdatePlayer:
    ld a, [wLastT]
    ld b, a
    ld a, [wTicks]
    ld [wLastT], a
    sub b
    cp 4
    jr c, .dt
    ld a, 3
.dt:
    and a
    ret z
    ld [wDt], a
    ld b, a
    ld c, WALK
    ld a, [wPad]
    bit 1, a
    jr z, .walk
    ld c, RUN
.walk:
    xor a
.d: add c
    dec b
    jr nz, .d
    ld [wDist], a
    xor a
    ld [wDx], a
    ld [wDx + 1], a
    ld [wDy], a
    ld [wDy + 1], a
    ld a, [wPad]
    bit 0, a
    jr nz, .strafe
    bit 5, a
    call nz, TurnLeft
    ld a, [wPad]
    bit 4, a
    call nz, TurnRight
    jr .fwd
.strafe:
    bit 5, a
    jr z, .sr
    ldh a, [hViewAngle + 1]
    add 64
    call AddMove
.sr:
    ld a, [wPad]
    bit 4, a
    jr z, .fwd
    ldh a, [hViewAngle + 1]
    sub 64
    call AddMove
.fwd:
    ld a, [wPad]
    bit 6, a
    jr z, .back
    ldh a, [hViewAngle + 1]
    call AddMove
.back:
    ld a, [wPad]
    bit 7, a
    jr z, .move
    ldh a, [hViewAngle + 1]
    add 128
    call AddMove
.move:
    ld a, [wDx]
    ld b, a
    ld a, [wDx + 1]
    or b
    ld b, a
    ld a, [wDy]
    or b
    ld b, a
    ld a, [wDy + 1]
    or b
    ret z
    ld hl, wPosX
    ld de, wNPX
    ld bc, wDx
    call Add24
    ld hl, wPosY
    ld de, wNPY
    ld bc, wDy
    call Add24
    ; try the full move, then each axis alone (sliding along walls)
    ld hl, wNPX + 1
    ld de, wNPY + 1
    call TryAt
    jr nc, .both
    ld hl, wNPX + 1
    ld de, wPosY + 1
    call TryAt
    jr nc, .xonly
    ld hl, wPosX + 1
    ld de, wNPY + 1
    call TryAt
    ret c
    ld hl, wNPY
    ld de, wPosY
    call Copy3
    jr .commit
.both:
    ld hl, wNPY
    ld de, wPosY
    call Copy3
.xonly:
    ld hl, wNPX
    ld de, wPosX
    call Copy3
.commit:
    ld a, [wNCell]
    ldh [hCell], a
    jp NudgeView

TurnLeft:
    ld a, [wDt]
    ld b, a
.t: ldh a, [hViewAngle]
    add LOW(TURN)
    ldh [hViewAngle], a
    ldh a, [hViewAngle + 1]
    adc HIGH(TURN)
    ldh [hViewAngle + 1], a
    dec b
    jr nz, .t
    ret

TurnRight:
    ld a, [wDt]
    ld b, a
.t: ldh a, [hViewAngle]
    sub LOW(TURN)
    ldh [hViewAngle], a
    ldh a, [hViewAngle + 1]
    sbc HIGH(TURN)
    ldh [hViewAngle + 1], a
    dec b
    jr nz, .t
    ret

; A = direction (256 steps): wDx += cos * wDist, wDy += sin * wDist (8.8)
AddMove:
    push af
    add 64
    call SinMul
    ld a, [wDx]
    add l
    ld [wDx], a
    ld a, [wDx + 1]
    adc h
    ld [wDx + 1], a
    pop af
    call SinMul
    ld a, [wDy]
    add l
    ld [wDy], a
    ld a, [wDy + 1]
    adc h
    ld [wDy + 1], a
    ret

SinMul:                         ; HL = SinTab[A] * wDist
    ld l, a
    ld h, 0
    add hl, hl
    ld de, SinTab
    add hl, de
    ld a, [hl+]
    ld c, a
    ld b, [hl]
    ld a, [wDist]
    ld e, a
    ld d, 0
    jp MulS16

; [DE] (3 bytes) = [HL] (3 bytes) + sign-extended [BC] (2 bytes)
Add24:
    inc bc
    ld a, [bc]
    dec bc
    rla
    sbc a
    push af                     ; sign extension
    ld a, [bc]
    add [hl]
    ld [de], a
    inc bc
    inc hl
    inc de
    ld a, [bc]
    adc [hl]
    ld [de], a
    inc hl
    inc de
    pop bc                      ; B = extension (POP AF would lose the carry, POP BC keeps it)
    ld a, b
    adc [hl]
    ld [de], a
    ret

Copy3:                          ; [DE] = [HL], 3 bytes
    ld a, [hl+]
    ld [de], a
    inc de
    ld a, [hl+]
    ld [de], a
    inc de
    ld a, [hl]
    ld [de], a
    ret

; Try the integer position [HL], [DE] (2 bytes each).
TryAt:
    ld a, [hl+]
    ld [wNX], a
    ld a, [hl]
    ld [wNX + 1], a
    ld a, [de]
    ld [wNY], a
    inc de
    ld a, [de]
    ld [wNY + 1], a
    ; fall through

; Is (wNX, wNY) a legal position, starting from cell hCell? Carry clear: yes, and wNCell
; is its cell. Crossing a passable portal moves to the neighbour cell; any other line
; must stay at least RADIUS away: cross(b - a, p - a) + T <= 0.
TryMove::
    ldh a, [hCell]
    ld [wNCell], a
    ld a, 8
    ld [wIter], a
.cell:
    call CellPieces
.piece:
    ld a, [wCnt]
    and a
    ret z                       ; inside every line: legal (carry clear)
    dec a
    ld [wCnt], a
    call Cross
    inc hl
    inc hl
    inc hl
    bit 0, [hl]
    jr nz, .portal
    dec hl
    dec hl
    dec hl
    ld a, [wAx]
    and a
    jr z, .t
    ld hl, RadiusT
.t: call AddT
    bit 7, d
    jr nz, .next
    ld a, d
    or e
    or b
    or c
    jr z, .next
    scf                         ; too close to (or beyond) a blocking line
    ret
.portal:
    bit 7, d
    jr nz, .next
    ld a, d
    or e
    or b
    or c
    jr z, .next
    dec hl                      ; beyond a passable portal: continue in the neighbour
    ld a, [hl]
    ld [wNCell], a
    ld a, [wIter]
    dec a
    ld [wIter], a
    jr nz, .cell
    scf
    ret
.next:
    call NextRec
    jr .piece

; The render position: (hPX, hPY) = the player's, stepped until it is at least NEAR units
; inside cell hCell from every passable portal line (two passes over the cell's pieces).
NudgeView:
    ld a, [wPosX + 1]
    ld [wNX], a
    ld a, [wPosX + 2]
    ld [wNX + 1], a
    ld a, [wPosY + 1]
    ld [wNY], a
    ld a, [wPosY + 2]
    ld [wNY + 1], a
    ldh a, [hCell]
    ld [wNCell], a
    ld a, 2
    ld [wPass], a
.pass:
    xor a
    ld [wPushed], a
    call CellPieces
.piece:
    ld a, [wCnt]
    and a
    jr z, .endpass
    dec a
    ld [wCnt], a
    ld a, 8
    ld [wIter], a
.again:
    ld a, [wRec]
    ld l, a
    ld a, [wRec + 1]
    ld h, a
    ld de, 11
    add hl, de
    bit 0, [hl]
    jr z, .next                 ; blocking lines are at least RADIUS away already
    ld a, [wRec]
    ld l, a
    ld a, [wRec + 1]
    ld h, a
    call Cross
    push hl
    ld a, [wAx]
    and a
    jr z, .t
    ld hl, NearT
.t: call AddT
    pop hl
    bit 7, d
    jr nz, .next
    ld a, d
    or e
    or b
    or c
    jr z, .next
    inc hl                      ; closer than NEAR: one unit step inwards
    inc hl
    inc hl
    ld a, [hl]
    rra
    and 3
    ld hl, wNX
    cp 2
    jr c, .x
    ld hl, wNY
.x: rra
    jr c, .minus
    inc [hl]
    jr nz, .stepped
    inc hl
    inc [hl]
    jr .stepped
.minus:
    ld a, [hl]
    sub 1
    ld [hl+], a
    jr nc, .stepped
    dec [hl]
.stepped:
    ld a, 1
    ld [wPushed], a
    ld a, [wIter]
    dec a
    ld [wIter], a
    jr nz, .again
.next:
    call NextRec
    jr .piece
.endpass:
    ld a, [wPushed]             ; a second pass only if this one moved the view
    and a
    jr z, .done
    ld a, [wPass]
    dec a
    ld [wPass], a
    jp nz, .pass
.done:
    ld a, [wNX]
    ldh [hPX], a
    ld a, [wNX + 1]
    ldh [hPX + 1], a
    ld a, [wNY]
    ldh [hPY], a
    ld a, [wNY + 1]
    ldh [hPY + 1], a
    ret

; Map COLBANK; wCnt = pieces of cell wNCell, wRec and HL = its first record.
CellPieces:
    ld a, COLBANK
    ld [rROMB0], a
    ld a, [wNCell]
    ld l, a
    ld h, 0
    add hl, hl
    add hl, hl
    ld a, h
    add $40
    ld h, a
    ld a, [hl+]
    ld [wCnt], a
    inc hl
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    ld a, l
    ld [wRec], a
    ld a, h
    ld [wRec + 1], a
    ret

; wRec += 12; HL = wRec
NextRec:
    ld a, [wRec]
    add 12
    ld [wRec], a
    ld l, a
    ld a, [wRec + 1]
    adc 0
    ld [wRec + 1], a
    ld h, a
    ret

RadiusT: dw RADIUS
NearT:   dw NEAR

; HL = wRec = record: DE:BC = cross(b - a, (wNX, wNY) - a); HL = record + 8 (T).
; Axis-aligned lines (wAx = 1) return minus the inward distance instead, to be compared
; with RADIUS or NEAR rather than T: the same test divided by the line's length.
Cross:
    push hl
    ld de, 11
    add hl, de
    ld b, [hl]
    pop hl
    ld a, b
    and %00011000
    jr z, .general
    ld a, 1
    ld [wAx], a
    ld de, wNX
    bit 3, b
    jr nz, .v
    inc hl
    inc hl
    ld de, wNY
.v: ld a, [de]                  ; diff = coordinate - line
    sub [hl]
    ld c, a
    inc de
    inc hl
    ld a, [de]
    sbc [hl]
    ld d, a
    bit 5, b                    ; result = -inward distance
    jr z, .pos
    xor a
    sub c
    ld c, a
    ld a, 0
    sbc d
    ld d, a
.pos:
    ld b, d
    ld a, d
    rla
    sbc a
    ld d, a
    ld e, a
    ld a, [wRec]
    add 8
    ld l, a
    ld a, [wRec + 1]
    adc 0
    ld h, a
    ret
.general:
    xor a
    ld [wAx], a
    ld a, [wNX]                 ; ex = x - ax
    sub [hl]
    ld [wEx], a
    inc hl
    ld a, [wNX + 1]
    sbc [hl]
    ld [wEx + 1], a
    inc hl
    ld a, [wNY]                 ; ey = y - ay
    sub [hl]
    ld [wEy], a
    inc hl
    ld a, [wNY + 1]
    sbc [hl]
    ld [wEy + 1], a
    inc hl
    ld a, [hl+]                 ; dx * ey
    ld c, a
    ld a, [hl+]
    ld b, a
    push hl
    ld a, [wEy]
    ld e, a
    ld a, [wEy + 1]
    ld d, a
    call MulS16
    ld a, l
    ld [wP1], a
    ld a, h
    ld [wP1 + 1], a
    ld a, e
    ld [wP1 + 2], a
    ld a, d
    ld [wP1 + 3], a
    pop hl
    ld a, [hl+]                 ; dy * ex
    ld c, a
    ld a, [hl+]
    ld b, a
    push hl
    ld a, [wEx]
    ld e, a
    ld a, [wEx + 1]
    ld d, a
    call MulS16
    ld a, [wP1]
    sub l
    ld c, a
    ld a, [wP1 + 1]
    sbc h
    ld b, a
    ld a, [wP1 + 2]
    sbc e
    ld e, a
    ld a, [wP1 + 3]
    sbc d
    ld d, a
    pop hl
    ret

; DE:BC += [HL] (16 bits, unsigned); HL += 1
AddT:
    ld a, c
    add [hl]
    ld c, a
    inc hl
    ld a, b
    adc [hl]
    ld b, a
    ld a, e
    adc 0
    ld e, a
    ld a, d
    adc 0
    ld d, a
    ret

; DE:HL = BC * DE, signed 16 x 16 -> 32
MulS16::
    ld a, b
    xor d
    push af                     ; sign of the product in bit 7
    bit 7, b
    jr z, .bpos
    xor a
    sub c
    ld c, a
    ld a, 0
    sbc b
    ld b, a
.bpos:
    bit 7, d
    jr z, .dpos
    xor a
    sub e
    ld e, a
    ld a, 0
    sbc d
    ld d, a
.dpos:
    ld hl, 0
    ld a, 16
.loop:
    add hl, hl
    rl e
    rl d
    jr nc, .skip
    add hl, bc
    jr nc, .skip
    inc de
.skip:
    dec a
    jr nz, .loop
    pop af
    bit 7, a
    ret z
    xor a
    sub l
    ld l, a
    ld a, 0
    sbc h
    ld h, a
    ld a, 0
    sbc e
    ld e, a
    ld a, 0
    sbc d
    ld d, a
    ret

; ---------------------------------------------------------------- HUD
UpdateHud:
    ld a, [wFrames]
    inc a
    ld [wFrames], a
    ld a, [wFpsT]
    ld b, a
    ld a, [wTicks]
    sub b
    cp 64
    jr c, .pos
    ld a, [wTicks]              ; every 2 s: fps = frames / 2, shown as dd.d
    ld [wFpsT], a
    ld a, [wFrames]
    ld l, a
    ld h, 0
    ld d, h
    ld e, l
    add hl, hl
    add hl, hl
    add hl, de                  ; frames * 5 = fps * 10
    xor a
    ld [wFrames], a
    ld de, wHud
    ld bc, -100
    call DecDigit
    ld bc, -10
    call DecDigit
    ld a, T_DOT
    ld [de], a
    inc de
    ld a, l
    add T_ZERO
    ld [de], a
.pos:
    ld de, wHud + 4
    ldh a, [hPX]
    ld l, a
    ldh a, [hPX + 1]
    ld h, a
    call Signed4
    ldh a, [hPY]
    ld l, a
    ldh a, [hPY + 1]
    ld h, a
    ; fall through

; HL = signed value (|HL| < 10000) -> sign and 4 digits at DE
Signed4:
    ld a, T_SPACE
    bit 7, h
    jr z, .pos
    xor a
    sub l
    ld l, a
    ld a, 0
    sbc h
    ld h, a
    ld a, T_MINUS
.pos:
    ld [de], a
    inc de
    ld bc, -1000
    call DecDigit
    ld bc, -100
    call DecDigit
    ld bc, -10
    call DecDigit
    ld a, l
    add T_ZERO
    ld [de], a
    inc de
    ret

; [DE++] = digit tile of HL / -BC; HL = HL mod -BC
DecDigit:
    ld a, T_ZERO - 1
.d: inc a
    add hl, bc
    jr c, .d
    push af
    ld a, c
    cpl
    ld c, a
    ld a, b
    cpl
    ld b, a
    inc bc
    add hl, bc
    pop af
    ld [de], a
    inc de
    ret

; ---------------------------------------------------------------- setup helpers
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

CopyFont:                       ; 256 bytes from HL to tiles 240-255 of the current bank
    ld de, $8F00
    ld b, 0
.c: ld a, [hl+]
    ld [de], a
    inc de
    dec b
    jr nz, .c
    ret

; HL = map; rows 0-11 get strip-major view tile indices, row 12 the border, 13-17 blank
; and the HUD labels (VBK = 0)
MapIndices:
    push hl
    ld c, 0                     ; row
.row:
    ld b, 0                     ; column
    ld a, c
    cp 12
    jr nc, .hudrow
    ld e, c                     ; index = col*12 + row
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
    ld a, T_BORDER
    jr z, .top
    ld a, T_SPACE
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
    pop hl
    ld de, Labels
.lab:
    ld a, [de]
    inc de
    ld c, a
    ld a, [de]
    inc de
    ld b, a
    inc a
    ret z                       ; offset $FFxx ends the list
    push hl
    add hl, bc
    ld a, [de]
    ld [hl], a
    pop hl
    inc de
    jr .lab

; HL = map (VBK = 1), B = attribute for view rows; HUD rows use palette 1, labels bank 1
MapAttrs:
    push hl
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
    pop hl
    ld de, Labels
.lab:
    ld a, [de]
    inc de
    ld c, a
    ld a, [de]
    inc de
    ld b, a
    inc a
    ret z
    inc de
    push hl
    add hl, bc
    ld [hl], $09                ; palette 1, tile bank 1
    pop hl
    jr .lab

; HUD labels: map offset (row * 32 + column), tile in bank 1
MACRO LABEL
    dw \1 * 32 + \2
    db \3
ENDM
Labels:
    LABEL 14, 1, L_F
    LABEL 14, 2, L_P
    LABEL 14, 3, L_S
    LABEL 14, 15, L_E
    LABEL 14, 16, L_1
    LABEL 14, 17, L_M
    LABEL 14, 18, L_1
    LABEL 16, 1, L_X
    LABEL 16, 10, L_Y
    dw $FFFF

WaitVBlank:
    ldh a, [rLY]
    cp 144
    jr nz, WaitVBlank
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

MACRO RGB
    dw (\1 >> 3) | ((\2 >> 3) << 5) | ((\3 >> 3) << 10)
ENDM
Palettes:
    RGB 16, 12, 8
    RGB 92, 66, 42
    RGB 168, 136, 96
    RGB 236, 214, 172
    RGB 12, 8, 8
    RGB 64, 24, 16
    RGB 150, 40, 24
    RGB 240, 196, 72

Font:
    INCBIN "font.bin"
SinTab:
    INCBIN "sin.bin"

INCLUDE "hram.asm"
INCLUDE "tables.asm"
INCLUDE "vertex.asm"
INCLUDE "column.asm"
INCLUDE "raster.asm"
INCLUDE "render.asm"

SECTION "map", ROMX[$4000], BANK[MAPBANK]
    INCBIN "map.bin"
SECTION "collision", ROMX[$4000], BANK[COLBANK]
    INCBIN "col.bin"
