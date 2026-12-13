// test_redraw_bench — JSP redraw speed benchmark
//
// Headless, host-CPU-independent benchmark for jsp_redraw().  Time is
// measured with the 48K ROM FRAMES counter (sysvar at 0x5C78, bumped by
// the 50 Hz interrupt), so the result is in emulated frames and identical
// run to run regardless of host speed.
//
// Three measurements are printed to the JNEXT magic port as ASCII text
// (one "label=frames" line each):
//
//   A0 : BENCH_FULL_REDRAWS x { mark whole screen dirty }       (calibration)
//   A  : BENCH_FULL_REDRAWS x { mark whole screen dirty; redraw }
//   B  : BENCH_SPRITE_FRAMES x { move 5 sprites; redraw }
//
// Full-screen redraw cost  ~= A - A0  (background-cell path, asm DTT walk).
// Sprite frame cost        ~= B / BENCH_SPRITE_FRAMES (deferred move +
//                             covered-cell compositing).
//
// make zx-tests takes its screenshot after END (ZX_SHOT_FRAMES_test_redraw_bench):
// the five sprites at their final positions, the same on every run.  Earlier
// screens are blank (phase A) or depend on the redraw speed (phase B).
//
// Run (or just `make bench`):
//   make tests/test_redraw_bench.tap
//   jnext --headless --machine 48k \
//         --load tests/test_redraw_bench.tap \
//         --magic-port 0x00FF --magic-port-mode ascii \
//         --delayed-automatic-exit 300
//
// Profile build (-DBENCH_PROF, see make zx-bench-profile): only phase B
// runs, with interrupts disabled, so every T-state spent between the two
// bench_prof_* markers belongs to the benchmark loop.  The markers are hooked
// by tools/zx-bench-profile.jds, which reports the exact T-states per
// iteration; the same run feeds the jnext T-state profiler.

#include <stdint.h>
#include <string.h>
#include <spectrum.h>
#include <arch/z80.h>
#include <intrinsic.h>

#include "jsp.h"

// Stack in uncontended RAM, just below the IM 2 vector table (0xE600).  The
// default leaves it where the BASIC loader put it, below 0x8000: every push,
// pop, call and ret then pays ULA contention, which the SP1 benchmark (stack
// at 0xD000) does not.
#pragma output REGISTER_SP = 0xE600

extern uint8_t test_sprite_mask2_pixels[];
extern uint8_t test_sprite_load1_pixels[];

#define MAGIC_PORT          0x00FF
#define FRAMES_ADDR         0x5C78

#define BENCH_FULL_REDRAWS  200     // Phase A / A0 iterations
#define BENCH_SPRITE_FRAMES 1000    // Phase B iterations
#define NUM_SPRITES         5

// Workload: by default 2 MASK2 + 3 LOAD1 sprites.  Build with
// -DBENCH_ALL_MASK2 (make bench-mask2) for an all-MASK2 workload.
#ifdef BENCH_ALL_MASK2
#define BENCH_PIX3   test_sprite_mask2_pixels
#define BENCH_TYPE3  JSP_TYPE_MASK2
#else
#define BENCH_PIX3   test_sprite_load1_pixels
#define BENCH_TYPE3  JSP_TYPE_LOAD1
#endif

