#ifndef _JSP_H
#define _JSP_H

///////////////////////////////////////////////////////
//
// JSP SPRITE LIBRARY PUBLIC API
// Copyright 2024 ZXjogv <zx@jogv.es>
// Based on SP1 Sprite Library by Alvin Albrecht
//
///////////////////////////////////////////////////////

#include <stdint.h>

#include "jsp_target.h"
#include "jsp_config.h"

// ZX: JSP data block placement (compile-time); the names refer to the Z80's
// 16K memory slots.  Define JSPDATA_SLOT2 to put the JSP data block in
// slot 2 (0xA840-0xBFFF), keeping slot 3 (0xC000-0xFFFF) free of JSP
// data; the default JSPDATA_SLOT3 places it at 0xE840-0xFFFF.  Both
// layouts work in 48K and 128K mode without restriction — see
// doc/ENGINE.md.

// Maximum number of sprites the redraw loop will composite.  All sprites
// drawn/moved are registered here so jsp_redraw() can recomposite them.
// Override with -DJSP_SPRITE_REGISTRY_SIZE=N at build time if needed.
// Every table sized by it (C and asm) takes its size from this definition.
#ifndef JSP_SPRITE_REGISTRY_SIZE
#define JSP_SPRITE_REGISTRY_SIZE 16
#endif
#if JSP_SPRITE_REGISTRY_SIZE < 1 || JSP_SPRITE_REGISTRY_SIZE > 255
#error "JSP_SPRITE_REGISTRY_SIZE must be 1..255 (the registry count is 8-bit)"
#endif

/////////////////////////////////////////
// Engine functions
/////////////////////////////////////////

// initialize engine, set default background tile and default attribute
void jsp_init( uint8_t *default_bg_tile, uint8_t default_attr );
// redraw dirty parts of screen (single pass: each dirty cell is recomposited
// from the tables and the live sprites, and written once)
void jsp_redraw( void );

/////////////////////////////////////////
// Background tile functions
/////////////////////////////////////////

// draw 8x8 tile to BTT (clears foreground flag, marks cell dirty)
void jsp_draw_background_tile( uint8_t row, uint8_t col, uint8_t *pix );
// restores default background (clears foreground flag, marks cell dirty)
void jsp_delete_background_tile( uint8_t row, uint8_t col );
// draw 8x8 foreground tile: updates BTT, sets foreground flag, marks cell dirty.
// Foreground cells are painted from BTT by jsp_redraw and never composited over
// by sprites (sprites pass behind them).
void jsp_draw_foreground_tile( uint8_t row, uint8_t col, uint8_t *pix );

/////////////////////////////////////////
// Sprite functions and data structures
/////////////////////////////////////////

// rectangular region (cell coordinates)
struct jsp_rect {
    uint8_t row;
    uint8_t col;
    uint8_t width;
    uint8_t height;
};

// sprite data structure
struct jsp_sprite_s {
    // sprite size in chars (precondition, not checked: rows >= 1 and cols >= 1)
    uint8_t rows;	// ofs: +0
    uint8_t cols;	// ofs: +1

    // sprite current position.  jsp_xcoord_t is per-target (jsp_config.h):
    // uint8_t on ZX, 16-bit on CPC (full 640px Mode-2 screen).  ypos stays 8-bit.
    // Field offsets below: ZX / CPC (CPC X is 2 bytes, shifting everything after).
    jsp_xcoord_t xpos;	// ofs: +2      (+2..+3 on CPC)
    uint8_t      ypos;	// ofs: ZX +3 / CPC +4

    // sprite flags
    struct {
        unsigned int initialized:1;  // bit 0 - slot is in use
        unsigned int active:1;       // bit 1 - sprite is composited each redraw
        unsigned int registered:1;   // bit 2 - sprite is present in the redraw registry
#ifdef JSP_LONE_SPRITES
        unsigned int moved:1;        // bit 3 - moved since it was drawn, at ( oldx, oldy )
        unsigned int solid:1;        // bit 4 - not MASK2 at the last redraw
#endif
    } flags;		// ofs: ZX +4 / CPC +5

    // pointer to pixel data - can be changed at any moment (animation, etc.)
    uint8_t *pixels;	// ofs: ZX +5 / CPC +6

    // sprite type (16 bits) - pointer to a type tag (JSP_TYPE_MASK2 / _LOAD1,
    // and JSP_TYPE_IMASK in the CPC IMASK modes), handled automatically by the
    // jsp_*_mask2 / jsp_*_load1 (/ jsp_*_imask) wrappers
    uint8_t *type_ptr;	// ofs: ZX +7 / CPC +8

