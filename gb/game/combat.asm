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
DEF T_EXTRA   EQU 11            ; its hit sprite; then the corpse, then the firing frame
DEF T_PAIN    EQU 12            ; pain chance, 256ths
DEF T_STATE   EQU 13            ; TS_*
DEF T_TIMER   EQU 14            ; ticks (32 Hz) left in the state
DEF T_OWN     EQU 15            ; its own sprite
DEF TS_IDLE   EQU 0             ; asleep
DEF TS_AWAKE  EQU $80           ; bit 7: awake, facing the player and shooting
DEF TS_PAIN   EQU $81           ; (pain wakes)
DEF TS_FIRE   EQU $82           ; firing: full bright, standing
DEF TS_DYING  EQU 2
DEF TS_DEAD   EQU 3
DEF TS_FLY    EQU 4             ; a fireball in flight (bit 2: Think hands it to Fly)
DEF TS_BOOM   EQU 5             ; ... bursting
DEF TS_BARREL EQU 6             ; a barrel exploding (combatfar.asm, Barrel)
DEF PAINT     EQU 5             ; DOOM's 6 tics of pain
DEF DYINGT    EQU 18            ; and 20 tics of falling, shown as the hit frame
DEF FIRET     EQU 8             ; ticks of the firing flash (DOOM: 8 tics)
DEF T_LIGHT   EQU 7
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
    ld a, ASSETBANK
    ld [rROMB0], a
    call CombatFar              ; pickups' effects, damaging floors (combatfar.asm)
    ld a, [wShot]
    and a
    jr z, .noshot
    ld hl, wAmmo                ; the shot's bullet or shell (WeaponStep fires only with one left)
    dec a
    jr z, .bul
    ld l, LOW(wShells)
    dec a
    jr nz, .spent               ; the fist
.bul:
    ld a, [hl]
    and a
    jr z, .spent
    dec [hl]
.spent:
    call Shoot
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

; Every thing that thinks (wActN of them, ids in wActL): Think, the last first, so a thing
; that stops thinking (ActDel moves the last entry into its place) and one that starts
; (ActAdd appends it, to think from the next pass) leave the rest in order.
DEF wActL   EQU $DD00           ; (THBANK) ids of the things that think: awake, in pain, firing,
                                ; dying, fireballs and bursting barrels
ThingThink:
    ld a, THBANK
    ldh [rSVBK], a
    ld a, [wActN]
    ld c, a
.t: dec c
    ld l, c
    ld h, HIGH(wActL)
    ld a, [hl]
    call ThingRec
    push bc
    call Think                  ; (keeps HL)
    pop bc
    ld a, c
    and a
    jr nz, .t
    inc a
    ldh [rSVBK], a
    ret

; A = id of a thing that starts to think (THBANK mapped): append it to wActL. Keeps BC, DE, HL.
ActAdd:
    push hl
    push af
    ld hl, wActN
    ld a, [hl]
    inc [hl]
    ld l, a
    ld h, HIGH(wActL)
    pop af
    ld [hl], a
    pop hl
    ret

; HL in the record of a thing that starts to think (THBANK mapped). Keeps BC, DE, HL.
ActAddHL:
    push hl
    ld a, l
    swap a
    and $0F
    ld l, a
    ld a, h
    sub HIGH(wThings)
    swap a
    or l
    pop hl
    jr ActAdd

; The thing at wTB stops thinking (THBANK mapped): the last entry of wActL takes its place.
; Keeps BC, DE.
ActDel:
    call ThingId
    push bc
    ld b, a
    ld hl, wActN
    dec [hl]
    ld c, [hl]                  ; the last entry's index
    ld hl, wActL
.f: ld a, [hl+]
    cp b
    jr nz, .f
    dec l
    ld b, l
    ld l, c
    ld a, [hl]
    ld l, b
    ld [hl], a
    pop bc
    ret

; HL = record of a monster that is awake, in pain or dying (THBANK mapped). Keeps HL.
Think:
    ld a, l
    ld [wTB], a
    ld a, h
    ld [wTB + 1], a
    call TgtOn
    FLD T_STATE
    ld a, [hl]
    ld [wTSt], a
    bit 2, a                    ; TS_FLY, TS_BOOM: a fireball (combatfar.asm)
    jp nz, .fly
    bit 7, a
    call nz, FaceSome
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
    jp .done
.exp:
    ld a, 1
    ld [wThChg], a
    call CellLight              ; (the end of a firing flash)
    ld a, [wTSt]
    cp TS_DYING
    jr z, .dead
    cp TS_PAIN
    jr z, .painend
    cp TS_FIRE
    jr z, .fireend
    call Cooldown               ; awake: shoot if it can see the player
    call Seen
    call c, Attack
    jr .done
