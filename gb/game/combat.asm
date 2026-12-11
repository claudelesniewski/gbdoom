; ---------------------------------------------------------------- shooting monsters
; The pistol's shot (WeaponStep sets wShot when the flash starts) hits the nearest monster
; seen at the crosshair in the last rendered frame: the front-most visible thing whose clip
; window is open in one of the 4 columns about the screen centre (corrected by the timewarp
; scroll). A thing's clip window is the union of the windows of the cells it was seen
; through, so a wall in front closes it.
;
; Thing record in RAM (WRAMX bank THBANK, 16 bytes, tools/gbmodel/mkthings.py):
DEF T_SPR     EQU 6             ; sprite drawn
DEF T_HP      EQU 10            ; health, 0 for things that are not (or no longer) monsters
DEF T_EXTRA   EQU 11            ; its hit sprite; the corpse is the next one
DEF T_PAIN    EQU 12            ; pain chance, 256ths
DEF T_STATE   EQU 13            ; TS_*
DEF T_TIMER   EQU 14            ; ticks (32 Hz) left in the state
DEF T_OWN     EQU 15            ; its own sprite
DEF TS_IDLE   EQU 0             ; asleep
DEF TS_AWAKE  EQU $80           ; bit 7: awake, facing the player and shooting
DEF TS_PAIN   EQU $81           ; (pain wakes)
DEF TS_DYING  EQU 2
DEF TS_DEAD   EQU 3
DEF PAINT     EQU 5             ; DOOM's 6 tics of pain
DEF DYINGT    EQU 18            ; and 20 tics of falling, shown as the hit frame
DEF HEARD     EQU 80            ; log2(1024) * 8: a shot wakes the monsters this close

; HL = field \1 of the record at wTB
MACRO FLD
    ld a, [wTB + 1]
    ld h, a
    ld a, [wTB]
    or \1
    ld l, a
ENDM

; In the main loop before RestCheck: the shot, waking, the monsters' timers, the player's
; death.
Combat:
    ld a, [wShot]
    and a
    jr z, .noshot
    call Hitscan
    call WakeNear
.noshot:
    call WakeSeen
    ld a, [wActN]
    and a
    call nz, ThingThink
    call MoveSome
    ld a, [wHealth]
    and a
    ret nz
    ; fall through

; Dead: the screen goes red, then the level starts again.
PlayerDied:
    ld a, 200
    ld [wRed], a
    ld b, 120
.w: halt
    dec b
    jr nz, .w
    jp Start

; Every monster awake, in pain or dying (wActN of them): Think.
ThingThink:
    ld a, THBANK
    ldh [rSVBK], a
    ld hl, wThings
    ld c, NTHINGS
.t: ld a, l
    or T_STATE
    ld l, a
    ld a, [hl]
    and a
    jr z, .next
    cp TS_DEAD
    jr z, .next
    ld a, l
    and $F0
    ld l, a
    push bc
    call Think
    pop bc
.next:
    ld a, l
    and $F0
    add 16
    ld l, a
    jr nc, .n
    inc h
.n: dec c
    jr nz, .t
    ld a, 1
    ldh [rSVBK], a
    ret

; HL = record of a monster that is awake, in pain or dying (THBANK mapped). Keeps HL.
Think:
    ld a, l
    ld [wTB], a
    ld a, h
    ld [wTB + 1], a
    FLD T_STATE
    ld a, [hl]
    ld [wTSt], a
    bit 7, a
    call nz, Face
    ld a, [wTSt]
    cp TS_AWAKE
    call z, Approach
    FLD T_TIMER                 ; count down by the ticks since the last frame
    ld a, [wDoorDt]
    ld b, a
    ld a, [hl]
    sub b
    jr z, .exp
    jr c, .exp
    ld [hl], a
    jr .done
.exp:
    ld a, 1
    ld [wThChg], a
    ld a, [wTSt]
    cp TS_DYING
    jr z, .dead
    cp TS_PAIN
    jr z, .painend
    call Cooldown               ; awake: shoot if it can see the player
    call Seen
    call c, Attack
    jr .done
.painend:
    FLD T_STATE
    ld [hl], TS_AWAKE
    FLD T_OWN
    ld b, [hl]
    FLD T_SPR
    ld [hl], b
    call Cooldown
    jr .done
.dead:
    FLD T_STATE
    ld [hl], TS_DEAD
    FLD T_EXTRA
    ld b, [hl]
    inc b                       ; the corpse
    FLD T_SPR
    ld [hl], b
    ld hl, wActN
    dec [hl]
