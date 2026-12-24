#include <stdint.h>

#include "jsp.h"

///////////////////////////////////////////////////////////
// Sprite registry
//
// In the recompositing model jsp_redraw() must recomposite every active
// sprite each frame.  Sprites register themselves here the first time
// they are drawn or moved; jsp_redraw() walks the registry in order
// (registration order = back-to-front z-order).
///////////////////////////////////////////////////////////

struct jsp_sprite_s *jsp_sprite_registry[ JSP_SPRITE_REGISTRY_SIZE ];
uint8_t              jsp_sprite_registry_count;

void jsp_registry_reset( void ) {
    uint8_t i;
    for ( i = 0; i < jsp_sprite_registry_count; i++ ) {
#ifdef JSP_LONE_SPRITES
        jsp_sprite_flush( jsp_sprite_registry[ i ] );
#endif
        jsp_sprite_registry[ i ]->flags.registered = 0;
    }
    jsp_sprite_registry_count = 0;
}

void jsp_register_sprite( struct jsp_sprite_s *sp ) __z88dk_fastcall {
    if ( sp->flags.registered )
        return;
    if ( jsp_sprite_registry_count >= JSP_SPRITE_REGISTRY_SIZE )
        return;     // registry full — not composited; draw/move return 0
    sp->flags.registered = 1;
    jsp_sprite_registry[ jsp_sprite_registry_count++ ] = sp;
}

void jsp_unregister_sprite( struct jsp_sprite_s *sp ) __z88dk_fastcall {
    uint8_t i, j;
    if ( !sp->flags.registered )
        return;
#ifdef JSP_LONE_SPRITES
    jsp_sprite_flush( sp );
#endif
    for ( i = 0; i < jsp_sprite_registry_count; i++ ) {
        if ( jsp_sprite_registry[ i ] == sp ) {
            for ( j = i; j + 1 < jsp_sprite_registry_count; j++ )
                jsp_sprite_registry[ j ] = jsp_sprite_registry[ j + 1 ];
            jsp_sprite_registry_count--;
            break;
        }
    }
    sp->flags.registered = 0;
}

///////////////////////////////////////////////////////////
// Helpers
///////////////////////////////////////////////////////////

// 1 if cell (row,col) is inside rect (cell coordinates), else 0
uint8_t jsp_cell_in_rect( uint8_t row, uint8_t col, struct jsp_rect *rect ) {
    if ( col < rect->col || row < rect->row )                   return 0;
    if ( col >= (uint8_t)( rect->col + rect->width ) )          return 0;
    if ( row >= (uint8_t)( rect->row + rect->height ) )         return 0;
    return 1;
}

// jsp_dtt_mark_rect, mark_footprint_dirty, jsp_draw_sprite,
// jsp_move_sprite and jsp_sprite_park were converted to assembly in
// Task 4.1 — see lib/<platform>/jsp_sprite_defer.asm.

///////////////////////////////////////////////////////////
// C-level wrappers — set sprite type, then defer.  They return what
// jsp_draw_sprite / jsp_move_sprite return (0 = not in the registry).
///////////////////////////////////////////////////////////

uint8_t jsp_move_sprite_mask2( struct jsp_sprite_s *sp, jsp_xcoord_t xpos, uint8_t ypos ) {
    sp->type_ptr = JSP_TYPE_MASK2;
    return jsp_move_sprite( sp, xpos, ypos );
}

uint8_t jsp_draw_sprite_mask2( struct jsp_sprite_s *sp, jsp_xcoord_t xpos, uint8_t ypos ) {
    sp->type_ptr = JSP_TYPE_MASK2;
    return jsp_draw_sprite( sp, xpos, ypos );
}

uint8_t jsp_move_sprite_load1( struct jsp_sprite_s *sp, jsp_xcoord_t xpos, uint8_t ypos ) {
    sp->type_ptr = JSP_TYPE_LOAD1;
    return jsp_move_sprite( sp, xpos, ypos );
}

uint8_t jsp_draw_sprite_load1( struct jsp_sprite_s *sp, jsp_xcoord_t xpos, uint8_t ypos ) {
    sp->type_ptr = JSP_TYPE_LOAD1;
    return jsp_draw_sprite( sp, xpos, ypos );
}

#if defined( CPC_MODE0_IMASK ) || defined( CPC_MODE1_IMASK )
uint8_t jsp_move_sprite_imask( struct jsp_sprite_s *sp, jsp_xcoord_t xpos, uint8_t ypos ) {
    sp->type_ptr = JSP_TYPE_IMASK;
    return jsp_move_sprite( sp, xpos, ypos );
}

uint8_t jsp_draw_sprite_imask( struct jsp_sprite_s *sp, jsp_xcoord_t xpos, uint8_t ypos ) {
    sp->type_ptr = JSP_TYPE_IMASK;
    return jsp_draw_sprite( sp, xpos, ypos );
}
#endif

///////////////////////////////////////////////////////////
// Frame-based movement
///////////////////////////////////////////////////////////

uint8_t jsp_move_sprite_mask2_frame( struct jsp_sprite_s *sp, uint8_t *frame,
                                     jsp_xcoord_t xpos, uint8_t ypos ) {
    sp->pixels   = frame;
    sp->type_ptr = JSP_TYPE_MASK2;
    return jsp_move_sprite( sp, xpos, ypos );
}

uint8_t jsp_move_sprite_load1_frame( struct jsp_sprite_s *sp, uint8_t *frame,
                                     jsp_xcoord_t xpos, uint8_t ypos ) {
    sp->pixels   = frame;
    sp->type_ptr = JSP_TYPE_LOAD1;
    return jsp_move_sprite( sp, xpos, ypos );
}

#if defined( CPC_MODE0_IMASK ) || defined( CPC_MODE1_IMASK )
uint8_t jsp_move_sprite_imask_frame( struct jsp_sprite_s *sp, uint8_t *frame,
                                     jsp_xcoord_t xpos, uint8_t ypos ) {
    sp->pixels   = frame;
    sp->type_ptr = JSP_TYPE_IMASK;
    return jsp_move_sprite( sp, xpos, ypos );
}
#endif

// Generic frame-based move: uses whatever type_ptr is already set in the sprite.
uint8_t jsp_move_sprite_frame( struct jsp_sprite_s *sp, uint8_t *frame,
                               jsp_xcoord_t xpos, uint8_t ypos ) {
    sp->pixels = frame;
    return jsp_move_sprite( sp, xpos, ypos );
}

///////////////////////////////////////////////////////////
// Clip rectangle
///////////////////////////////////////////////////////////

void jsp_sprite_set_clip( struct jsp_sprite_s *sp, struct jsp_rect *clip ) {
#ifdef JSP_LONE_SPRITES
    if ( sp->flags.moved && clip != sp->clip )
        jsp_sprite_flush( sp );     // marked as it was clipped when it moved
#endif
    sp->clip = clip;
}

// Returns 1 if the sprite's bounding box at (xpos, ypos) is fully within
// rect (cell coordinates); 0 if partially or fully outside.
uint8_t jsp_sprite_in_rect( struct jsp_sprite_s *sp,
                            struct jsp_rect *rect,
                            jsp_xcoord_t xpos, uint8_t ypos ) {
    uint8_t sc = xpos / 8;
    uint8_t sr = ypos / 8;
    if ( sc < rect->col )                            return 0;
    if ( sr < rect->row )                            return 0;
    if ( sc + sp->cols > rect->col + rect->width )   return 0;
    if ( sr + sp->rows > rect->row + rect->height )  return 0;
    return 1;
}
