; HRAM variables (fast ldh access).
SECTION "hram", HRAM[$FF80]
hPX::       ds 2    ; player position (map units, signed 16)
hPY::       ds 2
hViewAngle:: ds 2   ; BAM
hVX::       ds 2    ; vertex being transformed
hVY::       ds 2
hVTheta::   ds 2    ; out: world angle of vertex from player (BAM)
hVLdist::   ds 2    ; out: log2(distance) (5.11)
hVSX::      ds 2    ; out: screen column (8.8)
hVLZ::      ds 2    ; out: log2(depth) (5.11)
hOct::      ds 1
hTmp::      ds 2
hYC::       ds 1
hYF::       ds 1
; column loop parameters
hX::        ds 1    ; current column
hXEnd::     ds 1    ; end column (exclusive)
hTopF::     ds 2    ; 8.8 row of wall top edge, biased by +64 rows, pre-rounded up
hTopS::     ds 2
hBotF::     ds 2    ; 8.8 row of wall bottom edge, biased by +64 rows
hBotS::     ds 2
hBTopF::    ds 2    ; portals: 8.8 row of the back sector's ceiling edge
hBTopS::    ds 2
hBBotF::    ds 2    ; portals: 8.8 row of the back sector's floor edge
hBBotS::    ds 2
hFirst::    ds 1    ; portals: first and last column (2x) left open, $FF = none
hLast::     ds 1
hShadeC::   ds 1    ; shades of ceiling, wall, floor (0..6 | hue << 5, hues.py)
hShadeW::   ds 1
hShadeF::   ds 1
; raster state
hCur::      ds 1
hR::        ds 4    ; per column: top row of current span
hP::        ds 4    ; per column: page of the current entry
hE::        ds 4    ; per column: page one past the last bottom-list entry
DEF hShadeL EQU hE  ; (during RenderView) a portal's lower wall shade: its own hue (TexHook)
hT::        ds 4    ; per column: page of the first (lowest) top-list entry
hS::        ds 4    ; per column: shade of current span (x8 for columns 0 and 2)
hL::        ds 4    ; per column: 2*x, the entry offset within a list page
hX2::       ds 1    ; 8*strip
hXEnd2::    ds 1    ; 2*hXEnd
hSPSave::   ds 2
hStripHi::  ds 1    ; raster target page when STRIPS_HRAM is defined
