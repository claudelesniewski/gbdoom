; GB DOOM: walk around E1M1, rendered live on a Game Boy Color.
;
; Controls: Up/Down move, Left/Right turn, A + Left/Right strafe, hold B to run,
; Select toggles timewarp, Start the fog, B + Select the music.
;
; Each frame: read the pad, move the player (with collision against the map's convex cells),
; RenderView (cell/portal traversal into per-column span lists), RasterFrame (span lists ->
; 2bpp tiles in cartridge RAM), then the VBlank interrupt copies the 3840 bytes of tiles into
; the back VRAM bank with general-purpose DMA over three VBlanks, writes the HUD and flips
; the BG map. Rendering of the next frame overlaps the copy.
;
; Timewarp: turning is read and applied 60 times a second in the VBlank handler. Until the
; next rendered frame arrives, the last one is shifted sideways with SCX by the angle turned
; since it was rendered (about 124 BAM per pixel), revealing black at the edge.
; Each frame is rendered at the angle predicted for when it will be shown (the turn held
; now, continued for the last frame's snapshot-to-display latency), so a steady turn
; needs almost no shift. On release, the frames in flight are shifted back. (Coasting the
; turn on to the predicted angle, as walking does, made aiming overshoot by up to 20 degrees.)
; Walking is predicted the same way: the frame is rendered from where
; the player will be when it is shown (Predict), while the game keeps the real position.
;
; Screen: BG map rows 6-17 = 160x96 view (tile index = strip*12 + row), shown with SCY = 48;
; map $9800 shows VRAM bank 0, map $9C00 bank 1, so flipping LCDC bit 3 swaps buffers.
; Columns 20-31 of the view rows are black. The HUD is the window (WY = 96), drawn from
; rows 0-5 of map $9C00, which the view does not use; it does not scroll.
DEF wStrips EQU $A100           ; (unused: the two buffers below are picked through hStripHi)
DEF STRIPS_HRAM EQU 1
; Two tile buffers, so the next frame can be rasterised while the last one is copied to VRAM.
; Each has a free page below it for interrupt pushes during RasterFrameEI.
DEF BUF_A EQU $A1               ; cartridge RAM $A100-$AFFF
DEF BUF_B EQU $D1               ; WRAMX bank 3 $D100-$DFFF
DEF BUF_BANK EQU 3

INCLUDE "hardware.inc"
INCLUDE "layout.inc"
INCLUDE "lookup.inc"
INCLUDE "map.inc"

DEF COLBANK EQU 50
DEF ASSETBANK EQU 52            ; font, weapon tiles, fog budget table
DEF WBANK   EQU 6               ; WRAMX bank of the OAM shadow
DEF WOAM    EQU $D000           ; OAM shadow (160 bytes), copied by OAM DMA each VBlank
DEF MUSBANK EQU 5               ; WRAMX bank of the music driver and song (music.asm)
DEF wMusic  EQU $CEB0           ; (wMisc) music: switch to MUSBANK, step, switch back
DEF wSfxId  EQU $CEBE           ; the last sound effect started, $FF none (read by the music)
DEF TURN    EQU 640             ; BAM per tick (32 ticks per second)
DEF WALK    EQU 9               ; map units per tick
DEF RUN     EQU 18
DEF LCDC_BASE EQU LCDCF_ON | LCDCF_BGON | LCDCF_WINON | LCDCF_WIN9C00 | LCDCF_OBJON | LCDCF_OBJ16   ; BG tiles at $8800-$97FF
DEF TURN60  EQU 341             ; BAM per VBlank (TURN * 32 / 60)
DEF TWMAX   EQU 3968            ; largest timewarp shift: 32 pixels
DEF T_BORDER EQU 240            ; HUD tiles, bank 0
DEF T_SPACE  EQU 241
DEF T_ZERO   EQU 242
DEF T_DOT    EQU 252
DEF T_PCT    EQU 253
DEF L_F EQU 240                 ; HUD tiles, bank 1
DEF L_P EQU 241
DEF L_S EQU 242
DEF L_H EQU 243
DEF L_A EQU 244
DEF L_T EQU 245
DEF L_L EQU 247
DEF L_E EQU 250
DEF L_1 EQU 251
DEF L_M EQU 249

; game variables, in cartridge RAM
DEF wPosX   EQU $B000           ; 16.8 position (fraction, low, high)
DEF wPosY   EQU $B003
DEF wNPX    EQU $B006           ; candidate position
DEF wNPY    EQU $B009
DEF wNX     EQU $B00C           ; TryMove input: integer candidate position
DEF wNY     EQU $B00E
DEF wNCell  EQU $B010           ; TryMove output: the candidate's cell
DEF wIter   EQU $B011
DEF wCnt    EQU $B012
DEF wRec    EQU $B013
DEF wP1     EQU $B015
DEF wEx     EQU $B019
DEF wEy     EQU $B01B
DEF wTicks  EQU $B01D           ; incremented 32 times a second by the timer interrupt
DEF wLastT  EQU $B01E
DEF wPend   EQU $B01F           ; 0 idle, 1-3: VBlank copies chunk n-1, then flips
DEF wBack   EQU $B020           ; VRAM bank being drawn into
DEF wPad    EQU $B021           ; Down Up Left Right Start Select B A
DEF wFrames EQU $B022
DEF wFpsT   EQU $B023
DEF wDx     EQU $B024
DEF wDy     EQU $B026
DEF wDist   EQU $B028
DEF wDt     EQU $B029           ; (unused)
DEF wPass   EQU $B02A
DEF wPushed EQU $B02C
DEF wAx     EQU $B02B           ; Cross: 1 if the line was axis-aligned
DEF RADIUS  EQU 16
DEF HEIGHT  EQU 56              ; headroom needed to pass under a door
DEF NEAR    EQU 3
DEF wLiveAng  EQU $B030         ; view angle, turned by the VBlank handler
DEF wPendAng  EQU $B032         ; angle of the frame being copied
DEF wShownAng EQU $B034         ; angle of the frame on screen
DEF wTW       EQU $B036         ; timewarp on
DEF wPadPrev  EQU $B037
DEF wVbl      EQU $B038         ; VBlank counter
DEF wSnap     EQU $B039         ; wVbl when this frame's angle was taken
DEF wPendSnap EQU $B03A         ; ... and for the frame being copied
DEF wLat      EQU $B03B         ; VBlanks from angle snapshot to display, last frame
DEF wFogLv    EQU $B03C         ; fog level 0 (off) .. FOGMAX, set by the frame-time governor
DEF wFogOn    EQU $B03D         ; Start toggles the governor
DEF wRBuf     EQU $B03E         ; page of the buffer the next frame is rasterised into
DEF wPendBuf  EQU $B03F         ; page of the buffer being copied
DEF wHud    EQU $B040           ; HUD tiles: fps (4), health (4)
DEF wDoorSt   EQU $B050         ; per door: 0 closed, 1 opening, 2 open, 3 closing
DEF wDoorTm   EQU $B058         ; per door: ticks left before it closes
DEF wDoorPass EQU $B060         ; per door: 1 while high enough to walk through
DEF wBump     EQU $B068         ; door slot + 1 of a closed door that blocked a move
DEF wDoorHit  EQU $B072         ; TryMove: slot + 1 of the shut door being tested
DEF wDSlot    EQU $B069         ; door being stepped
DEF wDShut    EQU $B06A         ; its closed ceiling (= floor)
DEF wDOpen    EQU $B06C         ; its open ceiling
DEF wDoorDt   EQU $B06E         ; ticks since the last frame, up to 31
DEF wTimeT    EQU $B06F         ; ticks into the current second
DEF wTimeS    EQU $B070         ; seconds since the start (2)
DEF wNearP    EQU $B073         ; TryMove: 1 if the point is closer than NEAR to a portal line
DEF wNearR    EQU $B074         ; ... for the player's real position, after the move
DEF wViewCell EQU $B075         ; cell of the render position hPX, hPY
DEF wSimCell  EQU $B076         ; the player's cell (hCell) while hCell is wViewCell
DEF wPredOn   EQU $B077         ; 1 if the render position is a predicted one
DEF wMoveAx   EQU $B078         ; the move made: 0 both axes, 1 x only, 2 y only
DEF wFallC    EQU $B079         ; TryMove: neighbour of the first crossed portal, $FF if none
DEF wPNbr     EQU $B07A         ; TryMove: neighbour of the portal being tested
DEF wFogBias  EQU $B07B         ; the governor's correction to the FogBudget level (signed)
DEF wWSt      EQU $B0C0         ; weapon state: 0 ready, 1-4 firing (WDur, WFrm)
DEF wWTm      EQU $B0C1         ; VBlanks left in the state
DEF wWFl      EQU $B0C2         ; VBlanks of muzzle flash left
DEF wWPh      EQU $B0C3         ; bob phase, 8.8 (256 = one sideways cycle)
DEF wWAmp     EQU $B0C5         ; bob amplitude, 1/16 pixel (up to 8 pixels)
DEF wWBx      EQU $B0C6         ; bob offset, pixels (x signed)
DEF wWBy      EQU $B0C7
DEF wWEnd     EQU $B0C8         ; end of the objects written to the shadow last time
DEF wWSv      EQU $B0C9         ; SVBK while the shadow is written
DEF wWDty     EQU $B0CA         ; 1: write the shadow
DEF wWDma     EQU $B0CB         ; 1: the shadow changed since the last OAM DMA
DEF wShot     EQU $B0CC         ; 1: the pistol fired, the shot is not yet resolved (combat.asm)
DEF wActN     EQU $B0CD         ; monsters in pain or dying
DEF wThChg    EQU $B0CE         ; nonzero: a thing's sprite changed, render even at rest
DEF wHitC     EQU $B0CF         ; Hitscan: first of the 4 crosshair columns
DEF wHitId    EQU $B0D0         ; ... the thing being tested
DEF wRnd      EQU $B0D1         ; Rand's state
DEF wHealth   EQU $B0D2         ; the player's health, 0..100
DEF wRed      EQU $B0D3         ; VBlanks of red (hurt) still to show
DEF wRedOn    EQU $B0D4         ; 1 while the view palette is the red one
DEF wTB       EQU $B0D5         ; Think: the record (2)
DEF wTSt      EQU $B0D7         ; ... its state
DEF wThr      EQU $B0D8         ; Attack: a bullet hits if a random byte is below this
DEF wGod      EQU $B0D9         ; 1: the player takes no damage (tests)
DEF wStill    EQU $B080         ; 1 at rest: the fog steps out each frame (RestCheck)
DEF wSame     EQU $B081         ; 1 if this frame's render pose is the last one rendered
DEF wFogMv    EQU $B082         ; the governor's fog level when the player came to rest
DEF wFogRun   EQU $B083         ; fast frames in a row (FogGovernor)
DEF wLastPose EQU $B084         ; hPX, hPY, hViewAngle (6) and wViewCell of the last render
DEF wLastDoor EQU $B08B         ; wDoorSt at the last render (NDOORS)
DEF MAXPRED   EQU 54            ; longest predicted step: the longest real one (RUN * 3)
DEF wMovePad  EQU $B0E0         ; pad bits the move uses: wPad, or wCoastPad while coasting
DEF wCoastPad EQU $B0E1         ; pad bits of the last predicted view
DEF wCoast    EQU $B0E2         ; units the player walks on after release, to the last view
DEF wCoasting EQU $B0E3         ; 1 while this frame's move is a coast
DEF wTLeft    EQU $B0E4         ; ticks still to move this frame
DEF wPDist    EQU $B0E5         ; the predicted distance (wDist of the view)
DEF wFrac     EQU $B0E6         ; TIMA at the snapshot: 1/256 ticks since the last tick
DEF wSnapT    EQU $B0E8         ; time of the snapshot, wTicks * 256 + TIMA (ReadT)
DEF wPendT    EQU $B0EA         ; ... of the frame being copied
DEF wLatT     EQU $B0EC         ; expected snapshot-to-display time, 1/256 tick
DEF wUsedLat  EQU $B0EE         ; wLatT as used by this frame's prediction (0: none)
DEF wPendTgt  EQU $B0F0         ; ... by the frame being copied: its pacing target
DEF wDoneT    EQU $B0F2         ; time this frame's render finished
DEF wPendDone EQU $B0F4         ; ... for the frame being copied
DEF wReadyT   EQU $B0F6         ; time the frame being copied was all in VRAM
DEF wFlipT    EQU $B0F8         ; time of the last flip
DEF wPrevReady EQU $B0FA        ; when the frame last flipped was ready
DEF MOVEBITS  EQU %11110011     ; Down Up Left Right, B, A
DEF MAXTICKS  EQU 8             ; most ticks moved in one frame
DEF PSLACK    EQU 69            ; pacing: flip once the target is this close (half a VBlank, 1/256 tick)
DEF LATEMA    EQU 1             ; latency estimate: moves 1/2^LATEMA of the way to each new one (0: the last)
DEF PACE      EQU 0             ; hold an early frame until its predicted time
; The exit switch (E1M1 linedef 330, x = 2912, y -4800..-4736, facing east): touching it ends
; the level. The player's centre stays RADIUS away, so this box is "pressed against it".
DEF EXIT_X0 EQU 2913
DEF EXIT_W  EQU 32
DEF EXIT_Y0 EQU -4800
DEF EXIT_H  EQU 64
DEF DOORSPEED EQU 2             ; units per tick (DOOM: 2 per 1/35 s)
DEF DOORWAIT  EQU 137           ; ticks a door stays open (DOOM: 150/35 s)

SECTION "oam dma", HRAM[$FFF4]
hOamDma: ds 10

SECTION "vblank vector", ROM0[$0040]
    jp VBlankISR

SECTION "timer vector", ROM0[$0050]
    push af
    ld a, [wTicks]
    inc a
    ld [wTicks], a
    pop af
    reti

SECTION "entry", ROM0[$0100]
    nop
    jp Start

SECTION "main", ROM0[$0150]
Start:
    di
    ld sp, wStackTop
    call DoubleSpeed
    ld a, $0A                   ; enable cartridge RAM
    ld [$0000], a
    xor a
    ld [rRAMB], a
    ld a, 1
    ldh [rSVBK], a
    call WaitVBlank
    xor a
    ldh [rLCDC], a
    ; palettes: 0 = view, 1 = HUD
    ld a, BCPSF_AUTOINC
    ldh [rBCPS], a
    ld hl, Palettes
    ld b, 16
.pal:
    ld a, [hl+]
    ldh [rBCPD], a
    dec b
    jr nz, .pal
    ; VRAM: clear both banks, HUD tiles at 240-255 of each
    ld a, ASSETBANK
    ld [rROMB0], a
    ld a, 1
    call ClearVRAM
    ld hl, Font + 256
    call CopyFont
    xor a
    call ClearVRAM
    ld hl, Font
    call CopyFont
    call WeaponInit
    ; tile maps (bank 0) and attributes (bank 1)
    ld hl, $9800
    call MapIndices
    ld hl, $9C00
    call MapIndices
    call HudIndices
    ld a, 1
    ldh [rVBK], a
    ld hl, $9800
    ld b, 0                     ; view tiles from bank 0
    call MapAttrs
    ld hl, $9C00
    ld b, $08                   ; view tiles from bank 1
    call MapAttrs
    call HudAttrs
    xor a
    ldh [rVBK], a
    ldh [rSCX], a
    ld a, 48
    ldh [rSCY], a
    ld a, 96
    ldh [rWY], a
    ld a, 7
    ldh [rWX], a
    ; game state
    ld hl, wPosX
    xor a
    ld [hl+], a
    ld a, LOW(START_X)
    ld [hl+], a
    ldh [hPX], a
    ld a, HIGH(START_X)
    ld [hl+], a
    ldh [hPX + 1], a
    xor a
    ld [hl+], a
    ld a, LOW(START_Y)
    ld [hl+], a
    ldh [hPY], a
    ld a, HIGH(START_Y)
    ld [hl], a
    ldh [hPY + 1], a
    ld a, LOW(START_ANG)
    ldh [hViewAngle], a
    ld [wLiveAng], a
    ld [wPendAng], a
    ld [wShownAng], a
    ld a, HIGH(START_ANG)
    ldh [hViewAngle + 1], a
    ld [wLiveAng + 1], a
    ld [wPendAng + 1], a
    ld [wShownAng + 1], a
    ld a, START_CELL
    ldh [hCell], a
    ld [wViewCell], a
    xor a
    ld [wPredOn], a
    ld [wStill], a
    ld [wSame], a
    ld [wFogRun], a
    ld [wFogBias], a
    ld a, $FF
    ld [wLastPose + 6], a       ; no cell $FF: the first frame is never "the same"
    call InitDoors
    call ThingsInit
    xor a
    ld [wShot], a
    ld [wActN], a
    ld [wThChg], a
    ld [wRnd], a
    ld [wRed], a
    ld [wRedOn], a
    ld [wGod], a
    ld [wMvRR], a
    ld a, 100
    ld [wHealth], a
    xor a
    ld [wTimeT], a
    ld [wTimeS], a
    ld [wTimeS + 1], a
    call NudgeView
    xor a
    ldh [hFrame], a
    ld [wTicks], a
    ld [wLastT], a
    ld [wPend], a
    ld [wFrames], a
    ld [wFpsT], a
    ld [wPad], a
    ld [wPadPrev], a
    ld [wVbl], a
    ld a, 6
    ld [wLat], a
    ld a, LOW(823)              ; 6 VBlanks
    ld [wLatT], a
    ld a, HIGH(823)
    ld [wLatT + 1], a
    xor a
    ld [wCoast], a
    ld [wMoveAx], a
    ld [wUsedLat], a
    ld [wUsedLat + 1], a
    ld a, 1
    ld [wTW], a
    ld [wFogOn], a
    ld a, BUF_A
    ld [wRBuf], a
    xor a
    ld [wFogLv], a
    ldh [hHalf], a
    dec a
    ldh [hFog], a               ; fog off
    ldh [hFog + 1], a
    ld a, 1
    ld [wBack], a               ; bank 0 is shown first
    ld hl, wHud
    ld b, 14
    ld a, T_SPACE
.hud:
    ld [hl+], a
    dec b
    jr nz, .hud
    ; 32 Hz timer, interrupts
    xor a
    ldh [rTMA], a
    ldh [rTIMA], a
    ld a, %100
    ldh [rTAC], a
    xor a
    ldh [rIF], a
    ld a, IEF_VBLANK | IEF_TIMER
    ldh [rIE], a
    ld a, LCDC_BASE
    ldh [rLCDC], a
    ei

MainLoop:
    di                          ; render at the angle the turn will have reached when shown
    ld a, [wVbl]
    ld [wSnap], a
    call ReadT
    ld a, e
    ld [wSnapT], a
    ld [wFrac], a
    ld a, d
    ld [wSnapT + 1], a
    ld a, [wLiveAng]
    ld l, a
    ld a, [wLiveAng + 1]
    ld h, a
    ld a, [wPad]
    ei
    ld de, TURN60
    bit 0, a
    jr nz, .snap                ; strafing
    bit 5, a
    jr nz, .pred
    ld de, -TURN60
    bit 4, a
    jr z, .snap
.pred:
    ld a, [wLat]
    cp 13
    jr c, .lat
    ld a, 12
.lat:
    and a
    jr z, .snap
.p: add hl, de
    dec a
    jr nz, .p
.snap:
    ld a, l
    ldh [hViewAngle], a
    ld a, h
    ldh [hViewAngle + 1], a
    call UpdatePlayer
    call Pickups
    call UpdateDoors
    call Combat
    call LevelClock
    jp c, Complete
    call RestCheck              ; nothing changed and nothing left to refine: do not render
    jp c, .idle
    ldh a, [hCell]              ; render from the (predicted) view cell
    ld [wSimCell], a
    ld a, [wViewCell]
    ldh [hCell], a
    call FogPick
    call RenderView
    ld a, [wSimCell]
    ldh [hCell], a
    call FogGovernor
    ld a, [wRBuf]               ; rasterise into the buffer that is not being copied
    ldh [hStripHi], a
    ld a, BUF_BANK
    ldh [rSVBK], a
    call RasterFrameEI
    call DrawThings             ; sprites over the frame, back to front
    ld a, 1
    ldh [rSVBK], a
  IF PACE
    di
    call ReadT
    ei
    ld a, e
    ld [wDoneT], a
    ld a, d
    ld [wDoneT + 1], a
  ENDC
.wait:                          ; wait for the last frame's copy to finish
    ld a, [wPend]
    and a
    jr z, .free
    halt
    jr .wait
.free:
    call UpdateHud
    ld a, [wRBuf]
    ld [wPendBuf], a
    xor BUF_A ^ BUF_B
    ld [wRBuf], a
    ldh a, [hViewAngle]
    ld [wPendAng], a
    ldh a, [hViewAngle + 1]
    ld [wPendAng + 1], a
    ld a, [wSnap]
    ld [wPendSnap], a
    ld hl, wSnapT
    ld de, wPendT
    ld a, [hl+]
    ld [de], a
    inc de
    ld a, [hl]
    ld [de], a
    ld hl, wUsedLat
    ld de, wPendTgt
    ld a, [hl+]
    ld [de], a
    inc de
    ld a, [hl]
    ld [de], a
  IF PACE
    ld a, [wDoneT]
    ld [wPendDone], a
    ld a, [wDoneT + 1]
    ld [wPendDone + 1], a
  ENDC
    ld a, 1
    ld [wPend], a
    jp MainLoop
.idle:
    halt
    jp MainLoop

; DE = the time in 1/256 tick: wTicks * 256 + TIMA (interrupts off), counting an overflow
; that the timer interrupt has not yet seen
ReadT:
    ldh a, [rTIMA]
    ld e, a
    ld a, [wTicks]
    ld d, a
    ldh a, [rIF]
    and IEF_TIMER
    ret z
    ldh a, [rTIMA]
    ld e, a
    inc d
    ret

; DE = now: the frame being copied is ready. Update the snapshot-to-display estimate with its
; snapshot-to-ready time, less the wait that holding the frame before it may have caused
; (from when both were ready, that frame and this frame's render, to that frame's flip).
LatMeasure:
  IF PACE
    ld a, e
    ld [wReadyT], a
    ld a, d
    ld [wReadyT + 1], a
    ld a, [wPrevReady]
    ld c, a
    ld a, [wPrevReady + 1]
    ld b, a
    ld a, [wPendDone]
    sub c
    ld a, [wPendDone + 1]
    sbc b
    bit 7, a
    jr nz, .bc                  ; this render finished first
    ld a, [wPendDone]
    ld c, a
    ld a, [wPendDone + 1]
    ld b, a
.bc:
    ld a, [wFlipT]
    sub c
    ld l, a
    ld a, [wFlipT + 1]
    sbc b
    ld h, a
    bit 7, h
    jr z, .held
    ld hl, 0
.held:
    ld a, e
    sub l
    ld e, a
    ld a, d
    sbc h
    ld d, a
  ENDC
    ld a, [wPendT]
    ld b, a
    ld a, e
    sub b
    ld e, a
    ld a, [wPendT + 1]
    ld b, a
    ld a, d
    sbc b
    ld d, a                     ; DE = this frame's snapshot-to-ready time
  IF LATEMA
    ld a, [wLatT]
    ld b, a
    ld a, e
    sub b
    ld e, a
    ld a, [wLatT + 1]
    ld b, a
    ld a, d
    sbc b
    ld d, a                     ; DE = that - estimate
    REPT LATEMA
    sra d
    rr e
    ENDR
    ld a, [wLatT]
    add e
    ld [wLatT], a
    ld a, [wLatT + 1]
    adc d
    ld [wLatT + 1], a
  ELSE
    ld a, e
    ld [wLatT], a
    ld a, d
    ld [wLatT + 1], a
  ENDC
    ret

; ---------------------------------------------------------------- fog governor
; Portals farther than the fog distance are not entered (their window stays dark). Before each
; render, FogPick takes the level from FogBudget, the level measured offline (fogtable.py) to
; keep this view cell and octant within budget, plus the governor's correction wFogBias.
; After each render from a new pose, the governor moves the correction by how many VBlanks
; the snapshot and the traversal took: up at once after a slow frame (6 or more), down only
; after FOGRUN fast ones (3 or fewer) in a row. One step changes the cost by about 1.5x, and
; the same work can count one VBlank more or less depending on where the snapshot falls
; against VBlank, so with a single fast frame the level could flip back and forth.
; The correction only moves while it changes the level (not below level 0 or above FOGMAX),
; and stays within BIASMIN..BIASMAX, so it carries over from one view cell to the next.
; Nothing changes when the pose has not changed (RestCheck below decides that).
DEF FOGMAX EQU 6
DEF FOGRUN EQU 3
DEF BIASMIN EQU 0
DEF BIASMAX EQU 3
FogGovernor:
    ld a, [wFogOn]
    and a
    ret z                       ; governor off (FogPick turned the fog off)
    ld a, [wSame]
    and a
    ret nz                      ; same view as before: no new information
    ld a, [wSnap]
    ld b, a
    ld a, [wVbl]
    sub b                       ; VBlanks spent on movement and traversal
    ld b, a
    ld a, [wFogBias]
    ld c, a
    ld a, b
    cp 6
    jr c, .notslow
    xor a                       ; slow (under 10 fps): bring the fog in
    ld [wFogRun], a
    ld a, [wFogLv]
    cp FOGMAX
    ret nc
    ld a, c
    cp BIASMAX
    ret z
    inc a
    ld [wFogBias], a
    ret
.notslow:
    cp 4
    ld a, 0
    jr nc, .run                 ; 4 or 5 VBlanks: stay, and start counting again
    ld a, [wFogRun]             ; fast (15 fps or more)
    inc a
    cp FOGRUN
    jr c, .run
    xor a                       ; FOGRUN in a row: push the fog out
    ld [wFogRun], a
    ld a, [wFogLv]
    and a
    ret z
    ld a, c
    cp LOW(BIASMIN)
    ret z
    dec a
    ld [wFogBias], a
    ret
.run:
    ld [wFogRun], a
    ret

; Set the level for this render: FogBudget[view cell, octant] + wFogBias, within 0..FOGMAX.
; Fog off while the governor is off; unchanged at rest (RestCheck refines the fog then). The
; level must not change between RenderView and the raster: hHalf is read by both.
FogPick:
    ld a, [wFogOn]
    and a
    jp z, FogSet                ; governor off: A = 0, fog off
    ld a, [wStill]
    and a
    ret nz
    ld a, [wViewCell]
    ld l, a
    ld h, 0
    add hl, hl
    add hl, hl
    ldh a, [hViewAngle + 1]
    add 16                      ; octant = (angle + 22.5 degrees) / 45 = bits 7-5
    ld b, a
    rlca
    rlca
    and 3                       ; byte: octant / 2
    add l
    ld l, a
    ld de, FogBudget
    add hl, de
    ld a, ASSETBANK
    ld [rROMB0], a
    ld a, [hl]
    bit 5, b                    ; odd octant: high nibble
    jr z, .lo
    swap a
.lo:
    and $0F
    ld b, a
    ld a, [wFogBias]
    add b
    bit 7, a
    jr z, .pos
    xor a
.pos:
    cp FOGMAX + 1
    jr c, FogSet
    ld a, FOGMAX
    ; fall through

; A = fog level: wFogLv, hFog, hHalf (the top level is the closest fog in 40-column mode)
FogSet:
    ld [wFogLv], a
    cp FOGMAX
    ld b, 0
    jr nz, .full
    inc b
.full:
    ld c, a
    ld a, b
    ldh [hHalf], a
    ld a, c
    add a
    ld l, a
    ld h, 0
    ld de, FogTab
    add hl, de
    ld a, [hl+]
    ldh [hFog], a
    ld a, [hl]
    ldh [hFog + 1], a
    ret

; ---------------------------------------------------------------- rest: progressive refinement
; Called before each render. If the render pose (hPX, hPY, hViewAngle, view cell) is the one
; last rendered, nothing in the view moved, so there is no need to render it again, unless:
;  * the player is at rest (no direction held, no predicted view): then each frame is
;    rendered with the fog one step farther out, up to off, and never back in. Moving again
;    (a new pose or a direction pressed) restores at once the level the governor had when
;    the player stopped, so the first moving frame is as fast as before;
;  * a door is moving, or has changed state since the last render.
; (Things do not move yet. When they do, a change of theirs must also force a render.)
; Returns carry set if this frame need not be rendered.
RestCheck:
    ld hl, wLastPose
    ld c, LOW(hPX)              ; hPX, hPY, hViewAngle: 6 bytes
    ld b, 6
.cmp:
    ldh a, [c]
    cp [hl]
    jr nz, .new
    inc hl
    inc c
    dec b
    jr nz, .cmp
    ld a, [wViewCell]
    cp [hl]
    jr nz, .new
    ld a, 1
    ld [wSame], a
    ld a, [wPad]
    and $F0                     ; a direction held: about to move (or pushing a wall)
    jr nz, .go
    ld a, [wPredOn]
    and a
    jr nz, .go
    ld a, [wStill]              ; at rest
    and a
    jr nz, .rest
    inc a
    ld [wStill], a
    ld a, [wFogLv]
    ld [wFogMv], a
.rest:
    ld a, [wFogLv]
    and a
    jr z, .doors
    dec a                       ; refine: one step out
    call FogSet
    jr .render
.go:
    call .moving
.doors:                         ; nothing to refine: render only if a door or thing changed
    ld a, [wThChg]
    and a
    jr nz, .render
    ld hl, wDoorSt
    ld de, wLastDoor
    ld b, NDOORS
.door:
    ld a, [de]
    cp [hl]
    jr nz, .render
    rra                         ; 1 opening, 3 closing
    jr c, .render
    inc hl
    inc de
    dec b
    jr nz, .door
    scf
    ret
.new:
    xor a
    ld [wSame], a
    call .moving
.render:                        ; remember what is rendered
    xor a
    ld [wThChg], a
    ld hl, wLastPose
    ld c, LOW(hPX)
    ld b, 6
.sp:
    ldh a, [c]
    ld [hl+], a
    inc c
    dec b
    jr nz, .sp
    ld a, [wViewCell]
    ld [hl], a
    ld hl, wDoorSt
    ld de, wLastDoor
    ld b, NDOORS
.sd:
    ld a, [hl+]
    ld [de], a
    inc de
    dec b
    jr nz, .sd
    and a                       ; carry clear: render
    ret
.moving:                        ; leaving rest: the governor's level again
    ld a, [wStill]
    and a
    ret z
    xor a
    ld [wStill], a
    ld [wFogRun], a
    ld a, [wFogMv]
    jp FogSet

FogTab:                         ; log2(distance) * 2048, biased by $8000
    dw $FFFF, $8000 + 21678, $8000 + 20480, $8000 + 19630   ; off, 1536, 1024, 768
    dw $8000 + 18432, $8000 + 17582, $8000 + 17582          ; 512, 384, 384 in 40 columns

; The view's tiles 0..239, in the $8800 addressing the BG uses: tiles 0-127 at $9000-$97FF,
; 128-239 at $8800-$8EFF (240-255 at $8F00 are the HUD's). $8000-$87FF is left to sprites.
; Per chunk of 1280 bytes: transfers of (source page offset, destination page, blocks - 1),
; then $FF.
DmaTab:
    db $00, $90, 79, $FF, 0, 0, 0     ; tiles 0-79
    db $05, $95, 47, $08, $88, 31, $FF ; tiles 80-127, 128-159
    db $0A, $8A, 79, $FF               ; tiles 160-239

; ---------------------------------------------------------------- VBlank: copy, flip, turn
VBlankISR:
    push af
    push bc
    push de
    push hl
    ld a, [wVbl]
    inc a
    ld [wVbl], a
    ldh a, [rLY]                ; a late interrupt (one that waited on a DI) may have
    sub 144                     ; missed most of VBlank: wait for the next one
    cp 4
    jp nc, .out
    ld a, [wPend]
    and a
    jp z, .turn
  IF PACE
    cp 4
    jr z, .ready                ; copied, waiting for its time
  ENDC
    ld a, [wBack]
    ldh [rVBK], a
    ldh a, [rSVBK]              ; buffer B is in WRAMX bank 3
    ld c, a
    ld a, BUF_BANK
    ldh [rSVBK], a
    ld a, [wPend]
    dec a                       ; chunk k = 0..2 of 1280 bytes: DmaTab + 7k
    ld b, a
    add a
    add a
    add a
    sub b
    add LOW(DmaTab)
    ld l, a
    adc HIGH(DmaTab)
    sub l
    ld h, a
.dma:
    ld a, [wPendBuf]
    add [hl]
    inc hl
    ldh [rHDMA1], a
    xor a
    ldh [rHDMA2], a
    ld a, [hl+]
    ldh [rHDMA3], a
    xor a
    ldh [rHDMA4], a
    ld a, [hl+]
    ldh [rHDMA5], a
    ld a, [hl]
    inc a
    jr nz, .dma
    ld a, c
    ldh [rSVBK], a
    ld a, [wPend]
    inc a
    ld [wPend], a
    cp 4
    jp nz, .turn
    call ReadT                  ; all copied
    call LatMeasure
  IF PACE
.ready:                         ; flip once the predicted time is less than half a VBlank away
    call ReadT
    ld a, [wPendT]
    ld b, a
    ld a, e
    sub b
    ld l, a
    ld a, [wPendT + 1]
    ld b, a
    ld a, d
    sbc b
    ld h, a
    ld de, PSLACK
    add hl, de
    ld a, [wPendTgt]
    ld b, a
    ld a, l
    sub b
    ld a, [wPendTgt + 1]
    ld b, a
    ld a, h
    sbc b
    jp c, .turn
    call ReadT
    ld a, e
    ld [wFlipT], a
    ld a, d
    ld [wFlipT + 1], a
    ld a, [wReadyT]
    ld [wPrevReady], a
    ld a, [wReadyT + 1]
    ld [wPrevReady + 1], a
  ENDC
    ; HUD, flip
    xor a
    ld [wPend], a
    ldh [rVBK], a
    ld bc, wHud
    ld hl, $9C00 + 2 * 32 + 5
    ld a, 4
    call .copy
    ld l, LOW(4 * 32 + 8)
    ld a, 4
    call .copy
    ld a, [wBack]
    and a
    ld a, LCDC_BASE
    jr z, .f0
    or LCDCF_BG9C00
.f0:
    ldh [rLCDC], a
    ld a, [wBack]
    xor 1
    ld [wBack], a
    ld a, [wPendAng]
    ld [wShownAng], a
    ld a, [wPendAng + 1]
    ld [wShownAng + 1], a
    ld a, [wPendSnap]
    ld b, a
    ld a, [wVbl]
    sub b
    ld [wLat], a
.turn:
    ldh a, [rLY]                ; sprites and the hurt palette, if there is time left
    sub 144
    cp 8
    call c, VBlankLate

    call ReadPad
    ld b, a
    ld a, [wPadPrev]            ; Select (newly pressed) toggles timewarp
    cpl
    and b
    ld c, a
    bit 2, a
    jr z, .nosel
    ld a, [wTW]
    xor 1
    ld [wTW], a
.nosel:
    bit 3, c                    ; Start (newly pressed) toggles the fog governor
    jr z, .nostart
    ld a, [wFogOn]
    xor 1
    ld [wFogOn], a
.nostart:
    ld a, b
    ld [wPadPrev], a
    call WeaponStep
    ld a, [wPadPrev]
    bit 0, a                    ; A held: Left/Right strafe instead
    jr nz, .scx
    ld de, TURN60
    bit 5, a
    jr nz, .add
    ld de, -TURN60
    bit 4, a
    jr z, .scx
.add:
    ld a, [wLiveAng]
    add e
    ld [wLiveAng], a
    ld a, [wLiveAng + 1]
    adc d
    ld [wLiveAng + 1], a
.scx:                           ; SCX = (shown - live) / 124, at most 32 pixels. A view column
                                ; turns by 130 BAM per pixel at the centre and 261 at the edges
                                ; (FOCAL 80 px); 124 fits the middle half of the view best
    xor a
    ld h, a
    ld a, [wTW]
    and a
    jr z, .set
    ld a, [wLiveAng]
    ld e, a
    ld a, [wLiveAng + 1]
    ld d, a
    ld a, [wShownAng]
    sub e
    ld l, a
    ld a, [wShownAng + 1]
    sbc d
    ld h, a
    bit 7, h
    jr nz, .neg
    ld a, l
    sub LOW(TWMAX)
    ld a, h
    sbc HIGH(TWMAX)
    jr c, .mul
    ld hl, TWMAX
    jr .mul
.neg:
    ld a, l
    add LOW(TWMAX)
    ld a, h
    adc HIGH(TWMAX)
    bit 7, a
    jr z, .mul
    ld hl, -TWMAX
.mul:                           ; SCX = (d + d/32 + 64) / 128 = d / 124, rounded
    ld d, h
    ld e, l
    REPT 5
    sra d
    rr e
    ENDR
    add hl, de
    ld de, 64                   ; round to the nearest pixel
    add hl, de
    ld a, l
    rla
    ld a, h
    rla
    jr .set2
.set:
    ld a, h
.set2:
    ldh [rSCX], a
.out:
    call wMusic
    pop hl
    pop de
    pop bc
    pop af
    reti
.copy:                          ; A bytes from [BC] to [HL]
    push af
    ld a, [bc]
    inc bc
    ld [hl+], a
    pop af
    dec a
    jr nz, .copy
    ret

; In VBlank with at least 2 lines left: OAM DMA if the shadow changed, the red palette.
VBlankLate:
    ld a, [wWDma]
    and a
    jr z, .pal
    xor a
    ld [wWDma], a
    ldh a, [rSVBK]
    ld c, a
    ld a, WBANK
    ldh [rSVBK], a
    call hOamDma
    ld a, c
    ldh [rSVBK], a
.pal:
    ld a, [wRed]
    and a
    jr z, .off
    dec a
    ld [wRed], a
    ld a, [wRedOn]
    and a
    ret nz
    inc a
    ld hl, RedPal
    jr .set
.off:
    ld a, [wRedOn]
    and a
    ret z
    xor a
    ld hl, Palettes
.set:
    ld [wRedOn], a
    ld a, BCPSF_AUTOINC
    ldh [rBCPS], a
    ld b, 8
.c: ld a, [hl+]
    ldh [rBCPD], a
    dec b
    jr nz, .c
    ret

; ---------------------------------------------------------------- input and movement
ReadPad:
    ld a, $20                   ; direction keys
    ldh [rP1], a
    ldh a, [rP1]
    ldh a, [rP1]
    cpl
    and $0F
    swap a
    ld b, a
    ld a, $10                   ; buttons
    ldh [rP1], a
    ldh a, [rP1]
    ldh a, [rP1]
    ldh a, [rP1]
    ldh a, [rP1]
    cpl
    and $0F
    or b
    ld [wPad], a
    ld b, a
    ld a, $30
    ldh [rP1], a
    ld a, b
    ret

; The move: every tick since the last frame (up to MAXTICKS), in steps of at most 3 ticks so
; that no step is longer than the longest one TryMove was made for (RUN * 3).
UpdatePlayer:
    xor a
    ld [wCoasting], a
    ld [wUsedLat], a
    ld [wUsedLat + 1], a
    ld a, [wLastT]
    ld b, a
    ld a, [wSnapT + 1]          ; the tick count at the snapshot (ReadT)
    ld [wLastT], a
    sub b
    cp 32
    jr c, .raw
    ld a, 31
.raw:
    ld [wDoorDt], a             ; doors keep real time
    cp MAXTICKS + 1             ; a long stall (a quarter second) is not made up
    jr c, .dt
    ld a, MAXTICKS
.dt:
    ld [wTLeft], a
    ld a, [wPad]
    and MOVEBITS
    ld [wMovePad], a
    call HasMove
    jr nz, .move
    ; released: the player walks on until it reaches the view last predicted (wCoast units)
    ld a, [wCoast]
    and a
    jp z, StopView
    ld a, [wCoastPad]
    ld [wMovePad], a
    ld a, 1
    ld [wCoasting], a
    jr .step
.move:
    xor a
    ld [wCoast], a
.step:
    ld a, [wTLeft]
    and a
    jp z, Predict               ; no tick since the last frame: predict from where it is
    cp 4
    jr c, .n
    ld a, 3
.n: ld b, a
    ld a, [wTLeft]
    sub b
    ld [wTLeft], a
    ld c, WALK
    ld a, [wMovePad]
    bit 1, a
    jr z, .walk
    ld c, RUN
.walk:
    xor a
.d: add c
    dec b
    jr nz, .d
    ld b, a
    ld a, [wCoasting]
    and a
    ld a, b
    jr z, .dist
    ld a, [wCoast]              ; coasting: no further than the view
    sub b
    jr nc, .left
    ld a, [wCoast]              ; the last of the coast
    ld b, a
    xor a
    ld [wTLeft], a
.left:
    ld [wCoast], a
    ld a, b
    and a
    jp z, Predict
.dist:
    ld [wDist], a
    call Velocity
    ld hl, wPosX
    ld de, wNPX
    ld bc, wDx
    call Add24
    ld hl, wPosY
    ld de, wNPY
    ld bc, wDy
    call Add24
    ; try the full move, then each axis alone (sliding along walls)
    ld hl, wNPX + 1
    ld de, wNPY + 1
    call TryAtP
    ld b, 0
    jr nc, .both
    ld hl, wNPX + 1
    ld de, wPosY + 1
    call TryAtP
    ld b, 1
    jr nc, .xonly
    ld hl, wPosX + 1
    ld de, wNPY + 1
    call TryAtP
    jp c, StopView
    ld hl, wNPY
    ld de, wPosY
    call Copy3
    ld b, 2
    jr .commit
.both:
    ld hl, wNPY
    ld de, wPosY
    call Copy3
.xonly:
    ld hl, wNPX
    ld de, wPosX
    call Copy3
.commit:
    ld a, b
    ld [wMoveAx], a
    ld a, [wNearP]
    ld [wNearR], a
    ld a, [wNCell]
    ldh [hCell], a
    jp .step

; A = pad bits: NZ if they ask for a move (Up or Down, or A with Left or Right; not both of a pair)
HasMove:
    ld b, a
    and %11000000
    jr z, .s
    cp %11000000
    ret nz
.s: bit 0, b
    ret z
    ld a, b
    and %00110000
    ret z
    cp %00110000
    ret

; ---------------------------------------------------------------- movement prediction
; Render from where the player will be when this frame is shown: the real position plus the
; move held now, continued for the time from the last tick to the display: the tick fraction
; at the snapshot (wFrac) plus the expected snapshot-to-display time (wLatT, 1/256 tick).
; Along the axis the move slid on, if it slid. While coasting, the view is where the coast
; ends. The predicted point is checked with TryMove like a real move, which also finds its
; cell. If it is blocked (a wall within reach), half the distance is tried, down to 8 units;
; then the last predicted view is kept while it is still ahead of the player; else the real
; position is shown. The game itself (collision,
; pickups, doors, the exit) only ever uses the real position, wPosX, wPosY and hCell.
Predict:
    ld a, [wCoasting]
    and a
    jr z, .lat
    ld a, [wCoast]
    jr .dist
.lat:
    ld a, [wLatT]
    ld [wUsedLat], a
    ld e, a
    ld a, [wLatT + 1]
    ld [wUsedLat + 1], a
    ld d, a
    ld a, [wFrac]
    add e
    ld e, a
    jr nc, .nc
    inc d
.nc:
    ld a, d
    cp 7                        ; 7 ticks or more: beyond MAXPRED anyway
    jr nc, .cap
    ld h, d
    ld l, e
    add hl, hl
    add hl, hl
    add hl, hl
    add hl, de                  ; walk: 9 units per tick
    ld a, h
    ld b, a
    ld a, [wMovePad]
    bit 1, a
    ld a, b
    jr z, .walk
    add a                       ; running: twice as far
    jr c, .cap
.walk:
    cp MAXPRED + 1
    jr c, .dist
.cap:
    ld a, MAXPRED
.dist:
    and a
    jp z, RealView
    ld [wDist], a
    ld [wPDist], a
    call Velocity
    ld a, [wMoveAx]             ; a slide continues along its axis only
    and a
    jr z, .p
    ld hl, wDy                  ; moved along x only: no dy
    dec a
    jr z, .z
    ld hl, wDx                  ; along y only: no dx
.z: xor a
    ld [hl+], a
    ld [hl], a
.p: ld hl, wPosX
    ld de, wNPX
    ld bc, wDx
    call Add24
    ld hl, wPosY
    ld de, wNPY
    ld bc, wDy
    call Add24
    ld a, [wBump]               ; a predicted bump must not open a door
    push af
    ld hl, wNPX + 1
    ld de, wNPY + 1
    call TryAtP
    pop hl
    ld a, h
    ld [wBump], a
    jr c, .blocked
    ld a, 1
    ld [wPredOn], a
    ld a, [wPDist]              ; on release, the player walks on to here
    ld [wCoast], a
    ld a, [wMovePad]
    ld [wCoastPad], a
    ld a, [wNCell]
    ld [wViewCell], a
    ld a, [wNearP]
    and a
    jp nz, NudgeAt
    jp SetView
.blocked:
    ld a, [wPDist]              ; a wall or a step within reach: try half as far
    cp 16
    jr c, .short
    srl a
    jp .dist
.short:
    ld a, [wPredOn]
    and a
    jr z, RealView
    ; keep the last predicted view while the player has not caught up with it: on the
    ; prediction's main axis, the view is still on the far side of the player
    ld a, [wDx + 1]
    ld b, a
    bit 7, a
    jr z, .ax
    cpl
.ax:
    ld c, a                     ; ~|dx|
    ld a, [wDy + 1]
    bit 7, a
    jr z, .ay
    cpl
.ay:
    cp c
    jr c, .onx
    ld a, [wDy + 1]
    ld b, a
    ld hl, wPosY + 1
    ldh a, [hPY]
    ld e, a
    ldh a, [hPY + 1]
    jr .cmp
.onx:
    ld hl, wPosX + 1
    ldh a, [hPX]
    ld e, a
    ldh a, [hPX + 1]
.cmp:
    ld d, a                     ; DE = view - player on that axis, B = the move's sign
    ld a, e
    sub [hl]
    ld e, a
    inc hl
    ld a, d
    sbc [hl]
    ld d, a
    or e
    jr z, RealView
    ld a, d
    xor b
    bit 7, a
    jr nz, RealView             ; the player has passed it
    ; same sign: keep the view
    ; ... and on release walk on by that much (at most MAXPRED)
    bit 7, d
    jr z, .abs
    xor a
    sub e
    ld e, a
    ld a, 0
    sbc d
    ld d, a
.abs:
    ld a, d
    and a
    ld a, e
    jr nz, .big
    cp MAXPRED + 1
    jr c, .keep
.big:
    ld a, MAXPRED
.keep:
    ld [wCoast], a
    ld a, [wMovePad]
    ld [wCoastPad], a
    ret

; Show the real position (in hCell). wNearR: is it within NEAR of a portal line?
RealView:
    xor a
    ld [wPredOn], a
    ld [wCoast], a
    ldh a, [hCell]
    ld [wViewCell], a
    ld a, [wNearR]
    and a
    jp nz, NudgeView
    ld a, [wPosX + 1]
    ld [wNX], a
    ld a, [wPosX + 2]
    ld [wNX + 1], a
    ld a, [wPosY + 1]
    ld [wNY], a
    ld a, [wPosY + 2]
    ld [wNY + 1], a
    ; fall through

; hPX, hPY = wNX, wNY
SetView:
    ld a, [wNX]
    ldh [hPX], a
    ld a, [wNX + 1]
    ldh [hPX + 1], a
    ld a, [wNY]
    ldh [hPY], a
    ld a, [wNY + 1]
    ldh [hPY + 1], a
    ret

; The player did not move (no move held, or blocked): show the real position again.
StopView:
    xor a
    ld [wCoast], a
    ld [wMoveAx], a
    ld a, [wPredOn]
    and a
    ret z
    xor a
    ld [wPredOn], a
    ldh a, [hCell]
    ld [wViewCell], a
    jp NudgeView

; wDx, wDy = the move the pad bits wMovePad ask for, wDist units in each direction pressed (8.8).
Velocity:
    xor a
    ld [wDx], a
    ld [wDx + 1], a
    ld [wDy], a
    ld [wDy + 1], a
    ld a, [wMovePad]            ; (turning happens in the VBlank handler)
    bit 0, a
    jr z, .fwd
    bit 5, a
    jr z, .sr
    ldh a, [hViewAngle + 1]
    add 64
    call AddMove
.sr:
    ld a, [wMovePad]
    bit 4, a
    jr z, .fwd
    ldh a, [hViewAngle + 1]
    sub 64
    call AddMove
.fwd:
    ld a, [wMovePad]
    bit 6, a
    jr z, .back
    ldh a, [hViewAngle + 1]
    call AddMove
.back:
    ld a, [wMovePad]
    bit 7, a
    ret z
    ldh a, [hViewAngle + 1]
    add 128
    jp AddMove

; A = direction (256 steps): wDx += cos * wDist, wDy += sin * wDist (8.8)
AddMove:
    push af
    add 64
    call SinMul
    ld a, [wDx]
    add l
    ld [wDx], a
    ld a, [wDx + 1]
    adc h
    ld [wDx + 1], a
    pop af
    call SinMul
    ld a, [wDy]
    add l
    ld [wDy], a
    ld a, [wDy + 1]
    adc h
    ld [wDy + 1], a
    ret

SinMul:                         ; HL = SinTab[A] * wDist
    ld l, a
    ld h, 0
    add hl, hl
    ld de, SinTab
    add hl, de
    ld a, [hl+]
    ld c, a
    ld b, [hl]
    ld a, [wDist]
    ld e, a
    ld d, 0
    jp MulS16

; [DE] (3 bytes) = [HL] (3 bytes) + sign-extended [BC] (2 bytes)
Add24:
    inc bc
    ld a, [bc]
    dec bc
    rla
    sbc a
    push af                     ; sign extension
    ld a, [bc]
    add [hl]
    ld [de], a
    inc bc
    inc hl
    inc de
    ld a, [bc]
    adc [hl]
    ld [de], a
    inc hl
    inc de
    pop bc                      ; B = extension (POP AF would lose the carry, POP BC keeps it)
    ld a, b
    adc [hl]
    ld [de], a
    ret

Copy3:                          ; [DE] = [HL], 3 bytes
    ld a, [hl+]
    ld [de], a
    inc de
    ld a, [hl+]
    ld [de], a
    inc de
    ld a, [hl]
    ld [de], a
    ret

; Try the integer position [HL], [DE] (2 bytes each).
TryAt:
    ld a, [hl+]
    ld [wNX], a
    ld a, [hl]
    ld [wNX + 1], a
    ld a, [de]
    ld [wNY], a
    inc de
    ld a, [de]
    ld [wNY + 1], a
    ; fall through

; Is (wNX, wNY) a legal position, starting from cell hCell? Carry clear: yes, and wNCell
; is its cell. Per cell, first the passable portals: beyond one, continue in the neighbour.
; Then the blocking lines (walls, shut doors): the point must not be beyond one, nor within
; RADIUS of it, cross(b - a, p - a) + T > 0, except that an axis-aligned line only counts
; alongside its segment (extended by RADIUS), so that a wall does not block the portal that
; continues it in a straight line.
TryMove::
    ldh a, [hCell]
    ld [wNCell], a
    ld a, 8
    ld [wIter], a
.cell:
    xor a
    ld [wNearP], a
    dec a
    ld [wFallC], a
    call CellPieces
.ppiece:
    ld a, [wCnt]
    and a
    jr z, .pend
    dec a
    ld [wCnt], a
    call RecFlags
    bit 0, [hl]
    jr z, .pnext
    bit 6, [hl]
    jr z, .popen
    call DoorShut
    jr nz, .pshut               ; a shut door is a wall: second pass
.popen:
    call RecHL
    call Cross
    bit 7, d
    jr nz, .pnear
    ld a, d
    or e
    or b
    or c
    jr z, .pnear
    inc hl                      ; beyond a passable portal: continue in the neighbour if the
    inc hl                      ; point is also within the portal's extent (collinear pieces
    ld a, [hl]                  ; share the line); else remember the first one crossed
    ld [wPNbr], a
    call Within
    ld a, [wPNbr]
    jr c, .take
    ld a, [wFallC]
    inc a
    jr nz, .pnext
    ld a, [wPNbr]
    ld [wFallC], a
    jr .pnext
.pend:
    ld a, [wFallC]              ; no portal holds the point: take the first one crossed
    cp $FF
    jr z, .walls
.take:
    ld [wNCell], a
    ld a, [wIter]
    dec a
    ld [wIter], a
    jr nz, .cell
    scf
    ret
.pshut:
    call RecHL
    call Cross
.pnear:                         ; wNearP = 1 if NudgeAt would step the point off this line
    ld a, [wAx]                 ; (the same test: closer than NEAR)
    and a
    jr z, .pt
    ld hl, NearT
.pt:call AddT
    bit 7, d
    jr nz, .pnext
    ld a, d
    or e
    or b
    or c
    jr z, .pnext
    ld a, 1
    ld [wNearP], a
.pnext:
    call NextRec
    jp .ppiece
.walls:
    call CellPieces
.wpiece:
    ld a, [wCnt]
    and a
    ret z                       ; clear of every line: legal (carry clear)
    dec a
    ld [wCnt], a
    xor a
    ld [wDoorHit], a
    call RecFlags
    bit 0, [hl]
    jr z, .wall
    bit 6, [hl]
    jr z, .wnext                ; an open portal: done in the first pass
    call DoorShut
    jr z, .wnext
    ld [wDoorHit], a            ; a shut door
.wall:
    call RecHL
    call Cross
    bit 7, d
    jr nz, .near
    ld a, d
    or e
    or b
    or c
    jr nz, .blocked             ; beyond the line
.near:
    ld a, [wAx]
    and a
    jr z, .t
    ld hl, RadiusT
.t: call AddT
    bit 7, d
    jr nz, .wnext
    ld a, d
    or e
    or b
    or c
    jr z, .wnext
    ld a, [wAx]                 ; within RADIUS of the line
    and a
    jr z, .blocked
    call Alongside
    jr nc, .wnext
.blocked:
    ld a, [wDoorHit]            ; walking into a shut door opens it
    and a
    jr z, .b
    ld [wBump], a
.b: scf
    ret
.wnext:
    call NextRec
    jr .wpiece

; HL = wRec
RecHL:
    ld a, [wRec]
    ld l, a
    ld a, [wRec + 1]
    ld h, a
    ret

; HL = wRec + 11, the record's flags
RecFlags:
    ld a, [wRec]
    add 11
    ld l, a
    ld a, [wRec + 1]
    adc 0
    ld h, a
    ret

; Axis-aligned record wRec: carry set if the point's coordinate along the line, t (from a),
; is within RADIUS of the segment [0, d]: -RADIUS < t < d + RADIUS (d made positive).
Alongside:
    call RecFlags
    ld b, [hl]
    call RecHL
    ld de, wNY                  ; vertical: along y, from ay with dy
    bit 3, b
    jr z, .h
    inc hl
    inc hl
    jr .g
.h: ld de, wNX                  ; horizontal: along x, from ax with dx
.g: ld a, [de]
    sub [hl]
    ld c, a
    inc de
    inc hl
    ld a, [de]
    sbc [hl]
    ld b, a                     ; BC = t
    inc hl
    inc hl
    inc hl
    ld a, [hl+]
    ld e, a
    ld d, [hl]                  ; DE = d
    bit 7, d
    jr z, .pos
    xor a
    sub c
    ld c, a
    ld a, 0
    sbc b
    ld b, a
    xor a
    sub e
    ld e, a
    ld a, 0
    sbc d
    ld d, a
.pos:
    ld hl, RADIUS
    add hl, bc                  ; t + R must be > 0
    bit 7, h
    jr nz, .no
    ld a, h
    or l
    jr z, .no
    ld b, h
    ld c, l
    ld hl, 2 * RADIUS
    add hl, de                  ; and below d + 2R
    ld a, c
    sub l
    ld a, b
    sbc h
    ret
.no:
    and a
    ret

; Record wRec: carry set if the point's coordinate along the line's major axis lies within the
; segment's: 0 <= t <= d, with t from a and d = dx or dy, both made positive.
Within:
    call RecHL
    inc hl
    inc hl
    inc hl
    inc hl
    ld a, [hl+]
    ld c, a
    ld a, [hl+]
    ld b, a                     ; BC = dx
    ld a, [hl+]
    ld e, a
    ld d, [hl]                  ; DE = dy
    bit 7, b                    ; |dx| -> BC, |dy| -> DE
    jr z, .px
    xor a
    sub c
    ld c, a
    ld a, 0
    sbc b
    ld b, a
.px:bit 7, d
    jr z, .py
    xor a
    sub e
    ld e, a
    ld a, 0
    sbc d
    ld d, a
.py:ld a, c                     ; |dx| >= |dy|: along x
    sub e
    ld a, b
    sbc d
    call RecHL
    ld de, wNX
    jr nc, .g
    inc hl
    inc hl
    ld de, wNY
.g: ld a, [de]
    sub [hl]
    ld c, a
    inc de
    inc hl
    ld a, [de]
    sbc [hl]
    ld b, a                     ; BC = t
    inc hl
    inc hl
    inc hl
    ld a, [hl+]
    ld e, a
    ld d, [hl]                  ; DE = d
    bit 7, d
    jr z, .pos
    xor a
    sub c
    ld c, a
    ld a, 0
    sbc b
    ld b, a
    xor a
    sub e
    ld e, a
    ld a, 0
    sbc d
    ld d, a
.pos:
    bit 7, b
    jr nz, .no                  ; t < 0
    ld a, e                     ; carry iff t <= d, i.e. d - t >= 0: compute t - (d + 1)
    add 1
    ld l, a
    ld a, d
    adc 0
    ld h, a
    ld a, c
    sub l
    ld a, b
    sbc h
    ret
.no:
    and a
    ret

; The render position: (hPX, hPY) = the player's, stepped until it is at least NEAR units
; inside cell hCell from every passable portal line (two passes over the cell's pieces).
NudgeView:
    ld a, [wPosX + 1]
    ld [wNX], a
    ld a, [wPosX + 2]
    ld [wNX + 1], a
    ld a, [wPosY + 1]
    ld [wNY], a
    ld a, [wPosY + 2]
    ld [wNY + 1], a
    ldh a, [hCell]
    ld [wNCell], a
    ; fall through
; ... from (wNX, wNY) in cell wNCell instead.
NudgeAt:
    ld a, 2
    ld [wPass], a
.pass:
    xor a
    ld [wPushed], a
    call CellPieces
.piece:
    ld a, [wCnt]
    and a
    jr z, .endpass
    dec a
    ld [wCnt], a
    ld a, 8
    ld [wIter], a
.again:
    ld a, [wRec]
    ld l, a
    ld a, [wRec + 1]
    ld h, a
    ld de, 11
    add hl, de
    bit 0, [hl]
    jr z, .next                 ; blocking lines are at least RADIUS away already
    ld a, [wRec]
    ld l, a
    ld a, [wRec + 1]
    ld h, a
    call Cross
    push hl
    ld a, [wAx]
    and a
    jr z, .t
    ld hl, NearT
.t: call AddT
    pop hl
    bit 7, d
    jr nz, .next
    ld a, d
    or e
    or b
    or c
    jr z, .next
    inc hl                      ; closer than NEAR: one unit step inwards
    inc hl
    inc hl
    ld a, [hl]
    rra
    and 3
    ld hl, wNX
    cp 2
    jr c, .x
    ld hl, wNY
.x: rra
    jr c, .minus
    inc [hl]
    jr nz, .stepped
    inc hl
    inc [hl]
    jr .stepped
.minus:
    ld a, [hl]
    sub 1
    ld [hl+], a
    jr nc, .stepped
    dec [hl]
.stepped:
    ld a, 1
    ld [wPushed], a
    ld a, [wIter]
    dec a
    ld [wIter], a
    jr nz, .again
.next:
    call NextRec
    jr .piece
.endpass:
    ld a, [wPushed]             ; a second pass only if this one moved the view
    and a
    jr z, .done
    ld a, [wPass]
    dec a
    ld [wPass], a
    jp nz, .pass
.done:
    ld a, [wNX]
    ldh [hPX], a
    ld a, [wNX + 1]
    ldh [hPX + 1], a
    ld a, [wNY]
    ldh [hPY], a
    ld a, [wNY + 1]
    ldh [hPY + 1], a
    ret

; HL = record + 11 (flags) of a door portal, COLBANK mapped. NZ if the door is shut, and then
; A = its slot + 1. Keeps BC, DE, HL.
DoorShut:
    push hl
    push de
    ld a, [hl-]
    ld e, [hl]                  ; neighbour cell
    bit 7, a
    jr nz, .cell
    ld a, [wNCell]
    ld e, a
.cell:
    ld l, e
    ld h, 0
    add hl, hl
    add hl, hl
    inc hl
    ld a, h
    add $40
    ld h, a
    ld a, [hl]                  ; door slot + 1 of that cell's sector
    ld e, a
    add LOW(wDoorPass) - 1
    ld l, a
    ld h, HIGH(wDoorPass)
    ld a, [hl]
    and a
    jr nz, .open
    ld a, e
    or a
    pop de
    pop hl
    ret
.open:
    xor a
    pop de
    pop hl
    ret

; ---------------------------------------------------------------- level clock and exit
; Count real time; carry set if the player is at the exit switch.
LevelClock:
    ld a, [wDoorDt]
    ld b, a
    ld a, [wTimeT]
    add b
.s: cp 32
    jr c, .t
    sub 32
    ld hl, wTimeS
    inc [hl]
    jr nz, .s
    inc hl
    inc [hl]
    jr .s
.t: ld [wTimeT], a
    ld a, [wPosX + 1]           ; x - EXIT_X0 < EXIT_W (unsigned)
    sub LOW(EXIT_X0)
    ld c, a
    ld a, [wPosX + 2]
    sbc HIGH(EXIT_X0)
    jr nz, .no
    ld a, c
    cp EXIT_W
    ret nc
    ld a, [wPosY + 1]           ; y - EXIT_Y0 < EXIT_H
    sub LOW(EXIT_Y0)
    ld c, a
    ld a, [wPosY + 2]
    sbc HIGH(EXIT_Y0)
    jr nz, .no
    ld a, c
    cp EXIT_H
    ret
.no:
    and a                       ; not there: carry clear
    ret

; Level done: the code is in ASSETBANK
Complete:
    ld a, ASSETBANK
    ld [rROMB0], a
    jp CompleteFar


; A = 0..99 -> A = tens digit tile, B = ones digit tile
TwoDigits:
    ld b, -1
.t: inc b
    sub 10
    jr nc, .t
    add 10 + T_ZERO
    ld c, a
    ld a, b
    add T_ZERO
    ld b, c
    ret

; ---------------------------------------------------------------- doors
; Doors start closed. Walking into one opens it; it stays open DOORWAIT ticks, then closes,
; reopening instead if the player would be inside it once it is too low to pass.
InitDoors:
    ld hl, DoorTab
    ld de, wDoorC
    ld b, NDOORS
.c: ld a, [hl+]
    ld [de], a
    inc de
    ld a, [hl+]
    ld [de], a
    inc de
    inc hl
    inc hl
    dec b
    jr nz, .c
    ld hl, wDoorSt
    ld b, wBump + 1 - wDoorSt
    xor a
.z: ld [hl+], a
    dec b
    jr nz, .z
    ret

UpdateDoors:
    ld a, [wBump]               ; a closed or closing door that was walked into opens
    call BumpDoor
    xor a
    ld [wBump], a
.door:
    push af
    call DoorStep
    pop af
    inc a
    cp NDOORS
    jr nz, .door
    ret

; A = door slot + 1, 0 for none: that door opens if closed or closing.
BumpDoor:
    and a
    ret z
    dec a
    ld [wDSlot], a
    ld a, LOW(wDoorSt)
    call DoorVar
    ld a, [hl]
    and a
    jr z, .open
    cp 3
    ret nz
.open:
    ld [hl], 1
    ld a, SFX_DOOR
    jp Sfx

; A = door slot: advance its state by wDoorDt ticks; update its passable flag.
DoorStep:
    ld [wDSlot], a
    add a
    add a
    ld l, a
    ld h, 0
    ld de, DoorTab
    add hl, de
    ld a, [hl+]
    ld [wDShut], a
    ld a, [hl+]
    ld [wDShut + 1], a
    ld a, [hl+]
    ld [wDOpen], a
    ld a, [hl]
    ld [wDOpen + 1], a
    call DoorCPtr
    ld a, [hl+]
    ld e, a
    ld d, [hl]                  ; DE = ceiling
    ld a, LOW(wDoorSt)
    call DoorVar
    ld a, [hl]
    dec a
    jr z, .opening
    dec a
    jr z, .open
    dec a
    jr z, .closing
    jp .pass
.opening:
    ld a, [wDoorDt]
    add a
    add e
    ld e, a
    ld a, d
    adc 0
    ld d, a
    ld a, [wDOpen]
    ld c, a
    ld a, [wDOpen + 1]
    ld b, a
    ld a, e
    sub c
    ld a, d
    sbc b
    bit 7, a
    jp nz, .store
    ld e, c                     ; fully open: wait
    ld d, b
    ld [hl], 2
    ld a, LOW(wDoorTm)
    call DoorVar
    ld [hl], DOORWAIT
    jr .store
.open:
    ld a, LOW(wDoorTm)
    call DoorVar
    ld a, [wDoorDt]
    ld b, a
    ld a, [hl]
    sub b
    ld [hl], a
    jr z, .toclose
    jr nc, .pass
.toclose:
    ld a, LOW(wDoorSt)
    call DoorVar
    ld [hl], 3
    jr .pass
.closing:
    ld a, [wDoorDt]
    add a
    ld c, a
    ld a, e
    sub c
    ld e, a
    ld a, d
    sbc 0
    ld d, a
    ld a, [wDShut]
    ld c, a
    ld a, [wDShut + 1]
    ld b, a
    ld a, e
    sub c
    ld a, d
    sbc b
    bit 7, a
    jr z, .above
    ld e, c
    ld d, b
.above:
    call Passable
    and a
    jr nz, .store               ; still passable
    ld a, LOW(wDoorPass)
    call DoorVar
    ld a, [hl]
    and a
    jr z, .shutting             ; already too low: the player was clear
    ld [hl], 0                  ; would become impassable: is the player in the way?
    push de
    ld hl, wPosX + 1
    ld de, wPosY + 1
    call TryAt
    pop de
    ld a, 0
    ld [wBump], a
    jr nc, .shutting
    ld a, LOW(wDoorSt)          ; yes: open again
    call DoorVar
    ld [hl], 1
    jr .pass
.shutting:
    ld a, [wDShut]
    cp e
    jr nz, .store
    ld a, [wDShut + 1]
    cp d
    jr nz, .store
    ld a, LOW(wDoorSt)
    call DoorVar
    ld [hl], 0
.store:
    call DoorCPtr
    ld a, e
    ld [hl+], a
    ld [hl], d
.pass:
    call DoorCPtr
    ld a, [hl+]
    ld e, a
    ld d, [hl]
    call Passable
    push af
    ld a, LOW(wDoorPass)
    call DoorVar
    pop af
    ld [hl], a
    ret

; DE = ceiling of door wDSlot -> A = 1 if the gap under it is at least HEIGHT.
Passable:
    ld a, [wDShut]
    ld c, a
    ld a, [wDShut + 1]
    ld b, a
    ld a, e
    sub c
    ld c, a
    ld a, d
    sbc b
    jr nz, .no                  ; negative, or far above (doors are lower than 256)
    ld a, c
    cp HEIGHT
    ld a, 0
    ret c
    inc a
    ret
.no:
    xor a
    ret

; HL = wDoorC entry of door wDSlot
DoorCPtr:
    ld a, [wDSlot]
    add a
    add LOW(wDoorC)
    ld l, a
    ld h, HIGH(wDoorC)
    ret

; A = low byte of a per-door table in $B0xx -> HL = its entry for door wDSlot. Uses B.
DoorVar:
    ld b, a
    ld a, [wDSlot]
    add b
    ld l, a
    ld h, HIGH(wDoorSt)
    ret

DoorTab:
    DOORTAB

; Map COLBANK; wCnt = pieces of cell wNCell, wRec and HL = its first record.
CellPieces:
    ld a, COLBANK
    ld [rROMB0], a
    ld a, [wNCell]
    ld l, a
    ld h, 0
    add hl, hl
    add hl, hl
    ld a, h
    add $40
    ld h, a
    ld a, [hl+]
    ld [wCnt], a
    inc hl
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    ld a, l
    ld [wRec], a
    ld a, h
    ld [wRec + 1], a
    ret

; wRec += 12; HL = wRec
NextRec:
    ld a, [wRec]
    add 12
    ld [wRec], a
    ld l, a
    ld a, [wRec + 1]
    adc 0
    ld [wRec + 1], a
    ld h, a
    ret

RadiusT: dw RADIUS
NearT:   dw NEAR

; HL = wRec = record: DE:BC = cross(b - a, (wNX, wNY) - a); HL = record + 8 (T).
; Axis-aligned lines (wAx = 1) return minus the inward distance instead, to be compared
; with RADIUS or NEAR rather than T: the same test divided by the line's length.
Cross:
    push hl
    ld de, 11
    add hl, de
    ld b, [hl]
    pop hl
    ld a, b
    and %00011000
    jr z, .general
    ld a, 1
    ld [wAx], a
    ld de, wNX
    bit 3, b
    jr nz, .v
    inc hl
    inc hl
    ld de, wNY
.v: ld a, [de]                  ; diff = coordinate - line
    sub [hl]
    ld c, a
    inc de
    inc hl
    ld a, [de]
    sbc [hl]
    ld d, a
    bit 5, b                    ; result = -inward distance
    jr z, .pos
    xor a
    sub c
    ld c, a
    ld a, 0
    sbc d
    ld d, a
.pos:
    ld b, d
    ld a, d
    rla
    sbc a
    ld d, a
    ld e, a
    ld a, [wRec]
    add 8
    ld l, a
    ld a, [wRec + 1]
    adc 0
    ld h, a
    ret
.general:
    xor a
    ld [wAx], a
    ld a, [wNX]                 ; ex = x - ax
    sub [hl]
    ld [wEx], a
    inc hl
    ld a, [wNX + 1]
    sbc [hl]
    ld [wEx + 1], a
    inc hl
    ld a, [wNY]                 ; ey = y - ay
    sub [hl]
    ld [wEy], a
    inc hl
    ld a, [wNY + 1]
    sbc [hl]
    ld [wEy + 1], a
    inc hl
    ld a, [hl+]                 ; dx * ey
    ld c, a
    ld a, [hl+]
    ld b, a
    push hl
    ld a, [wEy]
    ld e, a
    ld a, [wEy + 1]
    ld d, a
    call MulS16
    ld a, l
    ld [wP1], a
    ld a, h
    ld [wP1 + 1], a
    ld a, e
    ld [wP1 + 2], a
    ld a, d
    ld [wP1 + 3], a
    pop hl
    ld a, [hl+]                 ; dy * ex
    ld c, a
    ld a, [hl+]
    ld b, a
    push hl
    ld a, [wEx]
    ld e, a
    ld a, [wEx + 1]
    ld d, a
    call MulS16
    ld a, [wP1]
    sub l
    ld c, a
    ld a, [wP1 + 1]
    sbc h
    ld b, a
    ld a, [wP1 + 2]
    sbc e
    ld e, a
    ld a, [wP1 + 3]
    sbc d
    ld d, a
    pop hl
    ret

; DE:BC += [HL] (16 bits, unsigned); HL += 1
AddT:
    ld a, c
    add [hl]
    ld c, a
    inc hl
    ld a, b
    adc [hl]
    ld b, a
    ld a, e
    adc 0
    ld e, a
    ld a, d
    adc 0
    ld d, a
    ret

; DE:HL = BC * DE, signed 16 x 16 -> 32
MulS16::
    ld a, b
    xor d
    push af                     ; sign of the product in bit 7
    bit 7, b
    jr z, .bpos
    xor a
    sub c
    ld c, a
    ld a, 0
    sbc b
    ld b, a
.bpos:
    bit 7, d
    jr z, .dpos
    xor a
    sub e
    ld e, a
    ld a, 0
    sbc d
    ld d, a
.dpos:
    ld hl, 0
    ld a, 16
.loop:
    add hl, hl
    rl e
    rl d
    jr nc, .skip
    add hl, bc
    jr nc, .skip
    inc de
.skip:
    dec a
    jr nz, .loop
    pop af
    bit 7, a
    ret z
    xor a
    sub l
    ld l, a
    ld a, 0
    sbc h
    ld h, a
    ld a, 0
    sbc e
    ld e, a
    ld a, 0
    sbc d
    ld d, a
    ret

; ---------------------------------------------------------------- HUD
UpdateHud:
    ld a, [wFrames]
    inc a
    ld [wFrames], a
    ld a, [wFpsT]
    ld b, a
    ld a, [wTicks]
    sub b
    cp 64
    jr c, .pos
    ld a, [wTicks]              ; every 2 s: fps = frames / 2, shown as dd.d
    ld [wFpsT], a
    ld a, [wFrames]
    ld l, a
    ld h, 0
    ld d, h
    ld e, l
    add hl, hl
    add hl, hl
    add hl, de                  ; frames * 5 = fps * 10
    xor a
    ld [wFrames], a
    ld de, wHud
    ld bc, -100
    call DecDigit
    ld bc, -10
    call DecDigit
    ld a, T_DOT
    ld [de], a
    inc de
    ld a, l
    add T_ZERO
    ld [de], a
.pos:
    ld de, wHud + 4             ; health: 3 digits, leading blanks, and %
    ld a, [wHealth]
    ld l, a
    ld h, 0
    ld bc, -100
    call DecDigit
    ld bc, -10
    call DecDigit
    ld a, l
    add T_ZERO
    ld [de], a
    inc de
    ld a, T_PCT
    ld [de], a
    ld hl, wHud + 4
    ld a, [hl]
    cp T_ZERO
    ret nz
    ld [hl], T_SPACE
    inc l
    ld a, [hl]
    cp T_ZERO
    ret nz
    ld [hl], T_SPACE
    ret

; [DE++] = digit tile of HL / -BC; HL = HL mod -BC
DecDigit:
    ld a, T_ZERO - 1
.d: inc a
    add hl, bc
    jr c, .d
    push af
    ld a, c
    cpl
    ld c, a
    ld a, b
    cpl
    ld b, a
    inc bc
    add hl, bc
    pop af
    ld [de], a
    inc de
    ret

WaitVBlank:
    ldh a, [rLY]
    cp 144
    jr nz, WaitVBlank
    ret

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

INCLUDE "weapon.asm"
INCLUDE "combat.asm"

MACRO RGB
    dw (\1 >> 3) | ((\2 >> 3) << 5) | ((\3 >> 3) << 10)
ENDM
RedPal:                         ; the view's palette while hurt
    RGB 72, 8, 4
    RGB 150, 40, 24
    RGB 210, 92, 64
    RGB 250, 176, 144
Palettes:
    RGB 16, 12, 8
    RGB 92, 66, 42
    RGB 168, 136, 96
    RGB 236, 214, 172
    RGB 12, 8, 8
    RGB 12, 8, 8                ; the HUD's background (colour 1, so it hides sprites)
    RGB 150, 40, 24
    RGB 240, 196, 72


SinTab:
    INCBIN "sin.bin"

INCLUDE "hram.asm"
INCLUDE "tables.asm"
INCLUDE "vertex.asm"
INCLUDE "column.asm"
INCLUDE "raster.asm"
INCLUDE "render.asm"

SECTION "map", ROMX[$4000], BANK[MAPBANK]
    INCBIN "map.bin"
SECTION "collision", ROMX[$4000], BANK[COLBANK]
    INCBIN "col.bin"
SECTION "assets", ROMX[$4000], BANK[ASSETBANK]
CellInfo:                       ; per cell: floor(2) lightrow damage (mkthings.py)
    INCBIN "cellinfo.bin"
Font:
    INCBIN "font.bin"
WeaponTiles:
    INCBIN "weapon.bin"
WeaponTilesEnd:
INCLUDE "fogbudget.inc"

; Start-up code, run with ASSETBANK mapped
; ---------------------------------------------------------------- setup helpers
; A = VRAM bank to clear
ClearVRAM:
    ldh [rVBK], a
    ld hl, $8000
    ld bc, $2000
.c: xor a
    ld [hl+], a
    dec bc
    ld a, b
    or c
    jr nz, .c
    ret

CopyFont:                       ; 256 bytes from HL to tiles 240-255 of the current bank
    ld de, $8F00
    ld b, 0
.c: ld a, [hl+]
    ld [de], a
    inc de
    dec b
    jr nz, .c
    ret

; HL = map (VBK = 0): blank tiles everywhere, the view's tile indices in rows 6-17
MapIndices:
    push hl
    ld bc, 32 * 32
.clr:
    ld a, T_SPACE
    ld [hl+], a
    dec bc
    ld a, b
    or c
    jr nz, .clr
    pop hl
    ld de, 6 * 32
    add hl, de
    ld c, 0                     ; row
.row:
    ld e, c                     ; index = col*12 + row
    ld b, 20
.v: ld a, e
    ld [hl+], a
    add 12
    ld e, a
    dec b
    jr nz, .v
    ld de, 32 - 20
    add hl, de
    inc c
    ld a, c
    cp 12
    jr nz, .row
    ret

; HUD rows 0-5 of map $9C00 (VBK = 0): border on row 0, labels
HudIndices:
    ld hl, $9C00
    ld b, 20
    ld a, T_BORDER
.b: ld [hl+], a
    dec b
    jr nz, .b
    ld de, Labels
.lab:
    ld a, [de]
    inc de
    ld c, a
    ld a, [de]
    inc de
    ld b, a
    inc a
    ret z                       ; offset $FFxx ends the list
    ld hl, $9C00
    add hl, bc
    ld a, [de]
    ld [hl], a
    inc de
    jr .lab

; HL = map (VBK = 1), B = attribute of the view tiles; everything else palette 0, bank 0
MapAttrs:
    push hl
    push bc
    ld bc, 32 * 32
.clr:
    xor a
    ld [hl+], a
    dec bc
    ld a, b
    or c
    jr nz, .clr
    pop bc
    pop hl
    ld de, 6 * 32
    add hl, de
    ld c, 12
.row:
    ld e, 20
    ld a, b
.a: ld [hl+], a
    dec e
    jr nz, .a
    ld de, 32 - 20
    add hl, de
    dec c
    jr nz, .row
    ret

; HUD attributes (VBK = 1): palette 1, labels from tile bank 1
HudAttrs:
    ld hl, $9C00
    ld c, 6
.row:
    ld b, 20
    ld a, $81                   ; palette 1, over sprites
.a: ld [hl+], a
    dec b
    jr nz, .a
    ld de, 32 - 20
    add hl, de
    dec c
    jr nz, .row
    ld de, Labels
.lab:
    ld a, [de]
    inc de
    ld c, a
    ld a, [de]
    inc de
    ld b, a
    inc a
    ret z
    inc de
    ld hl, $9C00
    add hl, bc
    ld [hl], $89                ; palette 1, tile bank 1, over sprites
    jr .lab

; HUD labels: window map offset (row * 32 + column), tile in bank 1
MACRO LABEL
    dw \1 * 32 + \2
    db \3
ENDM
Labels:
    LABEL 2, 1, L_F
    LABEL 2, 2, L_P
    LABEL 2, 3, L_S
    LABEL 2, 15, L_E
    LABEL 2, 16, L_1
    LABEL 2, 17, L_M
    LABEL 2, 18, L_1
    LABEL 4, 1, L_H
    LABEL 4, 2, L_E
    LABEL 4, 3, L_A
    LABEL 4, 4, L_L
    LABEL 4, 5, L_T
    LABEL 4, 6, L_H
    dw $FFFF

; Level done: let the last frame finish showing, then put the result in the HUD and stop.
CompleteFar:
    ld a, [wPend]
    and a
    jr z, .shown
    halt
    jr CompleteFar
.shown:
    xor a
    ld [wTW], a                 ; no more timewarp scrolling
    ld hl, wTimeS               ; minutes (at most 9) and seconds as digits
    ld a, [hl+]
    ld h, [hl]
    ld l, a
    ld c, 0
.min:
    ld a, l
    sub 60
    ld e, a
    ld a, h
    sbc 0
    jr c, .sec
    ld h, a
    ld l, e
    inc c
    jr .min
.sec:
    ld a, c
    cp 10
    jr c, .m
    ld a, 9
    ld l, 59
.m: add T_ZERO
    ld [wHud], a                ; m, then the two digits of the seconds
    ld a, l
    ld c, -1
.tens:
    inc c
    sub 10
    jr nc, .tens
    add 10 + T_ZERO
    ld [wHud + 2], a
    ld a, c
    add T_ZERO
    ld [wHud + 1], a
    di
    call WaitVBlank
    ld a, [wItems]              ; items: two digits each, of NITEMS
    call TwoDigits
    ld [wHud + 3], a
    ld a, b
    ld [wHud + 4], a
    ld a, NITEMS
    call TwoDigits
    ld [wHud + 5], a
    ld a, b
    ld [wHud + 6], a
    ld a, [wSecrets]            ; secrets: one digit each
    add T_ZERO
    ld [wHud + 7], a
    di
    call WaitVBlank
    ld de, CompleteRows
    ld hl, $9C00 + 2 * 32
    call .row
    ld hl, $9C00 + 3 * 32
    call .row
    ld hl, $9C00 + 4 * 32
    call .row
    ld hl, $9C00 + 5 * 32
    call .row
    xor a
    ldh [rVBK], a
    ld a, [wHud]
    ld [$9C00 + 3 * 32 + 6], a
    ld a, [wHud + 1]
    ld [$9C00 + 3 * 32 + 8], a
    ld a, [wHud + 2]
    ld [$9C00 + 3 * 32 + 9], a
    ld hl, wHud + 3
    ld a, [hl+]
    ld [$9C00 + 4 * 32 + 7], a
    ld a, [hl+]
    ld [$9C00 + 4 * 32 + 8], a
    ld a, [hl+]
    ld [$9C00 + 4 * 32 + 10], a
    ld a, [hl+]
    ld [$9C00 + 4 * 32 + 11], a
    ld a, [hl]
    ld [$9C00 + 5 * 32 + 8], a
    ld a, NSECRETS + T_ZERO
    ld [$9C00 + 5 * 32 + 10], a
    ei
.stop:
    halt
    jr .stop
.row:                           ; 20 tiles (VRAM bank 0), then 20 attributes (bank 1)
    push hl
    xor a
    ldh [rVBK], a
    ld b, 20
.ti: ld a, [de]
    inc de
    ld [hl+], a
    dec b
    jr nz, .ti
    pop hl
    ld a, 1
    ldh [rVBK], a
    ld b, 20
.at: ld a, [de]
    inc de
    ld [hl+], a
    dec b
    jr nz, .at
    ret

CompleteRows:
    INCBIN "complete.bin"

INCLUDE "winit.asm"
INCLUDE "music.asm"
INCLUDE "combatfar.asm"
