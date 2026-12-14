; Background music: an original 16-bar riff in E minor (palm-muted gallop chugs, octave stabs,
; a chromatic walk back down to E), on channel 3 (wave) with drums on channel 4 (noise).
; In the assets bank (ASSETBANK), included at the end of game.asm.
;
; ROM0 has no room for a driver, and the VBlank handler cannot know which ROM bank the
; interrupted code mapped. So MusicInit copies the driver and the song into WRAMX bank MUSBANK
; (unused by everything else), and a 14-byte stub at wMusic (WRAM0) maps that bank, jumps to
; the driver, and maps the old bank back. The VBlank handler calls wMusic once per VBlank.
; Nothing in between uses the stack: the handler may run while SP points into a WRAMX buffer
; of another bank (RasterFrameEI), and the call's return address is pushed and popped with
; that bank mapped. The driver keeps the caller's SVBK in B.
;
; Every 6 VBlanks (a 16th note at ~149 BPM) the driver reads one byte of the song:
;   bits 0-4: note (1 = E2 .. 30 = A4, 31 = cut the note, 0 = none)
;   bits 5-6: drum (1 kick, 2 snare, 3 hi-hat, 0 none)
;   bit 7:    long note (else a palm-muted chug, cut by the length counter after 70 ms)
; Sound effects use channels 1, 2 and 4 (combat.asm, Sfx). Sfx stores its number in wSfxId;
; after a noise effect the drums pause for that effect's length (mSfxHold), so it is not cut.
; B + Select turns the music off and on (Select alone still toggles timewarp).

DEF rNR30 EQU $FF1A
DEF rNR31 EQU $FF1B
DEF rNR32 EQU $FF1C
DEF rNR33 EQU $FF1D
DEF rNR34 EQU $FF1E
DEF rNR41 EQU $FF20
DEF MUSWAVE EQU $FF30

DEF MCODE   EQU $D100           ; (MUSBANK) the driver; $D000-$D0FF stays unused
DEF mNotes  EQU $D200           ; per note n: frequency low, high | $80 (trigger) at 2n
DEF mDrums  EQU $D240           ; per drum: NR41-NR44
DEF mSfxHold EQU $D250          ; per sound effect: VBlanks to hold the drums
DEF mTick   EQU $D260           ; VBlanks to the next step
DEF mPos    EQU $D261           ; next step
DEF mHold   EQU $D262           ; VBlanks left of holding the drums
DEF mPad    EQU $D263           ; buttons at the last VBlank
DEF mOn     EQU $D264           ; $80 on, 0 off (also written to NR30)
DEF mSong   EQU $D300           ; 256 steps
DEF STEPVBL EQU 6               ; VBlanks per step
DEF SHORTLEN EQU 256 - 18       ; NR31: a chug lasts 18/256 s

; ---------------------------------------------------------------- startup
; With interrupts off and ASSETBANK mapped (from WeaponInit, after sound on).
MusicInit:
    ld a, $FF
    ld [wSfxId], a
    ld hl, MusStub
    ld de, wMusic
    ld b, MusStubEnd - MusStub
    call .copy
    ldh a, [rSVBK]
    push af
    ld a, MUSBANK
    ldh [rSVBK], a
    ld hl, MusDriver
    ld de, MCODE
    ld b, MusDriverEnd - MusDriver
    call .copy
    ld hl, MusPage
    ld de, mNotes
    ld b, MusPageEnd - MusPage
    call .copy
    ld de, mSong                ; the song: 16 bars of 16 steps, from the order list
    ld bc, MusOrder
.bar:
    ld a, [bc]
    inc bc
    swap a                      ; bar k: MusBars + 16k
    ld l, a
    ld h, 0
    push bc
    ld bc, MusBars
    add hl, bc
    pop bc
    push bc
    ld b, 16
    call .copy
    pop bc
    ld a, e
    and a
    jr nz, .bar
    pop af
    ldh [rSVBK], a
    xor a                       ; channel 3: the wave, 50 % volume
    ldh [rNR30], a
    ld hl, MusWave
    ld de, MUSWAVE
    ld b, 16
    call .copy
    ld a, $80
    ldh [rNR30], a
    ld a, $40
    ldh [rNR32], a
    ret
.copy:                          ; B bytes from HL to DE
    ld a, [hl+]
    ld [de], a
    inc de
    dec b
    jr nz, .copy
    ret

