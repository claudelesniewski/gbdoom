; ---------------------------------------------------------------- the weapon: OAM sprites
; The pistol is drawn with 8x16 objects (tools/gbgame/mkweapon.py) over the view, under the
; HUD (the HUD's tiles have the BG-priority attribute). The VBlank handler copies the OAM
; shadow WOAM (WRAMX bank WBANK) with OAM DMA, then steps the weapon and writes the shadow for
; the next VBlank (WeaponStep).
;
; Firing follows DOOM's pistol states at 35 Hz, in VBlanks: A 7, B 10 (the flash starts, for
; 12), C 7, B 8, then fire again if A is still held. A held with Left or Right is a strafe and
; does not fire. While ready the weapon bobs as in DOOM's A_WeaponReady: x = amp cos(p),
; y = amp |sin(p)|, one sideways cycle in 64 tics (110 VBlanks), amp up to 8 pixels while
; walking. The bob is frozen while firing.

DEF WAMPMAX  EQU 128            ; 8 pixels, in 1/16
DEF WAMPUP   EQU 12             ; per two VBlanks (the bob moves on even VBlanks only)
DEF WAMPDN   EQU 20
DEF WPHSTEP  EQU 1194           ; 2 * 256 * 256 / 109.7

; In the VBlank handler, after the pad is read: B = pad bits. Steps the weapon and writes the
; shadow. Uses AF, BC, DE, HL.
WeaponStep:
    ld a, [wWFl]
    and a
    jr z, .nofl
    dec a
    ld [wWFl], a
    jr nz, .nofl
    inc a                       ; the flash ends: redraw
    ld [wWDty], a
.nofl:
    ld a, [wWSt]
    and a
    jr z, .ready
    ld hl, wWTm
    dec [hl]
    jp nz, .draw
    inc a
    cp 5
    jr c, .enter
    xor a
    ld [wWSt], a
.ready:
    ld a, b                     ; A held, neither Left nor Right: fire, if a bullet is left
    and %00110001
    cp 1
    jr nz, .bob
    ld a, [wAmmo]
    and a
    jr z, .bob
    ld a, 1
.enter:
    ld [wWSt], a
    ld hl, wWDty
    ld [hl], 1
    ld e, a
    ld d, 0
    ld hl, WDur
    add hl, de
    ld a, [hl]
    ld [wWTm], a
    ld a, e
    cp 2
    jr nz, .draw
    ld a, 12
    ld [wWFl], a
    ld [wShot], a               ; (nonzero) the bullet: Hitscan in the main loop
    xor a                       ; SFX_PISTOL
    call Sfx
    jr .draw
.bob:
    ld a, [wVbl]                ; every other VBlank: under a pixel a step either way
    rrca
    jr c, .draw
    ld a, b                     ; walking: Up or Down, or A with Left or Right
    and %11000000
    jr nz, .moving
    ld a, b
    and 1
    jr z, .still
    ld a, b
    and %00110000
    jr z, .still
.moving:
    ld a, [wWAmp]
    add WAMPUP
    cp WAMPMAX
    jr c, .amp
    ld a, WAMPMAX
    jr .amp
.still:
    ld a, [wWAmp]
    sub WAMPDN
    jr nc, .amp
    xor a
.amp:
    ld [wWAmp], a
    ld a, [wWPh]
    add LOW(WPHSTEP)
    ld [wWPh], a
    ld a, [wWPh + 1]
    adc HIGH(WPHSTEP)
    ld [wWPh + 1], a
    ld c, a
    ld a, [wWAmp]
    and a
    jr z, .zero
    ld a, c
    add 64                      ; x = amp * cos(p)
    call .sin
    ld hl, wWBx
    call .set
    ld a, c                     ; y = amp * sin(p mod pi)
    and 127
    call .sin
    jr .sety
.zero:
    ld hl, wWBx
    call .set
    xor a
.sety:
    ld hl, wWBy
    call .set
.draw:
    ld a, [wWDty]               ; only when something moved or changed
    and a
    ret z
    xor a
    ld [wWDty], a
    inc a
    ld [wWDma], a
                                ; (the raster runs with SP in a WRAMX buffer: no pushes
    ldh a, [rSVBK]              ; across the bank switch)
    ld [wWSv], a
    ld a, WBANK
    ldh [rSVBK], a
    ld de, WOAM
    ld a, [wWFl]
    and a
    jr z, .gun
    ld hl, WFRAME_F
    call .objs                  ; (calls push and pop in bank WBANK: SP stays above the shadow)
.gun:
    ld a, [wWSt]
    add a
    add LOW(WFrm)
    ld l, a
    adc HIGH(WFrm)
    sub l
    ld h, a
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    call .objs
    ld a, [wWEnd]               ; hide the objects left over from the last frame
    ld b, a
    ld a, e
    ld [wWEnd], a
    ld h, d
    ld l, e
.hide:
    ld a, l
    cp b
    jr nc, .done
    ld [hl], 0
    ld a, l
    add 4
    ld l, a
    jr .hide
.done:
    ld a, [wWSv]
    ldh [rSVBK], a
    ret

.objs:                          ; HL = frame: (y, x, tile, attributes) to [DE] until y = 0
    ld a, [wWBy]
    ld b, a
    ld a, [wWBx]
    ld c, a
.o: ld a, [hl+]
    and a
    ret z
    add b
    ld [de], a
    inc e
    ld a, [hl+]
    add c
    ld [de], a
    inc e
    ld a, [hl+]
    ld [de], a
    inc e
    ld a, [hl+]
    ld [de], a
    inc e
    jr .o

.set:                           ; [HL] = A, and redraw if it changed
    cp [hl]
    ret z
    ld [hl], a
    ld a, 1
    ld [wWDty], a
    ret

.sin:                           ; A = phase index (0..255): round(amp * sin) in pixels, signed
    ld l, a
    ld h, 0
    add hl, hl
    ld de, SinTab
    add hl, de
    ld a, [hl+]
    ld h, [hl]
    ld l, a                     ; HL = 256 sin, -256..256
    ld a, h
    rla                         ; carry: negative
    push af
    jr nc, .sp
    xor a
    sub l
    ld l, a
    sbc a
    sub h
    ld h, a
.sp:
    srl h                       ; L = |sin| * 128, 0..128
    rr l
    ld a, [wWAmp]
    ld e, a
    ld d, 0
    ld a, l
    ld hl, 0
    ld b, 8
.ml:
    add hl, hl
    add a
    jr nc, .mn
    add hl, de
.mn:
    dec b
    jr nz, .ml
    ld a, h                     ; (product + 1024) >> 11
    add 4
    rrca
    rrca
    rrca
    and $1F
    ld b, a
    pop af
    ld a, b
    ret nc
    cpl
    inc a
    ret

WDur:                           ; VBlanks per state
    db 0, 7, 10, 7, 8
WFrm:                           ; frame per state
    dw WFRAME_A, WFRAME_A, WFRAME_B, WFRAME_C, WFRAME_B

INCLUDE "weapon.inc"
