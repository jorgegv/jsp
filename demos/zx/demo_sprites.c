// demo_sprites — JSP showcase: the most sprites that hold the frame rate
//
// DEMO_SPRITES sprites of 16x16 pixels move around the screen.  Every update
// moves every sprite and then calls jsp_redraw().  Updates are locked to the
// frame interrupt: one per frame (50 fps) or one every two frames (25 fps).
// An update that misses its frame turns the border red and counts in demo_late.
//
// Build options (`make zx-demos` builds the four demos):
//   -DDEMO_LOAD1      LOAD1 sprites; the default is MASK2
//   -DDEMO_FPS=25     25 updates per second; the default is 50
//   -DDEMO_SPRITES=N  sprites on screen, 1..DEMO_MAX
//   -DDEMO_CALIBRATE  first find the largest count that never misses a frame,
//                     then run with it (`make zx-demos-max` reads the result)
//   -DDEMO_SP1        the same demo on z88dk's SP1 library instead of JSP, to
//                     compare the two (`make zx-demos-max-sp1`)
//
// The sprites move in five lanes, 32 pixel rows each, so no two of them ever
// share a character cell.  A lane's sprites cross the screen side by side, 32
// pixels apart, bouncing off its edges while they bob up and down; alternate
// lanes go opposite ways.  All sprites change cell at the same time, so most
// updates are worst cases, with every sprite over 3x3 cells.  At 25 fps the
// sprites move 2 pixels per update: the same speed on screen as 1 pixel per
// update at 50 fps.  The whole movement repeats exactly, every time the
// sprites have gone from one side to the other and back.

#include <stdint.h>
#include <string.h>
#include <intrinsic.h>

#ifdef DEMO_LOAD1
#define DEMO_PIXELS     test_sprite_load1_pixels
#define DEMO_TYPE_NAME  "LOAD1"
#else
#define DEMO_PIXELS     test_sprite_mask2_pixels
#define DEMO_TYPE_NAME  "MASK2"
#endif
extern uint8_t DEMO_PIXELS[];

#ifndef DEMO_FPS
#define DEMO_FPS        50
#endif
#if DEMO_FPS == 50
#define DEMO_PERIOD     1       // frames per update
#define DEMO_STEP       1       // pixels per update
#define DEMO_FPS_NAME   "50"
#elif DEMO_FPS == 25
#define DEMO_PERIOD     2
#define DEMO_STEP       2
#define DEMO_FPS_NAME   "25"
#else
#error "DEMO_FPS must be 50 or 25"
#endif

#define DEMO_LANES      5
#define DEMO_LANE_MAX   7       // sprites per lane
#define DEMO_MAX        35      // DEMO_LANES * DEMO_LANE_MAX
#define DEMO_LANE_PX    32      // lane height; also the distance between a lane's sprites
#define DEMO_BOB_PX     16      // lane height less the sprite height

#ifndef DEMO_SPRITES
#define DEMO_SPRITES    1
#endif
#if DEMO_SPRITES < 1 || DEMO_SPRITES > DEMO_MAX
#error "DEMO_SPRITES must be 1..35"
#endif

#define DEMO_ATTR_BG    ( BRIGHT | PAPER_BLACK | INK_BLUE )
#define DEMO_ATTR_TEXT  ( BRIGHT | PAPER_BLACK | INK_WHITE )

// background: one dot per cell
uint8_t demo_bg_tile[ 8 ] = { 0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00 };

uint8_t demo_i;         // loop counter — file scope per the CLAUDE.md guideline

///////////////////////////////////////////////////////////////////////////////
// What the demo asks of the sprite library:
//
//   demo_sprite_t               a sprite
//   demo_lib_init()             start the library; dotted background, text banner
//   demo_print( row, col, s )   text in the banner
//   demo_new_sprite( ink )      a 16x16 sprite of that ink colour, not yet on screen
//   DEMO_DRAW( sp, x, y )       put a sprite on screen, at pixel (x,y)
//   DEMO_MOVE( sp, x, y )       move it there
//   DEMO_PARK( sp )             take it off the screen
//   DEMO_REDRAW()               bring the screen up to date
///////////////////////////////////////////////////////////////////////////////

#ifndef DEMO_SP1

#include <spectrum.h>
#include "jsp.h"

#if JSP_SPRITE_REGISTRY_SIZE < DEMO_MAX
#error "build with -DJSP_SPRITE_REGISTRY_SIZE=35 or more"
#endif

