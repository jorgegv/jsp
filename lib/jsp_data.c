#include <stdint.h>

#include "jsp_config.h"

/////////////////////////////////////////////////////////////////////
// JSP data structures at fixed addresses, according to memory map
//
// JSP recomputes the screen from the BTT plus live sprite state on every
// jsp_redraw(); there is no per-cell "current composite" state to store.
//
// The five JSP tables are packed into one contiguous block (ROTTBL + BTT
// + DTT + FTT + BAT, 6080 bytes); the program area and free RAM sit
// contiguously below that block.  ROTTBL stays 256-aligned (the code
// handles a rotation table as one byte, the high byte of its address).
//
// The block's location is a compile-time choice; the names refer to the
// Z80's 16K memory slots.  Both layouts are valid in 48K and 128K mode
// without restriction — the flag only governs where the JSP data lives:
//
//   JSPDATA_SLOT3 (default) : block 0xE840-0xFFFF (slot 3, the top 16K)
//   JSPDATA_SLOT2           : block 0xA840-0xBFFF (slot 2), which keeps
//                             slot 3 (0xC000-0xFFFF) free of JSP data
//                             (useful for 128K bank switching)
/////////////////////////////////////////////////////////////////////

// Table base addresses, per target (doc/legacy/CPC-TARGET-PLAN.md §9).
#ifdef JSP_TARGET_CPC
    // CPC: the tables packed for the built mode and cell model just below
    // JSP_CPC_DATA_TOP (default: the screen base, 0xC000 by default; full RAM,
    // both ROMs off); layout in include/jsp_config.h.  Largest case, Mode 2
    // with the defaults: block 0xA066-0xBFFF; program + stack live below.
    //   ROTTBL 0xB200-0xBFFF  DTT 0xB106-0xB1FF  FTT 0xB006-0xB0FF
    //   BTT 0xA066-0xB005
    // No BAT: the CPC has no attribute RAM and never read it (X1,
    // doc/CPC-SPEED-OPTIMIZATION.md); its 2 KB went to the program area.
    #define ROTTBL_ADDR		JSP_CPC_ROTTBL_ADDR
    #define BTT_ADDR		JSP_CPC_BTT_ADDR
    #define DTT_ADDR		JSP_CPC_DTT_ADDR
    #define FTT_ADDR		JSP_CPC_FTT_ADDR
#elif defined( JSPDATA_SLOT2 )
    #define ROTTBL_ADDR		0xB200
    #define BTT_ADDR		0xAC00
    #define DTT_ADDR		0xABA0
    #define FTT_ADDR		0xAB40
    #define BAT_ADDR		0xA840
#else	// ZX JSPDATA_SLOT3 (default)
    #define ROTTBL_ADDR		0xF200
    #define BTT_ADDR		0xEC00
    #define DTT_ADDR		0xEBA0
    #define FTT_ADDR		0xEB40
    #define BAT_ADDR		0xE840
#endif

// Layout facts the ZX assembly relies on.  It sees the tables only as
// link-time symbols and cannot check them, so they are checked here: a
// false one stops the build (negative array size).
#ifdef JSP_TARGET_ZX
// lib/zx/jsp_redraw.asm walks the DTT with INC L and ends the walk when L
// wraps to 0: the 96 bytes must be the last 96 bytes of a page
typedef char jsp_layout_dtt_is_the_last_96_bytes_of_a_page[
    ( JSP_DTT_BYTES == 96 && ( DTT_ADDR & 0xFF ) == 0xA0 ) ? 1 : -1 ];
// its background cell code forms the address of a BTT entry and of a BAT
// entry from one per-row high byte and the cell's screen low byte
typedef char jsp_layout_btt_is_256_aligned[ ( BTT_ADDR & 0xFF ) == 0 ? 1 : -1 ];
typedef char jsp_layout_bat_low_byte_is_0x40[ ( BAT_ADDR & 0xFF ) == 0x40 ? 1 : -1 ];
// it finds the FTT byte of 8 cells from the address of their DTT byte with
// an 8-bit subtraction: both tables must be in the same page
typedef char jsp_layout_ftt_is_in_the_page_of_the_dtt[
    ( JSP_FTT_BYTES == 96 && FTT_ADDR < DTT_ADDR &&
      ( FTT_ADDR >> 8 ) == ( DTT_ADDR >> 8 ) ) ? 1 : -1 ];
