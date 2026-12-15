/*
 * Reference portal renderer for the GBC DOOM design (see docs/gbc-renderer-research.md).
 *
 * Floating point is used here for clarity. The *structure* is exactly the one
 * planned for the SM83: convex cells + portals, front-to-back DFS with a
 * column window, per-column vertical clip window, spans written outside-in,
 * 80 columns x 96 rows, 7 shade levels (4 GBC colours + 3 dithers).
 * Every operation the GBC would pay for is counted, so a cycle estimate can be
 * produced for any viewpoint.
 *
 *   ref MAP.cells render X Y ANGLE_DEG out.ppm      render one view
 *   ref MAP.cells sample N SEED out.csv [opts]      cost statistics over N random views
 * opts: -doors (open all doors)  -fog D  (stop at distance D)  -cols N (40 or 80)
 */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAXCOLS 160
#define H 96
#define EYE 41.0
#define NEAR 1e-4

typedef struct { int floor, ceil, light, sky, fmat, cmat; } Sector;
typedef struct { int va, vb, kind, nbr, front, back, isseg, flags; double ax, ay, bx, by; } Piece;
typedef struct { int sector, npieces, first; double minx, miny, maxx, maxy, area; } Cell;

static Sector *sectors; static int nsectors;
static Cell *cells; static int ncells;
static Piece *pieces; static int npieces;
static double *vxw, *vyw; static int nverts;

/* per-frame state */
static int W = 80;
static double FX, FY, CX, CY;
static double px, py, eye, ca, sa;
static double *vz, *vX; static int *vstamp; static int frame = 1;
static int ytop[MAXCOLS], ybot[MAXCOLS];
static signed char fb[H][MAXCOLS];
static double fog = 0;

/* operation counters */
typedef struct {
    long cells, pieces, axis_pieces, ranges_implicit, axis_ranges, frontfacing, verts, nearclips, ranges_wall, ranges_portal,
         colsteps_wall, colsteps_portal, pcols_up, pcols_lo, recursions, transitions, strip_events, fogged, holes, maxdepth;
} Stats;
static Stats st;

static int vertex_id(double x, double y) {
    long kx = lround(x * 16), ky = lround(y * 16);
    for (int i = 0; i < nverts; i++)
        if (lround(vxw[i] * 16) == kx && lround(vyw[i] * 16) == ky) return i;
    vxw[nverts] = x; vyw[nverts] = y;
    return nverts++;
}

static void load(const char *path) {
    FILE *f = fopen(path, "r");
    if (!f) { perror(path); exit(1); }
    char tag[32];
    if (fscanf(f, "%31s %d", tag, &nsectors) != 2) exit(2);
    sectors = calloc(nsectors, sizeof *sectors);
    for (int i = 0; i < nsectors; i++) {
        Sector *s = &sectors[i];
        if (fscanf(f, "%d %d %d %d %d %d", &s->floor, &s->ceil, &s->light, &s->sky, &s->fmat, &s->cmat) != 6) exit(3);
    }
    if (fscanf(f, "%31s %d", tag, &ncells) != 2) exit(4);
    cells = calloc(ncells, sizeof *cells);
    int cap = 4096; pieces = calloc(cap, sizeof *pieces);
    vxw = calloc(cap * 2, sizeof(double)); vyw = calloc(cap * 2, sizeof(double));
    for (int c = 0; c < ncells; c++) {
        Cell *cl = &cells[c];
        if (fscanf(f, "%31s %d %d", tag, &cl->sector, &cl->npieces) != 3) exit(5);
        cl->first = npieces;
        cl->minx = cl->miny = 1e9; cl->maxx = cl->maxy = -1e9;
        for (int k = 0; k < cl->npieces; k++) {
            Piece *p = &pieces[npieces++];
            if (fscanf(f, "%lf %lf %lf %lf %d %d %d %d %d %d", &p->ax, &p->ay, &p->bx, &p->by, &p->kind,
                       &p->nbr, &p->front, &p->back, &p->isseg, &p->flags) != 10) exit(6);
            p->va = vertex_id(p->ax, p->ay); p->vb = vertex_id(p->bx, p->by);
            cl->minx = fmin(cl->minx, p->ax); cl->maxx = fmax(cl->maxx, p->ax);
            cl->miny = fmin(cl->miny, p->ay); cl->maxy = fmax(cl->maxy, p->ay);
            cl->area += p->ax * p->by - p->bx * p->ay;
        }
        cl->area = fabs(cl->area) / 2;
    }
    fclose(f);
    vz = calloc(nverts, sizeof(double)); vX = calloc(nverts, sizeof(double)); vstamp = calloc(nverts, sizeof(int));
}