    // sprite colour attribute applied each frame (0 = no colour management)
    uint8_t color;		// ofs: ZX +9 / CPC +10
    // colour mask: 0xF8 = preserve PAPER/BRIGHT, replace INK only; 0x00 = full replace
    uint8_t color_mask;	// ofs: ZX +10 / CPC +11

    // clip rectangle (cell coords); NULL = no clipping.  Sprite cells outside
    // this rect are not composited (per-cell clipping, matches SP1).
    struct jsp_rect *clip;	// ofs: ZX +11 / CPC +12

#ifdef JSP_LONE_SPRITES
    // the position the sprite was last drawn at, while flags.moved is set
    jsp_xcoord_t oldx;	// ofs: +14
    uint8_t      oldy;	// ofs: +16
#endif
};

void jsp_init_sprite( struct jsp_sprite_s *sp ) __z88dk_fastcall;

// Deferred sprite operations: they update sprite state and mark cells dirty;
// the actual compositing happens in the next jsp_redraw().
//
// A sprite enters the registry (JSP_SPRITE_REGISTRY_SIZE entries) on its first
// draw/move.  Every draw/move function returns nonzero if the sprite is in the
// registry, and 0 if the registry was full (the sprite will not be composited;
// a later draw/move retries once a slot is free, e.g. after jsp_sprite_free).
// For a sprite that is not initialized the call does nothing and the value is
// undefined (it is whatever the sprite's flags.registered bit holds).  Like
// jsp_sprite_alloc() returning NULL, checking it is up to the caller.
uint8_t jsp_move_sprite( struct jsp_sprite_s *sp, jsp_xcoord_t xpos, uint8_t ypos )
    __smallc __z88dk_callee;
uint8_t jsp_draw_sprite( struct jsp_sprite_s *sp, jsp_xcoord_t xpos, uint8_t ypos )
    __smallc __z88dk_callee;

// C-level wrappers: set sprite type, then defer draw/move (same return value)
uint8_t jsp_draw_sprite_mask2( struct jsp_sprite_s *sp, jsp_xcoord_t xpos, uint8_t ypos );
uint8_t jsp_move_sprite_mask2( struct jsp_sprite_s *sp, jsp_xcoord_t xpos, uint8_t ypos );
uint8_t jsp_draw_sprite_load1( struct jsp_sprite_s *sp, jsp_xcoord_t xpos, uint8_t ypos );
uint8_t jsp_move_sprite_load1( struct jsp_sprite_s *sp, jsp_xcoord_t xpos, uint8_t ypos );
#if defined( CPC_MODE0_IMASK ) || defined( CPC_MODE1_IMASK )
// Implicit-mask sprites (pen 0 transparent, graph-only data); CPC _IMASK modes.
uint8_t jsp_draw_sprite_imask( struct jsp_sprite_s *sp, jsp_xcoord_t xpos, uint8_t ypos );
uint8_t jsp_move_sprite_imask( struct jsp_sprite_s *sp, jsp_xcoord_t xpos, uint8_t ypos );
#endif

// Safe off-screen parking: mark cells dirty and flag sprite as inactive
void jsp_sprite_park( struct jsp_sprite_s *sp ) __z88dk_fastcall;

// Frame-based movement (sets pixels, then defers move)
uint8_t jsp_move_sprite_mask2_frame( struct jsp_sprite_s *sp, uint8_t *frame,
                                     jsp_xcoord_t xpos, uint8_t ypos );
uint8_t jsp_move_sprite_load1_frame( struct jsp_sprite_s *sp, uint8_t *frame,
                                     jsp_xcoord_t xpos, uint8_t ypos );
#if defined( CPC_MODE0_IMASK ) || defined( CPC_MODE1_IMASK )
uint8_t jsp_move_sprite_imask_frame( struct jsp_sprite_s *sp, uint8_t *frame,
                                     jsp_xcoord_t xpos, uint8_t ypos );
#endif
uint8_t jsp_move_sprite_frame( struct jsp_sprite_s *sp, uint8_t *frame,
                               jsp_xcoord_t xpos, uint8_t ypos );

// Bounding-box check: 1 if sprite at (xpos,ypos) is fully inside rect, else 0
uint8_t jsp_sprite_in_rect( struct jsp_sprite_s *sp,
                            struct jsp_rect *rect,
                            jsp_xcoord_t xpos, uint8_t ypos );

