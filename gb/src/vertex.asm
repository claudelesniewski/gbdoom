; Vertex projection in two steps, both table driven (no multiply, no divide):
;  VertexAngle - depends only on the player position: world angle and log distance.
;  VertexView  - depends on the view angle: screen column and log depth.

SECTION "vertex", ROM0

; in  hVX/hVY (vertex), hPX/hPY (player)
; out hVTheta (BAM), hVLdist (log2 dist, 5.11); carry set if the vertex is at the player
VertexAngle::
    ld hl, hPX
    ldh a, [hVX]
    sub [hl]
    ld c, a
    inc l
    ldh a, [hVX+1]
    sbc [hl]
    ld b, a                 ; BC = dx
    inc l
    ldh a, [hVY]
    sub [hl]
    ld e, a
    inc l
    ldh a, [hVY+1]
    sbc [hl]
    ld d, a                 ; DE = dy
    call VertexAngleD
    ld a, e                 ; (loads keep the carry)
    ldh [hVTheta], a
    ld a, d
    ldh [hVTheta+1], a
    ld a, c
    ldh [hVLdist], a
    ld a, b
    ldh [hVLdist+1], a
    ret
VertexDegen:            ; (VertexAngleD) BC = 0 here, and DE = 0 since it is the smaller
    scf
    ret
; in  BC = dx, DE = dy -> DE = theta, BC = log distance (all 0 and carry set if
; degenerate). Leaves hVTheta and hVLdist alone.
VertexAngleD::
    ld l, OCT0              ; octant code: OCT0 + 5 (dx<0) + 3 (dy<0) + 1 (|dy|>|dx|)
    bit 7, b
    jr z, .dxpos
    xor a
    sub c
    ld c, a
    sbc a
    sub b
    ld b, a
    ld l, OCT0 + 5
.dxpos:
    bit 7, d
    jr z, .dypos
    xor a
    sub e
    ld e, a
    sbc a
    sub d
    ld d, a
    inc l
    inc l
    inc l
.dypos:
    ld a, c
    sub e
    ld a, b
    sbc d
    jr nc, .flat
    ld a, c                 ; swap so BC = larger, DE = smaller
    ld c, e
    ld e, a
    ld a, b
    ld b, d
    ld d, a
    inc l
.flat:
    ld a, l
    ldh [hOct], a
    ld a, b
    or c
    jr z, VertexDegen
    ld h, b
    ld l, c
    ld a, b
    cp $40
    jr nc, .far                        ; both below $4000: the tables' first banks
    LOOKUP16 LOG_LO, LOG_HI, c, b      ; BC = log(big)
    ld a, d
    or e
    jr z, .onaxis
    ld h, d
    ld l, e
    LOOKUP16 LOG_LO, LOG_HI, e, d      ; DE = log(small)
    jr .logs
.far:
    LOOKUP64 LOG_LO, LOG_HI, c, b      ; BC = log(big)
    ld a, d
    or e
    jr z, .onaxis
    ld h, d
    ld l, e
    LOOKUP64 LOG_LO, LOG_HI, e, d      ; DE = log(small)
.logs:
    ld a, c                            ; HL = idx = log(big) - log(small) >= 0
    sub e
    ld l, a
    ld a, b
    sbc d
    ld h, a
    add a
    jr nc, .idxok
    ld hl, $7FFF
.idxok:
    ld a, h                            ; BC += LDIST[idx]
    rlca
    rlca
    and 1
    ld d, a                            ; the half: ATAN uses the same one
    add LDIST_LO
    ld [rROMB0], a
    add LDIST_HI - LDIST_LO
    ld e, a
    set 6, h
    ld a, [hl]
    add c
    ld c, a
    ld a, e
    ld [rROMB0], a
    ld a, [hl]
    adc b
    ld b, a
    ld a, d                            ; DE = ATAN[idx], the octant angle (0..8192)
    add ATAN_LO
    ld [rROMB0], a
    ld e, [hl]
    add ATAN_HI - ATAN_LO
    ld [rROMB0], a
    ld d, [hl]
    jr .compose
.onaxis:
    ld de, 0
.compose:
    ldh a, [hOct]           ; DE = K +- DE: the swap, dx<0 and dy<0 each negate
    ld h, HIGH(OctK)        ; and add a constant; an odd code means minus
    add a
    ld l, a
    ld a, [hl+]
    bit 1, l
    jr nz, .cneg
    add e
    ld e, a
    ld a, [hl]
    adc d
    ld d, a
    and a
    ret
.cneg:
    sub e
    ld e, a
    ld a, [hl]
    sbc d
    ld d, a
    and a
    ret

SECTION "octk", ROM0, ALIGN[5]
; K for each octant code (see VertexAngleD); codes 2 and 7 do not occur
OctK:
    dw 0, 16384, 0, 0, 49152, 32768, 16384, 0, 32768, 49152
DEF OCT0 EQU LOW(OctK) / 2
    ASSERT HIGH(OctK) == HIGH(OctK + 19)

SECTION "vertex2", ROM0
; in  hVTheta, hVLdist, hViewAngle
; out hVSX (screen column 8.8, 0..80), hVLZ (log2 depth 5.11); carry set if outside +-45 deg
VertexView::
    ld hl, hViewAngle
    ldh a, [hVTheta]
    sub [hl]
    ld e, a
    inc l
    ldh a, [hVTheta+1]
    sbc [hl]
    add $20                 ; j = (theta - view) + 8192
    ld d, a
    cp $40
    jr nc, .outside
    ld h, d
    ld l, e
    LOOKUP16 TAN88_LO, TAN88_HI, c, b
    ld a, c
    ldh [hVSX], a
    ld a, b
    ldh [hVSX+1], a
    ld h, d
    ld l, e
    LOOKUP16 LOGCOS_LO, LOGCOS_HI, c, b
    ldh a, [hVLdist]
    add c
    ldh [hVLZ], a
    ldh a, [hVLdist+1]
    adc b
    ldh [hVLZ+1], a
    and a
    ret
.outside:
    scf
    ret
