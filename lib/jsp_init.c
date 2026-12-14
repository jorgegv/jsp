#include <stdint.h>
#include <string.h>

#include "jsp.h"
#include "jsp_rottbl_formula.h"

///////////////////////////
// Externals / Forwards
///////////////////////////

#ifdef JSP_TARGET_ZX
extern uint8_t jsp_bat[];
#endif
extern uint8_t jsp_ftt[];
void jsp_init_tile_table( void );

///////////////////////////
// Private data
///////////////////////////

// blank tile — one full cell of zero pixels (JSP_CELL_BYTES: 8 for Model A / M2,
// 16/32 for the Model-B pixel-cell M1/M0).  The redraw blits JSP_CELL_BYTES from
// the BTT tile pointer, so the fallback blank must be a whole cell wide.
uint8_t jsp_blank_tile[ JSP_CELL_BYTES ] = { 0 };

// default background tile after initialization
uint8_t *jsp_default_bg_tile;

/////////////////////////////////////////////////////////////////////
// Initialization functions
/////////////////////////////////////////////////////////////////////

// initialize all btt pointers to NULL
void jsp_init_btt( void ) {
    jsp_memzero( jsp_btt, JSP_GRID_CELLS * 2 );
}

// set all cells to clean
void jsp_init_dtt( void ) {
    jsp_memzero( jsp_dtt, JSP_DTT_BYTES );
}

// set all cells to background (no foreground)
void jsp_init_ftt( void ) {
    jsp_memzero( jsp_ftt, JSP_FTT_BYTES );
}

// initialize rotation tables
// this could be done fast in asm, but we have the addresses of the rotation
// tables defined in C code and they are different for 48K and 128K modes.
// It's not worth to do all ASM/C integration to get some minimal speed
// increase and save some bytes for something that is used only once at the
// beginning of the program
void jsp_init_rottbl( void ) {
    uint8_t i;
    uint16_t val;
    for ( i = 1; i <= JSP_SHIFT_PHASES; i++ ) {
        for ( val = 0; val <= 255; val++ ) {
            jsp_rottbl[ 512 * ( i - 1 ) + val ]      = JSP_ROTTBL_IN( val, i );
            jsp_rottbl[ 512 * ( i - 1 ) + val +256 ] = JSP_ROTTBL_CARRY( val, i );
        }
    }
}

// initialize the implicit-mask LUT (CPC _IMASK modes): for every possible graph
// byte, precompute the mask that keeps the background under transparent (pen-0)
// pixels.  Built from the shared JSP_IMASK() formula so the table and the host
// unit test (tests/cpc/imask_test.c) cannot drift apart.
#if defined( CPC_MODE0_IMASK ) || defined( CPC_MODE1_IMASK )
extern uint8_t jsp_imask_tbl[];
void jsp_init_imask_tbl( void ) {
    uint16_t val;
    for ( val = 0; val <= 255; val++ )
        jsp_imask_tbl[ val ] = JSP_IMASK( val );
}
#endif

void jsp_init_background( uint8_t *default_bg_tile ) {
    uint16_t i;
    for ( i = 0; i < JSP_GRID_CELLS; i++ )
        jsp_btt[ i ] = default_bg_tile;
    jsp_default_bg_tile = default_bg_tile;
}

#ifdef JSP_TARGET_ZX
void jsp_init_bat( uint8_t default_attr ) {
    uint16_t i;
    for ( i = 0; i < JSP_GRID_CELLS; i++ )
        jsp_bat[ i ] = default_attr;
}
#endif

// run all jsp initializations
void jsp_init( uint8_t *bgtile, uint8_t default_attr ) {
    jsp_init_rottbl();
#if defined( CPC_MODE0_IMASK ) || defined( CPC_MODE1_IMASK )
    jsp_init_imask_tbl();
#endif
    jsp_init_btt();
    jsp_init_dtt();
    jsp_init_ftt();
    jsp_init_background( bgtile != NULL ? bgtile : jsp_blank_tile );
#ifdef JSP_TARGET_ZX
    jsp_init_bat( default_attr );
#else
    (void) default_attr;                // no attributes on the CPC
#endif
    jsp_init_tile_table();
    jsp_registry_reset();
}
