// test_rect_equiv — the bulk jsp_clear_rect and the one-pass jsp_tile_put /
// jsp_draw_background_tile leave exactly the state the per-cell C code left
// (jorgegv/jsp#33).  One source for both platforms (make zx-rect-equiv,
// make cpc-rect-equiv).
//
// Each trial starts from a PRNG state of the tables (BTT entries from a small
// tile set, FTT bits, BAT bytes on the ZX), paints it with a full redraw, then
// sets PRNG DTT bits.  It runs a PRNG list of operations (clear rects of every
// size and flag combination inside the grid, tile puts by table index and by
// pointer, background tile draws and deletes) once with the reference code
// below (the former per-cell C: one jsp_ftt_mark_bg + jsp_dtt_mark_dirty per
// cell) and once with the library, from the same start, and compares:
//   - the BTT, DTT, FTT (and BAT) contents after the operations;
//   - a hash of the screen after the jsp_redraw() that follows them.
// Output, one line: "RECTEQ PASS trials=<n> ops=<n>" or "RECTEQ FAIL trial=<n> <what>".
// ZX: on the JNEXT magic port (0xFF); CPC: on the z88dk-ticks character port (35).

#include <stdint.h>
#include <string.h>

#include "jsp.h"

#ifdef JSP_TARGET_ZX
#include <spectrum.h>
#include <intrinsic.h>
#pragma output REGISTER_SP = 0xE600
#define SCREEN_START    ( (uint8_t *)0x4000 )
#define SCREEN_BYTES    6912
#define OUT_PORT        0xFF
#define TRIALS          60
#else
#define SCREEN_START    ( (uint8_t *)JSP_CPC_SCREEN_BASE )
#define SCREEN_BYTES    0x4000
#define OUT_PORT        35
#define TRIALS          40
#endif

#define OPS_MAX         6
#define BTT_BYTES       ( JSP_GRID_CELLS * 2 )

uint8_t tile0[ JSP_CELL_BYTES ];
uint8_t tile1[ JSP_CELL_BYTES ];
uint8_t tile2[ JSP_CELL_BYTES ];
uint8_t tile3[ JSP_CELL_BYTES ];
uint8_t *tiles[4] = { tile0, tile1, tile2, tile3 };

// table snapshots: s0 = the trial's start, sref = after the reference ops
uint8_t s0_btt[ BTT_BYTES ], sref_btt[ BTT_BYTES ];
uint8_t s0_dtt[ JSP_DTT_BYTES ], sref_dtt[ JSP_DTT_BYTES ];
uint8_t s0_ftt[ JSP_FTT_BYTES ], sref_ftt[ JSP_FTT_BYTES ];
#ifdef JSP_TARGET_ZX
uint8_t s0_bat[ JSP_GRID_CELLS ], sref_bat[ JSP_GRID_CELLS ];
#endif
uint8_t valid_bits[ JSP_DTT_ROWBYTES ];  // the bits of a DTT/FTT row byte that are cells

// one operation
#define OP_CLEAR    0
#define OP_PUT_IDX  1
#define OP_PUT_PTR  2
#define OP_DRAW_BG  3
#define OP_DEL_BG   4
struct op_s {
    uint8_t kind, row, col, w, h, attr, ch, flags;
};
struct op_s ops[ OPS_MAX ];
uint8_t n_ops;
struct jsp_rect op_rect;

// file scope per the CLAUDE.md guideline
uint16_t rnd_state = 0x1234;
uint16_t i16, hash_ref, hash_new, total_ops;
uint8_t  trial, k;

#ifdef JSP_TARGET_ZX
// end marker, hooked by tools/zx-rect-equiv.jds
void rect_equiv_end( void ) __naked { __asm nop __endasm; __asm ret __endasm; }
#endif

static uint8_t rnd( void ) {
    // 16-bit xorshift
    rnd_state ^= rnd_state << 7;
    rnd_state ^= rnd_state >> 9;
    rnd_state ^= rnd_state << 8;
    return (uint8_t)rnd_state;
}

static uint8_t rnd_below( uint8_t n ) __z88dk_fastcall {
    return (uint8_t)( ( (uint16_t)rnd() * n ) >> 8 );
}

static void out_c( uint8_t c ) __z88dk_fastcall __naked {
    __asm
    ld a,l
    ld bc,OUT_PORT
    out (c),a
    ret
    __endasm;
    (void)c;
}

static void out_s( const char *s ) __z88dk_fastcall {
    while ( *s )
        out_c( *s++ );
}

static void out_dec( uint16_t v ) __z88dk_fastcall {
    uint8_t d[5], n = 0;
    do { d[ n++ ] = '0' + (uint8_t)( v % 10 ); v /= 10; } while ( v );
    while ( n )
        out_c( d[ --n ] );
}

