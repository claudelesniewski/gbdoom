; Minimal CGB smoke test for the assembler: double speed, palette, fill screen.
INCLUDE "hardware.inc"

SECTION "entry", ROM0[$0100]
    nop
    jp Start

SECTION "main", ROM0[$0150]
Start:
    di
    ld sp, $E000
    call DoubleSpeed
.waitvb:
    ldh a, [rLY]
    cp 144
    jr c, .waitvb
    xor a
    ldh [rLCDC], a              ; LCD off
    ; palette 0: 4 colours
    ld a, BCPSF_AUTOINC
    ldh [rBCPS], a
    ld hl, Palette
    ld b, 8
.pal:
    ld a, [hl+]
    ldh [rBCPD], a
    dec b
    jr nz, .pal
    ; tile 1 = vertical stripes of colours 0..3
    ld hl, $8010
    ld b, 8
.tile:
    ld a, %00110011
    ld [hl+], a
    ld a, %00001111
    ld [hl+], a
    dec b
    jr nz, .tile
    ; fill BG map with tile 1
    ld hl, $9800
    ld bc, 32*32
.map:
    ld a, 1
    ld [hl+], a
    dec bc
    ld a, b
    or c
    jr nz, .map
    ld a, LCDCF_ON | LCDCF_BGON | LCDCF_BG8000
    ldh [rLCDC], a
    ld a, $42
    ld [$C000], a               ; marker for the test harness
.forever:
    halt
    jr .forever

DoubleSpeed:
    ldh a, [rKEY1]
    bit 7, a
    ret nz
    ld a, 1
    ldh [rKEY1], a
    xor a
    ldh [rIE], a
    ld a, $30
    ldh [rP1], a
    stop
    ret

Palette:
    dw $7FFF, $56B5, $294A, $0000