static void open_doors(void) {
    /* a closed door: ceiling <= floor. Open it to 4 below its lowest neighbouring ceiling (EV_DoDoor). */
    for (int s = 0; s < nsectors; s++) {
        if (sectors[s].ceil > sectors[s].floor) continue;
        int lowest = 1 << 30;
        for (int i = 0; i < npieces; i++)
            if (pieces[i].front == s && pieces[i].back >= 0 && pieces[i].back != s)
                if (sectors[pieces[i].back].ceil < lowest) lowest = sectors[pieces[i].back].ceil;
        if (lowest < (1 << 30)) sectors[s].ceil = lowest - 4;
    }
}

static int locate(double x, double y) {
    for (int c = 0; c < ncells; c++) {
        Cell *cl = &cells[c];
        if (x < cl->minx || x > cl->maxx || y < cl->miny || y > cl->maxy) continue;
        int in = 1;
        for (int k = 0; k < cl->npieces && in; k++) {
            Piece *p = &pieces[cl->first + k];
            if ((p->bx - p->ax) * (y - p->ay) - (p->by - p->ay) * (x - p->ax) > 1e-6) in = 0;
        }
        if (in) return c;
    }
    return -1;
}

static void xform(int v) {
    if (vstamp[v] == frame) return;
    vstamp[v] = frame; st.verts++;
    double dx = vxw[v] - px, dy = vyw[v] - py;
    vz[v] = dx * ca + dy * sa;
    vX[v] = dx * sa - dy * ca;
}

/* --- shading: 0 (black) .. 6 (white); odd levels are dithers --- */
static int shade(int light, double z, int bonus) {
    double e = light + bonus - z * 0.10;
    if (e < 0) e = 0;
    int s = (int)(e * 7 / 256.0);
    return s > 6 ? 6 : s;
}
/* -gbshade: the GBC renderer's quantised shading (tools/gbtables shadetab): walls take one
   shade per range from the depth at its middle column, flats one shade per sector. */
static int gbshade;
static int gb_shade(int light, double z) {
    if (light < 0) light = 0;
    if (light > 255) light = 255;
    int b = (int)floor(log2(z) * 2048) >> 7;
    if (b < 0) b = 0;
    if (b > 255) b = 255;
    return shade((light >> 3) * 8 + 4, pow(2, (b * 128 + 64) / 2048.0), 0);
}
static int flat_shade(const Sector *s, int row, int ceiling) {
    if (ceiling && s->sky) return 5;
    if (gbshade) return gb_shade(s->light + (s->fmat == 1 && !ceiling ? 48 : 0), ceiling ? 128 : 512);
    double h = ceiling ? (s->ceil - eye) : (eye - s->floor);
    double dy = ceiling ? (CY - (row + 0.5)) : ((row + 0.5) - CY);
    double z = dy > 0.01 ? h * FY / dy : 1e4;
    if (z < 0) z = 1e4;
    return shade(s->light + (s->fmat == 1 && !ceiling ? 48 : 0), z, 0);
}