DEFINE_SPRITE( bspr0, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( bspr1, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( bspr2, 16, 16, BENCH_PIX3, 0, 0, BENCH_TYPE3 );
DEFINE_SPRITE( bspr3, 16, 16, BENCH_PIX3, 0, 0, BENCH_TYPE3 );
DEFINE_SPRITE( bspr4, 16, 16, BENCH_PIX3, 0, 0, BENCH_TYPE3 );

// sprite motion state — file scope, kept off the small Spectrum stack
struct bench_sprite_s {
    uint8_t  x, y;
    int8_t   dx, dy;
    struct jsp_sprite_s *sp;
};

struct bench_sprite_s bench_sprites[ NUM_SPRITES ] = {
    {  20,  24,  3,  2, &bspr0 },
    { 120,  40, -2,  3, &bspr1 },
    { 180,  90,  2, -3, &bspr2 },
    {  70, 130, -3, -2, &bspr3 },
    { 200,  70,  2,  2, &bspr4 },
};

// loop counters / scratch — file scope per the CLAUDE.md guideline
uint16_t bench_i, bench_k;
uint8_t  bench_j;
uint16_t bench_t0;
uint8_t  bench_digits[ 5 ];

#ifdef BENCH_PROF
// Profile markers, hooked by address in tools/zx-bench-profile.jds.  The nop
// keeps them apart: z88dk aliases every ret-only function to one shared ret.
void bench_prof_iter( void ) __naked { __asm nop __endasm; __asm ret __endasm; }
void bench_prof_end( void )  __naked { __asm nop __endasm; __asm ret __endasm; }
#endif

// IM 2 (#8): JSP changes IY, and the ROM IM 1 ISR needs IY = 0x5C3A
// (doc/ENGINE.md).  The IM 2 ISR saves IY, loads 0x5C3A and calls the ROM ISR
// at 0x0038, so FRAMES still counts and each frame's ISR costs about the same
// as under IM 1.  Vector table: 257 bytes of 0xE7 at 0xE600 (I = 0xE6) and a
// JP to the ISR at 0xE7E7, in free RAM between the program and the JSP tables
// (0xE840).
#define IM2_TABLE           0xE600
#define IM2_VECTOR          0xE7
#define IM2_JP              0xE7E7

static void bench_isr( void ) __naked {
    __asm
    push iy
    ld iy, 0x5C3A
    call 0x0038         ; ROM IM 1 ISR: FRAMES++, keyboard scan; ends EI, RET
    pop iy
    ret
    __endasm;
}

// Install bench_isr in IM 2; call with interrupts disabled.
static void bench_im2_init( void ) {
    memset( (void *)IM2_TABLE, IM2_VECTOR, 257 );
    *( uint8_t * )IM2_JP = 0xC3;                        // JP bench_isr
    *( uint16_t * )( IM2_JP + 1 ) = (uint16_t)bench_isr;
    __asm
    ld a, 0xE6          ; I = IM2_TABLE >> 8
    ld i, a
    im 2
    __endasm;
}

// Read the low 16 bits of the ROM FRAMES counter atomically.
static uint16_t bench_frames( void ) {
    uint16_t f;
    intrinsic_di();
    f = *( volatile uint16_t * )FRAMES_ADDR;
    intrinsic_ei();
    return f;
}

// Print a NUL-terminated string to the magic port.
static void bench_puts( const char *s ) {
    while ( *s )
        z80_outp( MAGIC_PORT, (uint8_t)*s++ );
}

// Print a 16-bit value to the magic port as decimal ASCII, then newline.
static void bench_putnum( uint16_t v ) {
    uint8_t n = 0;
    if ( v == 0 )
        z80_outp( MAGIC_PORT, '0' );
    while ( v ) {
        bench_digits[ n++ ] = '0' + (uint8_t)( v % 10 );
        v /= 10;
    }
    while ( n )
        z80_outp( MAGIC_PORT, bench_digits[ --n ] );
    z80_outp( MAGIC_PORT, '\n' );
}

// Mark every screen cell dirty by setting the whole DTT bitmap.
static void bench_mark_all_dirty( void ) {
    for ( bench_j = 0; bench_j < 96; bench_j++ )
        jsp_dtt[ bench_j ] = 0xFF;
}

// Advance one sprite one step, bouncing inside the visible area.
static void bench_step_sprite( struct bench_sprite_s *s ) {
    if ( s->x + s->dx > 224 || s->x + s->dx < 4 )   s->dx = -s->dx;
    s->x += s->dx;
    if ( s->y + s->dy > 160 || s->y + s->dy < 4 )   s->dy = -s->dy;
    s->y += s->dy;
    jsp_move_sprite( s->sp, s->x, s->y );
}

void main( void ) {
    intrinsic_di();
    bench_im2_init();
    intrinsic_ei();
    zx_cls();
    jsp_init( NULL, 0x38 );

    // Each phase prints its result as soon as it finishes, so a run cut
    // short by --delayed-automatic-exit still yields partial data.

#ifndef BENCH_PROF
    // ---- A0: mark-dirty calibration (no redraw) ----
    bench_t0 = bench_frames();
    for ( bench_i = 0; bench_i < BENCH_FULL_REDRAWS; bench_i++ )
        bench_mark_all_dirty();
    bench_puts( "A0=" );
    bench_putnum( bench_frames() - bench_t0 );

    // ---- A: full-screen redraw ----
    bench_t0 = bench_frames();
    for ( bench_i = 0; bench_i < BENCH_FULL_REDRAWS; bench_i++ ) {
        bench_mark_all_dirty();
        jsp_redraw();
    }
    bench_puts( "A=" );
    bench_putnum( bench_frames() - bench_t0 );
#endif

    // ---- B: sprite move + redraw ----
    for ( bench_j = 0; bench_j < NUM_SPRITES; bench_j++ )
        jsp_draw_sprite( bench_sprites[ bench_j ].sp,
                         bench_sprites[ bench_j ].x,
                         bench_sprites[ bench_j ].y );
    jsp_redraw();

    bench_t0 = bench_frames();
#ifdef BENCH_PROF
    intrinsic_di();
#endif
    for ( bench_k = 0; bench_k < BENCH_SPRITE_FRAMES; bench_k++ ) {
#ifdef BENCH_PROF
        bench_prof_iter();
#endif
        for ( bench_j = 0; bench_j < NUM_SPRITES; bench_j++ )
            bench_step_sprite( &bench_sprites[ bench_j ] );
        jsp_redraw();
    }
#ifdef BENCH_PROF
    bench_prof_end();
#endif
    bench_puts( "B=" );
    bench_putnum( bench_frames() - bench_t0 );
    bench_puts( "END\n" );

    while ( 1 )
        ;
}
