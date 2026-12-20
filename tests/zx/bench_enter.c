// bench_enter — cost of a screen enter, in exact T-states (make zx-bench-enter).
//
// A screen enter as RAGE1 does it: jsp_clear_rect() on the game area, then a
// jsp_tile_put() per cell, then the jsp_redraw() that paints it all.  Here the
// game area is the whole screen (32 x 24 cells), every cell gets a tile pointer
// (one of four) and an attribute.  Interrupts are disabled; the phases are
// delimited by calls to empty marker functions, hooked by
// tools/zx-bench-enter.jds, which prints the T-states of each phase:
//
//   enter_m0 .. enter_m1   jsp_clear_rect (tile + colour)
//   enter_m1 .. enter_m2   768 x jsp_tile_put
//   enter_m2 .. enter_m3   jsp_redraw
//
// The enter is run once before the measured one, so the measured one starts
// from a screen that is already drawn, as a game's next screen does.

#include <stdint.h>
#include <spectrum.h>
#include <intrinsic.h>

#include "jsp.h"

#pragma output REGISTER_SP = 0xE600

uint8_t tile0[8] = { 0xAA, 0x55, 0xAA, 0x55, 0xAA, 0x55, 0xAA, 0x55 };
uint8_t tile1[8] = { 0xFF, 0x81, 0x81, 0x81, 0x81, 0x81, 0x81, 0xFF };
uint8_t tile2[8] = { 0x00, 0x3C, 0x42, 0x42, 0x42, 0x42, 0x3C, 0x00 };
uint8_t tile3[8] = { 0x80, 0x40, 0x20, 0x10, 0x08, 0x04, 0x02, 0x01 };
uint8_t *tiles[4] = { tile0, tile1, tile2, tile3 };

struct jsp_rect game_area = { 0, 0, JSP_GRID_COLS, JSP_GRID_ROWS };

// file scope per the CLAUDE.md guideline
uint8_t bench_r, bench_c, bench_n;

// Phase markers, hooked by address.  The nop keeps them apart: z88dk aliases
// every ret-only function to one shared ret.
void enter_m0( void ) __naked { __asm nop __endasm; __asm ret __endasm; }
void enter_m1( void ) __naked { __asm nop __endasm; __asm ret __endasm; }
void enter_m2( void ) __naked { __asm nop __endasm; __asm ret __endasm; }
void enter_m3( void ) __naked { __asm nop __endasm; __asm ret __endasm; }
void enter_end( void ) __naked { __asm nop __endasm; __asm ret __endasm; }

static void screen_enter( uint8_t seed ) __z88dk_fastcall {
    enter_m0();
    jsp_clear_rect( &game_area, PAPER_BLACK | INK_WHITE, ' ',
                    JSP_RFLAG_TILE | JSP_RFLAG_COLOUR );
    enter_m1();
    for ( bench_r = 0; bench_r < JSP_GRID_ROWS; bench_r++ )
        for ( bench_c = 0; bench_c < JSP_GRID_COLS; bench_c++ ) {
            bench_n = ( bench_r + bench_c + seed ) & 3;
            jsp_tile_put( bench_r, bench_c, ( bench_n << 3 ) | INK_WHITE,
                          (uint16_t)tiles[ bench_n ] );
        }
    enter_m2();
    jsp_redraw();
    enter_m3();
}

void main( void ) {
    intrinsic_di();     // the ROM IM 1 ISR needs IY = 0x5C3A, JSP changes IY (doc/ENGINE.md)
    zx_cls();
    jsp_init( NULL, PAPER_BLACK | INK_WHITE );
    jsp_redraw();

    screen_enter( 1 );  // warm-up: the screen of the "previous" enter
    screen_enter( 0 );  // measured (the script reports the last enter)
    enter_end();
    while ( 1 )
        ;
}