MusWave:                        ; a sawtooth with a 12/32 pulse on top: buzzy, guitar-ish
    db $FF, $EE, $EE, $DD, $DD, $CC, $55, $54, $44, $33, $33, $22, $22, $11, $11, $00

; Copied to wMusic (WRAM0). Runs in the VBlank handler, which has saved AF, BC, DE, HL.
MusStub:
    ldh a, [rSVBK]
    ld b, a
    ld a, MUSBANK
    ldh [rSVBK], a
    jp MCODE
MusStubRet:
DEF wMusRet EQU wMusic + MusStubRet - MusStub
    ld a, b
    ldh [rSVBK], a
    ret
MusStubEnd:
ASSERT wMusic + MusStubEnd - MusStub <= wSfxId

; Copied to MCODE in MUSBANK and run there: only relative jumps inside, B kept.
MusDriver:
    ld hl, wSfxId               ; a sound effect started: hold the drums for its length
    ld a, [hl]
    ld [hl], $FF
    cp 8
    jr nc, .held
    add LOW(mSfxHold)
    ld l, a
    ld h, HIGH(mSfxHold)
    ld a, [mHold]
    cp [hl]
    jr nc, .held
    ld a, [hl]
    ld [mHold], a
.held:
    ld hl, mHold
    ld a, [hl]
    and a
    jr z, .pad
    dec [hl]
.pad:                           ; B + Select (Select newly pressed) toggles the music
    ld hl, mPad
    ld a, [hl]
    cpl
    ld c, a
    ld a, [wPadPrev]            ; read by the VBlank handler just before
    ld [hl], a
    and c
    bit 2, a
    jr z, .tick
    ld a, [hl]
    bit 1, a
    jr z, .tick
    ld hl, wTW                  ; the handler toggled timewarp on the same Select: undo
    ld a, [hl]
    xor 1
    ld [hl], a
    ld hl, mOn
    ld a, [hl]
    xor $80
    ld [hl], a
    ldh [rNR30], a              ; off: the wave channel's DAC off silences it
.tick:
    ld hl, mTick
    dec [hl]
    jp nz, wMusRet
    ld [hl], STEPVBL
    inc l                       ; mPos
    ld a, [hl]
    inc [hl]
    ld l, a
    ld h, HIGH(mSong)
    ld a, [mOn]
    and a
    jp z, wMusRet
    ld c, [hl]
    ld a, c
    and $1F
    jr z, .drum
    cp 31
    jr z, .cut
    add a
    ld l, a
    ld h, HIGH(mNotes)
    ld a, SHORTLEN
    ldh [rNR31], a
    ld a, [hl+]
    ldh [rNR33], a
    ld a, c                     ; bit 7 clear: a chug, length counter on (NR34 bit 6)
    cpl
    and $80
    rrca
    or [hl]
    ldh [rNR34], a
    jr .drum
.cut:
    xor a
    ldh [rNR30], a
    ld a, $80
    ldh [rNR30], a
.drum:
    ld a, [mHold]
    and a
    jp nz, wMusRet
    ld a, c
    and $60
    jp z, wMusRet
    rrca                        ; drum d at mDrums + 4(d - 1)
    rrca
    rrca
    add LOW(mDrums) - 4
    ld l, a
    ld h, HIGH(mDrums)
    ld c, LOW(rNR41)
    REPT 4
    ld a, [hl+]
    ldh [c], a
    inc c
    ENDR
    jp wMusRet
MusDriverEnd:
ASSERT MusDriverEnd - MusDriver <= 256

MACRO NOTE
    db LOW(\1), HIGH(\1) | $80
