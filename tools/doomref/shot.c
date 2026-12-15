/* Headless DOOM frame grabber for tools/doomref (build.sh compiles it against doomgeneric).
   Renders the 3D view (no status bar, weapon or messages) at each listed pose and writes PPMs.
   usage: doomshot -iwad W -warp 1 1 -skill 4 -nosound -nomusic -poses FILE
          (FILE lines: x y angle_deg out.ppm) */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "doomgeneric.h"
#include "doomstat.h"
#include "d_player.h"
#include "p_local.h"
#include "r_main.h"
#include "m_argv.h"
extern int screenblocks, showMessages, detailLevel;
static uint32_t fake_ms;
static FILE *poses;
static int frames, pending;
static char outname[512];

void DG_Init() {}
void DG_SleepMs(uint32_t ms) { fake_ms += ms; }
uint32_t DG_GetTicksMs() { return fake_ms++; }
int DG_GetKey(int *p, unsigned char *k) { return 0; }
void DG_SetWindowTitle(const char *t) {}

static void dump(void) {
    FILE *f = fopen(outname, "wb");
    fprintf(f, "P6\n%d %d\n255\n", DOOMGENERIC_RESX, DOOMGENERIC_RESY);
    for (int i = 0; i < DOOMGENERIC_RESX * DOOMGENERIC_RESY; i++) {
        uint32_t c = DG_ScreenBuffer[i];
        unsigned char b[3] = {c >> 16, c >> 8, c};
        fwrite(b, 1, 3, f);
    }
    fclose(f);
}

static void place(double x, double y, double a) {
    player_t *p = &players[consoleplayer];
    mobj_t *mo = p->mo;
    P_UnsetThingPosition(mo);
    mo->x = (fixed_t)(x * FRACUNIT); mo->y = (fixed_t)(y * FRACUNIT);
    P_SetThingPosition(mo);
    mo->floorz = mo->subsector->sector->floorheight;
    mo->ceilingz = mo->subsector->sector->ceilingheight;
    mo->z = mo->floorz;
    mo->angle = (angle_t)(long long)(a / 360.0 * 4294967296.0);
    mo->momx = mo->momy = mo->momz = 0;
    p->viewheight = VIEWHEIGHT; p->deltaviewheight = 0; p->bob = 0;
    p->viewz = mo->z + VIEWHEIGHT;
    p->health = 0;                       /* monsters do not notice a player with no health */
    p->psprites[ps_weapon].state = NULL; p->psprites[ps_flash].state = NULL;
}

void DG_DrawFrame() {
    frames++;
    if (gamestate != GS_LEVEL || gametic < 35) return;   /* past the screen wipe */
    if (pending) { dump(); pending = 0; }
    double x, y, a;
    if (fscanf(poses, "%lf %lf %lf %511s", &x, &y, &a, outname) != 4) exit(0);
    place(x, y, a);
    pending = 1;
}

int main(int argc, char **argv) {
    int i = 0;
    for (int k = 1; k < argc - 1; k++) if (!strcmp(argv[k], "-poses")) i = k;
    poses = fopen(argv[i + 1], "r");
    if (!poses) { perror("poses"); return 1; }
    doomgeneric_Create(argc, argv);
    screenblocks = 11; showMessages = 0;
    R_SetViewSize(screenblocks, 0);
    for (;;) doomgeneric_Tick();
}
