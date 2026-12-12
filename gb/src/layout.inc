; WRAM layout for the renderer.
;
; Per-column span lists are stored "page interleaved": entry i of column x lives in
; list page LP0+i at offset 2x (first row) and 2x+1 (shade), so that with C = 2x an
; entry is addressed by loading only H. Each column has NE entry slots shared by two
; lists: the bottom list grows up from page LP0, the top list grows down from LP0+NE.
DEF wClip     EQU $C000   ; [2x] first open row, [2x+1] last open row (biased); closed: $FF,$00
DEF LP0       EQU $C1     ; first list page
DEF NE        EQU 13      ; list pages $C1..$CD
DEF wPtr      EQU $CE00   ; [2x] page of next free bottom entry (LP0 = empty)
                          ; [2x+1] page of last top entry (LP0+NE = empty)
DEF wStackTop EQU $D000   ; stack: $CF00-$CFFF (WRAM0, independent of the WRAMX bank)
IF !DEF(wStrips)
DEF wStrips   EQU $D000   ; WRAMX bank 1: 20 strips x 192 bytes of 2bpp tile data
ENDC                      ; (the game puts them in cartridge RAM instead)
DEF YBIAS     EQU 64      ; rows are stored +64 so that rows -64..191 are unsigned
DEF NCOLS     EQU 80
DEF NROWS     EQU 96
DEF wSE       EQU $C0A0   ; slow-path edges: 4 x (16.8 start, 16.8 step), 24 bytes
DEF wRange    EQU $C0B8   ; range-setup temporaries, up to $C0FF
DEF wDoorC    EQU $CEA0   ; current ceiling of door slot i at +2i (8 slots), read by the renderer
DEF wMisc     EQU $CEB0   ; $CEB0-$CEBF free for demos (the game: music stub, wSfxId); stack grows down from $D000 to $CEC9
DEF wLight    EQU $CEC0   ; light slot k (1-3) at +3(k-1): ceiling shade, floor shade, dim (rows)
