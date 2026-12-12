// ZX attribute bounds regression test (jsp #21).
//
// jsp_apply_sprite_color must write only attribute RAM cells of the screen
// (rows 0-23, columns 0-31, 0x5800-0x5AFF).  Three red-ink sprites reach past
// the right edge, the bottom edge and the bottom-right corner:
//
//   s0  x 250 y 100   rows 12..14, cols 31..33
//   s1  x 100 y 186   rows 23..25, cols 12..14
//   s2  x 250 y 186   rows 23..25, cols 31..33
//
// Only their on-screen cells may turn red: rows 12-14 and 23 of column 31 and
// row 23 of columns 12-14.  A column past 31 would wrap into column 0-1 of the
// next row (red digits at rows 13-15, columns 0-1); a row past 23 would write
// 0x5B00 onwards.  The 256 bytes after the attribute area (0x5B00-0x5BFF, the
// 48K printer buffer) are filled with a guard value first and checked after:
// row 0 is painted green paper if they are unchanged, red paper if not.
//
// The sprites are never drawn: jsp_apply_sprite_color reads only their
// position, size and colour.
//
// Captured headless via JNEXT at frame 300; ref: tests/refs/zx/test_attr_bounds.png.

#include <stdint.h>
#include <spectrum.h>
#include <intrinsic.h>

#include "jsp.h"

DEFINE_SPRITE( s0, 16, 16, NULL, 250, 100, JSP_TYPE_MASK2 );
DEFINE_SPRITE( s1, 16, 16, NULL, 100, 186, JSP_TYPE_MASK2 );
DEFINE_SPRITE( s2, 16, 16, NULL, 250, 186, JSP_TYPE_MASK2 );

#define NUM_SPRITES 3

static struct jsp_sprite_s *spr[ NUM_SPRITES ] = { &s0, &s1, &s2 };

#define GUARD		0xA5
#define GUARD_START	( (uint8_t *)0x5B00 )
#define GUARD_SIZE	256

void main( void ) {
    uint8_t i, j, ok, row0;
    uint16_t character = 0x3d80;	// '0' at ROM
    uint8_t *p;

    intrinsic_di();     // the ROM IM 1 ISR needs IY = 0x5C3A, JSP changes IY (doc/ENGINE.md)
    zx_cls();
    jsp_init( NULL, 0x38 );

    for ( i = 0; i < 24; i++ ) {
        for ( j = 0; j < 32; j++ ) {
            jsp_draw_background_tile( i, j, (void *)character );
            character += 8;
            if ( character == 0x3dd0 )
                character = 0x3d80;
        }
    }
    jsp_redraw();

    p = GUARD_START;
    for ( i = 0; i < GUARD_SIZE - 1; i++ )
        *p++ = GUARD;
    *p = GUARD;

    for ( i = 0; i < NUM_SPRITES; i++ ) {
        jsp_sprite_set_color( spr[ i ], INK_RED, 0xF8 );
        jsp_apply_sprite_color( spr[ i ] );
    }

    ok = 1;
    p = GUARD_START;
    for ( i = 0; i < GUARD_SIZE - 1; i++ )
        if ( *p++ != GUARD )
            ok = 0;
    if ( *p != GUARD )
        ok = 0;

    row0 = ok ? PAPER_GREEN : PAPER_RED;
    p = (uint8_t *)0x5800;
    for ( j = 0; j < 32; j++ )
        *p++ = row0;

    for ( ;; ) ;
}
