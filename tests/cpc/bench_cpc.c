// bench_cpc — JSP-CPC redraw benchmark, run under z88dk-ticks (make cpc-bench-profile).
//
// The CPC counterpart of tests/zx/test_redraw_bench.c, for every CPC
// configuration (mode token x cell model).  It is built with
// `zcc +cpc -crt0=tests/cpc/ticks_crt0.asm` (a CPC build of the program and of
// the library, with a startup that needs no firmware) and run under
// z88dk-ticks, which counts T-states exactly; there is no frame counter and no
// screen output.  The phases are delimited by calls to empty marker functions,
// which `make cpc-bench-profile` gives to z88dk-ticks as -start / -end:
//
//   bench_m0 .. bench_m1   A0: BENCH_FULL_REDRAWS x { mark the whole screen dirty }
//   bench_m1 .. bench_m2   A : BENCH_FULL_REDRAWS x { mark the whole screen dirty; redraw }
//   bench_m3 .. bench_m4   B : BENCH_SPRITE_FRAMES x { move 5 sprites; redraw }
//
// Full-screen redraw cost = (A - A0) / BENCH_FULL_REDRAWS; sprite frame cost =
// B / BENCH_SPRITE_FRAMES (five deferred moves + one redraw).  Interrupts stay
// disabled: every T-state between two markers belongs to the benchmark.
//
// Workload, as the ZX benchmark: five 16x16-pixel sprites, 2 MASK2 + 3 LOAD1
// (-DBENCH_ALL_MASK2: 5 MASK2), bouncing with the ZX benchmark's steps (2-3
// pixels per frame and axis).  The X range scales with the mode's screen width
// (640/320/160 pixels for Mode 2/1/0): the sprites start at the ZX benchmark's
// x * width / 256 and bounce inside 4 .. width - 32; Y as on the ZX (4 .. 160).
// In the _IMASK modes the transparent sprites are IMASK (the MASK2 role);
// CPC_MODE1_MONO draws the 1bpp (Mode 2 format) assets on its Mode 1 screen.
//
// Variants of phase B (CPC_EXTRA_CFLAGS): -DBENCH_ALL_LOAD1: every sprite
// LOAD1; -DBENCH_SPRITES=n: the first n sprites only; -DBENCH_PAIR: sprite 1
// stays 6 pixels right of sprite 0 and 4 below it, so the two always overlap;
// -DBENCH_PENS (JSP_MONO_PENS): sprite 0 in pen 2, the others in pen 3.

#include <stdint.h>

#include "jsp.h"

// ---- per-mode assets and screen width --------------------------------------
#if defined( CPC_MODE2 ) || defined( CPC_MODE2_FAST )
  extern uint8_t test_sprite_mask2_pixels[];
  extern uint8_t test_sprite_load1_pixels[];
  #define PIX_MASK  test_sprite_mask2_pixels
  #define PIX_LOAD  test_sprite_load1_pixels
  #define TYPE_MASK JSP_TYPE_MASK2
  #define SCREEN_W  640
#elif defined( CPC_MODE1_MONO )
  extern uint8_t test_sprite_mask2_pixels[];
  extern uint8_t test_sprite_load1_pixels[];
  #define PIX_MASK  test_sprite_mask2_pixels
  #define PIX_LOAD  test_sprite_load1_pixels
  #define TYPE_MASK JSP_TYPE_MASK2
  #define SCREEN_W  320
#elif defined( CPC_MODE1 ) || defined( CPC_MODE1_FAST )
  extern uint8_t test_sprite_mask2_m1_pixels[];
  extern uint8_t test_sprite_load1_m1_pixels[];
  #define PIX_MASK  test_sprite_mask2_m1_pixels
  #define PIX_LOAD  test_sprite_load1_m1_pixels
  #define TYPE_MASK JSP_TYPE_MASK2
  #define SCREEN_W  320
#elif defined( CPC_MODE1_IMASK )
  extern uint8_t test_sprite_imask_m1_pixels[];
  extern uint8_t test_sprite_load1_m1_pixels[];
  #define PIX_MASK  test_sprite_imask_m1_pixels
  #define PIX_LOAD  test_sprite_load1_m1_pixels
  #define TYPE_MASK JSP_TYPE_IMASK
  #define SCREEN_W  320
#elif defined( CPC_MODE0 ) || defined( CPC_MODE0_FAST )
  extern uint8_t test_sprite_mask2_m0_pixels[];
  extern uint8_t test_sprite_load1_m0_pixels[];
  #define PIX_MASK  test_sprite_mask2_m0_pixels
  #define PIX_LOAD  test_sprite_load1_m0_pixels
  #define TYPE_MASK JSP_TYPE_MASK2
  #define SCREEN_W  160
#elif defined( CPC_MODE0_IMASK )
  extern uint8_t test_sprite_imask_m0_pixels[];
  extern uint8_t test_sprite_load1_m0_pixels[];
  #define PIX_MASK  test_sprite_imask_m0_pixels
  #define PIX_LOAD  test_sprite_load1_m0_pixels
  #define TYPE_MASK JSP_TYPE_IMASK
  #define SCREEN_W  160
#endif

#define BENCH_FULL_REDRAWS  20      // phase A / A0 iterations
#define BENCH_SPRITE_FRAMES 1000    // phase B iterations
#ifdef BENCH_SPRITES
#define NUM_SPRITES         BENCH_SPRITES
#else
#define NUM_SPRITES         5
#endif
#define X_MAX               ( SCREEN_W - 32 )
#define X0( zx )            ( (uint16_t)( (uint32_t)( zx ) * SCREEN_W / 256 ) )

