// JSP-CPC default tile table UNIT TEST (host-side).
//
// On CPC, jsp_init_tile_table() (lib/jsp_tiles.c) must point entries 0 and
// 32-127 at jsp_blank_tile: 0x3D00 is the ZX ROM font, plain RAM on CPC (#7).
// This compiles lib/jsp_tiles.c for the host with the CPC target defined, stubs
// the few engine symbols it uses, and checks the table and what jsp_tile_put()
// draws for a default character.  Pure host C (cc), no emulator.
//
// Build/run:  make cpc-run-test TEST=tiles   (the cc line is in the Makefile)

#include <stdio.h>
#include <stdint.h>

#include "jsp.h"

#ifndef JSP_TARGET_CPC
#error "tile_defaults_test: define JSP_TARGET_CPC"
#endif

void jsp_init_tile_table( void );

// ---- stubs for the engine symbols lib/jsp_tiles.c uses -----------------------
uint8_t jsp_blank_tile[ JSP_CELL_BYTES ];
uint8_t jsp_bat[ JSP_GRID_CELLS ];
uint8_t *drawn_pix;

void jsp_draw_background_tile( uint8_t row, uint8_t col, uint8_t *pix ) {
    (void) row; (void) col;
    drawn_pix = pix;
}
void jsp_dtt_mark_dirty( uint8_t row, uint8_t col ) { (void) row; (void) col; }
void jsp_dtt_mark_rect( uint8_t r0, uint8_t c0, uint8_t r1, uint8_t c1 ) {
    (void) r0; (void) c0; (void) r1; (void) c1;
}

int main( void ) {
    int ch, fail = 0;

    jsp_init_tile_table();

    for ( ch = 0; ch < 128; ch++ ) {
        if ( ch != 0 && ch < 32 )
            continue;
        if ( jsp_tile_table[ch] != jsp_blank_tile ) {
            printf( "  FAIL: jsp_tile_table[%d] = %p, not jsp_blank_tile\n",
                    ch, (void *) jsp_tile_table[ch] );
            fail = 1;
        }
    }

    jsp_tile_put( 0, 0, 0, 'A' );
    if ( drawn_pix != jsp_blank_tile ) {
        printf( "  FAIL: jsp_tile_put( 'A' ) draws %p, not jsp_blank_tile\n",
                (void *) drawn_pix );
        fail = 1;
    }

    printf( "CPC default tile table: %s\n", fail ? "FAILURES" : "all blank, pass" );
    return fail;
}