// Set the per-cell clip rectangle for a sprite (NULL = no clipping)
void jsp_sprite_set_clip( struct jsp_sprite_s *sp, struct jsp_rect *clip );

// Dynamic sprite pool — caller supplies storage, JSP manages slot allocation.
// No per-sprite drawing buffers are needed any more (recompositing model).
void jsp_sprite_pool_init( struct jsp_sprite_s *pool, uint8_t pool_size );
struct jsp_sprite_s *jsp_sprite_alloc( uint8_t rows, uint8_t cols );
void jsp_sprite_free( struct jsp_sprite_s *sp ) __z88dk_fastcall;

// Set the colour applied to all sprite cells each frame.  On the CPC it does
// nothing, except in CPC_MODE1_MONO built with JSP_MONO_PENS: the low 2 bits of
// color are the pen the sprite is drawn in from the next redraw of its cells on
// (0 means 1); color_mask is not used.
void jsp_sprite_set_color( struct jsp_sprite_s *sp, uint8_t color, uint8_t color_mask );
#ifdef JSP_MONO_SECOND_PEN
// The pen, 0 to 3, of the pixels of all the MASK2 sprites with mask 1 and graph 1;
// 1 at the start.  It counts from the next redraw of a sprite's cells on, as color:
// after a change, move the sprites that show (to where they are is enough).
extern uint8_t jsp_mono_second_pen;
#endif
// Write colour to attribute memory for the sprite's current cell positions
// (ZX; a no-op on the CPC, which has no attribute RAM).
void jsp_apply_sprite_color( struct jsp_sprite_s *sp );

// Text print context
struct jsp_print_ctx {
    struct jsp_rect *clip;  // clipping area (NULL = full screen)
    uint8_t          attr;  // text colour attribute byte
    uint8_t          row;   // current print row (cell coordinate)
    uint8_t          col;   // current print col (cell coordinate)
};

// Static initialiser: JSP_PRINT_CTX_INIT(area, attr)
#define JSP_PRINT_CTX_INIT(rect,at)  { &(rect), (at), 0, 0 }

void jsp_print_set_pos( struct jsp_print_ctx *ctx, uint8_t row, uint8_t col );
void jsp_print_string( struct jsp_print_ctx *ctx, const char *str );

// Rectangle-operation flags (mirror SP1 values for easy aliasing)
#define JSP_RFLAG_TILE   0x01
#define JSP_RFLAG_COLOUR 0x02

// Clear a rectangular region (tile and/or colour, controlled by flags)
void jsp_clear_rect( struct jsp_rect *rect, uint8_t attr,
                     uint8_t ch, uint8_t flags );
// Mark all cells in rect as dirty (redrawn on next jsp_redraw)
void jsp_invalidate_rect( struct jsp_rect *rect ) __z88dk_fastcall;

// Tile table (256 entries; jsp_init pre-fills 0 and ' ' with a blank cell, and
// 33-127 with the ZX ROM font on ZX or the blank cell on CPC)
extern uint8_t *jsp_tile_table[256];
// Register 8-byte tile graphic at 1-byte index (equivalent to sp1_TileEntry)
void jsp_tile_register( uint8_t idx, uint8_t *gfx_ptr );
// Draw tile at (row,col) with colour attribute; tile<256 = table lookup, else direct pointer
void jsp_tile_put( uint8_t row, uint8_t col, uint8_t attr, uint16_t tile );

// Define a standalone sprite (not pool-allocated).  No drawing buffer is
// needed any more — sprites composite straight to the screen during redraw.
//
// Size is given in PIXELS (width first, then height — i.e. W x H), and must be a
// whole number of 8x8 cells: both dimensions are asserted to be multiples of 8
// at compile time (a negative-sized typedef fires otherwise).  rows/cols are
// derived from the active mode, so one source builds unchanged on ZX and every
// CPC mode.
#define DEFINE_SPRITE(_name,_width_px,_height_px,_pixels,_xpos,_ypos,_type) \
    typedef char jsp_dimcheck_##_name[ \
        ( (_width_px) % 8 == 0 && (_height_px) % 8 == 0 ) ? 1 : -1 ]; \
    struct jsp_sprite_s _name = { \
        .rows = JSP_SPRITE_ROWS(_height_px), .cols = JSP_SPRITE_COLS(_width_px), \
        .xpos = (_xpos), .ypos = (_ypos), .flags.initialized = 1, \
        .pixels = (_pixels), .type_ptr = (_type) }

