#include <stdint.h>

#include "jsp.h"

///////////////////////////////////////////////////////////
// Per-frame sprite compositing tables
//
// jsp_frame_sprites[] holds, for every active sprite, the constants the
// per-cell compositor needs.  It is filled once per frame by
// jsp_redraw_begin() — converted to assembly in Task 4.2, see
// lib/jsp_frame.asm.  The per-covered-cell compositor itself is
// lib/jsp_covered.asm (Task 3.3).  This file now only owns the storage.
//
// jsp_cc_row_active[] is the covered-cell compositor's row-sweep set (the
// frame sprites whose rows span the current row).  It is defined here, not
// in the asm, so it takes its size from the same JSP_SPRITE_REGISTRY_SIZE
// the C code sees (a -D on the zcc command line does not reach z80asm).
///////////////////////////////////////////////////////////

struct jsp_sprite_frame jsp_frame_sprites[ JSP_SPRITE_REGISTRY_SIZE ];
uint8_t                 jsp_frame_count;
struct jsp_sprite_frame *jsp_cc_row_active[ JSP_SPRITE_REGISTRY_SIZE ];
