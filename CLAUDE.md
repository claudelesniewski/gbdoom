# gbdoom: DOOM E1M1 on the Game Boy Color

Design notes and measurements live in `docs/gbc-renderer-research.md`. The WAD goes in `wad/DOOM1.WAD`, and the map, squashware's console E1M1, in `wad/e1m1.wad` (both git-ignored, never commit them; §5.7 of the doc).

## Build and check

- Compile the map: `sh tools/mapcomp/map.sh`. Build the game ROM: `sh tools/gbgame/build.sh` (writes `build/game.gbc`).
- `tools/gbmodel/gbrender.py` is the bit-exact spec. After a renderer change, run `rcheck.py` and `tcheck.py` (commands in §5.3 and §5.4 of the doc). Expect 0 differing views.
- After a renderer change, also run `python3 tools/gbmodel/cyclecheck.py` (and with `--half`; about 5 s each). It compares the M-cycles of 50 fixed views with `docs/data/cycles-baseline*.csv` and fails if the total rises by more than 1 % or one view by more than 5 %. After an intended change, rewrite the baselines with `--save` (§5.4).

## After every significant optimisation round

Rerun the pose survey. Update §5.5 of the doc (the tables and `docs/img/gbc-pose-fps.png`) with before/after numbers:

```
python3 tools/gbasm/asm.py gb/rtest/rtest.asm -I gb/include -I gb/src -I build/tables -I build/map -o build/rtest.gbc --sym build/rtest.sym
python3 tools/gbmodel/posesurvey.py build/rtest.gbc build/rtest.sym build/tables build/maps/E1M1.cells build/map/things.bin build/poses.csv 64
python3 tools/gbmodel/poseplot.py build/maps/E1M1.cells build/poses.csv docs/img/gbc-pose-fps.png
```

The survey takes about 25 minutes on 4 cores. Run it in the background and do not pipe it through `head`.

Then record the round in `docs/optimization-log.md`: one bullet on what changed, and the fps CDF. `fpscdf.py` stores the round in `docs/data/fps-cdf.csv`, prints the table to paste into the log, and redraws `docs/img/gbc-fps-cdf.png`:

```
python3 tools/gbmodel/fpscdf.py add "N. Short name" build/poses.csv
python3 tools/gbmodel/fpscdf.py plot
```
