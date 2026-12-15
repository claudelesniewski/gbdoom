; WRAM layout for the renderer.
;
; Per-column span lists are stored "page interleaved": entry i of column x lives in
; list page LP0+i at offset 2x (first row) and 2x+1 (shade), so that with C = 2x an
; entry is addressed by loading only H. Each column has NE entry slots shared by two
; lists: the bottom list grows up from page LP0, the top list grows down from LP0+NE.
; The pages run from cartridge RAM ($B3..$BF) on into WRAM0 ($C0..$CD); only their first
; 2 * NCOLS bytes hold entries, so the rest of each page is free (wSE, wRange, ...).
DEF wClip     EQU $B200   ; [2x] first open row, [2x+1] last open row (biased); closed: $FF,$00
DEF LP0       EQU $B3     ; first list page
DEF NE        EQU 27      ; list pages $B3..$CD (BOT_EMIT reads page LP0 - 1 = wClip's as "empty")
DEF wPtr      EQU $CE00   ; [2x] page of next free bottom entry (LP0 = empty)
                          ; [2x+1] page of last top entry (LP0+NE = empty)
DEF wStackTop EQU $D000   ; stack: $CF00-$CFFF (WRAM0, independent of the WRAMX bank)
IF !DEF(wStrips)
DEF wStrips   EQU $D000   ; WRAMX bank 1: 20 strips x 192 bytes of 2bpp tile data
ENDC                      ; (the game puts them in cartridge RAM instead)
DEF YBIAS     EQU 64      ; rows are stored +64 so that rows -64..191 are unsigned
DEF NCOLS     EQU 80
DEF NROWS     EQU 96
DEF wSE       EQU $C0A0   ; slow-path edges: 4 x (16.8 start, 16.8 step), 24 bytes, then
                          ; MAXL wall lines (texture.asm), to $C0E8; seam lists to $C0FA
DEF wRange    EQU $B2A0   ; range-setup temporaries, up to $B2CA
DEF wTexV     EQU $B2CC   ; wall line variables (texture.inc), up to $B2FF
DEF wDoorC    EQU $CEA0   ; current ceiling of door slot i at +2i (8 slots), read by the renderer
DEF wMisc     EQU $CEB0   ; $CEB0-$CEBF free for demos (the game: music stub, wSfxId); stack grows down from $D000 to $CEC9
DEF wAttr     EQU $AF00   ; per 8x8 tile of the view (row k, strip t at 12t + k): its BG palette,
                          ; the hue at its sample pixel (AttrPass, then DrawThings; hues.py)
DEF wAttrC    EQU $D000   ; (WRAMX bank 7, QBANK) the tile palettes as sent to VRAM (game: AttrCopy)
DEF wLight    EQU $CEC0   ; light slot k (1-3) at +3(k-1): ceiling shade, floor shade, dim (rows)
    ASSERT LP0 - 1 == HIGH(wClip) && LOW(wClip) == 0 && LP0 + NE == HIGH(wPtr)

; Floor and ceiling grids (gb/src/grid.asm). Per column x, at offset $A0 + x in the free tops
; of WRAM0 pages $C1..$CD:
DEF GLCX      EQU $C1     ; 2 pages (lo, hi): log2(80 |Dx|) * 64, Dx per unit of perpendicular depth
DEF GLCY      EQU $C3     ; ... |Dy|
DEF GKX       EQU $C5     ; 2 pages: the next drawn column's log less this one's, if its Dx has the
                          ; same sign (else 0)
DEF GKY       EQU $C7
DEF GCFX      EQU $C9     ; floor cursors: LOW of the x family's next line in its list (bit 3: none)
DEF GCFY      EQU $CA     ; ... the y family's
DEF GCCX      EQU $CB     ; ceiling cursors
DEF GCCY      EQU $CC
DEF GCN       EQU $CD     ; LOW of its next run (GRUNS + 16 x + 2 n)
DEF wGOn      EQU $C0F0   ; nonzero: the current cell has a grid
DEF wGRF      EQU $C0F1   ; 112 + its floor's least row offset ($FF: none): a column's floor is tried if b >= it
DEF wGRC      EQU $C0F2   ; 111 - its ceiling's (0: none): ... a column's ceiling if t <= it
DEF wGBk      EQU $C0F3   ; the raster's WRAMX bank (MarkLines)
DEF wGOff     EQU $C0F4   ; nonzero: no grid (the game: B + Start)
DEF GBANK     EQU 7       ; WRAMX bank (QBANK) of the runs, tables and code:
DEF GRUNS     EQU $D200   ; column x's runs at +16x: (2 (first row - YBIAS), rows), MAXR of them;
                          ; at +14, +15 its cursors' start (GridLogs)
DEF MAXR      EQU 7
DEF GSTEP     EQU 2       ; the grid is found in every other column; MarkLines draws a run 2 columns wide