//////////////////////////////////////////////////////
// Internal JSP Library functions and library data
//////////////////////////////////////////////////////

extern uint8_t	jsp_rottbl[];
#if defined( CPC_MODE0_IMASK ) || defined( CPC_MODE1_IMASK )
extern uint8_t	jsp_imask_tbl[];	// implicit-mask LUT: graph byte -> mask byte
#endif
extern uint8_t	*jsp_btt[];
extern uint8_t	jsp_dtt[];
extern uint8_t	jsp_ftt[];
#ifdef JSP_TARGET_ZX
extern uint8_t	jsp_bat[];
#endif
extern uint8_t	*jsp_default_bg_tile;

extern uint8_t JSP_TYPE_LOAD1[];
extern uint8_t JSP_TYPE_MASK2[];
#if defined( CPC_MODE0_IMASK ) || defined( CPC_MODE1_IMASK )
extern uint8_t JSP_TYPE_IMASK[];
#endif

// Sprite registry — walked by jsp_redraw to recomposite all active sprites.
extern struct jsp_sprite_s *jsp_sprite_registry[ JSP_SPRITE_REGISTRY_SIZE ];
extern uint8_t              jsp_sprite_registry_count;
void jsp_register_sprite( struct jsp_sprite_s *sp ) __z88dk_fastcall;
void jsp_unregister_sprite( struct jsp_sprite_s *sp ) __z88dk_fastcall;
void jsp_registry_reset( void );
#ifdef JSP_LONE_SPRITES
// mark the cells of a move that jsp_redraw has not drawn yet
void jsp_sprite_flush( struct jsp_sprite_s *sp ) __z88dk_fastcall;
#endif

#ifdef JSP_TARGET_ZX

// ZX: per-sprite per-frame precomputed compositing data.  jsp_redraw_begin()
// (lib/zx/jsp_frame.asm) fills one entry, in registry order, for each sprite
// that is initialized, active and visible.  The field offsets are fixed
// (asserted in lib/jsp_composite.c): lib/zx/jsp_frame.asm writes them,
// lib/zx/jsp_redraw.asm, jsp_draw_direct.asm and jsp_covered.asm read them.
struct jsp_zx_frame {
    // visible rectangle: the footprint cut to the screen and to the sprite's
    // clip rectangle (never empty)
    uint8_t  rmin, nrows;       // ofs +0,+1  rows rmin .. rmin + nrows - 1
    uint8_t  cmin, ncols;       // ofs +2,+3  columns cmin .. cmin + ncols - 1
    // pixels - ypos * (bytes per pixel line: 1 LOAD1, 2 MASK2).  The graphic
    // of screen row r of the sprite's column 0 is gv + r * cs, cs = cell
    // graphic size (8 LOAD1, 16 MASK2), for any row r, clipped or not
    uint8_t *gv;                // ofs +4
    // what the cell code reads, in the order it reads it (the row list
    // records point here)
    uint8_t  cm, pre;           // ofs +6,+7  colour: attr = ( attr & cm ) | pre
    uint8_t  kind;              // ofs +8     bit 7: MASK2 (else LOAD1); bit 6: xpos & 7 != 0
    uint8_t *rowgraph;          // ofs +9     gv + row * cs: set by jsp_redraw for the row it is redrawing
    uint8_t  dj;                // ofs +11    cmin - c0: sprite column of a cell = col - cmin + dj
    uint8_t  cols;              // ofs +12
    uint8_t  page;              // ofs +13    rotation table page of xpos & 7 (not a table page if that is 0)
    uint16_t rowstride;         // ofs +14    (rows+1)*cs  (8-line col pad)
};

extern struct jsp_zx_frame jsp_zx_frames[ JSP_SPRITE_REGISTRY_SIZE ];
extern uint8_t             jsp_frame_count;

// ZX: sprite list of the row being redrawn, rebuilt by jsp_redraw for each
// dirty row: one 4-byte record per frame entry that crosses the row, then
// an end marker (see lib/zx/jsp_redraw.asm)
#define JSP_ZX_ROW_LIST_BYTES	( 4 * ( JSP_SPRITE_REGISTRY_SIZE + 1 ) )
extern uint8_t jsp_zx_row_list[ JSP_ZX_ROW_LIST_BYTES ];

#else   // CPC