.done:
    ld a, [wTB]
    ld l, a
    ld a, [wTB + 1]
    ld h, a
    ret

; The timer: 1.5 to 3.5 s to the next shot
Cooldown:
    call Rand
    and 63
    add 48
    ld b, a
    FLD T_TIMER
    ld [hl], b
    ret

; Turn to face the player. Leaves hVLdist, the log distance.
Face:
    FLD 0
    ld a, [hl+]
    ldh [hVX], a
    ld a, [hl+]
    ldh [hVX + 1], a
    ld a, [hl+]
    ldh [hVY], a
    ld a, [hl]
    ldh [hVY + 1], a
    call VertexAngle
    ldh a, [hVTheta + 1]        ; the player is at the angle from it to the player
    add $80
    ld b, a
    FLD 8
    ld a, [hl]
    cp b
    ret z
    ld [hl], b
    ld a, 1
    ld [wThChg], a
    ret

; A = the id of the thing at wTB
ThingId:
    ld a, [wTB + 1]             ; id = (record - wThings) / 16
    sub HIGH(wThings)
    swap a
    ld b, a
    ld a, [wTB]
    swap a
    or b
    ret

; Carry if the thing at wTB was visible in the last render.
Seen:
    call ThingId
    ld l, a
    ld h, HIGH(wThSlot)
    ld a, [hl]
    cp NVIS
    ret

; Fire at the player: zombiemen 1 bullet, shotgun guys 3 pellets (the ones with pain chance
; 170), each 3-15 points. DOOM spreads a monster's bullets by up to 22.5 degrees, so the
; chance of a hit about halves each time the distance doubles (HitTab).
Attack:
    ldh a, [hVLdist + 1]        ; log2(d) * 8: index (L - 40) / 4, 0..12
    sub 40
    jr nc, .p
    xor a
.p: srl a
    srl a
    cp 12
    jr c, .q
    ld a, 12
.q: add LOW(HitTab)
    ld l, a
    ld a, 0
    adc HIGH(HitTab)
    ld h, a
    ld a, [hl]
    ld [wThr], a
    FLD T_PAIN
    ld a, [hl]
    ld c, 1
    cp 200
    jr z, .one
    ld c, 3
.one:
    ld e, 0                     ; damage
.bul:
    call Rand
    ld hl, wThr
    cp [hl]
    jr nc, .miss
    call Rand
    and 7
    add LOW(BulletTab)
    ld l, a
    ld a, 0
    adc HIGH(BulletTab)
    ld h, a
    ld a, e
    add [hl]
    ld e, a
.miss:
    dec c
    jr nz, .bul
    ld a, e
    and a
    ret z
    ; fall through

; The player takes E points.
PlayerHurt:
    ld a, [wGod]
    and a
    jr nz, .flash
    ld a, [wHealth]
    sub e
    jr nc, .h
    xor a
.h: ld [wHealth], a
.flash:
    ld a, 10
    ld [wRed], a
    ld a, 1
    ld [wThChg], a              ; show the health even at rest
    ret

HitTab:                         ; 256ths, by half octave of distance from 32 units
    db 230, 230, 217, 175, 140, 105, 75, 52, 37, 26, 18, 13, 9

BulletTab:                      ; (rand % 5 + 1) * 3, near enough
    db 3, 6, 9, 12, 15, 6, 9, 12

; Wake the sleeping monsters seen in the last render.
WakeSeen:
    ld a, [wNVis]
    and a
    ret z
    ld c, a
.s: dec c
    ld a, c
    add LOW(wOrder)
    ld l, a
    ld h, HIGH(wOrder)
    ld a, [hl]
    add HIGH(wThSlot) + 1
    ld h, a
    ld l, P_ID
    ld a, [hl]
    call ThingRec
    ld a, THBANK
    ldh [rSVBK], a
    call Wake
    ld a, 1
    ldh [rSVBK], a
    ld a, c
    and a
    jr nz, .s
    ret

; A shot wakes the sleeping monsters within HEARD.
WakeNear:
    ld a, THBANK
    ldh [rSVBK], a
    ld hl, wThings
    ld c, NTHINGS
