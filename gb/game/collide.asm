; The collision test, in COLBANK beside its records (moved from game.asm).

MACRO RECHL                     ; HL = wRec
    ld a, [wRec]
    ld l, a
    ld a, [wRec + 1]
    ld h, a
ENDM
MACRO RECFLAGS                  ; HL = wRec + 11, the record's flags
    ld a, [wRec]
    add 11
    ld l, a
    ld a, [wRec + 1]
    adc 0
    ld h, a
ENDM
MACRO AXISR                     ; HL = an axis-aligned record's flags: DC = r = -(the inward
    ld b, [hl]                  ; distance) in 16 bits, as Cross gives it; wAx = 1
    ld a, 1
    ld [wAx], a
    bit 3, b
    jr z, .ah\@
    ld de, -11                  ; HL = the record (its ax)
    add hl, de
    ld de, wNX
    jr .av\@
.ah\@:
    ld de, -9                   ; HL = the record + 2 (its ay)
    add hl, de
    ld de, wNY
.av\@:
    ld a, [de]
    sub [hl]
    ld c, a
    inc de
    inc hl
    ld a, [de]
    sbc [hl]
    ld d, a
    bit 5, b
    jr z, .ap\@
    xor a
    sub c
    ld c, a
    ld a, 0
    sbc d
    ld d, a
.ap\@:
ENDM
MACRO NEXTREC                   ; wRec and HL += 12
    ld a, [wRec]
    add 12
    ld [wRec], a
    ld l, a
    ld a, [wRec + 1]
    adc 0
    ld [wRec + 1], a
    ld h, a
ENDM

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
    jp z, .pend
    ld c, a
    RECFLAGS
    ld de, 12
.pscan:                         ; step over the walls, keeping the record in HL (its flags)
    dec c
    bit 0, [hl]
    jr nz, .pfound
    add hl, de
    inc c
    dec c
    jr nz, .pscan
    xor a
    ld [wCnt], a
    jp .pend
.pfound:                        ; a portal: wCnt = pieces after it, wRec = it
    ld a, c
    ld [wCnt], a
    ld a, l
    sub 11
    ld [wRec], a
    ld a, h
    sbc 0
    ld [wRec + 1], a
    bit 6, [hl]
    jr z, .popen
    call DoorShut
    jp nz, .pshut               ; a shut door is a wall: second pass
.popen:                         ; HL = the record's flags
    ld a, [hl]
    and %00011000
    jr z, .pslope
    AXISR                       ; axis-aligned: in 16 bits
    bit 7, d
    jr nz, .panear
    or c                        ; (A = D)
    jr z, .panear0              ; on the line: closer than NEAR
    RECHL
    ld de, 10
    add hl, de
    jr .pbeyond
.panear:
    ld a, c                     ; r + NEAR > 0?
    add NEAR
    ld c, a
    ld a, d
    adc 0
    jp nz, .pnext
    or c
    jp z, .pnext
.panear0:
    ld a, 1
    ld [wNearP], a
    jp .pnext
.pslope:
    RECHL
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
.pbeyond:                       ; share the line); else remember the first one crossed
    ld a, [hl]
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
    jp nz, .cell
    scf
    ret
.pshut:
    RECHL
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
.pnext:                         ; on to the next record, back into the scan with HL on its flags
    NEXTREC
    ld a, [wCnt]
    and a
    jp z, .pend
    ld c, a
    ld de, 11
    add hl, de
    ld e, 12
    jp .pscan
.walls:
    call CellPieces
.wpiece:
    ld a, [wCnt]
    and a
    ret z                       ; clear of every line: legal (carry clear)
    ld c, a
    RECFLAGS
    ld de, 12
.wscan:                         ; step over open portals (done in the first pass) with HL on
    ld a, [hl]                  ; the flags
    and %01000001
    dec a
    jr nz, .wfound
    add hl, de
    dec c
    jr nz, .wscan
    ld [wCnt], a                ; (A = 0) none left: legal, wRec past the last record and
    ld [wDoorHit], a            ; wDoorHit 0, as the record by record pass leaves them
    ld a, l
    sub 11
    ld [wRec], a
    ld a, h
    sbc 0
    ld [wRec + 1], a
    and a
    ret
.wfound:
    dec c
    ld a, c
    ld [wCnt], a
    ld a, l                     ; wRec = this record
    sub 11
    ld [wRec], a
    ld a, h
    sbc 0
    ld [wRec + 1], a
    xor a
    ld [wDoorHit], a
    bit 0, [hl]
    jr z, .wall0
    ld a, [hl]
    and %00011000
    jp z, .wnext                ; a sloped dynamic line: its wall is a record of its own
    call DoorShut
    jp z, .wnext
    ld [wDoorHit], a            ; a shut door
    jr .wall
.wall0:
    bit 6, [hl]
    jr z, .wall
    call DoorShut               ; the wall of a sloped dynamic line: none while passable
    jp z, .wnext
.wall:                          ; HL = the record's flags
    ld a, [hl]
    and %00011000
    jr z, .slope
    AXISR                       ; axis-aligned: in 16 bits
    bit 7, d
    jr nz, .aneg
    or c                        ; (A = D)
    jr nz, .blocked             ; beyond the line
    jr .along                   ; on it: within RADIUS
.aneg:
    ld a, c                     ; r + RADIUS > 0?
    add RADIUS
    ld c, a
    ld a, d
    adc 0
    jr nz, .wnext
    or c
    jr z, .wnext
.along:
    call Alongside
    jr nc, .wnext
    jr .blocked
.slope:
    RECHL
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
    jr nz, .axis
    call AlongSlope             ; sloped: only alongside its segment too
    jr nc, .wnext
    jr .blocked
