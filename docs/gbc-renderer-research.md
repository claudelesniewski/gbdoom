# DOOM on the Game Boy Color — Renderer Research & Plan

Status: research / design proposal, **validated against the real E1M1 data** (see §5.1). No GBC code yet.
Scope of this phase: understand the original renderer, extract its concepts, and design a
renderer that can plausibly run DOOM E1M1, untextured, in real time on a stock GBC.

---

## 1. The machine we are targeting

| Resource | Game Boy Color | DOOM's original target (486DX/33) |
|---|---|---|
| CPU | Sharp SM83 (8-bit, Z80-like, **no multiply/divide**, no IX/IY) | 32-bit x86, hardware MUL/DIV |
| Clock | 8.39 MHz in double-speed mode → **~2.1 M machine cycles/s** | 33 MHz, ~10–15 MIPS |
| Work RAM | 32 KB (8 × 4 KB banks) + 127 B HRAM | 4–8 MB |
| Video RAM | 16 KB (2 × 8 KB banks) | 64 KB VGA |
| Display | 160×144, **tile-based** (8×8 tiles, 2 bpp, planar), 8 BG palettes × 4 colours | 320×200 linear 8-bit framebuffer |
| Cartridge | MBC5: up to **8 MB ROM** in 16 KB banks, 128 KB SRAM | hard disk |

Frame budgets (double speed, in M-cycles — the unit SM83 instruction timings are given in):

| Target fps | M-cycles per rendered frame |
|---|---|
| 30 | ~70 000 |
| 20 | ~105 000 |
| 15 | ~140 000 |
| 10 | ~210 000 |

Two facts dominate the whole design:

1. **Arithmetic is the enemy.** DOOM does everything in 16.16 fixed point with `FixedMul`/`FixedDiv`.
   On the SM83 a 32×32 software multiply costs well over 1 000 cycles; a divide is worse. A straight
   port of `linuxdoom-1.10` compiled with SDCC would plausibly run at a fraction of a frame per second.
2. **ROM is enormous and cheap; RAM is tiny.** An MBC5 cartridge gives us megabytes of
   lookup tables and precomputed data, and switching a 16 KB bank costs one 4-cycle store.
   The winning strategy is to **move work from run time to build time and into ROM tables**.

---

## 2. How the original renderer works (concepts extracted from the source)

Entry point: `R_RenderPlayerView` (`linuxdoom-1.10/r_main.c`):

```
R_SetupFrame → clear clip lists/drawsegs/visplanes/sprites
R_RenderBSPNode(root)   // walls, front-to-back; marks floor/ceiling regions; collects sprites
R_DrawPlanes()          // floors & ceilings (visplanes → horizontal spans)
R_DrawMasked()          // sprites & masked mid-textures, back-to-front, clipped by drawsegs
```

### 2.1 BSP traversal (`r_bsp.c`)
* The map is pre-split offline by a BSP builder into **convex subsectors**; walls into **segs**.
* `R_RenderBSPNode` walks the tree **front-to-back**: at each node `R_PointOnSide` picks the near child;
  the far child is visited only if `R_CheckBBox` says its bounding box covers an unfilled screen column range.
* Front-to-back order means **nothing is ever overdrawn**: each pixel is written exactly once
  (except sprites). This is DOOM's single most important idea and we keep it.

### 2.2 Horizontal occlusion: `solidsegs`
* A sorted list of screen-column ranges already fully covered by one-sided walls
  (`R_ClipSolidWallSegment`, `R_ClipPassWallSegment`).
* Seg screen extents are found via **angles**: `R_PointToAngle` (atan via slope table) for each
  endpoint, then `viewangletox[]`. Backface culling = angle span ≥ 180°.
* Missed optimisation: traversal never stops when the screen is full; it keeps testing bboxes.

### 2.3 Walls (`r_segs.c`)
* `R_StoreWallRange` computes, per visible seg range: perpendicular distance, **scale (≈1/z) at both
  ends** (`R_ScaleFromGlobalAngle`, one `FixedDiv` each) and a **linear scale step** — exact, because
  1/z is affine in screen x for a planar wall.
* `R_RenderSegLoop` then steps per column with pure additions: `topfrac += topstep`, etc.
  Two-sided lines draw upper/lower "step" walls and narrow the vertical window
  (`ceilingclip[]`/`floorclip[]`) — a **per-column vertical portal**.
* Lighting: sector light level, ±1 for axis-aligned walls ("fake contrast"), darkened by scale.

### 2.4 Floors and ceilings (`r_plane.c`)
* Walls only *mark* the column ranges above/below them into **visplanes** (one per
  height/flat/light combination). `R_DrawPlanes` converts those column ranges into horizontal spans
  (`R_MakeSpans`) and texture-maps each span using per-row distance (`yslope`, `distscale`).
* This whole machine exists **only to texture-map floors**. For flat-coloured floors it is unnecessary.

### 2.5 Sprites (`r_things.c`)
* Things in each visited subsector are projected into `vissprites`; after walls, they are sorted
  and drawn back-to-front. Each is clipped column-by-column against the saved `drawsegs`
  silhouettes (`R_DrawSprite`) — an expensive O(sprites × drawsegs) scan.

### 2.6 Pixel pushing (`r_draw.c`)
* `R_DrawColumn` / `R_DrawSpan`: texture lookup + colormap lookup per pixel, into a linear byte framebuffer.

### 2.7 What transfers to the GBC, and what doesn't

| DOOM concept | Keep? | Why |
|---|---|---|
| Front-to-back, zero-overdraw wall rendering | **Keep** | Pixel writes are precious. |
| Per-column vertical clip window (`ceilingclip`/`floorclip`) | **Keep** | Cheap, 8-bit, exact. |
| 1/z linear stepping across a wall | **Keep** | Turns per-column multiplies into adds. |
| Angle-based projection with atan tables | Replace | Log-domain rotate/project is cheaper and handles near-plane clipping. |
| Runtime BSP traversal + bbox tests | Replace | Most cost is spent proving things invisible; precompute it. |
| Visplanes / span texture mapping | **Delete** | Untextured floors are just "the colour between wall edges". |
| 16.16 fixed point everywhere | Replace | 8-bit screen space, 16-bit world, log tables for products/quotients. |
| Linear chunky framebuffer | Replace | GBC wants 2bpp planar tiles; generate tiles directly. |

---

## 3. Brainstorm: faster / more modern techniques

Ranked roughly by expected payoff. ★ = in the recommended plan.

### ★ 3.1 Log-domain arithmetic from ROM tables
Every expensive operation in projection is a product or quotient:
`x = cx + f·X/Z`, `y = cy − f·H/Z`, `X = dx·cos − dy·sin`.
With a 64 K-entry `log2` table (16-bit input → 5.11 fixed output, 128 KB = 8 ROM banks) and
specialised `exp` tables whose output is pre-scaled for their use (e.g. "screen pixels, 8.8"):

* multiply/divide = 2–3 lookups + 16-bit add/sub ≈ **60–80 cycles** (vs. 300–1 000+ for shift-and-add).
* Division costs the same as multiplication — that is what makes per-seg setup affordable.

Measured with a simulation of the exact table formats (`tools/experiments/logproj.py`), over 200 000
random vertices up to 4 000 units away on a 160-px-wide screen:

```
screen-x error px: median 0.0039  p99 0.0242  max 0.0354
wall-edge y error px (on-screen): max 0.0835
```
Sub-pixel everywhere, so log arithmetic costs no visible accuracy. Shared vertices are projected
once per frame (vertex cache with a frame stamp; the stamp advances only when the player moves, so turning reuses it), so neighbouring walls cannot crack apart.

### ★ 3.2 Replace the BSP with a precomputed convex-cell & portal graph
DOOM's BSP is generic; we know the map in advance. Offline, decompose each sector into a small number
of **large convex cells** (merging BSP subsectors back together; minimising portal count, not tree balance).
Edges of a cell are either **walls** or **portals** to a neighbouring cell. At run time:

```
render(cell, xl, xr):              // xl..xr = screen-column window, initially full screen
  for each edge of cell facing the viewer:
     project endpoints (vertex cache), clip to [xl, xr]; skip if empty
     if wall:   draw columns, close them
     if portal: draw upper/lower steps, narrow per-column y-window,
                render(neighbour, clipped_xl, clipped_xr)
```

* **Visibility for free:** only cells actually seen through portals are ever touched.
  No bbox tests, no node side tests, no `solidsegs` list.
* **Correct order for free:** inside a convex cell no edge hides another, and sibling portals
  cover disjoint column ranges, so the DFS order is front-to-back per column — DOOM's no-overdraw
  property is preserved.
* **Doors and lifts still work:** only topology is precomputed; heights are read live from WRAM.
  A closed door is a portal whose vertical window is empty.
* **Sprites get exact clipping cheaply:** an object inside a cell can only be hidden by things that
  were drawn *before* that cell was visited, so snapshotting the y-window over the sprite's columns
  at visit time replaces DOOM's O(sprites × drawsegs) silhouette scan.
* This is the Build/Descent/"portal engine" lineage — one step more modern than DOOM, and a much
  better fit for an 8-bit CPU.

(Alternative considered: keep the BSP but bake a **per-viewer-cell pruned & side-resolved tree**
into ROM — even compile it into straight-line SM83 code. Viable fallback, but the portal approach
is simpler and naturally view-dependent.)

### ★ 3.3 Delete visplanes: floors and ceilings as column spans
For flat shading, the region between `ceilingclip` and a wall's top edge *is* the front sector's
ceiling. Emit it as a span directly in the wall loop. DOOM's distance darkening of floors is kept
cheaply: floor distance depends only on screen row, so a few **row thresholds per distinct
floor height** (computed once per frame) split floor spans into 2–3 shade bands.

### ★ 3.4 Span lists per column, then tiles generated directly in GBC format
Each column ends a frame as a short ordered list of `(y, colour)` transitions — produced
naturally in order, because front-to-back rendering fills each column from the outside in
(top spans grow downward, bottom spans grow upward; concatenate).

A rasteriser then builds 2 bpp planar tile data **one 8-pixel-wide strip at a time**:
* Tiles are laid out **column-major** in the buffer, so a 96-pixel strip is 192 contiguous bytes.
* With 2-pixel-wide columns (80 effective columns), a tile row is fully described by the 4 column
  colours = one byte of state → two 256-byte page-aligned LUTs give the two bitplane bytes.
* Between transitions the row bytes repeat, so runs are written with the **stack-pointer trick**
  (`push de` = 2 bytes = one 8-pixel row in **4 cycles**), jumping into an unrolled block.

Cost: ~0.5 cycle per pixel for runs plus ~35 cycles per transition.
Ordered dithering (alternating row patterns) turns 4 shades into ~7 at no extra cost.
The live ROM uses a 1-pixel checker of the two neighbouring palette colours for the odd shades. §5.6 compares it with other patterns and shows how the web page presents it.

### ★ 3.5 Hardware-assisted presentation
* Double-buffer tile data across the two VRAM banks; flip by switching BG map (`LCDC` bit 3).
* Upload with **HDMA/GDMA** (≈ 16 cycles per 16 bytes) during VBlank/HBlank: ~4 KB per frame is
  well within the ~4.5 KB per video frame the hardware can move.
* Status bar on the **Window layer**, weapon as **OAM sprites** — both cost zero per frame.
* View bob via `SCY`, for free.

### ★ 3.6 "Timewarp" turning at 60 Hz (borrowed from VR)
VR headsets re-project the last frame to the latest head rotation. On the GBC, a small yaw change is
almost exactly a horizontal shift — which the `SCX` register does for free. So between full renders
(at ~12–20 fps) the VBlank handler shifts the image by the turn accumulated since the frame
was rendered. Render a small guard band (8–16 px per side) so newly revealed edge columns are
valid. Turning — the motion the eye judges most harshly — would then respond at 60 Hz.

*As built:* there is no guard band. The revealed edge mirrors the view's own edge: BG map columns 20-25 show the view's columns 19-14 and columns 26-31 its columns 5-0, with the CGB's horizontal-flip attribute (`MapIndices`, `MapAttrs`). It is set up once at start: the tiles behind those entries are the frame's own, so it costs nothing per frame. Before, the bar was black.

![The left edge mid-turn, 32 px of shift: before (black bar) and after (mirrored)](img/edge-compare.png) Each frame is rendered at the angle the turn will have reached when it is shown, so a steady turn needs only the shift built up while the frame is on screen. Two details matter:

* **The shift's scale.** A view column turns by 130 BAM per pixel at the centre (focal length 80 px) and 261 at the edges. A single `SCX` value cannot match both. It was 102.4 BAM per pixel, the average over the screen, which made the centre move 27 % too far between frames and jump back by that much at each new frame: 3–5 px in heavy views. It is now 124, the best fit over the middle half of the view. With the angles logged per VBlank in PyBoy, the centre's error is now at most 0.8 px, against 5 px before. The edges still jump by up to about 40 % of the shift, which no uniform scroll can avoid.
* **Release.** The frames already rendered when the button is let go overshoot by the predicted lead, which was up to about 20 px of shift back. Coasting the turn on to the predicted angle, as walking does (§5.3), removed that shift but made aiming overshoot by up to 12 VBlanks of turn (about 22°) in heavy views, so it was dropped: the frames in flight are shifted back instead, which the centre-true scale now does to within a pixel.

### ★ 3.7 Fog culling (DOOM's light diminishing, weaponised)
With 4–7 shades, distant walls are black anyway. Stop portal recursion beyond the distance where
everything quantises to black. That caps the worst case in large open areas and looks like DOOM.

In practice the governor sets the fog at 384–1536 units, well short of black, so a fogged window left black read as holes, most visibly while turning. Now a portal beyond the fog is drawn as a **backdrop**: a wall at the fog distance across its open columns, with the back sector's ceiling and floor above and below it (their heights projected at that distance, so the floor and ceiling run on to a horizon), and the wall in the shade the sector's light gives at that depth.
It reuses `MakeEdge` with a zero step and `DrawWallS`. The model has the same rule (`Renderer.fog_wall`), and `rcheck.py` gives 0 differing views at fog 384, 512 and 1024 (with random doors). It costs about 3 % of `RenderView` at fog 512 and under 1 % at 1024.

### ★ 3.8 Dynamic resolution
If the previous frame was slow, drop from 80 to 40 effective columns (4-px columns). Column and
raster cost halve; geometry cost does not change. It is a cheap safety valve for heavy scenes.

*As built* (`hHalf`, `Renderer.half`): the 80-column buffers stay, and only the even columns are rendered.
* `SCREENCOL` (`ScreenCol` before round 8) rounds a piece's ends to the first even column, so every window and range starts and ends on an even column.
* The column loops step two columns (`hStr2`). `MakeEdge` doubles each edge's step, so edge row k of a range is exactly the 80-column row at column 2k.
* A portal's window for the cell behind ends two columns after its last open column.
* The rasteriser's odd columns read the even columns' span lists, so each render column is 4 pixels wide. Things are still drawn 2 pixels wide, clipped by the even column's window (`MergeClip`).
* Bit-exact with the model: `rcheck.py` and `tcheck.py` give 0 differing views in both modes (with `GBHALF=1`), also with fog and random doors.

Measured on the simulator, 40 columns against 80:

| views | `RenderView` | raster | things | whole frame |
|---|---|---|---|---|
| 208 random, fog off | 128 k → 103 k (−19 %) | 28.6 k → 26.7 k | unchanged | 169 k → 142 k (−16 %) |
| 60 near-bound (over 230 k at fog 384), at fog 384 | 258 k → 212 k (−18 %) | 39.1 k → 35.2 k | unchanged | 337 k → 286 k (−15 %) |

Range setup is unchanged, which is why the saving is under the column work's share. The 80-column mode pays little for the stride and the rounding: the full pose survey's median is 13.3 fps against 13.4 before the change.

The pose survey in 40-column mode (`GBHALF=1`, fog off, 7952 poses) gives the ceiling of this valve:

| mode | p1 | p10 | median | ≥ 10 fps | `RenderView` median |
|---|---|---|---|---|---|
| 80 columns | 4.5 | 6.2 | 13.3 | 64 % | 101 k |
| 40 columns | 5.3 | 7.2 | 15.6 | 73 % | 81 k |
The game uses it as the governor's top level, level 6: fog at 384 units and 40 columns (§5.3). At rest the fog refines back to 80 columns first, then out to off.

### 3.9 Offline map optimisation
Merge collinear segs, drop two-sided lines with identical properties on both sides (trigger lines),
remove sub-pixel detail, translate coordinates into a 16-bit-friendly range, and precompute
everything static (wall normals, lengths, light-adjusted colours). The render map is separate from
the gameplay map.

### 3.10 Game-side reuse
The cell graph and a cell-to-cell **PVS** (bitset per cell, a few KB of ROM) replace DOOM's REJECT +
BSP line-of-sight checks (`P_CheckSight`) for monster AI — the other big CPU consumer.

### 3.11 Ideas considered and rejected (for fun)
* **Pre-rendered frames for every position × angle.** E1M1 at a 32-unit grid × 64 angles ≈ 200 k frames;
  even compressed that is hundreds of MB. 8 MB ROM says no.
* **Per-column raycasting through cells.** ~80 rays × several cells × several edge tests costs more than
  projecting each visible edge once.
* **Tile-library rendering** (pick precomputed "edge" tiles instead of generating pixels): elegant, but
  CGB palette limits make multi-colour cells awkward, and the raster pass is not the bottleneck.
  Revisit only if VRAM bandwidth becomes the limit.
* **Splitting the work across two link-cabled Game Boys.** The serial link moves ~32 KB/s at best;
  one frame would take ~1/8 s just to transfer.
* **A coprocessor in the cartridge.** It would work, but it is cheating. The rule is a stock GBC with a
  standard MBC5 cartridge.

---

## 4. Proposed pipeline

```
          BUILD TIME (PC, Python/C)                         RUN TIME (GBC, SM83 asm)
 DOOM1.WAD ─► E1M1 parse ─► convex cells + portals ─┐
                         ─► PVS, colours, lights    ├─► ROM image (map + tables)
 math ─────► log/exp/sin/cos/LUT tables ────────────┘
                                                        input ─► game tic (16-bit, simplified)
                                                          │
                                                          ▼
                                        locate viewer cell, transform cached vertices (log domain)
                                                          │
                                        portal DFS: walls/steps → per-column span lists, y-windows
                                                          │      (+ sprite y-window snapshots)
                                        sprites: prescaled masks, clipped by snapshot
                                                          │
                                        strip rasteriser: span lists → 2bpp tiles (WRAM)
                                                          │
                                        HDMA → back VRAM bank ─► flip at VBlank ─► SCX timewarp
```

Proposed display layout: 3D view **160×96** (240 tiles, which fits one VRAM bank's 256 addressable
tiles for double buffering), rendered as **80 columns × 96 rows**, with a 48-px status bar on the
Window layer. Option: 160×112 with a mid-frame tile-addressing switch.

Memory (WRAM): vertex cache ~2 KB, span lists ~2 KB, clip windows <1 KB, tile buffer 3.75 KB,
dynamic sector state <1 KB, mobjs ~4 KB → comfortably under 32 KB. Map, tables and code are in ROM
(estimate < 2 MB including 1 MB of math tables).

---

## 5. Performance estimate (original paper estimate)

Costs in double-speed M-cycles, from hand-counted SM83 sequences (e.g. a 16-bit log lookup with bank
switch ≈ 25 cycles; `push de` row write = 4 cycles). Scene sizes are educated guesses for E1M1
(≈470 linedefs, ≈730 segs, ≈240 subsectors — **to be verified** against the real WAD).

| Stage | Typical view | Heavy view (courtyard / long sightlines) |
|---|---|---|
| Vertex transform & projection (≈250 each) | 80 → 20 k | 180 → 45 k |
| Edge tests / portal bookkeeping (≈60 each) | 150 → 9 k | 360 → 22 k |
| Wall-range setup (≈400 each) | 35 → 14 k | 80 → 32 k |
| Column steps (≈70 each) | 240 → 17 k | 480 → 34 k |
| Strip raster (7.7 k + ≈35 per transition) | 560 → 27 k | 720 → 33 k |
| VRAM DMA, frame overhead, HUD | 7 k | 7 k |
| **Renderer total** | **≈94 k** | **≈173 k** |
| Game logic (simplified, 16-bit) | ≈25 k | ≈25 k |
| **Frame total** | **≈119 k → ~18 fps** | **≈198 k → ~10 fps** |

Hand-written assembly rarely hits paper estimates; applying a 1.3–1.5× reality factor:

* **Typical scenes: ~12–14 fps. Heavy scenes: ~7–8 fps** before the safety valves.
* Fog culling and dynamic resolution should keep the worst case **≥ 10 fps**.
* Timewarp makes turning feel 60 Hz regardless.
* For comparison, a straight C port with 16.16 maths would likely be one to two orders of magnitude slower.

These numbers are the first thing to validate (Phase 2 below) before writing much assembly.

### 5.1 Checked against the real E1M1 (shareware `DOOM1.WAD` v1.9)

Everything here is reproducible with the tools in this repo:

```
python3 tools/mapcomp/stats.py wad/DOOM1.WAD E1M1
python3 tools/mapcomp/build.py wad/DOOM1.WAD E1M1 build/maps          # cells, portals, SVG (the game now uses tools/mapcomp/map.sh, §5.7)
gcc -O2 -o build/ref tools/refrender/ref.c -lm
build/ref build/maps/E1M1.cells verify 5000 1                          # vs brute-force raycaster
build/ref build/maps/E1M1.cells sample 4000 7 build/s.csv -doors       # cost statistics
python3 tools/refrender/stats.py build/s.csv
```

**Map statistics.** These match the figures used above: 475 linedefs, 648 sidedefs, 467 vertices,
732 segs, 237 subsectors, 236 nodes, 85 sectors, 138 things. The map is 4576 × 2816 units, so
coordinates fit 16-bit fixed point (13.3) after re-centring. There are 38 distinct floor/ceiling
heights and 8 light levels.

**The convex-cell portal graph works on real DOOM geometry.** The map compiler
(`tools/mapcomp/cells.py`) rebuilds each subsector's exact polygon from the BSP. It then splits
every boundary into wall and portal pieces and greedily merges same-sector cells while they stay convex.

* 237 subsectors → **199 convex cells**.
* 353 wall pieces, 401 sector-boundary portals and 357 implicit portals.
* 30 "void" edges, which the renderer treats as walls.

*Later:* §5.7 replaces this decomposition. Cells are now cut from the sectors' outlines with no BSP: 190 cells, 978 pieces and 246 implicit portals. `build.py --bsp` still makes the cells described here.

![E1M1 cells](img/e1m1-cells.png)

**The portal renderer is correct.** `tools/refrender/ref.c` implements the run-time algorithm of §3.2–3.4
at 80 × 96 with 7 shade levels. An independent brute-force raycaster in the same file checks it.
Over 5 000 random views there were **zero holes**, and the two renderers agreed on **99.9995 %** of pixels.
The raycaster leaves its own gaps where several segs meet at a vertex; those pixels are excluded from the comparison.

One design fix came out of this. A *near plane* is wrong for a portal engine: the player can stand
0.07 units from an implicit portal, and every edge of a tiny cell can lie inside any sensible near
distance. Clipping to the **left/right frustum planes** instead, which is what DOOM's angle clipping does,
fixed every case.

| Start view | View east | Heaviest view found (west room, looking across the courtyard) |
|---|---|---|
| ![](img/view-start.png) | ![](img/view-east.png) | ![](img/view-heaviest.png) |

**Measured workload** over 4 000 random player positions and angles (doors open, 80 columns),
with cost weights per operation in double-speed M-cycles:

| Per frame | mean | median | p90 | p99 | max |
|---|---|---|---|---|---|
| Cells visited | 23 | 12 | 64 | 103 | 166 |
| Edge pieces tested | 156 | 78 | 430 | 706 | 1249 |
| Unique vertices projected | 39 | 32 | 78 | 120 | 152 |
| Wall / portal ranges drawn | 12 / 13 | 10 / 6 | 25 / 38 | 35 / 76 | 41 / 107 |
| Portal column steps | 104 | 80 | 232 | 382 | 536 |
| Span transitions (raster events) | 230 | 208 | 411 | 606 | 722 |
| **Renderer cost (k M-cycles)** | **81** | **66** | **153** | **209** | **306** |

