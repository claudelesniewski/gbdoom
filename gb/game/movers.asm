; In the assets bank (ASSETBANK), included at the end of game.asm: doors, moving floors and the
; walk-over lines that start them. Uses only ROM0 routines that do not change the ROM bank,
; and TryAtFar.

DEF wMvSt    EQU $A0B0          ; per mover: 0 still, 1 lowering, 2 waiting at the bottom, 3 rising
DEF wMvTm    EQU $A0B4          ; per mover: ticks still to wait
DEF wTrSide  EQU $A0B8          ; per trigger: the side of its line the player was on ($FF: none yet)
DEF wTrUsed  EQU $A0BC          ; per trigger: 1 once a W1 line has worked
DEF wMvK     EQU $A0A0          ; the mover being stepped
DEF wTrK     EQU $A0A1          ; the trigger being tested
DEF wDynPass EQU $A000          ; per dynamic line ($A0C0 + i): 1 while passable (DoorShut)
DEF MOVESPEED EQU 4             ; units per tick (DOOM: FLOORSPEED * 4 and PLATSPEED * 4 per tic)
DEF PLATWAIT  EQU 96            ; ticks a platform waits at the bottom (DOOM: 3 s)
ASSERT NMOVERS <= 4 && NTRIG <= 4 && NDYN <= $40

; ---------------------------------------------------------------- doors
; Doors start closed. Walking into one opens it; it stays open DOORWAIT ticks, then closes,
; reopening instead if the player would be inside it once it is too low to pass.
InitDoors:
    ld hl, DoorTab
    ld de, wDoorC
    ld b, NDOORS
.c: ld a, [hl+]
    ld [de], a
    inc de
    ld a, [hl+]
    ld [de], a
    inc de
    inc hl
    inc hl
    dec b
    jr nz, .c
    ld hl, wDoorSt
    ld b, wBump + 1 - wDoorSt
    xor a
.z: ld [hl+], a
    dec b
    jr nz, .z
    ld hl, MoverTab             ; moving floors: ceiling and floor in their wDoorC slots
    ld de, wDoorC + 8
    ld b, NMOVERS
.m: ld c, 4
.mc:ld a, [hl+]
    ld [de], a
    inc de
    dec c
    jr nz, .mc
    ld a, l
    add 6
    ld l, a
    adc h
    sub l
    ld h, a
    dec b
    jr nz, .m
    ld hl, wMvSt                ; still, nothing crossed or used yet
    xor a
    ld b, 8
.ms:ld [hl+], a
    dec b
    jr nz, .ms
    dec a
    ld b, 4
.ts:ld [hl+], a                 ; wTrSide: $FF, no side yet
    dec b
    jr nz, .ts
    inc a
    ld b, 4
.tu:ld [hl+], a                 ; wTrUsed
    dec b
    jr nz, .tu
    jp DynPass

DoorsFar:
    ld a, [wBump]               ; a closed or closing door that was walked into opens
    call BumpDoorFar
    xor a
    ld [wBump], a
.door:                          ; a shut door (state 0) keeps its ceiling and pass byte (0): skip it
    ld c, a
    add LOW(wDoorSt)
    ld l, a
    ld h, HIGH(wDoorSt)
    ld a, [hl]
    and a
    ld a, c
    jr z, .dnext
    push af
    call DoorStep
    pop af
.dnext:
    inc a
    cp NDOORS
    jr nz, .door
    call Triggers
    call Movers
    jp Lights

; A = door slot + 1, 0 for none: that door opens if closed or closing.
BumpDoorFar:
    and a
    ret z
    cp NDOORS + 1
    ret nc                      ; a dynamic line next to a moving floor (DoorShut)
    dec a
    ld [wDSlot], a
    ld a, LOW(wDoorSt)
    call DoorVar
    ld a, [hl]
    and a
    jr z, .open
    cp 3
    ret nz
.open:
    ld [hl], 1
    ld a, SFX_DOOR
    jp Sfx

