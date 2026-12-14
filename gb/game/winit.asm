; In the assets bank (ASSETBANK), included at the end of game.asm.

; Startup, with the LCD off and VRAM bank 0 and ASSETBANK mapped: tiles, palettes, HRAM routine.
WeaponInit:
    xor a                       ; no secrets found yet (cartridge RAM is on)
    ld [wSecFound], a
    ld [wSecrets], a
    ld a, $80                   ; sound on (combat.asm, Sfx): full volume, both sides
    ldh [$FF26], a
    ld a, $77
    ldh [$FF24], a
    ld a, $FF
    ldh [$FF25], a
    call MusicInit
    ld hl, WeaponTiles          ; object tiles: 128 in each VRAM bank (the LCD is off)
    ld de, $8000
    ld bc, $800
    call .copy
    ld a, 1
    ldh [rVBK], a
    ld de, $8000
    ld bc, $800
    call .copy
    xor a
    ldh [rVBK], a
    ld a, WBANK                 ; frames and state tables to WDATA
    ldh [rSVBK], a
    ld hl, WeaponData
    ld de, WDATA
    ld bc, WeaponDataEnd - WeaponData
    call .copy
    ld a, 1
    ldh [rSVBK], a
    ld a, OCPSF_AUTOINC
    ldh [rOCPS], a
    ld hl, WeaponPals
    ld b, 32
.p: ld a, [hl+]
    ldh [rOCPD], a
    dec b
    jr nz, .p
    ld hl, OamDmaRom
    ld c, LOW(hOamDma)
    ld b, OamDmaRomEnd - OamDmaRom
.h: ld a, [hl+]
    ldh [c], a
    inc c
    dec b
    jr nz, .h
    xor a
    ld [wWSt], a
    ld [wWFl], a
    ld [wWPh], a
    ld [wWPh + 1], a
    ld [wWAmp], a
    ld [wWBx], a
    ld [wWBy], a
    ld [wWEnd], a
    ld [wWDma], a
    ld [wRgn], a                ; the shotgun's tiles are in VRAM, none staged
    ld [wWant], a
    ld [wStgPos], a
    ld [wMelee], a
    dec a
    ld [wStg], a
    ld a, 1
    ld [wWDty], a
    ldh a, [rSVBK]              ; clear the shadow and OAM
    push af
    ld a, WBANK
    ldh [rSVBK], a
    ld hl, WOAM
    ld b, 160
    xor a
.c: ld [hl+], a
    dec b
    jr nz, .c
    call hOamDma
    pop af
    ldh [rSVBK], a
    ret

.copy:                          ; BC bytes from HL to DE
    ld a, [hl+]
    ld [de], a
    inc de
    dec bc
    ld a, b
    or c
    jr nz, .copy
    ret

OamDmaRom:                      ; copied to hOamDma
    ld a, HIGH(WOAM)
    ldh [rDMA], a
    ld a, 40                    ; 160 M-cycles
.w: dec a
    jr nz, .w
    ret
OamDmaRomEnd:
