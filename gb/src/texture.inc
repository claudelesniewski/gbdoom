; Wall lines: constants and variables (texture.asm).

DEF TEXBANK  EQU 57
DEF TEXCODE  EQU 58
DEF TLISTS   EQU $4000          ; the parts' line and seam lists, to TSETUP
DEF TSETUP   EQU $4C00
DEF MAXL     EQU 8              ; lines per piece
DEF NSEAM    EQU 8              ; seams per part
DEF LDARK    EQU 2              ; seams: shades darker (lighter on walls darker than it)
DEF TMULPG   EQU $60            ; TEXCODE: MUL[f][d] = (f d + 16) >> 5 at page TMULPG + f
DEF wLF1     EQU wSE + 24       ; part 1's lines, top down: TMULPG + f each, then 0
DEF wLF2     EQU wLF1 + MAXL + 1   ; part 2's
DEF wSeam1   EQU wLF2 + MAXL + 1   ; seam columns (2 x) of part 1, then $FF
DEF wSeam2   EQU wSeam1 + NSEAM + 1
    ASSERT HIGH(wSeam2 + NSEAM) == HIGH(wSE)

; Line marks: per column x, the rows of its lines (2 (r - YBIAS)) in pages MKR.., offset
; MKOFS + x, in the free tops of the list pages; MKN at the same offset holds the next free
; page (MKR: none). gb/src/raster.asm's MarkLines darkens them after the raster.
DEF MKOFS    EQU $A0
DEF MKN      EQU LP0
DEF MKR      EQU LP0 + 1
DEF MAXM     EQU 12
    ASSERT MKR + MAXM <= HIGH(wSE) && MKOFS >= 2 * NCOLS && MKOFS + NCOLS <= $100

; HRAM: the raster's variables, free while RenderView runs
DEF hMY0     EQU hR             ; a span's first row - 1
DEF hMY1     EQU hR + 1         ; ... its last row
DEF hMP      EQU hR + 2         ; the column's next free mark page
DEF hShD     EQU hR + 3         ; the seams' shade
DEF hShDL    EQU hP + 2         ; ... on a portal's lower wall
DEF hNS1     EQU hP             ; part 1's next seam column (2 x)
DEF hNS2     EQU hP + 1

DEF wBucket  EQU wTexV + 0      ; the piece's depth bucket
DEF wTexd    EQU wTexV + 1      ; 1: the piece has lines or seams
DEF wSP1     EQU wTexV + 2      ; LOW of part 1's next seam
DEF wSP2     EQU wTexV + 3
DEF wPg      EQU wTexV + 4      ; LSpan (slow): the line's table page
DEF wYt      EQU wTexV + 5      ; 2: ... the top edge's row
DEF wDh      EQU wTexV + 7      ; ... HIGH(d)
DEF wP1      EQU wTexV + 8      ; 8: the slot's list pointers
DEF wSa      EQU wTexV + 16     ; 2: the start's along-line coordinate
DEF wSaOk    EQU wTexV + 18
DEF wCnt     EQU wTexV + 19     ; lines so far
DEF wDst     EQU wTexV + 20     ; LOW of the next seam entry
DEF wSCnt    EQU wTexV + 21
DEF wLast    EQU wTexV + 22
DEF wD       EQU wTexV + 23     ; 2
DEF wSq      EQU wTexV + 25     ; 2 (SeamCol)
    ASSERT wSq + 1 < $B300
