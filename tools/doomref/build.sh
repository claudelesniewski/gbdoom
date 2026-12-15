#!/bin/sh
# Build build/doomshot: doomgeneric (a port of id's DOOM source) with tools/doomref/shot.c as its
# platform layer, which renders listed poses headless. Run from the repository root.
set -e
REV=e257a09527062bfb986b6e5e0780839b6cbd5b71
D=build/doomgeneric
if [ ! -d $D ]; then
    git clone -q https://github.com/ozkl/doomgeneric.git $D
fi
git -C $D checkout -q $REV
cp tools/doomref/shot.c $D/doomgeneric/doomgeneric_shot.c
cd $D/doomgeneric
sed 's/doomgeneric_xlib.o/doomgeneric_shot.o/; s/-lX11//; s/^CC=clang.*/CC=gcc/; s/^OUTPUT=.*/OUTPUT=doomshot/' Makefile > Makefile.shot
make -s -f Makefile.shot CFLAGS="-O1 -w -DNORMALUNIX -DLINUX -D_DEFAULT_SOURCE -DDOOMGENERIC_RESX=320 -DDOOMGENERIC_RESY=200"
cp doomshot ../../doomshot