// Stack in uncontended RAM, just below the IM 2 vector table: 257 bytes of
// 0xE7 at 0xE600 and a JP to the interrupt routine at 0xE7E7, in free RAM
// between the program and the JSP tables (0xE840).
#pragma output REGISTER_SP = 0xE600
#define IM2_TABLE       0xE600
#define IM2_VECTOR      0xE7
#define IM2_JP          0xE7E7

typedef struct jsp_sprite_s demo_sprite_t;

#define DEMO_DRAW( sp, x, y )   jsp_draw_sprite( (sp), (x), (y) )
#define DEMO_MOVE( sp, x, y )   jsp_move_sprite( (sp), (x), (y) )
#define DEMO_PARK( sp )         jsp_sprite_park( sp )
#define DEMO_REDRAW()           jsp_redraw()

struct jsp_sprite_s  demo_pool[ DEMO_MAX ];
struct jsp_rect      demo_screen = { 0, 0, 32, 24 };
struct jsp_rect      demo_banner = { 20, 0, 32, 4 };
struct jsp_print_ctx demo_ctx = JSP_PRINT_CTX_INIT( demo_banner, DEMO_ATTR_TEXT );

void demo_lib_init( void ) {
    jsp_init( demo_bg_tile, DEMO_ATTR_BG );
    jsp_clear_rect( &demo_banner, DEMO_ATTR_TEXT, ' ', JSP_RFLAG_TILE | JSP_RFLAG_COLOUR );
    jsp_invalidate_rect( &demo_screen );
    jsp_sprite_pool_init( demo_pool, DEMO_MAX );
}

void demo_print( uint8_t row, uint8_t col, const char *s ) {
    jsp_print_set_pos( &demo_ctx, row, col );
    jsp_print_string( &demo_ctx, s );
}

demo_sprite_t *demo_new_sprite( uint8_t ink ) __z88dk_fastcall {
    struct jsp_sprite_s *sp = jsp_sprite_alloc( 2, 2 );
    sp->pixels = DEMO_PIXELS;
#ifdef DEMO_LOAD1
    sp->type_ptr = JSP_TYPE_LOAD1;
#else
    sp->type_ptr = JSP_TYPE_MASK2;
#endif
    jsp_sprite_set_color( sp, ink, 0xF8 );
    return sp;
}

#else   // DEMO_SP1

#include <arch/zx.h>
#include <arch/zx/sp1.h>

// SP1's default memory map (z88dk config_sp1.m4): its data from 0xD1ED up.
// Below it, the IM 2 vector table (257 bytes of 0xD1 at 0xD000, and a JP to
// the interrupt routine at 0xD1D1) and, below the table, the stack.
#pragma output REGISTER_SP           = 0xD000
#pragma output CRT_ORG_CODE          = 32768
#pragma output CLIB_MALLOC_HEAP_SIZE = 10500    // an SP1 sprite of 3x3 cells takes 296 bytes; DEMO_MAX of them
#pragma output CLIB_EXIT_STACK_SIZE  = 0
#pragma output CLIB_STDIO_HEAP_SIZE  = 0
#pragma output CLIB_FOPEN_MAX        = -1
#define IM2_TABLE       0xD000
#define IM2_VECTOR      0xD1
#define IM2_JP          0xD1D1

typedef struct sp1_ss demo_sprite_t;

#define DEMO_DRAW( sp, x, y )   sp1_MoveSprPix( (sp), &demo_screen, DEMO_PIXELS, (x), (y) )
#define DEMO_MOVE( sp, x, y )   sp1_MoveSprPix( (sp), &demo_screen, DEMO_PIXELS, (x), (y) )
#define DEMO_PARK( sp )         sp1_MoveSprAbs( (sp), &demo_screen, DEMO_PIXELS, 0, 34, 0, 0 )
#define DEMO_REDRAW()           sp1_UpdateNow()

// An SP1 sprite of 16x16 pixels that moves by pixels has 3 columns of 3
// cells.  The graphic is the one JSP uses (JSP takes SP1's sprite format):
// each of its 2 columns is 24 pixel rows, of 1 byte (LOAD1) or 2 (MASK2).
#ifdef DEMO_LOAD1
#define DEMO_SP1_LB     SP1_DRAW_LOAD1LB
#define DEMO_SP1_MID    SP1_DRAW_LOAD1
#define DEMO_SP1_RB     SP1_DRAW_LOAD1RB
#define DEMO_SP1_TYPE   SP1_TYPE_1BYTE
#define DEMO_SP1_COL    24
#else
#define DEMO_SP1_LB     SP1_DRAW_MASK2LB
#define DEMO_SP1_MID    SP1_DRAW_MASK2
#define DEMO_SP1_RB     SP1_DRAW_MASK2RB
#define DEMO_SP1_TYPE   SP1_TYPE_2BYTE
#define DEMO_SP1_COL    48
#endif