#ifdef BENCH_ALL_MASK2
#define BENCH_PIX3   PIX_MASK
#define BENCH_TYPE3  TYPE_MASK
#else
#define BENCH_PIX3   PIX_LOAD
#define BENCH_TYPE3  JSP_TYPE_LOAD1
#endif
#ifdef BENCH_ALL_LOAD1
#define BENCH_PIX1   PIX_LOAD
#define BENCH_TYPE1  JSP_TYPE_LOAD1
#else
#define BENCH_PIX1   PIX_MASK
#define BENCH_TYPE1  TYPE_MASK
#endif

DEFINE_SPRITE( bspr0, 16, 16, BENCH_PIX1, 0, 0, BENCH_TYPE1 );
DEFINE_SPRITE( bspr1, 16, 16, BENCH_PIX1, 0, 0, BENCH_TYPE1 );
DEFINE_SPRITE( bspr2, 16, 16, BENCH_PIX3, 0, 0, BENCH_TYPE3 );
DEFINE_SPRITE( bspr3, 16, 16, BENCH_PIX3, 0, 0, BENCH_TYPE3 );
DEFINE_SPRITE( bspr4, 16, 16, BENCH_PIX3, 0, 0, BENCH_TYPE3 );

// sprite motion state — file scope, kept off the small stack
struct bench_sprite_s {
    uint16_t x;
    uint8_t  y;
    int8_t   dx, dy;
    struct jsp_sprite_s *sp;
};

struct bench_sprite_s bench_sprites[] = {
    { X0(  20 ),  24,  3,  2, &bspr0 },
#ifdef BENCH_PAIR
    { X0(  20 ) + 6, 28, 3, 2, &bspr1 },
#else
    { X0( 120 ),  40, -2,  3, &bspr1 },
#endif
    { X0( 180 ),  90,  2, -3, &bspr2 },
    { X0(  70 ), 130, -3, -2, &bspr3 },
    { X0( 200 ),  70,  2,  2, &bspr4 },
};

struct jsp_rect bench_full = { 0, 0, JSP_GRID_COLS, JSP_GRID_ROWS };

// loop counters — file scope per the CLAUDE.md guideline
uint16_t bench_k;
uint8_t  bench_j;

// Phase markers, given to z88dk-ticks by name.  The nop keeps them apart:
// z88dk aliases every ret-only function to one shared ret.
void bench_m0( void ) __naked { __asm nop __endasm; __asm ret __endasm; }
void bench_m1( void ) __naked { __asm nop __endasm; __asm ret __endasm; }
void bench_m2( void ) __naked { __asm nop __endasm; __asm ret __endasm; }
void bench_m3( void ) __naked { __asm nop __endasm; __asm ret __endasm; }
void bench_m4( void ) __naked { __asm nop __endasm; __asm ret __endasm; }

// Advance one sprite one step, bouncing inside the visible area.
static void bench_step_sprite( struct bench_sprite_s *s ) __z88dk_fastcall {
    if ( (int16_t)s->x + s->dx > X_MAX || (int16_t)s->x + s->dx < 4 )
        s->dx = -s->dx;
    s->x += s->dx;
    if ( s->y + s->dy > 160 || s->y + s->dy < 4 )
        s->dy = -s->dy;
    s->y += s->dy;
    jsp_move_sprite( s->sp, s->x, s->y );
}

#ifdef BENCH_PAIR
static void bench_ride_sprite( void ) {
    jsp_move_sprite( &bspr1, bench_sprites[ 0 ].x + 6, bench_sprites[ 0 ].y + 4 );
}
#endif

void main( void ) {
    jsp_init( 0, 0 );

    // ---- A0: mark-dirty calibration (no redraw) ----
    bench_m0();
    for ( bench_k = 0; bench_k < BENCH_FULL_REDRAWS; bench_k++ )
        jsp_invalidate_rect( &bench_full );
    // ---- A: full-screen redraw ----
    bench_m1();
    for ( bench_k = 0; bench_k < BENCH_FULL_REDRAWS; bench_k++ ) {
        jsp_invalidate_rect( &bench_full );
        jsp_redraw();
    }
    bench_m2();

    // ---- B: sprite move + redraw ----
#ifdef BENCH_PENS
    for ( bench_j = 0; bench_j < NUM_SPRITES; bench_j++ )
        jsp_sprite_set_color( bench_sprites[ bench_j ].sp, bench_j ? 3 : 2, 0 );
#endif
    for ( bench_j = 0; bench_j < NUM_SPRITES; bench_j++ )
        jsp_draw_sprite( bench_sprites[ bench_j ].sp,
                         bench_sprites[ bench_j ].x,
                         bench_sprites[ bench_j ].y );
    jsp_redraw();

    bench_m3();
    for ( bench_k = 0; bench_k < BENCH_SPRITE_FRAMES; bench_k++ ) {
        for ( bench_j = 0; bench_j < NUM_SPRITES; bench_j++ )
#ifdef BENCH_PAIR
            if ( bench_j == 1 )
                bench_ride_sprite();
            else
#endif
            bench_step_sprite( &bench_sprites[ bench_j ] );
        jsp_redraw();
    }
    bench_m4();
}
