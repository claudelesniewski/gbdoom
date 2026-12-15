# Optimisation log

This log lists every significant optimisation of the GBC renderer, one bullet each, and how it changed the distribution of frame rates over E1M1. The design and the measurements in depth are in `gbc-renderer-research.md` (§5.5 is the pose survey).

## How the distribution is measured

The pose survey (`tools/gbmodel/posesurvey.py`) renders every point of a 64-unit grid over E1M1 where the player can stand, at 8 facings: 7952 poses on the ROM, in the cycle-counting simulator.
Up to round 3 it also took about 1016 poses inside walls or within the player's radius of one (8944–8968 in all). Those often see almost nothing and flatter the fps, so from round 4 they are left out. Round 3s is round 3 on the standable poses only, the like-for-like base for round 4.
Each pose is `RenderView`, `RasterFrame` and `DrawThings`, with doors open, things in place and no fog. fps is 2²¹ / (those cycles + 15 k for the game), capped at the 19.9 fps of the 3-VBlank copy.
`tools/gbmodel/fpscdf.py` keeps each round's fps at every percentile in `data/fps-cdf.csv` and draws the CDFs below.

![CDF of fps over the survey poses, one line per round](img/gbc-fps-cdf.png)

A curve further right is better: fewer poses fall below each frame rate. The jump at 19.9 fps is the share of poses that hit the cap (about a third).

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| First SM83 renderer (4116b82)* | 3.0 | 4.1 | 4.9 | 7.4 | 13.8 | 63% | 47% |
| Per-piece cuts (66e7102)* | 3.2 | 4.3 | 5.1 | 7.6 | 14.0 | 64% | 47% |
| 0. First survey (depth-first traversal) | 3.0 | 4.0 | 4.7 | 6.9 | 13.0 | 60% | 44% |
| Extent cache (afa0e2f) | 3.2 | 4.3 | 5.0 | 7.2 | 13.1 | 61% | 45% |
| 1. Queued traversal | 4.1 | 5.1 | 5.9 | 8.0 | 13.6 | 64% | 46% |
| 2. Visible-arc cell walk | 4.3 | 5.3 | 6.2 | 8.3 | 13.9 | 65% | 47% |
| 3. Outline cells (map compiler) | 4.4 | 5.3 | 6.1 | 8.4 | 14.2 | 66% | 48% |
| 3s. Outline cells, standable poses only | 4.4 | 5.3 | 6.0 | 8.2 | 13.3 | 64% | 45% |
| 4. Narrow-range setup | 4.5 | 5.5 | 6.2 | 8.3 | 13.4 | 65% | 45% |

\* Before sprites and doors (features, see below), so these renderers did less work per frame than later ones. Their `DrawThings` cycles are borrowed from round 0. The about 7 % they appear to gain over round 0 is the cost of those features, not a regression.

\* Before sprites and doors (features, see below), so these renderers did less work per frame than later ones. Their `DrawThings` cycles are borrowed from round 0. The about 7 % they appear to gain over round 0 is the cost of those features, not a regression.

To add a round, after the survey of `CLAUDE.md`:

```
python3 tools/gbmodel/fpscdf.py add "N. Short name" build/poses.csv
python3 tools/gbmodel/fpscdf.py plot
```

Then paste the printed table here and add a bullet below.

## Rounds and feature additions

The log is a timeline. **Optimisation** entries should move the CDF right. **Feature** entries add work, and so move it left; they are marked so that a later round is not mistaken for a regression, nor an older renderer for a faster one.
For example, the first SM83 renderer (4116b82) and the per-piece cuts (66e7102) look about 7 % faster than round 0 on the same poses. That is only because they predate sprites, doors and fog, which cost 9–14 k cycles a frame.