.fireend:
    FLD T_STATE
    ld [hl], TS_AWAKE
    jr .own
.painend:
    FLD T_STATE
    ld [hl], TS_AWAKE
.own:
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
    call ActDel
    jr .done
.fly:
    ld a, ASSETBANK
    ld [rROMB0], a
    call Fly
.done:
    call TgtOff
TBRec:
    ld a, [wTB]
    ld l, a
    ld a, [wTB + 1]
    ld h, a
    ret

; Monsters fight back (infighting): wTgt holds each monster's target, the id + 1 of the
; monster that last hurt it (Provoke, combatfar.asm), or 0 for the player. While it thinks,
; a monster with a live target sees that target in the player's place: hPX, hPY hold the
; target's x, y, so it turns, walks and aims there, and PlayerHurt hurts the target.
DEF wTgt    EQU $DC00           ; (THBANK) per thing: its target's id + 1, 0 the player
DEF wTgtOn  EQU $B08F           ; Think: the target's id + 1 while hPX, hPY are its x, y
DEF wTgtSv  EQU $B09C           ; ... the player's x, y meanwhile

; The thing at wTB (THBANK mapped): swap in its target, if it has one still alive. HL = wTB.
TgtOn:
    call ThingId
    ld l, a
    ld h, HIGH(wTgt)
    ld a, [hl]
    and a
    jr z, TBRec
    ld d, h
    ld e, l
    dec a
    call ThingRec
    ld a, l
    or T_HP
    ld l, a
    ld a, [hl]
    and a
    jr z, .lost                 ; dead: back to the player
    ld a, [de]
    ld [wTgtOn], a
    ld a, l
    and $F0
    ld l, a
    ld de, wTgtSv
    ld bc, 4 * 256 + LOW(hPX)
.sw:ldh a, [c]
    ld [de], a
    inc de
    ld a, [hl+]
    ldh [c], a
    inc c
    dec b
    jr nz, .sw
    jr TBRec
.lost:
    ld [de], a
    jr TBRec

; Put the player's x, y back after TgtOn.
TgtOff:
    ld hl, wTgtOn
    ld a, [hl]
    and a
    ret z
    ld [hl], 0
    ld de, wTgtSv
    ld bc, 4 * 256 + LOW(hPX)
.r: ld a, [de]
    inc de
    ldh [c], a
    inc c
    dec b
    jr nz, .r
    ret

; The thing at wTB (THBANK mapped) takes its cell's light again.
CellLight:
    ld a, ASSETBANK
    ld [rROMB0], a
    FLD T_CELL
    ld l, [hl]
    ld h, 0
    add hl, hl
    add hl, hl
    ld de, CellInfo + 2
    add hl, de
    ld b, [hl]
    FLD T_LIGHT
    ld [hl], b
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

; Face on every other Think of this monster; in between, keep the facing and take the log
; distance it found (wFaceD). Halves the VertexAngle calls. Leaves hVLdist + 1; keeps HL.
DEF wFaceD  EQU $DB00           ; (THBANK) per thing: hVLdist + 1 at its last Face (0: none yet)
DEF wFaceSk EQU $DB80           ; ... nonzero: the next Think skips Face
FaceSome:
    call ThingId
    ld e, a
    ld d, HIGH(wFaceD)
    set 7, e
    ld a, [de]
    xor 1
    ld [de], a
    res 7, e
    jr z, .face                 ; it was set: face now
    ld a, [de]
    and a
    jr z, .face                 ; never faced
    ldh [hVLdist + 1], a
    ret
.face:
    push de
    call Face
    pop de
    ldh a, [hVLdist + 1]
    and a
    jr nz, .s
    inc a                       ; (0 means none yet)
.s: ld [de], a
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

; Carry if the thing at wTB was visible in the last render, or has a monster target.
Seen:
    ld a, [wTgtOn]
    and a
    scf
    ret nz
    call ThingId
    ld l, a
    ld h, HIGH(wThSlot)
    ld a, [hl]
    cp NVIS
    ret

; The monster at wTB fires (AttackFar, combatfar.asm).
Attack:
    ld a, ASSETBANK
    ld [rROMB0], a
    jp AttackFar