// CPC: per-sprite per-frame precomputed compositing data.  jsp_redraw_begin()
// (lib/cpc/jsp_frame.asm) fills one entry, in registry order, for each
// sprite that is initialized, active and visible.  Only lib/cpc reads and
// writes the fields, at fixed offsets (asserted in lib/jsp_composite.c);
// cs = cell graphic size (16 MASK2, 8 LOAD1 / IMASK).
struct jsp_sprite_frame {
    // visible rectangle: the footprint cut to the clip rectangle and to the
    // screen (never empty), in cells
    uint8_t  rmin, nrows;       // ofs +0,+1  rows rmin .. rmin + nrows - 1
    uint8_t *gv;                // ofs +2     pixels - ypos * (cs >> 3): row r's graphic is gv + r * cs
    uint8_t  cmin, ncols;       // ofs +4,+5  cell columns cmin .. cmin + ncols - 1
    uint8_t *next;              // ofs +6     the row list's link (the next entry's +4), set by jsp_redraw
    uint8_t  kind;              // ofs +8     bit 7: MASK2 / IMASK (else LOAD1); bit 6: rotated
    uint8_t *rowgraph;          // ofs +9     gv + row * cs, set by jsp_redraw for its row
    uint8_t  dj;                // ofs +11    cmin - c0 (one byte column per cell) / c0 (pixel model, M1 / M0)
    uint8_t  w;                 // ofs +12    c1 - c0: the footprint's byte columns are c0 .. c0 + w
    uint8_t  page;              // ofs +13    rotation table page of the x phase (not a table page if 0)
    uint16_t rowstride;         // ofs +14    (rows + 1) * cs  (8-line column pad)
};

// With JSP_LONE_SPRITES these do not say what the last jsp_redraw() drew: it keeps
// its own boxes in the table, and does not fill it when it had no cells to draw.
// The sprites do: each was drawn at ( oldx, oldy ) if flags.moved, else at ( xpos, ypos ).
extern struct jsp_sprite_frame jsp_frame_sprites[ JSP_SPRITE_REGISTRY_SIZE ];
extern uint8_t                 jsp_frame_count;

#endif  // JSP_TARGET_ZX

// Precompute the frame entries / jsp_frame_count for every active
// registered sprite. Called once per frame at the start of jsp_redraw.
void jsp_redraw_begin( void );

// 1 if cell (row,col) is inside rect (cell coordinates), else 0
uint8_t jsp_cell_in_rect( uint8_t row, uint8_t col, struct jsp_rect *rect );

// mark/unmark one cell for redraw
void jsp_dtt_mark_dirty( uint8_t row, uint8_t col ) __smallc __z88dk_callee;
void jsp_dtt_mark_clean( uint8_t row, uint8_t col ) __smallc __z88dk_callee;
uint8_t jsp_dtt_is_dirty( uint8_t row, uint8_t col ) __smallc __z88dk_callee;

// mark every cell of the inclusive rectangle [r0..r1] x [c0..c1] dirty
// (clamped to the screen's cell grid: 24x32 on the ZX, 25 rows of 80 / 40 /
// 20 columns on the CPC)
void jsp_dtt_mark_rect( uint8_t r0, uint8_t c0, uint8_t r1, uint8_t c1 )
    __smallc __z88dk_callee;

// mark/unmark one cell as foreground
void jsp_ftt_mark_fg( uint8_t row, uint8_t col ) __smallc __z88dk_callee;
void jsp_ftt_mark_bg( uint8_t row, uint8_t col ) __smallc __z88dk_callee;
uint8_t jsp_ftt_is_fg( uint8_t row, uint8_t col ) __smallc __z88dk_callee;

#ifndef JSP_TARGET_ZX
// CPC only (lib/cpc/jsp_screen.asm; the ZX redraw draws its cells inline)
// draw 8x8 tile to screen
void jsp_draw_screen_tile( uint8_t row, uint8_t col, uint8_t *pix ) __smallc __z88dk_callee;

// draw 8x8 tile to screen with attribute
void jsp_draw_screen_tile_attr( uint8_t row, uint8_t col, uint8_t *pix, uint8_t attr ) __smallc __z88dk_callee;
#endif

// some utility functions
void jsp_memzero( void *dst, uint16_t numbytes ) __smallc __z88dk_callee;
void jsp_memcpy( void *dst, void *src, uint16_t numbytes ) __smallc __z88dk_callee;

#endif // _JSP_H