static void put(int x, int y0, int y1, int v) {
    for (int y = y0; y <= y1; y++) fb[y][x] = (signed char)v;
}
static void put_flat(int x, int y0, int y1, const Sector *s, int ceiling) {
    for (int y = y0; y <= y1; y++) fb[y][x] = (signed char)flat_shade(s, y, ceiling);
}

static void render_cell(int c, int xl, int xr, int depth) {
    st.cells++;
    if (depth > st.maxdepth) st.maxdepth = depth;
    if (depth > 200) return;
    Cell *cl = &cells[c];
    for (int k = 0; k < cl->npieces; k++) {
        Piece *p = &pieces[cl->first + k];
        st.pieces++;
        if (fabs(p->ax - p->bx) < 1e-6 || fabs(p->ay - p->by) < 1e-6) st.axis_pieces++;
        /* backface: viewer must be on the cell (right) side of the piece */
        if ((p->bx - p->ax) * (py - p->ay) - (p->by - p->ay) * (px - p->ax) >= 0) continue;
        st.frontfacing++;
        xform(p->va); xform(p->vb);
        double za = vz[p->va], zb = vz[p->vb], Xa = vX[p->va], Xb = vX[p->vb];
        /* clip to the 90-degree view wedge: left plane X >= -z, right plane X <= z.
           Unlike a near plane this stays correct when the viewer stands on a portal. */
        double fa = Xa + za, fb = Xb + zb;
        if (fa < 0 && fb < 0) continue;
        if (fa < 0) { double t = fa / (fa - fb); Xa += t * (Xb - Xa); za += t * (zb - za); st.nearclips++; }
        else if (fb < 0) { double t = fb / (fb - fa); Xb += t * (Xa - Xb); zb += t * (za - zb); st.nearclips++; }
        fa = za - Xa; fb = zb - Xb;
        if (fa < 0 && fb < 0) continue;
        if (fa < 0) { double t = fa / (fa - fb); Xa += t * (Xb - Xa); za += t * (zb - za); st.nearclips++; }
        else if (fb < 0) { double t = fb / (fb - fa); Xb += t * (Xa - Xb); zb += t * (za - zb); st.nearclips++; }
        if (za < NEAR) za = NEAR;          /* only reachable at the wedge apex */
        if (zb < NEAR) zb = NEAR;
        double sxa = CX + FX * Xa / za, sxb = CX + FX * Xb / zb;
        int c1 = (int)ceil(sxa - 0.5), c2 = (int)ceil(sxb - 0.5);
        if (c1 < xl) c1 = xl;
        if (c2 > xr) c2 = xr;
        if (c1 >= c2) continue;
        if (fog > 0 && fmin(za, zb) > fog) {           /* everything beyond is black */
            st.fogged++;
            for (int x = c1; x < c2; x++) if (ytop[x] <= ybot[x]) { put(x, ytop[x], ybot[x], 0); ytop[x] = H; ybot[x] = -1; }
            continue;
        }
        const Sector *F = &sectors[cl->sector];
        const Sector *B = p->kind == 1 ? &sectors[p->back] : NULL;
        double fceil = F->ceil;
        if (B && F->sky && B->sky) fceil = B->ceil;   /* DOOM's outdoor sky hack */
        double iza = 1.0 / za, izb = 1.0 / zb, dsx = sxb - sxa;
        int axis = (fabs(p->ax - p->bx) < 1e-6) ? 16 : (fabs(p->ay - p->by) < 1e-6 ? -16 : 0);
        if (B && (p->isseg == 2 || (!p->isseg && p->back == cl->sector))) {
            /* implicit BSP split inside one sector, or a portal between sectors that render
               alike (cells.py render_alike): nothing visible changes here,
               so pass the window straight through - no per-column work at all. */
            st.ranges_implicit++;
            st.recursions++;
            render_cell(p->nbr, c1, c2, depth + 1);
            continue;
        }
        if (B) st.ranges_portal++; else st.ranges_wall++;
        if (axis) st.axis_ranges++;
        int first_open = -1, last_open = -1;
        for (int x = c1; x < c2; x++) {
            if (B) {
                st.colsteps_portal++;
                if (B->ceil < fceil) st.pcols_up++;
                if (B->floor > F->floor) st.pcols_lo++;
            } else st.colsteps_wall++;
            int t = ytop[x], b = ybot[x];
            if (t > b) continue;
            double u = dsx > 1e-9 ? ((x + 0.5) - sxa) / dsx : 0;
            double iz = iza + u * (izb - iza);
            int yct = (int)ceil(CY - (fceil - eye) * FY * iz);     /* first row of wall below ceiling */
            int yfb = (int)floor(CY - (F->floor - eye) * FY * iz); /* last row of wall above floor */
            int wallshade = shade(F->light, 1.0 / iz, axis);
            if (gbshade) {
                int xm = (c1 + c2) / 2;
                double um = dsx > 1e-9 ? ((xm + 0.5) - sxa) / dsx : 0;
                wallshade = gb_shade(F->light + axis, 1.0 / (iza + um * (izb - iza)));
            }
            if (yct > t) put_flat(x, t, (yct - 1 < b ? yct - 1 : b), F, 1);
            if (yfb < b) put_flat(x, (yfb + 1 > t ? yfb + 1 : t), b, F, 0);
            int nt = yct > t ? yct : t, nb = yfb < b ? yfb : b;
            if (!B) {
                if (nt <= nb) put(x, nt, nb, wallshade);
                ytop[x] = H; ybot[x] = -1;
                continue;
            }
            if (B->ceil < fceil) {
                int ybc = (int)ceil(CY - (B->ceil - eye) * FY * iz);
                int e = ybc - 1 < nb ? ybc - 1 : nb;
                if (nt <= e) put(x, nt, e, wallshade);
                if (ybc > nt) nt = ybc;
            }
            if (B->floor > F->floor) {
                int ybf = (int)floor(CY - (B->floor - eye) * FY * iz);
                int s0 = ybf + 1 > nt ? ybf + 1 : nt;
                if (s0 <= nb) put(x, s0, nb, wallshade);
                if (ybf < nb) nb = ybf;
            }
            if (B->ceil <= B->floor) { nt = H; nb = -1; }  /* closed door */
            ytop[x] = nt; ybot[x] = nb;
            if (nt <= nb) { if (first_open < 0) first_open = x; last_open = x; }
        }
        if (B && first_open >= 0) {
            st.recursions++;
            render_cell(p->nbr, first_open, last_open + 1, depth + 1);
        }
    }
}