; A = door slot: advance its state by wDoorDt ticks; update its passable flag.
DoorStep:
    ld [wDSlot], a
    add a
    add a
    ld l, a
    ld h, 0
    ld de, DoorTab
    add hl, de
    ld a, [hl+]
    ld [wDShut], a
    ld a, [hl+]
    ld [wDShut + 1], a
    ld a, [hl+]
    ld [wDOpen], a
    ld a, [hl]
    ld [wDOpen + 1], a
    call DoorCPtr
    ld a, [hl+]
    ld e, a
    ld d, [hl]                  ; DE = ceiling
    ld a, LOW(wDoorSt)
    call DoorVar
    ld a, [hl]
    dec a
    jr z, .opening
    dec a
    jr z, .open
    dec a
    jr z, .closing
    jp .pass
.opening:
    ld a, [wDoorDt]
    add a
    add e
    ld e, a
    ld a, d
    adc 0
    ld d, a
    ld a, [wDOpen]
    ld c, a
    ld a, [wDOpen + 1]
    ld b, a
    ld a, e
    sub c
    ld a, d
    sbc b
    bit 7, a
    jp nz, .store
    ld e, c                     ; fully open: wait
    ld d, b
    ld [hl], 2
    ld a, LOW(wDoorTm)
    call DoorVar
    ld [hl], DOORWAIT
    jr .store
.open:
    ld a, LOW(wDoorTm)
    call DoorVar
    ld a, [wDoorDt]
    ld b, a
    ld a, [hl]
    sub b
    ld [hl], a
    jr z, .toclose
    jr nc, .pass
.toclose:
    ld a, LOW(wDoorSt)
    call DoorVar
    ld [hl], 3
    jr .pass
.closing:
    ld a, [wDoorDt]
    add a
    ld c, a
    ld a, e
    sub c
    ld e, a
    ld a, d
    sbc 0
    ld d, a
    ld a, [wDShut]
    ld c, a
    ld a, [wDShut + 1]
    ld b, a
    ld a, e
    sub c
    ld a, d
    sbc b
    bit 7, a
    jr z, .above
    ld e, c
    ld d, b
.above:
    call Passable
    and a
    jr nz, .store               ; still passable
    ld a, LOW(wDoorPass)
    call DoorVar
    ld a, [hl]
    and a
    jr z, .shutting             ; already too low: the player was clear
    ld [hl], 0                  ; would become impassable: is the player in the way?
    push de
    ld hl, wPosX + 1
    ld de, wPosY + 1
    call TryAtFar
    pop de
    ld a, 0
    ld [wBump], a
    jr nc, .shutting
    ld a, LOW(wDoorSt)          ; yes: open again
    call DoorVar
    ld [hl], 1
    jr .pass
.shutting:
    ld a, [wDShut]
    cp e
    jr nz, .store
    ld a, [wDShut + 1]
    cp d
    jr nz, .store
    ld a, LOW(wDoorSt)
    call DoorVar
    ld [hl], 0
.store:
    call DoorCPtr
    ld a, e
    ld [hl+], a
    ld [hl], d
.pass:
    call DoorCPtr
    ld a, [hl+]
    ld e, a
    ld d, [hl]
    call Passable
    push af
    ld a, LOW(wDoorPass)
    call DoorVar
    pop af
    ld [hl], a
    ret

; DE = ceiling of door wDSlot -> A = 1 if the gap under it is at least HEIGHT.
Passable:
    ld a, [wDShut]
    ld c, a
    ld a, [wDShut + 1]
    ld b, a
    ld a, e
    sub c
    ld c, a
    ld a, d
    sbc b
    jr nz, .no                  ; negative, or far above (doors are lower than 256)
    ld a, c
    cp HEIGHT
    ld a, 0
    ret c
    inc a
    ret
.no:
    xor a
    ret

; HL = wDoorC entry of door wDSlot
DoorCPtr:
    ld a, [wDSlot]
    add a
    add LOW(wDoorC)
    ld l, a
    ld h, HIGH(wDoorC)
    ret

; A = low byte of a per-door table in $B0xx -> HL = its entry for door wDSlot. Uses B.
DoorVar:
    ld b, a
    ld a, [wDSlot]
    add b
    ld l, a
    ld h, HIGH(wDoorSt)
    ret

DoorTab:
    DOORTAB


; ---------------------------------------------------------------- moving floors
; E1M1's two (mkmap.py MOVERS): a floor that lowers once (special 36) and a platform that
; lowers, waits PLATWAIT ticks and rises again (special 88). Each moves MOVESPEED units a tick
; while the frame is rendered again (wThChg). The renderer reads their floors from wDoorC
; (render.asm DoorCeil); the lines next to them are passable while the floor is in a range
; (DynTab, wDynPass, read by DoorShut in TryMove).

