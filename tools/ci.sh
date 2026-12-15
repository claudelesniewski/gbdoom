#!/bin/sh
# Build everything from wad/DOOM1.WAD and wad/e1m1.wad (the console E1M1, tools/mapcomp/map.sh)
# on a fresh clone, then check the renderer: tcheck compares the ROM's frames with the model pixel
# for pixel (walls, floors and things, also with moved things and drops), relistcheck the game's
# Relist with mover_cells, and boxcheck TryAt's clear boxes against TryMove,
# cyclecheck the M-cycles of 50 fixed views with docs/data/cycles-baseline*.csv, and the game
# tests (tools/gbgame/*test.py, in PyBoy) play out combat, pickups, the lift and the lights.
# Fails on any differing view, a cycle regression or a failed game test. About 2 minutes.
# Run from the repository root.
set -e
sh tools/mapcomp/map.sh > /dev/null
sh tools/gbgame/build.sh > /dev/null
python3 tools/gbasm/asm.py gb/rtest/rtest.asm -I gb/include -I gb/src -I build/tables -I build/map \
    -o build/rtest.gbc --sym build/rtest.sym
R="build/rtest.gbc build/rtest.sym build/tables build/maps/E1M1.cells build/map/things.bin"

same() {                        # run a check; fail unless its summary says "0 differ"
    out=$("$@")
    echo "$out" | tail -n 2
    echo "$out" | grep -q " 0 differ" || { echo "FAIL: $*"; exit 1; }
}
same python3 tools/gbmodel/tcheck.py $R x 150 near
same env GBHALF=1 python3 tools/gbmodel/tcheck.py $R x 100 near
same env GBMOVE=1 python3 tools/gbmodel/tcheck.py $R x 100 near
same env GBMOVE=1 GBDROP=1 python3 tools/gbmodel/tcheck.py $R x 100 near
python3 tools/gbgame/boxcheck.py build/game.gbc build/game.sym build/maps/E1M1.cells 50
same python3 tools/gbgame/relistcheck.py build/game.gbc build/game.sym build/map/col.bin build/maps/E1M1.cells 200
python3 tools/gbmodel/cyclecheck.py
python3 tools/gbmodel/cyclecheck.py --half

game() {                        # run a game test; fail unless it ends with "ALL PASS"
    out=$("$@" 2>&1) || true   # under set -e a failing test would end the script silently
    echo "$out" | grep -q "^ALL PASS" && ! echo "$out" | grep -q "^ACT MISMATCH" ||
        { echo "$out"; echo "FAIL: $*"; exit 1; }
    for a; do case $a in *test.py) echo "ALL PASS: $(basename "$a")"; break;; esac; done
}
G="build/game.gbc build/game.sym build/maps/E1M1.cells"
for t in ammo barrel drop fire fist imp infight shotgun; do   # (actcheck: the thinking list)
    game python3 tools/gbgame/actcheck.py tools/gbgame/${t}test.py $G build/map/things.inc
done
game python3 tools/gbgame/lifttest.py $G
game python3 tools/gbgame/lighttest.py build/game.gbc build/game.sym build/tables build/maps/E1M1.cells