Compared with the paper estimate:

* **Typical views are cheaper than guessed:** a median of 66 k against ≈94 k. Fewer vertices are visible than I assumed.
* **The heavy tail is much heavier:** the worst views cost 2× the "heavy" guess. Long sightlines across the
  courtyard cross 100–170 small cells through narrow windows. In the slowest 10 % of views the cost is spread evenly:
  * portal range setup: 15 %
  * portal column steps: 15 %
  * vertex projection: 13 %
  * raster: 12 %
  * back-face tests: 17 %
* Implicit (same-sector) portals change nothing on screen. They now pass the window straight through with no per-column work.

**Frame rate** (renderer plus 25 k for game logic; the second figure applies a 1.5× hand-assembly reality factor):

| Configuration | median fps | p10 fps | worst view |
|---|---|---|---|
| 80 columns | 23.0 → **16.9** | 11.8 → **8.2** | 6.3 → 4.3 |
| 80 columns + fog at 1024 units | 23.1 → **17.0** | 13.7 → **9.6** | 7.2 → 5.0 |
| 40 columns + fog (dynamic-resolution floor) | 25.7 → **19.1** | 16.0 → **11.4** | 8.5 → **5.8** |

**Verdict.** The plan holds up. Typical E1M1 views come in around **17–19 fps**. With fog and dynamic
resolution, 90 % of views stay at or above **~11 fps**. A few spots looking across the courtyard
still drop to **~6 fps**, and timewarp turning is what keeps those spots tolerable. The remaining
gap is concentrated, which gives the next optimisation targets:

1. **A better convex partition** (e.g. Hertel–Mehlhorn per sector instead of BSP leftovers) to cut cell and piece
   counts on long sightlines.
2. **Back-face tests from cached projections:** compare two already-computed screen x values instead of
   evaluating a line equation.
3. **Window-width LOD:** stop recursing through portals narrower than one column at long range.

The per-operation cycle weights above were hand estimates. §5.2 replaces the main ones with measurements.

### 5.2 Measured on SM83 code (Phase 3)

The core routines now exist in SM83 assembly (`gb/src/`). The toolchain is in `tools/gbasm/`:

* an RGBDS-subset assembler (no RGBDS binary was reachable from the build machine);
* a cycle-counting SM83 simulator;
* a bench harness that checks every routine against a Python reference on thousands of random cases before timing it.

All results are in double-speed M-cycles.

| Routine | Old weight | Measured | Notes |
|---|---|---|---|
| `VertexAngle` + `VertexView` | 250 | **247 + 95** | Angle error ≤ 2 BAM; log-distance error ≤ 1.4/2048; screen x within 0.05 column |
| `DrawWall`, per column | 70 | **194** | Ceiling, wall and floor spans; 3 list appends with merge of equal shades |
| `DrawPortal`, per column | 110 | **172** / 227 / 229 / 276 | Without a step / with an upper step / with a lower step / with both |
| Strip raster | 7 680 + 35 per span | **488 per strip + 128 per event + 30 per span** | Exact fit over 60 real frames; 21–58 k per frame |

A raster *event* is a row where any of a strip's 4 columns starts a new span.

**Cross-check on a full emulator.** The demo ROM below times `RasterFrame` with the GBC hardware timer in PyBoy.
It reads 38 656 cycles for the start view; the simulator gives 38 648. That is within one timer tick.

Two design changes came out of the measurements:

* **Page-interleaved span lists.** Entry *i* of column *x* sits at page `LP0+i`, offset `2x`. With `C = 2x`, an append only reloads `H`.
* **A 16 KB pattern table** indexed by the shades of a strip's 4 columns. It gives both dither phases of a tile row in one lookup per event, instead of masking 4 bytes per changed column.

Each change saved about 20 %.

**Revised frame rate.** These figures use the measured weights, with no fudge factor. They include 25 k cycles of game logic, over 4000 random E1M1 views with doors open:

| Configuration | median fps | p10 fps | worst view |
|---|---|---|---|
| 80 columns | **16.7** | **9.0** | 5.1 |
| 80 columns + fog at 1024 units | **16.8** | **10.0** | 5.8 |
| 40 columns | **21.7** | **12.1** | 6.7 |
| 40 columns + fog (dynamic-resolution floor) | **21.7** | **13.3** | **7.4** |

The column loops and the raster cost about 3× what I guessed. The guesses for everything else were generous, so the totals land where the old "1.5× reality factor" column predicted.
Where the cycles go, with measured items marked [m]:

| View | Cycles | Biggest items |
|---|---|---|
| median | 101 k | portal columns [m] 29 %, raster [m] 22 %, vertices [m] 14 %, wall columns [m] 12 % |
| p90 | 208 k | range setup 18 %, vertices [m] 17 %, raster [m] 16 %, portal columns [m] 16 %, back-face tests 13 % |
| p99 | 279 k | raster [m] 21 %, portal columns [m] 20 %, range setup 15 %, back-face tests 15 %, vertices [m] 14 % |

Range setup is now the largest unmeasured item. It covers projecting a wall's two ends and computing the per-column edge steps through log tables.

**Display skeleton.** `gb/demo/demo.asm` runs the real rasteriser on E1M1 views. The views were rendered by the reference renderer
and packed as the span lists the column loops would produce (`tools/gbasm/mkframes.py`). For each view the ROM:

1. loads the span lists;
2. rasterises them into the column-major tile buffer;
3. GDMAs the buffer into the back VRAM bank over two VBlanks;
4. flips the BG map, which double-buffers through the two VRAM banks.

The HUD is a placeholder band. The views are the player start, then views at the 50th to 99.9th percentile of modelled cost.
PyBoy screenshots match the reference renderer pixel for pixel. The only difference is 4 pixels in one view, where spans were merged to fit the 13-slot list limit.

![GBC demo screenshots](img/gbc-demo.png)

Reproduce with:

```
python3 tools/gbtables/gen.py build/tables
python3 tools/gbasm/asm.py gb/bench/bench.asm -I gb/include -I gb/src -I build/tables -o build/bench.gbc --sym build/bench.sym --lst build/bench.lst
(cd tools/gbasm && python3 bench.py ../../build/bench.gbc ../../build/bench.sym)
(cd tools/gbasm && python3 mkframes.py ../../build/ref ../../build/maps/E1M1.cells ../../build/demo)
python3 tools/gbasm/asm.py gb/demo/demo.asm -I gb/include -I gb/src -I build/tables -I build/demo -o build/demo.gbc
(cd tools/gbasm && python3 demo_run.py ../../build/demo.gbc 13 ../../build/demo)
```

### 5.3 Live on the GBC (Phase 4)

The whole renderer now runs in SM83 assembly. It covers cell/portal traversal, angle-space clipping, range setup, the column loops and the raster.
`gb/game/game.asm` is a playable ROM: you walk E1M1 with collision, a HUD and 60 Hz turning.

![E1M1 on the GBC, live](img/gbc-game.png)

**Correctness.** `tools/gbmodel/gbrender.py` is a bit-exact Python model of the renderer, and it is the spec.
`tools/gbmodel/rcheck.py` runs `RenderView` in the cycle-counting simulator and compares every column's span list with the model.
All 1500 views tested are identical. The model in turn matches the C reference renderer on 99.96 % of cells. The remainder are log-table rounding at silhouette edges.

**Cost over 1000 random E1M1 views** (doors open, 80 columns, double-speed M-cycles; the game adds about 15 k for input, collision, the HUD and the DMA interrupts):

| | mean | p50 | p90 | p99 | max |
|---|---|---|---|---|---|
| `RenderView` | 164 k | 113 k | 386 k | 608 k | 804 k |
| `RasterFrame` | 31 k | 29 k | 46 k | 61 k | 72 k |
| frame total | 210 k | 162 k | 441 k | 669 k | 864 k |

That is **12.9 fps median, 4.8 fps at p10 and 2.4 fps in the worst view**. 61 % of views reach 10 fps. Scripted walks in PyBoy show 10–14 fps on average, with 7–20 fps on the HUD counter.
This is below the 16.7 fps that §5.2 predicted. The miss comes from the two parts §5.2 had not measured: traversal and range setup.

A typical view examines 173 wall pieces in 26 cells and sets up 38 ranges. A profile by routine:

| Item | Share of `RenderView` |
|---|---|
| `DoPiece`: back-face and window tests, record fetch | 33 % |
| Column loops (wall and portal) | 22 % |
| `GetVertex` + `VertexAngle` | 15 % |
| `MakeEdge`: per-column edge steps | 9 % |

Three cuts brought `DoPiece` down by about 5 % in total:

* An axis-aligned early cull. It is a coordinate compare, using flag bits set by the map compiler.
* Reuse of the shared vertex of chained pieces. In E1M1, every piece's start is the previous piece's end.
* Copying the record to HRAM only for pieces that pass the window test.

The per-piece code is now close to minimal. Big further gains need fewer pieces examined, not cheaper ones (see the next steps).

**Narrow ranges.** Range setup costs about 2,000 cycles a range, whatever its width, and a third of the ranges in heavy views are one column wide (18 % in random views). Two cuts:

* A range one column wide needs only each edge's start. It skips the last column's angle, `LogCos` and every edge step, and its wall shade reuses the first column's log sine (the middle column is the first).
* The 8.8 fast column loop saves about 19 cycles per edge per column. Qualifying for it costs about 360: the last column's angle, the largest log height and the edge copies. Ranges up to `SLOWW` (6) columns wide now always take the 16.8 loop.

A one-column range now costs 1,205 cycles instead of 2,012. On the 30 heaviest poses `RenderView` falls by 4.7 % (380.6 k → 362.6 k); on 200 random poses by 2.3 %. The output is unchanged: the model needs no change, and `rcheck.py` and `tcheck.py` still give 0 differing views.

**Fewer round trips (round 6).** A profile of the `cyclecheck.py` views by label found no single large cost, but many loads and stores that only move values between registers, HRAM and WRAM. The cuts, all bit-exact, with their share of the total:

* **Vertices.** `GetVertex` subtracts the player's position straight from the map bank (a vertex's x and y pages are 3 apart, so `INC H` keeps the carry) and enters `VertexAngle` after its own subtraction (`VertexAngleD`). The angle and log distance come back in DE and BC and go into the vertex cache from there, not through HRAM and a second cache read. About 70 cycles less per vertex: the total −1.1 %.
* **Column loops.** The ceiling span is emitted as soon as yc is known, and yf stays in B for the wall (wall loop) or the floor (portal loop): 6–7 cycles a column. A second edge step in a column sets only L. Together −0.8 %.
* **`MakeEdge`.** `hEi` holds the edge's address, `LOW(wSE + 6·edge)` (bit 1 still selects the rounding), and the step reuses the start's pointer, so `EdgePtr` is gone: −0.6 %.
* **`DoPiece`.** A chained vertex a is recognised by comparing it with the last b's index in `hPVb` (a degenerate vertex clears it), so `wPrevV` and its two stores a piece are gone; the rest of the record is found from `hPPtr` (no `wRecF`): −0.4 %.
* **`ProjectThing`.** The row table loop skips the 24-bit clamp test while the row stays in 0..255, and the row writers of the sprite's 4 colours come from `BlkTab` (56 bytes after `ShadeTab`), not through `CMapTab` and `BlkEnd` one colour at a time: −0.55 %.
* **Sprite runs.** A run's bytes are the slot-page offsets `ThRun` reads, `P_ROWS + j0`, `P_ROWS + j1` and `P_BLK + 2c` (`mkthings.py`; `gbrender.py` decodes them): 7 cycles a run, `DrawThings` −3.4 %.
* **Once a frame.** `ClearColumns`, `ThingsBegin` and `FillHoles` moved to `SHADEBANK`, after `BlkTab`. `ClearColumns` fills with `PUSH` from the top down, so an interrupt's pushes land only on bytes not written yet; `wClip`'s first 16 columns are stored plainly, so SP stays 32 bytes above cartridge RAM, as for `RasterFrameEI`. `ThingsBegin`'s loop is unrolled 8 times and `FillHoles` scans the columns through HL. About 1.9 k cycles less a frame, −0.9 %.

On the `cyclecheck` views the total falls by 4.7 % (9.11 M → 8.69 M M-cycles: `RenderView` −5.9 %, `DrawThings` −3.4 %, `RasterFrame` unchanged), and by 4.8 % in 40 columns. ROM0 has 282 bytes free instead of 12. `rcheck.py` (300 views each: doors open, random doors, fog 512, and 40 columns without fog and at 384) and `tcheck.py` (300 views, 150 near things, 60 near in 40 columns, and `GBMOVE=1` 100 views and 100 near) give 0 differing views, and the old and new `ClearColumns` + `FillHoles` agree on 300 random clip and list states.

**Vertex and exponent calls (round 7).** A second profile by label puts `DoPiece` first (15 %), then the raster, `MakeEdge` and the column loops; `VertexAngleD` is 4.9 % and `Exp24` 2.4 %. Two bit-exact cuts:

* **`VertexAngleD`** no longer stores the angle and log distance in HRAM: only `VertexAngle` (things and monsters) does, after calling it. The `LDIST` and `ATAN` lookups share one bank-half computation instead of saving the index on the stack. −0.5 %.
* **`Exp24` inline** (macro `EXP24`) in `MakeEdge`'s start and step and in `ProjectThing`'s x offset. Its common path (C = 0) jumps straight past the caller's range test. The one-column case of `MakeEdge` moved after the routine so the branches stay in range. Inlining the other four calls in `ProjectThing` would cost about 160 bytes that ROM0 lacks. −0.6 %.

On the `cyclecheck` views the total falls by 1.1 % (8.69 M → 8.59 M M-cycles: `RenderView` −1.5 %), and by 1.3 % in 40 columns. `rcheck.py` (300 views with random doors, and 300 in 40 columns) and `tcheck.py` (300 views and 150 near things) give 0 differing views.

**Screen columns from a table (round 8).** On the 40 heaviest poses of the survey (450–630 k M-cycles each) `DoPiece` is 21 % of the cost, and its two `ScreenCol` calls a piece cost about 40 cycles each: a 2-bank `TAN88` lookup, the rounding, and the 40-column test. `gen.py` now writes the rounded column itself, `(TAN88 + 127) >> 8`, as a one-byte table in bank 54, and the first even column for 40-column mode in bank 55. The macro `SCREENCOL` picks the bank as 54 + `hHalf` and reads the table through DE or HL in place, so `DoPiece` loses the calls, the `PUSH`/`POP` around the first one and `ScreenCol` itself. About 17 cycles each. Bit-exact: `cyclecheck` 8.59 M → 8.50 M M-cycles (−1.0 %; −1.2 % in 40 columns), `rcheck.py` and `tcheck.py` 0 differing views in both modes.

**Small vertex cuts (round 9).** On the heavy poses about 36 pieces a view end left of the window and 16 lie outside the view. Both are known only after both vertices are projected. An earlier reject on vertex b alone would not be exact (a piece whose a wraps past 180° covers the right edge), and they average only 0.6 per cell, so they stay. Two exact cuts instead:

* **`VertexAngleD`.** When the larger of |dx|, |dy| is below `$4000` (nearly always in E1M1), both log lookups use `LOOKUP16` on the tables' first banks instead of `LOOKUP64`: about 14 cycles a vertex.
* **`DoPiece`.** Vertex b stays in BC (then HL) from the record to `GetVertex`, so `hPVb` is no longer read back, and the chained test compares the bytes directly: about 5 cycles a piece.

