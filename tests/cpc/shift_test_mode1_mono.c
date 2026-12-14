// JSP-CPC Mode 1 MONO expansion + shift UNIT TEST (host-side).
//
// MONO renders plain 1bpp (Mode-2/SP1 format) assets on a Mode-1 screen: the
// 1bpp->Mode-1 conversion happens in the blitter, nothing is stored expanded
// (doc/CPC-ASSETS-FORMAT.md §3.1).  A 1bpp source byte is 8 px = TWO Mode-1
// screen cells (4 px each); screen cell j maps to source byte j>>1, nibble j&1
// (0 = source px 7..4, 1 = source px 3..0); a source pixel is pen 1 (set) or
// pen 0 (clear), i.e. a Mode-1 byte with only its high nibble used.
//
// Since stage C5 (X5, doc/CPC-SPEED-OPTIMIZATION.md) the MONO kernels
// (lib/cpc/jsp_draw_mono.asm) shift the 1bpp bytes themselves with the 1bpp
// rotation table (jsp_rottbl in a MONO build: IN = v >> i, CARRY = v << (8-i),
// i = 1..3, include/jsp_rottbl_formula.h) and take a nibble of the result:
//
//     R = IN( b[q] ) | CARRY( b[q-1] )      engine = j even ? R & 0xF0 : R << 4
//
// Up to C4 they expanded the selected nibbles first (graph_hi = g & 0xF0,
// graph_lo = (g & 0x0F) << 4, mask both planes) and shifted those with the
// Mode-1 nibble table.  This test proves:
//   [1] the C4 expansion is a faithful 1bpp -> Mode-1 pen 0/1 mapping
//   [2] the new engine equals a true monochrome shift, for graph and mask
//   [3] the new engine equals the C4 one byte for byte (graph: the whole
//       byte; mask: its high nibble, the only one a composite over a MONO
//       background - high nibble only - reads), so MONO renders as before
//   [4] the same over the real emitted asset bytes
//
// Build/run:  make cpc-run-test TEST=shift MODE=1_mono
// (usage:  shift_test_mode1_mono [path/to/1bpp_mask2_asset.asm])

#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

// CPC_MODE1_MONO selects the 1bpp IN/CARRY split (the ZX / Mode 2 one).
#include "jsp_rottbl_formula.h"

#define PHASES 3

// the production table of a MONO build
static uint8_t rottbl_in[PHASES][256];
static uint8_t rottbl_carry[PHASES][256];
// the C4 one: the Mode-1 nibble split (CPC_MODE1's formula, copied)
#define M1_IN(val,i)    ( ( (val) & ( ( ( 0x0F << (i) ) & 0x0F ) * 0x11 ) ) >> (i) )
#define M1_CARRY(val,i) ( ( (val) & ( ( ( 0x0F >> ( 4 - (i) ) ) & 0x0F ) * 0x11 ) ) << ( 4 - (i) ) )
static uint8_t m1_in[PHASES][256];
static uint8_t m1_carry[PHASES][256];
static void build_rottbl(void) {
    for (int i = 1; i <= PHASES; i++)
        for (int v = 0; v <= 255; v++) {
            rottbl_in[i-1][v]    = (uint8_t)JSP_ROTTBL_IN(v, i);
            rottbl_carry[i-1][v] = (uint8_t)JSP_ROTTBL_CARRY(v, i);
            m1_in[i-1][v]        = (uint8_t)M1_IN(v, i);
            m1_carry[i-1][v]     = (uint8_t)M1_CARRY(v, i);
        }
}

// ---- the engines: Mode-1 byte of screen cell j (0..3) of the 16-px window
// (src[0], src[1]); left of src[0] is `edge` (0 graph / 0xFF mask) ----
static uint8_t engine_new(int i, const uint8_t *src, uint8_t edge, int j) {
    uint8_t b = src[j >> 1], l = (j >> 1) ? src[(j >> 1) - 1] : edge;
    uint8_t r = (uint8_t)(rottbl_in[i-1][b] | rottbl_carry[i-1][l]);
    return (j & 1) ? (uint8_t)(r << 4) : (uint8_t)(r & 0xF0);
}

// ---- the blitter's per-nibble expansion (1bpp -> Mode-1 pen0/1) ------------
static uint8_t expand_graph(uint8_t g, int parity) {
    return parity == 0 ? (uint8_t)(g & 0xF0) : (uint8_t)((g & 0x0F) << 4);
}
static uint8_t expand_mask(uint8_t m, int parity) {
    if (parity == 0) { uint8_t h = m & 0xF0; return (uint8_t)(h | (h >> 4)); }
    else             { uint8_t l = m & 0x0F; return (uint8_t)((l << 4) | l); }
}

// ---- independent Mode-1 pixel decode (pixel p plane0@7-p, plane1@3-p) ------
static int m1_get(uint8_t b, int p) {
    return (((b >> (7 - p)) & 1)) | ((((b >> (3 - p)) & 1)) << 1);
}

static int fail_count = 0;
#define CHECK(cond, ...) do { if (!(cond)) { \
    if (fail_count < 20) { printf("  FAIL: "); printf(__VA_ARGS__); printf("\n"); } \
    fail_count++; } } while (0)

