# DOOM on the Game Boy Color — Renderer Research & Plan

Status: research / design proposal (no GBC code yet).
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
once per frame (vertex cache with a frame stamp), so neighbouring walls cannot crack apart.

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

### ★ 3.7 Fog culling (DOOM's light diminishing, weaponised)
With 4–7 shades, distant walls are black anyway. Stop portal recursion beyond the distance where
everything quantises to black. That caps the worst case in large open areas and looks like DOOM.

### ★ 3.8 Dynamic resolution
If the previous frame was slow, drop from 80 to 40 effective columns (4-px columns). Column and
raster cost halve; geometry cost does not change. It is a cheap safety valve for heavy scenes.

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

## 5. Performance estimate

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

---

## 6. Plan

| Phase | Deliverable | Exit criterion |
|---|---|---|
| 0 | This document | Agreed direction |
| 1 | **Map compiler** (Python): WAD → E1M1 → convex cells, portals, PVS, colours, ROM blobs | Cells/portals verified visually (SVG dump) |
| 2 | **PC reference renderer** (C) using the *exact* GBC algorithms & number formats, with an op-cost counter | Pixel-correct PNGs at 160×96; cycle estimates over thousands of sampled viewpoints (avg / p95 / max) |
| 3 | **GBC skeleton** (RGBDS): double-buffered tile framebuffer, HDMA, HUD window, input, timewarp; microbenchmarks of log lookup, column step and strip raster | Runs in a browser emulator (binjgb / SameBoy-web); measured cycles match the model |
| 4 | Port the renderer to SM83 asm; profile in an emulator with cycle counters | Walk around E1M1 at the target frame rate |
| 5 | Movement, collision, doors and lifts (16-bit sim at reduced tic rate) | Can complete E1M1 without monsters |
| 6 | Things: items and monsters (prescaled silhouettes), weapon sprites, simple AI, sound effects | Playable E1M1 |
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

### Immediate next steps
1. Obtain `DOOM1.WAD` (shareware). This container's network policy blocks the usual download hosts, so
   either allow one of them or add the WAD to the repo or a release asset.
2. Build the map compiler and dump E1M1's real statistics, replacing the guesses in §5.
3. Build the PC reference renderer with the cost counter, then lock in the resolution and fps targets.
