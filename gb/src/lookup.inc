; Table lookup macros. Index in HL; H is destroyed. A is destroyed.
; The result goes to the two registers named by the caller (low, high).

; 64K-entry table, 4 banks per half.            LOOKUP64 lo_bank, hi_bank, rlo, rhi   (25 cycles)
MACRO LOOKUP64
    ld a, h
    rlca
    rlca
    and 3
    add \1
    ld [rROMB0], a
    res 7, h
    set 6, h
    ld \3, [hl]
    add \2 - \1
    ld [rROMB0], a
    ld \4, [hl]
ENDM

; 32K-entry table (index < $8000), 2 banks per half.   LOOKUP32 lo_bank, hi_bank, rlo, rhi  (23 cycles)
MACRO LOOKUP32
    ld a, h
    rlca
    rlca
    and 1
    add \1
    ld [rROMB0], a
    set 6, h
    ld \3, [hl]
    add \2 - \1
    ld [rROMB0], a
    ld \4, [hl]
ENDM

; 16K-entry table (index < $4000), 1 bank per half.    LOOKUP16 lo_bank, hi_bank, rlo, rhi  (16 cycles)
MACRO LOOKUP16
    ld a, \1
    ld [rROMB0], a
    set 6, h
    ld \3, [hl]
    ld a, \2
    ld [rROMB0], a
    ld \4, [hl]
ENDM