#define DEMO_SP1_BG     128     // tile code of the background

struct sp1_Rect demo_screen = { 0, 0, 32, 24 };
struct sp1_Rect demo_banner = { 20, 0, 32, 4 };
uint8_t         demo_ink;       // ink of the sprite being made

void demo_lib_init( void ) {
    sp1_Initialize( SP1_IFLAG_MAKE_ROTTBL | SP1_IFLAG_OVERWRITE_TILES | SP1_IFLAG_OVERWRITE_DFILE,
                    DEMO_ATTR_BG, DEMO_SP1_BG );
    sp1_TileEntry( DEMO_SP1_BG, demo_bg_tile );
    sp1_ClearRectInv( &demo_banner, DEMO_ATTR_TEXT, ' ', SP1_RFLAG_TILE | SP1_RFLAG_COLOUR );
    sp1_Invalidate( &demo_screen );
}

void demo_print( uint8_t row, uint8_t col, const char *s ) {
    while ( *s )
        sp1_PrintAtInv( row, col++, DEMO_ATTR_TEXT, *s++ );
}

// sp1_IterateSprChar hook: the sprite's ink over the background's paper
static void demo_set_ink( uint16_t count, struct sp1_cs *c ) {
    (void)count;
    c->attr_mask = 0xF8;
    c->attr = demo_ink;
}

demo_sprite_t *demo_new_sprite( uint8_t ink ) __z88dk_fastcall {
    struct sp1_ss *sp = sp1_CreateSpr( DEMO_SP1_LB, DEMO_SP1_TYPE, 3, 0, demo_i );
    if ( !sp || !sp1_AddColSpr( sp, DEMO_SP1_MID, 0, DEMO_SP1_COL, demo_i )
             || !sp1_AddColSpr( sp, DEMO_SP1_RB, 0, 0, demo_i ) ) {
        zx_border( INK_RED );           // out of heap: stop here
        for ( ;; ) ;
    }
    demo_ink = ink;
    sp1_IterateSprChar( sp, demo_set_ink );
    return sp;
}

#endif  // DEMO_SP1

///////////////////////////////////////////////////////////////////////////////
// The demo
///////////////////////////////////////////////////////////////////////////////

// sprite motion state — file scope, kept off the small Spectrum stack
struct demo_ball_s {
    demo_sprite_t *sp;
    uint8_t x, y;
    int8_t  dx, dy;
    uint8_t xmin, xmax;         // x and y bounce between these
    uint8_t ymin, ymax;
};

struct demo_ball_s  demo_balls[ DEMO_MAX ];
uint8_t             demo_n;         // sprites on screen
uint8_t             demo_travel;    // pixels they move sideways between bounces

volatile uint8_t    demo_frames;    // counts frame interrupts
uint8_t             demo_t0;        // demo_frames when the current update started
uint16_t            demo_late;      // updates that missed their frame
uint8_t             demo_red;       // the border is red

uint8_t             demo_lane;
uint16_t            demo_u;
uint8_t             demo_im2_page;
char                demo_count[ 3 ];

// The library changes IY, which the ROM's IM 1 interrupt routine needs (for
// JSP see doc/ENGINE.md), so the demo runs in IM 2 with a routine of its own,
// which only counts frames.
static void demo_isr( void ) __naked {
    __asm
    push af
    ld a, (_demo_frames)
    inc a
    ld (_demo_frames), a
    pop af
    ei
    ret
    __endasm;
}

// Install demo_isr in IM 2; call with interrupts disabled.
static void demo_im2_init( void ) {
    memset( (void *)IM2_TABLE, IM2_VECTOR, 257 );
    *( uint8_t * )IM2_JP = 0xC3;                        // JP demo_isr
    *( uint16_t * )( IM2_JP + 1 ) = (uint16_t)demo_isr;
    demo_im2_page = IM2_TABLE >> 8;
    __asm
    ld a, (_demo_im2_page)
    ld i, a
    im 2
    __endasm;
}