| Commit | Kind | Change |
|---|---|---|
| 4116b82 | baseline | First SM83 renderer: depth-first portal traversal, span lists, raster |
| 39b37a3, 66e7102 | optimisation | Per-piece cuts: axis-aligned early cull, shared-vertex reuse, record copy only for windowed pieces. `DoPiece` −5 % |
| 2e481fe | optimisation (fog only) | Fog culling with a frame-time governor. Random-view p10 4.8 → 6.1 fps with the governor. The survey runs without fog |
| 99aaab4 | **feature** | Doors: door ceilings read from RAM, closed doors drawn as walls |
| c323b8d, 57e9a48 | **feature** | Things: sprites projected during traversal (`ThingsBegin`/`ThingsInCell`, about 8–9 % of `RenderView`) and drawn over the frame (`DrawThings`). Monster rotations |
| 9c90d27 | survey | **Round 0**, the first pose survey |
| afa0e2f | optimisation | Per-frame piece extent cache for cell revisits: p1 3.0 → 3.2, p10 4.7 → 5.0 fps. Superseded by queued traversal |
| 020d15d | optimisation | **Round 1**, queued traversal |
| 5e792b4 | feature (game loop) | Latency prediction for walking. Not in the survey |
| 3faadce | optimisation (fog only) | Segment fog test, also at internal portals. Not in the survey |
| 9217456 | optimisation | **Round 2**, visible-arc cell walk |
| 83050d9 | game loop | Fog governor hysteresis; at rest the fog steps out to off and the loop stops re-rendering. Not in the survey (fog off) |
| 524eb7e | game loop | Smooth walking: coast on release, real-time speed in heavy views, prediction from the tick time. Not in the survey |
| 43ebb98 | optimisation | **Round 3**, cells cut from sector outlines, cut direction chosen per sector. 24 grid points that fell in BSP gaps now count (8968 poses) |
| 7871512 | optimisation | **Round 4**, narrow-range setup. The survey now takes only standable poses (7952) |
| ace0425, a670abe | game loop | Turning timewarp: the scroll scale is right for the centre of the view (124 BAM per px, was 102.4). Not in the survey |
| c03663f | game loop (fog only) | Fog budget table per (cell, octant), read before each render. On `tour.py`, frames of 8+ VBlanks 6.2 % → 3.1 %. Not in the survey (fog off) |
| cbe6822 | optimisation (governor only) | Dynamic resolution: 40 columns as the governor's top level, bit-exact. Whole frame −15 to −16 %; on `tour.py`, frames of 8+ VBlanks 3.1 % → 1.2 %. The survey runs at 80 columns |
| 3e703b4 | **feature** | The pistol on OAM sprites: bob, fire, muzzle flash (§5.4). About 400 M-cycles a VBlank in the VBlank handler while walking (1.2 %). Renderer unchanged, not in the survey |
| e8d3917 | **feature** | Shooting: hitscan from the last render's visible things, damage, pain and death frames (§5.4). Two sprites per monster type added; renderer unchanged |
| 0ffcdbf | **feature** | Monsters wake, face the player and shoot; health on the HUD, red flash, restart at 0 % (§5.4). `ThingThink` about 510 cycles per awake monster per frame |
| (this PR) | **feature** | Monsters walk toward the player: movers leave the ROM cell lists for per-cell chains in RAM (bit-exact in the model), two steps a frame with `TryMove`, about 5.2 k cycles (§5.4). Tour 3.92 → 4.18 VBlanks a frame, as the monsters now stay in view. Live monsters are solid (`Solid` after `TryMove`) |
| (this PR) | **feature** | Sound effects: pistol, monster shots, pain, death, the player hurt, pickups, doors (§5.4). A few register writes per event |
| (this PR) | **feature** | A monster blocked on both axes sidesteps left or right at random, so it works round wall corners (§5.4) |
| (this PR) | **feature** | A firing monster is drawn full bright for 8 ticks and stands still (§5.4) |
| (this PR) | **feature** | Health bonuses, stimpacks and medikits heal (§5.4) |
| (this PR) | tooling | `cyclecheck.py`: a 5-second local cycle-count regression check of 50 fixed views against a stored baseline (§5.4) |
| (this PR) | **feature** | Monsters open doors (not the secret one) and make a sound when they wake (§5.4) |
| (this PR) | **feature** | Nukage takes 5 health a second (DOOM's special 7), with the red flash and hurt sound (§5.4) |
| (this PR) | **feature** | Secrets count: entering a secret sector (special 9) counts once; "SECRET n/3" on the level-end screen (§5.4). No ROM0 bytes |
| (this PR) | **feature** | Music: an original 16-bar E-minor riff on channel 3 with drums on channel 4 that pause during noise effects; driver in WRAMX bank 5, 6 bytes of ROM0, 90 M-cycles a VBlank on average (§5.4). B + Select toggles it |
| (this PR) | `DrawThings` run setup | Negated `Mul6` table, run counter in D, slot page in HRAM: about 11 cycles less per run, `DrawThings` −5.5 % and the total −0.4 % on the `cyclecheck` views (bit-exact). Too small to show in the survey, not rerun |
| (this PR) | `DrawThings` close up | A magnified sprite draws the columns of a strip byte that share a texel column and clip window in one pass (`MergeCols`), and a run below the window ends the column: a zombie at 24–32 units −44 to −50 %, the 12 worst-things poses 126.6 k → 84.2 k mean, `DrawThings` −7.4 % and the total −0.5 % on the `cyclecheck` views (bit-exact). Survey not rerun |
| (this PR) | **feature** | Moving floors: E1M1's closet (line 308, W1) and lift (line 195, WR). The renderer reads their floors from RAM, the lines next to them are passable only at some heights, and the walk-over lines start them. `cyclecheck` +0.05 %, ROM0 260 bytes smaller (door code moved to the assets bank) |
| (this PR) | **feature** | A monster straddling a portal is listed in the chains of the cells it reaches (`Relist`, up to 3 more), so it is clipped by the union of their windows as a fixed thing is, not cut off at a doorway (§5.4). About 1.5 k M-cycles a step; bit-exact; ROM0 about 120 bytes smaller (`Pickups` moved to the sprite bank) |
| (this PR) | **feature** | Imps: E1M1's four imps, with a fireball of 3–24 points; the closet's imps go down with its floor (§5.4). A second sprite bank (bank 53, a `MIRROR` of bank 51 but for its runs) and 64 sprite slots make room. `cyclecheck` fixed views +0.44 % (imps now in view), baselines saved again |
| (this PR) | **feature** | Ammunition and armour: 50 bullets to start, clips and boxes, green and blue armour and bonuses, armour taking 1/3 or 1/2 of each hit (also from nukage), pickups left lying when they would do nothing (§5.4). New HUD layout. Fixes pickups, broken by the second sprite bank. Renderer unchanged |
| (this PR) | **feature** | The shotgun: picked up with 8 shells, 7 pellets a shot with DOOM's spread, Select to swap weapons (lowered and raised), shells and boxes. Weapon frames and state tables moved to WRAMX bank 6; the frames fill all 256 object tiles. Renderer unchanged; the tour moves 2–3 % with boot timing alone |
| (this PR) | **feature** | Attack frames: zombiemen, shotgun guys and imps show their front firing frame (`POSSF1`, `SPOSF1`, `TROOG1`) while they fire; 1.1 KB in the second sprite bank. Bit-exact; `cyclecheck` unchanged |
| (this PR) | **feature** | Dropped items: zombiemen drop clips (5 bullets) and shotgun guys their shotguns (4 shells) in 13 spare thing slots, linked into the cells' mover chains and drawn and picked up from there. `cyclecheck` +0.12 % (`ThingsBegin` loops over 128 slots), baselines saved again; bit-exact |
| (this PR) | **feature** | The imp's fireball and claw: a claw at melee range; otherwise a fireball in one of 3 spare thing slots that flies 11 units a tick (`TryAt` per 22-unit step), aims at the player's height, can be dodged and bursts on walls or on him (`BAL1` A–E). Walk-over lines now test the halfway point between two frames' positions. Renderer unchanged, `cyclecheck` +0.00 %; bit-exact |
| (this PR) | fix (`ThingsInCell`) | A mover already projected from a chain is no longer clipped by the windows of the cells that list it where it was placed (`P_MOV`), as in the model: `tcheck.py` `GBMOVE=1` random views 1 → 0 differing. `cyclecheck` +0.08 %, baselines saved again |
| (this PR) | **feature** | Exploding barrels: 20 health, solid, no waking or pain; killed, `BEXP` A–E full bright, and at D 128 − distance to the player and every live thing within 128 units, so barrels chain. Renderer unchanged, `cyclecheck` +0.00 % |
| (this PR) | **feature** | Light effects: sector 40 blinks, 44 and 45 glow, 72 strobes (DOOM's specials 1, 8, 12). A light slot per sector dims its pieces' light rows and swaps its ceiling and floor shades from RAM; the game steps the slots per tick. Bit-exact with random lights, `cyclecheck` +0.10 % / +0.11 % (40 columns) |
| (this PR) | fix (fireballs) | A fireball is a mover from its first throw, so `Relist` lists it in the cells it reaches and it is no longer cut off at portals; `ThingsBegin` skips a spent one. `cyclecheck` +0.00 % |
| (this PR) | **feature** | Fireballs hit monsters and barrels in their way, for (rand % 8 + 1) × 3, passing through their thrower and sparing other imps (DOOM's rules); no infighting. Renderer unchanged |
| (this PR) | **feature** | Infighting: a monster hurt by another kind's fireball, or by another monster's bullets or claw, turns on it (`wTgt`, `Provoke`); while it thinks, its target stands in for the player (`TgtOn` swaps the target's x, y into `hPX`, `hPY`; `PlayerHurt` hurts the target), and it goes back to the player when the target dies. `Attack` and `PlayerHurt` moved to the asset bank, freeing ROM0. Renderer unchanged |
| (this PR) | fix (drops) | A dropped item is listed in the chains of the cells its sprite reaches (`DropRelist`, chain nodes $E0 + d + 10k), so it is no longer cut off by a portal it lies next to. `tcheck` 0 differing views with drops (`GBDROP=1`), `cyclecheck` +0.00 % |
| (this PR) | tooling | CI: `tools/ci.sh` builds from the WAD on a fresh clone and runs `tcheck` (4 modes), `relistcheck` and `cyclecheck`; `.github/workflows/check.yml` runs it on every push when the `DOOM1_WAD_URL` secret is set. `gen.py` now creates `build/tables`, which a fresh clone lacked |
| (this PR) | **feature** | The fist: `PUNG` A–D, 54 objects streamed by GDMA into the first 108 tiles of VRAM bank 1 over the shotgun's (and back) during a switch, from a WRAMX staging copy. Select cycles pistol, shotgun, fist; the fist comes up when ammunition runs out; a punch reaches 64 units for (rand % 10 + 1) × 2. The weapon's step moved to WRAMX bank 6 with its own stack (ROM0: 12 → 526 bytes free). Renderer unchanged, `cyclecheck` +0.00 % |

**0. First survey** (9c90d27). The baseline: depth-first portal traversal, as in PR #5. Heavy views walk the same cells many times: 94 cell visits for 32 distinct cells.

**1. Queued traversal** (020d15d). Portals queue their window for the cell behind them. `RenderView` walks the windows nearest entry portal first, and merges a window into the cell's last queued window when they touch.
On the heaviest poses, a frame makes 44 cell visits instead of 94, and `RenderView` falls from about 600 k to 400 k cycles.
The CDF moves right below about 15 fps: p1 3.0 → 4.1 fps, p10 4.7 → 5.9 fps, median 13.0 → 13.6 fps. The worst pose rises from 1.7 to 2.8 fps.

**2. Visible-arc cell walk** (9217456). A queued window carries its entry piece. The cell's chain is walked from the piece after it, and the walk stops at the first front-facing piece that reaches the window's right edge. The 21 cells that integer rounding left non-convex are walked whole.
On the heaviest poses, 184 pieces are tested instead of 297, and `RenderView` falls by 6.4 %.
p1 4.1 → 4.3 fps, p10 5.9 → 6.2, median 13.6 → 13.9. The worst pose rises from 2.8 to 3.0 fps.

**3. Outline cells** (map compiler, `tools/mapcomp/repart.py`, `choose.py`). Each sector is cut into convex cells straight from its outline: one cut from every reflex vertex, all in the direction (vertical, horizontal, a diagonal, or both axes) that the queued model finds cheapest for that sector.
This gives 190 cells instead of 199, 978 pieces instead of 1141, and no void walls, tiny pieces or cells left non-convex by rounding. So the visible-arc walk now applies to every cell.
The poses that were heaviest with BSP cells get about 10 % cheaper, but others of similar cost take their place: median 13.9 → 14.2 fps, p1 4.3 → 4.4, p10 6.2 → 6.1. What stays heavy is mostly real geometry: pillars, steps and doorways between sectors.

**4. Narrow-range setup** (`render.asm`). Range setup cost about 2,000 cycles a range whatever its width, and a third of the ranges in heavy views are one column wide.
A one-column range now computes only each edge's start: no last-column angle, no `LogCos`, no steps, and its wall shade reuses the first column's log sine. Ranges up to 6 columns always take the 16.8 column loop, since qualifying for the 8.8 one costs more than it saves there.
A one-column range costs 1,205 cycles instead of 2,012, and `RenderView` falls by 4.7 % on the 30 heaviest poses (2.3 % on random ones). On standable poses (against round 3s): p1 4.4 → 4.5 fps, p5 5.3 → 5.5, p10 6.0 → 6.2, median 13.3 → 13.4. The worst pose rises from 3.0 to 3.1 fps.

**5. Sprite drawing** (`things.asm`). Two `DrawThings` changes: the run setup (negated `Mul6`, run counter in D, slot page in HRAM) and one pass for the columns of a magnified sprite that share a texel column and clip window (`MergeCols`), with a run below the window ending the column. Bit-exact. On the standable poses against round 4 the CDF is flat (median 13.4, p10 6.2, p1 4.5 fps; p5 5.5 → 5.4, within the cost of the monster sprites added since), because things are a small share of most poses. Against an earlier survey of the same poses, taken before both changes, `DrawThings` falls from 10.3 k to 8.9 k M-cycles on average (−13 %) and from 164 k to 110 k at worst (−33 %).

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 4. Narrow-range setup | 4.5 | 5.5 | 6.2 | 8.3 | 13.4 | 65% | 45% |
| 5. Sprite drawing (run setup, close up) | 4.5 | 5.4 | 6.2 | 8.3 | 13.4 | 64% | 45% |

**6. Fewer round trips** (`vertex.asm`, `render.asm`, `column.asm`, `things.asm`). Bit-exact cuts to moves between registers, HRAM and WRAM: vertices returned in registers, the ceiling span emitted early and yf kept in B in the column loops, `MakeEdge` without `EdgePtr`, `DoPiece` without `wPrevV`, `ProjectThing`'s clamp test and row writers, sprite runs as slot-page offsets, and the once-a-frame routines moved out of ROM0 (§5.3). `cyclecheck` total 9.11 M → 8.69 M M-cycles (−4.7 %; −4.8 % in 40 columns). On the standable poses against round 5: p1 4.5 → 4.7 fps, p5 5.4 → 5.6, p10 6.2 → 6.4, median 13.4 → 13.9, ≥ 15 fps 45 % → 47 %. The worst pose rises from 3.1 to 3.2 fps.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 5. Sprite drawing (run setup, close up) | 4.5 | 5.4 | 6.2 | 8.3 | 13.4 | 64% | 45% |
| 6. Fewer round trips | 4.7 | 5.6 | 6.4 | 8.6 | 13.9 | 66% | 47% |

**7. Vertex and exponent calls** (`vertex.asm`, `render.asm`, `things.asm`). `VertexAngleD` returns in registers only, its `LDIST` and `ATAN` lookups share one bank-half computation, and `Exp24` is inlined in `MakeEdge` and `ProjectThing`'s x offset, its common path jumping past the caller's range test (§5.3). Bit-exact. `cyclecheck` total 8.69 M → 8.59 M M-cycles (−1.1 %; −1.3 % in 40 columns). On the standable poses against round 6: p1 4.7 → 4.8 fps, p5 5.6 → 5.7, p10 6.4 → 6.5, median 13.9 → 14.0, ≥ 10 fps 66 % → 67 %. The worst pose stays at 3.2 fps.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 6. Fewer round trips | 4.7 | 5.6 | 6.4 | 8.6 | 13.9 | 66% | 47% |
| 7. Vertex and exponent calls | 4.8 | 5.7 | 6.5 | 8.7 | 14.0 | 67% | 47% |

**8. Screen columns from a table** (`gen.py`, `render.asm`). A piece end's screen column comes from a one-byte table, one for each column mode (ROM banks 54 and 55), read in place by the `SCREENCOL` macro in `DoPiece`. It replaces the `ScreenCol` call, its two-bank `TAN88` lookup and the rounding (§5.3). Bit-exact. `cyclecheck` total 8.59 M → 8.50 M M-cycles (−1.0 %; −1.2 % in 40 columns). On the standable poses against round 7: p5 5.7 → 5.8 fps, p10 6.5 → 6.6, median 14.0 → 14.1, ≥ 10 fps 67 % → 68 %, and the worst pose 3.2 → 3.3; p1 stays at 4.8.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 7. Vertex and exponent calls | 4.8 | 5.7 | 6.5 | 8.7 | 14.0 | 67% | 47% |
| 8. Screen columns from a table | 4.8 | 5.8 | 6.6 | 8.8 | 14.1 | 68% | 47% |

**9. Small vertex cuts** (`vertex.asm`, `render.asm`). `VertexAngleD` takes both logs with `LOOKUP16` when |dx| and |dy| are below `$4000`, and `DoPiece` keeps vertex b in registers on its way to `GetVertex` (§5.3). Bit-exact. `cyclecheck` total 8.50 M → 8.48 M M-cycles (−0.26 %; −0.30 % in 40 columns), −0.35 % on the 40 heaviest poses. On the standable poses against round 8 only the median moves, 14.1 → 14.2 fps.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 8. Screen columns from a table | 4.8 | 5.8 | 6.6 | 8.8 | 14.1 | 68% | 47% |
| 9. Small vertex cuts | 4.8 | 5.8 | 6.6 | 8.8 | 14.2 | 68% | 47% |

**10. Sprite column cuts** (`things.asm`, #88 and #89). `ThCol` reads the column mask with H still on `StripOff`'s page, `ThNextCol` re-enters it with A and HL loaded, and the mirror flag became a per-sprite mask and offset. The same pixels (rcheck, tcheck: 0 views differ). Over the survey's 7960 poses `DrawThings` falls from 9,082 to 8,928 M-cycles on average (−1.7 %), p99 56.3 k to 55.3 k, worst 107.0 k to 105.3 k. Things are a small share of most poses, so the CDF stays within 0.05 fps.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 9. Small vertex cuts | 4.8 | 5.8 | 6.6 | 8.8 | 14.2 | 68% | 47% |
| 10. Sprite column cuts | 4.8 | 5.8 | 6.6 | 8.8 | 14.2 | 68% | 47% |

**11. Projection row loop** (`things.asm`, #90). `ProjectThing`'s rows (Y >> 8 while Y has not carried) are written 4 a pass with K2 in BC and `add hl, bc`, and the end tested on E after every 4 (20 to about 9 M-cycles a row). The same pixels. Over the survey's poses `RenderView` falls from 115.8 k to 115.3 k M-cycles on average (−0.5 %), the worst pose 536 k to 534 k.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 10. Sprite column cuts | 4.8 | 5.8 | 6.6 | 8.8 | 14.2 | 68% | 47% |
| 11. Projection row loop | 4.9 | 5.8 | 6.7 | 8.8 | 14.2 | 68% | 48% |

**12. Edge start in one pass** (`render.asm`, #91). `EDGE_START` subtracts v from the edge's base, or adds it, as one 24-bit operation instead of negating v first, and forms the base's low byte without a branch. The same pixels. Over the survey's poses `RenderView` falls from 115.3 k to 114.9 k M-cycles on average (−0.4 %), the worst pose 534 k to 532 k.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 11. Projection row loop | 4.9 | 5.8 | 6.7 | 8.8 | 14.2 | 68% | 48% |
| 12. Edge start in one pass | 4.9 | 5.8 | 6.7 | 8.9 | 14.2 | 68% | 48% |

**13. Saturating add and edge step** (`render.asm`, #92). `SATADD` tests D's sign before `add hl, de` (which keeps Z) instead of copying D to A, and `MakeEdge`'s step tests its sign with `add a` and negates its top byte with `sbc a; sub c`. The same pixels. Over the survey's poses `RenderView` falls from 114.9 k to 114.6 k M-cycles on average (−0.2 %), the worst pose 532 k to 531 k.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 12. Edge start in one pass | 4.9 | 5.8 | 6.7 | 8.9 | 14.2 | 68% | 48% |
| 13. Saturating add and edge step | 4.9 | 5.8 | 6.7 | 8.9 | 14.3 | 68% | 48% |

**14. Vertex stores through HL** (`render.asm`, #93). `DoPiece` stores each vertex's theta and log distance through HL and reads wTA for the back-face test on the same page. The same pixels. Over the survey's poses `RenderView` falls from 114.6 k to 114.2 k M-cycles on average (−0.3 %), the worst pose 531 k to 528 k.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 13. Saturating add and edge step | 4.9 | 5.8 | 6.7 | 8.9 | 14.3 | 68% | 48% |
| 14. Vertex stores through HL | 4.9 | 5.9 | 6.7 | 8.9 | 14.3 | 69% | 48% |

**15. Range stores through HL** (`render.asm`, #94). `DoPiece` stores wLogc, wK0b and wGam through HL and reads hViewAngle with `ldh`. The same pixels. Over the survey's poses `RenderView` falls from 114.2 k to 114.0 k M-cycles on average (−0.15 %), the worst pose 528 k to 527 k.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 14. Vertex stores through HL | 4.9 | 5.9 | 6.7 | 8.9 | 14.3 | 69% | 48% |
| 15. Range stores through HL | 4.9 | 5.9 | 6.7 | 8.9 | 14.3 | 69% | 48% |

**16. ColLogSin falls into LogSin** (`render.asm`, #95). `ColLogSin` sits just above `LogSin` and falls into it instead of `jp LogSin`; `LogCos` jumps there with `jr`. The same pixels. Over the survey's poses `RenderView` falls from 114.0 k to 113.9 k M-cycles on average (−0.1 %), the worst pose 527.2 k to 526.6 k.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 15. Range stores through HL | 4.9 | 5.9 | 6.7 | 8.9 | 14.3 | 69% | 48% |
| 16. ColLogSin falls into LogSin | 4.9 | 5.9 | 6.7 | 8.9 | 14.3 | 69% | 48% |

**17. Octant from a table** (`vertex.asm`, #96). The swap, dx < 0 and dy < 0 each negate `VertexAngleD`'s octant angle and add a constant, so its three tests become one: DE = K ± DE, with K from the 20-byte `OctK` by an octant code (OCT0 + 5 + 3 + 1, odd for minus). The same pixels. Over the survey's poses `RenderView` falls from 113.9 k to 113.7 k M-cycles on average (−0.2 %), the worst pose 526.6 k to 524.5 k. `lifttest.py`'s teleport now forgets the walk-over lines' sides (wTrSide, wTrOld): with the faster frame, a teleport from sector 57 to 73 had counted as walking over line 308.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 16. ColLogSin falls into LogSin | 4.9 | 5.9 | 6.7 | 8.9 | 14.3 | 69% | 48% |
| 17. Octant from a table | 4.9 | 5.9 | 6.7 | 8.9 | 14.3 | 69% | 48% |

**18. Vertex clamp and exit** (`vertex.asm`, #97). `VertexAngleD` tests the index's sign with `add a` instead of `bit 7, h`, and its degenerate exit sits just above it (`VertexDegen`), in `jr` reach: 2 M-cycles a call. The same pixels. Over the survey's poses `RenderView` falls from 113.66 k to 113.59 k M-cycles on average (−0.06 %), the worst pose 524.5 k to 524.1 k.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 17. Octant from a table | 4.9 | 5.9 | 6.7 | 8.9 | 14.3 | 69% | 48% |
| 18. Vertex clamp and exit | 4.9 | 5.9 | 6.7 | 8.9 | 14.3 | 69% | 48% |

**19. Console E1M1** (this PR). The game now uses the E1M1 of the squashware console set (`tools/mapcomp/map.sh`, §5.7 of the research doc): 174 cells and 882 pieces against 190 and 978, with the round 18 renderer. `map.sh shareware` still builds the original map, and that ROM is byte-identical to round 18's. Over the survey's poses `RenderView` falls from 113.6 k to 101.1 k M-cycles on average (p90 236.6 k to 204.9 k), `DrawThings` from 8.9 k to 5.3 k. The survey has 8104 standable poses against 7960, so the CDFs compare slightly different pose sets.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 18. Vertex clamp and exit | 4.9 | 5.9 | 6.7 | 8.9 | 14.3 | 69% | 48% |
| 19. Console E1M1 | 5.6 | 6.9 | 7.8 | 10.1 | 15.8 | 76% | 52% |

**20. Render-alike portals** (`cells.py`, this PR). The console map's outdoor sectors 43, 50, 60 and 61 have the same floor, light row and floor material, and a sky-to-sky portal draws no upper wall, so the portals between them paint nothing new. `cells.py` marks a portal between plain sectors that render alike (seg field 2), and the model, the C reference and `mkmap.py` (kind 2) treat it as a cut: the window passes on without a range. 22 pieces on either map. Each side keeps its sector and its walls' heights (merging the sectors in the WAD gains as much, but raises the low sky sectors' walls). The portal's top edge at the lower sky's height used to hide taller walls beyond it; now 4 % of views differ, by at most 92 pixels. Over the survey's poses `RenderView` falls from 101.1 k to 98.5 k M-cycles on average (−2.6 %), p90 204.9 k to 199.3 k; cyclecheck's total −0.8 %, no view higher. Fog table re-measured. The other squashing ideas of to-do item 5b gain less or change the map visibly (item 5b of the research doc).

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 19. Console E1M1 | 5.6 | 6.9 | 7.8 | 10.1 | 15.8 | 76% | 52% |
| 20. Render-alike portals | 5.6 | 7.0 | 7.9 | 10.3 | 16.1 | 77% | 53% |

**21. Wall lines (feature)** (`texture.asm`, `raster.asm`, `texstyle.py`, #109). Walls carry trim lines and panel seams taken from DOOM's textures (research doc §5.8): line rows as precomputed fractions of each wall part, stored per column as marks that `MarkLines` darkens after the raster; seams as darker wall spans. A feature, so the frame is slower: `cyclecheck` +33.9 % (`RenderView` +39 %, raster +24 %), 40 columns +27.6 %. Baselines re-saved.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 20. Render-alike portals | 5.6 | 7.0 | 7.9 | 10.3 | 16.1 | 77% | 53% |
| 21. Wall lines (feature) | 4.7 | 5.6 | 6.3 | 8.1 | 12.1 | 61% | 39% |

**22. Colour (feature)** (`hues.py`, `raster.asm` `AttrPass`, `things.asm` `ThMark`, `game.asm` `AttrCopy`). Every flat, wall texture and sprite has one of 7 hues; each 8×8 tile takes the hue at its centre, things over walls (research doc §5.9). A feature, so the frame is slower: `cyclecheck` +5.1 % (`RenderView` +0.6 %, raster +20.8 %, `DrawThings` +10.9 %), 40 columns +6.0 %. Baselines re-saved.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 21. Wall lines (feature) | 4.7 | 5.6 | 6.3 | 8.1 | 12.1 | 61% | 39% |
| 22. Colour (feature) | 4.5 | 5.4 | 6.0 | 7.7 | 11.5 | 58% | 34% |

**23. Floor and ceiling grids (feature)** (`grid.asm`, `column.asm` `GridGate` calls, `raster.asm` runs in `MarkLines`). A line every 64 units on every floor and non-sky ceiling, liquids plain; B + Start toggles it in the game (research doc §5.10). A feature, and an expensive one: `cyclecheck` +75 % (`RenderView` +91 %, raster +37 %), 40 columns +55 %; the survey's median falls from 11.5 to 6.4 fps. Baselines re-saved. Also two game fixes that slower frames exposed (trigger boxes, pickups along the move), which change no surveyed cost.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 22. Colour (feature) | 4.5 | 5.4 | 6.0 | 7.7 | 11.5 | 58% | 34% |
| 23. Floor and ceiling grids (feature) | 3.0 | 3.4 | 3.9 | 4.8 | 6.4 | 20% | 6% |

**24. Grid in every other column** (`grid.asm` `GridGate`, `GridLogs`, `GridCursors`; `raster.asm` `MARKCOL`; `GSTEP` in `layout.inc`). The grid is found only in the even columns, and `MarkLines` draws each even column's runs over the odd one too (4 pixels wide). Lines stay connected but step in 4-pixel units; a run can reach a pixel past a wall edge. `cyclecheck` −20.1 % (`RenderView` −22.3 %, raster −12.6 %), 40 columns −3.8 % (it already drew only even columns). In the game, walking from the start, 7.9 → 9.6 fps with the grid (11.9 without). Baselines re-saved. Tried and dropped: every 4th column (stairs 8 pixels wide, too blocky); stepping 80 Dx linearly across the view instead of a log-cosine per column (bit-exact, but the 24-bit step and log lookup cost more than `LogCos`, +1.2 %); a coarser level of detail (`LOG375` 165 or 192: −2.1 % or −3.9 %, losing the far lines that show the recession). A checkerboard instead of lines was mocked in the model: finding the crossings costs the same, and filling the areas between them costs more raster than the line runs, so it is a look, not a saving.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 23. Floor and ceiling grids (feature) | 3.0 | 3.4 | 3.9 | 4.8 | 6.4 | 20% | 6% |
| 24. Grid in every other column | 3.5 | 4.2 | 4.7 | 5.8 | 8.1 | 34% | 13% |

**Colours from the WAD** (not a round: `hues.py`, `World.colour`). Palettes and hue assignments from the WAD's mean texel colours, and a light offset for very dark or light wall textures, folded into each piece's light row at map build (research doc §5.9). `cyclecheck` −0.04 % (40 columns −0.03 %), so no survey. Baselines re-saved.

**DOOM's light** (not a round: `gen.shade_of`, `hues.FLATALB`, `plane_shade`). The shade table follows DOOM's light diminishing (gain 1.3), floors and ceilings take their flats' brightness, the sky is shade 4; checked against DOOM itself with `tools/doomref/` (research doc §5.9). Mean luma by screen third 147/123/131 → 102/91/84 (DOOM 93/72/59). `cyclecheck` −0.48 % (40 columns −0.46 %), so no survey. Baselines re-saved.

**25. Patterns per flat, first stage (feature)** (`grid.asm` `GridCtx`, `GridCol`, `GridBegin`, `GridCursors`; `gbrender.GPAT`; `gpat.bin`). Each flat picks from four line families, x and y every 64 units (set A) and the lines halfway between (set B, with its own least offset, so it fades to set A with distance); the mottled rock, metal, carpet and lights are plain (research doc §5.11). Surveyed against round 24 (whose survey predates DOOM's light, which cost −0.5 %): `cyclecheck` −2.7 % (40 columns −3.1 %), but up to +11 % on views full of 32-unit lines. The median and the share of poses at 10 fps rise (the courtyard is plain now), the slow tail is about flat: p10 4.66 → 4.56, the worst pose 2.56 → 2.46.

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 24. Grid in every other column | 3.5 | 4.2 | 4.7 | 5.8 | 8.1 | 34% | 13% |
| 25. Patterns per flat, first stage (feature) | 3.4 | 4.1 | 4.6 | 6.0 | 8.5 | 40% | 17% |

Where `RenderView` stands after rounds 11-18 (100 survey poses): `DoPiece` 23 %, `MakeEdge` 10 %, `ProjectThing` 6.6 %, `DrawWall` 6 %, `VertexAngleD` 6 %, `DrawWallS` 5 %; the rest is under 4 % each. The cuts left are a few cycles each; the next real gain needs a change of method (for example fewer pieces per frame, or cheaper column loops).

**Not in the CDF** (they change no surveyed cost):

* **Relist boxes** (this PR). `Relist` finds the other cells a moving monster's sprite reaches by testing every line of its cell. `mkmap.py` now also builds a box per cell (`relbox.bin`, 2 KB after the clear boxes in bank 56) whose points are on the cell's side of every portal by MOVR, as `mover_cells` measures it, so they reach no other cell; 114 of 190 cells have one. `CallRelist` tests the box in ROM0 and, for a monster inside, `Relist` only unlinks its old nodes. On the autopilot's run, `CallRelist` falls from 1,456 to 1,080 M-cycles a call (about 0.5 k a pass). `relistcheck.py` now puts half its places in and around the boxes: 2,000 relists, 0 differ, 729 movers inside a box. `mkmap.py` checks each box's corners and centre against `mover_cells` as it builds them.
* **Monsters think cheaper** (this PR). Two cuts in `Combat`, measured by replaying it exactly on the autopilot's run (`autoplay.py`, `REPLAY=Combat`): 15.2 k to 13.9 k M-cycles a pass, and game logic (with `UpdatePlayer` and `UpdateDoors`) from about 22.4 k to 21.0 k. (1) `FaceSome`: an awake monster re-aims at its target (`Face`, a full `VertexAngle`) on every other `Think` only; in between it keeps its facing and the log distance it found (`wFaceD`, bank 4 $DB00). `Face` and the angle routines fall from 3.0 k to 1.9 k a pass. (2) `ThingThink` walks a list of the things that think (`wActL`, bank 4 $DD00: awake, in pain, firing, dying, fireballs, bursting barrels) instead of scanning all 128 records and calling `Think` for every corpse: its own loop falls from 1.1 k to 0.3 k a pass. The 5 places that start a thing thinking append it (`ActAdd`) and the 3 that stop one move the last entry into its place (`ActDel`); the list is walked from the end, so a thing that starts thinking during a pass waits for the next. A check at each `Combat` entry (`actcheck.py`, which CI now wraps around the 8 combat tests) found the list equal to the records' states on every pass of the autopilot's run and of the 8 combat tests. `firetest.py`, `imptest.py` and `infighttest.py`, which wake a monster by writing its state, now also put it on the list. `imptest.py` (like `barreltest.py`) read a slot mid-pass at $FD (a mover met in a chain): both now wait out $FD and $FE.
* **Vertex angles kept while turning** (this PR). A vertex's θ and log distance depend only on the player's position, so `RenderView` advances the vertex-cache stamp only when `hPX` or `hPY` differ from the last render (kept at `wVPos`, $DFF8 of bank 2). `rcheck.py` with `GBTURN=1` renders each view after one turned by 0x2345 (or `GBTURNBY`): 0 differ in 300 views, with doors, 40 columns and fog. Turning in place with doors open, `RenderView` falls from 115.3 k to 108.0 k M-cycles a view (−6.4 %, turns of 0x300 and 0x800). The survey and `cyclecheck.py` force a cold cache, so they show only the compare: +0.04 %. `Start` sets `hFrame` to $FF so the first render clears the cache, which could otherwise hold stamps from the last life. `barreltest.py` read the barrel's slot while a pass had it at $FE (not projected yet); it now waits out that state.
* **Mirrored edge bars** (this PR). The timewarp scroll revealed up to 32 px of black at the leading edge while turning. The BG map columns past the view's edges now point at the view's own edge tiles with the horizontal-flip attribute, so the bar mirrors the edge. Set up once at start; no cost per frame. Its few bytes in ASSETBANK shift the frame timing a little, which made `lifttest.py`'s 30-frame walk off the ledge stop on the lift (3541 instead of about 3500; 4 `nop`s alone move it by 9 units). The walk now goes on until it reaches sector 58, at most 60 frames.
* **Clear boxes for collision** (this PR). Each cell gets an axis-aligned box whose points pass `TryMove` in that cell whatever the doors and moving floors do (at least NEAR inside every plain portal, RADIUS inside every other line). `mkmap.py` builds them (`boxes.bin`, 2 KB in bank 56), checking each box's corners exactly against every line, and `TryAt` tests the box first, so a point inside it skips `TryMove`. 180 of 190 cells have one. On the autopilot's run, 47 % of the collision calls land in a box: `TryAt` 1,850 to 1,103 M-cycles a call (9.2 k to 5.3 k a pass), `UpdatePlayer` 6.6 k to 4.7 k, `Combat` 17.6 k to 15.2 k, exact cycles from replaying the calls in the simulator. Game logic (the replayed routines) falls from about 27 k to 22.6 k M-cycles a pass. `boxcheck.py` compares `TryAt` with the full `TryMove` on 38,000 points in and around every box, with random doors and moving floors: 0 differ (it runs in CI with 50 points a cell).
* **Latency prediction for walking** (5e792b4). Each frame is rendered from where the player will be when it is shown. This costs about 2.5 k cycles a frame in the game loop.
* **Fog governor at rest** (83050d9). The fog stepped in and out between neighbouring levels at a fixed view, so a far wall blinked. It now steps out only after 3 fast frames in a row. At rest it steps out one level a frame until it is off, then stops re-rendering until something changes.
* **Segment fog test** (3faadce). Fog tests a portal's nearest point, not its infinite line, and also applies at internal portals. The survey has no fog. On the 300 heaviest poses with fog at 384 units, the median is 8.5 fps (5.7 with the old test and depth-first traversal).

## To do (low priority)

* ~~**`VertexAngleD`'s clamp and degenerate test.**~~ Done in round 18.
* ~~**`firetest.py`'s blocking-imp margin.**~~ Fixed on the infighting branch (stack 38): a same-species fireball is stopped by the movement test (`SOLIDR` 36), not hit at 26, so the test allows 36 + 22. `throw()` waits for a ball in flight, not the last case's still bursting. With round 8 merged on top, the case had failed: the ball burst 50 units short.
* **Game-loop cost.** The survey charges 15 k M-cycles a frame for the game; `LOOPPROF=1 autoplay.py` measures 41.6 k before the render on the autopilot's run (§5.5): `UpdatePlayer` 14.3 k, `MoveSome` 11.8 k, `ThingThink` 9.8 k, `UpdateDoors` 4.8 k. Halving that would give about 15 % more fps on that run (155.8 k to 135 k a pass). `MulS16` (27 calls a pass, 16 shift-add steps each) now takes 8 steps when the second factor fits in a byte: 155.8 k to 154.7 k a pass. Taking 8 steps when either factor fits would need about 8 more bytes of ROM0 than are free. (ROM0 has had about 1 KB free since; 14 Dec 2026.)
  The collision test (`TryMove`, `NudgeAt`, `Cross` and their record helpers) now lives in COLBANK beside its records (`gb/game/collide.asm`). Inlining `RecFlags`, `RecHL` and `NextRec` there, and the freed ROM0 letting `MulS16` take 8 steps when either factor fits in a byte, bring a pass to 150.7 k (from 155.8 k before these cuts). Game logic before the render is now about 38.5 k.
  Next: `MoveSome` (10.3 k a pass: `Walk` runs the collision test per monster step) and `ThingThink` (10.0 k a pass, about 14.7 k when it runs). `Cross`'s sloped-line path has no cheap cuts left: it runs about 9 times a pass.
  The portal pass of `TryMove` now steps over walls in a tight loop with the record in HL: 2,540 to 2,395 M-cycles a call (exact per-call cycles come from replaying calls in the SM83 simulator; PyBoy's hook timings are too coarse for short routines).
  `ThingThink` now walks the records with HL on each state byte and calls `Think` only for live things: 13.3 k to 11.1 k M-cycles a call.
  `Solid` (a walking monster blocked by another) pretests each mover's x against wNX + SOLIDR, computed once, and finds its record with a nibble swap: 1,260 to 1,153 M-cycles a call, `MoveSome` 9.8 k to 9.5 k a pass. In `MoveSome`, `MulS16` (from `AddMove` and `Cross`) is still about 13 % and `Relist` about 8 %.
  `Relist` steps over walls in a tight loop with HL on each record's neighbour byte, as `TryMove`'s portal pass does: 1,528 to 1,468 M-cycles a call, compared from the same states (about 1.4 calls a pass). Most of its cost is in the portals it tests, not the walls.
  `Cross` has its own `MulS16` in COLBANK with the 16 shift-add steps unrolled (`MulC`; it matches `MulS16` on 6,225 test products): `TryAt` 2,434 to 2,354 M-cycles a call from the same states, about 390 a pass; `Relist` 1,458 to 1,429.
  `UpdateDoors` (4.5 k a pass) recomputed the 12 dynamic lines' pass bytes (`DynPass`, about 750) every pass. `Movers` now skips that while every mover was still before and after its steps: 4,508 to 3,887 M-cycles a call, compared from the same states. `Face` (about 3 k a pass) is nearly all `VertexAngle`, a renderer routine, so it stays as it is.
  `FollowFloor` (things on a moving floor take its height) scans all 128 things for each moving floor; it now looks each cell up in the page-aligned `CellMov` through BC and reads the floor only at a match: about 2.3 k M-cycles less in each pass where a floor moves (`UpdateDoors` 3,881 to 3,659 a call on average over the autopilot run, from the same states).
  `UpdatePlayer` (8.7 k a pass) is mostly `TryMove`'s wall pass. An axis-aligned wall is now tested inline in 16 bits (the inward distance against RADIUS) instead of through `Cross` and the 32-bit `AddT`: `TryAt` 2,282 to 2,110 M-cycles a call from the same states, about 840 a pass.
  The portal pass does the same for axis-aligned portals (the `AXISR` macro serves both): `TryAt` 2,168 to 2,018 a call, about 730 a pass. The collision code now starts at $7600 in COLBANK (the records end at $7208; `mkmap.py` checks $7600) to make room.
  The wall pass steps over open portals (already done in the portal pass) in a tight loop with HL on each record's flags, as the portal pass and `Relist` do for walls: `TryAt` 2,039 to 1,974 M-cycles a call, compared from the same states on the autopilot run.
  `SinMul` (two per pressed direction in `Velocity`, which runs for the move and again for the prediction) called the general `MulS16`. The sine is -256..256 and `wDist` one byte, so it is now an unrolled 8 x 8 product (or `wDist` * 256), negated for a negative sine: 200 to 101 M-cycles a call on average, the same HL for all 65,536 inputs. Compared from the same states over the autopilot run, `UpdatePlayer` goes 7,529 to 7,100 M-cycles a pass and `MoveSome` (monsters walk through `AddMove` too) 8,736 to 8,448.
  `ThingThink`'s scan of the 128 records is unrolled four times, so the count and branch run once per four records: 8,889 to 8,643 M-cycles a call, compared from the same states. In `MoveSome`, `Solid`'s mover loop is now the largest part (about 11 %).
  `Solid`'s mover loop keeps the low byte of wNX + SOLIDR in C and tests it first, which rejects most movers: `MoveSome` 8,410 to 8,346 M-cycles a pass, compared from the same states.
  After a wall that does not block, `TryMove` goes straight back into the wall scan with HL on the next record's flags, instead of storing wRec and reloading it: `TryAt` 1,931 to 1,891 M-cycles a call, compared from the same states.
  The portal pass does the same after a portal that does not hold the point (`.pnext` re-enters `.pscan`): `TryAt` 1,927 to 1,897 a call.
  Tried and dropped: in `Relist`, keeping the found record in DE and storing wRec only after the already-taken checks made `relistcheck.py` slower (1,419 to 1,428 M-cycles a call); few records are rejected there.
  `AXISR` finds the record by stepping back from HL (on its flags) instead of reloading wRec: `TryAt` 1,914 to 1,881 M-cycles a call, compared from the same states.
  `UpdateHud` wrote health, ammo and armour with two `DecDigit` divisions each, every pass. `Num3` now takes the hundreds by comparison and the rest from `BcdTab` (256 bytes of packed BCD at $3F00 in ROM0; the code before it now ends at $3DEA, since the page-aligned `StripOff` moved up a page, so 278 bytes of ROM0 are left): `UpdateHud` 476 to 238 M-cycles a call, compared from the same states, with the same tiles for all 256 values.
  `UpdateDoors` ran `DoorStep` for all four doors each pass. A shut door (state 0) keeps its ceiling, and its pass byte stays 0 (it starts 0 and the door only shuts at its closed ceiling), so the loop now skips it: `UpdateDoors` 3,678 to 3,015 M-cycles a call, compared from the same states, with no RAM differences other than `DoorStep`'s scratch bytes (wDSlot, wDShut, wDOpen), which are set before every use.
  `Triggers` (about 20 % of what is left, through `Cross`) tested every trigger line each pass. While the player has not moved since the last frame and every side is known, no line can have been crossed, so it returns early: `UpdateDoors` 3,001 to 2,831 M-cycles a call, compared from the same states; the only RAM differences are scratch bytes (wAx, wTrMid), each set before it is read.
  `LightShades` is unrolled per light slot (`NLIGHTS` <= 3), with each slot's wLt, `LightRows` and wLight addresses as constants instead of pushed pointers: `UpdateDoors` 2,817 to 2,670 M-cycles a call, compared from the same states (only the carry on return differs, and `Combat` and `ThingsInit` set it before use).
  `CellPieces` forms the index address as ($1000 + cell) * 4 and drops a redundant load: `TryAt` 1,850 to 1,840, `MoveSome` 8,512 to 8,481 a call, `Relist` 1,419 to 1,414. After this round `MoveSome`'s profile is flat (no label above 6.2 %: `Solid.m`, `Cross.general`, `Relist.found`).
  Where the game loop stands (M-cycles a pass, autopilot run): `UpdatePlayer` about 7 k, `MoveSome` 8.5 k, `ThingThink` 8.6 k a call (most passes), `UpdateDoors` 2.7 k, `UpdateHud` 0.24 k, `RestCheck` 0.18 k, `FogPick` 0.12 k. The rest of the frame is the renderer: `RenderView` about 74 k, `RasterFrameEI` 27 k, `DrawThings` 9.1 k (`ThRun.r1b` 26 %, `ThRun` 14 %, `ThCol.nf` 12 %). Next: `DrawThings`' column runs, as a renderer round (rcheck, tcheck, cyclecheck, pose survey). Not worth it: unrolling `RestCheck`'s copy loops (about 60 a pass for 50 bytes of ROM0, which has 278 left). `Face` (9 % of `ThingThink`) could be skipped for a monster when neither it nor the player moved, but `Approach` and `Attack` read the log distance it leaves (hVLdist), so that needs a per-thing cache.
  `DrawThings`, first cuts: `MaskTab` moved onto `StripOff`'s page, so `ThCol` reads the column mask with H still set (`ASSERT` keeps it there), and `ThNextCol` re-enters `ThCol` with A = wDX and HL = wDX1 already loaded: about 10 M-cycles less a column, `DrawThings` 22,867 to 22,572 M-cycles a view on 150 near views (11,123 to 10,970 on 300 sampled ones), the same pixels (rcheck, tcheck: 0 views differ). The per-run code (`ThRun`, `ThRun.r1b`, about 40 % of `DrawThings`) is next.
  `ThCol` tested the sprite's mirror flag for every column. Each sprite now stores a mask (wDFm, $FF when mirrored) and an offset (wDFk, tw when mirrored), and a column is (texel column ^ wDFm) + wDFk, read with HL stepping from wDTw to wDCtab: `DrawThings` 22,572 to 22,468 M-cycles a view on 150 near views (10,970 to 10,931 on 300 sampled), 0 views differ. Narrow sprites gain little (the setup costs about 14 more per sprite), so a few views rise by up to 0.05 %.
  With this ROM `firetest.py` failed "it flies towards the player": the frames run a little faster, so the imp walks 45 units closer before it throws, and the fireball, spawned next to the player, is seen in flight only once before it hits. The check now compares the fireball's last place with the imp's place at the throw, and passes on both ROMs.
  `RenderView`, profiled by routine over 100 survey poses, is flat: `DoPiece` 23 %, `MakeEdge` 10 %, `ProjectThing` 7.2 %, the column loops 2-6 % each. `ProjectThing`'s row loop (rows[j] = Y >> 8 while Y has not carried) ran at 20 M-cycles a row with K2 in HRAM and a counter. It now keeps K2 in BC (`add hl, bc`), writes 4 rows a pass and tests E against the last row's offset (wTEnd) after each 4; after a carry every row left is 255. Up to 3 rows past the last are written, inside the P_BLK bytes written just after. `ProjectThing` 9,010 to 8,220 M-cycles a view, `RenderView` 125,543 to 124,753 on those poses (-0.6 %); cyclecheck's `RenderView` total -0.50 %. 0 views differ.
  `EDGE_START` (both edges' starts in `MakeEdge`) negated the 24-bit v when the signs agree and then added the base (48 + YBIAS) * 256 + r. It now subtracts v from the base or adds it, the same result mod 2^24, and forms r ($FF or 0) with `sbc a; cpl` instead of a branch: cyclecheck's `RenderView` 6,171,084 to 6,147,608 M-cycles (-0.38 %), every view lower, 0 views differ. Not worth doing: storing wThGone as $FE/$FF so `ThingsBegin` copies it without the add (128 M-cycles a view, but it changes the game's pickup code and two tests).
  `SATADD` (15 uses, two per edge in `MakeEdge`) tests the sign with `bit 7, d` before `add hl, de`, which keeps Z, instead of copying D to A first; `MakeEdge`'s step tests the sign with `add a` and negates its top byte with `sbc a; sub c`: cyclecheck's `RenderView` 6,147,608 to 6,133,120 M-cycles (-0.24 %), every view lower, 0 views differ.
  `DoPiece` stores each vertex's theta and log distance (wTA/wLA for a, wPrevT for b) through HL instead of four `ld [nn], a`, and the back-face test reads wTA by stepping L on the same page (`ASSERT` keeps wTA, wLA and wPrevT on one page): cyclecheck's `RenderView` 6,133,120 to 6,113,348 M-cycles (-0.32 %), every view lower, 0 views differ. Note: things.asm also defines wTA ($B19A, `ProjectThing`'s angle) after render.asm's; `DoPiece` assembles with render.asm's ($C0B8) in both ROMs, but the two should get different names.
  After the log distance of the line, `DoPiece` stores wLogc, wK0b and wGam (six bytes in a row) through HL, and reads hViewAngle with `ldh` for gamma: cyclecheck's `RenderView` 6,113,348 to 6,104,218 M-cycles (-0.15 %), every view lower, 0 views differ. Left as they are: the wBA1/wBA1e stores (HL holds the value) and wC1/wC2 (1 cycle).
  `ColLogSin` (about 3 calls a piece) ended with `jp LogSin`; it now sits just above `LogSin` and falls into it, and reads wGam through HL. `LogCos` (about 1 call a piece, and 1 a thing) moved above it and jumps to `LogSin` with `jr`: cyclecheck's `RenderView` 6,104,218 to 6,097,425 M-cycles (-0.11 %), every view lower, 0 views differ.
* **Lift stall (fixed in 53).** With `MulC`, `lifttest.py` fails "on the ledge 62": after riding the lift 70 up, the player at (3567, -3872) in cell 162 holds Up for 40 frames and does not move; the next 40 frames walk onto the ledge, and a fresh teleport to the same point walks off at once. `TryAt` is bit-identical to before on the replayed calls, so the frame timing exposes a stall that was already there.
  Cause (found by replaying `UpdatePlayer` in the stalled state): every step is 18 units east, to (3585, -3872), just inside cell 147. That cell's sloped wall from (3584, -3840) to (3616, -3776) ends 32 units north of the point, but its infinite line passes 15.2 units from it, inside RADIUS, so `TryMove` blocks. Axis-aligned lines only count alongside their segment (`Alongside`); sloped ones count along their whole line. The axis-alone retries land on the same point, so the player stays put until the tick count gives a step of another length. Fix to make: for a sloped wall within RADIUS, also require the projection (p - a)·(b - a) to lie within the segment grown by RADIUS (T = 16 |b - a| for walls), as `Alongside` does for axis lines. It costs two more products, only in that rare case.
  Done: `AlongSlope` makes that test, and `movecheck.py`'s `try_move` has the same rule. `lifttest.py` passes again, and the autopilot still finishes E1M1. `movecheck.py` had called `TryMove` without mapping COLBANK since the collision code moved there; it maps it now. It does not model the dynamic lines next to moving floors (their pass bytes read 0, shut), so walks that start by the lift disagree with it on both old and new ROMs.
* **Fair baselines.** Once the game is feature-complete, measure each optimisation by backing it out of the final version, rather than surveying old commits that lack later features.
* **View nudge at narrow corners.** `NudgeView` pushes the render point at least 3 units off portal lines, one axis step at a time. Where two portals meet at a sharp angle, that cannot always succeed. An exhaustive scan finds 27 points of the map (of 248 k near portals) where the render point ends outside its cell, by up to 5 units; the old BSP cells had the same problem. The map packer now picks, for a sloped portal, the axis that does not push toward a portal meeting it at a corner.
