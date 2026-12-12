// ZX sprite clip-rect regression test (jsp #4).
//
// Sprites wholly inside, crossing and outside one clip rect.  The per-frame
// precompute (lib/zx/jsp_frame.asm) drops the clip of a sprite whose footprint
// lies wholly inside its rect, so the per-cell clip test only runs for sprites
// that cross it; the screen must be the same as with the per-cell test always
// on.  Each crossing sprite crosses an edge by exactly one cell (an aligned
// position one cell out, or only the pixel-shift spill of a sprite whose
// aligned footprint would touch the edge), so an off-by-one in the inside test
// draws a spill cell outside the rect and the screenshot differs.
//
// Background: ROM digits, attribute 0x38; the sprites are coloured red ink, so
// clipping shows in the attributes as well as in the pixels.  Two sprites sweep
// across the right and bottom edges one pixel per frame first, switching
// between inside (clip dropped) and crossing (clip kept), and stop crossing.
// Then jsp_apply_sprite_color runs on every sprite and must not ink a cell
// outside the rect (jsp #20).
//
// Captured headless via JNEXT at frame 300; ref: tests/refs/zx/test_sprite_clip.png
// (taken with the per-cell clip test on for every clipped sprite).

#include <stdint.h>
#include <spectrum.h>
#include <intrinsic.h>

#include "jsp.h"

extern uint8_t test_sprite_mask2_pixels[];

// rows 4..19, cols 4..27
static struct jsp_rect clip_rect = { 4, 4, 24, 16 };	// row, col, width, height

DEFINE_SPRITE( cs0, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( cs1, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( cs2, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( cs3, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( cs4, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( cs5, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( cs6, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( cs7, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( cs8, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( cs9, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( cs10, 16, 16, test_sprite_mask2_pixels, 0, 0, JSP_TYPE_MASK2 );

#define NUM_SPRITES 11

static struct jsp_sprite_s *spr[ NUM_SPRITES ] = {
    &cs0, &cs1, &cs2, &cs3, &cs4, &cs5, &cs6, &cs7, &cs8, &cs9, &cs10 };

static uint8_t spr_x[ NUM_SPRITES ] = {
    100,	// cs0  inside, shifted both ways          r 9..11  c 12..14
    208,	// cs1  inside, touching the right edge    r 8..9   c 26..27
    209,	// cs2  right edge: spill only             r 11..12 c 26..28
     64,	// cs3  inside, touching the bottom edge   r 18..19 c 8..9
    120,	// cs4  bottom edge: spill only            r 18..20 c 15..16
     32,	// cs5  inside, touching top-left corner   r 4..5   c 4..5
     28,	// cs6  left edge, shifted                 r 15..16 c 3..5
    152,	// cs7  top edge, aligned one cell out     r 3..4   c 19..20
      8,	// cs8  wholly outside                     r 22..23 c 1..2
    190,	// cs9  sweeps right across the right edge
    176,	// cs10 sweeps down across the bottom edge
};
static uint8_t spr_y[ NUM_SPRITES ] = {
     77, 64, 88, 144, 145, 32, 120, 24, 176, 40, 123 };

uint8_t frame;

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

    for ( i = 0; i < NUM_SPRITES; i++ ) {
        jsp_init_sprite( spr[ i ] );
        jsp_sprite_set_color( spr[ i ], INK_RED, 0xF8 );
        jsp_sprite_set_clip( spr[ i ], &clip_rect );
        jsp_draw_sprite( spr[ i ], spr_x[ i ], spr_y[ i ] );
    }
    jsp_redraw();

    // cs9: x 191..213 (c1 25..27 inside, 28 from x=209: spill crossing);
    // cs10: y 124..146 (r1 17..19 inside, 20 from y=145: spill crossing)
    for ( frame = 1; frame < 24; frame++ ) {
        jsp_move_sprite( &cs9, (uint8_t)( 190 + frame ), 40 );
        jsp_move_sprite( &cs10, 176, (uint8_t)( 123 + frame ) );
        jsp_redraw();
    }

    // jsp #20: jsp_apply_sprite_color colours only the cells inside the clip
    // rect, as the redraw does: it rewrites the inside cells with the colour
    // the redraw gave them and leaves the outside cells alone, so the screen
    // must not change.
    for ( i = 0; i < NUM_SPRITES; i++ )
        jsp_apply_sprite_color( spr[ i ] );

    for ( ;; ) ;
}
