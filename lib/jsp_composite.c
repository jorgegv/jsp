#include <stdint.h>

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

uint8_t             jsp_frame_count;
struct jsp_zx_frame jsp_zx_frames[ JSP_SPRITE_REGISTRY_SIZE ];
// sprite list of the row being redrawn: one 4-byte record per frame entry
// plus the end marker
uint8_t             jsp_zx_row_list[ JSP_ZX_ROW_LIST_BYTES ];

#else   // CPC

// jsp_cc_row_active[] is the covered-cell compositor's row-sweep set (the
// frame sprites whose rows span the current row).
struct jsp_sprite_frame jsp_frame_sprites[ JSP_SPRITE_REGISTRY_SIZE ];
uint8_t                 jsp_frame_count;
struct jsp_sprite_frame *jsp_cc_row_active[ JSP_SPRITE_REGISTRY_SIZE ];

#endif
