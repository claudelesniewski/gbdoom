; In the assets bank (ASSETBANK), included at the end of game.asm. Uses only ROM0
; routines that do not change the ROM bank.

; The shot (wShot 1 the pistol, 2 the shotgun). The pistol's bullet tests the 4 columns at
; the centre of the screen. The shotgun fires 7 pellets, as DOOM's A_FireShotgun, each 2
; columns wide, spread -5..5 columns (about 5.6 degrees, DOOM's spread) with more near the
; centre; each does a pistol bullet's damage.
Hitscan:
    ld a, [wShot]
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
    cp NTHINGS - FIRSTDROP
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
    ld a, 1
    ld [wThChg], a
    ret
.none:
    pop hl
    ret

DmgTab:
    db 5, 10, 15, 10

; From Combat each frame: something picked up (Pickups): its sound and effect; then the floor.
CombatFar:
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