.t: ld a, l
    or T_HP
    ld l, a
    ld a, [hl]
    and a
    jr z, .next
    ld a, l
    or T_STATE
    ld l, a
    ld a, [hl]
    and a
    jr nz, .next
    ld a, l
    and $F0
    ld l, a
    push hl
    ld a, [hl+]
    ldh [hVX], a
    ld a, [hl+]
    ldh [hVX + 1], a
    ld a, [hl+]
    ldh [hVY], a
    ld a, [hl]
    ldh [hVY + 1], a
    push bc
    call VertexAngle
    pop bc
    pop hl
    ldh a, [hVLdist + 1]
    cp HEARD
    jr nc, .next
    push hl
    call Wake
    pop hl
.next:
    ld a, l
    and $F0
    add 16
    ld l, a
    jr nc, .n
    inc h
.n: dec c
    jr nz, .t
    ld a, 1
    ldh [rSVBK], a
    ret

; HL = a record (THBANK mapped): a sleeping monster wakes. Keeps BC.
Wake:
    ld a, l
    or T_HP
    ld l, a
    ld a, [hl]
    and a
    ret z
    ld a, l
    and $F0
    or T_STATE
    ld l, a
    ld a, [hl]
    and a
    ret nz
    ld [hl], TS_AWAKE
    inc l
    call Rand                   ; reaction time: DOOM's 8 tics, and a little
    and 15
    add 8
    ld [hl], a
    ld hl, wActN
    inc [hl]
    ret

; The shot. Slots of the last render: wNVis of them, wOrder back to front.
Hitscan:
    xor a
    ld [wShot], a
    ldh a, [rSCX]               ; the screen centre is frame pixel 80 + SCX (signed)
    sra a
    add 40 - 2
    ld [wHitC], a
    ld a, [wNVis]
    and a
    ret z
    ld c, a
.slot:
    dec c
    ld a, c
    add LOW(wOrder)
    ld l, a
    ld h, HIGH(wOrder)
    ld a, [hl]
    add HIGH(wThSlot) + 1
    ld d, a                     ; D = the slot's page
    ld e, P_ID
    ld a, [de]
    ld [wHitId], a
    call ThingRec
    ld a, THBANK
    ldh [rSVBK], a
    ld a, l
    add T_HP
    ld l, a
    ld a, [hl]
    ld b, a
    ld a, 1
    ldh [rSVBK], a
    ld a, b
    and a
    jr z, .miss                 ; not a monster, or dying
    ld e, P_X0                  ; columns max(X0, c)..min(X1, c + 4)
    ld a, [de]
    ld b, a
    ld a, [wHitC]
    cp b
    jr c, .x0
    ld b, a
.x0:
    inc e
    ld a, [de]
    ld h, a
    ld a, [wHitC]
    add 4
    cp h
    jr c, .x1
    ld a, h
.x1:
    ld h, a                     ; H = end column
.col:
    ld a, b
    cp h
    jr nc, .miss
    bit 7, a
    jr nz, .nextc
    add a
    ld e, a
    ld a, [de]                  ; t
    inc e
    ld l, a
    ld a, [de]                  ; b
    cp l
    jr nc, .hit                 ; open
.nextc:
    inc b
    jr .col
.miss:
    ld a, c
    and a
    jr nz, .slot
    ret
.hit:
    ld a, [wHitId]
    ; fall through

; Thing A takes a pistol bullet: 5, 10 or 15 points, pain or death.
Damage:
    call ThingRec
    ld a, THBANK
    ldh [rSVBK], a
    call Rand
    and 3
    add LOW(DmgTab)
    ld e, a
    ld a, 0
    adc HIGH(DmgTab)
    ld d, a
    ld a, [de]
    ld b, a
    ld a, l
    add T_HP
    ld l, a
    ld a, [hl]
    sub b
    jr z, .die
    jr c, .die
    ld [hl], a
    call Rand                   ; pain?
    inc l
    inc l                       ; T_PAIN
    cp [hl]
    jr nc, .out
    inc l                       ; T_STATE
    ld a, [hl]
    ld [hl], TS_PAIN
    inc l
    ld [hl], PAINT
    and a
    jr nz, .spr                 ; already in pain: the timer restarts
    jr .act
.die:
    xor a
    ld [hl+], a                 ; T_HP = 0
    inc l
    inc l
    ld a, [hl]                  ; T_STATE: was it in pain?
    ld [hl], TS_DYING
    inc l
    ld [hl], DYINGT
    and a
    jr nz, .spr
.act:
    ld a, [wActN]
    inc a
    ld [wActN], a
