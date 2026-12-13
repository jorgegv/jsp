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
#include <spectrum.h>
#include <intrinsic.h>

#include "jsp.h"

// Stack in uncontended RAM, just below the IM 2 vector table (0xE600).
#pragma output REGISTER_SP = 0xE600

extern uint8_t test_sprite_mask2_pixels[];
extern uint8_t test_sprite_load1_pixels[];

#ifdef DEMO_LOAD1
#define DEMO_PIXELS     test_sprite_load1_pixels
#define DEMO_TYPE       JSP_TYPE_LOAD1
#define DEMO_TYPE_NAME  "LOAD1"
#else
#define DEMO_PIXELS     test_sprite_mask2_pixels
#define DEMO_TYPE       JSP_TYPE_MASK2
#define DEMO_TYPE_NAME  "MASK2"
#endif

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
#if JSP_SPRITE_REGISTRY_SIZE < DEMO_MAX
#error "build with -DJSP_SPRITE_REGISTRY_SIZE=35 or more"
#endif

// sprite motion state — file scope, kept off the small Spectrum stack
struct demo_ball_s {
    struct jsp_sprite_s *sp;
    uint8_t x, y;
    int8_t  dx, dy;
    uint8_t xmin, xmax;         // x and y bounce between these
    uint8_t ymin, ymax;
};

struct jsp_sprite_s demo_pool[ DEMO_MAX ];
struct demo_ball_s  demo_balls[ DEMO_MAX ];
uint8_t             demo_n;     // sprites on screen
uint8_t             demo_travel;    // pixels they move sideways between bounces

volatile uint8_t    demo_frames;    // counts frame interrupts
uint8_t             demo_t0;        // demo_frames when the current update started
uint16_t            demo_late;      // updates that missed their frame
uint8_t             demo_red;       // the border is red

// loop counters / scratch — file scope per the CLAUDE.md guideline
uint8_t             demo_i, demo_lane;
uint16_t            demo_u;

// background: one dot per cell
uint8_t demo_bg_tile[ 8 ] = { 0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00 };

struct jsp_rect      demo_screen = { 0, 0, 32, 24 };
struct jsp_rect      demo_banner = { 20, 0, 32, 4 };
struct jsp_print_ctx demo_ctx = JSP_PRINT_CTX_INIT( demo_banner, BRIGHT | PAPER_BLACK | INK_WHITE );
char                 demo_count[ 3 ];

// IM 2: JSP changes IY, which the ROM IM 1 interrupt routine needs
// (doc/ENGINE.md), so the demo has its own routine, which only counts frames.
// Vector table: 257 bytes of 0xE7 at 0xE600 (I = 0xE6) and a JP to the routine
// at 0xE7E7, in free RAM between the program and the JSP tables (0xE840).
#define IM2_TABLE           0xE600
#define IM2_VECTOR          0xE7
#define IM2_JP              0xE7E7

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
    __asm
    ld a, 0xE6          ; I = IM2_TABLE >> 8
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
        jsp_draw_sprite( b->sp, b->x, b->y );
    }
}

// Show the sprite count in the banner.
void demo_print_count( uint8_t n ) __z88dk_fastcall {
    demo_count[ 0 ] = n < 10 ? ' ' : '0' + n / 10;
    demo_count[ 1 ] = '0' + n % 10;
    jsp_print_set_pos( &demo_ctx, 21, 3 );
    jsp_print_string( &demo_ctx, demo_count );
}

// Put n sprites on screen and wait for the next frame interrupt.
void demo_start( uint8_t n ) __z88dk_fastcall {
    demo_setup( n );
    demo_print_count( n );
    jsp_redraw();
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
        jsp_move_sprite( b->sp, b->x, b->y );
    }
    jsp_redraw();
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
        for ( demo_u = 2 * demo_travel / DEMO_STEP; demo_u; demo_u-- ) {
            demo_update();
            demo_sync();
        }
        if ( demo_late ) {
            jsp_sprite_park( demo_balls[ demo_max - 1 ].sp );
            break;
        }
    }
    demo_max--;
    demo_done();
    return demo_max;
}
#endif

void main( void ) {
    struct jsp_sprite_s *sp;

    intrinsic_di();
    demo_im2_init();
    zx_border( INK_BLACK );
    jsp_init( demo_bg_tile, BRIGHT | PAPER_BLACK | INK_BLUE );
    jsp_clear_rect( &demo_banner, BRIGHT | PAPER_BLACK | INK_WHITE, ' ',
                    JSP_RFLAG_TILE | JSP_RFLAG_COLOUR );
    jsp_print_set_pos( &demo_ctx, 21, 6 );
    jsp_print_string( &demo_ctx, DEMO_TYPE_NAME " SPRITES AT " DEMO_FPS_NAME " FPS" );
    jsp_print_set_pos( &demo_ctx, 22, 4 );
    jsp_print_string( &demo_ctx, "16x16 PIXELS, ALL MOVING" );
    jsp_invalidate_rect( &demo_screen );

    jsp_sprite_pool_init( demo_pool, DEMO_MAX );
    for ( demo_i = 0; demo_i < DEMO_MAX; demo_i++ ) {
        sp = jsp_sprite_alloc( 2, 2 );
        sp->pixels = DEMO_PIXELS;
        sp->type_ptr = DEMO_TYPE;
        jsp_sprite_set_color( sp, INK_RED + demo_i % 6, 0xF8 );
        demo_balls[ demo_i ].sp = sp;
    }
    intrinsic_ei();

#ifdef DEMO_CALIBRATE
    demo_start( demo_calibrate() );
#else
    demo_start( DEMO_SPRITES );
#endif
    for ( ;; ) {
        demo_update();
        demo_sync();
    }
}
