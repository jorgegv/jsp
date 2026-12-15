#include <stdint.h>
#include <stddef.h>

#include "jsp.h"

///////////////////////////////////////////////////////////
// Per-frame sprite compositing tables
//
// The frame entries hold, for every active sprite, the constants the
// per-cell compositor needs.  They are filled once per frame by
// jsp_redraw_begin() — converted to assembly in Task 4.2, see
// lib/<target>/jsp_frame.asm.  The per-covered-cell compositor itself is
// lib/<target>/jsp_covered.asm (Task 3.3).  This file now only owns the
// storage.
//
// Every table sized by the sprite registry is defined here, not in the asm,
// so it takes its size from the same JSP_SPRITE_REGISTRY_SIZE the C code
// sees (a -D on the zcc command line does not reach z80asm).
///////////////////////////////////////////////////////////

#ifdef JSP_TARGET_ZX

// the assembly steps through the entries with this size (ZXF_SIZE)
typedef char jsp_zx_frame_is_16_bytes[ sizeof( struct jsp_zx_frame ) == 16 ? 1 : -1 ];
// and it reads and writes the fields at fixed offsets (lib/zx/jsp_frame.asm,
// jsp_redraw.asm, jsp_draw_direct.asm, jsp_covered.asm): a reordered struct
// of the same size must not build
typedef char jsp_zx_frame_field_offsets[
    ( offsetof( struct jsp_zx_frame, rmin )      ==  0 &&
      offsetof( struct jsp_zx_frame, nrows )     ==  1 &&
      offsetof( struct jsp_zx_frame, cmin )      ==  2 &&
      offsetof( struct jsp_zx_frame, ncols )     ==  3 &&
      offsetof( struct jsp_zx_frame, gv )        ==  4 &&
      offsetof( struct jsp_zx_frame, cm )        ==  6 &&
      offsetof( struct jsp_zx_frame, pre )       ==  7 &&
      offsetof( struct jsp_zx_frame, kind )      ==  8 &&
      offsetof( struct jsp_zx_frame, rowgraph )  ==  9 &&
      offsetof( struct jsp_zx_frame, dj )        == 11 &&
      offsetof( struct jsp_zx_frame, cols )      == 12 &&
      offsetof( struct jsp_zx_frame, page )      == 13 &&
      offsetof( struct jsp_zx_frame, rowstride ) == 14 ) ? 1 : -1 ];

uint8_t             jsp_frame_count;
struct jsp_zx_frame jsp_zx_frames[ JSP_SPRITE_REGISTRY_SIZE ];
// sprite list of the row being redrawn: one 4-byte record per frame entry
// plus the end marker
uint8_t             jsp_zx_row_list[ JSP_ZX_ROW_LIST_BYTES ];

#else   // CPC

// lib/cpc/jsp_frame.asm, jsp_redraw.asm, jsp_covered.asm, jsp_draw_direct.asm
// and jsp_draw_mono.asm step through the entries with this size and read and
// write the fields at fixed offsets: a reordered struct must not build
typedef char jsp_cpc_frame_is_16_bytes[ sizeof( struct jsp_sprite_frame ) == 16 ? 1 : -1 ];
typedef char jsp_cpc_frame_field_offsets[
    ( offsetof( struct jsp_sprite_frame, rmin )      ==  0 &&
      offsetof( struct jsp_sprite_frame, nrows )     ==  1 &&
      offsetof( struct jsp_sprite_frame, gv )        ==  2 &&
      offsetof( struct jsp_sprite_frame, cmin )      ==  4 &&
      offsetof( struct jsp_sprite_frame, ncols )     ==  5 &&
      offsetof( struct jsp_sprite_frame, next )      ==  6 &&
      offsetof( struct jsp_sprite_frame, kind )      ==  8 &&
      offsetof( struct jsp_sprite_frame, rowgraph )  ==  9 &&
      offsetof( struct jsp_sprite_frame, dj )        == 11 &&
      offsetof( struct jsp_sprite_frame, w )         == 12 &&
      offsetof( struct jsp_sprite_frame, page )      == 13 &&
      offsetof( struct jsp_sprite_frame, rowstride ) == 14 ) ? 1 : -1 ];

struct jsp_sprite_frame jsp_frame_sprites[ JSP_SPRITE_REGISTRY_SIZE ];
uint8_t                 jsp_frame_count;

#endif
