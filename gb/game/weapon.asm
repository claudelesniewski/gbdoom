; ---------------------------------------------------------------- the weapon: OAM sprites
; The pistol, the shotgun and the fist are drawn with 8x16 objects (tools/gbgame/mkweapon.py)
; over the view, under the HUD (the HUD's tiles have the BG-priority attribute). The VBlank
; handler calls WeaponStep, which copies the OAM shadow WOAM (WRAMX bank WBANK) with OAM DMA,
; streams the fist's or the shotgun's tiles, then steps the weapon and writes the shadow for
; the next VBlank. The frames, the state tables and that code (WStep, weapondata.asm) live in
; WBANK too, at WDATA: WeaponInit copies WeaponData there. WStep runs on its own stack in
; WBANK below WSTK: the VBlank may come while the raster has SP in a WRAMX buffer
; ($D0E0-$DFFF of bank 3), and calls made there with WBANK mapped would write into WBANK.
;
; Firing follows DOOM's weapon states at 35 Hz, in VBlanks (WDurP, WDurS); the shot leaves at
; the start of state 2, with a muzzle flash of 12 VBlanks (the shotgun's two flash frames 7 and
; 5). Then fire again if A is still held. A held with Left or Right is a strafe and does not
; fire. A gun fires only with ammunition left (wAmmo, wShells); with none left it is swapped
; for the shotgun, else the pistol, else the fist, as DOOM's P_CheckAmmo. Select raises the
; next of pistol, shotgun and fist that has ammunition; picking up the shotgun raises it, and
; a clip picked up with no bullets while the fist is up raises the pistol (wWReq). Switching
; lowers the weapon 2 pixels a VBlank, as DOOM's A_Lower (6 units a tic), and raises the other.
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
DEF WSTK     EQU $D0E0          ; (WBANK) WStep's stack, down to the end of WOAM
DEF WSTAGE   EQU $D900          ; (WBANK) the tiles being streamed (StageTiles), FISTBLK blocks
DEF wWSP     EQU $B0FC          ; SP while WStep runs (2)
DEF wRgn     EQU $B0FE          ; the first FISTBLK tiles of VRAM bank 1: 0 shotgun, 1 fist, $FF mixed
DEF wStg     EQU $B0FF          ; the tiles at WSTAGE: 0 shotgun, 1 fist, $FF none
DEF wWant    EQU $B0AB          ; the tiles wanted there (the weapon being raised)
DEF wStgPos  EQU $B0AC          ; blocks of WSTAGE sent to VRAM
DEF wMelee   EQU $B0AD          ; 1 while HitOne resolves a punch (combatfar.asm)

; In the VBlank handler, after the pad is read: B = pad bits. Steps the weapon (WStep, in
; WBANK) on its own stack. Uses AF, BC, DE, HL.
WeaponStep:
    ldh a, [rSVBK]
    ld [wWSv], a
    ld [wWSP], sp
    ld a, WBANK
    ldh [rSVBK], a
    ld sp, WSTK
    call WCODE
    ld a, [wWSv]
    ldh [rSVBK], a
    ld hl, wWSP
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    ld sp, hl
    ret
