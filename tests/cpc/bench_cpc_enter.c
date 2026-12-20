// bench_cpc_enter — cost of a screen enter, in exact T-states, under z88dk-ticks
// (make cpc-bench-enter MODE=<token> JSP_CELL_MODEL=pixel|byte).
//
// The CPC counterpart of tests/zx/bench_enter.c: a screen enter as RAGE1 does
// it, jsp_clear_rect() on the game area, a jsp_tile_put() per cell, then the
// jsp_redraw() that paints it all.  The game area is the whole cell grid
// (JSP_GRID_ROWS x JSP_GRID_COLS); every cell gets one of four tiles.  Built
// with tests/cpc/ticks_crt0.asm, interrupts disabled; the phases are delimited
// by the marker functions, given to z88dk-ticks as -start / -end:
//
//   enter_m0 .. enter_m1   jsp_clear_rect
//   enter_m1 .. enter_m2   jsp_tile_put of every cell
//   enter_m2 .. enter_m3   jsp_redraw
//
// Only the second (measured) enter is between the markers: the first one
// draws the "previous" screen.

#include <stdint.h>

#include "jsp.h"

// four tiles of a whole cell each (their contents do not change the timing)
uint8_t tile0[ JSP_CELL_BYTES ];
uint8_t tile1[ JSP_CELL_BYTES ];
uint8_t tile2[ JSP_CELL_BYTES ];
uint8_t tile3[ JSP_CELL_BYTES ];
uint8_t *tiles[4] = { tile0, tile1, tile2, tile3 };

struct jsp_rect game_area = { 0, 0, JSP_GRID_COLS, JSP_GRID_ROWS };

// file scope per the CLAUDE.md guideline
uint8_t bench_r, bench_c, bench_n;

// Phase markers.  The nop keeps them apart: z88dk aliases every ret-only
// function to one shared ret.
void enter_m0( void ) __naked { __asm nop __endasm; __asm ret __endasm; }
void enter_m1( void ) __naked { __asm nop __endasm; __asm ret __endasm; }
void enter_m2( void ) __naked { __asm nop __endasm; __asm ret __endasm; }
void enter_m3( void ) __naked { __asm nop __endasm; __asm ret __endasm; }
void enter_nop( void ) __naked { __asm nop __endasm; __asm nop __endasm; __asm ret __endasm; }

static void screen_enter( uint8_t seed ) __z88dk_fastcall {
    jsp_clear_rect( &game_area, 0, ' ', JSP_RFLAG_TILE | JSP_RFLAG_COLOUR );
    if ( seed == 0 ) enter_m1(); else enter_nop();
    for ( bench_r = 0; bench_r < JSP_GRID_ROWS; bench_r++ )
        for ( bench_c = 0; bench_c < JSP_GRID_COLS; bench_c++ ) {
            bench_n = ( bench_r + bench_c + seed ) & 3;
            jsp_tile_put( bench_r, bench_c, bench_n, (uint16_t)tiles[ bench_n ] );
        }
    if ( seed == 0 ) enter_m2(); else enter_nop();
    jsp_redraw();
}

void main( void ) {
    for ( bench_n = 0; bench_n < JSP_CELL_BYTES; bench_n++ ) {
        tile0[ bench_n ] = 0xAA;
        tile1[ bench_n ] = bench_n;
        tile2[ bench_n ] = 0x3C;
        tile3[ bench_n ] = 0x81 ^ bench_n;
    }
    jsp_init( 0, 0 );
    jsp_redraw();

    screen_enter( 1 );  // warm-up: the screen of the "previous" enter
    enter_m0();
    screen_enter( 0 );  // measured
    enter_m3();
}