// Place the first n sprites at their starting points.  Sprite i runs in lane
// i % DEMO_LANES, so the sprites spread over the lanes.
void demo_setup( uint8_t n ) __z88dk_fastcall {
    struct demo_ball_s *b;

    demo_n = n;
    // the fullest lane has ( n + DEMO_LANES - 1 ) / DEMO_LANES sprites; the room
    // it leaves them to move sideways is the same in every lane, so the whole
    // movement repeats every 2 * demo_travel pixels
    demo_travel = 256 - 16 - ( ( n + DEMO_LANES - 1 ) / DEMO_LANES - 1 ) * DEMO_LANE_PX;
    for ( demo_i = 0, b = demo_balls; demo_i < n; demo_i++, b++ ) {
        demo_lane = demo_i % DEMO_LANES;
        b->xmin = ( demo_i / DEMO_LANES ) * DEMO_LANE_PX;
        b->xmax = b->xmin + demo_travel;
        b->ymin = demo_lane * DEMO_LANE_PX;
        b->ymax = b->ymin + DEMO_BOB_PX;
        if ( demo_lane & 1 ) {
            b->x = b->xmax;   b->dx = -DEMO_STEP;
            b->y = b->ymax;   b->dy = -DEMO_STEP;
        } else {
            b->x = b->xmin;   b->dx = DEMO_STEP;
            b->y = b->ymin;   b->dy = DEMO_STEP;
        }
        DEMO_DRAW( b->sp, b->x, b->y );
    }
}

// Put n sprites on screen, show the count in the banner and wait for the next
// frame interrupt.
void demo_start( uint8_t n ) __z88dk_fastcall {
    demo_setup( n );
    demo_count[ 0 ] = n < 10 ? ' ' : '0' + n / 10;
    demo_count[ 1 ] = '0' + n % 10;
    demo_print( 21, 3, demo_count );
    DEMO_REDRAW();
    intrinsic_halt();
    demo_t0 = demo_frames;
    demo_late = 0;
}

// One update: move every sprite one step, then redraw.
void demo_update( void ) {
    struct demo_ball_s *b;

    for ( demo_i = demo_n, b = demo_balls; demo_i; demo_i--, b++ ) {
        b->x += b->dx;
        if ( b->x == b->xmin || b->x == b->xmax )   b->dx = -b->dx;
        b->y += b->dy;
        if ( b->y == b->ymin || b->y == b->ymax )   b->dy = -b->dy;
        DEMO_MOVE( b->sp, b->x, b->y );
    }
    DEMO_REDRAW();
}

// Wait for the frame interrupt that ends the current update's period.  If that
// interrupt has already gone by, the update is late: it ends at the next one.
void demo_sync( void ) {
    do
        intrinsic_halt();
    while ( (uint8_t)( demo_frames - demo_t0 ) < DEMO_PERIOD );
    if ( (uint8_t)( demo_frames - demo_t0 ) != DEMO_PERIOD ) {
        demo_late++;
        zx_border( INK_RED );
        demo_red = 1;
    } else if ( demo_red ) {
        zx_border( INK_BLACK );
        demo_red = 0;
    }
    demo_t0 = demo_frames;
}

// Run n updates.  The search and the demo itself both run their updates here,
// so an update has the same time in both.
void demo_run( uint16_t n ) __z88dk_fastcall {
    for ( demo_u = n; demo_u; demo_u-- ) {
        demo_update();
        demo_sync();
    }
}

#ifdef DEMO_CALIBRATE
uint8_t demo_max;       // the largest count that never missed a frame

// Marker hooked by address in tools/zx-demo-max.jds: the search is over.  The
// nop keeps it apart: z88dk aliases every ret-only function to one shared ret.
void demo_done( void ) __naked { __asm nop __endasm; __asm ret __endasm; }

// Try 1, 2, 3... sprites until an update misses its frame; return the last
// count that never did.  Each count runs for one whole repeat of the movement.
uint8_t demo_calibrate( void ) {
    for ( demo_max = 1; demo_max <= DEMO_MAX; demo_max++ ) {
        demo_start( demo_max );
        demo_run( 2 * demo_travel / DEMO_STEP );
        if ( demo_late ) {
            DEMO_PARK( demo_balls[ demo_max - 1 ].sp );
            break;
        }
    }
    demo_max--;
    demo_done();
    return demo_max;
}
#endif

void main( void ) {
    intrinsic_di();
    demo_im2_init();
    zx_border( INK_BLACK );
    demo_lib_init();
    demo_print( 21, 6, DEMO_TYPE_NAME " SPRITES AT " DEMO_FPS_NAME " FPS" );
    demo_print( 22, 4, "16x16 PIXELS, ALL MOVING" );
    for ( demo_i = 0; demo_i < DEMO_MAX; demo_i++ )
        demo_balls[ demo_i ].sp = demo_new_sprite( INK_RED + demo_i % 6 );
    intrinsic_ei();

#ifdef DEMO_CALIBRATE
    demo_start( demo_calibrate() );
#else
    demo_start( DEMO_SPRITES );
#endif
    for ( ;; )
        demo_run( 0xFFFF );
}