static void render(double x, double y, double ang) {
    frame++;
    px = x; py = y; ca = cos(ang); sa = sin(ang);
    CX = W / 2.0; FX = W / 2.0; CY = H / 2.0; FY = 80.0;  /* 90 deg horizontal FOV on a 160 px wide screen */
    memset(fb, -1, sizeof fb);
    for (int i = 0; i < W; i++) { ytop[i] = 0; ybot[i] = H - 1; }
    int c = locate(x, y);
    if (c < 0) return;
    eye = sectors[cells[c].sector].floor + EYE;
    render_cell(c, 0, W, 0);
    /* count transitions per column (what the strip rasteriser pays for) */
    int per = 160 / W / 2; (void)per;
    for (int xx = 0; xx < W; xx++) {
        int prev = -2;
        for (int yy = 0; yy < H; yy++) {
            if (fb[yy][xx] < 0) { st.holes++; continue; }
            if (fb[yy][xx] != prev) { st.transitions++; prev = fb[yy][xx]; }
        }
    }
    /* strip rasteriser events: rows where any column of an 8-pixel strip changes span */
    int cps = W / 20;                                   /* render columns per strip */
    for (int s0 = 0; s0 < W; s0 += cps) {
        st.strip_events++;
        for (int yy = 1; yy < H; yy++)
            for (int k = 0; k < cps; k++)
                if (fb[yy][s0 + k] != fb[yy - 1][s0 + k]) { st.strip_events++; break; }
    }
}


