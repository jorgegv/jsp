// Registry-size override test (jorgegv/jsp #1).
//
// Built with -DJSP_SPRITE_REGISTRY_SIZE=20 (see the Makefile): draws 20
// overlapping sprites whose footprints all span the same cell rows, so the
// covered-cell row sweep collects 20 sprites at once.  Every table sized by
// the registry must hold them all: a table still sized for 16 overflows.

#include <stdio.h>
#include <stdint.h>
#include <spectrum.h>

#include "jsp.h"

extern uint8_t test_sprite_mask2_pixels[];

#define NSPRITES JSP_SPRITE_REGISTRY_SIZE

static struct jsp_sprite_s test_pool[ NSPRITES ];

void main( void ) {
    uint8_t i, j;
    uint16_t character = 0x3d80;
    struct jsp_sprite_s *sp;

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
    jsp_sprite_pool_init( test_pool, NSPRITES );
    for ( i = 0; i < NSPRITES; i++ ) {
        sp = jsp_sprite_alloc( 2, 2 );
        sp->pixels = test_sprite_mask2_pixels;
        jsp_draw_sprite_mask2( sp, i * 12, 84 );
    }
    jsp_redraw();

    while ( 1 );
}