/////////////////////////////////////////////////////////////////////////
// Reference: the per-cell C code the library had before jorgegv/jsp#33
/////////////////////////////////////////////////////////////////////////

static void ref_draw_background_tile( uint8_t row, uint8_t col, uint8_t *pix ) {
    jsp_btt[ JSP_CELL_INDEX( row, col ) ] = pix;
    jsp_ftt_mark_bg( row, col );
    jsp_dtt_mark_dirty( row, col );
}

static void ref_tile_put( uint8_t row, uint8_t col, uint8_t attr, uint16_t tile ) {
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
    (void) attr;
#endif
    ref_draw_background_tile( row, col, pix );
}

static void ref_clear_rect( struct jsp_rect *rect, uint8_t attr,
                            uint8_t ch, uint8_t flags ) {
    uint8_t r, c;
    uint8_t *tile_ptr = jsp_tile_table[ch];
#ifndef JSP_TARGET_ZX
    (void) attr;
#endif
    for ( r = rect->row; r < rect->row + rect->height; r++ ) {
        for ( c = rect->col; c < rect->col + rect->width; c++ ) {
#ifdef JSP_TARGET_ZX
            uint16_t idx = JSP_CELL_INDEX( r, c );
            if ( flags & JSP_RFLAG_COLOUR )
                jsp_bat[idx] = attr;
#endif
            if ( flags & JSP_RFLAG_TILE ) {
                ref_draw_background_tile( r, c, tile_ptr );
            } else if ( flags & JSP_RFLAG_COLOUR ) {
                jsp_dtt_mark_dirty( r, c );
            }
        }
    }
}

/////////////////////////////////////////////////////////////////////////

static void run_ops( uint8_t ref ) __z88dk_fastcall {
    struct op_s *o;
    for ( k = 0; k < n_ops; k++ ) {
        o = &ops[ k ];
        switch ( o->kind ) {
        case OP_CLEAR:
            op_rect.row = o->row; op_rect.col = o->col;
            op_rect.width = o->w; op_rect.height = o->h;
            if ( ref ) ref_clear_rect( &op_rect, o->attr, o->ch, o->flags );
            else       jsp_clear_rect( &op_rect, o->attr, o->ch, o->flags );
            break;
        case OP_PUT_IDX:
            if ( ref ) ref_tile_put( o->row, o->col, o->attr, o->ch );
            else       jsp_tile_put( o->row, o->col, o->attr, o->ch );
            break;
        case OP_PUT_PTR:
            if ( ref ) ref_tile_put( o->row, o->col, o->attr, (uint16_t)tiles[ o->ch & 3 ] );
            else       jsp_tile_put( o->row, o->col, o->attr, (uint16_t)tiles[ o->ch & 3 ] );
            break;
        case OP_DRAW_BG:
            if ( ref ) ref_draw_background_tile( o->row, o->col, tiles[ o->ch & 3 ] );
            else       jsp_draw_background_tile( o->row, o->col, tiles[ o->ch & 3 ] );
            break;
        case OP_DEL_BG:
            if ( ref ) ref_draw_background_tile( o->row, o->col, jsp_default_bg_tile );
            else       jsp_delete_background_tile( o->row, o->col );
            break;
        }
    }
}

// the trial's start: s0 tables, painted by a full redraw, then s0's DTT bits
static void load_start( void ) {
    memcpy( jsp_btt, s0_btt, BTT_BYTES );
    memcpy( jsp_ftt, s0_ftt, JSP_FTT_BYTES );
#ifdef JSP_TARGET_ZX
    memcpy( jsp_bat, s0_bat, JSP_GRID_CELLS );
#endif
    for ( i16 = 0; i16 < JSP_DTT_BYTES; i16++ )
        jsp_dtt[ i16 ] = valid_bits[ i16 % JSP_DTT_ROWBYTES ];
    jsp_redraw();
    memcpy( jsp_dtt, s0_dtt, JSP_DTT_BYTES );
}

static uint16_t screen_hash( void ) {
    uint8_t *p = SCREEN_START;
    uint16_t h = 0;
    for ( i16 = 0; i16 < SCREEN_BYTES; i16++ )
        h = ( ( h << 1 ) | ( h >> 15 ) ) ^ *p++;
    return h;
}

static void fail( const char *what ) __z88dk_fastcall {
    out_s( "RECTEQ FAIL trial=" );
    out_dec( trial );
    out_c( ' ' );
    out_s( what );
    out_c( '\n' );
}

