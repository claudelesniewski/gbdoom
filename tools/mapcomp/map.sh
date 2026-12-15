#!/bin/sh
# Compile the map: build/maps/E1M1.cells, E1M1.wad (the WAD the rest of the build reads things
# and sprites from) and fogbudget.inc (the game's fog table for this map). Run from the
# repository root. usage: sh tools/mapcomp/map.sh [console | shareware]
#   console (default): squashware's console E1M1 (wad/e1m1.wad, whose map is named MAP01) in
#     place of DOOM1.WAD's E1M1 (wadswap.py), cut by plan_console.txt.
#   shareware: DOOM1.WAD's own E1M1, cut by plan_shareware.txt. The game tests and the cycle
#     baselines are the console map's (see §5.7 of the doc).
set -e
MAP=${1:-console}
D=tools/mapcomp
mkdir -p build/maps
case $MAP in
console) python3 $D/wadswap.py wad/DOOM1.WAD wad/e1m1.wad MAP01 build/maps/E1M1.wad ;;
shareware) cp wad/DOOM1.WAD build/maps/E1M1.wad ;;
*) echo "unknown map: $MAP (console or shareware)"; exit 1 ;;
esac
python3 $D/build.py build/maps/E1M1.wad E1M1 build/maps --repart $D/plan_$MAP.txt
cp gb/game/fogbudget_$MAP.inc build/maps/fogbudget.inc
