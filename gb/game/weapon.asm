; ---------------------------------------------------------------- the weapon: OAM sprites
; The pistol and the shotgun are drawn with 8x16 objects (tools/gbgame/mkweapon.py) over the
; view, under the HUD (the HUD's tiles have the BG-priority attribute). The VBlank handler
; copies the OAM shadow WOAM (WRAMX bank WBANK) with OAM DMA, then steps the weapon and writes
; the shadow for the next VBlank (WeaponStep). The frames and state tables live in WBANK too,
; at WDATA (WeaponInit copies WeaponData there), so WeaponStep runs with WBANK mapped. (In the
; game, interrupts that come during the raster push onto cartridge RAM, never WRAMX.)
;
; Firing follows DOOM's weapon states at 35 Hz, in VBlanks (WDurP, WDurS); the shot leaves at
; the start of state 2, with a muzzle flash of 12 VBlanks (the shotgun's two flash frames 7 and
; 5). Then fire again if A is still held. A held with Left or Right is a strafe and does not
; fire. A weapon fires only with ammunition left (wAmmo, wShells); the shotgun with none left
; is swapped for the pistol. Switching (Select, or picking up the shotgun: wWReq) lowers the
; weapon 2 pixels a VBlank, as DOOM's A_Lower (6 units a tic), and raises the other.
; While ready the weapon bobs as in DOOM's A_WeaponReady: x = amp cos(p),
; y = amp |sin(p)|, one sideways cycle in 64 tics (110 VBlanks), amp up to 8 pixels while
; walking. The bob is frozen while firing.

DEF WAMPMAX  EQU 128            ; 8 pixels, in 1/16
DEF WAMPUP   EQU 12             ; per two VBlanks (the bob moves on even VBlanks only)
DEF WAMPDN   EQU 20
DEF WPHSTEP  EQU 1194           ; 2 * 256 * 256 / 109.7
DEF WDATA    EQU $D100          ; (WBANK) WeaponData
DEF WLOWER   EQU 56             ; pixels down for a switch (DOOM: 96 of 168 rows)
DEF WLSTEP   EQU 2
DEF WD_DUR   EQU 0              ; per weapon at WDATA, 8 bytes: durations, frames, flashes
DEF WD_FRM   EQU 2
DEF WD_FL1   EQU 4              ; flash while more than 5 VBlanks of it are left
DEF WD_FL2   EQU 6

; In the VBlank handler, after the pad is read: B = pad bits. Steps the weapon and writes the
; shadow. Uses AF, BC, DE, HL.
WeaponStep:
    ldh a, [rSVBK]
    ld [wWSv], a
    ld a, WBANK
    ldh [rSVBK], a
    ld a, [wWFl]
    and a
    jr z, .nofl
    dec a
    ld [wWFl], a
    cp 5
    jr z, .fldty                ; the second flash frame
    and a
    jr nz, .nofl
.fldty:
    ld a, 1                     ; the flash changes or ends: redraw
    ld [wWDty], a
.nofl:
    ld a, [wWSw]                ; switching: 1 lowering, 2 raising
    and a
    jr z, .noswitch
    dec a
    ld a, [wWLo]
    jr nz, .raise
    add WLSTEP
    cp WLOWER
    jr c, .lo
    ld a, [wWNext]              ; at the bottom: the other weapon comes up
    ld [wWeap], a
    ld a, 2
    ld [wWSw], a
    ld a, WLOWER
    jr .lo
.raise:
    sub WLSTEP
    jr z, .up
    jr nc, .lo
.up:
    xor a
    ld [wWSw], a
.lo:
    ld [wWLo], a
    ld a, 1
    ld [wWDty], a
    jp .bob
.noswitch:
    ld a, [wWSt]
    and a
    jr z, .ready
    ld hl, wWTm
    dec [hl]
    jp nz, .draw
    inc a
    jr .enter
.ready:
    ld a, [wWReq]               ; a switch asked for: 1 the other weapon, 2 the shotgun
    and a
    jr z, .noreq
    ld c, a
    xor a
    ld [wWReq], a
    ld a, [wHave]
    and a
    jr z, .noreq                ; only the pistol
    ld a, [wWeap]
    xor 1
    dec c
    jr z, .sw
    ld a, 1
.sw:
    ld hl, wWeap
    cp [hl]
    jr z, .noreq
    and a
    jr z, .swto
    ld a, [wShells]             ; not the shotgun with no shells
    and a
    jr z, .noreq
    ld a, 1
.swto:
    ld [wWNext], a
    ld a, 1
    ld [wWSw], a
    jp .bob
.noreq:
    ld a, [wWeap]               ; the shotgun with no shells: the pistol
    and a
    ld a, [wAmmo]
    jr z, .am
    ld a, [wShells]
    and a
    jr z, .swto                 ; (A = 0: the pistol)
.am:
    ld c, a
    ld a, b                     ; A held, neither Left nor Right: fire, if ammunition is left
    and %00110001
    cp 1
    jr nz, .bob
    ld a, c
    and a
    jr z, .bob
    ld a, 1
.enter:
    ld [wWSt], a
    ld hl, wWDty
    ld [hl], 1
    ld e, a
    ld d, 0
    ld a, WD_DUR
    call .desc
    add hl, de
    ld a, [hl]
    and a
    jr nz, .time
    ld [wWSt], a                ; the last state: ready, and fire again if A is held
    jr .ready
.time:
    ld [wWTm], a
    ld a, e
    cp 2
    jr nz, .draw
    ld a, 12
    ld [wWFl], a
    ld a, [wWeap]
    inc a
    ld [wShot], a               ; 1 pistol, 2 shotgun: the shot, for Hitscan in the main loop
    dec a                       ; SFX_PISTOL or SFX_SHOTGUN
    jr z, .snd
    ld a, SFX_SHOTGUN
.snd:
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
    jr z, .done
    xor a
    ld [wWDty], a
    inc a
    ld [wWDma], a
    ld de, WOAM
    ld a, [wWFl]
    and a
    jr z, .gun
    cp 6
    ld a, WD_FL1
    jr nc, .fl
    ld a, WD_FL2
.fl:
    call .desc
    call .objs
.gun:
    ld a, WD_FRM
    call .desc
    ld a, [wWSt]
    add a
    add l
    ld l, a
    adc h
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

.desc:                          ; HL = the word at WDATA + 8 * wWeap + A. Keeps DE.
    ld l, a
    ld a, [wWeap]
    add a
    add a
    add a
    add l
    add LOW(WDATA)
    ld l, a
    ld h, HIGH(WDATA)
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    ret

.objs:                          ; HL = frame: (y, x, tile, attributes) to [DE] until y = 0
    ld a, [wWLo]
    ld b, a
    ld a, [wWBy]
    add b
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