`cyclecheck` 8.50 M → 8.48 M M-cycles (−0.26 %; −0.30 % in 40 columns), and −0.35 % on the 40 heaviest poses. `rcheck.py` and `tcheck.py` (also `GBMOVE=1`) give 0 differing views. ROM0 keeps 48 bytes free in the game, for the fist's code. Inlining `GetVertex`'s cached case for vertex b was tried (after moving `Start`'s state setup to `ASSETBANK` for room) and gains nothing: b is rarely cached there, since a cell's next vertex is usually new.

**Game loop.** The renderer writes tiles to SRAM at `$A000`. Four VBlank-time GDMAs of 1280 bytes then copy them into the hidden VRAM bank, and LCDC bit 3 flips the BG map.
The HUD lives in the window layer, so a flip never touches it. A 32 Hz timer drives movement, so speed does not depend on frame rate (every tick is moved, in steps of at most 3 ticks).

**Collision** uses the convex cells directly, with no blockmap.

* For each line of the player's cell, a half-plane test gives the signed distance. Walls block within 16 units.
* Passable portals (step ≤ 24, headroom ≥ 56) hand the player to the neighbour cell.
* Blocked moves retry along x and along y, which gives wall sliding.
* Axis-aligned lines use a compare instead of two multiplies.

`TryMove` costs about 4.6 k cycles. `tools/gbgame/movecheck.py` checks it bit-exact against Python over 20 000 random moves.

**Collision order.** At first, walls were tested as infinite half-planes. Where a wall continues in a straight line as a portal, the wall's line blocked the portal: on y = −2880 near the start, a wall runs from x 968 to 1216 and a portal continues from 1216 to 1344.
`TryMove` now works in two passes per cell:

1. Passable portals: if the point is beyond one, continue in the neighbour cell.
   With the outline cells (§5.7), one side of a cell can be several collinear pieces: the hangar's south side, on y = −3680, holds three portals and two wall stubs. The point is beyond all of their lines at once, so the first portal in the list took the player to the wrong neighbour, which then blocked the move: the steps south out of the hangar could not be walked.
   So a portal is taken only if the point also lies within its extent along the line's major axis (0 ≤ t ≤ d). If none holds the point, the first portal crossed is taken, as before; that case is a point past a corner. The cell data has 202 collinear pairs of pieces with a portal among them, 9 of them sloped.
2. Blocking lines: the point must not be beyond one. Within RADIUS of an axis-aligned line, it is blocked only alongside the segment, ± RADIUS (a coordinate compare).

Pieces that round to zero length are dropped from the collision data. With the axis flag, they had acted as invisible infinite lines in the nukage room.

**Doors and the exit.** The four door sectors of E1M1 (closed in the WAD) get a slot in the sector record's spare byte.
The renderer reads a door's current ceiling from RAM, and draws a closed door as a wall. Both are bit-exact against the model with random door heights: `rcheck.py ... 768 random`.
Door portal lines carry a collision flag:

* A shut door blocks like a wall, and walking into it opens it.
* After about 4 s open, it closes. If the player would be caught under it once it is too low to pass, it reopens.

Touching the exit switch (linedef 330) stops the game and shows the time in the HUD.
`tools/gbgame/autoplay.py` plays the real ROM in PyBoy. It plans a breadth-first path of cells and walks from portal midpoint to portal midpoint, setting the angle directly. It goes from the start to the exit switch, through three doors, in **25 s** of level time. This meets the Phase 5 exit criterion. The route does not need the lift (moving floors, §5.4).

**NudgeView.** When the eye is exactly on a portal line, the portal is culled edge-on and the view breaks.
Measured against the reference, that leaves 4187 wrong cells per view on the line, 174 at 1 unit away, 34 at 2 and 7 at 3.
The render position is therefore pushed at least 3 units inside the cell. The collision position stays where it is. This costs about 4.5 k cycles.

**Timewarp turning (§3.6).** The VBlank interrupt reads the pad and turns the *live* angle every VBlank. It then scrolls the shown frame by SCX = (shown − live) / 102.4 px, so the view pans at 60 Hz, whatever the render rate.
On its own, this hit its ±24 px clamp during a steady turn. The time from snapshot to display is about 7 VBlanks.
So each frame is now rendered at a predicted angle: the live angle plus the current turn rate times the last measured latency. With that, steady turns stay close to centred. A + Select toggles timewarp, to compare (Select alone before the shotgun, §5.4).

**Movement prediction.** Walking is predicted the same way. After the real move, `Predict` adds the move held now, continued from the last 32 Hz tick to the expected display time: the tick fraction at the snapshot (read from `TIMA`) plus the expected snapshot-to-display time. That is about 34 units when walking with the usual latency of 7 VBlanks, capped at 54, the longest real step. If the real move slid along a wall, only that axis is predicted.
The predicted point is checked with `TryMove`, like a real move, which also finds its cell. `hCell` holds that cell only while `RenderView` runs.
If the point is blocked, half the distance is tried (down to 8 units); then the last predicted view is kept while it is still ahead of the player; otherwise the real position is shown.
`TryMove` also reports whether `NudgeView` would move the point; `movecheck.py` checks this flag. Only about 3 % of points need the nudge, so it is usually skipped.

The first version (extrapolate by the previous frame's latency, snap back to the real position on release) made walking "jumpy on every step". `tools/gbgame/motionlog.py` measures why. It hooks `RenderView` and the buffer flip in PyBoy, and for every shown frame compares the view position with the real trajectory at the moment of the flip. It walks seven straight lines (heavy: the start into the big hall, the corridor west of the hall twice, the top room twice; light: south-east and far west) with Up held, then the same lines in taps (Up for 6 VBlanks, released for 10). The four suspects:

1. **Pull-back on release: the main cause.** Every tap lunged forward by the prediction and then jumped back by up to 54 units when released: 48 backward steps (2000 units in all) in 58 taps with the governor on, 44 with it off, and one on every release from a walk.
   Fix: **coasting.** On release, the real player walks on, through `TryMove`, to the last predicted view (`wCoast` units with the last move's pad bits), and the view stays there. The view never moves backward: 0 backward steps on release, 0–1 (6 units, a nudge) in the taps. Collision, pickups, doors and the exit still see every step of the coast. A tap now moves the player about 30 units plus the prediction (about 35), like DOOM's own slide after letting go of walk (about 80 units). Pressing another direction cancels the coast.
2. **The 3-tick cap per frame.** `UpdatePlayer` moved at most 3 ticks a frame, so below 10.7 fps the player walked slower than real time (39–90 % of DOOM's speed on the heavy lines), while the prediction assumed full speed. The move now covers every tick since the last frame, up to 8, in steps of at most 3 ticks, so no single `TryMove` step is longer than before. Walking speed is now the same at any frame rate (98–100 % on every line). The steps are longer at low frame rates (60–75 units a frame at 4.5 fps), which is the real motion.
3. **Tick quantization.** The real position moves in 9-unit ticks, which do not line up with the 3-VBlank frames of light views (1.6 ticks a frame): steps alternated between 9 and 18 units. Predicting from the tick time instead of the snapshot fixes it: on the light far-west line the step std falls from 4.3 to 0.5 units, and the speed std from 1.44 to 0.16 units per VBlank.
4. **Noisy latency estimate.** The latency does vary (std 1–3 VBlanks on the heavy lines), but it mostly drifts as the view changes; it seldom alternates frame to frame. Replayed on the logged latencies, a moving average does no better than the last frame's value (error std 3.9 units for ½, 4.7 for ¼, 4.0 for the last frame). The game now uses the ½ average in 1/256 tick (`wLatT`, measured from snapshot to flip with `TIMA`), which removes the error spikes (worst 80 → 29 units).
   Pacing (`PACE` in `game.asm`: hold a frame that is ready early until its predicted time) cuts the remaining speed jitter by a third (speed CV 0.19 → 0.13, governor on) but costs about 8 % fps, because a held frame stalls the next one. It is off.

Measured on the seven lines with `motionlog.py` (means over the lines; before = the fog governor with rest refinement, after = this change on top of it):

| | fps | real speed | speed CV | error std | backward steps (release / taps) |
|---|---|---|---|---|---|
| governor on, before | 11.0 | 0.79 | 0.18 | 3.7 | 7 / 48 |
| governor on, after | 13.1 | 1.00 | 0.19 | 4.9 | 0 / 1 |
| governor off, before | 9.8 | 0.67 | 0.12 | 2.8 | 7 / 44 |
| governor off, after | 11.7 | 0.99 | 0.12 | 5.6 | 0 / 1 |
| governor on, after, with pacing | 12.1 | 0.98 | 0.13 | 3.8 | 0 / 0 |

Speed CV is the std of the shown step divided by the time between flips, over its mean. Error std is the shown position less the real one at the flip, in units; it grows with speed, and with the governor off the heavy lines run at 4–5 fps, where the 54-unit cap leaves the view 20 units behind. The fps differ partly because the faster walk covers more of each line. `play.py` gives 11.1 → 11.4 fps on its default walk (it counts the frames not rendered at rest).
The governor itself was not changed. Its old one-fast-frame step out could make the latency alternate; the hysteresis of the rest refinement (3 fast frames in a row) already removes that.

**Floors and ceilings** are shaded as if at fixed depths, 512 for floors and 128 for ceilings. This replaces a single shared depth, so the floor and the ceiling contrast with each other and with the walls (`LOG_FLOOR_Z`, `LOG_CEIL_Z`).

**Fog culling (§3.7).** A portal whose line lies farther than the fog distance is not entered, so its window stays black.
The test finds the portal's nearest point (see to-do item 4) and compares its log distance. It runs at internal portals too. It is bit-exact in the model and in `rcheck.py` (pass the fog distance as a 7th argument).
At these distances, DOOM's light diminishing has already taken far walls to one of the darkest shades, so the change is barely visible.

| Fog | median fps | p10 fps | worst | ≥ 10 fps |
|---|---|---|---|---|
| off | 12.9 | 4.8 | 2.4 | 61 % |
| 1024 | 13.0 | 5.6 | 2.9 | 62 % |
| 768 | 13.2 | 6.1 | 3.0 | 64 % |

The game sets the distance with a governor. The levels are off, 1536, 1024, 768, 512 and 384 units. Start turns the governor off.

* **Moving.** Before each render, `FogPick` takes the level for the view cell and octant from a table, `FogBudget`, and adds the governor's correction (0 to 3 levels). After the render, a frame of 6 or more VBlanks of snapshot and traversal raises the correction by one level at once. It falls by one only after 3 frames in a row of 3 or fewer VBlanks.
  The correction moves only while it changes the level, so it carries over from one view cell to the next. Before the table, the governor alone set the level, so a heavy view was rendered slowly once before the fog came in.
* **At rest.** No direction is held, the view is not predicted, and the render pose (position, angle, cell) is the one last rendered. Each frame then steps the fog one step out, up to off, and never back in (`RestCheck`).
  Once the fog is off, nothing is rendered until the pose changes or a door moves or changes state. The main loop still runs once per interrupt, so it notices a key press within a VBlank.
  Moving again restores at once the level the governor had when the player stopped, so the first moving frame is as fast as before.
  A static view with a direction held (pushing against a wall) is not rendered again either, and its level does not change.

**The fog budget table.** `tools/gbmodel/fogtable.py` measures `RenderView` in the simulator. It renders up to 8 standable points per cell, at 16 facings and every level: 20 768 points and facings, about 40 minutes on 4 cores. Level 6 is fog at 384 units in 40-column mode (§3.8).
An octant takes its centre facing and both edge facings. Each sample needs the lowest level whose cost is within the budget (now 170 k cycles), or within 5 % of the least any level gives, because in some views the cost is in the near walls and fog cannot help. The table holds the 90th percentile of those needs.
Cells with no standable point take the highest level of their neighbours. The table is 4 bytes a cell (nibbles), 760 bytes in ROM0, committed per map as `gb/game/fogbudget_console.inc` and `fogbudget_shareware.inc` (`map.sh` copies the map's to `build/maps/fogbudget.inc`). Rerun it after a renderer change:

```
python3 tools/gbmodel/fogtable.py measure build/rtest.gbc build/rtest.sym build/tables build/maps/E1M1.cells build/map/things.bin build/fogcost.csv
python3 tools/gbmodel/fogtable.py table build/maps/E1M1.cells build/fogcost.csv 170000 gb/game/fogbudget_console.inc
```

Even in views costing over 200 k cycles, fog at 384 units still leaves a median 58 % of the cost (range 40–95 %), because most of the cost is near.
`tools/gbgame/tour.py` plays the autoplay route with button turning, and looks all the way round every 5 waypoints (about 80 s, 1100–1300 frames). It is deterministic for a given ROM. Results:

| | frames of 8+ VBlanks | frames of 6+ | VBlanks per frame | fog changes per s |
|---|---|---|---|---|
| governor only | 6.2 % | 17.4 % | 4.17 | 1.57 |
| table (budget 200 k, 90th percentile) + correction 0..3 | 3.1 % | 15.8 % | 3.95 | 1.29 |
| other tunings tried (budget 140–200 k, median to 90th percentile, correction from −2) | 3.6–5.7 % | 14.6–17.8 % | 3.96–4.08 | 1.29–1.77 |
| with level 6 (40 columns), budget 170 k | **1.2 %** | **12.9 %** | 3.93 | 1.30 |
| with level 6, budgets 150–230 k | 2.0–4.7 % | 12.5–17.1 % | 3.88–4.11 | 1.30–1.60 |

Without level 6, of the 37 frames still at 8+ VBlanks, 19 were at the closest fog (384 units), 7 at 512 and 11 at lighter levels: views where fog no longer helps, not late fog.
With level 6 at a 170 k budget, 12 are left, and 184 of the tour's 1042 frames are in 40 columns. The closest fog is used more while moving; at rest the fog still steps out to off. The budget trades the two: at 200 k, 2.4 % of frames take 8+ VBlanks and 7 % are in 40 columns.

The governor used to step out after a single frame of 3 or fewer VBlanks, and the view then flickered while standing still (the web demo's "wall that goes back and forth").
One fog step changes the cost by about 1.5×, so the 4–5 VBlank dead band was too narrow. The same work also counts one VBlank more or less, depending on where the snapshot falls against VBlank.
At some fixed views, level L took 5–6 VBlanks and level L+1 took 3–4, so the level and a far wall toggled. Prediction, things and the double buffer were ruled out: one render pose and two images.

`tools/gbgame/restlog.py` hooks `RenderView`, `FogGovernor`, the end of the frame and the buffer flip in PyBoy. It logs each frame's fog level, VBlanks, pose and a hash of the view on screen while standing at fixed spots.
It then presses Up after 8–240 LCD frames at rest, and counts the VBlanks to the first frame shown from a new position. Over 25 s at 11 spots:

| | before | after |
|---|---|---|
| spots with a flickering view | 4 of 11: 1376,−3360 NE (fog 1↔2), 1760,−3680 N (3↔4), 1504,−3232 NW (3↔4), 1632,−2144 S (3↔4, in bursts) | none |
| flicker period | 0.23–0.51 s per cycle; at 1632,−2144 bursts recur every ~1.4 s | — |
| fog at rest in the heavy rooms (top room, west corridor) | 384 units, 5.7–6.7 fps for ever | off, after 1.2–1.4 s |
| Up-to-moved-frame, mean / median / max over 60 trials | 13.4 / 13 / 21 VBlanks | 11.5 / 10 / 23 VBlanks |

In a random sample of 60 heavy poses (3–8 VBlanks of traversal), 7 flickered with the old governor.
While refining, a key press can wait for one slow frame: up to 23 VBlanks in the top room at fog off. Once refined, the response is faster than before, because the loop is idle.
Walking renders the same frames as before (play.py: 35 vs 34 and 99 vs 98 frames over its two open stretches). The autopilot finishes in 26.6 s (26.3 s before).
play.py's overall fps falls from 15.8 to 11.1 only because its walk spends about 5 s pushing into walls, where nothing is re-rendered now.

**Double-buffered tiles.** The raster can run with interrupts enabled:

* It fills strips from the highest address down, so an interrupt's pushes land only on bytes not yet written.
* There is a free page below each buffer.

It alternates between two buffers: one in cartridge RAM and one in WRAMX bank 3. So frame N+1 is rasterised while frame N is copied to VRAM.
This helps only light views. Most frames are CPU-bound: the median frame needs about 4.6 VBlanks of work against the 3-VBlank copy.

**Web demo.** `tools/gbgame/mkpage.py` wraps the ROM and the WasmBoy 0.7.1 core (GPL-3.0) into one self-contained HTML page, with keyboard and touch controls.
By default the page blends the dither checker into flat shades. The "Blend dither" button or the D key shows the crisp pixels (§5.6).

Reproduce with (after the §5.1 map compile):

```
sh tools/gbgame/build.sh                                       # build/game.gbc
python3 tools/gbgame/play.py build/game.gbc build/shots        # scripted walk in PyBoy, fps
python3 tools/gbasm/asm.py gb/rtest/rtest.asm -I gb/include -I gb/src -I build/tables -I build/map -o build/rtest.gbc --sym build/rtest.sym
python3 tools/gbmodel/rcheck.py build/rtest.gbc build/rtest.sym build/tables build/maps/E1M1.cells build/s_doors.csv 300
python3 tools/gbgame/movecheck.py build/game.gbc build/game.sym build/map/col.bin build/maps/E1M1.cells 4000 1500 -2496
python3 tools/gbgame/autoplay.py build/game.gbc build/game.sym build/map/col.bin build/maps/E1M1.cells
python3 tools/gbgame/motionlog.py build/game.gbc build/game.sym build/maps/E1M1.cells   # walking smoothness, ~1 min
python3 tools/gbgame/restlog.py build/game.gbc build/game.sym build/maps/E1M1.cells build/rest.csv 25   # standing still
python3 tools/gbgame/mkpage.py path/to/wasmboy/dist/core/getWasmBoyWasmCore.umd.js build/game.gbc build/web/index.html
```

### 5.4 Things (Phase 6, first part)

E1M1's 110 things are now drawn: items, decorations, bodies, and the zombies, which do not move yet. The pictures below are the ROM's own output, from the simulator.

![Things in E1M1 on the GBC](img/gbc-things.png)

**Sprites.** `tools/gbmodel/mkthings.py` reduces each sprite to texels of 2 × 2 map units in 4 colours. Each texel column is stored as runs. The 20 sprites, the thing table and the per-cell lists fill 7.8 KB of one ROM bank.

**Clipping by cell windows instead of drawsegs.** DOOM clips each sprite against every wall segment saved during the frame (§2.5). The portal renderer already has what is needed.
* When traversal enters a cell, `wClip` over the cell's column window is exactly the part of the screen through which the cell is seen.
* Each thing is listed in every cell its footprint touches: a disc with the sprite's half width.
* When a cell is entered, its things are projected once per frame. The cell's window is then merged (as a union) into each thing's own clip window.
* After the raster, `DrawThings` draws the visible things back to front into the strip buffer. Each is clipped to its window.

There is no per-wall work, and occlusion is exact for a thing inside one cell.

The union can be wrong only where a sprite straddles cells that are also separated by a step. There it may draw over the lip of a lower wall.

**Drawing.** A run's colour sets or clears each bitplane bit of its 2-pixel column, never a mix. So each colour has its own unrolled row writer of 6 bytes per row, entered by a computed jump, and a row costs 10 cycles.

**Close up.** A strip byte holds 4 columns of 2 pixels. When a sprite is magnified (step under one texel a column, nearer than about 80 units), `MergeCols` (in `SPRBANK`) joins the following columns of the same byte that sample the same texel column through the same clip window to the first one: their bits are added to the masks, and all of them are drawn in one pass over the runs. A run that starts below the column's window ends the column, since the runs are sorted and the rest are below too. Both are bit-exact with the model, which is unchanged.

| zombie (thing 63), facing 270° | 24 units | 32 | 48 | 64 | 96 | 128 |
|---|---|---|---|---|---|---|
| `DrawThings` before | 67.2 k | 52.0 k | 34.4 k | 27.2 k | 18.0 k | 13.8 k |
| after | 33.3 k | 29.4 k | 24.5 k | 24.3 k | 18.1 k | 14.0 k |

The 12 poses of the survey with the most expensive things fall from 126.6 k to 84.2 k mean (max 154.3 k → 110.4 k), 60 random views 16–64 units from a thing from 31.3 k to 24.4 k. In those heavy poses the row writers are now only a fifth of the cost: most of it is the per-run setup of many small, distant things. Unmagnified sprites pay about 9 cycles a column for the test (+0.9 % at 96 and 128 units).

**Correctness.** The model's `Things` class is the spec. `tools/gbmodel/tcheck.py` compares the ROM's final 2bpp strips with it, pixel for pixel: 300 random views and 150 views close to things, all identical.

**Cost** (double-speed M-cycles):

| | random views | views near things |
|---|---|---|
| visible things | 4.1 | 5.4 |
| `DrawThings` | 12 k mean, 101 k max | 21 k mean, 169 k max |
| projection and window merges, inside `RenderView` | | 20 k mean (1.85 k per projected thing) |

The scripted walk drops from 15.8 to 15.3 fps, and the autopilot still finishes the level. Most of a projection is `VertexAngle` and the texel-row table, at 25 cycles per row.

**Rotations.** Monster sprites carry DOOM's 5 rotation lumps. Projection picks the rotation from the angle between the viewer and the monster's facing, as `R_ProjectSprite` does, and rotations 6–8 are drawn as 4–2 mirrored. The thing table is copied to WRAMX bank 4 at level start, so things can move.

**Pickups.** Things in the player's cell whose centre is within 31 units on both axes disappear if they are pickups. Health and armour bonuses count towards DOOM's items tally, shown on the complete screen ("ITEMS nn/38").

**The weapon.** The pistol is drawn with 8×16 OAM sprites over the view, so it costs the renderer nothing.
* `tools/gbgame/mkweapon.py` cuts DOOM's PISG A–C and the flash PISF A into objects, placed as DOOM places a player sprite and scaled to the 160×96 view: 11–12 objects a frame (82 tiles in all). Each object takes the better of two 3-colour palettes, gunmetal or skin; the flash has its own.
* VRAM: the view's tiles moved to the $8800 addressing (same indices, the GDMA copy split at tile 128), which leaves $8000–$87FF of bank 0 to sprites. The HUD's tiles now have the BG-priority attribute and draw their background in colour 1, so the HUD hides the weapon's lower part.
* The VBlank handler copies an OAM shadow (WRAMX bank 6) with OAM DMA, when it changed and there are at least 2 lines of VBlank left. It then steps the weapon and writes the shadow for the next VBlank.
* Firing (A without Left or Right) follows DOOM's pistol states in VBlanks: A 7, B 10 with the flash for 12, C 7, B 8, then again while A is held. While ready, the weapon bobs as in `A_WeaponReady`: x = amp·cos p, y = amp·|sin p|, a cycle in 64 tics, up to 8 pixels while walking, from a table at full amplitude. The bob freezes while firing.
* Cost, measured on the simulator: about 400 M-cycles a VBlank while walking (1.2 % of the CPU), 90 at rest. The renderer's code paths are unchanged. The autopilot still finishes the level and `movecheck.py` passes.

![The weapon: walking, then firing](img/gbc-weapon.png)

**Shooting** (`gb/game/combat.asm`). The shot is resolved with the renderer's own data rather than a ray cast through the map:
* When the pistol fires, the next turn of the main loop looks through the last render's visible things, front to back. It takes the first monster whose clip window is open in one of the 4 columns about the screen centre (the centre is corrected by the timewarp scroll). A thing's window is the union of the windows of the cells it was seen through, so a wall in front closes it.
* Damage is DOOM's: 5, 10 or 15. A monster in pain (DOOM's pain chance) or dying shows its hit frame (H) for 5 or 18 ticks; then it is back to normal or a corpse (L). Zombiemen have 20 health, shotgun guys 30.
* `mkthings.py` adds the two frames to the sprite bank (32 sprites, the table's limit) and the health, pain chance and extra sprite to each monster's record. A changed sprite forces a render at rest.
* `tcheck.py` still gives 0 differing views (300 random, 150 near things). A test in PyBoy kills a shotgun guy in 5 shots from 256 units, and misses at 8° off.

![Firing at a shotgun guy until it falls](img/gbc-shoot.png)

**Monsters fight back.** A monster wakes when it is seen in a render, or when the pistol fires within 1024 units of it (DOOM wakes them by sound through open sectors). An awake monster:
* turns to face the player each frame (`VertexAngle` from the player, plus 180°), so it is drawn from the front;
* fires every 1.5–3.5 s if it was visible in the last render. Seeing it is taken as its line of sight, so a monster behind the player does not fire. Zombiemen fire 1 bullet, shotgun guys 3 pellets, each 3–15 points. DOOM spreads a monster's bullets by up to 22.5°, so the chance of a hit halves with each doubling of distance: 55 % at 128 units, 30 % at 256, 8 % at 1024.

A hit turns the view's palette red for 10 VBlanks. The HUD's second row now shows health (the X and Y readout is gone; the web page still shows the position). At 0 % the screen goes red and the level restarts.
* There are no attack frames: the sprite bank is full. Instead, a monster that fires is drawn at full brightness for 8 ticks (DOOM's firing frames are full bright) and stands still meanwhile (`TS_FIRE`). Its light row is set to 31, which doubles its brightest shade up close; when any of its timers runs out it takes its cell's light again (`CellLight`).
* Costs, from the simulator: `ThingThink` is about 510 cycles per awake monster per frame, 12.8 k with all 25 awake.
* `autoplay.py` and `tour.py` set `wGod`. `tour.py` completes at 3.92 VBlanks a frame, with 1.9 % of frames at 8+.
* Start-up code and the level-end screen moved to the assets bank to make room in ROM0.

![A shotgun guy fires: the red flash, then the health readout](img/gbc-hurt.png)

**Monsters walk.** An awake monster walks toward the player at 2.25 units a tick (DOOM's zombies: 8 units every 4 tics) and stops 96 units away.
* **Drawing.** A thing that starts to walk becomes a *mover*. `ThingsBegin` marks movers so that the ROM's cell lists skip them, and `ThingsInCell` then walks the cell's chain of movers in RAM (`wMovHead` per cell, `wMovNext` per thing, WRAMX bank 4). The model's `Things` class does the same, and `tcheck.py` with `GBMOVE=1` moves up to 8 things near each view by up to 128 units: 100 views, 0 differ.
* **Straddling a portal.** A fixed thing is listed in every cell its sprite's disc touches, so it is clipped by the union of those cells' windows. A mover is now listed the same way, in its own cell's chain and in up to 3 more. `Relist` (`gb/game/relist.asm`, in the collision bank after the records, which must now end by $7600) finds them each time the mover steps: the portals of its cell, passable or not, whose segment passes within 24 units of its centre (about a monster sprite's half width; the test is the segment's bounding box grown by 24 and, for a sloped line, the record's `T` scaled to give 24 units of distance). The extra listings are chain nodes $80 + m + 32k (mover m, k = 0–2), so `wMovNext` stays one page; `wXCell` holds each node's cell, and `ThingsInCell` maps a node back to its thing through `wMovers`. The model's `mover_cells` is the spec, read from the same `col.bin`; `tcheck.py` with `GBMOVE=1` lists its moved things that way, and `tools/gbgame/relistcheck.py` runs the ROM's `Relist` at 400 random places against `mover_cells` (0 differ; 1.5 k M-cycles on average, 3.8 k at most, so about 3 k a frame with two movers stepping). Before, a zombie walking through a doorway vanished while its centre was still behind the door frame:
* **A mover in its old cell's list.** A mover stays in the ROM's lists of the cells where it was placed. `ThingsBegin` marks it `$FD`, so a list skips it until a chain has projected it; but after that, its slot was valid, and a list met later merged that cell's window into its clip, which the model does not do. Where the two cells overlap on screen, a mover that had walked away could show through its old room's window (one texel in 60 random `GBMOVE=1` views of `tcheck.py`). `ProjectThing` now notes in the slot page (`P_MOV`) whether it was met in a chain, and the lists skip such slots. `tcheck.py` with `GBMOVE=1`: 300 random views and 100 near views, 0 differ; `cyclecheck` +0.08 % (baselines saved again).

  ![A zombie in a doorway, clipped by its own cell's window (left) and by the union of the windows of the cells it reaches (right); model render](img/gbc-straddle.png)

  To make room, `Pickups` moved from ROM0 to the sprite bank (ROM0 about 120 bytes smaller). Up to 32 things can be movers.
* **Steps.** Each frame, `Think` adds the ticks since the last frame to what each awake monster is owed (up to 10 ticks). `MoveSome` then pays at most 2 monsters, round robin, with the player's `TryMove` started from the monster's cell: the whole step, else each axis alone, else a step to the left or right at random (so a monster held up at a corner works its way round). A monster that changes cell moves to the new cell's chain and takes its floor height and light from a per-cell table (`cellinfo.bin`, from `mkthings.py`). With many monsters awake, each walks slower than full speed.
* **Cost.** About 2.6 k cycles per step, 5.2 k a frame (simulator), before the solid test below. On the tour, 4.18 VBlanks a frame instead of 3.92, mostly because the monsters now follow the player and stay in view. The tour's numbers now depend on where the monsters gather, which shifts with any change to the game's timing (4.18 to 4.36 VBlanks a frame between two builds that render the same), so they are less useful for comparing renderer changes than the pose survey.
* **Solid.** Live monsters (asleep or awake, not dying or dead) block the player and each other: after a legal `TryMove`, `Solid` rejects a position within 36 units on both axes of one (the player's radius 16 plus a zombie's 20), unless the step moves away from it. It tests every mover, with a quick x test first, and the fixed things listed for the new cell. It costs about 140 cycles per mover near on x, 35 per mover far away; with 24 movers, two monster steps cost 10.5 k cycles instead of 5.2 k. `wGod` bit 1 lets the test scripts walk through monsters, so `autoplay.py` and `tour.py` keep their routes.
* Monsters do not open doors.
* To make room in ROM0: the weapon's 320-byte bob table is gone (the bob uses the sine table at every amplitude), the sine table lost its 64 unused entries, and `WeaponInit` moved to the assets bank.

**Healing.** `Pickups` reports the sprite of what it picked up (`wPicked`), and the game applies DOOM's effect: a health bonus gives 1 % up to 200 %, a stimpack 10 % and a medikit 25 % up to 100 %. `mkthings.py` writes the pickups' sprite numbers to `things.inc`. Armour and ammunition are not modelled.

**Damaging floors.** `mkthings.py` puts each cell's damage per 32 tics in the 4th byte of its `CellInfo` entry, from its sector's special as in DOOM's `P_PlayerInSpecialSector`: 5 points for special 7, 10 for 5, 20 for 4 and 16. E1M1 has only special 7, the nukage (9 cells). `Combat` calls `CombatFar` in the assets bank, which applies the pickups' effects and then, when the level clock's second turns over (`wTimeT + wDoorDt` reaches 32, the phase of DOOM's `leveltime & 31`), takes the damage of the player's cell off `wHealth` (not below 0) with the red flash and hurt sound of `PlayerHurt`, unless bit 0 of `wGod` is set. Moving the pickup test into `CombatFar` makes ROM0 11 bytes smaller. In PyBoy, standing in nukage cells 131 and 146 takes 100 to 50 health in 600 frames, 5 each second, and health stays put in the start room and with `wGod` = 3. The 32 Hz tick makes the period 1 s rather than DOOM's 0.91 s, and the damage does not wait for the player to reach the floor.

**Secrets.** `mkthings.py` also marks the cells of secret sectors (special 9; E1M1's 68, 69 and 70, cells 160–162) in bits 5–7 of the same `CellInfo` byte, one bit per sector, so the damage keeps bits 0–4 (at most 20) and `Nukage` masks it with `$1F`. Each frame, before the damage test, `CombatFar` ORs the player's cell bits into `wSecFound` and, if a bit is new, adds 1 to `wSecrets` (both in cartridge RAM at $A081, cleared in `WeaponInit`). So each secret sector counts once, on first entry, as in DOOM's `P_PlayerInSpecialSector` (which clears the special); unlike DOOM, the player need not be on the floor. The level-end screen gets a fourth row, "SECRET n/3" (an R glyph replaces the unused space in the HUD's tile bank 1; `NSECRETS` comes from `things.inc`). No ROM0 bytes; about 20 M-cycles a frame. In PyBoy, teleporting into cell 160 and then to the exit shows "SECRET 1/3", visiting 160–162 shows "3/3" (a second visit to 160 does not count again), and the autoplay run, which does not pass through the secret door, ends with "SECRET 0/3". With the moving floors, all three can be reached: 69 through the lowered closet and 70 by riding the lift.

**Doors and monsters.** A monster's blocked step opens the shut door it bumped, as the player's does (`BumpDoor`, split out of `UpdateDoors`), except the secret door (slot 1, sector 68), which DOOM's monsters never open; the player's pending bump is kept. In PyBoy a zombie woken behind door 0 opens it and walks through to the player. A monster that wakes plays a short tone on channel 2.

**Sound.** Eight one-shot effects on the APU, each written as one channel's 5 registers (`Sfx`, `SfxTab` in `combat.asm`): the pistol and the monsters' shots on the noise channel, pain and death as falling tones on channel 1 (sweep), the player's grunt and pickups on channel 2, a low noise rumble when a door starts to open, and a short tone when a monster wakes. A new sound on a channel cuts the last one. The pistol's sound starts in the VBlank handler with the muzzle flash, so `Sfx` uses no stack but its own call. To make room in ROM0, `Hitscan` and `Damage` moved to the assets bank (`combatfar.asm`), behind a 7-byte trampoline.

**Music.** An original 16-bar riff in E minor (`music.asm`): palm-muted gallop chugs on E, octave stabs walking down, and a chromatic A–G♯–G–F♯ walk back to E. It plays on channel 3, a buzzy saw-plus-pulse wave at 50 % volume, with kick, snare and hi-hat on the noise channel. A step is one byte (note, drum, long flag), a 16th note every 6 VBlanks (about 149 BPM), so the loop is 256 steps, 25.7 s. A chug is cut after 70 ms by channel 3's length counter, so the driver needs no note-off. ROM0 had 14 bytes free at the end, and the VBlank handler cannot switch ROM banks, since the interrupted code's bank is not recorded anywhere. So `MusicInit` (called from `WeaponInit`) copies the driver and the song into WRAMX bank 5, which nothing else uses, and a 14-byte stub into `wMisc` (WRAM0 `$CEB0`). The stub saves SVBK in B, maps bank 5 and jumps to the driver, which jumps back to the stub to restore SVBK and return. The VBlank handler calls the stub at its exit, so it also runs after a late interrupt. Its return address is pushed and popped with the interrupted code's WRAMX bank mapped, and the driver itself uses no stack, so it is safe while `RasterFrameEI` has SP in WRAMX bank 3. ROM0 grows by 6 bytes: the call, and `ld [wSfxId], a` at the start of `Sfx`. After a noise effect (pistol, a monster's shot, a door) the drums pause for its length (16 to 48 VBlanks), so the music never cuts an effect; channels 1 and 2 are the effects' alone. B + Select turns the music off and on (it undoes the timewarp toggle of the same Select); off, channel 3's DAC is off and the song keeps its place. Cost, in the simulator over two loops: 78 M-cycles on a VBlank without a step (call and return included), up to 183 when a step plays a note and a drum, 90 on average, 0.26 % of the CPU. The renderer and the cycle-check views are unchanged. In PyBoy (`sound_emulated`), 58 s of audio are never silent except while toggled off, and the per-frame loudness of one loop matches the next 1536 VBlanks later (correlation 0.99; 0.02 when offset by one step). The web page needs no code change (its key list now names X + C); M still mutes everything.

**Moving floors.** E1M1 has two (`mkmap.py` `MOVERS`, after linuxdoom's `p_floor.c` and `p_plats.c`). Crossing line 308 (W1, special 36) lowers the imp closet, sector 59, from 96 to −40, the highest neighbouring floor + 8, once. Crossing line 195 (WR, special 88) lowers the lift, sector 70, from 104 to −48, the lowest neighbouring floor; it waits 3 s (96 ticks) and rises again, and the line works again once it is still. Both move 4 units a tick, as in DOOM, and play the door sound when they start and stop. Closet 59 now leads to sector 58 and secret 69. The lift leads to the ledge, sector 62 (secret 70 and the armour bonuses).

* **Renderer.** A moving floor takes the door slot pair 4 + 2k in `wDoorC`: its sector's slot byte is 5 + 2k, the ceiling is at `wDoorC + 2(4 + 2k)` and the current floor at `wDoorC + 2(5 + 2k)`. `DoorCeil` sets the carry for such a slot and points HL at the floor. `LoadSector` and the back sector then read the floor from RAM, and `RenderView` reads the eye height there too. The fast path (no door) gains one untaken `call c` per sector load: `cyclecheck.py` +0.05 % in both modes. The model reads the same `World.sectors`. `rcheck.py ... random` and `tcheck.py` set each moving floor to a random height in its range for every view. Results: 0 of 300 random views differ in either mode (rcheck and tcheck), and 0 of 200 views around the closet and the lift (6 inside them), also with fog 512 and in 40 columns.
* **Collision.** Lines between a moving floor and another sector are *dynamic* when whether they can be passed depends on the floor height: DOOM's 24-unit step up and 56-unit headroom give a range of floor heights, for example ≤ −24 to step from 58 onto the lift and ≥ 80 to step off it onto the ledge. `build_col` marks these records with flag bit 6, as door portals are marked. A cell holding any gets `$C0 + base` in its door byte, so `DoorShut` finds the line's own pass byte at `wDynPass + base + count left` (`$A0C0..`). A sloped line (three of the closet's) needs a second wall record: its portal record carries T = NEAR·L, which is wrong for the wall test. Lines that are always or never passable over the whole range stay plain portals or walls. Monsters use the same test.
* **Game** (`movers.asm`, assets bank). `UpdateDoors` (moved there with the rest of the door code, behind 7-byte ROM0 trampolines) also runs `Triggers`: a line fires when the sign of the cross product for the player's position changes between frames inside the line's box + RADIUS. Then `Movers` steps the floors by `wDoorDt` ticks (setting `wThChg` so that the frame is rendered again) and `DynPass` recomputes the 13 pass bytes. The player's eye follows the floor of the cell he stands in, so the lift carries him. ROM0 is 260 bytes smaller than before.
* **Tests.** `tools/gbgame/lifttest.py` (PyBoy, 19 checks, all pass) runs this sequence. The closet blocks the player before line 308 and lowers after it. He walks through it into 58. The lift blocks him while it is up. Line 195 lowers it; he steps on, rides up (eye +152) and walks onto the ledge. He steps down from the ledge onto the lowered lift and off it into 58, and is blocked from the ledge while the lift is low. `autoplay.py` still prints COMPLETE in 28.5 s (unchanged), and its route crosses both lines.
* Not done: monsters triggering line 195 (DOOM allows it for special 88), and lowering the floor of things in the closet (DOOM's imps there are not placed).

**Imps.** E1M1's four imps (DOOM's thing 3001) are placed: two in the closet that line 308 lowers, one in sector 74 on the way to the exit and one near the exit. They have DOOM's 60 health and pain chance 200, the pain frame `TROOH1` and the corpse `TROOM0`. They wake, walk and die like the zombiemen. Their attack is one fireball of 3–24 points (DOOM's 3d8, `ImpTab`). It hits at once, with the same odds by distance as the monsters' bullets (`HitTab`), so standing far off still helps. DOOM's fireball is a projectile that flies at 10 units a tic and can be dodged; that, and the imp's claw at close range, are not done.

* **The second sprite bank.** The sprite bank was full: its 32 sprite slots were taken and its runs and code filled it. The sprite table now has 64 slots (`SPRHL` finds an entry for any of them), and sprites with kind bit 3 keep their column tables and runs in bank 53 (`things2.bin`). Bank 53 is built as a copy of bank 51 with `MIRROR SPRBANK, SPR2BANK`, a new directive in our assembler that fills a bank with another's bytes wherever it has no section of its own. So the tables and the row writers are at the same addresses in both banks, and `DrawSlot` just maps the bank of the sprite it is about to draw. `mkthings.py` puts the imp's 7 sprites (2.5 KB) there; they must end before the first bank's runs do (an `ASSERT` checks it), which leaves about 7.5 KB for more. `Pickups` moved after them, into the space that bank 51 uses for runs. The model reads `things2.bin` for sprites of kind bit 3.
* **On a moving floor.** `CellMov` (from `mkthings.py`) gives each cell its moving floor. While a floor moves, `FollowFloor` sets the floor of every thing in its cells, so the closet's imps go down with it. A monster that walks into such a cell takes the current height (`ThingFloor`, which now holds the part of `Walk` that reads `CellInfo`).
* **Tests.** `tools/gbgame/imptest.py` (PyBoy, all pass) finds the 4 imps with 60 health and checks that the one in sector 74 is drawn. Awake and with god mode off, it takes the player from 100 to 76; the pistol kills it, leaving its corpse. After line 308, the closet's imps stand at −40. `tcheck.py` gives 0 differing views (`s_doors` 60, near 150, `GBMOVE=1` near 60, `GBHALF=1` near 40), and autoplay still completes the level (god mode). On `cyclecheck`'s 40 fixed views, drawing and projecting the imps costs 0.44 % more in total (`DrawThings` +2.9 %). The near views are picked from the thing list, so they changed, and the baselines were saved again.

  ![An imp in sector 74: seen, firing (full bright), in pain up close, and the lowered closet (PyBoy)](img/gbc-imps.png)

**Ammunition and armour.** The player starts with 50 bullets, as in DOOM. A shot spends one (`Combat`, when it takes the shot), and the pistol does not fire with none left (DOOM would switch to the fist, which we do not have). Clips give 10 and boxes 50, up to 200. Green armour sets 100 % and class 1, blue 200 % and class 2, and an armour bonus adds 1 % up to 200 % (class 1 if there was none).

* **Damage.** `PlayerHurtArmour` does what DOOM's `P_DamageMobj` does for the player: class 1 takes a third of each hit, class 2 half (rounded down), and if that is all the armour left, the armour and its class go. The damaging floors now go through it too, as they do in DOOM.
* **What is taken.** `PickTab` (`combat.asm`) lists, per sprite, the variable a pickup adds to, its points and most, the armour class, and the value it must be below to be taken, as in DOOM's `P_TouchSpecialThing`. So a stimpack or medikit stays on the floor at 100 % health, green armour at 100 % armour, and bullets at 200. Shells and the shotgun are still taken and do nothing.
* **HUD.** Four fields in two rows: health and ammunition, then armour and the frame rate. `E1M1` gave way; the level-end screen still shows it.
* **A fix on the way.** The test found that since the second sprite bank, nothing was picked up: bank 53's runs started at `$4E00`, where bank 51 keeps the per-cell thing lists, and `Pickups` runs with bank 53 mapped. The lists are now in both banks (`mkthings.py`); the fix is on the imps' branch.
* **Tests.** `tools/gbgame/ammotest.py` (PyBoy, all pass): 50 bullets and the HUD at the start, a shot spends one, no fire with none; a medikit stays at 100 % and is taken at 50 % (75 %); green armour; a clip (20 → 30) and a box (stays at 200, 180 → 200). On nukage (5 a second) with green armour and god mode off, the armour takes 1 of each 5 (health −16, armour −4 in 4 s), and the last point takes the class with it. Autoplay, `imptest.py` and `lifttest.py` still pass. The renderer is unchanged.

  ![The HUD at the start, after a box of bullets and green armour, and on nukage with armour (PyBoy)](img/gbc-ammo.png)

**The shotgun.** E1M1's shotgun is placed and works as DOOM's: picking it up gives 8 shells and raises it at once, shells (4) and boxes (20) add up to 50, and Select swaps weapons. Swapping lowers one weapon 2 pixels a VBlank (DOOM's 6 units a tic) and raises the other, about 0.9 s in all. A shotgun with no shells left gives way to the pistol, and Select will not raise it empty. The HUD's ammunition is the weapon's.

* **Pellets.** A shot is 7 pellets, as in DOOM's `A_FireShotgun`. Each tests 2 columns at an offset of −5 to 5 columns (DOOM's spread of about 5.6°, with more near the centre) and does a pistol bullet's 5, 10 or 15 points to the first live monster there. So an imp 112 units away usually dies from one shot. The pistol's bullet still tests the 4 centre columns.
* **States.** The shotgun follows DOOM's `S_SGUN1`–`9` at 35 Hz in VBlanks, with its two flash frames (7 and 5 VBlanks). The tables (`WDurP`, `WDurS`, `WFrmP`, `WFrmS`) and per-weapon pointers now live with the frames in WRAMX bank 6, above the OAM shadow (`WDATA`): ROM0 has no room for them, and `WeaponStep`, in the VBlank handler, cannot change the ROM bank. In the game, interrupts during the raster push onto cartridge RAM, so nothing else writes there.
* **Tiles.** The frames fill all 256 object tiles of the two VRAM banks (`$8000`–`$87FF` of each), which the view does not use: the pistol's 82, then the shotgun's 174, with a fourth object palette for its wood. The last pump frame, `SHTGD0` (62 tiles), did not fit; the one before it, `SHTGC0`, is shown for it.
* **Controls.** Select alone now swaps weapons; A + Select toggles timewarp; B + Select is still the music.
* **Dropped shotguns.** The shotgun guys drop theirs (see *Dropped items*).
* **Tests.** `tools/gbgame/shotguntest.py` (PyBoy, all pass): Select does nothing with only the pistol; shells are kept before the shotgun is found (4); the shotgun gives 8 more and comes up; one shot spends a shell and does 60 damage to an imp at 112 units (a pistol bullet does at most 15); Select swaps both ways; with no shells the pistol comes up, and Select leaves the shotgun down. `ammotest.py`, `imptest.py`, `lifttest.py`, autoplay and `cyclecheck` (renderer unchanged) still pass.
* **The tour is chaotic.** `tour.py` gave 4.62 VBlanks a frame against 4.49 before. The new ROM boots one tick later (it copies 4 KB of tiles), and from there every frame differs. The old ROM with only 1.5 KB of extra boot copying gives 4.58. So the tour moves 2–3 % with the boot phase alone (`Rand` reads `DIV`, so the monsters move differently); use the `cyclecheck` views to compare renderer costs.

  ![The shotgun: the flash, the pump (SHTGC0), and the imp it killed (PyBoy)](img/gbc-shotgun.png)

**Attack frames.** A monster that fires now shows its firing frame for the 8 ticks of the flash: `POSSF1` and `SPOSF1` (the muzzle flash) and `TROOG1` (the imp's throw), full bright as before. Then it takes its own sprite again, as after pain. Only the front view is stored: a monster fires facing the player, so that is the view the player sees. The 3 sprites (1.1 KB) are a third extra sprite per monster type (`T_EXTRA` + 2) and live in the second sprite bank, which now ends at `$5CC8` (about 6.6 KB left). `tcheck.py` gives 0 differing views (`s_doors` 60, near 150, `GBMOVE=1` near 60), and `cyclecheck` is unchanged in both modes. `imptest.py` now also requires the imp's firing frame; the other tests and autoplay pass.

  ![Firing: an imp throws, a zombieman and a shotgun guy fire (PyBoy)](img/gbc-attack.png)

**Dropped items.** A zombieman that dies drops a clip, and a shotgun guy his shotgun, where they fell, as DOOM's `P_KillMobj` does. A dropped clip gives 5 bullets and a dropped shotgun 4 shells, half of a placed one, as in DOOM (`wPickHalf`). The shotgun also gives the shotgun itself if the player has none.

* **Where they live.** The thing table has 128 slots and E1M1 places 115 things, so `mkthings.py` fills the other 13 with spare records (at 0, 0, in no cell list, `FIRSTDROP` and up; since the fireball, 10 for drops and 3 for fireballs). `Drop` (`combatfar.asm`) takes the next one round robin, so when all of them are lying about, the oldest moves to the newest death. It copies the monster's position, floor and cell, takes the cell's light, and links the item into the cell's chain of movers. It is not added to `wMovers`, as it never moves and the 32 mover places are for monsters. `ThingsBegin` marks the spare slots `$FD`, as it marks movers, so `ThingsInCell` draws them from the chains. `wDrops` opens the chain walk even when nothing has moved yet. A record's `T_PAIN` byte marks a spare slot that is already in a chain, so that it is unlinked before it moves.
* **Picking up.** `Pickups` now also walks the chain of the player's cell, after its ROM list, skipping the nodes of movers listed from other cells.
* **Cost.** `ThingsBegin` loops over 128 slots instead of 115: `cyclecheck` +0.12 % (baselines saved again). It stays bit-exact: `tcheck.py` gives 0 differing views (`s_doors` 60, near 150, `GBMOVE=1` near 60). A drop is not linked into the chains of the cells it reaches (`Relist`), so one lying across a portal can be cut off there.
* **Tests.** `tools/gbgame/droptest.py` (PyBoy, all pass): a zombieman shot dead drops a clip where it fell, which is drawn and gives 5; a shotgun guy's shotgun gives the shotgun and 4 shells; with the slots used up, the next death takes the oldest slot over, and the clip is drawn and picked up at its new place. The other tests and autoplay pass.

  ![A zombieman's clip by its corpse, and a clip moved to a later death (PyBoy)](img/gbc-drops.png)

**The imp's fireball and claw.** Imps hit the player at once with the bullets' odds before. Now, as in DOOM's `A_TroopAttack`, an imp within melee range (60 units, `MELEED`) claws for 3–24 points, always hitting, and further away throws a fireball (`ImpAttack`, `combatfar.asm`).

* **Slots.** The last 3 of the 128 thing slots are for fireballs (`FIRSTMISS`; 10 are left for drops). An imp fires only if one is free. The fireball is drawn from its cell's chain like a drop, at full brightness, with DOOM's frames `BAL1` A/B in flight and C/D/E bursting (5 sprites in the second sprite bank, quantised with a higher gain since they are full bright).
* **Flight.** It flies at 11 units a tick (DOOM's 10 units a tic) in the direction the imp faces, in steps of 22 units every 2 ticks (`Fly`, `FlyStep`), each checked with `TryAt` from its cell: a wall, a closed door or a step too high for the player bursts it. It starts at the imp's floor + 32 and aims at the player's floor + 32 when he will be reached, as `P_SpawnMissile` does (`Aim`: DOOM's approximate distance, then the height change per step in 8.8). It goes through monsters (DOOM's hit them). A step that would bring it within 22 units of the player (his radius 16 + its 6) hurts him for 3–24 and bursts it where it is. So it can be dodged: one fired at where the player was flies on to a wall.
* **Cost.** Each step is one `TryAt`, as a monster's walking step is (not measured on its own; two walking steps with `Solid` and `Relist` cost about 5.2 k cycles), and a fireball takes up to 3 a frame at 6 ticks a frame. `Think` hands a fireball (state 4 or 5) to `Fly` with one bit test, so the monsters' path is unchanged. The renderer is unchanged.
* **Across portals.** A fireball was listed only in its own cell's chain, so it was clipped by that cell's window and cut off where it crossed a portal. Now it joins `wMovers` when first thrown (`MissRelist`) and stays there as its slot is reused, so `Relist` lists it in the cells its sprite reaches after every step, as for a walking monster (about 1.5 k cycles a step). With all 29 of E1M1's monsters walking and the 3 fireballs, `wMovers` (32) is exactly full; past that a fireball falls back to its own cell's chain. `ThingsBegin` now skips a mover that is gone (a spent fireball), as its extra listings stay in their chains until the slot is thrown again. Drops are still listed only in their own cell: they do not move, and making them movers would overflow `wMovers`.
* **Drops across portals.** A dropped item is now listed in the chains of the other cells its sprite reaches, as a mover is, so an item that falls by a doorway is no longer cut off at the portal. `Relist` became `RelistNodes`, which takes a thing, its first node and the stride between its nodes: a mover keeps the nodes $80 + m + 32k, and `DropRelist` gives the item in spare slot d (thing `FIRSTDROP` + d) the nodes $E0 + d + 10k (k = 0–2, up to $FD), which `wMovers` (full on E1M1) did not have room for. `ThingsInCell` maps a node of $E0 or more back to its item by subtracting 10 until it is below $E0. `Drop` calls it once, through a ROM0 trampoline (`DropRelistAsset`), keeping `wNX`, `wNY` and `wNCell` for the fireball step that may have killed the monster. Checks: `tcheck.py` with `GBMOVE=1 GBDROP=1` copies the moved things into the drop slots and lists them through these nodes (100 near views, 0 differ; also 0 with `GBMOVE=1` alone and on 100 sample views); `relistcheck.py` now relists drops as well as movers (400 places, 0 differ); `droptest.py` kills a zombieman moved next to a portal and finds its clip in the chain of the cell across it. `cyclecheck` +0.00 % in both modes.
* **Infighting.** A monster hurt by a monster of another kind (a fireball: `BallThing`) or by any monster's bullets or claw turns on its attacker, as in DOOM: `Provoke` wakes it and records the attacker's id + 1 in `wTgt` (WRAMX bank 4, $DC00, one byte per thing; 0 is the player). While a monster with a live target thinks, `TgtOn` swaps the target's x, y into `hPX`, `hPY` (the player's are kept in `wTgtSv` and put back by `TgtOff`), so `Face`, `Approach` and the imp's `Aim` turn, walk and throw at the target unchanged; `Seen` passes, and `PlayerHurt` sends the damage to the target (`DamageN`), which turns on the attacker in turn. When the target is dead, `TgtOn` clears the entry and the monster goes back to the player. Simplified: a monster shoots its target without a line of sight, and switches to the latest attacker at once (DOOM keeps a target for a while, `threshold`). `Attack`, `PlayerHurt` and their tables moved to the asset bank (a ROM0 stub maps it), which leaves 169 bytes of ROM0 free. Test: `tools/gbgame/infighttest.py` (a zombieman given an imp as its target faces and hurts it, the imp turns on it, one dies, and the survivor goes back to the player); `firetest.py` checks that the zombieman a fireball hits turns on the imp.
* **Hitting monsters.** A fireball now bursts on a live monster or barrel within 26 units (its radius 6 plus 20, on the larger axis) of where it would step, as DOOM's `PIT_CheckThing` stops a missile (`BallThing`, run after the player test in each step). The thing takes (rand % 8 + 1) × 3 through `DamageN`, so it can be hurt, killed (dropping its item) or, for a barrel, set off. As in DOOM, the imp that threw it is passed through, and a thing of the thrower's kind (another imp) stops it unhurt. `wFlyOwn` keeps each fireball's thrower. The test walks the things below the fireball slots, about 2 k cycles a step.
* **Walk-over lines.** `firetest.py` showed that a slow frame could carry the player more than `RADIUS` past a line, so that `Triggers` saw the side change but took him for beyond the line's ends: line 308 failed to lower the closet in `lifttest.py`. It now tests the point halfway between his positions in the two frames.
* **Tests.** `tools/gbgame/firetest.py` (PyBoy, all pass): from 170 units an awake imp throws a fireball that takes a spare slot, flies at the player, is drawn, hurts him and bursts, then frees its slot; one the player steps away from bursts on a wall without hurting him; at 50 units the imp claws, with no fireball. `tcheck.py` gives 0 differing views (`s_doors` 60, near 150, `GBMOVE=1` near 60), `cyclecheck` +0.00 %. The other tests and autoplay pass.

  ![An imp throws a fireball, which flies at the player and bursts on him (PyBoy)](img/gbc-fireball.png)

**Barrels.** E1M1's 6 barrels now explode, as DOOM's `MT_BARREL`.

* **Shooting one.** A barrel has 20 health (`mkthings.py`), so the shots find it like a monster, and it is solid. A pain chance of 0 marks it: it neither wakes (`Wake`) nor feels pain, and drops nothing.
* **Bursting.** Killed, it shows `BEXP` A–E full bright, 6 ticks each (5 sprites in the second sprite bank; `Barrel`, `combatfar.asm`, run by `Fly` for state 6). It sounds at C. At D it hurts the player and every live thing within 128 units by 128 less the distance (`Explode`, DOOM's `A_Explode` and `P_RadiusAttack`: the distance on the larger axis, less the target's radius, 16 for the player and 20 for things). `DamageN` gives a thing a set number of points; `Damage` now picks a bullet's and calls it. So a barrel sets off another one nearby, and kills or hurts the monsters next to it. Not checked: line of sight, so a wall does not shield. Then it is gone (`wThGone`).
* **Tests.** `tools/gbgame/barreltest.py` (PyBoy, all pass): 6 barrels, still; one shot from 90 units shows its 5 frames, hurts the player by exactly 54 (128 − (90 − 16)) and is gone; shooting one of the two barrels 112 units apart sets off the other. `droptest.py` now tells zombiemen from barrels (both have 20 health) by the pain chance. `tcheck.py` 0 differing views, `cyclecheck` +0.00 %; the other tests and autoplay pass.

  ![A barrel shot from 160 units: lit, bursting, the blast, the smoke (PyBoy)](img/gbc-barrel.png)

**Light effects.** E1M1's four light specials now work, by linuxdoom's `p_lights.c`: sector 40 blinks at random (special 1), sectors 44 and 45 glow (8), and sector 72, by the exit, strobes slowly in sync (12).

* **Renderer.** The sector record's unused sky byte is now a light slot (`mkmap.LIGHTS`; 44 and 45 share one). For a slot, `LoadSector` takes the ceiling and floor shades from `wLight` in WRAM0 ($CEC0, 3 bytes a slot), with a dim in shade rows; `DoPiece` subtracts that dim from each piece's light row. So the walls, ceiling and floor of the sector darken together, and a fog wall takes the back sector's dimmed shades. `mkmap.py` limits the dim so that no row goes below 0, so the hot path needs no clamp: one `sub [hl]` a piece. The model's `Renderer.shade` applies the same rule. Cost: `cyclecheck` +0.10 % (full) and +0.11 % (40 columns). Sprites keep the sector's static light.
* **Game.** `Lights` (`movers.asm`) steps each slot once per tick, as DOOM's thinkers do per tic: a blink goes to the darkest neighbour light for (rand & 7) + 1 ticks and back for (rand & 64) + 1; a glow moves 8 a tick between its light and the darkest neighbour's, turning where it would reach either; a strobe is dark 35 ticks, bright 5. It then copies each slot's shades and dim from a table (`LIGHTROWS`, by light / 8) into `wLight`, and sets `wThChg` if they changed, so a still player sees the light change.
* **Tests.** `rcheck.py ... random` and `tcheck.py` now set each slot to a random light per view: 0 differing views (rcheck 400 views at fog 0 and at 512, 300 in 40 columns at 384; tcheck 200). With the model's dims left out, 26 of the 400 differ, so the views do reach the effects. `tools/gbgame/lighttest.py` (PyBoy, all pass) checks the light levels each slot takes over 3 000 frames and that the screen changes. The other tests and autoplay pass.

  ![The exit room's strobe (top) and the blinking lamp (bottom), bright and dark (PyBoy)](img/gbc-lights.png)

**The fist.** A player with no bullets can now fight, with DOOM's fist (`PUNG` A–D).

* **Tiles.** Its frames are 54 objects (108 tiles), and all 256 object tiles of both VRAM banks already hold the pistol and the shotgun. So `mkweapon.py` cuts them for the first 108 tiles of bank 1, which hold the shotgun's last 54 objects, into `fist.bin` (ASSETBANK). When a switch starts towards the fist or the shotgun and the other's tiles are there (`wRgn`), `StageTiles` (`combatfar.asm`, in the main loop) copies the wanted 1.7 KB from ROM into WRAMX bank 6 (`WSTAGE`). The VBlank code then sends 16 tiles a VBlank to VRAM with GDMA, when at least 2 lines of VBlank are left and the weapon on screen does not use those tiles. A weapon that needs them is not raised before they are all there (and draws no objects). From the pistol the copy happens while it is lowered, so a switch still takes 57 VBlanks; from the shotgun to the fist it waits at the bottom, 63 VBlanks. The pistol's tiles are never displaced.
* **ROM0.** `WeaponStep` cannot switch ROM banks, and ROM0 had 12 bytes free. So the weapon's step now lives with its tables in WRAMX bank 6 (`WStep`, `weapondata.asm`, copied by `WeaponInit`; its jumps and calls go through `WJP`/`WCALL`, which relocate them), and ROM0 keeps a 31-byte stub. ROM0 now has 526 bytes free. The stub runs `WStep` on a stack of its own in bank 6 (`WSTK`, `$D0A0`–`$D0DF`). Before, the VBlank could come while the raster had SP in buffer B (bank 3, `$D0E0`–`$DFFF`). Calls made with bank 6 mapped then pushed their return addresses into bank 6 at the same addresses, over the frame tables, and now they would push over the code. The OAM DMA moved from `VBlankLate` into `WStep` for the same reason.
* **Behaviour.** Select raises the next of pistol, shotgun and fist (in that order) that has ammunition. A gun with none left gives way to the shotgun, else the pistol, else the fist, as DOOM's `P_CheckAmmo`. As in `P_GiveAmmo`, a clip picked up with no bullets while the fist is up raises the pistol, and shells picked up with none left raise the shotgun over the fist or the pistol. The HUD shows no ammunition for the fist.
* **The punch.** The states follow DOOM's `S_PUNCH1`–`5` (B 4, C 4, D 5, C 4, B 5 tics) in VBlanks: 7, 7, 9, 7, 8. `A_Punch` comes at the start of C (`wShot` 3). `Punch` takes the first live thing under the 4 centre columns, as the pistol's bullet does. If its centre is within `MELEERANGE` (64 units, by dx² + dy²), it takes `(rand % 10 + 1) * 2` points through `DamageN`, with a short noise thud (`SFX_PUNCH`). It spends nothing, and it wakes the monsters near, as DOOM's `P_NoiseAlert` does for every weapon. Not done: DOOM's random spread of the punch's angle, and turning to face the target.
* **Tests.** `tools/gbgame/fisttest.py` (PyBoy, all pass) checks the following. Select raises the fist, and VRAM bank 1 then holds `fist.bin`, bank 0 is untouched, and every object shown draws its weapon's tiles. The pistol comes back with its tiles. The shotgun's tiles are streamed back when it is raised, and the fist's again after. With the last bullet spent the fist comes up by itself. A zombieman under the crosshair 100 units away is not hurt by 3 punches, and at 40 units punches hurt it by 2–20 and kill it, spending nothing. A clip then raises the pistol. `shotguntest.py` now expects the fist in the Select cycle. `droptest.py` retries its "drawn there" check, since `wThSlot` is rebuilt by every render and a read can land in the middle of one. That failed in this build by chance; the old build fails other steps at other boot timings. `cyclecheck` +0.00 % (the renderer is unchanged); the other tests and autoplay pass.

  ![The fist ready, its punch (D) landing on a zombieman 40 units away, and the view after the kill (PyBoy)](img/gbc-fist.png)

![Three zombiemen leave their room and walk up to the player (left to right: 0.5, 2, 4 and 10 s)](img/gbc-walk.png)

Reproduce with:

```
python3 tools/gbmodel/tcheck.py build/rtest.gbc build/rtest.sym build/tables build/maps/E1M1.cells build/map/things.bin build/s_doors.csv 300
python3 tools/gbmodel/rcheck.py build/rtest.gbc build/rtest.sym build/tables build/maps/E1M1.cells build/s_doors.csv 300 0 random
python3 tools/gbgame/lifttest.py build/game.gbc build/game.sym build/maps/E1M1.cells    # moving floors
python3 tools/gbgame/imptest.py build/game.gbc build/game.sym build/maps/E1M1.cells build/map/things.inc    # imps
python3 tools/gbgame/ammotest.py build/game.gbc build/game.sym build/maps/E1M1.cells build/map/things.inc    # ammunition, armour
python3 tools/gbgame/shotguntest.py build/game.gbc build/game.sym build/maps/E1M1.cells build/map/things.inc    # the shotgun
python3 tools/gbgame/droptest.py build/game.gbc build/game.sym build/maps/E1M1.cells build/map/things.inc    # dropped items
python3 tools/gbgame/fisttest.py build/game.gbc build/game.sym build/maps/E1M1.cells build/map/things.inc    # the fist
python3 tools/gbmodel/tcheck.py build/rtest.gbc build/rtest.sym build/tables build/maps/E1M1.cells build/map/things.bin x 150 near
GBMOVE=1 python3 tools/gbmodel/tcheck.py build/rtest.gbc build/rtest.sym build/tables build/maps/E1M1.cells build/map/things.bin x 100 near
```

**Cycle-count check.** `tools/gbmodel/cyclecheck.py` catches slowdowns. It runs 50 fixed views through `RenderView`, `RasterFrame` and `DrawThings` on `build/rtest.gbc` (doors open, no fog): every 100th view of `build/s_doors.csv` and 10 views near things, made as in `tcheck.py`'s near mode. It compares the M-cycles with `docs/data/cycles-baseline.csv` (with `--half`, 40 columns, `cycles-baseline-half.csv`). It fails if the total rises by more than 1 % or any view by more than 5 %, and lists the worst views. The baseline stores the views, so the check needs only the build, and it takes about 5 s. CI cannot run it, because the tables come from the WAD. The baselines now hold 8.48 million M-cycles (`RenderView` 6.20 M, `RasterFrame` 1.67 M, `DrawThings` 0.61 M), and 7.02 million with `--half` (round 9, §5.3). Adding the imps changed which views are near things, so the two halves of the baseline are not comparable across that change.

```
python3 tools/gbmodel/cyclecheck.py            # and with --half
python3 tools/gbmodel/cyclecheck.py --save docs/data/cycles-baseline.csv   # after an intended change
python3 tools/gbmodel/cyclecheck.py --half --save docs/data/cycles-baseline-half.csv
```

### 5.5 Frame rate by pose

How much does the frame rate depend on where you stand and which way you face? `tools/gbmodel/posesurvey.py` measures it on the ROM.
It renders every point of a 64-unit grid over E1M1 where the player can stand at 8 facings, in the cycle-counting simulator: 994 positions on the shareware map, 1013 on the console map (since round 19).
A point counts if its cell is tall enough and the game's collision test accepts it. Before round 4, the survey also took 1016 poses inside walls or within the player's radius of one, which often see almost nothing; the tables below compare on standable poses only.
Each render is `RenderView`, `RasterFrame` and `DrawThings`, with doors open, things in place and no fog.
fps here is 2²¹ / (those cycles + 15 k for the game), capped at the 19.9 fps of the 3-VBlank copy.
The 15 k is low for a live level. `LOOPPROF=1 tools/gbgame/autoplay.py …` times each main-loop pass by routine on the autopilot's run through E1M1 with monsters awake (383 passes, 155.8 k M-cycles each, 13.5 fps). Before the render, the game takes 41.6 k:

| from the entry of | to the next | M-cycles per pass |
|---|---|---:|
| `UpdatePlayer` (with `Pickups`) | `UpdateDoors` | 14.3 k |
| `UpdateDoors` | `Combat` | 4.8 k |
| `Combat` (with `CombatFar`, `Shoot`, `WakeNear`, `WakeSeen`) | `ThingThink` | 0.5 k |
| `ThingThink` (260 of 383 passes) | `MoveSome` | 9.8 k |
| `MoveSome` | `LevelClock` | 11.8 k |
| `MainLoop`, `LevelClock`, `RestCheck`, `FogPick` | | 0.5 k |
| `RenderView` (with `FogGovernor`) | `RasterFrameEI` | 74.0 k |
| `RasterFrameEI` | `DrawThings` | 27.9 k |
| `DrawThings`, the copy wait | `UpdateHud` | 9.1 k |
| `UpdateHud` | `MainLoop` | 3.2 k |

The survey keeps the 15 k so that rounds stay comparable; the game loop is the next place to cut.
For one routine's exact cost, `REPLAY=TryAt,Face,... autoplay.py …` copies PyBoy's state into the SM83 simulator at each call and runs the call there (interrupts excluded). PyBoy's own timings, from LY and DIV, are only good for long stretches: it updates those registers lazily, and a 200-cycle routine can read as 500.

![fps by position: mean over facings, and the worst facing with its direction](img/gbc-pose-fps.png)

The map shows the current renderer on the console E1M1. Each table gives the first survey (depth-first traversal, BSP cells, shareware map) → the current one (queued traversal, visible-arc walk, outline cells, cheaper narrow ranges, console map, render-alike portals), both on the standable poses. `optimization-log.md` has every round's CDF.

| | median | p10 | p1 | worst |
|---|---|---|---|---|
| all poses (7936 → 8104) | 12.2 → 16.1 | 4.6 → 7.9 | 3.0 → 5.6 | 1.9 → 3.9 |
| worst facing at each position | 5.0 → 8.5 | 3.2 → 6.1 | | |
| best facing at each position | 19.9 (capped) | | | |

| Facing | E | NE | N | NW | W | SW | S | SE |
|---|---|---|---|---|---|---|---|---|
| median fps | 10.2 → 13.7 | 12.2 → 15.6 | 15.0 → 19.8 | 11.2 → 15.1 | 9.4 → 13.4 | 12.4 → 16.1 | 14.7 → 18.8 | 12.2 → 15.4 |
| p10 fps | 4.4 → 8.0 | 4.9 → 8.7 | 6.5 → 9.7 | 4.5 → 7.4 | 3.9 → 7.7 | 4.2 → 7.2 | 6.1 → 8.8 | 4.7 → 7.5 |

Round 25 gives each flat its own line sets (§5.11, first stage of the pattern library): median 8.1 → 8.5 fps, p10 4.7 → 4.6, p1 3.5 → 3.35, the worst pose 2.56 → 2.46; 40 % of poses reach 10 fps (34 % before), 17 % reach 15 fps (13 %). Plain surfaces (the courtyard, carpet, metal) speed up the middle of the distribution; views full of 32-unit lines slow the tail a little. By facing, median / p10: E 7.6 / 4.5, NE 8.4 / 4.7, N 9.9 / 5.1, NW 8.1 / 4.4, W 7.2 / 4.6, SW 8.6 / 4.3, S 9.2 / 4.9, SE 8.4 / 4.4. The worst facing at a position has median 5.2 fps (p10 3.6). The map above is this survey.
Round 23 adds floor and ceiling grids (§5.10, to-do item 10), the costliest feature so far: the median falls from 11.5 to 6.4 fps, p10 6.0 → 3.9, p1 4.5 → 3.0, the worst pose 3.1 → 2.3; 20 % of poses reach 10 fps (58 % before), 6 % reach 15 fps (34 %). By facing, median / p10: E 5.7 / 3.8, NE 6.4 / 3.9, N 7.2 / 4.3, NW 6.2 / 3.7, W 5.7 / 3.8, SW 6.5 / 3.7, S 6.9 / 4.2, SE 6.3 / 3.7. The worst facing at a position has median 4.2 fps (p10 3.1); the best/worst ratio is 2.55× (p90 4.4×, max 7.0×). The survey renders each pose cold, so it pays `GridLogs` every time; walking straight in the game does not. Round 24 finds the grid in every other column only (§5.10): median 6.4 → 8.1 fps, p10 3.9 → 4.7, p1 3.0 → 3.5, the worst pose 2.3 → 2.6; 34 % of poses reach 10 fps, 13 % reach 15 fps. By facing, median / p10: E 7.1 / 4.6, NE 8.0 / 4.9, N 9.2 / 5.3, NW 7.9 / 4.4, W 7.0 / 4.6, SW 8.2 / 4.3, S 9.0 / 5.1, SE 8.0 / 4.5. The worst facing at a position has median 5.0 fps (p10 3.7), the best 14.0; the ratio is 2.63× (p90 4.2×, max 6.0×). The map above is this round's.
Round 22 adds colour (§5.9, to-do item 9), also a feature: the median falls from 12.1 to 11.5 fps, p10 6.3 → 6.0, p1 4.7 → 4.5, the worst pose 3.2 → 3.1; 58 % of poses reach 10 fps (61 % before), 34 % reach 15 fps (39 %). By facing, median / p10: E 10.2 / 6.2, NE 11.2 / 6.6, N 13.3 / 7.2, NW 10.8 / 5.7, W 9.8 / 5.8, SW 11.7 / 5.6, S 13.3 / 6.8, SE 11.2 / 5.8. The worst facing at a position has median 6.5 fps (p10 4.8); the best/worst ratio is 2.7× (p90 3.9×, max 5.4×). The survey does not count `AttrCopy` (about 3.5 k M-cycles a frame in the game loop).
Round 21 adds wall lines (§5.8, to-do item 10), a feature rather than a speed-up: the pose survey's median falls from 16.1 to 12.1 fps, p10 7.9 → 6.3, p1 5.6 → 4.7, the worst pose 3.9 → 3.2; 61 % of poses reach 10 fps (77 % before), 39 % reach 15 fps (53 %). By facing, median / p10: E 10.6 / 6.4, NE 11.7 / 6.9, N 14.1 / 7.5, NW 11.4 / 6.0, W 10.3 / 6.1, SW 12.2 / 5.8, S 14.0 / 7.0, SE 11.8 / 6.1. The worst facing at a position has median 6.8 fps (p10 5.0); the best/worst ratio rises to 2.6× (p90 3.8×, max 5.2×), since near walls, the fast facings, carry most of the lines.
Round 20 draws the portals between sectors that render alike (the outdoor sky sectors) as cuts (to-do item 5b): 22 pieces. `RenderView` falls from 101.1 k to 98.5 k M-cycles on average (−2.6 %; p90 204.9 k → 199.3 k): median 15.7 → 16.1 fps, p10 7.8 → 7.9, the worst pose 3.7 → 3.9.
Round 19 switches the game to the console E1M1 (§5.7), with the round 18 renderer. Over the survey's poses `RenderView` falls from 113.6 k to 101.1 k M-cycles on average (p90 236.6 k → 204.9 k), `DrawThings` from 8.9 k to 5.3 k and the raster from 30.4 k to 29.6 k: median 14.4 → 15.7 fps, p10 6.7 → 7.8, p1 4.9 → 5.6, the worst pose 3.4 → 3.7. The best/worst facing ratio at a position falls from 2.6× to 2.3× (max 5.1× → 5.0×). The pose sets differ a little (7960 → 8104), since the console map's outlines are not the same.
Round 18 (`VertexAngleD`'s clamp test and degenerate exit) takes `RenderView` from 113.66 k to 113.59 k M-cycles on average (−0.06 %); the survey's median rounds to 14.4 fps. Round 17 (`VertexAngleD` composes the octant from a table) takes `RenderView` from 113.9 k to 113.7 k M-cycles on average (−0.2 %); facing W, p10 6.1 → 6.2 fps. Round 16 (`ColLogSin` falls into `LogSin`) takes `RenderView` from 114.0 k to 113.9 k M-cycles on average (−0.1 %). Round 15 (`DoPiece`'s range stores through HL) takes `RenderView` from 114.2 k to 114.0 k M-cycles on average (−0.15 %); the table rows move by at most 0.1 fps. Round 14 (`DoPiece`'s vertex stores through HL) takes `RenderView` from 114.6 k to 114.2 k M-cycles on average (−0.3 %); p5 5.8 → 5.9 fps, 69 % of poses at 10 fps or more, the worst pose 3.3 → 3.4 fps. Round 13 (`SATADD` and `MakeEdge`'s step sign) takes `RenderView` from 114.9 k to 114.6 k M-cycles on average (−0.2 %); the median reaches 14.3 fps. Round 12 (`MakeEdge`'s edge start in one 24-bit pass) takes `RenderView` from 115.3 k to 114.9 k M-cycles on average (−0.4 %); p25 8.8 → 8.9 fps, the rest within 0.05 fps. Round 11 (`ProjectThing`'s row loop, 4 rows a pass with K2 in BC) takes `RenderView` from 115.8 k to 115.3 k M-cycles on average (−0.5 %): p1 4.8 → 4.9, p10 6.6 → 6.7 fps, the median stays at 14.2. Round 10 (sprite column cuts) leaves these figures as they were; `DrawThings` falls from 9.08 k to 8.93 k M-cycles on average and from 107 k to 105 k at worst. Round 9 (small vertex cuts, §5.3) moves the median to 14.2 fps and leaves the tail within 0.05 fps. Round 8 (screen columns from a table, §5.3) adds about 1 % more: median 14.0 → 14.1, p5 5.7 → 5.8, p10 6.5 → 6.6, the worst pose 3.2 → 3.3 fps. Round 7 (vertex and exponent calls, §5.3) adds about 1 %: median 13.9 → 14.0, p10 6.4 → 6.5, p1 4.7 → 4.8 fps; the worst pose stays at 3.2. Round 6 (fewer round trips, §5.3) lifts the whole distribution by 3–5 %: median 13.4 → 13.9, p10 6.2 → 6.4, p1 4.5 → 4.7, the worst pose 3.1 → 3.2 fps. Round 5 (cheaper sprite drawing, `DrawThings` close up and run setup) leaves these figures within 0.1 fps: things are a small share of most poses. Its gain is in the things' own tail. Against an earlier survey of the same poses, `DrawThings` falls from 10.3 k to 8.9 k M-cycles on average and from 164 k to 110 k at worst.

The rounds help the heavy tail most: p1 rises by 87 % and the worst pose by 105 %, the median by 32 %. The best/worst facing ratio at a position falls from 3.6× to 2.2× (max 8.7× → 4.9×).

* **Facing matters more than position.** At a typical position the best facing renders 2.2× faster than the worst (p90 3.2×, max 4.9×; first survey 3.6×, 6.0×, 8.7×).
  Nearly every position has a facing at the 19.9 fps cap, usually into a nearby wall, and one below 6 fps.
* **The slow facings run along the map's long east–west axis.** Looking east or west down the chain of rooms through the central hall sees the most cells and portals.
  North and south look into nearby walls and run about 50 % faster.
* **The heaviest places** are the centre of the big hall, the room at the top of the map and the corridor west of the hall. Their worst facings fall to 2–4 fps.
  The room at the bottom, the far-west room and the eastern zig-zag stay at 12–20 fps on average.
* These are the same 13.0 fps median and 4.7 fps p10 as the random views of §5.3. The game's fog governor lifts the tail to about 6 fps at p10.
  Turning stays at 60 Hz whatever the render costs (timewarp, §3.6), so a slow pose shows up as stutter when walking, not when turning.

**How far can fog go?** I re-rendered the 300 heaviest poses of the first survey on the ROM at shorter fog distances. Each cell gives first renderer → current renderer (queued traversal and the segment fog test of to-do item 4):

| Fog distance | off | 1024 | 768 | 512 | 384 | 256 | 192 | 128 |
|---|---|---|---|---|---|---|---|---|
| median fps | 3.3 → 4.4 | 3.6 → 5.0 | 3.8 → 5.6 | 4.6 → 6.9 | 5.7 → 8.5 | 7.0 → 11.0 | 8.7 → 13.3 | 11.5 → 17.3 |
| p10 fps | 2.6 → 3.8 | 2.7 → 4.0 | 2.8 → 4.2 | 3.3 → 5.1 | 4.0 → 5.9 | 4.8 → 7.0 | 6.0 → 8.6 | 7.4 → 11.5 |

Fog now gives about 1.5× more for each step in. In the first renderer, even at 128 units, with everything past the nearest walls black, the median was only 11.5 fps. There were two reasons, both since fixed:

* **Fog skips most portals.** It is only tested at portals between different sectors, never at the internal portals that split one sector into convex cells. It also measures the distance to the portal's infinite line, not to the segment. In the model, testing the segment distance at every portal only lifts the 384-unit median from 5.7 to about 6.3 fps.
* **Cells are walked many times.** Pillars and doorways split the view into several windows. Each window walks the cells behind it again.
  In these 300 views, a frame makes **94 cell visits but enters only 32 distinct cells**. It tests **651 wall pieces where 198 would do**, if each cell were walked once.

Reproduce (about 25 min on 4 cores):

```
python3 tools/gbmodel/posesurvey.py build/rtest.gbc build/rtest.sym build/tables build/maps/E1M1.cells build/map/things.bin build/poses.csv 64
python3 tools/gbmodel/poseplot.py build/maps/E1M1.cells build/poses.csv docs/img/gbc-pose-fps.png
```

### 5.6 Dither on the web page

The view has 7 shades, but palette 0 has only 4 colours. The odd shades are a 1-pixel checker of the two neighbouring colours (`vtab` in `tools/gbtables/gen.py`).
Over 300 random views, 54 % of the view's pixels are dithered.
The web page scales the 160 × 144 screen up about 3× without smoothing, so the checker reads as a grid. A user asked whether the "crosshatch" on grey walls was intentional.
The handheld's own screen is small and soft, so there the checker shows as an even tone.

I compared four kinds of fix on a frame from the page's own emulator core (WasmBoy), at the page's scale.
The page filters run on that frame, and the patterns come from ROMs built with them. The temporal frames and the per-tile palettes are simulated from the frame.

![Dither options side by side, at the page's 3× scale](img/gbc-dither-options.png)

**1. Page-side filters (no ROM change).**

* **Checker blend (chosen).** A view pixel that is part of a 2 × 2 checker block shows the mean of its two colours.
  A pixel is in such a block if its left or right neighbour differs from it, and the row above or below has the same two colours swapped. No other pixel changes.
  The result is the renderer's own picture of 80 columns in 7 flat shades, with sharp edges. The test is local, so it does not need to know the timewarp scroll (`SCX`).
  A dithered span only 1 row tall stays dithered. Sprites are drawn in 2-pixel columns, which never form a checker. A future OAM weapon could form one, rarely.
* **Vertical 2-tap blend**, (pixel + pixel below) / 2. It cancels the checker everywhere, whatever `SCX` is, but it leaves a dotted row at every span edge: the last dithered row mixes with the next span.
* **Blur** (a 3 × 3 tent, or CSS `blur()`). It removes the checker, but it softens every edge. CSS blur also softens the HUD text.
* **Ghosting**, blending each frame with the previous one, as a slow LCD does. It does nothing to a static checker.

**2. Temporal dithering.** The ROM could add 1 to `SCX` on odd VBlanks, which is about 5 cycles in the VBlank handler. That flips the checker's phase, and the mean of the two phases is flat.
But on a PC monitor, the page shows each phase for one 60 Hz refresh, so half the view flickers at 30 Hz and every edge shifts by 1 px.
The page runs 0–3 emulator frames per display frame, so a phase sometimes repeats, which makes the flicker beat.
A 1-pixel column at the view's edge would also flicker. Alternating the pattern between the two tile buffers instead would flip at the render rate, 10–20 Hz, which is worse.
Only a slow LCD averages the phases. On the page, it would still need option 1. **Rejected.**

**3. Other static patterns.** These cost nothing, because they only change the contents of `pattab`, and the raster is driven by that table.
`RasterFrame` measured with the pose survey's `measure` on 50 poses gives a mean of 30 099 cycles (max 58 615) for both the checker and the column-pair pattern.

* Horizontal lines (alternating rows) read as venetian blinds.
* Vertical 1-pixel lines read as stripes.
* The column-pair checker (2 × 1 bricks, one per render column) is coarser, so it is more visible.

The 1-pixel checker has the highest spatial frequency of any 50 % pattern, so it is the one that the eye, the LCD and a filter average best. **Keep it.**

**4. Palettes.**

* **An even ramp from palette 0.** An LCD, or the eye, mixes the two colours of a dither in linear light. That makes each odd shade lighter than the L\* midpoint of its colours.
  With palette 0 as shown on the page (5-bit values × 8, as WasmBoy does), the 7 levels step by 18, 9, 18, 11, 15 and 11 L\*.
  No choice of the two middle colours makes that even. With the end colours fixed, the best choice still has steps of up to 17 L\*, against 18 for the current palette. **No gain.**
  The page's checker blend averages the display values (sRGB) instead. That gives an even ramp, with steps of 13, 13, 15, 14, 13 and 13 L\*.
* **Through the GBC's LCD response** (SameBoy's CGB colour curve), the step from shade 2 to shade 3 is 26 L\*, so the middle checker is the most visible one.
  Changing colour 2 from (21, 17, 12) to (18, 15, 10) would lower the largest step to 20 L\*, but on the page it would rise from 18 to 19. **Not done**, since the page is where the game is seen. It is worth revisiting on hardware.
* **Per-tile palettes.** Over 300 random views, 45 % of the view's tiles are one odd shade, and they hold 83 % of the dithered pixels.
  Three more BG palettes, (g0, g2, g5, g5), (g0, g3, g3, g6) and (g1, g1, g4, g6), would show such tiles flat: both checker colours map to the mixed grey.
  To use them, the raster would test each event for 4 equal odd shades. There are 97 events a frame, and 30 of them start a run of 4 equal odd shades. It would then write the attributes of the tiles that the run covers.
  It would also have to clear 240 attribute bytes a frame. `DrawThings` would have to reset the tiles it draws into, and each flip would need a 384-byte attribute GDMA.
  I estimate 4–5 k cycles a frame: about 15 % more `RasterFrame`, or about 2 % of a frame. The dither would also stay in the tiles at span edges, so the result is a patchwork of flat and dithered tiles. **Not done.**

**Result.** The page-side checker blend is the cheapest good option. It is on by default, and the "Blend dither" button or the D key shows the crisp pixels.
It changes nothing in the ROM, the model or the checks. In node, it takes 0.3–0.8 ms of JavaScript per drawn frame.
Run in node on dumped emulator frames, the page's filter matches a Python reference pixel for pixel. Headless Chrome screenshots of the built page show both settings.

### 5.7 Cells cut for the renderer

The cells of §5.1 were BSP subsectors merged back together, and they kept the BSP's choices: cuts at any angle, split points off the grid, and gaps between subsectors.
Merging them better does not help: an exact search over every convex union of subsectors also ends at 199 cells.
`tools/mapcomp/repart.py` now cuts the cells from each sector's outline instead (its linedefs, holes included), with no BSP:

1. **Cut.** From every reflex vertex, a straight cut runs until it meets the outline. All of a sector's cuts have one direction: vertical, horizontal, one of the two diagonals, or two crossing sets (vertical and horizontal). The faces are then convex.
2. **Merge.** Faces are merged back into as few convex cells as possible. This is an exact cover over all convex unions; among equal counts, the one that removes the most cut length wins.
3. **Pieces.** Every edge is split where a neighbour's vertex lies on it, so the two sides of a portal match piece for piece. Collinear pieces with the same neighbour and kind are joined.
   The geometry stays exact (integers and fractions) until this point. A cut that ends on a diagonal line is rounded along the cut, towards its own vertex.
4. **Choose.** `tools/mapcomp/choose.py` picks each sector's direction by measured cost. The model (queued traversal) renders 9648 poses on the 64-unit grid between the survey's points.
   Its operation counts are weighted with cycle costs fitted to `RenderView` on the ROM (R² = 0.99). The weights are, per item: piece 300, front-facing 101, vertex 736, wall range 1253, portal range 2685, implicit range 272 and column 200.
   Starting from all horizontal, each sector in turn takes the direction that lowers the total, until nothing changes. The result is `tools/mapcomp/plan_E1M1.txt`: 8 sectors vertical, 5 vertical + horizontal, 4 diagonal and the rest horizontal.

| | BSP cells (§5.1) | outline cells |
|---|---|---|
| cells | 199 | 190 |
| pieces (ROM bank used) | 1141 (to $7F92 of $8000) | 978 (to $7934) |
| implicit portals | 357, plus 22 implicit edges between sectors | 246 |
| vertices | 529 | 443 |
| void walls (gaps between subsectors) | 30 | 0 |
| vertices that make a cell non-convex once rounded | 23 | 0 |
| pieces shorter than 2 units | 31 | 0 |
| portal pieces with no exact reverse piece | 8 | 0 |

Six two-sided lines with sector 72 on both sides bound nothing, so they are dropped. A floor lamp at (3232, −3040) stood in a gap between subsectors and was skipped; it is now drawn, so there are 111 things.
Against the brute-force raycaster of §5.1 (`ref verify`, 2000 views), the portal renderer has no holes and no mismatched pixels. The raycaster's own gaps fall from 1.55 % to 0 %, because the gaps between subsectors are gone.
The ROM matches the model on every view checked: `rcheck.py` with 300 views, 768 views with random doors and 300 views with fog at 512, and `tcheck.py` with 300 + 150 views.
`movecheck.py` passes, and the autopilot still finishes E1M1. It follows other waypoints now, since the cells differ, and takes 30 s of level time.

**Cost, measured on the ROM** (queued traversal, doors open, no fog):

| | BSP cells | outline cells |
|---|---|---|
| the 300 heaviest poses of the first survey (§5.5): render + raster + sprites, mean | 470 k | 418 k (−11 %) |
| ... fps median / p10 / min | 4.36 / 3.83 / 2.81 | 4.62 / 3.84 / 2.78 |
| ... per frame: cell walks, pieces tested, portal ranges, vertices | 43.6, 297, 39.1, 98.6 | 41.7, 240, 35.1, 85.4 |
| 300 random views (`rcheck.py`): `RenderView` mean / p50 / p90 / max | 142 k / 119 k / 291 k / 404 k | 137 k / 116 k / 272 k / 386 k |
| pose survey (§5.5): fps median / p10 / p1 / min | 13.6 / 5.9 / 4.1 / 2.8 | 13.9 / 5.9 / 4.2 / 2.8 |
| pose survey, the same 8944 poses: mean cycles | 170 k | 167 k (−1.5 %) |
| ... the 10 % of them that were heaviest with BSP cells | 413 k | 373 k (−9.7 %) |
| ... p90 / p99 / max of all poses | 341 k / 495 k / 732 k | 343 k / 488 k / 739 k |

Most of the saving is in pieces tested (−19 %), vertices projected (−13 %) and portal ranges (−10 %).
The poses that were heaviest get 10 % cheaper, but the tail of the whole survey hardly moves: other poses, about as heavy, take their place, and p90 stays at 341–343 k.
The new cells have 24 more walkable survey poses, in the former gaps.
Under the old depth-first walk, which revisits cells once per window, the same idea gave more: the 300 heavy poses fell from 659 k to 548 k cycles (−17 %; plan chosen with that walk's weights, 3.25 → 3.46 fps median).
The queued walk already removes most repeated visits, so less is left to save.

What did not help:
* **One direction for every sector.** All vertical cuts saved 7 % on the heavy poses with the depth-first walk, all horizontal 8.5 %; choosing per sector saved 17 %. Neither diagonal is good everywhere (221 and 228 cells).
* **Weighting heavy views more** (`choose.py` POWER 2, the sum of squared costs). In the model it trims the p99 of the grid by 3 %, but on the ROM's 300 heavy poses it is 5 % slower than the plan above. The two plans differ in a few large sectors, and the heavy poses sit in one area of the map.

What is left in the heavy views is mostly real geometry: pillars, steps and doorways between different sectors.

Reproduce (with the console map, below, the WAD to give is `build/maps/E1M1.wad`, which `map.sh` writes):

```
python3 tools/mapcomp/choose.py build/maps/E1M1.wad E1M1 build/tables tools/mapcomp/plan_console.txt 64   # ~25 min on 4 cores
sh tools/mapcomp/map.sh                                                                                # uses plan_console.txt
```

**The console E1M1 (since 14 Dec 2026).** The game now uses the E1M1 of [squashware](https://github.com/fragglet/squashware) (`levels/e1m1.wad`, CC0, the map named `MAP01`), the simpler layout of the console ports, with the shareware WAD's sprites and everything else. It measured 10–17 % faster across the pose survey (to-do item 5). Put it in `wad/e1m1.wad` next to `wad/DOOM1.WAD` (CI fetches it from a fixed commit and checks its SHA-1). `tools/mapcomp/map.sh` writes `build/maps/E1M1.wad`, DOOM1.WAD with the console map's lumps in place of E1M1's (`wadswap.py`), and compiles it: 174 cells, 882 pieces, 204 implicit portals, with its own cut plan, `plan_console.txt` (16 sectors not cut horizontally).
* **Either map.** `sh tools/mapcomp/map.sh shareware` builds the original E1M1 instead (`plan_shareware.txt`, `fogbudget_shareware.inc`); then `build.sh` as usual. The game tests and the cycle baselines are the console map's, so CI uses only that one.
* **Render-alike portals (15 Dec).** A portal between plain sectors that paint the same colours on both sides (here the outdoor sky sectors 43, 50, 60 and 61) is drawn as a cut: 22 pieces, to-do item 5b.
* **Specials from the WAD.** The map compiler writes a `specials` section at the end of the cells file: the moving floors (sectors tagged by line specials 36 and 88) and their trigger lines, the light effects (sector specials 1, 8, 12), the exit switch (line special 11) and player 1's start. `gbrender.World` reads it, and `mkmap.py` builds its tables and `map.inc` (`START_*`, `EXIT_*`) from it, instead of E1M1's sector and line numbers. Built from the original E1M1 this way, the game ROM is byte-identical to before.
* **The console map's numbers.** The closet is sector 19 (line 278 lowers it), the lift 29 (line 178), the blinking light 65 and the strobe 8; it has no glowing sectors. 79 things against 138, so `mkthings.py` now keeps the 10 drop slots just before the fireballs whatever the map holds (`FIRSTDROP` 115): a drop's chain nodes `$E0 + d + 10 k` allow no more.
* **Tests.** The game tests use the new sector numbers. `imptest` lowers the closet first, while its imps sleep (here, once awake, they walk out as it lowers), and shoots the walking imp from a fixed spot. `lighttest` checks the slots by kind and the glow only if the map has one. `shotguntest` waits for the HUD's next pass.

### 5.8 Wall lines (Phase 7, to-do item 10)

The walls carry lines taken from DOOM's own textures: each texture's strongest dark horizontal rows and vertical seams (`tools/mapcomp/texlines.py` extracts them from the WAD into `texlines.txt`; `tools/gbmodel/texstyle.py` ranks them).
A line is kept while the wall is near enough that it stays at least 3 rows (a seam 3 columns) from every stronger one, so the pattern thins out with distance rather than turning to noise.
A wall part (a wall's middle texture, a portal's upper or lower one) keeps at most its 4 strongest rows.

* **Lines are fractions of the wall.** DOOM pegs a texture to a floor or ceiling, so on a part whose heights do not move a texture row sits at a fixed fraction f/32 of the part's height. The map compiler stores each part's fractions (`mkmap.py build_tex`; equal lists are shared, 1.7 KB in all). In a column the row is r = yt + MUL[f][d], with yt and yb the part's top and bottom edge rows and d = yb − yt: one table lookup, no extra edges to step. Parts whose heights move (doors, lifts) keep their seams but have no lines.
* **Lines are marks, not spans.** A first version put each line in the span lists as two entries (the dark row, then the wall again). The rasteriser handles four columns at a time and must stop at every row where one of them changes, so a sloped line cost two raster events per column: about 170 M-cycles per line pixel pair, +78 % for the whole frame. Now the column loops store only the line's row, per column (`texture.inc`, in the unused tops of the list pages), and after the raster `MarkLines` darkens those two pixels in the tile data: colour c → c − 1 (black → 1), plane 0 flipped and plane 1 kept only where plane 0 was set, 14 M-cycles a mark. The model does the same in `Frame.cimage`.
* **Seams are columns.** A seam is drawn as its column's wall span two shades darker, so it costs the rasteriser nothing. Its column comes from the seam's distance along the piece, through the same log/atan tables as the vertices; the piece's seam distances are stored with it.

On the 50 views of `cyclecheck`, the frame costs 34 % more than flat walls: `RenderView` +39 %, the raster +24 % (most of it `MarkLines`). Per view: 133 textured column spans, 257 marks, about 17 k M-cycles of per-piece setup (half of it the seams' columns). The level of detail changes this little: near walls carry most of the lines. The pose survey: see §5.5, round 21.

### 5.9 Colour (Phase 7, to-do item 9)

The view is now in colour. The BG has 8 palettes of 4 colours, and the attribute map picks one per 8×8 tile, so colour is per tile: every pixel of a tile shares its palette, and the 7 dithered shades stay within it.

* **Hues.** Palette 1 is the HUD's; the other 7 are hues, each a ramp from near black to a light tint: grey, tan, brown, olive, green, blue and red (`tools/gbmodel/hues.py`). A flat or wall texture's name picks its hue: tan for the base's STARTAN walls, olive for STARG, brown for wood, steps and the brown floors, blue for the sky and the computer room's floor and walls, green for nukage, red for the exit sign; anything else is grey. Each sprite has one too: the zombieman olive, the sergeant grey, the imp brown, barrels green, fireballs and explosions red. (Since revised from the WAD: see below.) `mkmap.py` writes the palettes (`palettes.bin`: the normal set, and an all-red set for the hurt flash).
* **Hues ride in the shade byte.** A span list entry's shade byte was 0..6; it now carries the hue in bits 5-7. The sector records' ceiling and floor shades carry their flats' hues (and the light slots and fog backdrop OR them in), and a wall part's hues are in byte 9 of its texture slot, which `TexHook` ORs into the wall's shade (a portal's upper and lower parts may differ, so the lower one has its own, `hShadeL`). The rasteriser's pattern index is 8·s0 + s1: the ×8 shifts the even column's hue out, so only the odd column needs `and 7`.
* **Which hue a tile takes.** Each tile takes the hue of the surface at its centre: render column 4t + 2, view row 8k + 4. `AttrPass` runs after `MarkLines` and walks that column's list once per strip, filling `wAttr` (240 bytes in cart RAM, strip-major) run by run: about 5.6 k M-cycles a frame. A thing overwrites a tile when it covers that tile's sample pixel (`ThMark`, in `DrawThings`, with the sprite's hue). So a monster colours the tiles it mostly covers, and the wall behind it shows through its edges in the monster's palette; at this scale that reads as a soft outline rather than a clash.
* **Getting it to the screen.** In the game, `AttrCopy` (unrolled, in bank 59, about 3.5 k M-cycles) expands `wAttr` into a 12 × 32 map image in WRAMX, with the bank bit and the mirrored timewarp edges (flipped tiles) in place. The VBlank frame copy adds 128 bytes of attribute GDMA to each of its 3 chunks, so the attributes swap with the tiles. The palettes are written in VBlank with 64 unrolled `ldh [c], a`, only while LY < 150; otherwise the write waits a VBlank.

The model is the spec here too: `Frame.attrs` gives the 12 × 20 grid and `Things.draw` marks it, and `tcheck.py` now compares `wAttr` with it as well as the tiles (0 differing views in all four modes). On the 50 views of `cyclecheck`, the frame costs 5.1 % more (40 columns: 6.0 %): `RenderView` +0.6 %, the raster +20.8 % (`AttrPass`), `DrawThings` +10.9 % (`ThMark`). `AttrCopy` and the extra DMA are not in `cyclecheck`. The pose survey: see §5.5, round 22.

![Six frames of the game in colour, from the start walking into the courtyard (PyBoy)](img/gbc-colour.png)

**Colours from the WAD (15 Dec).** The first hues were picked by eye. They now come from the WAD: each flat's, wall texture's and sprite's mean texel colour (PLAYPAL), weighted by how much of the map uses it (walls by length, flats by sector). Each palette takes its surfaces' mean hue and saturation, with the saturation lifted (× 1.25 + 0.05, at most 0.7) so a tint survives the GBC's 15-bit colour and the dither. Its four colours keep one lightness per index whatever the hue (`LRAMP`), so a shade reads the same in every palette. What changed: the computer panels and the sky are grey, as in the WAD (dark panels with a few lights, an overcast sky), and only the blue carpet and the blue items stay blue. The zombieman is tan and the barrel and dead marines olive (their mean colours), and the candelabra is brown. Medikits, stimpacks and shell boxes stay red for their crosses and shells. The browns and tans are greyer, nearer DOOM's muted base. Textures much darker or lighter than the usual wall now shift the light of the pieces they cover (`hues.ALBEDO`, about 48 log2(lum / 95), clamped): computer panels and the slime walls −24 to −32, the light strips +24. It is folded into each piece's light row at map build, so it costs nothing at run time. `cyclecheck` −0.04 %; `rcheck` and `tcheck` 0 differing views, and all game tests pass.

![Before (left) and after (right): the same six views with the hand-picked and the WAD-derived colours (model)](img/gbc-colour-wad.png)

**DOOM beside the GBC (15 Dec).** `tools/doomref/` renders the same poses in DOOM itself. It builds doomgeneric (a port of id's source) with a platform layer, `shot.c`, that runs without a display, places the player at each listed pose and writes the 3D view (no status bar, weapon or messages). DOOM runs at skill 4 (Ultra-Violence), whose things `mkthings.py` keeps; monsters are kept from waking by giving the player no health. The map is the console E1M1 the GBC uses, with the three console texture names it lacks renamed to the stand-ins in `texlines.ALIAS`. `sheet.py` renders the model's views of the same poses and puts them side by side, at the GBC's eye height and 90° field of view, with DOOM's view cropped to the same focal length. It also prints each image's mean luma by screen third. Building and running:

```
sh tools/doomref/build.sh      # clones doomgeneric at a fixed commit into build/, writes build/doomshot
sh tools/doomref/run.sh        # build/doomref/dN.ppm for tools/doomref/poses.txt
python3 tools/doomref/sheet.py build/doomref sheet.png [GBCDIR ...]
```

**DOOM's light (15 Dec).** The first sheet showed that the geometry matches but the GBC was far too bright: mean luma by screen third (top, middle, bottom) 147, 123, 131 against DOOM's 93, 72, 59. Floors were worst: DOOM's flats are about half as bright as its walls, and ours were as bright or brighter. Three changes, all in tables and map build data, so they cost nothing at run time:

* **The shade table follows DOOM's light diminishing** (`gen.doom_bright`, from `r_main.c`'s `scalelight` and `zlight`): colormap level (15 − light/16)·4 − 1280/z, clamped to 0..31, brightness (32 − level)/32. A wall's shade is the one whose brightness as seen is nearest 1.3 × that × a median texel (luminance 95 of 255) (`gen.shade_of`; `SHADEV` gives the 7 shades' brightness, with each dither mixed in linear light). The gain of 1.3 keeps it a little brighter than DOOM, for an LCD. The old table subtracted 0.1 per unit of depth from the light, so near walls in a light-160 room were a shade or two brighter than DOOM's and far ones went to black, where DOOM's stay at about a third of full brightness.
* **Floors and ceilings take their flat's brightness.** Each flat has a brightness factor, its median texel luminance over 95 (`hues.FLATALB`): 0.28 for `CEIL5_1`, 0.5–0.6 for most floors, 1.17 for `FLAT23`. A sector's floor and ceiling are each one shade, made at map build (`plane_shade`, also for the light slots' rows), so the factor multiplies brightness directly. A light offset could not do this: DOOM's distance term saturates near full light, so in a light-255 room 64 light units darken a surface by only about a sixth. Ceilings are shaded as at depth 128 and floors at 192 (`CEIL_Z`, `FLOOR_Z`; before: 128 and 512, the floor a shade darker for contrast, which the flats' own brightness now gives). Liquids glow (× 1.6), replacing nukage's +48 light. Walls keep light offsets (`hues.ALBEDO`), now 64 log2(lum / 95): 64 light units halve the brightness near full light.
* **The sky is shade 4**, not 5, nearer DOOM's grey clouds over dark hills.

Result: 102, 91, 84 against DOOM's 93, 72, 59. Outdoor dirt is dark brown, nukage deep green, indoor ceilings dark grey and the light-panel ceilings brown. Grid lines stay visible on the darker floors. `cyclecheck` −0.48 % (40 columns −0.46 %): more of the view is in the dark shades. `rcheck` and `tcheck` 0 differing views; game tests pass. Two poses of the first sheet faced a wall at close range; they are now a view across the hall and one into the stair room west of the start. With those, and DOOM at skill 4 (the first sheet used skill 3, so it lacked some of the GBC's monsters): 89, 78, 68 against DOOM's 80, 58, 48.

![DOOM (left), the GBC before (middle) and after (right): six of the ten poses (model)](img/gbc-doom-light.png)

### 5.10 Floor and ceiling grids (Phase 7, to-do item 10)

DOOM's flats are mostly 64-unit tiles, and their seams recede to the horizon in rows that tell you how far away the floor is. The flats themselves are noise at 160 × 96, so the renderer now draws only the seams: a line every 64 units in x and in y, on every floor and on every ceiling that is not the sky. Liquids (nukage, water, lava, blood, slime) are left plain, as DOOM never tiles them. In the game, B + Start turns the grid off and on (Start alone still toggles the fog).

* **Rows from logs.** For a plane at height H from the eye, the line at distance d along x crosses column x's ray at row offset o = 80 H |Dx| / d from the horizon, where Dx is the ray's x component per unit of perpendicular depth (cos and sin of its angle over cos ψ). In logs that is one subtraction: o = 2^(v/64) with v = lh + lc − L, lh = log2 H, lc = log2(80 |Dx|) per column and family (once per view angle, `GridLogs`), and L = log2 d for the 8 nearest lines each way (once per frame, from the player's position). `EXPR` maps v to o (capped at 48, below the deepest window), so a line costs a 16-bit subtraction and a lookup.
* **A cursor per column, plane and family.** A column's cells are walked front to back, so each later window lies beyond every crossing already passed: each family keeps a cursor into its 8 lines and only moves it on. A line nearer than the window is skipped for good; one beyond it waits for a later cell. Rows closer to the horizon than √(3.75 H) (the least offset `omin`, per plane: 12 rows for the floor at eye height 41) get no lines, where they would crowd into noise; the grid stops there.
* **Runs, drawn like marks.** A crossing at row r draws a run from r towards the same line's row in the next drawn column (one row at least), clipped to the window, so steep lines stay connected. Each column keeps up to 7 runs (2 bytes each, WRAMX bank 7, beside the column code); after the raster, `MarkLines` darkens their pixels as it does the wall lines (§5.8).
* **Where it runs.** `GridGate` (ROM0) is called from the wall and portal column loops before the spans are emitted, and passes only columns whose window reaches the plane's least offset. `GridCol`, the two family loops and the tables run from WRAMX bank 7 (code copied there at the first frame, with its per-cell constants patched in: lh, `omin`, the window). `GridLogs` is skipped while the view angle stays the same (walking straight).

The model is the spec (`Frame.grid`, `Renderer.grid_frame`, `grid_ctx`); `rcheck.py` compares the runs too, 0 differing views in all four modes. Per view on the 50 `cyclecheck` views: about 130 plane windows, 260 family calls and 320 runs; `GridCol` and its loops about 90 k M-cycles, `GridLogs` with its log-sines 40 k (only when the view turns), `MarkLines`' runs 17 k. The frame costs 75 % more (`RenderView` +91 %, the raster +37 %); 40 columns +55 %. In the game, walking from the start, 12.0 fps without the grid against 7.9 with it. The pose survey (§5.5, round 23): median 11.5 → 6.4 fps, p10 6.0 → 3.9. That is too much to keep on by default, so cost came next.

**Every other column (round 24).** `GridGate` returns at once for odd columns, and `MarkLines` draws each even column's runs 4 pixels wide (`GSTEP` = 2; the model's `Renderer.gstep`). Lines keep their shape but step in 4-pixel units, and a run can reach a pixel past a wall edge, since the odd column's window is not checked. The frame costs 20 % less (`RenderView` −22 %, raster −13 %; 40 columns, which already skipped odd columns, −3.8 %), and the survey's median rises from 6.4 to 8.1 fps; in the game, 9.6 fps against 11.9 without the grid. What is left, per `cyclecheck` view: `GridCol` 19 k M-cycles (77 calls, about 250 each, mostly patching the family loops), the family loops 27 k (about 400 steps, of which 160 draw a run, 100 skip a hidden line and 150 stop), `MarkLines` 17 k (with the wall lines), `GridLogs` 13.5 k (when the view turns) and `GridGate` 3.7 k. Tried and dropped: every 4th column (stairs 8 pixels wide, too blocky); stepping 80 Dx linearly across the view (bit-exact, but the 24-bit sums and their log lookups cost more than the `LogCos`/`LogSin` calls they replace, +1.2 %); fewer far lines (`omin` from 3.75 H to 6.6 H or 10 H: −2.1 % or −3.9 %, losing the recession). A checkerboard (alternate tiles darkened) reads well in a model mock-up, but it needs the same crossings and then fills the areas between them, which costs the raster more than the line runs; it would be a look, not a saving.

**Slow frames exposed two game bugs.** A frame moves the player up to `MAXTICKS` × `WALK` = 72 units (more diagonally), and at the grid's frame rates the moves got long enough to miss things. (1) A walk-over line fires if the halfway point of the frame's move is within its box + RADIUS; across the line that allowed only a 32-unit move, so the closet's line 278 was walked over without lowering it. The trigger boxes now reach `TRIGHALF` = 52 units further across the line (`mkmap.py`). (2) `Pickups` tested only the player's position, against items within 31 units on both axes: a 72-unit move could step over a clip. `PickMove` now also tests the halfway point of the move, in the cell of the last render and the current one (a move of 128 units or more, a respawn, skips it). `lifttest.py` and `droptest.py` now also walk until they arrive rather than for a fixed number of frames.

![The game without (left) and with the grid (right): the start room, the hall, the courtyard (PyBoy)](img/gbc-grid.png)

### 5.11 A pattern library for floors, ceilings and walls (design; model mock-ups)

The grid showed that a surface's pattern receding to the horizon is most of what makes it read as a surface. DOOM's flats differ, though: E1M1 has hexagonal tiles (FLOOR4_8), brick-like pavers (FLOOR5_4), large stone tiles (MFLR8_1), streaked grey stone (FLAT5_4), mottled brown rock (FLOOR7_1, CEIL5_1), panels of round lights (TLITE6_6) and a diamond light (TLITE6_4). So the next step is a pattern per flat, and some for walls, each drawn the way the grid is: darkened pixels over the flat shade. Mocked up in the model first (`tools/experiments/patterns/`: floating point, per pixel, at full width), to choose the looks before building any of them.

* **A pattern is a function of world position.** For floors and ceilings, (u, v) on the plane; for walls, (s, t) along the wall and up it. It gives a tile id and a fill flag. A pixel is darkened where its tile id differs from the pixel below's or the right neighbour's (a line), or where the fill is set. Lines, bricks, pavers, hexes and diamonds are tile ids; a checkerboard, mottle, water marks and lights are fills. Lights are drawn as a darkened surround, since the marks only darken.
* **Level of detail by feature size.** A pattern lists levels, coarse first, each with a feature size S. A level is drawn while S o² / (80 H) ≥ 2.5 rows (o rows from the horizon, H the plane's height from the eye; for walls, S · 80 / z), and the finest level allowed is used. For S = 64 that is the grid's √(3.75 H) rule. Fine detail (12-unit mottle, 16-unit bricks) fades first, then the coarse, so no level turns to noise.
* **Precomputing.** A floor's look depends on the view angle and on the position modulo the pattern's period, so whole images cannot be stored. What is fixed is what the renderer already tables: each row's depth for a given plane height, and each column's ray direction. DOOM's own floor drawing uses both: per row, the start and step through the flat are computed once (from those tables and the view), and every pixel adds the step and reads a texel. On the GBC that is the alternative to the crossing method of §5.10, and the two suit different patterns:
  * **Crossings** (the grid's method, extended): cost grows with the lines on screen, not with the pixels. Line families in other directions (diagonals for diamonds, three at 60° for hexes) need a log per column and family, as x and y do now. Segments (bricks, pavers, hexes, water marks) need the crossing's position along its line, so one more `EXPR` lookup to test it against a small mask. A checkerboard fills between consecutive crossings. Mottle and round lights do not fit.
  * **Per-row stepping**: cost grows with the pixels, any pattern fits (a 1-bit mask, mipmapped per row by depth), but needs DOOM's visplanes: floor windows per column turned into spans per row and plane. About 2,000 samples a frame at 4-pixel columns: an estimated 30-50 k M-cycles, near the grid's cost today. Not measured.
* **Walls.** Wall patterns use the existing marks (§5.8): horizontal lines and vertical seams already come from the textures. New: bricks (seams that alternate per row band), vertical water marks (broken streaks down the wall), and decals, small shapes at fixed places in the texture's period (STARTAN's rust stripes, a vent on STARG, a screen and a vent on the computer panels, the switch plate, the exit door's frame). A decal costs a test of the column's texture u against its span, plus its rows, only in the columns it covers.

The mock-up's choice for E1M1: MFLR8_1 grid (most ceilings, as now), FLOOR4_8 hexes, FLOOR5_4 irregular pavers, FLOOR7_1 and CEIL5_1 mottle, FLAT5_4 water marks, TLITE6_6 round lights, TLITE6_4 a diamond, FLAT23 a checkerboard, the blue carpet plain. Per view on the 50 `cyclecheck` views, at full width: the grid darkens about 410 pixels; the floor and ceiling patterns 520; with the wall patterns and decals, 910.

![Ten patterns on the start room's floor (model mock-up, full width)](img/gbc-patterns-gallery.png)

![Ten views: the grid only (left) against the patterns per flat, with wall patterns and decals (right) (model mock-up)](img/gbc-patterns-map.png)

**First stage built (15 Dec): line sets per flat.** Each flat now picks from four line families: x and y lines every 64 units (set A, the grid as before) and the lines halfway between them (set B). Set B has its own least offset, sqrt(7.5 H) rows instead of sqrt(3.75 H), so a 32-unit pattern fades to its 64-unit lines with distance instead of turning to noise. E1M1's choice (`gbrender.GPAT`), from the WAD's flats:

| Flat | Where | Lines |
|---|---|---|
| MFLR8_1 | most ceilings | 64 × 32 stone blocks (bricks later) |
| FLAT5_4 | most floors, some ceilings | x lines 32 apart (its streaks) |
| FLOOR4_8 | hex-tiled floors | the 64 grid (hexes later) |
| FLOOR5_4 | brown pavers | 32 × 64 |
| TLITE6_6 | light panels | the 32 grid |
| FLOOR7_1, CEIL5_1, FLAT23, FLAT14, TLITE6_4 | courtyard rock, dark ceiling, metal, carpet, diamond light | plain |
| liquids, sky | | plain |

* **Data.** `gpat.bin` (bank 49 $7600, replacing `gridoff.bin`) holds a byte per sector: the floor's families in bits 0-3 (x A, y A, x B, y B), the ceiling's in bits 4-7.
* **Code.** `GridCtx` patches `GridCol` only when a plane's families differ from the last cell's: a family that is off has its cursor test's `jr nz` turned into `jr`, so it is skipped as if all its lines were passed, and set B's two families sit behind one patched `jr` with set B's least offset patched in before them and set A's after. Set B's lists are on the free page $DE of bank 7 at the same low bytes as set A's ($C0-$FF), so a cursor's start is the same for both sets; set B's cursors use the odd column offsets of the cursor pages, which the grid (even columns only) left free. `GLC` and `GridCursors` moved to $DE00 to make room for the new code at $D900.
* **Cost.** `cyclecheck`: total −2.7 % (40 columns −3.1 %), as the plain surfaces skip their lines; views with many 32-unit lines rise by up to 11 %. Per frame, set B adds its 4 lists (`GridBegin`) and its 4 cursors per drawn column (`GridCursors`), about 1.2 k M-cycles. Pose survey (round 25, §5.5): median 8.1 → 8.5 fps, 10 fps or more on 40 % of poses (34 %), p10 4.7 → 4.6.

![DOOM (left), the line sets per flat (middle) and the single grid before (right): the carpet and the courtyard are plain as in DOOM, the pavers and stone blocks get their 32-unit lines](img/gbc-patterns-stage1.png)

Next stages, in order: bricks (set B's lines drawn only in every other band of the other family: the crossing's position along its line from one more `EXPR` lookup), checkerboard fills between crossings, then diagonal and 60° families (diamonds, hexes).

---

## 6. Plan

| Phase | Deliverable | Exit criterion |
|---|---|---|
| 0 | This document | Agreed direction ✅ |
| 1 | **Map compiler** (Python): WAD → E1M1 → convex cells, portals, PVS, colours, ROM blobs | Cells/portals verified visually (SVG dump). Cells and portals done ✅; ROM blobs to do |
| 2 | **PC reference renderer** (C) using the *exact* GBC algorithms & number formats, with an op-cost counter | Pixel-correct PNGs at 160×96; cycle estimates over thousands of sampled viewpoints (avg / p95 / max). Algorithm and costs done ✅; fixed-point formats to do |
| 3 | **GBC skeleton** (RGBDS): double-buffered tile framebuffer, HDMA, HUD window, input, timewarp; microbenchmarks of log lookup, column step and strip raster | Runs in an emulator; measured cycles match the model. Done ✅ (§5.2, §5.3) |
| 4 | Port the renderer to SM83 asm; profile in an emulator with cycle counters | Walk around E1M1 at the target frame rate. Walkable, bit-exact against the model, 12.9 fps median (§5.3) ✅; heavy tail still below target |
| 5 | Movement, collision, doors and lifts (16-bit sim at reduced tic rate) | Can complete E1M1 without monsters ✅ (§5.3: doors and the exit switch; the autopilot finishes in 25 s). The closet and the lift move too (§5.4) |
| 6 | Things: items and monsters (prescaled silhouettes), weapon sprites, simple AI, sound effects | Playable E1M1. Things are drawn and clipped, bit-exact, and items can be picked up (§5.4); monsters do not move or fight yet |
| 7 | Polish: CGB palette hues per material, floor shade bands, cheap procedural "textures" (stripes and panels from the wall u-coordinate) | Looks like DOOM, squinting |

Toolchain: RGBDS for the renderer core (cycle-critical), optionally GBDK-2020/SDCC for non-critical game
code; Python for the map compiler; a headless emulator in CI to track cycles per frame as a regression metric.

---

## 7. Prospects & risks

**Feasible:** a flat-shaded, first-person, real-time walk through E1M1 at roughly 10–20 fps on a stock
GBC. Real-time 3D on this CPU class has shipped before (e.g. the flat-shaded *Faceball 2000* and Argonaut's
*X* on the original Game Boy, at much lower resolution and complexity). Our edge is precomputation that commercial
games of 1991 could not afford, because ROMs were small and expensive.

**Hard but plausible:** monsters with correct occlusion, doors/lifts, playable combat, a 60 Hz feel via timewarp.

**Out of reach (honestly):** full DOOM texturing at speed, all episodes, faithful 35 Hz game simulation,
and DOOM's audio.

| Risk | Impact | Mitigation |
|---|---|---|
| Estimates are optimistic | Lower fps | Validate with the PC cost model (Phase 2) and microbenchmarks (Phase 3) before the big port |
| Convex-cell decomposition is messy on real DOOM geometry (e.g. non-simple sectors) | Map compiler effort | Start from BSP subsectors (always convex) and merge greedily; fall back to raw subsectors |
| Log-table precision near the near plane / huge walls | Jitter | Clamp; switch to an exact divide path for tiny Z; shared vertex cache prevents cracks |
| 4 colours per 8×8 cell | Ugly colour clash | Grayscale ramp + dithering first; hue palettes per cell as a polish step |
| Game logic eats the budget | Lower fps | 16-bit rewrite, reduced tic rate, only wake nearby monsters, PVS-based sight checks |
| SM83 assembly effort | Schedule | Keep the PC reference renderer as an oracle; test each asm routine against it |

**Bottom line:** keep DOOM's best idea (front-to-back, zero-overdraw column rendering with
per-column vertical clipping). Throw out its arithmetic, its BSP traversal, its visplanes and its
framebuffer format. Spend the cartridge's megabytes on tables and precomputed visibility. I rate the
chances of a smooth, recognisable, untextured E1M1 walkthrough as good, and of a genuinely playable
E1M1 with monsters as moderate.

*Update after measuring the real map (§5.1):* the median view is cheaper than estimated, at around 17–19 fps.
The worst views across the courtyard are about 2× heavier than estimated, at around 6 fps even with
fog and dynamic resolution. The assessment stands, with the heavy tail as the main engineering target.

*Update after the SM83 measurements (§5.2):* the column loops and the raster cost about 3× my guesses. The totals still land on the
earlier pessimistic estimate: about 17 fps median at 80 columns and 22 fps at 40 columns. At 40 columns with fog, 90 % of views run at 13 fps or better, and the worst view runs at about 7 fps.
Most of a median frame's cost is now measured rather than guessed. The assessment stands.

*Update after the live port (§5.3):* every cycle is now real. Traversal and range setup cost more than the model assumed.
The live ROM runs at 12.9 fps median and 4.8 fps at p10, at 80 columns with no fog. It is a smooth, recognisable walk through E1M1, with 60 Hz turning.
Closing the gap to the §5.2 targets now depends on the heavy-tail work: fog, dynamic resolution and examining fewer pieces.

### Immediate next steps

**To do, in priority order** (rerun the pose survey of §5.5 after each round):

1. ~~**Walk each cell once per frame.**~~ Done: **queued traversal**. A portal no longer recurses at once. It queues its column window for the cell behind it, and `RenderView` pops windows nearest entry portal first (key: the smaller log distance of the portal's two ends).
   A window that touches the cell's last queued window merges into it. This keeps front-to-back order without any dependency tracking, because each open column belongs to exactly one queued window, so the columns never see their cells out of order.
   On the 300 heaviest poses, a frame makes 44 cell visits instead of 94 (32 distinct cells), tests 297 pieces instead of 651, and sets up 57 ranges instead of 92. `RenderView` there falls from about 600 k to 400 k cycles.
   The queue lives in WRAMX bank 7 (32 windows, 200 visits a frame at most). The picture differs from depth-first order in about 0.3 % of pixels, at shade edges of far walls. The model is the spec, and `rcheck.py` and `tcheck.py` give 0 differing views.
2. ~~**Latency prediction for movement.**~~ Done, see §5.3. Frames are rendered from where the player will be when shown, checked with `TryMove`. It costs about 2.5 k cycles a frame, and the frame rate is unchanged within noise.
3. ~~**Walk only the visible arc of a cell.**~~ Done. A cell's pieces form one closed chain, and a front-facing piece has its start on the left. Walked forward from the piece after the entry portal's own reverse piece, the chain gives more back-facing pieces of the near side, then the far side from left to right, then the near side again.
   So a queued window now carries its entry piece, and the walk starts after it. It stops at the first front-facing piece whose right column, before the clamp to the window, reaches xr: every later piece is right of the window or back-facing. A window merged into another keeps that one's entry, as any entry portal is on the near side.
   * Data: `mkmap.py` stores the reverse piece's index in the piece record's back-sector byte. A portal reads its back sector from the neighbour's cell record instead.
   * Walked whole, from piece 0: the viewer's cell, the 5 portals with no exact reverse (T-junctions), and the 21 cells that rounding to integer vertices made non-convex. In those cells, the stop skipped 1-unit wall stubs: in 20 of 20 000 random views, up to 93 pixels each.
   * Check: the model can test every skipped piece against the window. None would have been visible, over 20 000 random views and the 300 heaviest poses.
   * `DoPiece` also finds the right column first, and drops a piece that ends left of xl before the second `SCREENCOL`.

   On the 300 heaviest poses, a frame tests 184 pieces instead of 297, and transforms 89 vertices instead of 99. `RenderView` falls from 374 k to 351 k cycles (−6.4 %), p90 from 440 k to 413 k, and the worst from 580 k to 531 k.
   Over `rcheck.py`'s 300 views: mean 142 k → 135 k, p90 291 k → 274 k, max 404 k → 370 k. With fog at 512: mean 107 k → 104 k.
   On 30 heavy views, `DoPiece` is entered 196 times instead of 314, for the same 59 ranges. The waste left is the near-side pieces before the far side, and the far pieces left of the window.
   The changed walking order changes a few merges and draw-order ties. 2 of the 300 heavy and 1 of 300 random views differ, in 0.0036 % of pixels. The same views differ when the walk is only rotated, without the stop. `rcheck.py` (also with fog and random doors) and `tcheck.py` give 0 differing views.
4. ~~**A better fog test.**~~ ~~Test the segment distance, not the infinite line, and test it at internal portals too.~~ Done (`FogFar`): a portal's nearest point is the foot of the perpendicular if it falls between the ends (the ends' `cos(θ − φ)` differ in sign), otherwise its nearer end. Bit-exact; see the fog table in §5.5. The game's governor now steps down to 512 and 384 units as well.
5. ~~**Cheaper range setup.**~~ Done for narrow ranges (§5.3, *Narrow ranges*): `RenderView` −4.7 % on the heaviest poses.
6. ~~**Fog backdrop.**~~ Done (§3.7): a fogged portal shows a flat wall in the far room's colours, not black.
7. ~~**Turning jump-back.**~~ Done (§3.6): the timewarp shift had the wrong scale for the centre of the view.

**Open, in priority order** (re-prioritised 15 Dec 2026). **The look comes first: wall textures (item 10; lines and floor/ceiling grids done, the grid's cost next), colour (item 9, done); then in-between frames (item 7), then the nukage experiment (item 7a), then the rest of 3 and 2.** The in-between experiments showed that what an approximate frame costs and how its errors look both depend on the walls' look: on textured walls a misplaced edge becomes swimming or crawling texture, and texturing adds work to the rasteriser, which every displayed frame runs. So the look is settled before more approximation. Optimisations that do not touch the picture (geometry, traversal, game logic) are not affected. (Before: 6, 5, 5b, 7, then the rest of 3; 6, 5 and 5b are done.)

Where things stand: E1M1 is playable from start to exit with the pistol, shotgun and fist, every E1M1 monster type, infighting, barrels, doors, both moving floors, light effects, secrets, sound and music. Over the survey's 7 960 poses, the median is 14.3 fps, p10 6.7, p1 4.9, the worst pose 3.4 (§5.5). Rounds 11–18 (small `RenderView` cuts) moved the median by only 0.15 fps in total, so they are done. On the autopilot's run (`LOOPPROF=1 autoplay.py`), a main-loop pass costs 145 k M-cycles: `RenderView` 72 k, the rasteriser 28 k, `DrawThings` 7.6 k, and game logic about 37 k (`UpdatePlayer` 11.7 k, `ThingThink` 9.4 k, `MoveSome` 8.1 k, the rest 7.4 k).

1. ~~**Turn the CI checks on.**~~ Done (14 Dec): CI downloads the shareware WAD from a public mirror (checked by its SHA-1; no secret needed), builds, and runs tcheck, relistcheck, cyclecheck and the 10 game tests (`tools/gbgame/*test.py` in PyBoy 2.9.0), about 2 minutes.
2. **Game logic: about 27 k a pass, against the 15 k the survey charges.** (`LOOPPROF`'s 37 k includes interrupts and the frame copy's stolen cycles; replaying each routine in the simulator gives 27 k: `Combat` 17.6 k, of which `ThingThink` 9.4 k and `MoveSome` 8.0 k, `UpdatePlayer` 6.6 k, `UpdateDoors` 2.7 k. A third of it was the collision test.) Started: clear boxes let `TryAt` skip `TryMove` for 47 % of calls, 27 k to 22.6 k (`optimization-log.md`). Then half-rate `Face`, a list of the things that think, and relist boxes: `Combat` 15.2 k to 12.8 k, game logic about 20 k. It is the largest lever outside the renderer. First, charge the measured cost in the survey, so its figures match play. Then, in order: run `MoveSome` for fewer monsters each pass (it already moves 2 a pass, `MOVES`) (DOOM thinks at 35 Hz; we render at about 14), skip collision for monsters far from the player and out of sight, and profile `UpdatePlayer` line by line.
3. **Fill the edge bars while turning.** The timewarp scroll (§3.6) shows a black bar at the leading edge, up to the shift built up while a frame is on screen: wide in slow views, exactly where it is most visible. Cheapest first:
   * ~~Extend the edge~~ Done (§3.6): the BG map columns past each screen edge show the edge's own tiles, mirrored with the CGB's horizontal-flip attribute; set up once, free per frame. Smearing the outermost render column instead would need 12 new tiles a side per frame.
   * Approximate from the map: precompute rough vertical information per cell and octant (where the ceiling, wall band and floor fall, and their shades) and paint the bar from it.
   * Over-render speculatively: render a guard band in the direction of the turn. It costs columns, so it slows every turning frame; measure last.
4. ~~**Keep vertex angles while turning.**~~ Done (vertex-keep). `RenderView` keeps the frame stamp, and so every cached θ and log distance, while `hPX` and `hPY` match the last render (`wVPos`, bank 2). Turning in place with doors open: `RenderView` 115.3 k to 108.0 k M-cycles a view (−6.4 %); cold views cost 0.04 % more for the compare.
5. ~~**The console E1M1**~~ Done (14 Dec): the game now uses it (§5.7, *The console E1M1*). From [squashware](https://github.com/fragglet/squashware) (CC0 changes on top of the shareware WAD), measured **10–17 % faster across the distribution, most in the slow tail**.
   * **Build.** `tools/mapcomp/wadswap.py wad/DOOM1.WAD squashware/levels/e1m1.wad MAP01 OUT` writes a DOOM1.WAD whose E1M1 lumps are the console map's, so the rest of the build is unchanged. `choose.py` then picks the cut directions (16 sectors not horizontal). The map compiles to 174 cells and 882 pieces, against 190 and 978. `mkmap.py`'s specials are E1M1's sector and line numbers; for the console map they become movers 19 and 29 (triggers on lines 278 and 178, at the same coordinates), the blinking light 65 and the strobe 8 (it has no glowing sectors). Both the game ROM and `rtest` build.
   * **Pose survey** (the survey's grid on each map, so 8104 poses against 7960; current renderer, round 18):

     | | worst | p1 | p5 | p10 | p25 | median | p75 | p90 |
     |---|---|---|---|---|---|---|---|---|
     | E1M1 (fps) | 3.38 | 4.93 | 5.89 | 6.73 | 8.95 | 14.35 | 24.3 | 34.7 |
     | console E1M1 (fps) | 3.74 | 5.57 | 6.88 | 7.77 | 10.10 | 15.75 | 25.6 | 35.3 |
     | gain | +11 % | +13 % | +17 % | +15 % | +13 % | +10 % | +5 % | +2 % |

     `RenderView` falls from 113.6 k to 101.1 k M-cycles on average (p90 236.6 k → 204.8 k), `DrawThings` from 8.9 k to 5.3 k (fewer items), the rasteriser from 30.4 k to 29.6 k.
   * **Seen from the same poses** the two maps look nearly alike: the console map drops small details such as walkway edges and some steps (top E1M1, bottom the console map; model renders):

     ![E1M1 and the console E1M1 from the same poses](img/squashware-compare.png)
   * **Adopted:** the specials come from the WAD, the tests use the new numbers, the fog budget table is rebuilt, and CI fetches squashware's `levels/e1m1.wad` next to the shareware WAD.
   * **What the console map leaves out** (seen 15 Dec, §5.9 *DOOM beside the GBC*): besides its simpler outlines, it drops the two glowing tech columns in the stair room west of the start (shareware sectors 44 and 45: 64-unit squares with a base 48 units high and a top hanging 40 units, `TEKWALL4`, a glowing light and a `TLITE6_1` ceiling), the start room's sunken carpet (a step 8 units down, shareware sector 39), and a light panel hung from the ceiling (sector 12, ceiling 96 against 224) in the room north of the hall. It also swaps some textures (`TEKWALL1` → `COMPSPAN` on the armour pedestal, `LITE3` → `LITE5`). The columns could come back: patch them into the console map (`wadswap.py`), rebuild its BSP (`cells.py` starts from the WAD's subsectors), and measure. Each is 4 portal pieces with an upper and a lower wall, seen from the stair room and the start room.
5b. **Squash the map further** (measured 15 Dec; render-alike portals adopted). The console map showed that a simpler world buys more than the small renderer cuts did, and players hardly see it. Ideas, each to be measured in the model with `choose.py`'s fitted cost (pieces, vertices, ranges, columns) over the survey grid before building it:
   **Measured** (15 Dec) on the console map with `choose.py`'s fitted cost over its 9784 poses (mean 87.0 k, p90 201.2 k). Each change is tried on the WAD; the cuts stay those of `plan_console.txt` (`choose.py`, re-run on the merged sky sectors, finds no better ones):
   * **Adopted: portals between sectors that render alike.** The outdoor sky sectors 43, 50, 60 and 61 have the same floor, light row and floor material, and a sky-to-sky portal draws no upper wall, so the colours on both sides of the portals between them are the same. `cells.py` now marks such a portal (seg field 2; `render_alike`: plain sectors with the same floor, light row and floor material, and sky on both sides or the same ceiling), and the renderers pass the window through it as through a cut (`mkmap.py` gives it kind 2). Each side keeps its own sector, so its walls keep their own heights. Merging the sectors in the WAD instead gains as much but raises the low sky sectors' walls to 192, which shows on the skyline. 22 pieces on either map; mean −3.0 %, p90 −4.4 %. Not quite the same pixels: the portal's top edge at the lower sky's height hid taller walls beyond it, as DOOM itself does not; 4 % of views differ, by at most 92 pixels (against the raycaster, which keeps the portal, `ref verify` finds 0.0033 % of 2000 views' pixels). Under fog, such a portal's fog wall takes the near sector's heights, as for a cut.
   * No other neighbouring sectors render exactly alike. With a tolerance, the start room's 16-unit ceiling recesses (0-1, 4-5) give −1.2 %; the other near matches (ceilings 72-104 units apart, light rows 6 apart, 8-unit floor steps) gain under 0.5 % or cost more, since the merged sector cuts into worse cells.
   * **Outlines** are already plain: 40 one-sided lines are 24 units or shorter, mostly door frames and pillar lips. Little to simplify.
   * **Steps** are 16 units (no 8-unit ones), so two cannot merge under the 24-unit step limit. Halving every staircase would gain 2 %.
   * **Where heavy views go:** counting each portal range (2685 + 200 a column) by the pair of sectors it joins, the slowest 10 % of views spend 15 k on the courtyard's nukage river (42-43) and 19 k on the hall's nukage pools (17-20, 20-21). Without them (an upper bound, and a gameplay change) the mean falls 6-7 % and p90 7-9 %.
   * **Portals with one side alike.** In heavy views 12 of 24 portal ranges join sectors with the same ceiling (or sky on both sides) or the same floor and shade. There the far cell paints the same colour from the same clip, so the near edge on that side could be skipped with the same pixels: about one `MakeEdge` and part of each column, roughly 1.5-2 % of a heavy view. A renderer change; see item 3.
   The ideas below were the starting list:
   * **Merge sectors that render alike.** Two neighbouring sectors with the same floor, ceiling and flats whose lights fall in the same shade row (`light >> 3`), or close enough, draw identically, so the portal between them costs a range for nothing. Earlier only exact matches were looked for (none in E1M1). A tolerance of one shade row, and on steps of 8 units or less, should find some.
   * **Simplify outlines.** Drop wall jogs, trims and alcoves shallower than a few units (a Douglas–Peucker pass on each sector's outline with an area bound), keeping every walkable path and the things' places. Each jog is 2–3 pieces, a vertex or two and, seen at a slant, a column or two of range setup.
   * **Fewer steps.** Stairs of 8-unit steps cost a portal range per step; pairs of steps can merge into 16-unit ones (still under the 24-unit step limit). Lifts and doors stay as they are.
   * **Merge collinear pieces** that the cutting leaves on one line (same front and back), and snap near-collinear vertices.
   * **Distant detail per cell:** a second, coarser version of far geometry (pillars and steps beyond a distance drawn as their bounding walls), picked by the fog table's levels.
   * **Decoration things:** lamps and columns far from the player could be dropped, or listed in fewer cells.
6. ~~**A change of method for range setup.**~~ Measured and set aside (14 Dec). On 50 poses drawn from the survey's slowest 10 % (358 k M-cycles a view in `RenderView`, the rasteriser and `DrawThings`), `DoPiece` and what it calls cost 226 k a view:
   * **Drawing** (`DrawWall*`, `DrawPortal*`): 82 k.
   * **Range setup** (the line's distance, the per-column log sines, the shade, the edges): 76 k. It costs 1.05 k for a one-column range and 1.5–1.75 k for a wider one.
   * **Visibility** (vertices, the back-face and window tests): 59 k. A view tests 135 pieces: 23 fail the axis test, 6 face away, 33 face forward but fall outside the window (517 cycles each), 22 are implicit splits (748 each) and 51 are drawn.
   * **Narrow ranges.** 14 of the 51 drawn ranges are one column wide, 9 of them because the piece itself is (far, short lines), and 8 more are two wide.

   Neither idea from the list pays. Reusing setup across frames while turning saves only the line's distance, since BA1, BA2 and the edges move with the view; turning frames are not the slow ones either. A one-column range already skips the slope, so a flat fill saves nothing more. With a one-column range at about 1 k of setup against 2 k in all, what is left would come from fewer ranges (simpler far geometry, item 5) rather than a cheaper method.
7. **Cheap in-between frames below 20 fps** (after the look: items 10 and 9). Between full renders, show an approximation of the current pose made from the last full frame. Measured in the model (15 Dec; `optimization-log.md` has no round, nothing was built), walking at 18 units a displayed frame with a full render every other frame:
   * **Redraw the edges, keep the centre** (14 Dec). Rendering only K columns a side still walks far through the edge windows: 40 % of a full `RenderView` for K = 8, 47 % for 12, 54 % for 16, on 80 poses from the survey's slowest 10 %. On those poses an in-between frame would cost about 190 k cycles against 316 k for a full one: only 1.25x the displayed frame rate. The picture undulates, as the centre stays at the old pose while the edges move.
   * **Zoom the last frame** about the horizon by s = z / (z − d) for one depth z (the forward step d), as the timewarp shifts it for turning. Scaling each column's run ends would cost about 20 k (an estimate), so with the rasteriser, the sprites and the game an in-between frame is about 90 k, near 30 % of a slow frame: about 1.5x the displayed frame rate on slow poses (nearly 2x with two in-between frames per render). Pixels that differ from the true render of the new pose, over 100 random views: hold the last frame (today) 9.2 %, zoom 7.7 %, zoom with 8 new edge columns 7.2 % (steps of 36 units: 17.9, 12.9 and 10.9 %).
   * **Which depth.** The best single zoom per frame (chosen against the truth) leaves 6.1 % of the centre's pixels wrong against 9.8 % held; the harmonic mean depth of the centre's pixels, which a full render could sum almost free, gets 6.9 %. Moving every pixel by its own depth (the depth of the range that painted it, far first) does no better than the best single zoom: what remains is disocclusion and rounding.
   * **The catch: the centre oscillates.** A zoom from the whole view's mean depth (mostly near walls) swells the distant centre, where the eye rests, and the next full frame snaps it back, as the turning timewarp's early wrong scale did (§3.6). Pixel counts hardly show it (the centre's 20 columns: 6.7 % wrong with the whole view's depth, 6.4 % with the centre's). Next: a measure of overshoot (does each pixel lie between the two full frames around it?), and a zoom whose factor grows from the centre outwards, so the centre keeps its own depth. Then look again on textured walls.
   * Strafing would be a sideways shift for the same depth. Doorways defeat every approximation: stepping through one changes the view completely.

7a. **Nukage experiment** (after in-between frames; placeholder). Agreed in a side discussion with the user, not recorded here yet: details to be filled in.

8. **DOOM's own music as an option.** DOOM1.WAD holds `D_E1M1` (a 17 KB MUS lump, 96 s: two guitar parts, bass and drums). A build-time converter to the music driver's step format would put the bass or the lower guitar note on channel 3 and the drums on the noise channel, like the current riff, with the lead on pulse 2 yielding to effects. To check: the converted size against WRAMX bank 5 (the VBlank handler cannot switch ROM banks), and how the two guitar parts fold onto one channel. Squashware's shortened `d_e1m1.mus` (8.5 KB) is a fallback if it does not fit. Keep the original riff behind a toggle.
9. ~~**Colour.**~~ Done (15 Dec, §5.9): a hue per flat, wall texture and sprite, 7 palettes, chosen per 8×8 tile from the surface at its centre, things over walls; +5 % frame cost. Later: palettes per area (more than 7 hues across the level, swapped as the player moves), floor shade bands, and the weapon's colours.
10. **Wall textures** (Phase 7). First step done (15 Dec, §5.8): trim lines and panel seams taken from the WAD's textures, stylised, at +34 % frame cost. Second step done (15 Dec, §5.10): floor and ceiling grids, a line every 64 units, so receding floors and ceilings show their perspective; liquids stay plain. They cost +75 % a frame (12.0 → 7.9 fps walking from the start), so in the game B + Start turns them off. Grid cost, first round done (15 Dec): found in every other column, −20 % a frame, 9.6 fps in the game. Next: fewer `GridCol` calls and patches (several windows per call), or let the fog governor drop the grid in slow views. Colours taken from the WAD (15 Dec, §5.9). Next (now): a pattern per flat and some for walls, with decals (§5.11, mocked up in the model). First stage done (15 Dec, §5.11): line sets per flat (64- and 32-unit lines, or plain). Build the crossing method's other extensions next (diagonal and 60° families, segment masks, fills between crossings), as a data-driven table per flat; then decide on per-row stepping for mottle and lights by a prototype's measured cost. Then cheaper line setup (lazy marks, seams from the visible range, skip empty columns in `MarkLines`), and redo the in-between animation on textured walls.

10a. **Grid cost in the slowest scenes: profile, then plan** (added 15 Dec, from a side discussion). The grid and patterns cost most where the frame rate is lowest: round 25's p10 is 4.6 fps against 7.9 before the grid. Profile before cutting:
   * Over the slowest ~300 survey poses, count per frame the windows that reach `GridCol`, the crossings walked, and the family setups (`GFAM`) that emit no runs.
   * Split the grid's cycles between `GridGate`, the `GFAM` setups and the `GLOOP` crossing walk, and set them against the frame (`GridBegin`, `GridLogs`, `GridCursors` and `MarkLines`' runs as well).
   * Then write the plan from what dominates. If the per-window setup does: batch several windows of a column per `GridCol` call, and skip a family whose next line cannot reach the window (its next crossing's row is known before the setup). Otherwise target the crossing walk, or let the fog governor drop the patterns in slow views.
11. **Check on real hardware.** Everything so far is measured in PyBoy. Run the ROM on a real GBC (flash cart), or at least in a cycle-accurate emulator (SameBoy), to confirm HDMA and GDMA timing, the LYC interrupts and the frame pacing.
12. **Timewarp for walking** (experiment, deferred; notes in the earlier list below).
13. **Low priority:** game logic on rails: much of it is predictable (monsters walk along clear-box segments, fireballs fly straight, doors, lifts and lights follow closed forms), so it could be stepped less often and interpolated. At about 20 k of a 313 k pass at p10 it can save at most about 6 % there. Prune or merge cells (§5.7); fair baselines for the optimisation log and the view nudge at narrow corners (`optimization-log.md`).

**Earlier list** (12 Dec 2026), kept for its measurements:


1. ~~**Fog budget before rendering.**~~ Done (§5.3, *The fog budget table*): frames of 8+ VBlanks on the tour fall from 6.2 % to 3.1 %, and fog changes from 1.57 to 1.29 a second. What is left is mostly views where even the closest fog does not help.
2. ~~**Near/far split.**~~ Measured and set aside. The idea: re-render only the near cells every frame, and reuse the far part from an older full render by reprojecting its per-column span lists.
   * **How much is near.** From `fogcost.csv`, the part within 384 units costs a median 58 % (40–95 %) of views over 200 k cycles. So the split can gain at most the fog's own 1.7× there, before the reprojection cost.
   * **Where the slow frames are.** In the views still over budget at 384 units (479 of the 11 363 samples measured at every level), almost all the cost is near. A profile of 32 of them at fog 384 (mean 253 k cycles): range setup 39 % (`DoPiece`, `MakeEdge`, `Exp24`, `LogSin`, `ColLogSin`, `EdgePtr`), column drawing 31 % (`DrawWall*`, `DrawPortal*`), vertices 8 %, things 7 %.
   * **Conclusion.** The split would buy the fog's speed with reprojected far rooms instead of a backdrop: a quality gain, not a speed gain. The span lists carry no depth, so it would need a depth per column, a second set of buffers, and gap filling, and it does nothing for the slow frames left. Dynamic resolution (5) and cheaper range setup (3) address those.
3. **Smaller setup and traversal cuts.** Measured; little is left. Per range, setup costs about 1.9 k cycles, and the ranges in near-bound views are narrow (6.6 columns on average), so setup outweighs drawing. But the setup is spread thin: `Exp24` 9 %, `DoPiece.shaded` 8 %, `MakeEdge` 25 % over many labels, `ColLogSin` 6 %, `LogSin` 9 %, `EdgePtr` 4 %.
   * ~~Caching log|h| of the front floor and ceiling per cell visit.~~ Tried for the front floor (eager in `LoadSector`, and lazy on first use): `RenderView` got 0.1–0.2 % slower on 100 rcheck views (mean 131.6 k → 131.7 k M-cycles, output identical). The front-floor edge is rarely needed twice in one cell visit, so the cache only adds work; the ceiling would fare the same.
   * Reusing a range's setup for the next collinear piece on the same line would cover only 7.5 % of ranges (94 of 1 247 in near-bound views, 152 of 2 185 in random ones).
   * The rasteriser (30 k cycles a frame, 17 % of a median frame) already writes runs with `PUSH`.
   * `GetVertex` and `VertexAngle` cost about 200 cycles per vertex, all table lookups. Round 6 (§5.3) took out about 70 cycles of moves between HRAM and the vertex cache.
   * Since monsters walk up to the player, sprites at 64–128 units are common. One zombie at 96 units costs 19 k cycles in `DrawThings` (`RenderView` 72 k): 99 runs at about 157 cycles each, of which about 100 are `ThRun`'s per-run setup (row lookups, clipping, the row writer's entry address) and the rest 10 cycles a row. Cutting that setup would save perhaps 5 % of a frame with monsters close.
   * First cuts done: the `Mul6` table holds −6n so the writer's entry is an add, the run counter lives in D (clipping reads `rows[j1]` through HL), and the slot page sits in HRAM. That saves about 11 cycles a run: 19.1 k → 18.0 k at 96 units, 28.9 k → 27.2 k at 64 (−6 %), `DrawThings` −5.5 % on the `cyclecheck` views, bit-exact. Keeping the shade masks in B and C for a whole column needs more free registers; a per-colour entry table (about 16 cycles a run) needs 1 KiB that `SPRBANK` lacks. Round 6 (§5.3) stores a run's bytes as the slot-page offsets `ThRun` uses: 7 cycles a run, `DrawThings` −3.4 %.
   * ~~The one clear spike is `DrawThings` with a sprite close up: 140 of 7 952 poses spend over 60 k cycles on things, up to 164 k.~~ Done (§5.4, *Close up*): columns of a strip byte with the same texel column and window are drawn in one pass, and a run below the window ends the column. A zombie at 24–32 units costs 44–50 % less, the 12 worst poses 33 % less (126.6 k → 84.2 k mean), `DrawThings` −7.4 % on the `cyclecheck` views. Not done: sharing a run list across the strip boundary (the bytes differ, only the setup would be saved).
4. **Timewarp for walking (experiment).** Deferred.
   * Vertical zoom about the horizon would change `SCY` at the scanlines where the source row steps (LYC interrupts). But the rasteriser runs with interrupts off while `SP` writes a strip, about 1.5 k cycles, which is 6–7 scanlines in double speed. So the `SCY` writes would land up to 7 lines late, and moving the zoom would make them jitter. The rasteriser would have to give way between strips first.
   * Horizontal zoom by rewriting the BG map, so that tile columns repeat or drop out, moves in 8-pixel steps. At the zoom of one VBlank of walking (a few %), that would be a visible jump of one tile column.
   * One zoom is right for only one depth, so the pop when the true frame arrives stays, only smaller.
5. ~~**Dynamic resolution.**~~ Done (§3.8): 40 columns as the governor's top level. The whole frame is 15–16 % cheaper. On the tour, frames of 8+ VBlanks fall from 3.1 % to 1.2 %. Interlaced columns and distance LOD were not tried.
6. **Game:** (the weapon, shooting, monsters that wake, shoot back, walk, block and open doors, healing, nukage, the secrets count, sound effects, music, the moving floors, the imps, ammunition, armour, the shotgun, attack frames, dropped items, the imp's fireball and claw (which now hits monsters too), infighting, drops listed across portals, exploding barrels, light effects and the fist are done, §5.4) ~~CGB hues~~ (done, §5.9); procedural wall textures; ~~a cycle-count regression check in CI~~ (done: `.github/workflows/check.yml` runs `tools/ci.sh`, which builds everything from the WAD on a fresh clone and runs `tcheck` in four modes, `relistcheck` and `cyclecheck` in both modes, about a minute; the WAD is never committed, so the job fetches it from the URL in the repository secret `DOOM1_WAD_URL` and checks its SHA-1, and without the secret it only says so).
   * **E1M1's other specials.** ~~Two moving floors~~ Done (§5.4, *Moving floors*): the W1 fast floor (line 308) lowers the imp closet, sector 59, to −40, and the WR lift (line 195) moves sector 70 between 104 and −48, so sector 58 and the ledge (sector 62) can be reached. ~~Light effects~~ Done (§5.4, *Light effects*): a per-sector dim in RAM, +0.1 % cycles. The secrets counter is done (§5.4); with the lift, all 3 can be found.
   * **Next, in order** (12 Dec 2026): ~~fireballs that hit monsters~~, ~~infighting~~ (done, §5.4); ~~the fist~~ (done, §5.4: its tiles are streamed in on a switch); ~~drops listed across portals~~ (done, §5.4); ~~then speed work with a survey~~ (rounds 6–18 done, §5.3, §5.5); next, more speed rounds, and the CGB hues once chosen.
7. ~~**`tcheck.py` with `GBMOVE=1` on random views.**~~ Fixed (§5.4, *Straddling a portal*): a mover met first in a chain was also clipped by the windows of the cells that still list it where it was placed.
8. **Prune or merge cells.** Cells are cut from sector outlines (§5.7). What is left is real geometry, so pruning would have to drop cells that are actually seen. Low priority.
9. **Low priority:** fair baselines for the optimisation log, and the view nudge at narrow corners (both in `optimization-log.md`).

**History:**
1. ~~Obtain `DOOM1.WAD`.~~ Done. Place it at `wad/DOOM1.WAD` (git-ignored).
2. ~~Map compiler and real statistics.~~ Done, see §5.1.
3. ~~Phase 3 microbenchmarks.~~ Done, see §5.2.
4. ~~SM83 traversal and range setup; render E1M1 live.~~ Done, see §5.3.
5. ~~Input, HUD in the window layer, timewarp turning.~~ Done, see §5.3.
6. **Heavy tail.** p90 views are 3.4× the median: the courtyard views walk many cells that add few columns.
   * ~~Fog culling (§3.7).~~ Done, with a governor: p10 rises from 4.8 to 6.1 fps.
   * Two things were measured and set aside:
     * Per-viewer-cell back-face sets would skip only about 14 pieces per view, about 2 %. Most back-facing pieces are axis-aligned, and those are already culled by one compare.
     * Merging portals between sectors that look the same: there are none in E1M1.
   * What is left is dynamic resolution, at 40 columns (§3.8). By the fitted cost model (cycles ≈ 544·cells + 158·pieces + 250·front-facing + 496·vertices + 1.6–1.9 k·ranges + about 200·columns, R² = 0.999), it would save about 15 % on a median view.
7. ~~Doors and the exit.~~ Done, see §5.3.
8. ~~Things: sprites clipped by cell windows, pickups.~~ Done, see §5.4. Next steps:
   * Monsters that wake, walk and shoot, with a RAM thing table that moves things between cells' lists.
   * ~~A weapon on OAM sprites.~~ Done, see §5.4.