/* ---- independent brute-force raycaster used only to verify the portal renderer ---- */
static signed char fb2[H][MAXCOLS];
typedef struct { double z; int piece; } Hit;
static int hitcmp(const void *a, const void *b) {
    double d = ((const Hit *)a)->z - ((const Hit *)b)->z; return d < 0 ? -1 : d > 0;
}
static void raycast(double x, double y, double ang) {
    static Hit hits[8192];
    double fx = cos(ang), fy = sin(ang), rx = sin(ang), ry = -cos(ang);
    int c0 = locate(x, y);
    for (int col = 0; col < W; col++) {
        double off = ((col + 0.5) - CX) / FX;
        double dx = fx + rx * off, dy = fy + ry * off;      /* ray with unit forward depth */
        int nh = 0;
        for (int i = 0; i < npieces; i++) {
            Piece *p = &pieces[i];
            if (!p->isseg && p->kind == 1) continue;        /* implicit portals are invisible */
            double ex = p->bx - p->ax, ey = p->by - p->ay;
            if (ex * (y - p->ay) - ey * (x - p->ax) >= 0) continue;   /* back side */
            double den = dx * ey - dy * ex;
            if (fabs(den) < 1e-12) continue;
            double t = ((p->ax - x) * ey - (p->ay - y) * ex) / den;   /* depth along forward */
            double u = ((p->ax - x) * dy - (p->ay - y) * dx) / den;
            if (t < NEAR || u < 0 || u > 1) continue;
            hits[nh].z = t; hits[nh].piece = i; nh++;
        }
        qsort(hits, nh, sizeof(Hit), hitcmp);
        int top = 0, bot = H - 1;
        for (int y2 = 0; y2 < H; y2++) fb2[y2][col] = -1;
        int sec = cells[c0].sector;
        for (int h = 0; h < nh && top <= bot; h++) {
            Piece *p = &pieces[hits[h].piece];
            if (p->front != sec) continue;   /* duplicate piece of a split edge, or leaked */
            double iz = 1.0 / hits[h].z;
            const Sector *F = &sectors[sec];
            const Sector *B = p->kind == 1 ? &sectors[p->back] : NULL;
            double fceil = F->ceil;
            if (B && F->sky && B->sky) fceil = B->ceil;
            int axis = (fabs(p->ax - p->bx) < 1e-6) ? 16 : (fabs(p->ay - p->by) < 1e-6 ? -16 : 0);
            int yct = (int)ceil(CY - (fceil - eye) * FY * iz);
            int yfb = (int)floor(CY - (F->floor - eye) * FY * iz);
            int ws = shade(F->light, hits[h].z, axis);
            for (int r = top; r <= bot; r++) {
                if (r < yct) fb2[r][col] = (signed char)flat_shade(F, r, 1);
                else if (r > yfb) fb2[r][col] = (signed char)flat_shade(F, r, 0);
            }
            int nt = yct > top ? yct : top, nb = yfb < bot ? yfb : bot;
            if (!B) { for (int r = nt; r <= nb; r++) fb2[r][col] = (signed char)ws; top = H; break; }
            if (B->ceil < fceil) {
                int ybc = (int)ceil(CY - (B->ceil - eye) * FY * iz);
                for (int r = nt; r <= nb && r < ybc; r++) fb2[r][col] = (signed char)ws;
                if (ybc > nt) nt = ybc;
            }
            if (B->floor > F->floor) {
                int ybf = (int)floor(CY - (B->floor - eye) * FY * iz);
                for (int r = (ybf + 1 > nt ? ybf + 1 : nt); r <= nb; r++) fb2[r][col] = (signed char)ws;
                if (ybf < nb) nb = ybf;
            }
            if (B->ceil <= B->floor) nb = -1;
            top = nt; bot = nb; sec = p->back;
        }
    }
}

