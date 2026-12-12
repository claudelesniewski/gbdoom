#!/bin/sh
# Build everything from wad/DOOM1.WAD on a fresh clone, then check the renderer: tcheck
# compares the ROM's frames with the model pixel for pixel (walls, floors and things, also
# with moved things and drops), relistcheck the game's Relist with mover_cells, and
# cyclecheck the M-cycles of 50 fixed views with docs/data/cycles-baseline*.csv. Fails on
# any differing view or a cycle regression. About a minute. Run from the repository root.
set -e
python3 tools/mapcomp/build.py wad/DOOM1.WAD E1M1 build/maps > /dev/null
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
same python3 tools/gbgame/relistcheck.py build/game.gbc build/game.sym build/map/col.bin build/maps/E1M1.cells 200
python3 tools/gbmodel/cyclecheck.py
python3 tools/gbmodel/cyclecheck.py --half