static void make_trial( void ) {
    struct op_s *o;
    // start state
    for ( i16 = 0; i16 < JSP_GRID_CELLS; i16++ )
        ( (uint8_t **)s0_btt )[ i16 ] = tiles[ rnd() & 3 ];
    for ( i16 = 0; i16 < JSP_DTT_BYTES; i16++ ) {
        s0_dtt[ i16 ] = rnd() & valid_bits[ i16 % JSP_DTT_ROWBYTES ];
        s0_ftt[ i16 ] = rnd() & valid_bits[ i16 % JSP_DTT_ROWBYTES ];
    }
#ifdef JSP_TARGET_ZX
    for ( i16 = 0; i16 < JSP_GRID_CELLS; i16++ )
        s0_bat[ i16 ] = rnd() & 0x7F;
#endif
    // operations: every trial has a clear rect, most of them several ops
    n_ops = 1 + rnd_below( OPS_MAX );
    for ( k = 0; k < n_ops; k++ ) {
        o = &ops[ k ];
        o->kind  = ( k == 0 ) ? OP_CLEAR : rnd_below( 5 );
        o->row   = rnd_below( JSP_GRID_ROWS );
        o->col   = rnd_below( JSP_GRID_COLS );
        // width / height from 0 up to the grid edge
        o->w     = rnd_below( JSP_GRID_COLS - o->col + 1 );
        o->h     = rnd_below( JSP_GRID_ROWS - o->row + 1 );
        if ( ( rnd() & 7 ) == 0 ) {             // sometimes the rest of the grid
            o->w = JSP_GRID_COLS - o->col;
            o->h = JSP_GRID_ROWS - o->row;
        }
        o->attr  = rnd() & 0x7F;
        o->ch    = ( rnd() & 1 ) ? ' ' : ( rnd() & 3 ) + 200;
        o->flags = rnd() & 3;
    }
}

void main( void ) {
#ifdef JSP_TARGET_ZX
    intrinsic_di();     // the ROM IM 1 ISR needs IY = 0x5C3A, JSP changes IY (doc/ENGINE.md)
    zx_cls();
#endif
    for ( k = 0; k < JSP_CELL_BYTES; k++ ) {
        tile0[ k ] = 0xAA ^ k;
        tile1[ k ] = 0x18 + k;
        tile2[ k ] = 0x3C;
        tile3[ k ] = 0x81 ^ ( k << 3 );
    }
    jsp_init( NULL, 0x38 );
    for ( k = 0; k < 4; k++ )
        jsp_tile_register( 200 + k, tiles[ k ] );
    // the bits of a DTT/FTT row byte that are cells (Mode 0 pixel-cell rows
    // are 20 cells in 3 bytes)
    for ( k = 0; k < JSP_DTT_ROWBYTES; k++ )
        valid_bits[ k ] = ( JSP_GRID_COLS - k * 8 >= 8 ) ? 0xFF
                        : (uint8_t)( ( 1 << ( JSP_GRID_COLS - k * 8 ) ) - 1 );

    total_ops = 0;
    for ( trial = 0; trial < TRIALS; trial++ ) {
        make_trial();
        total_ops += n_ops;

        load_start();
        run_ops( 1 );
        memcpy( sref_btt, jsp_btt, BTT_BYTES );
        memcpy( sref_dtt, jsp_dtt, JSP_DTT_BYTES );
        memcpy( sref_ftt, jsp_ftt, JSP_FTT_BYTES );
#ifdef JSP_TARGET_ZX
        memcpy( sref_bat, jsp_bat, JSP_GRID_CELLS );
#endif
        jsp_redraw();
        hash_ref = screen_hash();

        load_start();
        run_ops( 0 );
        if ( memcmp( sref_btt, jsp_btt, BTT_BYTES ) )         { fail( "BTT" ); goto end; }
        if ( memcmp( sref_dtt, jsp_dtt, JSP_DTT_BYTES ) )     { fail( "DTT" ); goto end; }
        if ( memcmp( sref_ftt, jsp_ftt, JSP_FTT_BYTES ) )     { fail( "FTT" ); goto end; }
#ifdef JSP_TARGET_ZX
        if ( memcmp( sref_bat, jsp_bat, JSP_GRID_CELLS ) )    { fail( "BAT" ); goto end; }
#endif
        jsp_redraw();
        hash_new = screen_hash();
        if ( hash_new != hash_ref )                           { fail( "screen" ); goto end; }
    }
    out_s( "RECTEQ PASS trials=" );
    out_dec( TRIALS );
    out_s( " ops=" );
    out_dec( total_ops );
    out_c( '\n' );
end:
#ifdef JSP_TARGET_ZX
    rect_equiv_end();   // tools/zx-rect-equiv.jds ends the run here
    while ( 1 )
        ;
#endif
    return;
}
