// Registry-size override test (jorgegv/jsp #1) and registry-full report (#2).
//
// Built with -DJSP_SPRITE_REGISTRY_SIZE=20 (see the Makefile): draws 20
// overlapping sprites whose footprints all span the same cell rows, so the
// sprite list of each of those rows holds 20 sprites at once.  Every table
// sized by the registry must hold them all: a table still sized for 16
// overflows.
//
// Then draws one sprite more than the registry holds: that draw must return
// 0 (and every earlier one nonzero).  The verdict is printed on row 22:
// "FULL REPORTED" passes, anything else fails the screenshot comparison.
//
// The row list must be sized by the registry (#9): 4 bytes per sprite plus
// its end marker.  A declared size smaller than that fails the build.  And
// the redraw must stay inside it: a canary byte is planted right after the
// list for the redraw (that byte belongs to whatever the linker put there,
// so it is saved and restored) and must be intact after it.  If not, row 23
// says "ROW LIST OVERRUN" and the screenshot comparison fails.

#include <stdio.h>
#include <stdint.h>
#include <spectrum.h>
#include <intrinsic.h>

#include "jsp.h"

extern uint8_t test_sprite_mask2_pixels[];

#define NSPRITES JSP_SPRITE_REGISTRY_SIZE

typedef char row_list_size_check[
    ( sizeof( jsp_zx_row_list ) >= 4 * ( NSPRITES + 1 ) ) ? 1 : -1 ];

// (the end marker of a list with one record too many would put 0x40, 0x60
// or 0x80 there in the rows of this test: the screen low byte of column 0)
//
// The canary sits in a byte that belongs to another object, the one the
// linker placed after jsp_zx_row_list (build/test_registry_limit.map; today
// the low byte of jsp_default_bg_tile, which jsp_redraw() does not touch:
// only jsp_init() and the tile calls use it).  That only
// works while jsp_redraw() neither reads nor writes that neighbour: a
// neighbour it writes makes this test fail with nothing wrong, and one it
// reads gets 0xA5 as input for that redraw (a garbage screen, not a verdict).
// If this test starts failing after a change in what is linked, look at the
// neighbour first.
#define CANARY 0xA5

static struct jsp_sprite_s test_pool[ NSPRITES + 1 ];
static struct jsp_rect      text_area = { 22, 0, 32, 2 };
static struct jsp_print_ctx ctx = JSP_PRINT_CTX_INIT( text_area, PAPER_WHITE | INK_BLACK );

void main( void ) {
    uint8_t i, j;
    uint16_t character = 0x3d80;
    struct jsp_sprite_s *sp;
    uint8_t all_in = 1;
    uint8_t *canary = jsp_zx_row_list + sizeof( jsp_zx_row_list );
    uint8_t saved, intact;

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

    // the redraw with NSPRITES sprites in the same rows, canary in place
    saved = *canary;
    *canary = CANARY;
    jsp_redraw();
    intact = ( *canary == CANARY );
    *canary = saved;

    if ( !intact ) {
        jsp_print_set_pos( &ctx, 23, 0 );
        jsp_print_string( &ctx, "ROW LIST OVERRUN" );
        jsp_redraw();
    }

    while ( 1 );
}
