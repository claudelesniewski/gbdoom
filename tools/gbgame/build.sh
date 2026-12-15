#!/bin/sh
# Build the game ROM (build/game.gbc) from a compiled map (build/maps/E1M1.cells, made by
# tools/mapcomp from the WAD). Run from the repository root.
set -e
python3 tools/gbtables/gen.py build/tables
(cd tools/gbmodel && python3 mkmap.py ../../build/tables ../../build/maps/E1M1.cells ../../build/map \
    && python3 mkthings.py ../../build/maps/E1M1.wad ../../build/maps/E1M1.cells ../../build/map)
python3 tools/gbgame/mkassets.py build/game
python3 tools/gbgame/mkweapon.py wad/DOOM1.WAD build/game
python3 tools/gbasm/asm.py gb/game/game.asm -I gb/include -I gb/src -I build/tables -I build/map -I build/maps \
    -I build/game -o build/game.gbc --sym build/game.sym --lst build/game.lst