; Walk-over lines: crossing one (its side changes between two frames, and the point halfway
; between the player's positions in those frames is within its ends' box + RADIUS, and across the
; line + TRIGHALF more, mkmap.py) starts its mover, if still; a W1 line works only once. (The
; halfway point lies up to half a frame's move from the line: up to MAXTICKS x WALK diagonally.)
DEF wTrOld EQU $B0A3            ; the player's x, y in the last frame
DEF wTrMid EQU $B0A7            ; halfway from there to here
MACRO HALF                      ; x (\1 = 0) or y (2)
    ld a, [wTrOld + \1 + 1]
    ld h, a
    ld a, [wTrOld + \1]
    ld l, a
    sra h
    rr l
    ld a, [wNX + \1 + 1]
    ld d, a
    ld [wTrOld + \1 + 1], a
    ld a, [wNX + \1]
    ld e, a
    ld [wTrOld + \1], a
    sra d
    rr e
    add hl, de
    ld a, l
    ld [wTrMid + \1], a
    ld a, h
    ld [wTrMid + \1 + 1], a
ENDM
Triggers:
    ld hl, wPosX + 1
    ld de, wNX
    call .copy
    ld hl, wPosY + 1
    call .copy
    ld hl, wTrOld               ; still since the last frame, with every side known: no line
    ld de, wNX                  ; crossed, nothing to do
    ld b, 4
.same:
    ld a, [de]
    cp [hl]
    jr nz, .moved
    inc de
    inc hl
    dec b
    jr nz, .same
    ld a, [wTrSide]             ; (all are set in the first frame)
    inc a
    ret nz
.moved:
    HALF 0                      ; wTrMid = wTrOld / 2 + wNX / 2, wTrOld = wNX
    HALF 2
    ld hl, TrigTab
    xor a
.t: ld [wTrK], a
    push hl
    call CrossTrig              ; sign of cross(b - a, p - a): the side
    pop hl
    ld a, d
    rlca
    and 1
    ld b, a
    ld a, [wTrK]
    add LOW(wTrSide)
    ld e, a
    ld d, HIGH(wTrSide)
    ld a, [de]
    ld c, a
    ld a, b
    ld [de], a
    cp c
    jr z, .next                 ; the same side
    inc c
    jr z, .next                 ; no side yet
    push hl
    ld de, 12
    add hl, de
    call InBox
    pop hl
    jr c, .next                 ; crossed the line beyond its ends
    push hl
    call Fire
    pop hl
.next:
    ld de, 20
    add hl, de
    ld a, [wTrK]
    inc a
    cp NTRIG
    jr nz, .t
    ret
.copy:                          ; 2 bytes [HL] -> [DE]
    ld a, [hl+]
    ld [de], a
    inc de
    ld a, [hl]
    ld [de], a
    inc de
    ret

; Carry if wTrMid is outside the box at HL: x0 x1 y0 y1, each ^ $8000.
InBox:
    ld a, [wTrMid]
    ld c, a
    ld a, [wTrMid + 1]
    xor $80
    ld b, a
    call .in
    ret c
    ld a, [wTrMid + 2]
    ld c, a
    ld a, [wTrMid + 3]
    xor $80
    ld b, a
.in:ld a, c                     ; below the low end
    sub [hl]
    inc hl
    ld a, b
    sbc [hl]
    inc hl
    ret c
    ld a, [hl+]                 ; above the high end
    sub c
    ld a, [hl+]
    sbc b
    ret

; HL = the trigger wTrK's record: start its mover.
Fire:
    ld de, 8
    add hl, de
    ld a, [hl+]
    ld [wMvK], a
    ld a, [hl]
    and a
    jr nz, .go                  ; WR: works every time
    ld a, [wTrK]
    add LOW(wTrUsed)
    ld l, a
    ld h, HIGH(wTrUsed)
    ld a, [hl]
    and a
    ret nz                      ; W1: once
    inc [hl]
.go:ld a, [wMvK]
    add LOW(wMvSt)
    ld l, a
    ld h, HIGH(wMvSt)
    ld a, [hl]
    and a
    ret nz                      ; moving already
    ld [hl], 1
    ld a, SFX_DOOR
    jp Sfx

; Every mover advances by wDoorDt ticks; then the dynamic lines, unless every mover was
; still before and after (only a moving one changes its floor: MoverStep).
Movers:
    call .any
    push af
    xor a
.m: ld [wMvK], a
    call MoverStep
    ld a, [wMvK]
    inc a
    cp NMOVERS
    jr nz, .m
    pop bc
    call .any
    or b
    ret z
    jr DynPass
.any:                           ; A = the OR of the movers' states. Keeps B.
    ld hl, wMvSt
    ld c, NMOVERS
    xor a
.o: or [hl]
    inc hl
    dec c
    jr nz, .o
    ret

; Every dynamic line's pass byte: 1 if its mover's floor is in its range.
DynPass:
    ld hl, DynTab
    ld b, NDYN
.d: push bc
    ld a, [hl+]
    ld e, a                     ; the pass byte
    ld a, [hl+]
    push hl
    call FloorPtr
    ld a, [hl+]
    ld c, a
    ld a, [hl]
    xor $80
    ld b, a                     ; BC = floor ^ $8000
    pop hl
    ld a, c
    sub [hl]
    inc hl
    ld a, b
    sbc [hl]
    inc hl
    sbc a                       ; $FF: below the range
    ld d, a
    ld a, [hl+]
    sub c
    ld a, [hl+]
    sbc b
    sbc a                       ; $FF: above it
    or d
    inc a
    ld d, HIGH(wDynPass)
    ld [de], a
    pop bc
    dec b
    jr nz, .d
    ret

; A = mover -> HL = its floor in wDoorC (slot 5 + 2k)
FloorPtr:
    add a
    add a
    add LOW(wDoorC) + 10
    ld l, a
    ld h, HIGH(wDoorC)
    ret

; HL = MoverTab entry of mover wMvK. Keeps DE.
MvTab:
    ld a, [wMvK]
    ld l, a
    add a
    add a
    add l
    add a                       ; 10 bytes each
    add LOW(MoverTab)
    ld l, a
    adc HIGH(MoverTab)
    sub l
    ld h, a
    ret

; Advance mover wMvK by wDoorDt ticks.
MoverStep:
    ld a, [wMvK]
    add LOW(wMvSt)
    ld l, a
    ld h, HIGH(wMvSt)
    ld a, [hl]
    and a
    ret z
    ld b, a
    ld a, 1
    ld [wThChg], a              ; moving: render again
    ld a, b
    cp 2
    jp z, MoverWait
    ld a, [wDoorDt]
    add a
    add a                       ; MOVESPEED * ticks: at most 124
    ld c, a
    ld a, [wMvK]
    call FloorPtr
    ld a, [hl+]
    ld e, a
    ld d, [hl]
    ld a, b
    cp 1
    jr nz, .up
    ld a, e                     ; lowering
    sub c
    ld e, a
    jr nc, .dn
    dec d
.dn:ld a, d
    xor $80
    ld d, a
    call MvTab
    ld bc, 4
    add hl, bc                  ; the bottom
    ld a, e
    sub [hl]
    inc hl
    ld a, d
    sbc [hl]
    jr nc, .store               ; not there yet
    ld a, [hl-]
    ld d, a
    ld e, [hl]
    ld bc, 4
    add hl, bc                  ; the kind
    ld a, [hl]
    and a
    ld b, 0                     ; a floor: still at the bottom for good
    jr z, .state
    ld a, [wMvK]                ; a platform: wait
    add LOW(wMvTm)
    ld l, a
    ld h, HIGH(wMvTm)
    ld [hl], PLATWAIT
    ld b, 2
    jr .state
.up:ld a, e                     ; rising
    add c
    ld e, a
    jr nc, .un
    inc d
.un:ld a, d
    xor $80
    ld d, a
    call MvTab
    ld bc, 6
    add hl, bc                  ; the top
    ld a, [hl+]
    sub e
    ld a, [hl-]
    sbc d
    jr nc, .store               ; not there yet
    ld a, [hl+]
    ld e, a
    ld d, [hl]
    ld b, 0                     ; at the top: still
.state:
    ld a, [wMvK]
    add LOW(wMvSt)
    ld l, a
    ld h, HIGH(wMvSt)
    ld [hl], b
    push de
    ld a, SFX_DOOR
    call Sfx
    pop de
.store:
    ld a, [wMvK]
    call FloorPtr
    ld a, e
    ld [hl+], a
    ld a, d
    xor $80
    ld [hl], a
    ; fall through

; The things in the cells of mover wMvK's sector take its floor (CellMov), so that the imps
; in the closet go down with it. A thing that walks into such a cell later gets the floor
; from ThingFloor.
FollowFloor:
    ASSERT LOW(CellMov) == 0    ; BC = CellMov + cell
    ld a, [wMvK]
    inc a
    ld e, a
    ldh a, [rSVBK]
    push af
    ld a, THBANK
    ldh [rSVBK], a
    ld hl, wThings + T_CELL
    ld d, NTHINGS
    ld b, HIGH(CellMov)
.t: ld a, [hl]
    ld c, a
    ld a, [bc]
    cp e
    jr z, .set
.n: ld a, l
    add 16
    ld l, a
    jr nc, .c
    inc h
.c: dec d
    jr nz, .t
    pop af
    ldh [rSVBK], a
    ret
.set:                           ; 4: the floor (wDoorC, in WRAM0)
    push hl
    ld a, [wMvK]
    call FloorPtr
    ld c, [hl]
    inc hl
    ld b, [hl]
    pop hl
    ld a, l
    sub T_CELL - 4
    ld l, a
    ld [hl], c
    inc l
    ld [hl], b
    add T_CELL - 4
    ld l, a
    ld b, HIGH(CellMov)
    jr .n

; The thing at wTB (THBANK and ASSETBANK mapped) takes its cell's floor and light: from
; CellInfo, or the moving floor's height in a cell of a moving floor (from Walk).
ThingFloor:
    FLD T_CELL
    ld l, [hl]
    ld h, 0
    push hl
    add hl, hl
    add hl, hl
    ld de, CellInfo
    add hl, de
    ld a, [hl+]
    ld c, a
    ld a, [hl+]
    ld b, a
    ld d, [hl]                  ; light row
    pop hl
    ld a, l
    add LOW(CellMov)
    ld l, a
    adc HIGH(CellMov)
    sub l
    ld h, a
    ld a, [hl]
    and a
    jr z, .rom
    dec a
    call FloorPtr
    ld c, [hl]
    inc hl
    ld b, [hl]
.rom:
    FLD 4
    ld [hl], c
    inc l
    ld [hl], b
    inc l
    inc l                       ; (6: the sprite)
    ld [hl], d                  ; 7: light row
    ret
MoverWait:                      ; (MoverStep) at the bottom: count down, then rise
    ld a, [wMvK]
    add LOW(wMvTm)
    ld l, a
    ld h, HIGH(wMvTm)
    ld a, [wDoorDt]
    ld c, a
    ld a, [hl]
    sub c
    ld [hl], a
    jr z, .rise
    ret nc
.rise:
    ld a, [wMvK]
    add LOW(wMvSt)
    ld l, a
    ld h, HIGH(wMvSt)
    ld [hl], 3
    ld a, SFX_DOOR
    jp Sfx

MoverTab:
    MOVERTAB
DynTab:
    DYNTAB
TrigTab:
    TRIGTAB

; ---------------------------------------------------------------- light effects
; E1M1's blinking, glowing and strobing sectors (linuxdoom p_lights.c), one step per tick. Each
; light slot (mkmap.LIGHTS) has a light, ticks to its next change and a glow direction; wLight
; holds the ceiling and floor shades and the dim of the light rows that the renderer reads,
; from LightRows by light >> 3.
DEF wLt          EQU $B090      ; per light slot: light, ticks to the next change, glow rising
DEF GLOWSPEED    EQU 8
DEF STROBEBRIGHT EQU 5
DEF SLOWDARK     EQU 35
ASSERT NLIGHTS <= 3

LightTab:                       ; per slot: kind (0 blink, 1 glow, 2 strobe), max, min, 0
    LIGHTTAB
LightRows:                      ; per slot, 32 x (ceiling shade, floor shade, dim)
    LIGHTROWS

; Every slot at its max light; a blink waits (rand & 64) + 1 ticks, a strobe 1 (in sync).
InitLights:
    ld a, THBANK                ; no monster has a monster target (combat.asm, TgtOn)
    ldh [rSVBK], a
    ld hl, wFaceD               ; ... and none has faced yet (combat.asm, FaceSome)
    ASSERT wTgt == wFaceD + $100
    ld bc, $100 + NTHINGS
    xor a
.g: ld [hl+], a
    dec bc
    ld a, b
    or c
    ld a, 0
    jr nz, .g
    inc a
    ldh [rSVBK], a
    ld de, LightTab
    ld hl, wLt
    ld b, NLIGHTS
.s: inc de
    ld a, [de]
    ld [hl+], a
    dec de
    ld a, [de]
    and a
    ld a, 1
    jr nz, .t
    call Rand
    and 64
    inc a
.t: ld [hl+], a
    xor a
    ld [hl+], a
    ld a, e
    add 4
    ld e, a
    adc d
    sub e
    ld d, a
    dec b
    jr nz, .s
    jr LightShades

; Every slot steps wDoorDt ticks; then wLight, and wThChg if it changed.
Lights:
    ld a, [wDoorDt]
    and a
    ret z
    ld c, a
.tick:
    push bc
    ld de, LightTab
    ld hl, wLt
    ld b, NLIGHTS
.slot:
    push bc
    call LightStep
    pop bc
    dec b
    jr nz, .slot
    pop bc
    dec c
    jr nz, .tick
    ; fall through

MACRO LSHADE                    ; one shade byte: [DE] = [HL], wThChg if it changes
    ld a, [de]
    cp [hl]
    jr z, .s\@
    ld a, [hl]
    ld [de], a
    ld a, 1
    ld [wThChg], a
.s\@:
ENDM
MACRO LSLOT                     ; light slot \1: wLight row = LightRows row of light >> 3
    ld a, [wLt + 3 * \1]
    rrca
    rrca
    rrca
    and 31
    ld l, a
    add a
    add l
    add LOW(LightRows + 96 * \1)
    ld l, a
    adc HIGH(LightRows + 96 * \1)
    sub l
    ld h, a
    ld de, wLight + 3 * \1
    LSHADE
    inc hl
    inc de
    LSHADE
    inc hl
    inc de
    LSHADE
ENDM
LightShades:                    ; (unrolled: NLIGHTS <= 3)
    FOR K, 0, NLIGHTS
    LSLOT K
    ENDR
    ret

; One tick of one slot: HL = its wLt record, DE = its LightTab record; both move to the next.
; A blink or a strobe toggles between max and min when its ticks run out; a glow moves by
; GLOWSPEED and turns (staying put that tick) where it would reach min or max.
LightStep:
    ld a, [de]                  ; kind
    inc de                      ; DE: max, then min
    cp 1
    jr z, .glow
    ld b, a
    inc hl
    dec [hl]
    dec hl
    jr nz, .next
    ld a, [de]
    cp [hl]
    jr z, .tomin
    ld [hl], a                  ; to max: a blink (rand & 64) + 1 ticks, a strobe STROBEBRIGHT
    ld a, b
    and a
    ld a, STROBEBRIGHT - 1
    jr nz, .time
    call Rand
    and 64
    jr .time
.tomin:                         ; to min: a blink (rand & 7) + 1 ticks, a strobe SLOWDARK
    inc de
    ld a, [de]
    dec de
    ld [hl], a
    ld a, b
    and a
    ld a, SLOWDARK - 1
    jr nz, .time
    call Rand
    and 7
.time:
    inc a
    inc hl
    ld [hl-], a
.next:
    inc de
    inc de
    inc de
    inc hl
    inc hl
    inc hl
    ret
.glow:
    inc hl
    inc hl
    ld a, [hl-]
    dec hl
    and a
    ld a, [hl]
    jr nz, .up
    sub GLOWSPEED
    jr c, .turn
    ld b, a
    inc de
    ld a, [de]
    dec de
    cp b
    ld a, b
    jr c, .store                ; still above min
.turn:
    inc hl
    inc hl
    ld a, [hl]
    xor 1
    ld [hl-], a
    dec hl
    jr .next
.up:
    add GLOWSPEED
    jr c, .turn
    ld b, a
    ld a, [de]
    ld c, a
    ld a, b
    cp c
    jr nc, .turn                ; reached max
.store:
    ld [hl], a
    jr .next