/* cycle model, double-speed M-cycles. Weights marked [m] are measured on the SM83
 * routines (tools/gbasm/bench.py); the others are estimates (see docs). */
static double cost(const Stats *s) {
    double raster = W == 80                        /* [m] strip rasteriser */
        ? 20 * 488 + s->strip_events * 127.5 + s->transitions * 30.5
        : 20 * 380 + s->strip_events * 105.0 + s->transitions * 30.5;
    return 2000                                    /* frame setup, locate */
         + s->cells * 100                          /* visit: fetch cell header, loop setup */
         + s->axis_pieces * 30                     /* backface test: one 16-bit compare */
         + (s->pieces - s->axis_pieces) * 120      /* backface test: line equation via log tables */
         + s->verts * 342                          /* [m] VertexAngle 247 + VertexView 95 */
         + s->nearclips * 250                      /* frustum clip: one intersection */
         + s->ranges_implicit * 150                /* column range + recursion only */
         + s->ranges_wall * 400 + s->ranges_portal * 550
         + s->colsteps_wall * 194                  /* [m] DrawWall per column */
         + s->colsteps_portal * 172                /* [m] DrawPortal per column */
         + s->pcols_up * 55 + s->pcols_lo * 57     /* [m] extra for upper / lower wall variants */
         + s->recursions * 80 + raster
         + 7000;                                    /* DMA stall + HUD + misc */
}

static void write_ppm(const char *path) {
    static const unsigned char pal[4][3] = {{16, 12, 8}, {92, 66, 42}, {168, 136, 96}, {236, 214, 172}};
    FILE *f = fopen(path, "wb");
    fprintf(f, "P6\n160 %d\n255\n", H);
    for (int y = 0; y < H; y++)
        for (int X = 0; X < 160; X++) {
            int v = fb[y][X * W / 160];
            unsigned char hole[3] = {255, 0, 255};
            if (v < 0) { fwrite(hole, 1, 3, f); continue; }
            int idx = (v & 1) ? ((v >> 1) + ((X + y) & 1)) : v >> 1;
            fwrite(pal[idx], 1, 3, f);
        }
    fclose(f);
}

