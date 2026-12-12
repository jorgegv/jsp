// Registry-size override test (jorgegv/jsp #1) and registry-full report (#2).
//
// Built with -DJSP_SPRITE_REGISTRY_SIZE=20 (see the Makefile): draws 20
// overlapping sprites whose footprints all span the same cell rows, so the
// covered-cell row sweep collects 20 sprites at once.  Every table sized by
// the registry must hold them all: a table still sized for 16 overflows.
//
// Then draws one sprite more than the registry holds: that draw must return
// 0 (and every earlier one nonzero).  The verdict is printed on row 22:
// "FULL REPORTED" passes, anything else fails the screenshot comparison.
//
// The row sweep must have used the registry-sized jsp_cc_row_active[] (#9):
// after the redraw it holds the sweep set of the last covered row, which all
// NSPRITES span, so entry i must point at jsp_frame_sprites[i].  If not (e.g.
// the asm fills a fixed table of its own again), row 23 says "ROW SWEEP
// TABLE SHORT" and the screenshot comparison fails.  A declared size smaller
// than the registry fails the build.

#include <stdio.h>
#include <stdint.h>
#include <spectrum.h>
#include <intrinsic.h>

#include "jsp.h"

extern uint8_t test_sprite_mask2_pixels[];

#define NSPRITES JSP_SPRITE_REGISTRY_SIZE

typedef char row_sweep_table_size_check[
    ( sizeof( jsp_cc_row_active ) / sizeof( jsp_cc_row_active[0] ) >= NSPRITES ) ? 1 : -1 ];

static struct jsp_sprite_s test_pool[ NSPRITES + 1 ];
static struct jsp_rect      text_area = { 22, 0, 32, 2 };
static struct jsp_print_ctx ctx = JSP_PRINT_CTX_INIT( text_area, PAPER_WHITE | INK_BLACK );

void main( void ) {
    uint8_t i, j;
    uint16_t character = 0x3d80;
    struct jsp_sprite_s *sp;
    uint8_t all_in = 1;

    intrinsic_di();     // the ROM IM 1 ISR needs IY = 0x5C3A, JSP changes IY (doc/ENGINE.md)
    zx_cls();
    jsp_init( NULL, 0x38 );

    // fill background with ROM font chars
    for ( i = 0; i < 24; i++ ) {
        for ( j = 0; j < 32; j++ ) {
            jsp_draw_background_tile( i, j, (void *)character );
            character += 8;
            if ( character == 0x3dd0 ) character = 0x3d80;
        }
    }

    // NSPRITES sprites in one band of rows, 12 px apart (they overlap)
    jsp_sprite_pool_init( test_pool, NSPRITES + 1 );
    for ( i = 0; i < NSPRITES; i++ ) {
        sp = jsp_sprite_alloc( 2, 2 );
        sp->pixels = test_sprite_mask2_pixels;
        if ( !jsp_draw_sprite_mask2( sp, i * 12, 84 ) )
            all_in = 0;
    }

    // one more than the registry holds: must be reported, and not drawn
    sp = jsp_sprite_alloc( 2, 2 );
    sp->pixels = test_sprite_mask2_pixels;
    jsp_print_set_pos( &ctx, 22, 0 );
    if ( all_in && !jsp_draw_sprite_mask2( sp, 120, 16 ) )
        jsp_print_string( &ctx, "FULL REPORTED" );
    else
        jsp_print_string( &ctx, "FULL NOT REPORTED" );
    jsp_redraw();

    for ( i = 0; i < NSPRITES; i++ )
        if ( jsp_cc_row_active[ i ] != &jsp_frame_sprites[ i ] ) {
            jsp_print_set_pos( &ctx, 23, 0 );
            jsp_print_string( &ctx, "ROW SWEEP TABLE SHORT" );
            jsp_redraw();
            break;
        }

    while ( 1 );
}
