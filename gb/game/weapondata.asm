; The weapon's frames, state tables and step (weapon.asm).
; Copied to WDATA (WBANK) by WeaponInit: in the assets bank, included by game.asm. The code
; (WStep) runs there, so its absolute jumps and calls go through WJP and WCALL.
MACRO WPTR
    dw WDATA + \1 - WeaponData
ENDM
MACRO WCALL
    call WDATA + \1 - WeaponData
ENDM
MACRO WJP
    jp WDATA + \1 - WeaponData
ENDM
MACRO WJPNZ
    jp nz, WDATA + \1 - WeaponData
ENDM
WeaponData:                     ; per weapon: durations, frames, flash frames (WD_*)
    WPTR WDurP
    WPTR WFrmP
    WPTR WFRAME_PF
    WPTR WFRAME_PF
    WPTR WDurS
    WPTR WFrmS
    WPTR WFRAME_SF
    WPTR WFRAME_SG
    WPTR WDurF
    WPTR WFrmF
    WPTR WFRAME_NONE
    WPTR WFRAME_NONE
WDurP:                          ; VBlanks per state (DOOM's S_PISTOL1-4: 4, 6, 4, 5 tics), 0 ends
    db 0, 7, 10, 7, 8, 0
WDurS:                          ; S_SGUN1-9: 3, 7, 5, 5, 4, 5, 5, 3, 7 tics
    db 0, 5, 12, 9, 9, 7, 9, 9, 5, 12, 0
WDurF:                          ; S_PUNCH1-5: 4, 4 (A_Punch), 5, 4, 5 tics
    db 0, 7, 7, 9, 7, 8, 0
WFrmP:                          ; frame per state
    WPTR WFRAME_PA
    WPTR WFRAME_PA
    WPTR WFRAME_PB
    WPTR WFRAME_PC
    WPTR WFRAME_PB
WFrmS:                          ; (D, the last pump frame, is left out: C again)
    WPTR WFRAME_SA
    WPTR WFRAME_SA
    WPTR WFRAME_SA
    WPTR WFRAME_SB
    WPTR WFRAME_SC
    WPTR WFRAME_SC
    WPTR WFRAME_SC
    WPTR WFRAME_SB
    WPTR WFRAME_SA
    WPTR WFRAME_SA
WFrmF:                          ; ready A, then B C D C B
    WPTR WFRAME_FA
    WPTR WFRAME_FB
    WPTR WFRAME_FC
    WPTR WFRAME_FD
    WPTR WFRAME_FC
    WPTR WFRAME_FB
INCLUDE "weapon.inc"

; Called by WeaponStep (ROM0) with WBANK mapped and SP on the stack below WSTK: B = pad bits.
; Copies the last shadow to OAM, streams tiles, steps the weapon and writes the shadow for the
; next VBlank. Uses AF, BC, DE, HL.
WStep:
    ld a, [wWDma]               ; the shadow written last VBlank, if 2 lines of VBlank are left
    and a
    jr z, .nodma
    ldh a, [rLY]
    sub 144
    cp 8
    jr nc, .nodma
    xor a
    ld [wWDma], a
    call hOamDma
.nodma:
    WCALL .stream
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
    ld c, a
    ld a, [wWeap]               ; the shotgun or the fist waits for its tiles
    and a
    jr z, .rok
    dec a
    ld hl, wRgn
    cp [hl]
    ld a, c
    jr nz, .lo
.rok:
    ld a, c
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
    WJP .bob
.noswitch:
    ld a, [wWSt]
    and a
    jr z, .ready
    ld hl, wWTm
    dec [hl]
    WJPNZ .draw
    inc a
    jr .enter
.ready:
    ld a, [wWReq]               ; a switch asked for: 1 Select, 2 the shotgun, 3 the pistol
    and a
    jr z, .noreq
    ld c, a
    xor a
    ld [wWReq], a
    dec c
    jr nz, .give
    ld a, [wWeap]               ; Select: the next of pistol, shotgun, fist that can be used
    ld c, a
.cyc:
    inc c
    ld a, c
    cp 3
    jr c, .c3
    ld c, 0
.c3:
    ld a, [wWeap]
    cp c
    jr z, .noreq                ; none other
    ld a, c
    WCALL .usable
    jr z, .cyc
    ld a, c
    jr .swto
.give:                          ; C = 1 the shotgun, 2 the pistol
    ld a, 2
    sub c
    ld c, a
    WCALL .usable
    jr z, .noreq
    ld a, [wWeap]
    cp c
    jr z, .noreq
    ld a, c
    jr .swto
.noreq:
    ld a, [wWeap]               ; out of ammunition: the shotgun, else the pistol, else the
    WCALL .usable               ; fist (DOOM's P_CheckAmmo)
    jr nz, .fire
    ld a, 1
    WCALL .usable
    ld a, 1
    jr nz, .swto
    xor a
    WCALL .usable
    ld a, 0
    jr nz, .swto
    ld a, 2
.swto:                          ; lower the weapon, then raise weapon A
    ld [wWNext], a
    and a
    jr z, .swp
    dec a                       ; its tiles: 0 the shotgun's, 1 the fist's (StageTiles)
    ld [wWant], a
.swp:
    ld a, 1
    ld [wWSw], a
    jr .bob
.fire:
    ld a, b                     ; A held, neither Left nor Right: fire
    and %00110001
    cp 1
    jr nz, .bob
    ld a, 1
.enter:
    ld [wWSt], a
    ld hl, wWDty
    ld [hl], 1
    ld e, a
    ld d, 0
    ld a, WD_DUR
    WCALL .desc
    add hl, de
    ld a, [hl]
    and a
    jr nz, .time
    ld [wWSt], a                ; the last state: ready, and fire again if A is held
    WJP .ready
.time:
    ld [wWTm], a
    ld a, e
    cp 2
    WJPNZ .draw
    ld a, [wWeap]
    inc a
    ld [wShot], a               ; 1 pistol, 2 shotgun, 3 fist: for Hitscan in the main loop
    cp 3
    jr z, .draw                 ; the fist: no flash, and its sound only when it hits
    ld a, 12
    ld [wWFl], a
    ld a, [wShot]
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
    WCALL .sin
    ld hl, wWBx
    WCALL .set
    ld a, c                     ; y = amp * sin(p mod pi)
    and 127
    WCALL .sin
    jr .sety
.zero:
    ld hl, wWBx
    WCALL .set
    xor a
.sety:
    ld hl, wWBy
    WCALL .set
.draw:
    ld a, [wWDty]               ; only when something moved or changed
    and a
    ret z
    xor a
    ld [wWDty], a
    inc a
    ld [wWDma], a
    ld de, WOAM
    ld a, [wWeap]               ; the shotgun or the fist without its tiles: nothing
    and a
    jr z, .vis
    dec a
    ld hl, wRgn
    cp [hl]
    jr nz, .hid
.vis:
    ld a, [wWFl]
    and a
    jr z, .gun
    cp 6
    ld a, WD_FL1
    jr nc, .fl
    ld a, WD_FL2
.fl:
    WCALL .desc
    WCALL .objs
.gun:
    ld a, WD_FRM
    WCALL .desc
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
    WCALL .objs
.hid:
    ld a, [wWEnd]               ; hide the objects left over from the last frame
    ld b, a
    ld a, e
    ld [wWEnd], a
    ld h, d
    ld l, e
.hide:
    ld a, l
    cp b
    ret nc
    ld [hl], 0
    ld a, l
    add 4
    ld l, a
    jr .hide

.usable:                        ; NZ if weapon A has ammunition (and is the player's). Uses A.
    and a
    jr nz, .u1
    ld a, [wAmmo]
    and a
    ret
.u1:
    dec a
    ret nz                      ; the fist
    ld a, [wHave]
    and a
    ret z
    ld a, [wShells]
    and a
    ret

; The shotgun's last 54 objects and the fist share the first FISTBLK tiles of VRAM bank 1
; (wRgn: 0 the shotgun's are there, 1 the fist's, $FF some of each). StageTiles (main loop)
; puts the set wanted (wWant) in WSTAGE; from there 16 tiles go to VRAM each VBlank, with
; GDMA, while the weapon shown does not use them.
.stream:
    ld a, [wWant]
    ld c, a
    ld a, [wStg]
    cp c
    ret nz                      ; not staged yet
    ld hl, wRgn
    ld a, [hl]
    cp c
    ret z                       ; there already
    ld a, [wWeap]
    and a
    jr z, .free
    dec a
    cp [hl]
    ret z                       ; the weapon shown uses them
.free:
    ldh a, [rLY]
    sub 144
    cp 8
    ret nc                      ; under 2 lines of VBlank left
    ld [hl], $FF
    ld a, [wStgPos]             ; blocks sent
    ld e, a
    ld a, FISTBLK
    sub e
    cp 16
    jr c, .len
    ld a, 16
.len:
    ld d, a                     ; blocks this time
    ld a, e                     ; HL = 16 * sent
    swap a
    ld l, a
    and $0F
    ld h, a
    ld a, l
    and $F0
    ld l, a
    ld a, h
    add HIGH(WSTAGE)
    ldh [rHDMA1], a
    ld a, l
    ldh [rHDMA2], a
    ld a, h
    add $80
    ldh [rHDMA3], a
    ld a, l
    ldh [rHDMA4], a
    ldh a, [rVBK]
    ld h, a
    ld a, 1
    ldh [rVBK], a
    ld a, d
    dec a
    ldh [rHDMA5], a             ; general-purpose DMA: D blocks
    ld a, h
    ldh [rVBK], a
    ld a, e
    add d
    ld [wStgPos], a
    cp FISTBLK
    ret c
    ld a, c                     ; all there
    ld [wRgn], a
    ld a, 1
    ld [wWDty], a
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
WeaponDataEnd:
DEF WCODE EQU WDATA + WStep - WeaponData
ASSERT WDATA + WeaponDataEnd - WeaponData <= WSTAGE
