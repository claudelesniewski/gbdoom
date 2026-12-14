; The weapon's frames and state tables (weapon.asm).
; Copied to WDATA (WBANK) by WeaponInit: in the assets bank, included by game.asm.
MACRO WPTR
    dw WDATA + \1 - WeaponData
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
WDurP:                          ; VBlanks per state (DOOM's S_PISTOL1-4: 4, 6, 4, 5 tics), 0 ends
    db 0, 7, 10, 7, 8, 0
WDurS:                          ; S_SGUN1-9: 3, 7, 5, 5, 4, 5, 5, 3, 7 tics
    db 0, 5, 12, 9, 9, 7, 9, 9, 5, 12, 0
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
INCLUDE "weapon.inc"
WeaponDataEnd:
ASSERT WeaponDataEnd - WeaponData <= $F00
