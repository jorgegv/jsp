// ZX aligned-row attribute regression test (jsp #5).
//
// A sprite whose ypos is a multiple of 8 spans exactly `rows` cell rows, so it
// must neither cover nor colour the cell row below its graphic
// (lib/zx/jsp_frame.asm: r1 = r0 + (yrot ? rows : rows-1), and the matching
// dirty marking in lib/zx/jsp_sprite_defer.asm).
//
// Background: ROM digits, attribute 0x38 (black ink on white paper).  Every
// sprite is coloured red ink (color_mask 0xF8 keeps paper/bright/flash), so a
// cell the engine wrongly treats as covered shows red digits instead of black.
// A correct frame shows black digits in the row right below each aligned
// sprite (rows 6, 6, 22 and 14 below), and red only under the y-shifted sprite,
// whose graphic really spills into its third row.
//
// Captured headless via JNEXT at frame 300; ref: tests/refs/zx/test_aligned_attr.png.

#include <stdint.h>
#include <spectrum.h>
#include <intrinsic.h>

#include "jsp.h"

extern uint8_t test_sprite_mask2_pixels[];

DEFINE_SPRITE( aa0, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( aa1, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( aa2, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( aa3, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( aa4, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );

#define NUM_SPRITES 5

static struct jsp_sprite_s *spr[ NUM_SPRITES ] = { &aa0, &aa1, &aa2, &aa3, &aa4 };

// initial positions: x aligned / x shifted / y shifted (control) / near the
// bottom / y shifted, moved to an aligned y below (old row must be repainted)
static uint8_t spr_x[ NUM_SPRITES ] = { 32, 83, 136, 200, 32 };
static uint8_t spr_y[ NUM_SPRITES ] = { 32, 32,  35, 160, 99 };

void main( void ) {
    uint8_t i, j;
    uint16_t character = 0x3d80;	// '0' at ROM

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

    // sprites drawn in the same frame as the full-screen background, so every
    // cell is dirty and only the sprite footprint decides what is coloured
    for ( i = 0; i < NUM_SPRITES; i++ ) {
        jsp_init_sprite( spr[ i ] );
        jsp_sprite_set_color( spr[ i ], INK_RED, 0xF8 );
        jsp_draw_sprite( spr[ i ], spr_x[ i ], spr_y[ i ] );
    }
    jsp_redraw();

    // y-shifted (rows 12..14 coloured) -> aligned at y=96 (rows 12..13): row 14
    // must go back to black ink
    jsp_move_sprite( &aa4, 32, 96 );
    jsp_redraw();

    for ( ;; ) ;
}
