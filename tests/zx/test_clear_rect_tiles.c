#include <stdio.h>
#include <stdint.h>
#include <spectrum.h>
#include <arch/z80.h>
#include <intrinsic.h>

#include "jsp.h"

// jsp_clear_rect() with JSP_RFLAG_TILE must take the tile for `ch` from the
// tile table, as jsp_tile_put() does (jorgegv/jsp#3).
//
// Expected screen, top to bottom (one band per clear, 4 rows each):
//   rows  0-3  : checkerboard tile registered at index 200, cyan paper
//   rows  5-8  : stripes tile registered over 'A' (65),     yellow paper
//   rows 10-13 : ch 0, default table   -> blank,            green paper
//   rows 15-18 : ch ' ', default table -> blank,            magenta paper
//   rows 20-21 : diagonal tile registered over ' ' (32),    red paper

uint8_t checker[8]  = { 0xAA, 0x55, 0xAA, 0x55, 0xAA, 0x55, 0xAA, 0x55 };
uint8_t stripes[8]  = { 0xFF, 0x00, 0xFF, 0x00, 0xFF, 0x00, 0xFF, 0x00 };
uint8_t diagonal[8] = { 0x80, 0x40, 0x20, 0x10, 0x08, 0x04, 0x02, 0x01 };

struct jsp_rect r_idx200  = {  0, 2, 28, 4 };
struct jsp_rect r_idx_a   = {  5, 2, 28, 4 };
struct jsp_rect r_idx0    = { 10, 2, 28, 4 };
struct jsp_rect r_space   = { 15, 2, 28, 4 };
struct jsp_rect r_custsp  = { 20, 2, 28, 2 };

void main( void ) {
    intrinsic_di();     // the ROM IM 1 ISR needs IY = 0x5C3A, JSP changes IY (doc/ENGINE.md)
    zx_cls();
    jsp_init( NULL, PAPER_BLACK | INK_WHITE );

    jsp_tile_register( 200, checker );
    jsp_tile_register( 'A', stripes );

    jsp_clear_rect( &r_idx200, PAPER_CYAN    | INK_BLACK, 200, JSP_RFLAG_TILE | JSP_RFLAG_COLOUR );
    jsp_clear_rect( &r_idx_a,  PAPER_YELLOW  | INK_BLACK, 'A', JSP_RFLAG_TILE | JSP_RFLAG_COLOUR );
    jsp_clear_rect( &r_idx0,   PAPER_GREEN   | INK_BLACK, 0,   JSP_RFLAG_TILE | JSP_RFLAG_COLOUR );
    jsp_clear_rect( &r_space,  PAPER_MAGENTA | INK_BLACK, ' ', JSP_RFLAG_TILE | JSP_RFLAG_COLOUR );

    // a custom ' ' glyph must be honoured too
    jsp_tile_register( ' ', diagonal );
    jsp_clear_rect( &r_custsp, PAPER_RED     | INK_WHITE, ' ', JSP_RFLAG_TILE | JSP_RFLAG_COLOUR );

    jsp_redraw();
    while ( 1 );
}
