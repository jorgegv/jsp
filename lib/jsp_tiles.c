#include <stdint.h>

#include "jsp.h"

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

// jsp_tile_put(): draw tile at (row, col) with colour attribute (tile < 256: a
// jsp_tile_table index, else a graphic pointer; deferred: BTT, BAT on the ZX,
// FTT and DTT only) and jsp_clear_rect() (deferred clear of a rectangle, the
// tile for `ch` from jsp_tile_table) are in lib/jsp_bgtile.asm

///////////////////////////////////////////////////////////
// Rectangle invalidation
///////////////////////////////////////////////////////////

void jsp_invalidate_rect( struct jsp_rect *rect ) __z88dk_fastcall {
    jsp_dtt_mark_rect( rect->row, rect->col,
                       rect->row + rect->height - 1,
                       rect->col + rect->width  - 1 );
}
