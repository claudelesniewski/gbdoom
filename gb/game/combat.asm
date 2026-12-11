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
DEF TS_IDLE   EQU 0
DEF TS_PAIN   EQU 1
DEF TS_DYING  EQU 2
DEF TS_DEAD   EQU 3
DEF PAINT     EQU 5             ; DOOM's 6 tics of pain
DEF DYINGT    EQU 18            ; and 20 tics of falling, shown as the hit frame

; In the main loop before RestCheck: the shot, then the monsters' timers.
Combat:
    ld a, [wShot]
    and a
    call nz, Hitscan
    ld a, [wActN]
    and a
    ret z
    ; fall through

; Count down the timers of monsters in pain or dying (wDoorDt ticks since the last frame).
ThingThink:
    ld a, [wDoorDt]
    and a
    ret z
    ld b, a
    ld a, THBANK
    ldh [rSVBK], a
    ld hl, wThings + T_STATE
    ld de, 16
    ld c, NTHINGS
.t: ld a, [hl]
    dec a
    cp TS_DYING                 ; pain or dying
    jr nc, .next
    inc l
    ld a, [hl]
    sub b
    jr z, .end
    jr c, .end
    ld [hl-], a
.next:
    add hl, de
    dec c
    jr nz, .t
    ld a, 1
    ldh [rSVBK], a
    ret
.end:
    dec l
    ld a, [hl]
    ld [wThChg], a              ; (nonzero) re-render
    push hl
    dec a
    jr nz, .dead
    ld [hl], a                  ; pain over: TS_IDLE, its own sprite
    ld a, l
    add T_OWN - T_STATE
    ld l, a
    ld a, [hl]
    jr .spr
.dead:
    ld [hl], TS_DEAD
    ld a, l
    add T_EXTRA - T_STATE
    ld l, a
    ld a, [hl]
    inc a                       ; the corpse
.spr:
    pop hl
    push hl
    push af
    ld a, l
    sub T_STATE - T_SPR
    ld l, a
    pop af
    ld [hl], a
    pop hl
    ld a, [wActN]
    dec a
    ld [wActN], a
    jr .next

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
