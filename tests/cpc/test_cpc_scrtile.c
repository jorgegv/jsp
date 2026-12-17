// JSP-CPC regression test of the public jsp_draw_screen_tile() (stage C6).
//
// Nothing inside the library calls jsp_draw_screen_tile any more (MONO was its
// last caller, until stage C5), so only this test runs it.  Based on the C5
// reviewer's direct test.
//
// The screen is cleared through the library (blank background, jsp_redraw),
// then every cell of a checkerboard is drawn with jsp_draw_screen_tile: a
// cell's tile has line 0 all pen 1 and, on lines 1-7, the leftmost pixel of
// its first byte column pen 1, so each drawn cell shows a top bar and a left
// bar (a grid of "Г" marks).  The tile is column-major (byte column k's 8 lines
// at pix[ 8 * k .. 8 * k + 7 ]), so a blit that takes the columns or the lines
// in the wrong order, or misplaces a cell, shows in the screenshot.
//
// Built per mode token (-DCPC_MODE<N>) and cell model, see cpc-scrtile-check:
// the cell is 1, 2 or 4 bytes wide (Mode 2 / Mode 1 / Mode 0, pixel model;
// 1 in the byte model).  MONO draws on a Mode-1 screen and takes Mode-1 bytes
// here (jsp_draw_screen_tile copies the screen bytes as given).

#include <stdint.h>
#include "jsp.h"
#include "cpc_screen_base.h"

// pen-1 bytes of the mode: every pixel of a byte, and its leftmost pixel
#if defined(CPC_MODE0) || defined(CPC_MODE0_FAST) || defined(CPC_MODE0_IMASK)
  #define RMR_BYTE  0x8c
  #define PEN1_ALL  0xC0
#elif defined(CPC_MODE1) || defined(CPC_MODE1_FAST) || defined(CPC_MODE1_MONO) || defined(CPC_MODE1_IMASK)
  #define RMR_BYTE  0x8d
  #define PEN1_ALL  0xF0
#else
  #define RMR_BYTE  0x8e
  #define PEN1_ALL  0xFF
#endif
#define PEN1_LEFT   0x80

static uint8_t rmr_byte = RMR_BYTE;
static uint8_t tile_blank[ 32 ];        // the largest cell (pixel model Mode 0)
static uint8_t pix[ JSP_CELL_BYTES ];

// pen 0 black, pens 1..15 bright white, the mode, both ROMs off
static void cpc_setup( void ) {
    __asm
    di
    ld bc,0x7f00
    ld e,0
pal_loop:
    out (c),e
    ld d,0x54
    ld a,e
    or a
    jr z,pal_set
    ld d,0x4b
pal_set:
    out (c),d
    inc e
    ld a,e
    cp 16
    jr nz,pal_loop
    ld a,(_rmr_byte)
    out (c),a
    __endasm;
}

// loop counters at file scope (small stack)
static uint8_t r, c, k, n;

void main( void ) {
    cpc_setup();
    cpc_screen_base_setup();
    jsp_init( tile_blank, 0 );
    jsp_redraw();

    for ( k = 0; k < JSP_CELL_BYTES / 8; k++ )
        for ( n = 0; n < 8; n++ )
            pix[ 8 * k + n ] = ( n == 0 ) ? PEN1_ALL : ( k == 0 ? PEN1_LEFT : 0 );

    for ( r = 0; r < JSP_GRID_ROWS; r++ )
        for ( c = 0; c < JSP_GRID_COLS; c++ )
            if ( ( r + c ) & 1 )
                jsp_draw_screen_tile( r, c, pix );

    for ( ;; ) ;
}
