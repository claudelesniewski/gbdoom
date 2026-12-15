#!/bin/sh
# Render tools/doomref/poses.txt in DOOM (build/doomshot, from build.sh) on the map the GBC uses:
# build/doomref/dN.ppm. Then sheet.py puts them beside the GBC's views. Run from the repository root.
set -e
O=build/doomref
mkdir -p $O
python3 tools/doomref/fixwad.py build/maps/E1M1.wad $O/E1M1.wad
grep -v '^#' tools/doomref/poses.txt | awk -v o=$O '{print $1, $2, $3, o "/d" NR-1 ".ppm"}' > $O/poses.txt
build/doomshot -iwad $O/E1M1.wad -warp 1 1 -skill 4 -nosound -nomusic -poses $O/poses.txt > $O/run.log 2>&1
