#include <stdint.h>

#include "jsp.h"

#ifdef JSP_TARGET_ZX
extern uint8_t jsp_bat[];
#endif
extern uint8_t jsp_blank_tile[];

///////////////////////////////////////////////////////////
// Tile table (256-entry pointer table)
///////////////////////////////////////////////////////////

// 256-entry tile table; jsp_init pre-fills entries 0 and ' ' with a blank
// cell, and 33-127 with the ZX ROM font on ZX or the blank cell on CPC.
uint8_t *jsp_tile_table[256];

// Initialise tile table: on ZX, entries 32-127 point to the ZX Spectrum ROM
// font; on CPC there is no font in a CPC cell format (0x3D00 is plain RAM), so
// they point to the blank cell and a program registers its own font/tiles.
// 0 and ' ' point to the blank cell (a whole JSP_CELL_BYTES wide on every
// platform), so jsp_clear_rect() with either of them clears to blank by default.
void jsp_init_tile_table( void ) {
    uint8_t ch;
    for ( ch = 32; ch < 128; ch++ )
#ifdef JSP_TARGET_ZX
        jsp_tile_table[ch] = (uint8_t *)( 0x3D00 + (uint16_t)(ch - 32) * 8 );
#else
        jsp_tile_table[ch] = jsp_blank_tile;
#endif
    jsp_tile_table[0] = jsp_tile_table[' '] = jsp_blank_tile;
}

// Register 8-byte tile graphic at 1-byte index (equivalent to sp1_TileEntry).
void jsp_tile_register( uint8_t idx, uint8_t *gfx_ptr ) {
    jsp_tile_table[idx] = gfx_ptr;
}

// Draw tile at (row, col) with colour attribute.
//   tile < 256  : look up via jsp_tile_table
//   tile >= 256 : treat as direct 8-byte graphic pointer
// Deferred: stores pixels in BTT and the attribute in BAT, marks the cell
// dirty.  jsp_redraw() paints both — no immediate screen writes.
void jsp_tile_put( uint8_t row, uint8_t col, uint8_t attr, uint16_t tile ) {
    uint8_t  *pix;
#ifdef JSP_TARGET_ZX
    uint16_t  idx = JSP_CELL_INDEX( row, col );
#endif

    if ( tile < 256 )
        pix = jsp_tile_table[(uint8_t)tile];
    else
        pix = (uint8_t *)tile;

#ifdef JSP_TARGET_ZX
    jsp_bat[idx] = attr;
#else
    (void) attr;                        // no attributes on the CPC
#endif
    jsp_draw_background_tile( row, col, pix );  // updates BTT, marks dirty
}

///////////////////////////////////////////////////////////
// Rectangle clear
///////////////////////////////////////////////////////////

// Deferred clear: updates BTT / BAT and marks cells dirty; jsp_redraw()
// performs the actual screen drawing.  The tile for `ch` comes from
// jsp_tile_table, as in jsp_tile_put() (and SP1's sp1_ClearRect).
void jsp_clear_rect( struct jsp_rect *rect, uint8_t attr,
                     uint8_t ch, uint8_t flags ) {
    uint8_t r, c;
    uint8_t *tile_ptr = jsp_tile_table[ch];

#ifndef JSP_TARGET_ZX
    (void) attr;                        // no attributes on the CPC
#endif
    for ( r = rect->row; r < rect->row + rect->height; r++ ) {
        for ( c = rect->col; c < rect->col + rect->width; c++ ) {
#ifdef JSP_TARGET_ZX
            uint16_t idx = JSP_CELL_INDEX( r, c );
            if ( flags & JSP_RFLAG_COLOUR )
                jsp_bat[idx] = attr;
#endif
            if ( flags & JSP_RFLAG_TILE ) {
                jsp_draw_background_tile( r, c, tile_ptr );  // marks dirty
            } else if ( flags & JSP_RFLAG_COLOUR ) {
                // colour-only: still needs a redraw to push the attribute
                jsp_dtt_mark_dirty( r, c );
            }
        }
    }
}

///////////////////////////////////////////////////////////
// Rectangle invalidation
///////////////////////////////////////////////////////////

void jsp_invalidate_rect( struct jsp_rect *rect ) __z88dk_fastcall {
    jsp_dtt_mark_rect( rect->row, rect->col,
                       rect->row + rect->height - 1,
                       rect->col + rect->width  - 1 );
}
