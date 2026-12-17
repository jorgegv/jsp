// JSP-CPC frame clip regression test (#4, #12).
//
// Guards the "NULL frame clip when the footprint lies wholly inside the clip
// rect" shortcut in lib/cpc/jsp_frame.asm: the rect is in cells and c0/c1 are
// byte columns, so the inside test must shift them by JSP_GEOM_CELLSHIFT
// (pixel-cell model; 0 in the byte-cell model) and MONO doubles the width.
// LOAD sprites inside, crossing (by one cell or by the shift spill only) and
// outside one clip rect, plus two sprites sweeping across the right and bottom
// edges.  The screen must be the one per-cell clipping gives (pre-#4 output).
//
// Built per mode (0, 1_mono) in both cell models, which give identical screens:
//   make cpc-clip-check   (compares against tests/refs/cpc/clip/)

#include <stdint.h>
#include "jsp.h"
#include "cpc_screen_base.h"

// The sprite is 16x16 px in every mode (DEFINE_SPRITE derives rows/cols); only
// the LOAD asset encoding differs per mode.
#if defined(CPC_MODE0) || defined(CPC_MODE0_FAST)
  extern uint8_t test_sprite_load1_m0_pixels[];
  #define LOAD_PIX   test_sprite_load1_m0_pixels    // Mode-0 re-encoded ball
#elif ( defined(CPC_MODE1) || defined(CPC_MODE1_FAST) ) && !defined(CPC_MODE1_MONO)
  extern uint8_t test_sprite_load1_m1_pixels[];
  #define LOAD_PIX   test_sprite_load1_m1_pixels    // Mode-1 two-nibble-plane ball
#else   /* CPC_MODE2 / CPC_MODE2_FAST / CPC_MODE1_MONO: plain 1bpp */
  extern uint8_t test_sprite_load1_pixels[];
  #define LOAD_PIX   test_sprite_load1_pixels       // 1bpp (Mode-2 format) ball
#endif

// Lit background tile: a whole cell of set pixels (read as JSP_CELL_BYTES; 32 is
// the largest cell — pixel-cell Mode 0 — and covers every mode/model).
static uint8_t lit_tile[ 32 ];

// RMR per mode (mode bits + both ROMs off, 0x8C/0x8D/0x8E); pen0 = black,
// pens 1..15 = white, so lit bg (high pens) is white and an erased cell (pen0)
// is a black gap — maximum contrast for the artifact.
#if defined(CPC_MODE0) || defined(CPC_MODE0_FAST)
  #define RMR_BYTE 0x8c
#elif defined(CPC_MODE1) || defined(CPC_MODE1_FAST) || defined(CPC_MODE1_MONO)
  #define RMR_BYTE 0x8d
#else
  #define RMR_BYTE 0x8e
#endif

static uint8_t rmr_byte = RMR_BYTE;

static void cpc_setup( void ) {
    __asm
    di
    ld bc,0x7f00
    ld e,0                  ; pen index 0..15
pal_loop:
    out (c),e
    ld a,0x54               ; default = black (pen 0)
    ld d,a
    ld a,e
    or a
    jr z,pal_set            ; pen 0 -> black
    ld d,0x4b               ; pens 1..15 -> bright white
pal_set:
    ld a,d
    out (c),a
    inc e
    ld a,e
    cp 16
    jr nz,pal_loop
    ld bc,0x7f00
    ld a,(_rmr_byte)
    out (c),a
    __endasm;
}

#define CELLPX  ( 80 * JSP_PPB / JSP_GRID_COLS )   // cell width in pixels
#define RC0     ( JSP_GRID_COLS / 4 )
#define RCW     ( JSP_GRID_COLS / 2 )
static struct jsp_rect clip_rect = { 4, RC0, RCW, 16 };   // rows 4..19
#define LX      ( (uint16_t)RC0 * CELLPX )               // left edge px
#define RX      ( (uint16_t)( RC0 + RCW ) * CELLPX )     // right edge px (first outside)
#define RW      ( RX - LX )
// Left of the rect, its rows inside: its byte columns c0/c1 lie in the rect's
// cell range when not shifted to cells, so a missing shift draws it.
#if defined(CPC_MODE0) || defined(CPC_MODE0_FAST)
  #define LOX     10
#else
  #define LOX     48
#endif

#define NUM_SPRITES 12
DEFINE_SPRITE( c0, 16, 16, LOAD_PIX, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( c1, 16, 16, LOAD_PIX, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( c2, 16, 16, LOAD_PIX, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( c3, 16, 16, LOAD_PIX, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( c4, 16, 16, LOAD_PIX, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( c5, 16, 16, LOAD_PIX, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( c6, 16, 16, LOAD_PIX, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( c7, 16, 16, LOAD_PIX, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( c8, 16, 16, LOAD_PIX, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( c9, 16, 16, LOAD_PIX, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( c10, 16, 16, LOAD_PIX, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( c11, 16, 16, LOAD_PIX, 0, 0, JSP_TYPE_LOAD1 );
static struct jsp_sprite_s *spr[ NUM_SPRITES ] = { &c0,&c1,&c2,&c3,&c4,&c5,&c6,&c7,&c8,&c9,&c10,&c11 };
static uint16_t sx[ NUM_SPRITES ];
static uint8_t  sy[ NUM_SPRITES ];
uint8_t frame;

void main( void ) {
    uint8_t r, c;

    cpc_setup();
    cpc_screen_base_setup();
    for ( r = 0; r < 32; r++ )
        lit_tile[ r ] = 0xFF;
    jsp_init( lit_tile, 0 );
    for ( r = 0; r < JSP_GRID_ROWS; r++ )
        for ( c = 0; c < JSP_GRID_COLS; c++ )
            jsp_draw_background_tile( r, c, lit_tile );

    sx[0] = LX + RW/2 - 7;     sy[0] = 77;      // inside, shifted
    sx[1] = RX - 16;      sy[1] = 64;      // inside, touching the right edge
    sx[2] = RX - 15;      sy[2] = 88;      // right edge: spill only
    sx[3] = LX + 8;       sy[3] = 144;     // inside, touching the bottom edge
    sx[4] = LX + RW/2;     sy[4] = 145;     // bottom edge: spill only
    sx[5] = LX;           sy[5] = 32;      // inside, touching top-left corner
    sx[6] = LX - 1;       sy[6] = 120;     // left edge: spill only
    sx[7] = LX + RW/2;     sy[7] = 24;      // top edge, aligned one cell out
    sx[8] = 0;            sy[8] = 176;     // wholly outside
    sx[9] = RX - 40;      sy[9] = 40;      // sweeps right across the right edge
    sx[10] = LX + RW/4;    sy[10] = 123;    // sweeps down across the bottom edge
    sx[11] = LOX;         sy[11] = 96;     // outside, left of the rect, rows inside

    for ( r = 0; r < NUM_SPRITES; r++ ) {
        jsp_sprite_set_clip( spr[ r ], &clip_rect );
        jsp_draw_sprite( spr[ r ], sx[ r ], sy[ r ] );
    }
    jsp_redraw();

    for ( frame = 1; frame < 30; frame++ ) {
        jsp_move_sprite( &c9, sx[9] + frame, 40 );
        jsp_move_sprite( &c10, sx[10], (uint8_t)( 123 + frame ) );
        jsp_redraw();
    }

    for ( ;; ) ;
}