// [1] expansion is a faithful 1:1 monochrome -> Mode-1 pen mapping.
//     graph: source bit -> pen (1 if set, 0 if clear).
//     mask : source bit -> 3 (both planes, "keep bg") if set, else 0 ("opaque").
static void test_expansion(void) {
    int checks = 0;
    for (int v = 0; v <= 255; v++) {
        for (int parity = 0; parity <= 1; parity++) {
            uint8_t eg = expand_graph((uint8_t)v, parity);
            uint8_t em = expand_mask((uint8_t)v, parity);
            for (int k = 0; k < 4; k++) {
                int srcbit = parity == 0 ? ((v >> (7 - k)) & 1)
                                         : ((v >> (3 - k)) & 1);
                CHECK(m1_get(eg, k) == srcbit,
                      "graph v=%02X par=%d px%d pen=%d want %d", v, parity, k, m1_get(eg,k), srcbit);
                CHECK(m1_get(em, k) == (srcbit ? 3 : 0),
                      "mask v=%02X par=%d px%d pen=%d want %d", v, parity, k, m1_get(em,k), srcbit?3:0);
                checks += 2;
            }
        }
    }
    printf("[1] expansion 1bpp->Mode-1 pen0/1 (256x2 bytes): %d checks\n", checks);
}

// the C4 engine: expand this cell's nibble and its left neighbour's, then
// the Mode-1 table; `edge` is the transparent column left of src[0]
static uint8_t engine_c4_graph(int i, const uint8_t *src, int j) {
    uint8_t t = expand_graph(src[j >> 1], j & 1);
    uint8_t l = (j == 0) ? 0 : expand_graph(src[(j - 1) >> 1], (j - 1) & 1);
    return (uint8_t)(m1_in[i-1][t] | m1_carry[i-1][l]);
}
static uint8_t engine_c4_mask(int i, const uint8_t *src, int j) {
    uint8_t t = expand_mask(src[j >> 1], j & 1);
    uint8_t l = (j == 0) ? 0xFF : expand_mask(src[(j - 1) >> 1], (j - 1) & 1);
    return (uint8_t)(m1_in[i-1][t] | m1_carry[i-1][l]);
}

// the monochrome reference: screen pixel 4j + k shows source pixel
// 4j + k - xrot (pen 1 if set); outside the 16 px: `edge`
static uint8_t reference(int i, const uint8_t *src, int edge, int j) {
    uint8_t ref = 0;
    for (int k = 0; k < 4; k++) {
        int sp = 4 * j + k - i, on;
        if (sp < 0) on = edge;
        else on = (src[sp >> 3] >> (7 - (sp & 7))) & 1;
        if (on) ref |= (uint8_t)(1 << (7 - k));   // pen 1 = plane-0 bit
    }
    return ref;
}

// [2] + [3] for one 16-px window, every phase and screen cell
static int check_window(const uint8_t *src) {
    int checks = 0;
    for (int i = 1; i <= PHASES; i++)
        for (int j = 0; j < 4; j++) {
            uint8_t g = engine_new(i, src, 0, j), m = engine_new(i, src, 0xFF, j);
            CHECK(g == reference(i, src, 0, j),
                  "graph i=%d %02X %02X j=%d -> %02X ref %02X", i, src[0], src[1], j, g, reference(i, src, 0, j));
            CHECK(m == reference(i, src, 1, j),
                  "mask i=%d %02X %02X j=%d -> %02X ref %02X", i, src[0], src[1], j, m, reference(i, src, 1, j));
            CHECK(g == engine_c4_graph(i, src, j),
                  "graph vs C4 i=%d %02X %02X j=%d -> %02X C4 %02X", i, src[0], src[1], j, g, engine_c4_graph(i, src, j));
            CHECK(m == (engine_c4_mask(i, src, j) & 0xF0),
                  "mask vs C4 i=%d %02X %02X j=%d -> %02X C4 %02X", i, src[0], src[1], j, m, engine_c4_mask(i, src, j));
            checks += 4;
        }
    return checks;
}

static void test_mono_shift(void) {
    int checks = 0;
    for (int b0 = 0; b0 <= 255; b0++)
        for (int b1 = 0; b1 <= 255; b1++) {
            uint8_t src[2] = { (uint8_t)b0, (uint8_t)b1 };
            checks += check_window(src);
        }
    printf("[2][3] MONO engine vs monochrome shift and vs C4 (256x256x%dx4 cells): %d checks\n", PHASES, checks);
}

static int load_asm_bytes(const char *path, uint8_t *out, int max) {
    FILE *f = fopen(path, "r"); if (!f) return -1;
    char line[512]; int n = 0;
    while (fgets(line, sizeof line, f)) {
        char *semi = strchr(line, ';'); if (semi) *semi = 0;
        char *p = line; while (isspace((unsigned char)*p)) p++;
        if (strncmp(p, "db", 2) != 0) continue;
        for (char *q = p + 2; *q; q++)
            if (*q == '$') { unsigned v; if (sscanf(q+1, "%x", &v) == 1 && n < max) out[n++] = (uint8_t)v; }
    }
    fclose(f); return n;
}

// [4] the same over the real emitted asset bytes
static void test_emitted(const uint8_t *b, int n) {
    int checks = 0;
    for (int k = 0; k + 1 < n; k++)
        checks += check_window(b + k);
    printf("[4] emitted 1bpp bytes through the MONO engine (%d bytes): %d checks\n", n, checks);
}

int main(int argc, char **argv) {
    printf("JSP-CPC Mode 1 MONO expansion/shift unit test\n");
    build_rottbl();
    test_expansion();
    test_mono_shift();
    if (argc > 1) {
        static uint8_t bytes[8192];
        int n = load_asm_bytes(argv[1], bytes, sizeof bytes);
        if (n < 2) { printf("[4] FAIL — read %d bytes from %s\n", n, argv[1]); printf("RESULT: FAIL\n"); return 1; }
        test_emitted(bytes, n);
    } else printf("[4] emitted bytes: skipped (no asset path given)\n");

    if (fail_count == 0) { printf("RESULT: PASS\n"); return 0; }
    printf("RESULT: FAIL (%d mismatches)\n", fail_count);
    return 1;
}