.axis:
    call Alongside
    jr nc, .wnext
.blocked:
    ld a, [wDoorHit]            ; walking into a shut door opens it
    and a
    jr z, .b
    ld [wBump], a
.b: scf
    ret
.wnext:                         ; on to the next record, back into the scan with HL on its flags
    ld a, [wRec]
    add 12
    ld l, a
    ld a, [wRec + 1]
    adc 0
    ld h, a
    ld a, [wCnt]
    and a
    jr z, .wend
    ld c, a
    ld de, 11
    add hl, de
    ld e, 12
    jp .wscan
.wend:                          ; none left: legal (carry clear), wRec past the last record
    ld a, l
    ld [wRec], a
    ld a, h
    ld [wRec + 1], a
    ret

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
    RECFLAGS
    ld b, [hl]
    RECHL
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

; Sloped wall wRec, (wNX, wNY) within RADIUS of its line (wEx, wEy from Cross): carry if the
; point's projection on the line lies within the segment grown by RADIUS,
; -T < (p - a).(b - a) < |b - a|^2 + T, T = RADIUS |b - a| (the record's).
AlongSlope:
    RECHL
    ld de, 4
    add hl, de
    ld a, [hl+]
    ld c, a
    ld a, [hl+]
    ld b, a                     ; BC = dx
    push hl
    ld a, [wEx]
    ld e, a
    ld a, [wEx + 1]
    ld d, a
    call MulC
    ld a, l
    ld [wP1], a
    ld a, h
    ld [wP1 + 1], a
    ld a, e
    ld [wP1 + 2], a
    ld a, d
    ld [wP1 + 3], a             ; dx ex
    pop hl
    ld a, [hl+]
    ld c, a
    ld a, [hl+]
    ld b, a                     ; BC = dy
    push hl
    ld a, [wEy]
    ld e, a
    ld a, [wEy + 1]
    ld d, a
    call MulC
    ld a, [wP1]
    add l
    ld [wP1], a
    ld a, [wP1 + 1]
    adc h
    ld [wP1 + 1], a
    ld a, [wP1 + 2]
    adc e
    ld [wP1 + 2], a
    ld a, [wP1 + 3]
    adc d
    ld [wP1 + 3], a             ; wP1 = the dot product
    pop hl                      ; HL = record + 8 (T)
    ld a, [wP1]                 ; dot + T > 0?
    add [hl]
    ld c, a
    inc hl
    ld a, [wP1 + 1]
    adc [hl]
    ld b, a
    ld a, [wP1 + 2]
    adc 0
    ld e, a
    ld a, [wP1 + 3]
    adc 0
    bit 7, a
    jr nz, .no
    or e
    or b
    or c
    jr z, .no
    RECHL                       ; dot - dx^2 - dy^2 - T < 0?
    ld de, 4
    add hl, de
    ld a, [hl+]
    ld c, a
    ld a, [hl+]
    ld b, a
    push hl
    ld e, c
    ld d, b
    call MulC
    call .sub
    pop hl
    ld a, [hl+]
    ld c, a
    ld a, [hl+]
    ld b, a
    push hl
    ld e, c
    ld d, b
    call MulC
    call .sub
    pop hl
    ld a, [wP1]
    sub [hl]
    inc hl
    ld a, [wP1 + 1]
    sbc [hl]
    ld a, [wP1 + 2]
    sbc 0
    ld a, [wP1 + 3]
    sbc 0
    rla                         ; carry: negative
    ret
.no:
    and a
    ret
.sub:                           ; wP1 -= DE:HL
    ld a, [wP1]
    sub l
    ld [wP1], a
    ld a, [wP1 + 1]
    sbc h
    ld [wP1 + 1], a
    ld a, [wP1 + 2]
    sbc e
    ld [wP1 + 2], a
    ld a, [wP1 + 3]
    sbc d
    ld [wP1 + 3], a
    ret

; Record wRec: carry set if the point's coordinate along the line's major axis lies within the
; segment's: 0 <= t <= d, with t from a and d = dx or dy, both made positive.
Within:
    RECHL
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
    RECHL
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

; NudgeView from (wNX, wNY) in cell wNCell instead.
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
    jp z, .endpass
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
    NEXTREC
    jp .piece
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
; A = its slot + 1 (from $C0: a dynamic line, shut). Keeps BC, DE, HL.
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
    bit 7, e
    jr z, .door
    ld a, [wCnt]                ; a dynamic line (next to a moving floor): its own pass byte,
    add e                       ; $C0 + the cell's base + the count left (movers.asm)
    ld l, a
    ld h, HIGH(wDynPass)
.door:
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
    call MulC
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
    call MulC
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

; MulS16 for Cross, with its shift-add steps unrolled: DE:HL = BC * DE, signed 16 x 16 -> 32
MACRO MSTEP
    add hl, hl
    rl e
    rl d
    jr nc, .n\@
    add hl, bc
    jr nc, .n\@
    inc de
.n\@:
ENDM
MulC:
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
    ld a, d                     ; a byte-sized factor needs only 8 steps: D = it, E = 0
    and a
    jr z, .d8
    ld a, b
    and a
    jr nz, .s16
    ld b, d                     ; B = 0: swap the factors
    ld d, c
    ld c, e
    jr .s8
.d8:ld d, e
.s8:ld e, l
    jr .h8
.s16:
    REPT 8
    MSTEP
    ENDR
.h8:
    REPT 8
    MSTEP
    ENDR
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

TrigTabC:                       ; a copy of TrigTab for CrossTrig
    TRIGTAB
