# Optimisation log

This log lists every significant optimisation of the GBC renderer, one bullet each, and how it changed the distribution of frame rates over E1M1. The design and the measurements in depth are in `gbc-renderer-research.md` (§5.5 is the pose survey).

## How the distribution is measured

The pose survey (`tools/gbmodel/posesurvey.py`) renders every walkable point of a 64-unit grid over E1M1 at 8 facings: 8944 poses on the ROM, in the cycle-counting simulator.
Each pose is `RenderView`, `RasterFrame` and `DrawThings`, with doors open, things in place and no fog. fps is 2²¹ / (those cycles + 15 k for the game), capped at the 19.9 fps of the 3-VBlank copy.
`tools/gbmodel/fpscdf.py` keeps each round's fps at every percentile in `data/fps-cdf.csv` and draws the CDFs below.

![CDF of fps over the 8944 survey poses, one line per round](img/gbc-fps-cdf.png)

A curve further right is better: fewer poses fall below each frame rate. The jump at 19.9 fps is the share of poses that hit the cap (about a third).

| Round | p1 | p5 | p10 | p25 | median | ≥ 10 fps | ≥ 15 fps |
|---|---|---|---|---|---|---|---|
| 0. First survey (depth-first traversal) | 3.0 | 4.0 | 4.7 | 6.9 | 13.0 | 60% | 44% |
| 1. Queued traversal | 4.1 | 5.1 | 5.9 | 8.0 | 13.6 | 64% | 46% |

To add a round, after the survey of `CLAUDE.md`:

```
python3 tools/gbmodel/fpscdf.py add "N. Short name" build/poses.csv
python3 tools/gbmodel/fpscdf.py plot
```

Then paste the printed table here and add a bullet below.

## Rounds

**Before the survey** (no CDF; these numbers are from random views and scripted walks):

* **Per-piece cuts** (39b37a3, 66e7102). An axis-aligned early cull, reuse of the shared vertex of chained pieces, and copying a piece's record only once it passes the window test. `DoPiece` cost fell by about 5 %.
* **Fog culling with a governor** (2e481fe). Portals beyond a fog distance are not entered, and the distance steps in or out by how long the last frame took. p10 over random views rose from 4.8 to 6.1 fps. The survey runs without fog, so later rounds do not show this.

**0. First survey** (9c90d27). The baseline: depth-first portal traversal, as in PR #5. Heavy views walk the same cells many times: 94 cell visits for 32 distinct cells.

**1. Queued traversal** (020d15d). Portals queue their window for the cell behind them. `RenderView` walks the windows nearest entry portal first, and merges a window into the cell's last queued window when they touch.
On the heaviest poses, a frame makes 44 cell visits instead of 94, and `RenderView` falls from about 600 k to 400 k cycles.
The CDF moves right below about 15 fps: p1 3.0 → 4.1 fps, p10 4.7 → 5.9 fps, median 13.0 → 13.6 fps. The worst pose rises from 1.7 to 2.8 fps.

**Not in the CDF** (they change no surveyed cost):

* **Latency prediction for walking** (5e792b4). Each frame is rendered from where the player will be when it is shown. This costs about 2.5 k cycles a frame in the game loop.
* **Segment fog test** (3faadce). Fog tests a portal's nearest point, not its infinite line, and also applies at internal portals. The survey has no fog. On the 300 heaviest poses with fog at 384 units, the median is 8.5 fps (5.7 with the old test and depth-first traversal).