; What the pickups give (combatfar.asm, PickEffect) and when they are taken (things.asm,
; Pickups: only while the variable is below the last byte), as DOOM's P_TouchSpecialThing:
; sprite, variable (low byte, in $B0xx), points, most, armour class ($81: green if none; $40:
; the shotgun, which is always taken while the player does not have it), need.
; Sprites not listed are taken and do nothing.
DEF PICKLEN EQU 6
PickTab:
    db SPR_BON1, LOW(wHealth), 1, 200, 0, 255
    db SPR_STIM, LOW(wHealth), 10, 100, 0, 100
    db SPR_MEDI, LOW(wHealth), 25, 100, 0, 100
    db SPR_BON2, LOW(wArmor), 1, 200, $81, 255
    db SPR_ARM1, LOW(wArmor), 100, 100, 1, 100
    db SPR_ARM2, LOW(wArmor), 200, 200, 2, 200
    db SPR_CLIP, LOW(wAmmo), 10, 200, 0, 200
    db SPR_AMMO, LOW(wAmmo), 50, 200, 0, 200
    db SPR_SHOT, LOW(wShells), 8, 50, $40, 50
    db SPR_SHEL, LOW(wShells), 4, 50, 0, 50
    db SPR_SBOX, LOW(wShells), 20, 50, 0, 50
    db $FF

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
    inc l
    inc l
    ld a, [hl]                  ; T_PAIN 0: a barrel, which does not wake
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
    call ActAddHL
    push bc
    ld a, SFX_SIGHT
    call Sfx
    pop bc
    ret

; The shot (Hitscan and Damage are in the assets bank, combatfar.asm).
Shoot:
    ld a, ASSETBANK
    ld [rROMB0], a
    jp Hitscan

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
DEF wSTXH     EQU $B1FF         ; Solid: high byte of wNX + SOLIDR (the low byte stays in C)
DEF wMvDir    EQU $B1E9         ; the direction of the step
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

; C = id of the thing at wTB (THBANK mapped): make it a mover, in its cell's chain and
; those of the cells it reaches (Relist).
AddMover:
    ld a, [wNMov]
    push af
    add LOW(wMovers)
    ld e, a
    ld d, HIGH(wMovers)
    ld a, c
    ld [de], a
    ld hl, wNMov
    inc [hl]
    FLD T_CELL
    ld e, [hl]
    call Link
    pop af
    ; fall through

; A = mover index (THBANK mapped): Relist, in COLBANK (relist.asm). A mover inside its cell's
; relist box (mkmap.py, relbox.bin) reaches no other cell: Relist only unlinks it (wRlIn).
DEF wRlIn   EQU $DC80           ; (THBANK) nonzero: Relist's mover is inside its relist box
CallRelist:
    push af
    add LOW(wMovers)
    ld l, a
    ld h, HIGH(wMovers)
    ld a, [hl]
    call ThingRec
    ld a, [hl+]                 ; BC = x, DE = y
    ld c, a
    ld a, [hl+]
    ld b, a
    ld a, [hl+]
    ld e, a
    ld a, [hl]
    ld d, a
    ld a, l
    and $F0
    or T_CELL
    ld l, a
    ld l, [hl]
    ld a, BOXBANK
    ld [rROMB0], a
    ld h, HIGH(RelBox)          ; as TryAt's box test
    ld a, c
    sub [hl]
    inc h
    ld a, b
    sbc [hl]
    add a
    jr c, .out
    inc h
    ld a, e
    sub [hl]
    inc h
    ld a, d
    sbc [hl]
    add a
    jr c, .out
    inc h
    ld a, [hl]
    sub c
    inc h
    ld a, [hl]
    sbc b
    add a
    jr c, .out
    inc h
    ld a, [hl]
    sub e
    inc h
    ld a, [hl]
    sbc d
    add a
    ld a, 1
    jr nc, .set
.out:
    xor a
.set:
    ld [wRlIn], a
    ld a, COLBANK
    ld [rROMB0], a
    pop af
    jp Relist

; A = mover index (THBANK mapped), from ASSETBANK code: Relist, then back to ASSETBANK.
RelistAsset:
    call CallRelist
    ld a, ASSETBANK
    ld [rROMB0], a
    ret

; C = a dropped item (THBANK mapped), from ASSETBANK code: DropRelist, then back.
DropRelistAsset:
    ld a, COLBANK
    ld [rROMB0], a
    ld a, c
    call DropRelist
    ld a, ASSETBANK
    ld [rROMB0], a
    ret

; C = node, E = cell (THBANK mapped): push it onto the cell's chain.
Link:
    ld d, HIGH(wMovHead)
    ld a, [de]
    ld l, c
    ld h, HIGH(wMovNext)
    ld [hl], a
    ld a, c
    ld [de], a
    ret

; C = node, E = cell (THBANK mapped): take it out of the cell's chain, where it is.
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
    FLD T_FACE
    ld a, [hl]
    ld [wMvDir], a
    FLD 0                       ; wMvOX/OY = x, y
    ld de, wMvOX
    ld b, 4
.cp:ld a, [hl+]
    ld [de], a
    inc de
    dec b
    jr nz, .cp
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
    ld a, [wMvDir]
    call .aim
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
    jr nc, .go
    call Rand                   ; stuck: a step to the left or right, at random
    and $80
    add 64
    ld hl, wMvDir
    add [hl]
    call .aim
    ld hl, wMvX
    ld de, wMvY
    call TryAtM
