; Relist: a mover is listed in the chains of the cells its sprite reaches, not only its own,
; so that it is clipped by the union of their windows, as a fixed thing is (mkthings.py lists
; those in every cell their disc touches). mover_cells in tools/gbmodel/gbrender.py is the
; spec. Runs with COLBANK mapped (it lives there, after col.bin), so it reads the collision
; records directly: the lines of the mover's cell that are portals (nbr not $FF) and pass
; within about MOVR of its centre give the other cells, at most NXCELL, as the chain nodes
; $80 + m + 32 k (gb/src/things.asm).
DEF MOVR      EQU 24            ; about a monster sprite's half width (18-26 units)
DEF NXCELL    EQU 3
DEF wRlM      EQU $B0B0         ; Relist: the mover's index in wMovers
DEF wRlK      EQU $B0B1         ; ... 32 k, k the next free node
DEF wRlN      EQU $B0B2         ; ... the neighbour + 1 being tested
DEF wRlF      EQU $B0B3         ; ... its record's flags

; A = mover index m (THBANK mapped): take its nodes out of their chains, then link them
; into the chains of the cells it reaches now. Uses wNX, wNY, wNCell, wCnt, wRec.
Relist:
    ld [wRlM], a
    or $80
    ld c, a
.un:ld l, c                     ; unlink the nodes $80 + m + 32 k that are linked
    ld h, HIGH(wXCell)
    ld a, [hl]
    and a
    jr z, .un1
    ld [hl], 0
    dec a
    ld e, a
    push bc
    call Unlink
    pop bc
.un1:
    ld a, c
    add 32
    ld c, a
    cp $E0
    jr c, .un
    ld a, [wRlM]                ; the mover's position and cell
    add LOW(wMovers)
    ld l, a
    ld h, HIGH(wMovers)
    ld a, [hl]
    call ThingRec
    ld de, wNX
    ld b, 4
.cp:ld a, [hl+]
    ld [de], a
    inc de
    dec b
    jr nz, .cp
    ld a, l
    and $F0
    or T_CELL
    ld l, a
    ld a, [hl]
    ld [wNCell], a
    xor a
    ld [wRlK], a
    call CellPieces
    ld de, 10                   ; HL on the first record's nbr
    add hl, de
    jr .rec
.next:                          ; HL on the nbr of the record after wRec
    ld a, [wRec]
    ld l, a
    ld a, [wRec + 1]
    ld h, a
    ld de, 22
    add hl, de
.rec:
    ld a, [wCnt]
    ld c, a
    and a
    jr z, .end
    ld de, 12
.scan:                          ; step over walls (nbr $FF) with HL on the nbr
    ld a, [hl]
    inc a
    jr nz, .found
    add hl, de
    dec c
    jr nz, .scan
.end:
    ld [wCnt], a                ; (A = 0) none left: wRec past the last record, as NextRec leaves it
    ld a, l
    sub 10
    ld [wRec], a
    ld a, h
    sbc 0
    ld [wRec + 1], a
    ret
.found:
    ld b, a                     ; nbr + 1
    dec c
    ld a, c
    ld [wCnt], a
    ld a, l                     ; wRec = this record
    sub 10
    ld [wRec], a
    ld a, h
    sbc 0
    ld [wRec + 1], a
    inc hl
    ld a, [hl]
    ld [wRlF], a
    ld a, [wRlM]                ; a cell already taken
    or $80
    ld l, a
    ld h, HIGH(wXCell)
    ld a, b
    cp [hl]
    jr z, .next
    ld a, l
    add 32
    ld l, a
    ld a, b
    cp [hl]
    jr z, .next
    ld a, b
    ld [wRlN], a
    call RecHL                  ; inside the segment's box grown by MOVR
    ld de, wNX
    call .box
    jr nc, .next
    call RecHL
    inc hl
    inc hl
    ld de, wNY
    call .box
    jr nc, .next
    ld a, [wRlF]
    and $18
    jr nz, .take                ; axis-aligned: the box is the test
    call RecHL                  ; sloped: cross + MOVR |b - a| > 0
    call Cross
    ld a, [hl+]                 ; T
    ld h, [hl]
    ld l, a
    push de
    ld a, [wRlF]
    rra
    ld a, 0
    jr nc, .wall
    add hl, hl                  ; a passable portal: T = 3 |b - a|, take 8 T
    rla
    add hl, hl
    rla
    add hl, hl
    rla
    jr .add
.wall:
    ld d, h                     ; else T = 16 |b - a|: T + T / 2
    ld e, l
    srl d
    rr e
    add hl, de
    rla
.add:
    add hl, bc
    ld c, a
    pop de
    ld a, e
    adc c
    ld e, a
    ld a, d
    adc 0
    bit 7, a
    jp nz, .next
    or e
    or h
    or l
    jp z, .next
.take:
    ld a, [wRlK]                ; node $80 + m + 32 k in the neighbour's chain
    ld b, a
    ld a, [wRlM]
    or $80
    add b
    ld c, a
    ld l, a
    ld h, HIGH(wXCell)
    ld a, [wRlN]
    ld [hl], a
    dec a
    ld e, a
    call Link
    ld a, [wRlK]
    add 32
    ld [wRlK], a
    cp 32 * NXCELL
    jp c, .next
    ret
.box:                           ; DE = wNX or wNY, HL = the record's ax or ay: carry if
    ld a, [de]                  ; -MOVR < t < d + MOVR, t = [DE] - [HL], d = [HL + 4] (dx or
    sub [hl]                    ; dy), both negated if d < 0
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
    ld hl, MOVR
    add hl, bc
    bit 7, h
    jr nz, .no
    ld a, h
    or l
    jr z, .no
    ld b, h
    ld c, l
    ld hl, 2 * MOVR
    add hl, de
    ld a, c
    sub l
    ld a, b
    sbc h
    ret
.no:
    and a
    ret
