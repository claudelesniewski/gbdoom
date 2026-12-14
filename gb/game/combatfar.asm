; In the assets bank (ASSETBANK), included at the end of game.asm. Uses only ROM0
; routines that do not change the ROM bank.

; The shot (wShot 1 the pistol, 2 the shotgun). The pistol's bullet tests the 4 columns at
; the centre of the screen. The shotgun fires 7 pellets, as DOOM's A_FireShotgun, each 2
; columns wide, spread -5..5 columns (about 5.6 degrees, DOOM's spread) with more near the
; centre; each does a pistol bullet's damage. wShot 3 is the fist (Punch).
Hitscan:
    ld a, [wShot]
    cp 3
    jp z, Punch
    dec a
    ld a, 1
    ld b, 4
    jr z, .set
    ld a, 7
    ld b, 2
.set:
    ld [wPel], a
    ld a, b
    ld [wHitW], a
    xor a
    ld [wShot], a
.pellet:
    ldh a, [rSCX]               ; the screen centre is frame pixel 80 + SCX (signed)
    sra a
    add 40
    ld b, a
    ld a, [wHitW]
    srl a
    ld c, a
    ld a, b
    sub c
    ld b, a
    ld a, [wHitW]
    cp 4
    jr z, .c
    call Rand
    and 7
    ld c, a
    call Rand
    and 3
    add c
    sub 5
    add b
    ld b, a
.c: ld a, b
    ld [wHitC], a
    call HitOne
    ld hl, wPel
    dec [hl]
    jr nz, .pellet
    ret

; The first monster under columns wHitC..wHitC + wHitW - 1 takes a bullet.
HitOne:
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
    ld a, [wHitW]
    ld l, a
    ld a, [wHitC]
    add l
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
    ld a, [wMelee]
    and a
    jp nz, PunchHit
    ld a, [wHitId]
    ; fall through

; Thing A takes a pistol bullet: 5, 10 or 15 points, pain or death.
Damage:
    push af
    call Rand
    and 3
    add LOW(DmgTab)
    ld e, a
    ld a, 0
    adc HIGH(DmgTab)
    ld d, a
    ld a, [de]
    ld b, a
    pop af
    ; fall through

; Thing A takes B points. Leaves WRAMX bank 1.
DamageN:
    call ThingRec
    ld a, THBANK
    ldh [rSVBK], a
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
    inc l
    inc l
    ld a, [hl]                  ; T_PAIN 0: a barrel
    dec l
    dec l
    and a
    jr z, .barrel
    push hl
    call Drop
    pop hl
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
    ld a, e                     ; pain or death: its sound
    or T_HP
    ld l, a
    ld a, [hl]
    and a
    ld a, SFX_PAIN
    jr nz, .snd
    ld a, SFX_DIE
.snd:
    call Sfx
.out:
    ld a, 1
    ldh [rSVBK], a
    ret
.barrel:                        ; it bursts: BEXP A-E, full bright (Barrel)
    xor a
    ld [hl+], a                 ; T_HP = 0
    ld b, [hl]                  ; T_EXTRA: BEXP A
    inc l
    inc l
    ld [hl], TS_BARREL
    inc l
    ld [hl], BEXPT
    ld a, l
    and $F0
    or T_SPR
    ld l, a
    ld [hl], b
    inc l
    ld [hl], 31                 ; T_LIGHT
    ld hl, wActN
    inc [hl]
    ld a, 1
    ld [wThChg], a
    jr .out

; A monster dies (HL in its record, THBANK mapped): a zombieman drops a clip and a shotgun guy
; his shotgun, as in DOOM's P_KillMobj. The item takes the next of the spare thing slots
; (FIRSTDROP and up, round robin: the oldest goes when they run out), at the monster's place,
; and joins its cell's chain of movers without being one (it never moves): ThingsBegin marks
; it $FD so ThingsInCell draws it, and Pickups looks in the chain. T_EXTRA 1 marks it dropped
; (half the ammunition), T_PAIN 1 that it is in a chain. Uses all registers.
Drop:
    ld a, l
    and $F0
    ld l, a
    push hl                     ; the monster
    or T_OWN
    ld l, a
    ld a, [hl]
    cp SPR_TROO
    jr z, .none
    ld a, l
    and $F0
    or T_PAIN
    ld l, a
    ld a, [hl]
    cp 170                      ; (the shotgun guys' pain chance)
    ld b, SPR_SHOT
    jr z, .s
    ld b, SPR_CLIP
.s: ld a, [wDropN]
    inc a
    cp FIRSTMISS - FIRSTDROP
    jr c, .n
    xor a
.n: ld [wDropN], a
    add FIRSTDROP
    ld c, a                     ; C = the slot
    push bc
    call ThingRec
    ld a, l
    or T_PAIN
    ld l, a
    ld a, [hl]
    and a
    jr z, .fresh                ; not in a chain yet
    ld a, l
    and $F0
    or T_CELL
    ld l, a
    ld e, [hl]
    call Unlink
.fresh:
    pop bc                      ; B = sprite, C = slot
    pop de                      ; DE = the monster's record
    ld a, c
    call ThingRec
    push bc
    ld b, 6
.cp:                            ; x, y, floor
    ld a, [de]
    inc e
    ld [hl+], a
    dec b
    jr nz, .cp
    pop bc
    ld a, b
    ld [hl+], a                 ; T_SPR
    ld a, e
    and $F0
    or T_CELL
    ld e, a
    ld a, [de]
    push af
    push hl
    ld l, a                     ; the cell's light: CellInfo + 4 cell + 2
    ld h, 0
    add hl, hl
    add hl, hl
    ld de, CellInfo + 2
    add hl, de
    ld a, [hl]
    pop hl
    ld [hl+], a                 ; T_LIGHT
    inc l                       ; T_FACE
    pop af
    ld e, a                     ; E = the cell
    ld [hl+], a                 ; T_CELL
    xor a
    ld [hl+], a                 ; T_HP
    inc a
    ld [hl+], a                 ; T_EXTRA: dropped
    ld [hl+], a                 ; T_PAIN: in a chain
    ld [wDrops], a
    dec a
    ld [hl+], a                 ; T_STATE
    ld [hl+], a                 ; T_TIMER
    ld [hl], b                  ; T_OWN
    ld h, HIGH(wThGone)         ; there to be picked up
    ld l, c
    ld [hl], a
    call Link                   ; C = node, E = cell
    call DropList
    ld a, 1
    ld [wThChg], a
    ret
.none:
    pop hl
    ret

DmgTab:
    db 5, 10, 15, 10

; ---------------------------------------------------------------- the fist
; DOOM's A_Punch: the first monster (or barrel) along the view within MELEERANGE (64 units)
; takes (P_Random() % 10 + 1) * 2 points, with a thud. Here the first one under the 4 columns
; at the centre, as for the pistol's bullet, if its centre is within 64 units of the player's.
; Combat spends no ammunition on it, and it wakes the monsters near, as a shot does.
DEF MELEER EQU 64
Punch:
    xor a
    ld [wShot], a
    ld a, 4
    ld [wHitW], a
    ldh a, [rSCX]               ; the screen centre is frame pixel 80 + SCX (signed)
    sra a
    add 40 - 2
    ld [wHitC], a
    ld a, 1
    ld [wMelee], a
    call HitOne
    xor a
    ld [wMelee], a
    ret

; HitOne found thing wHitId under the crosshair: hit it if it is in reach.
PunchHit:
    call PlayerXY
    ld a, [wHitId]
    call ThingRec
    ld a, THBANK
    ldh [rSVBK], a
    ld de, wFlyP
    call Far16.one              ; |dx|, |dy|, at most 255
    ld b, a
    call Far16.one
    ld c, a
    ld a, 1
    ldh [rSVBK], a
    ld a, b
    cp MELEER + 1
    ret nc
    ld a, c
    cp MELEER + 1
    ret nc
    ld hl, 0                    ; dx^2 + dy^2 <= MELEER^2
    ld a, b
    call .sq
    ld a, c
    call .sq
    ld de, -(MELEER * MELEER + 1)
    add hl, de
    ret c
    call Rand                   ; (rand % 10 + 1) * 2
.m: sub 10
    jr nc, .m
    add 11
    add a
    push af
    ld a, SFX_PUNCH
    call Sfx
    pop af
    ld b, a
    ld a, [wHitId]
    jp DamageN
.sq:                            ; HL += A * A
    and a
    ret z
    ld e, a
    ld d, 0
.s: add hl, de
    dec a
    jr nz, .s
    ret

; From CombatFar each frame: a weapon switch wants the fist's tiles or the shotgun's (wWant)
; and they are neither in VRAM nor staged: copy them from ROM to WSTAGE (WBANK), from where
; WStep (weapondata.asm) sends them to VRAM over a few VBlanks.
StageTiles:
    ld a, [wWant]
    ld c, a
    ld a, [wStg]
    cp c
    ret z
    ld a, [wRgn]
    cp c
    ret z
    ld a, $FF
    ld [wStg], a
    ld hl, WeaponTiles + $800   ; the shotgun's in VRAM bank 1
    ld a, c
    and a
    jr z, .src
    ld hl, FistTiles
.src:
    ldh a, [rSVBK]
    push af
    ld a, WBANK
    ldh [rSVBK], a
    ld de, WSTAGE
    ld bc, FISTBLK * 16
.c: ld a, [hl+]
    ld [de], a
    inc de
    dec bc
    ld a, b
    or c
    jr nz, .c
    pop af
    ldh [rSVBK], a
    xor a
    ld [wStgPos], a
    ld a, [wWant]
    ld [wStg], a
    ret

; The item C just dropped (THBANK mapped) is also listed in the chains of the other cells its
; sprite reaches (DropRelist, relist.asm). Keeps wNX, wNY and wNCell.
DropList:
    ld hl, wNX
    ld b, 5
.sv:ld a, [hl+]
    push af
    dec b
    jr nz, .sv
    call DropRelistAsset
    ld hl, wNCell
    ld b, 5
.rs:pop af
    ld [hl-], a
    dec b
    jr nz, .rs
    ret

; From Combat each frame: something picked up (Pickups): its sound and effect; then the floor.
CombatFar:
    call StageTiles
    ld a, [wPicked]
    and a
    jr z, Nukage
    ld a, SFX_ITEM
    call Sfx
    call PickEffect
    ; fall through

; Secret sectors (DOOM's special 9): bits 5-7 of the cell's CellInfo 4th byte, one per secret
; sector. The first time the player stands in one, it counts once in wSecrets, as DOOM's
; P_PlayerInSpecialSector does (shown on the level-end screen).
; Damaging floors (DOOM's sector specials 5, 7, 4 and 16): when the level clock's second turns
; over (LevelClock, which runs after Combat, adds wDoorDt to wTimeT), the player loses the
; damage of their cell (bits 0-4 of that byte), as DOOM does every 32 tics.
Nukage:
    ldh a, [hCell]
    ld l, a
    ld h, 0
    add hl, hl
    add hl, hl
    ld de, CellInfo + 3
    add hl, de
    ld a, [hl]
    and $E0
    jr z, .floor
    ld b, a
    ld a, [wSecFound]
    ld c, a
    or b
    cp c
    jr z, .floor                ; counted already
    ld [wSecFound], a
    ld a, [wSecrets]
    inc a
    ld [wSecrets], a
.floor:
    ld a, [wDoorDt]
    ld b, a
    ld a, [wTimeT]
    add b
    cp 32
    ret c
    ld a, [wGod]
    rra
    ret c                       ; bit 0: no damage
    ld a, [hl]
    and $1F
    ret z
    ld e, a
    jp PlayerHurtArmour         ; health 0: Combat's PlayerDied

; Pickups took sprite wPicked - 1: its entry in PickTab adds points to a variable, up to a
; most, and may set the armour class.
PickEffect:
    ld a, [wPicked]
    dec a
    ld b, a
    xor a
    ld [wPicked], a
    ld hl, PickTab
.find:
    ld a, [hl+]
    cp $FF
    ret z
    cp b
    jr z, .got
    ld de, PICKLEN - 1
    add hl, de
    jr .find
.got:
    ld a, 1
    ld [wThChg], a
    ld e, [hl]                  ; the variable
    inc hl
    ld d, HIGH(wHealth)
    ld a, [de]                  ; ammunition for an empty weapon, as DOOM's P_GiveAmmo: a clip
    and a                       ; raises the pistol over the fist, shells the shotgun (if the
    jr nz, .nosw                ; player has it) over the fist or the pistol
    ld a, e
    cp LOW(wAmmo)
    jr nz, .shl
    ld a, [wWeap]
    cp 2
    jr nz, .nosw
    ld a, 3
    ld [wWReq], a
    jr .nosw
.shl:
    cp LOW(wShells)
    jr nz, .nosw
    ld a, [wHave]
    and a
    jr z, .nosw
    ld a, [wWeap]
    cp 1
    jr z, .nosw
    ld a, 2
    ld [wWReq], a
.nosw:
    ld a, [hl+]
    ld b, a                     ; points
    ld a, [wPickHalf]           ; dropped by a monster: half (DOOM's dropped clip 5, shotgun 4)
    and a
    jr z, .full
    srl b
.full:
    ld c, [hl]                  ; most
    inc hl
    ld a, [de]
    cp c
    jr nc, .class
    add b
    jr c, .most
    cp c
    jr c, .set
.most:
    ld a, c
.set:
    ld [de], a
.class:
    ld a, [hl]
    and a
    ret z
    bit 6, a
    jr nz, .weapon
    bit 7, a
    jr z, .cls
    ld a, [wArmT]               ; a bonus: green only if none
    and a
    ret nz
    inc a
.cls:
    ld [wArmT], a
    ret
.weapon:                        ; a new weapon is raised at once, as in DOOM's P_GiveWeapon
    ld a, [wHave]
    and a
    ret nz
    inc a
    ld [wHave], a
    inc a
    ld [wWReq], a
    ret

; ---------------------------------------------------------------- the imp's fireball
; DOOM's imp claws at melee range and otherwise throws a fireball (A_TroopAttack): a missile
; that flies at 10 units a tic, so it can be dodged, and bursts on a wall or on the player
; for 3-24 points. Here it takes one of the last NTHINGS - FIRSTMISS thing slots (none
; free: no shot), flies level at the imp's height + FLYZ in the direction the imp faces, is
; drawn from its cell's chain like a dropped item, and goes through monsters. Its steps are
; TryAt's (the player's radius and steps), FLYSTEP units every 2 ticks.
DEF MELEED  EQU 47              ; log2(60) * 8: DOOM's melee range (64 - 20 + the player's 16)
DEF FLYSTEP EQU 22              ; units per 2 ticks of 32 Hz (DOOM: 10 a tic of 35 Hz)
DEF FLYZ    EQU 32              ; above the imp's floor
DEF BALLR   EQU 22              ; hits the player this close (his radius 16 + the ball's 6)
DEF FLYT    EQU 4               ; ticks per flight frame
DEF BOOMT   EQU 5               ; ticks per bursting frame
DEF wFlyOwn EQU $B099           ; per fireball slot: the id of the imp that threw it
DEF BALLHIT EQU 26              ; a fireball hits a thing this near (6 + 20, on the larger axis)
DEF wFlyP   EQU $B0BB           ; the player's x, y (for Cheb)
DEF wFlyZf  EQU $B0A0           ; per fireball slot: the fraction of its height (8.8)

; The imp at wTB fires (Attack).
ImpAttack:
    ldh a, [hVLdist + 1]
    cp MELEED
    jr nc, .ball
    call ImpDamage              ; the claw always hits
    jp PlayerHurt
.ball:
    ld c, FIRSTMISS
.f: ld a, c
    call ThingRec
    ld a, l
    or T_STATE
    ld l, a
    ld a, [hl]
    and a
    jr z, .free
    inc c
    ld a, c
    cp NTHINGS
    jr c, .f
    ret                         ; all in flight
.free:
    push hl
    call ThingId                ; the thrower, spared by its fireball (BallThing)
    ld b, a
    ld a, c
    sub FIRSTMISS
    add LOW(wFlyOwn)
    ld l, a
    ld h, HIGH(wFlyOwn)
    ld [hl], b
    pop hl
    ld [hl], TS_FLY
    inc l
    ld [hl], FLYT               ; T_TIMER
    ld a, l
    and $F0
    ld e, a
    ld d, h                     ; DE = the fireball
    FLD 0                       ; HL = the imp
    ld b, 4
.cp:                            ; x, y
    ld a, [hl+]
    ld [de], a
    inc e
    dec b
    jr nz, .cp
    ld a, [hl+]                 ; its floor + FLYZ
    add FLYZ
    ld [de], a
    inc e
    ld a, [hl+]
    adc 0
    ld [de], a
    inc e
    ld a, SPR_BAL1
    ld [de], a                  ; T_SPR
    inc e
    ld a, 31                    ; T_LIGHT: full bright
    ld [de], a
    inc e
    inc l
    inc l
    ld a, [hl+]                 ; T_FACE: towards the player (Face)
    ld [de], a
    inc e
    ld a, [hl]                  ; T_CELL
    ld [de], a
    inc e
    ld b, a
    xor a
    ld [de], a                  ; T_HP: not a monster
    inc e
    ld [de], a                  ; T_EXTRA: ticks not flown yet
    ld e, b                     ; E = the cell
    ld h, HIGH(wThGone)
    ld l, c
    ld [hl], a                  ; drawn
    call Link                   ; C = node, E = cell
    call Aim
    call MissRelist
    ld a, 1
    ld [wDrops], a              ; (ThingsBegin: drawn from the chains)
    ld [wThChg], a
    ld hl, wActN
    inc [hl]
    ret

; The fireball C (THBANK mapped) is listed in the chains of the cells its sprite reaches, as
; a walking monster is (Relist): it joins wMovers when first thrown and stays there, as the
; slot is reused. With wMovers full, only its own cell's chain lists it.
MissRelist:
    ld a, [wNMov]
    ld b, a
    ld hl, wMovers
    ld e, 0
.f: ld a, e
    cp b
    jr z, .add
    ld a, [hl+]
    cp c
    jr z, .have
    inc e
    jr .f
.add:
    cp NMOVMAX
    ret nc
    ld [hl], c
    inc a
    ld [wNMov], a
.have:
    ld a, e
    jp RelistAsset

; The fireball C, just thrown by the imp at wTB, aims at the player as DOOM's P_SpawnMissile
; does: its height changes by T_OWN.T_PAIN (8.8, signed) per FLYSTEP, so that it is level
; with him (his cell's floor + FLYZ) when it gets there. Keeps C.
Aim:
    push bc
    ld a, c
    sub FIRSTMISS
    add LOW(wFlyZf)
    ld l, a
    ld h, HIGH(wFlyZf)
    ld [hl], $80
    FLD 0                       ; DOOM's P_AproxDistance: |dx| + |dy| - min / 2
    ldh a, [hPX]
    sub [hl]
    ld e, a
    inc l
    ldh a, [hPX + 1]
    sbc [hl]
    ld d, a
    inc l
    call Abs16
    push de
    ldh a, [hPY]
    sub [hl]
    ld e, a
    inc l
    ldh a, [hPY + 1]
    sbc [hl]
    ld d, a
    call Abs16
    pop bc
    ld h, b
    ld l, c
    add hl, de
    ld a, c
    sub e
    ld a, b
    sbc d
    jr c, .min                  ; BC is the smaller
    ld b, d
    ld c, e
.min:
    srl b
    rr c
    ld a, l
    sub c
    ld l, a
    ld a, h
    sbc b
    ld h, a
    ld de, -FLYSTEP             ; C = steps there, 1-255
    ld c, 0
.st:add hl, de
    jr nc, .sd
    inc c
    jr nz, .st
    dec c
.sd:ld a, c
    and a
    jr nz, .dz
    inc c
.dz:ldh a, [hCell]              ; DE = his floor - its, B its sign
    ld l, a
    ld h, 0
    add hl, hl
    add hl, hl
    ld de, CellInfo
    add hl, de
    ld e, [hl]
    inc hl
    ld d, [hl]
    FLD 4
    ld a, e
    sub [hl]
    ld e, a
    inc l
    ld a, d
    sbc [hl]
    ld d, a
    ld b, d
    call Abs16
    ld a, d                     ; at most 255
    and a
    jr z, .q
    ld e, 255
.q: ld h, e                     ; HL = |dz| * 256 / steps
    ld l, 0
    call Div
    bit 7, b
    jr z, .pos
    xor a
    sub l
    ld l, a
    ld a, 0
    sbc h
    ld h, a
.pos:
    ld d, h
    ld e, l
    pop bc
    ld a, c
    call ThingRec
    ld a, l
    or T_PAIN
    ld l, a
    ld [hl], e
    or T_OWN
    ld l, a
    ld [hl], d
    ret

; DE = |DE|. Keeps BC, HL.
Abs16:
    bit 7, d
    ret z
    xor a
    sub e
    ld e, a
    ld a, 0
    sbc d
    ld d, a
    ret

; HL = HL / C (C > 0). Uses A, E.
Div:
    xor a
    ld e, 16
.d: add hl, hl
    rla
    jr c, .s
    cp c
    jr c, .n
.s: sub c
    inc l
.n: dec e
    jr nz, .d
    ret

; E = 3-24, DOOM's (rand % 8 + 1) * 3
ImpDamage:
    call Rand
    and 7
    inc a
    ld e, a
    add a
    add e
    ld e, a
    ret

; Think's for the fireball or exploding barrel at wTB (THBANK mapped), wTSt its state.
Fly:
    ld a, [wTSt]
    cp TS_BARREL
    jp z, Barrel
    cp TS_BOOM
    jr z, .boom
    FLD T_EXTRA                 ; the ticks owed
    ld a, [wDoorDt]
    add [hl]
    ld [hl], a
.step:
    FLD T_EXTRA
    ld a, [hl]
    sub 2
    jr c, .anim
    ld [hl], a
    call FlyStep
    ret c                       ; burst
    jr .step
.anim:                          ; flight frames A, B
    call .tick
    ret nc
    ld [hl], FLYT
    FLD T_SPR
    ld a, [hl]
    xor SPR_BAL1 ^ (SPR_BAL1 + 1)
    ld [hl], a
    ret
.boom:                          ; bursting: C, D, E, then gone
    call .tick
    ret nc
    ld [hl], BOOMT
    FLD T_SPR
    inc [hl]
    ld a, [hl]
    cp SPR_BAL1 + 5
    ret c
    FLD T_STATE                 ; the slot is free again
    ld [hl], 0
    call ThingId
    ld c, a
    ld h, HIGH(wThGone)
    ld l, a
    ld [hl], 1
    FLD T_CELL
    ld e, [hl]
    call Unlink
    ld hl, wActN
    dec [hl]
    ret
.tick:                          ; T_TIMER -= the ticks: carry when it runs out (HL = it)
    ld a, 1
    ld [wThChg], a
    FLD T_TIMER
    ld a, [wDoorDt]
    ld b, a
    ld a, [hl]
    sub b
    jr z, .out
    jr c, .out
    ld [hl], a
    ret
.out:
    scf
    ret

; Carry if a live monster or barrel other than the thrower is within BALLHIT of (wNX, wNY),
; DOOM's fireball and thing radii added (6 + 20). It takes (rand % 8 + 1) * 3 (DamageN),
; unless it is of the thrower's kind: as in DOOM, an imp's fireball spares imps. No
; infighting: a monster hit still goes for the player. Keeps THBANK mapped.
BallThing:
    call ThingId
    sub FIRSTMISS
    add LOW(wFlyOwn)
    ld l, a
    ld h, HIGH(wFlyOwn)
    ld b, [hl]
    ld c, 0
.t: ld a, c
    cp b
    jr z, .next                 ; the thrower
    call ThingRec
    ld a, l
    or T_HP
    ld l, a
    ld a, [hl]
    and a
    jr z, .next                 ; not a monster or barrel, or dead
    ld a, l
    and $F0
    ld l, a
    ld de, wNX
    call Far16
    cp BALLHIT
    jr c, .hit
.next:
    inc c
    ld a, c
    cp FIRSTMISS
    jr c, .t
    and a
    ret
.hit:
    ld a, c
    call ThingRec
    ld a, l
    or T_OWN
    ld l, a
    ld e, [hl]                  ; its kind
    ld a, b
    call ThingRec
    ld a, l
    or T_OWN
    ld l, a
    ld a, [hl]
    cp e
    jr z, .spare
    call ImpDamage
    push bc
    ld b, e
    ld a, c
    call DamageN
    ld a, THBANK
    ldh [rSVBK], a
    pop bc
    call Provoke
.spare:
    scf
    ret

; The fireball at wTB (THBANK mapped) flies FLYSTEP units. Carry: it burst (TS_BOOM), on
; a wall or the player.
FlyStep:
    FLD 0                       ; wMvOX/OY = x, y
    ld de, wMvOX
    ld b, 4
.cp:ld a, [hl+]
    ld [de], a
    inc de
    dec b
    jr nz, .cp
    FLD T_FACE
    ld c, [hl]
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
    ld a, FLYSTEP
    ld [wDist], a
    ld a, c
    call Walk.aim
    ld hl, wMvX
    ld de, wMvY
    call TryAtFar
    push af
    ld a, [wMvBump]             ; it opens no doors
    ld [wBump], a
    ld a, [wMvCell]
    ldh [hCell], a
    ld a, THBANK
    ldh [rSVBK], a
    pop af
    jp c, Burst
    call PlayerXY               ; the player within BALLR of where it would be: he is hit,
    ld hl, wNX                  ; and it bursts where it is (as DOOM's, at his edge)                  ; (wNX, wNY: x, y as in a record)
    ld de, wFlyP
    call Cheb
    cp BALLR
    jp c, .hit
    call BallThing              ; a monster or barrel in the way: it bursts where it is
    jp c, Burst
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
    call ThingId                ; its height: + T_OWN.T_PAIN
    sub FIRSTMISS
    add LOW(wFlyZf)
    ld e, a
    ld d, HIGH(wFlyZf)
    FLD T_PAIN
    ld a, [de]
    add [hl]
    ld [de], a
    ld a, 0
    adc a
    ld c, a                     ; the fraction's carry
    inc l
    inc l
    inc l
    ld a, [hl]                  ; T_OWN
    ld e, a
    rla
    sbc a
    ld d, a
    ld a, e
    add c
    ld e, a
    ld a, d
    adc 0
    ld d, a
    FLD 4
    ld a, [hl]
    add e
    ld [hl+], a
    ld a, [hl]
    adc d
    ld [hl], a
    FLD T_CELL
    ld a, [wNCell]
    cp [hl]
    jr z, .list
    ld e, [hl]                  ; a new cell: move it to that chain
    ld [hl], a
    call ThingId
    ld c, a
    push bc
    call Unlink
    pop bc
    FLD T_CELL
    ld e, [hl]
    call Link
.list:                          ; and the chains of the cells it reaches
    call ThingId
    ld c, a
    call MissRelist
.player:
    and a
    ret
.hit:
    call ImpDamage
    call PlayerHurt
    ; fall through

; The fireball at wTB bursts. Sets carry.
Burst:
    FLD T_STATE
    ld [hl], TS_BOOM
    inc l
    ld [hl], BOOMT
    FLD T_SPR
    ld [hl], SPR_BAL1 + 2
    ld a, SFX_BOOM
    call Sfx
    ld a, 1
    ld [wThChg], a
    scf
    ret

; wFlyP = the player's x, y (as in a record). Keeps BC.
PlayerXY:
    ld hl, wPosX + 1
    ld de, wFlyP
    ld a, [hl+]
    ld [de], a
    inc e
    ld a, [hl]
    ld [de], a
    inc e
    ld hl, wPosY + 1
    ld a, [hl+]
    ld [de], a
    inc e
    ld a, [hl]
    ld [de], a
    ret

; ---------------------------------------------------------------- barrels
; DOOM's barrel (MT_BARREL): 20 health, solid, shot like a monster but it neither wakes nor
; feels pain (T_PAIN 0 marks it). Killed, it shows BEXP A-E full bright, BEXPT ticks each,
; sounds at C and at D hurts everything within 128 units by 128 - distance (A_Explode,
; P_RadiusAttack: the distance on the larger axis, less the target's radius, 16 for the
; player and 20 for the things); so barrels set each other off. Not checked: line of sight.
; Then it is gone.
DEF BEXPT  EQU 6
DEF BOOMR  EQU 128

; The exploding barrel at wTB (THBANK mapped): its next frame when its timer runs out.
Barrel:
    call Fly.tick
    ret nc
    ld [hl], BEXPT
    FLD T_EXTRA
    ld b, [hl]
    FLD T_SPR
    inc [hl]
    ld a, [hl]
    sub b                       ; the frame now, 1 (B) to 5 (gone)
    cp 2
    jr z, .sound
    cp 3
    jr z, Explode
    cp 5
    ret c
    FLD T_STATE                 ; gone
    ld [hl], TS_DEAD
    call ThingId
    ld l, a
    ld h, HIGH(wThGone)
    ld [hl], 1
    ld hl, wActN
    dec [hl]
    ret
.sound:
    ld a, SFX_BOOM
    jp Sfx

; The barrel at wTB hurts the player and the things near it.
Explode:
    call PlayerXY
    FLD 0
    ld de, wFlyP
    call Far16
    sub 16
    jr nc, .p
    xor a
.p: cp BOOMR
    jr nc, .things
    cpl
    add BOOMR + 1               ; 128 - d
    ld e, a
    call PlayerHurt
.things:
    ld c, 0
.t: ld a, c
    call ThingRec
    ld a, THBANK
    ldh [rSVBK], a
    ld a, l
    or T_HP
    ld l, a
    ld a, [hl]
    and a
    jr z, .next                 ; not a monster or barrel, or dead
    ld a, l
    and $F0
    ld l, a
    ld a, [wTB]
    ld e, a
    ld a, [wTB + 1]
    ld d, a
    call Far16
    sub 20
    jr nc, .q
    xor a
.q: cp BOOMR
    jr nc, .next
    cpl
    add BOOMR + 1
    ld b, a
    ld a, c
    push bc
    call DamageN
    pop bc
.next:
    inc c
    ld a, c
    cp NTHINGS
    jr nz, .t
    ld a, THBANK
    ldh [rSVBK], a
    ret

; A = min(255, max(|[DE] - [HL]|, |[DE + 2] - [HL + 2]|)), signed 16-bit pairs. Keeps BC.
Far16:
    push bc
    call .one
    ld b, a
    call .one
    cp b
    jr nc, .o
    ld a, b
.o: pop bc
    ret
.one:                           ; A = min(255, |[DE] - [HL]|); DE, HL += 2. Uses C.
    ld a, [de]
    sub [hl]
    ld c, a
    inc de
    inc hl
    ld a, [de]
    sbc [hl]
    inc de
    inc hl
    bit 7, a
    jr z, .pos
    inc a
    jr nz, .big
    xor a
    sub c
    ret nz
    jr .big
.pos:
    and a
    jr nz, .big
    ld a, c
    ret
.big:
    ld a, 255
    ret

; Fire at the player, or at wTgtOn: zombiemen 1 bullet, shotgun guys 3 pellets (the ones with pain chance
; 170), each 3-15 points; imps claw or throw a fireball (ImpAttack, combatfar.asm: Think's
; CellLight has mapped ASSETBANK). DOOM spreads a monster's bullets by up to 22.5 degrees,
; so the chance of a hit about halves each time the distance doubles (HitTab).
AttackFar:
    ld a, SFX_MSHOT
    call Sfx
    FLD T_LIGHT                 ; DOOM's firing frames are full bright
    ld [hl], 31
    FLD T_EXTRA                 ; ... and face the player: one sprite, extra + 2
    ld a, [hl]
    add 2
    ld b, a
    FLD T_SPR
    ld [hl], b
    FLD T_STATE
    ld [hl], TS_FIRE
    inc l
    ld [hl], FIRET
    FLD T_OWN
    ld a, [hl]
    cp SPR_TROO
    jp z, ImpAttack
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

; The player takes E points, or the monster target of the one thinking (wTgtOn).
PlayerHurt:
    ld a, [wTgtOn]
    and a
    jr nz, HurtTgt
    ld a, [wGod]
    and a
    jr nz, PlayerHurtArmour.flash
PlayerHurtArmour:               ; (no god check) armour takes its share first, as in DOOM's
    ld a, [wArmT]               ; P_DamageMobj: green 1/3 and blue 1/2 of the damage, floored,
    and a                       ; while points are left
    jr z, .health
    ld c, 0
    dec a
    ld a, e
    jr nz, .half
.third:                         ; C = E / 3
    sub 3
    jr c, .saved
    inc c
    jr .third
.half:
    srl a
    ld c, a
.saved:
    ld a, [wArmor]
    sub c
    jr z, .gone
    jr nc, .keep
.gone:
    ld a, [wArmor]              ; not more than that: it all goes, and the class with it
    ld c, a
    xor a
    ld [wArmT], a
.keep:
    ld [wArmor], a
    ld a, e
    sub c
    ld e, a
.health:
    ld a, [wHealth]
    sub e
    jr nc, .h
    xor a
.h: ld [wHealth], a
.flash:
    ld a, SFX_HURT
    call Sfx
    ld a, 10
    ld [wRed], a
    ld a, 1
    ld [wThChg], a              ; show the health even at rest
    ret
HurtTgt:
    dec a
    ld c, a
    push bc
    ld b, e
    call DamageN
    ld a, THBANK
    ldh [rSVBK], a
    call ThingId                ; the attacker, at wTB
    pop bc
    ld b, a
    ; fall through

; C = a thing just hurt by the monster B (THBANK mapped): a monster (not a barrel) wakes and
; turns on B.
Provoke:
    ld a, c
    call ThingRec
    ld a, l
    or T_PAIN
    ld l, a
    ld a, [hl]
    and a
    ret z
    ld a, l
    and $F0
    ld l, a
    call Wake
    ld l, c
    ld h, HIGH(wTgt)
    ld a, b
    inc a
    ld [hl], a
    ret

HitTab:                         ; 256ths, by half octave of distance from 32 units
    db 230, 230, 217, 175, 140, 105, 75, 52, 37, 26, 18, 13, 9

BulletTab:                      ; (rand % 5 + 1) * 3, near enough
    db 3, 6, 9, 12, 15, 6, 9, 12