.go:
    push af
    ld a, [wBump]               ; a shut door in the way opens, as for the player,
    cp SECRETDOOR               ; but not the secret door (as in DOOM)
    call nz, BumpDoor
    pop af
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
    jr z, .relist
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
    call ThingFloor             ; its new cell's floor and light (movers.asm)
.relist:                        ; and the chains of the cells it reaches
    ld a, [wMvRR]
    jp CallRelist
.aim:                           ; A = direction: wMvX/Y = wMvOX/OY + wDist that way (rounded)
    ld hl, wDx
    ld b, 4
    ld c, a
    xor a
.z: ld [hl+], a
    dec b
    jr nz, .z
    ld a, c
    call AddMove
    ld hl, wDx
    ld de, wMvOX
    ld bc, wMvX
    call .add
    ld hl, wDy
    ld de, wMvOY
    ld bc, wMvY
    ; fall through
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
    ld a, [wNX]
    add SOLIDR
    ld c, a                     ; C = low byte of wNX + SOLIDR
    ld a, [wNX + 1]
    adc 0
    ld [wSTXH], a
    ld de, wMovers
.m: ld a, [de]                  ; quick test first: |x - thing's x| < SOLIDR,
    inc e                       ; as wNX + SOLIDR - x in [0, 2 * SOLIDR)
    swap a                      ; HL = wThings + 16 * id
    ld l, a
    and $0F
    add HIGH(wThings)
    ld h, a
    ld a, l
    and $F0
    ld l, a
    ld a, c                     ; the low byte first: most movers fail there
    sub [hl]
    inc l                       ; (keeps the borrow)
    jr c, .mbr
    cp 2 * SOLIDR
    jr nc, .mn
    ld a, [wSTXH]
    cp [hl]
    jr nz, .mn
    jr .mhit
.mbr:
    cp 2 * SOLIDR
    jr nc, .mn
    ld a, [wSTXH]
    dec a
    cp [hl]
    jr nz, .mn
.mhit:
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

; ---------------------------------------------------------------- sound
; One-shot effects on the APU: each sets one channel's 5 registers. Channels 1 (sweep) and 2
; are tones, 4 noise; a new sound on a channel cuts the last one.
DEF SFX_PISTOL EQU 0
DEF SFX_MSHOT  EQU 1
DEF SFX_PAIN   EQU 2
DEF SFX_DIE    EQU 3
DEF SFX_HURT   EQU 4
DEF SFX_ITEM   EQU 5
DEF SFX_DOOR   EQU 6
DEF SFX_SIGHT  EQU 7
DEF SFX_SHOTGUN EQU 8
DEF SFX_BOOM   EQU 9
DEF SFX_PUNCH  EQU 10
DEF SECRETDOOR EQU 2           ; wBump of the secret door: slot 1, sector 68 (line 247 is marked secret)

; A = sound. Uses A, C, HL; no stack but the call (the VBlank handler calls it).
; wSfxId tells the music (music.asm) to hold its drums while a noise effect plays.
Sfx:
    ld [wSfxId], a
    ld l, a
    add a
    add l
    add a
    add LOW(SfxTab)
    ld l, a
    adc HIGH(SfxTab)
    sub l
    ld h, a
    ld a, [hl+]
    ld c, a
    ld a, [hl+]
    ldh [c], a
    inc c
    ld a, [hl+]
    ldh [c], a
    inc c
    ld a, [hl+]
    ldh [c], a
    inc c
    ld a, [hl+]
    ldh [c], a
    inc c
    ld a, [hl]
    ldh [c], a
    ret

SfxTab:                         ; first register ($FF00 + n), then 5 values
    db $1F, 0, 0, $F1, $44, $80         ; pistol: noise, sharp
    db $1F, 0, 0, $D3, $55, $80         ; a monster's shot: noise, lower and longer
    db $10, $2C, $80, $F2, $00, $87     ; pain: a falling tone (sweep)
    db $10, $3B, $80, $F4, $80, $86     ; death: lower and longer
    db $15, 0, $80, $C3, $00, $85       ; the player hurt: a low grunt
    db $15, 0, $80, $A1, $A0, $87       ; picked up: a high blip
    db $1F, 0, 0, $A5, $75, $80         ; a door: a slow low rumble
    db $15, 0, $A0, $C1, $80, $C6       ; a monster wakes: a short mid tone
    db $1F, 0, 0, $F3, $66, $80         ; the shotgun: noise, loud, lower and longer than the pistol
    db $1F, 0, 0, $F5, $71, $80         ; a fireball bursts: noise, low and slow
    db $1F, 0, 0, $F1, $67, $80         ; a punch lands: noise, a short low thud