// lib/zx/jsp_frame.asm keeps a sprite's rotation table as one byte, the high
// byte of its address (as the drawing kernels take it)
typedef char jsp_layout_rottbl_is_256_aligned[ ( ROTTBL_ADDR & 0xFF ) == 0 ? 1 : -1 ];
#endif
#ifdef JSP_TARGET_CPC
// The DTT must lie in one page: lib/cpc/jsp_redraw.asm walks it with INC L,
// and lib/cpc/jsp_sprite_defer.asm forms a DTT byte's address from the low
// byte only and steps along a row with INC L.  jsp_redraw.asm also reaches
// the FTT byte of 8 cells by loading the FTT's page into H, so the two tables
// must have the same low byte.
typedef char jsp_layout_cpc_dtt_is_in_one_page[
    ( ( DTT_ADDR & 0xFF ) + JSP_DTT_BYTES <= 0x100 ) ? 1 : -1 ];
typedef char jsp_layout_cpc_ftt_has_the_low_byte_of_the_dtt[
    ( ( FTT_ADDR & 0xFF ) == ( DTT_ADDR & 0xFF ) ) ? 1 : -1 ];
// lib/cpc/jsp_frame.asm keeps a sprite's rotation table as one byte, the high
// byte of its address, and the _IMASK kernels load the mask table's page
typedef char jsp_layout_cpc_rottbl_is_256_aligned[ ( ROTTBL_ADDR & 0xFF ) == 0 ? 1 : -1 ];
#endif

// rotation tables (one (in-byte,carry) page-pair per shift phase)
__at( ROTTBL_ADDR ) uint8_t jsp_rottbl[ JSP_SHIFT_PHASES * 2 * 256 ];

// Implicit-mask LUT (CPC _IMASK modes): graph byte -> derived mask byte (see
// jsp_init_imask_tbl / JSP_IMASK).  256-aligned, just above the rotation
// tables (they use SHIFT_PHASES*512 from ROTTBL_ADDR), in the last page below
// JSP_CPC_DATA_TOP: 0xBF00 by default (include/jsp_config.h counts it in the block).
#if defined( CPC_MODE0_IMASK ) || defined( CPC_MODE1_IMASK )
  #define IMASK_TBL_ADDR ( ROTTBL_ADDR + JSP_SHIFT_PHASES * 2 * 256 )
__at( IMASK_TBL_ADDR ) uint8_t jsp_imask_tbl[ 256 ];
#endif

// Background Tiles Table: array of pointers to tile graphics
__at( BTT_ADDR ) uint8_t *jsp_btt[ JSP_GRID_CELLS ];

// Dirty Tiles Table: byte array
__at( DTT_ADDR ) uint8_t jsp_dtt[ JSP_DTT_BYTES ];

// Foreground Tiles Table: byte array
__at( FTT_ADDR ) uint8_t jsp_ftt[ JSP_FTT_BYTES ];

#ifdef JSP_TARGET_ZX
// Background Attribute Table: one attribute byte per screen cell
__at( BAT_ADDR ) uint8_t jsp_bat[ JSP_GRID_CELLS ];
#endif


// Sprite type tags.  jsp_redraw_begin() (lib/<platform>/jsp_frame.asm)
// compares a sprite's type_ptr with their addresses to choose its kernels,
// so a type is just a distinct identity; its single byte (not read by the
// library) holds the cell graphic size:
//   MASK2 = (mask,graph) pairs, 16 bytes/cell
//   LOAD1 = graphics only,       8 bytes/cell
uint8_t JSP_TYPE_MASK2[ 1 ] = { 16 };
uint8_t JSP_TYPE_LOAD1[ 1 ] = { 8 };
// IMASK = graphics only (8 bytes/cell, like LOAD1) but composited with implicit
// transparency (pen 0) via jsp_imask_tbl.  CPC _IMASK modes only.
#if defined( CPC_MODE0_IMASK ) || defined( CPC_MODE1_IMASK )
uint8_t JSP_TYPE_IMASK[ 1 ] = { 8 };
#endif
