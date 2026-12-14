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
.door:
    push af
    call DoorStep
    pop af
    inc a
    cp NDOORS
    jr nz, .door
    call Triggers
    jp Movers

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
; between the player's positions in those frames is within its ends' box + RADIUS) starts its
; mover, if still; a W1 line works only once. (The halfway point: a slow frame can move the
; player more than RADIUS past the line.)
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
    HALF 0                      ; wTrMid = wTrOld / 2 + wNX / 2, wTrOld = wNX
    HALF 2
    ld hl, TrigTab
    xor a
.t: ld [wTrK], a
    push hl
    call Cross                  ; sign of cross(b - a, p - a): the side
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

; Every mover advances by wDoorDt ticks; then the dynamic lines.
Movers:
    xor a
.m: ld [wMvK], a
    call MoverStep
    ld a, [wMvK]
    inc a
    cp NMOVERS
    jr nz, .m
    ; fall through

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
    ld a, [wMvK]
    call FloorPtr
    ld c, [hl]
    inc hl
    ld b, [hl]                  ; BC = the floor
    ld a, [wMvK]
    inc a
    ld e, a
    ldh a, [rSVBK]
    push af
    ld a, THBANK
    ldh [rSVBK], a
    ld hl, wThings + T_CELL
    ld d, NTHINGS
.t: push hl
    ld a, [hl]
    add LOW(CellMov)
    ld l, a
    adc HIGH(CellMov)
    sub l
    ld h, a
    ld a, [hl]
    pop hl
    cp e
    jr nz, .n
    ld a, l
    sub T_CELL - 4
    ld l, a
    ld [hl], c                  ; 4: the floor
    inc l
    ld [hl], b
    add T_CELL - 4 - 1 + 1
    ld l, a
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