ENDM
; Copied to mNotes: the page of tables and state.
MusPage:
    db 0, 0
    NOTE 1253                   ; E2 (82 Hz): 2048 - 65536 / f
    NOTE 1297
    NOTE 1339
    NOTE 1379                   ; G2
    NOTE 1417
    NOTE 1452                   ; A2
    NOTE 1486
    NOTE 1517                   ; B2
    NOTE 1547                   ; C3
    NOTE 1575
    NOTE 1602                   ; D3
    NOTE 1627
    NOTE 1650                   ; E3
    NOTE 1673
    NOTE 1694
    NOTE 1714                   ; G3
    NOTE 1732
    NOTE 1750                   ; A3
    NOTE 1767
    NOTE 1783                   ; B3
    NOTE 1798                   ; C4
    NOTE 1812
    NOTE 1825                   ; D4
    NOTE 1837
    NOTE 1849                   ; E4
    NOTE 1860
    NOTE 1871
    NOTE 1881                   ; G4
    NOTE 1890
    NOTE 1899                   ; A4
    db 0, 0                     ; (31: cut)
    ; mDrums: NR41 (length (64 - n) / 256 s), NR42 (envelope), NR43 (noise), NR44
    db 64 - 10, $B1, $72, $C0   ; kick: a low thump
    db 64 - 16, $92, $22, $C0   ; snare
    db 64 - 4, $51, $01, $C0    ; hi-hat (quieter than the effects)
    ds 4, 0
    ; mSfxHold, per SfxTab entry (noise effects only)
    db 16, 40, 0, 0, 0, 0, 48, 0
    db 40, 56
    ds 6, 0
    ; mTick, mPos, mHold, mPad, mOn
    db 1, 0, 0, 0, $80
MusPageEnd:
ASSERT MusPageEnd - MusPage == mOn + 1 - mNotes

; The song. Notes: 1 + semitones above E2; drums and the long flag are ORed in.
DEF mE2 EQU 1
DEF mF2 EQU 2
DEF mFs2 EQU 3
DEF mG2 EQU 4
DEF mGs2 EQU 5
DEF mA2 EQU 6
DEF mAs2 EQU 7
DEF mB2 EQU 8
DEF mC3 EQU 9
DEF mD3 EQU 11
DEF mE3 EQU 13
DEF mFs3 EQU 15
DEF mG3 EQU 16
DEF mCUT EQU 31
DEF dK EQU $20
DEF dS EQU $40
DEF dH EQU $60
DEF LG EQU $80

MusBars:
    ; 0: the gallop, answered by G - F#
    db mE2|dK, 0, mE2|dH, mE2,  mE2|dS, 0, mE2|dH, mE2
    db mE2|dK, 0, mE2|dK, mE2,  mG2|LG|dS, 0, mFs2|LG|dH, 0
    ; 1: answered by the flat fifth
    db mE2|dK, 0, mE2|dH, mE2,  mE2|dS, 0, mE2|dH, mE2
    db mE2|dK, 0, mE2|dK, mE2,  mAs2|LG|dS, 0, mA2|LG|dH, 0
    ; 2: F pushes in
    db mE2|dK, 0, mE2|dH, mE2,  mF2|LG|dS, 0, 0|dH, 0
    db mE2|dK, 0, mE2|dK, mE2,  mFs2|LG|dS, 0, mG2|LG|dH, 0
    ; 3: straight chugs, then a syncopated B - Bb - A
    db mE2|dK, mE2, mE2|dH, mE2,  mE2|dS, mE2, mE2|dH, mE2
    db mB2|LG|dK, 0, 0|dK, mAs2|LG,  0|dS, 0, mA2|LG|dS, 0
    ; 4: octave stabs walking down
    db mE2|dK, mE2, mE3|LG|dK, 0,  mE2|dS, mE2, mD3|LG|dH, 0
    db mE2|dK, mE2, mC3|LG|dK, 0,  mE2|dS, mE2, mB2|LG|dH, 0
    ; 5: up to G, then down
    db mE2|dK, mE2, mE3|LG|dK, 0,  mE2|dS, mE2, mD3|LG|dH, 0
    db mE2|dK, mE2, mG3|LG|dK, 0,  mFs3|LG|dS, 0, mE3|LG|dH, 0
    ; 6: down to Bb
    db mE2|dK, mE2, mE3|LG|dK, 0,  mE2|dS, mE2, mD3|LG|dH, 0
    db mE2|dK, mE2, mC3|LG|dK, 0,  mB2|LG|dS, 0, mAs2|LG|dH, 0
    ; 7: the chromatic walk A - G# - G - F#, a snare roll back to E
    db mA2|LG|dK, 0, 0, 0,  mGs2|LG|dS, 0, 0, 0
    db mG2|LG|dK, 0, 0|dK, 0,  mFs2|LG|dS, 0, mCUT|dS, dS
MusOrder:
    db 0, 1, 0, 2,  4, 5, 4, 7,  0, 1, 0, 3,  4, 5, 6, 7