int main(int argc, char **argv) {
    if (argc < 3) { fprintf(stderr, "usage: see source\n"); return 1; }
    load(argv[1]);
    for (int i = 3; i < argc; i++) {
        if (!strcmp(argv[i], "-doors")) open_doors();
        if (!strcmp(argv[i], "-gbshade")) gbshade = 1;
        if (!strcmp(argv[i], "-fog") && i + 1 < argc) fog = atof(argv[++i]);
        if (!strcmp(argv[i], "-cols") && i + 1 < argc) W = atoi(argv[++i]);
    }
    if (!strcmp(argv[2], "render")) {
        double x = atof(argv[3]), y = atof(argv[4]), a = atof(argv[5]) * M_PI / 180;
        render(x, y, a);
        write_ppm(argv[6]);
        printf("cells=%ld pieces=%ld front=%ld verts=%ld ranges=%ld/%ld colsteps=%ld/%ld rec=%ld trans=%ld holes=%ld depth=%ld est=%.0f\n",
               st.cells, st.pieces, st.frontfacing, st.verts, st.ranges_wall, st.ranges_portal,
               st.colsteps_wall, st.colsteps_portal, st.recursions, st.transitions, st.holes, st.maxdepth, cost(&st));
        return 0;
    }

    if (!strcmp(argv[2], "compare")) {
        double x = atof(argv[3]), y = atof(argv[4]), a = atof(argv[5]) * M_PI / 180;
        render(x, y, a); write_ppm(argv[6]); raycast(x, y, a); memcpy(fb, fb2, sizeof fb); write_ppm(argv[7]);
        return 0;
    }
    if (!strcmp(argv[2], "verify")) {
        int n = atoi(argv[3]); srand(atoi(argv[4]));
        long diff = 0, tot = 0, worst = 0, holes = 0, rholes = 0;
        for (int i = 0; i < n;) {
            int c = rand() % ncells; Cell *cl = &cells[c];
            if (sectors[cl->sector].ceil - sectors[cl->sector].floor < 56) continue;
            double x = cl->minx + (cl->maxx - cl->minx) * rand() / RAND_MAX;
            double y = cl->miny + (cl->maxy - cl->miny) * rand() / RAND_MAX;
            if (locate(x, y) != c) continue;
            double a = 2 * M_PI * rand() / RAND_MAX;
            memset(&st, 0, sizeof st);
            render(x, y, a); raycast(x, y, a);
            long d = 0;
            for (int yy = 0; yy < H; yy++) for (int xx = 0; xx < W; xx++) {
                if (fb2[yy][xx] < 0) { rholes++; continue; }
                d += fb[yy][xx] != fb2[yy][xx];
            }
            if (d > worst) { worst = d; printf("worst so far: %ld px at %.1f %.1f %.1f\n", d, x, y, a * 180 / M_PI); }
            diff += d; tot += W * H; holes += st.holes; i++;
        }
        printf("views=%d mismatched pixels=%.4f%% worst=%ld portal-holes=%ld raycaster-holes=%.3f%%\n", n, 100.0 * diff / tot, worst, holes, 100.0 * rholes / tot);
        return 0;
    }
    if (!strcmp(argv[2], "sample")) {
        int n = atoi(argv[3]); srand(atoi(argv[4]));
        FILE *out = fopen(argv[5], "w");
        fprintf(out, "x,y,ang,cells,pieces,axis_pieces,implicit,front,verts,nearclips,ranges_wall,ranges_portal,colsteps_wall,colsteps_portal,recursions,transitions,strip_events,fogged,holes,depth,est\n");
        double total_area = 0;
        for (int c = 0; c < ncells; c++) total_area += cells[c].area;
        for (int i = 0; i < n;) {
            double r = (double)rand() / RAND_MAX * total_area; int c = 0;
            while (c < ncells - 1 && r > cells[c].area) { r -= cells[c].area; c++; }
            Cell *cl = &cells[c]; Sector *s = &sectors[cl->sector];
            if (s->ceil - s->floor < 56) continue;     /* player can't stand here */
            double x = cl->minx + (cl->maxx - cl->minx) * rand() / RAND_MAX;
            double y = cl->miny + (cl->maxy - cl->miny) * rand() / RAND_MAX;
            if (locate(x, y) != c) continue;
            /* keep 16 units from walls, like a player's radius */
            int ok = 1;
            for (int k = 0; k < cl->npieces && ok; k++) {
                Piece *p = &pieces[cl->first + k];
                if (p->kind != 0) continue;
                double dx = p->bx - p->ax, dy = p->by - p->ay, L = hypot(dx, dy);
                if (fabs(dx * (y - p->ay) - dy * (x - p->ax)) / L < 16) ok = 0;
            }
            if (!ok) continue;
            double a = 2 * M_PI * rand() / RAND_MAX;
            memset(&st, 0, sizeof st);
            render(x, y, a);
            fprintf(out, "%.1f,%.1f,%.1f,%ld,%ld,%ld,%ld,%ld,%ld,%ld,%ld,%ld,%ld,%ld,%ld,%ld,%ld,%ld,%ld,%ld,%.0f\n", x, y, a * 180 / M_PI,
                    st.cells, st.pieces, st.axis_pieces, st.ranges_implicit, st.frontfacing, st.verts, st.nearclips, st.ranges_wall, st.ranges_portal,
                    st.colsteps_wall, st.colsteps_portal, st.recursions, st.transitions, st.strip_events, st.fogged, st.holes,
                    st.maxdepth, cost(&st));
            i++;
        }
        fclose(out);
        return 0;
    }
    return 1;
}