.spr:                           ; the hit sprite
    ld a, l
    and $F0
    ld e, a
    or T_EXTRA
    ld l, a
    ld b, [hl]
    ld a, e
    or T_SPR
    ld l, a
    ld [hl], b
    ld a, 1
    ld [wThChg], a
.out:
    ld a, 1
    ldh [rSVBK], a
    ret

; HL = wThings + 16 * A
ThingRec:
    ld l, a
    ld h, 0
    add hl, hl
    add hl, hl
    add hl, hl
    add hl, hl
    ld a, h
    add HIGH(wThings)
    ld h, a
    ret

; A = a pseudo-random byte (an LCG, stirred with DIV)
Rand:
    push bc
    ld a, [wRnd]
    ld b, a
    add a
    add a
    add b
    inc a
    ld b, a
    ldh a, [rDIV]
    xor b
    ld [wRnd], a
    pop bc
    ret

DmgTab:
    db 5, 10, 15, 10

; ---------------------------------------------------------------- walking
; Awake monsters walk toward the player until they are STOPD away. A monster that starts to
; walk becomes a mover (gb/src/things.asm): it leaves the ROM's cell lists and is drawn from
; the chain of the cell it is in. Think owes each one the ticks it should have walked
; (wMovAcc, up to MAXACC); MoveSome pays at most MOVES of them per frame, round robin, with
; the player's collision test (TryMove from the monster's cell; blocked: each axis alone).
DEF T_FACE    EQU 8
DEF T_CELL    EQU 9
DEF STOPD     EQU 53            ; log2(96) * 8: close enough
DEF MAXACC    EQU 10            ; at most 22 units in one step
DEF MINACC    EQU 2
DEF MOVES     EQU 2
DEF wMvRR     EQU $B1F0         ; the last wMovers index moved
DEF wMvLeft   EQU $B1F1
DEF wMvBud    EQU $B1F2
DEF wMvCell   EQU $B1F3         ; the player's hCell, kept
DEF wMvBump   EQU $B1F4         ; and wBump
DEF wMvId     EQU $B1F5         ; (also wSelf: the thing that Solid ignores)
DEF wSelf     EQU wMvId
DEF wMvX      EQU $B1F6         ; the position tried (2 bytes each)
DEF wMvY      EQU $B1F8
DEF wMvOX     EQU $B1FA         ; the position now (also Solid's "from")
DEF wMvOY     EQU $B1FC
DEF wSNew     EQU $B1FE
DEF SOLIDR    EQU 36            ; the player's radius 16 + a zombie's 20

; The awake monster at wTB (THBANK mapped), hVLdist from Face: owe it this frame's walk.
Approach:
    call ThingId
    ld c, a
    ld l, a
    ld h, HIGH(wMovAcc)
    ldh a, [hVLdist + 1]
    cp STOPD
    jr nc, .far
    ld a, [hl]                  ; close enough: stand
    and $80
    ld [hl], a
    ret
.far:
    bit 7, [hl]
    jr nz, .acc
    ld a, [wNMov]
    cp NMOVMAX
    ret nc
    push hl
    call AddMover
    pop hl
    set 7, [hl]
.acc:
    ld a, [hl]
    and $7F
    ld b, a
    ld a, [wDoorDt]
    add b
    cp MAXACC + 1
    jr c, .s
    ld a, MAXACC
.s: or $80
    ld [hl], a
    ret

; C = id of the thing at wTB (THBANK mapped): make it a mover, in its cell's chain.
AddMover:
    ld a, [wNMov]
    add LOW(wMovers)
    ld e, a
    ld d, HIGH(wMovers)
    ld a, c
    ld [de], a
    ld hl, wNMov
    inc [hl]
    FLD T_CELL
    ld e, [hl]
    ; fall through

; C = id, E = cell (THBANK mapped): push it onto the cell's chain.
Link:
    ld d, HIGH(wMovHead)
    ld a, [de]
    ld l, c
    ld h, HIGH(wMovNext)
    ld [hl], a
    ld a, c
    ld [de], a
    ret

; C = id, E = cell (THBANK mapped): take it out of the cell's chain, where it is.
Unlink:
    ld d, HIGH(wMovHead)
    ld h, HIGH(wMovNext)
    ld a, [de]
    cp c
    jr nz, .walk
    ld l, c
    ld a, [hl]
    ld [de], a
    ret
.walk:
    ld l, a
    ld a, [hl]
    cp c
    jr nz, .walk
    ld e, l                     ; next[prev] = next[id]
    ld l, c
    ld a, [hl]
    ld l, e
    ld [hl], a
    ret

; Up to MOVES movers that are awake and owed MINACC ticks or more take their step.
MoveSome:
    ld a, [wNMov]
    and a
    ret z
    ld [wMvLeft], a
    ld a, MOVES
    ld [wMvBud], a
    ld a, THBANK
    ldh [rSVBK], a
.next:
    ld a, [wMvRR]
    inc a
    ld hl, wNMov
    cp [hl]
    jr c, .ok
    xor a
.ok:ld [wMvRR], a
    add LOW(wMovers)
    ld l, a
    ld h, HIGH(wMovers)
    ld a, [hl]
    ld c, a
    ld l, a
    ld h, HIGH(wMovAcc)
    ld a, [hl]
    and $7F
    cp MINACC
    jr c, .skip
    ld a, c
    call ThingRec
    ld a, l
    or T_STATE
    ld l, a
    ld a, [hl]
    cp TS_AWAKE
    jr nz, .skip
    call Walk
    ld hl, wMvBud
    dec [hl]
    jr z, .out
.skip:
    ld hl, wMvLeft
    dec [hl]
    jr nz, .next
.out:
    ld a, 1
    ldh [rSVBK], a
    ret

; C = id of an awake mover (THBANK mapped): walk wMovAcc ticks toward its facing.
Walk:
    ld a, c
    ld [wMvId], a
    call ThingRec
    ld a, l
    ld [wTB], a
    ld a, h
    ld [wTB + 1], a
    ld l, c
    ld h, HIGH(wMovAcc)
    ld a, [hl]
    and $7F
    ld b, a
    ld [hl], $80                ; paid
    add a                       ; 2.25 units a tick (DOOM's zombies: 8 units per 4 tics)
    add a
    add a
    add b
    srl a
    srl a
    ld [wDist], a
    xor a
    ld [wDx], a
    ld [wDx + 1], a
    ld [wDy], a
    ld [wDy + 1], a
    FLD T_FACE
    ld a, [hl]
    call AddMove
    FLD 0                       ; wMvOX/OY = x, y; wMvX/Y = x + round(dx), y + round(dy)
    ld de, wMvOX
    ld b, 4
.cp:ld a, [hl+]
    ld [de], a
    inc de
    dec b
    jr nz, .cp
    ld hl, wDx
    ld de, wMvOX
    ld bc, wMvX
    call .add
    ld hl, wDy
    ld de, wMvOY
    ld bc, wMvY
    call .add
    FLD T_CELL
    ld b, [hl]
    ld a, 1
    ldh [rSVBK], a
    ldh a, [hCell]
    ld [wMvCell], a
    ld a, b
    ldh [hCell], a
    ld a, [wBump]
    ld [wMvBump], a
    ld hl, wMvX                 ; the whole step, else each axis alone
    ld de, wMvY
    call TryAtM
    jr nc, .go
    ld hl, wMvX
    ld de, wMvOY
    call TryAtM
    jr nc, .go
    ld hl, wMvOX
    ld de, wMvY
    call TryAtM
.go:
    ld a, [wMvBump]
    ld [wBump], a
    ld a, [wMvCell]
    ldh [hCell], a
    ld a, THBANK
    ldh [rSVBK], a
    ret c                       ; blocked
    FLD 0
    ld a, [wNX]
    ld [hl+], a
    ld a, [wNX + 1]
    ld [hl+], a
    ld a, [wNY]
    ld [hl+], a
    ld a, [wNY + 1]
    ld [hl], a
    ld a, 1
    ld [wThChg], a
    FLD T_CELL
    ld a, [wNCell]
    cp [hl]
    ret z
    ld e, [hl]                  ; a new cell: move it to that chain, with that floor and light
    ld [hl], a
    ld a, [wMvId]
    ld c, a
    push de
    call Unlink
    pop de
    FLD T_CELL
    ld e, [hl]
    call Link
    ld a, ASSETBANK
    ld [rROMB0], a
    FLD T_CELL
    ld l, [hl]
    ld h, 0
    add hl, hl
    add hl, hl
    ld de, CellInfo
    add hl, de
    ld a, [hl+]
    ld b, a
    ld a, [hl+]
    ld c, a
    ld d, [hl]
    FLD 4
    ld a, b
    ld [hl+], a
    ld a, c
    ld [hl+], a
    inc l                       ; (6: the sprite)
    ld [hl], d                  ; 7: light row
    ret
.add:                           ; [BC] = [DE] + hi([HL] + $80), 2 bytes
    ld a, [hl+]
    add $80
    ld a, [hl]
    adc 0
    ld l, a
    rla
    sbc a
    ld h, a                     ; HL = rounded move, sign-extended
    ld a, [de]
    add l
    ld [bc], a
    inc de
    inc bc
    ld a, [de]
    adc h
    ld [bc], a
    ret

; ---------------------------------------------------------------- solid monsters
; TryAt for the player: also blocked by live monsters.
TryAtP:
    call TryAt
    ret c
    ld a, [wGod]                ; bit 1 (test scripts): walk through monsters
    bit 1, a
    ret nz                      ; (carry clear)
    ld a, [wPosX + 1]
    ld [wMvOX], a
    ld a, [wPosX + 2]
    ld [wMvOX + 1], a
    ld a, [wPosY + 1]
    ld [wMvOY], a
    ld a, [wPosY + 2]
    ld [wMvOY + 1], a
    ld a, $FF
    ld [wSelf], a
    jr Solid

; TryAt for the walking monster wSelf, from wMvOX/OY.
TryAtM:
    call TryAt
    ret c
    ; fall through

; After a legal TryAt: carry if (wNX, wNY) is within SOLIDR (on both axes) of a live monster
; other than wSelf, and no further from it than (wMvOX, wMvOY) is: a step that leaves a monster
; is always allowed. Tests the movers, and the things listed for wNCell. Leaves WRAMX bank 1.
Solid:
    ld a, THBANK
    ldh [rSVBK], a
    ld a, [wNMov]
    and a
    jr z, .rom
    ld b, a
    ld de, wMovers
.m: ld a, [de]                  ; quick test first: |x - thing's x| < SOLIDR
    inc e
    ld l, a
    ld h, 0
    add hl, hl
    add hl, hl
    add hl, hl
    add hl, hl
    ld a, h
    add HIGH(wThings)
    ld h, a
    ld a, [wNX]
    sub [hl]
    ld c, a
    inc l
    ld a, [wNX + 1]
    sbc [hl]
    ld h, a
    ld a, c
    add SOLIDR
    ld c, a
    ld a, h
    adc 0
    jr nz, .mn
    ld a, c
    cp 2 * SOLIDR
    jr nc, .mn
    dec e
    ld a, [de]
    inc e
    call .test
    jr c, .out
.mn:dec b
    jr nz, .m
.rom:
    ld a, SPRBANK
    ld [rROMB0], a
    ld a, [wNCell]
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
    jr z, .out                  ; (carry clear)
    ld b, [hl]
.r: inc hl
    ld e, [hl]
    ld d, HIGH(wMovAcc)
    ld a, [de]
    rla                         ; a mover: tested above
    jr c, .rn
    ld a, e
    call .test
    jr c, .out
.rn:dec b
    jr nz, .r
    xor a
.out:
    ld a, 1
    ldh [rSVBK], a
    ret
.test:                          ; A = id: carry if it blocks. Keeps BC, DE, HL.
    push hl
    push de
    push bc
    ld hl, wSelf
    cp [hl]
    jr z, .tno
    call ThingRec
    push hl
    ld de, wNX
    call Cheb
    pop hl
    cp SOLIDR
    jr nc, .tno
    ld [wSNew], a
    ld a, l
    or T_HP
    ld l, a
    ld a, [hl]
    and a
    jr z, .tno                  ; not a monster, or dead
    ld a, l
    and $F0
    ld l, a
    ld de, wMvOX
    call Cheb
    ld hl, wSNew
    cp [hl]                     ; carry: it was nearer (moving away)
    ccf
    jr .tout
.tno:
    xor a
.tout:
    pop bc
    pop de
    pop hl
    ret

; A = max(|[DE] - [HL]|, |[DE + 2] - [HL + 2]|) of signed 16-bit pairs; 255 if it is SOLIDR
; or more.
Cheb:
    call .abs
    cp SOLIDR
    jr nc, .big
    ld b, a
    call .abs
    cp b
    ret nc
    ld a, b
    ret
.abs:
    ld a, [de]
    sub [hl]
    ld c, a
    inc de
    inc hl
    ld a, [de]
    sbc [hl]
    inc de
    inc hl
    inc a
    jr z, .neg                  ; high byte $FF
    dec a
    jr nz, .big
    ld a, c
    ret
.neg:
    ld a, c
    cpl
    inc a
    ret nz
.big:
    ld a, 255
    ret
