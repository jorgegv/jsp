// test_cpc_stress — PRNG-driven stress scenario for the CPC library: the
// correctness anchor of the CPC redraw / compositing / deferred-operation paths.
//
// The CPC counterpart of tests/zx/test_stress.c (read its header first: the
// design is the same, and so are most of the phases).  A fixed-seed PRNG drives
// a long sequence of steps; a step is a small batch of operations on the public
// JSP API, then jsp_redraw(), then the whole CPC screen (0xC000-0xFFFF, the
// 16K including the unused 48 bytes of each 2K line block) and the guard zone
// that follows it when the address wraps (0x0000-0x11FF: page 0 and 4.25K of
// guard bytes, where a write past 0xFFFF would land) are folded into a
// 32-bit running hash.  The hash after step k depends on every frame drawn up to
// step k, so two libraries that give the same hash after every step have drawn
// the same frames; the first step that differs is the first frame that differs.
// What the draw / move / alloc / in_rect calls return is folded in, and so are
// two checks made at every step: IX given back to the caller, and the interrupt
// state left as found.
//
// It runs under z88dk-ticks, not on a CPC: built with
// `zcc +cpc -crt0=tests/cpc/ticks_crt0.asm` (a CPC build of the library, with a
// startup that needs no firmware; see that file), and run with
//   z88dk-ticks -l <org> -iochar 35 -int <period> -end ticks_exit
// One reason is reproducibility (z88dk-ticks is exact and deterministic, needs
// no display and runs anywhere), the other is speed: a run of the whole
// scenario takes seconds, so it runs for every CPC configuration (mode token x
// cell model), each with its own trail in tests/refs/cpc/stress/.
//
// Interrupts.  Four steps out of five run with the interrupts enabled, in IM 1,
// with z88dk-ticks raising one every <period> T-states (-int; make cpc-stress
// uses 1999).  The routine at
// 0x0038 (stress_isr) writes 14 bytes below the stack pointer of whatever it
// interrupts and leaves garbage in AF', so a library that keeps data below SP
// or in AF' draws something else.  The hashes do not depend on where the
// interrupts fall: a run with other periods (make cpc-stress-layouts) must give
// the same trail.
//
// Sentinel steps: as on the ZX, the last phases fill the screen with a pattern
// before the operations of each step, so the hash pins the exact set of cells
// each step redraws.
//
// Output on the z88dk-ticks character port (35 = 0x23, ASCII):
//   T <step> <hash>                one line per step
//   INTS <n>                       interrupts taken (for the record: not in the trail)
//   STRESS steps=<n> hash=<hash>   after the last step
//   END
//
// Differences to the ZX scenario, all forced by the CPC: no attributes (the
// colour calls are made, and do nothing on the screen), no ROM font (tiles are
// PRNG data or two fixed patterns, JSP_CELL_BYTES each), a screen of 25 rows and
// JSP_GRID_COLS columns, 16-bit sprite X, and the per-mode pixel geometry:
// sprite sizes are given in pixels as on the ZX (cols = width / sprite pixels
// per byte, as DEFINE_SPRITE does) and X positions are the ZX ones scaled to the
// screen width (XS), or measured from the right edge for the ones that cross it
// (XE).  The second animation frame of every graphic is the first one, one
// pixel line further on (no memory for a copy: Mode 0 graphics are four times
// the Mode 2 ones).  The tall shape is 16x128 pixels (ZX: 24x128) and the wide
// one 64x16 (ZX: 96x16); in Mode 0, 8x128 and 32x16.
// In the _IMASK modes the transparent sprites are IMASK (graph only); there
// the MASK2 role and its wrappers are the IMASK ones.

#include <stdint.h>
#include <intrinsic.h>

#include "jsp.h"

/////////////////////////////////////////////////////////////////////////
// Per-mode geometry and assets
/////////////////////////////////////////////////////////////////////////

#if defined( CPC_MODE2 ) || defined( CPC_MODE2_FAST )
  #define SCREEN_W  640
#elif defined( CPC_MODE1 ) || defined( CPC_MODE1_FAST ) || defined( CPC_MODE1_MONO ) || defined( CPC_MODE1_IMASK )
  #define SCREEN_W  320
#else
  #define SCREEN_W  160
#endif

#if defined( CPC_MODE2 ) || defined( CPC_MODE2_FAST ) || defined( CPC_MODE1_MONO )
  extern uint8_t test_sprite_mask2_pixels[];
  extern uint8_t test_sprite_load1_pixels[];
  #define BALL_M    test_sprite_mask2_pixels
  #define BALL_L    test_sprite_load1_pixels
#elif defined( CPC_MODE1 ) || defined( CPC_MODE1_FAST )
  extern uint8_t test_sprite_mask2_m1_pixels[];
  extern uint8_t test_sprite_load1_m1_pixels[];
  #define BALL_M    test_sprite_mask2_m1_pixels
  #define BALL_L    test_sprite_load1_m1_pixels
#elif defined( CPC_MODE1_IMASK )
  extern uint8_t test_sprite_imask_m1_pixels[];
  extern uint8_t test_sprite_load1_m1_pixels[];
  #define BALL_M    test_sprite_imask_m1_pixels
  #define BALL_L    test_sprite_load1_m1_pixels
#elif defined( CPC_MODE0 ) || defined( CPC_MODE0_FAST )
  extern uint8_t test_sprite_mask2_m0_pixels[];
  extern uint8_t test_sprite_load1_m0_pixels[];
  #define BALL_M    test_sprite_mask2_m0_pixels
  #define BALL_L    test_sprite_load1_m0_pixels
#else   // CPC_MODE0_IMASK
  extern uint8_t test_sprite_imask_m0_pixels[];
  extern uint8_t test_sprite_load1_m0_pixels[];
  #define BALL_M    test_sprite_imask_m0_pixels
  #define BALL_L    test_sprite_load1_m0_pixels
#endif

// The transparent sprite type: MASK2 ((mask, graph) pairs, 2 bytes per line),
// or IMASK in the _IMASK modes (graph only, 1 byte per line).
#if defined( CPC_MODE0_IMASK ) || defined( CPC_MODE1_IMASK )
  #define TYPE_M                JSP_TYPE_IMASK
  #define draw_sprite_m         jsp_draw_sprite_imask
  #define move_sprite_m         jsp_move_sprite_imask
  #define move_sprite_m_frame   jsp_move_sprite_imask_frame
  #define M_BPL                 1
#else
  #define TYPE_M                JSP_TYPE_MASK2
  #define draw_sprite_m         jsp_draw_sprite_mask2
  #define move_sprite_m         jsp_move_sprite_mask2
  #define move_sprite_m_frame   jsp_move_sprite_mask2_frame
  #define M_BPL                 2
#endif

#define COLS        JSP_GRID_COLS                       // 80 / 40 / 20
#define ROWS        JSP_GRID_ROWS                       // 25
#define CELL_W      ( SCREEN_W / JSP_GRID_COLS )        // cell width in pixels: 8 (pixel cells) or 2/4/8 (byte cells)
#define SPR_PPB     JSP_SPRITE_PPB                      // sprite pixels per graphic byte
#define C( zx )     ( (uint8_t)( (uint16_t)( zx ) * COLS / 32 ) )          // a ZX column, scaled
#define XS( zx )    ( (uint16_t)( (uint32_t)( zx ) * SCREEN_W / 256 ) )    // a ZX x, scaled
#define XE( zx )    ( (uint16_t)( SCREEN_W - ( 256 - ( zx ) ) ) )          // a ZX x near the right edge
#define YE( zx )    ( (uint8_t)( ( zx ) + 8 ) )                            // a ZX y near the bottom edge

#define TICKS_PORT  0x23        // z88dk-ticks -iochar 35
#define RND_SEED    0x2A6D      // any value but 0
#define GUARD_VALUE 0xA5        // fills 0x0000-0x11FF (but the JP at 0x0038), which the hash covers too

/////////////////////////////////////////////////////////////////////////
// PRNG: 16-bit xorshift (7,9,8), period 65535
/////////////////////////////////////////////////////////////////////////

static uint16_t rnd_state;

static uint16_t rnd16( void ) {
    rnd_state ^= rnd_state << 7;
    rnd_state ^= rnd_state >> 9;
    rnd_state ^= rnd_state << 8;
    return rnd_state;
}

static uint8_t rnd8( void ) {
    return (uint8_t)( rnd16() >> 8 );
}

// uniform in 0..n-1
static uint8_t rnd_n( uint8_t n ) __z88dk_fastcall {
    return (uint8_t)( ( (uint16_t)rnd8() * n ) >> 8 );
}

// uniform in 0..n-1, 16 bits
static uint16_t rnd_n16( uint16_t n ) __z88dk_fastcall {
    return (uint16_t)( ( (uint32_t)rnd16() * n ) >> 16 );
}

/////////////////////////////////////////////////////////////////////////
// Running hash, as on the ZX (see tests/zx/test_stress.c): two 16-bit lanes,
// h = ( h * x mod x^16+x^5+x^3+x^2+1 ) + word, s = s + h, one 16-bit word at a
// time over the screen, 0xC000-0xFFFF, then on past the wrap over 0x0000-0x11FF:
// 10496 words.  The address of stress_isr in the JP at 0x0038 moves with the
// link layout, so end_step() replaces it by its distance to stress_isr (0 when
// intact) while the hash runs.
// SP walks the memory: end_step() disables the interrupts first.
/////////////////////////////////////////////////////////////////////////

static uint16_t hash_h, hash_s;
static uint16_t hash_sp;

static void hash_screen( void ) __naked {
    __asm
    ld (_hash_sp),sp
    ld sp,0xC000
    ld hl,(_hash_h)
    ld de,(_hash_s)
    exx
    ld bc,512           ; 512 * 16 words = the 16K screen
hash_loop:
    exx
    REPT 16
    pop bc              ; next word
    add hl,hl           ; h * x ...
    jr nc,ASMPC+6
    ld a,l
    xor 0x2D            ; ... mod the polynomial
    ld l,a
    add hl,bc           ; + word
    ex de,hl
    add hl,de           ; s + h
    ex de,hl
    ENDR
    exx
    dec bc
    ld a,b
    or c
    jp nz,hash_loop
    ld sp,0x0000
    ld bc,144           ; 144 * 16 words = 0x0000-0x11FF, past the wrap
hash_loop_guard:
    exx
    REPT 16
    pop bc              ; next word
    add hl,hl           ; h * x ...
    jr nc,ASMPC+6
    ld a,l
    xor 0x2D            ; ... mod the polynomial
    ld l,a
    add hl,bc           ; + word
    ex de,hl
    add hl,de           ; s + h
    ex de,hl
    ENDR
    exx
    dec bc
    ld a,b
    or c
    jp nz,hash_loop_guard
    exx
    ld (_hash_h),hl
    ld (_hash_s),de
    ld sp,(_hash_sp)
    ret
    __endasm;
}

// Fold the result of an API call into the hash (order-sensitive, bijective).
static void fold( uint8_t v ) __z88dk_fastcall {
    hash_s = (uint16_t)( ( hash_s << 1 ) | ( hash_s >> 15 ) ) + ( v ? 2 : 1 );
}

static uint16_t ix_main;        // IX in main(), so in end_step() too

static uint16_t get_ix( void ) __naked {
    __asm
    push ix
    pop hl
    ret
    __endasm;
}

// 1 if the interrupts are enabled (LD A,I copies IFF2 to P/V)
static uint8_t ints_enabled( void ) __naked {
    __asm
    ld l,1
    ld a,i
    ret pe
    dec l
    ret
    __endasm;
}

/////////////////////////////////////////////////////////////////////////
// Interrupts: IM 1, a JP at 0x0038 to stress_isr (the whole 64K is RAM).
/////////////////////////////////////////////////////////////////////////

#ifdef STRESS_NO_INTS
#define INTS_ON( n )    0
#else
#define INTS_ON( n )    ( (n) % 5 != 0 )
#endif

static uint16_t isr_count;      // interrupts taken: depends on timing, not hashed
static uint16_t isr_jp;         // the JP target at 0x0039 while the hash runs
static uint8_t  ints_on;        // the interrupt state the current step runs in
static uint8_t  int_bad;        // a library call of the step left another one

static void stress_isr( void ) __naked {
    __asm
    push af
    push hl
    ld hl,(_isr_count)
    inc hl
    ld a,h
    or l
    jr nz,isr_counted
    inc hl              ; never 0 again: it wraps around, and 0 at the end is "NO INTERRUPTS"
isr_counted:
    ld (_isr_count),hl
    ld hl,0xD27B        ; garbage
    push hl
    push hl
    push hl
    push hl
    pop af
    ex af,af            ; the alternate AF = garbage
    pop hl
    pop hl
    pop hl
    pop hl
    pop af
    ei
    ret
    __endasm;
}

static void im1_init( void ) {
    *(uint8_t *)0x0038 = 0xC3;                              // JP stress_isr
    *(uint16_t *)0x0039 = (uint16_t)stress_isr;
    __asm
    im 1
    __endasm;
}

static void chk_ints( void ) {
    if ( ints_enabled() != ints_on )
        int_bad = 1;
}

/////////////////////////////////////////////////////////////////////////
// Text output on the z88dk-ticks character port
/////////////////////////////////////////////////////////////////////////

static char  txt[ 40 ];
static char *txt_p;

static const uint16_t pow10[ 5 ] = { 10000, 1000, 100, 10, 1 };

static void ticks_putc( uint8_t c ) __z88dk_fastcall __naked {
    __asm
    ld a,l
    ld bc,TICKS_PORT
    out (c),a
    ret
    __endasm;
    (void)c;
}

static void txt_str( const char *s ) __z88dk_fastcall {
    while ( *s )
        *txt_p++ = *s++;
}

static void txt_hex( uint16_t v ) __z88dk_fastcall {
    uint8_t i, d;
    for ( i = 0; i < 4; i++ ) {
        d = (uint8_t)( v >> 12 );
        *txt_p++ = ( d < 10 ) ? '0' + d : 'A' - 10 + d;
        v <<= 4;
    }
}

static void txt_dec( uint16_t v ) __z88dk_fastcall {
    uint8_t i, d, started = 0;
    for ( i = 0; i < 5; i++ ) {
        d = 0;
        while ( v >= pow10[ i ] ) {
            v -= pow10[ i ];
            d++;
        }
        if ( d || started || i == 4 ) {
            *txt_p++ = '0' + d;
            started = 1;
        }
    }
}

// NUL-terminate txt[] and send it as one line
static void txt_out( void ) {
    *txt_p = 0;
    for ( txt_p = txt; *txt_p; txt_p++ )
        ticks_putc( *txt_p );
    ticks_putc( '\n' );
}

/////////////////////////////////////////////////////////////////////////
// The arena: the data the library reaches through pointers this program hands
// it (sprite graphics, tiles, clip rects, the sprite pool), laid out by hand at
// fixed addresses, some pieces across a page boundary on purpose (take()).
// main() fills it with PRNG bytes first.
/////////////////////////////////////////////////////////////////////////

#ifdef JSP_LONE_SPRITES         // a longer program, and MONO's data block starts at 0xB0B3
#define ARENA_START 0x7300
#define ARENA_END   0xA700
#else
#define ARENA_START 0x6700      // the program ends below (tools/cpc-stress.sh checks it, layouts included); a
                                // whole page up from 0x6200 in C4, three more in C5 (MONO's kernels), one
                                // more in C6 (1_mono pixel + its largest layout pad reached 0x6601), so the
                                // take()n pieces keep their page offsets and the PRNG bytes: the same
                                // scenario, the same trails
#define ARENA_END   0x9B00      // the stack is above: it starts at the JSP data block, 0xA066 or higher (REGISTER_SP)
#endif
#define MAX_GAPS    32
static uint8_t  *arena_p;
static uint8_t  *gap_p[ MAX_GAPS ];
static uint16_t  gap_n[ MAX_GAPS ];
static uint8_t   gaps;

// n bytes, the first `before` of them just before a page boundary; before == 0:
// wherever, in a gap skipped earlier if one holds them
static uint8_t *take( uint16_t n, uint8_t before ) {
    uint8_t *p;
    uint8_t  i;
    if ( before ) {
        p = (uint8_t *)( ( ( (uint16_t)arena_p + before + 255 ) & 0xFF00 ) - before );
        if ( gaps < MAX_GAPS ) {
            gap_p[ gaps ]   = arena_p;
            gap_n[ gaps++ ] = (uint16_t)( p - arena_p );
        }
        arena_p = p;
    } else {
        for ( i = 0; i < gaps; i++ )
            if ( gap_n[ i ] >= n ) {
                p = gap_p[ i ];
                gap_p[ i ] += n;
                gap_n[ i ] -= n;
                return p;
            }
    }
    p = arena_p;
    arena_p += n;
    if ( (uint16_t)arena_p > ARENA_END ) {      // the scenario outgrew the arena: no END
        txt_p = txt;
        txt_str( "ARENA FULL" );
        txt_out();
        for ( ;; ) ;
    }
    return p;
}

/////////////////////////////////////////////////////////////////////////
// Sprite graphics (tools/gfxgen.pl layout): 8 padding lines, then for each
// column its rows*8 data lines followed by 8 padding lines.  MASK2: 2 bytes per
// line (mask, graph), padding (0xFF, 0x00); LOAD1 and IMASK: 1 byte per line,
// padding 0x00.
/////////////////////////////////////////////////////////////////////////

#define NUM_SHAPES  5
#define SHAPE_TALL  5
#define SHAPE_WIDE  6
// shapes in pixels, as on the ZX but for the big ones: tall 16x128 (ZX
// 24x128) and wide 64x16 (ZX 96x16); in Mode 0 (2 px per byte) tall 8x128 and
// wide 32x16, so that the Mode 0 graphics fit the arena
#if SPR_PPB == 2
static const uint8_t shape_w[ 7 ] = { 8, 16, 16, 24, 32,   8, 32 };
#else
static const uint8_t shape_w[ 7 ] = { 8, 16, 16, 24, 32,  16, 64 };
#endif
static const uint8_t shape_h[ 7 ] = { 8, 16, 24, 16, 32, 128, 16 };
#define SHAPE_ROWS( s )     ( shape_h[ s ] >> 3 )
#define SHAPE_COLS( s )     ( shape_w[ s ] / SPR_PPB )
#define SHAPE_CELLS( s )    ( ( shape_w[ s ] + CELL_W - 1 ) / CELL_W )      // cell columns it spans (aligned)

#define NUM_GFX         ( 7 * 4 )
#define GFX_LOAD1       2
#define GFX_BALL_MASK2  4
#define GFX_BALL_LOAD1  6

static uint8_t *gfx[ NUM_GFX ];

static const uint8_t gfx_split[ NUM_GFX ] = {
     24, 0,  12, 0,     // 1x1
      0, 0,   0, 0,     // 2x2 (the ball assets)
    104, 0,   0, 0,     // 3x2
      0, 0,  42, 0,     // 2x3
     49, 0,   0, 0,     // 4x4
     16, 0, 108, 0,     // tall
    117, 0,  68, 0,     // wide
};

static uint8_t  gg_i, gg_s, gg_c, gg_k, gg_lines, gg_cols;
static uint16_t gg_n;
static uint8_t *gg_p;

static void gen_gfx( void ) {
    for ( gg_i = 0; gg_i < NUM_GFX; gg_i++ ) {
        gg_s = gg_i >> 2;
        if ( gg_i & 1 ) {           // frame 1: frame 0 one line on (big shapes: frame 0)
            gfx[ gg_i ] = gfx[ gg_i - 1 ];
            if ( gg_s < SHAPE_TALL )
                gfx[ gg_i ] += ( gg_i & GFX_LOAD1 ) ? 1 : M_BPL;
            continue;
        }
        if ( gg_i == GFX_BALL_MASK2 ) {
            gfx[ gg_i ] = BALL_M;
            continue;
        }
        if ( gg_i == GFX_BALL_LOAD1 ) {
            gfx[ gg_i ] = BALL_L;
            continue;
        }
        gg_lines = (uint8_t)( SHAPE_ROWS( gg_s ) << 3 );
        gg_cols  = SHAPE_COLS( gg_s );
        gg_n     = 8 + (uint16_t)gg_cols * ( gg_lines + 8 );     // lines
#if M_BPL == 2
        if ( gg_i & GFX_LOAD1 ) {
#else
        {
#endif
            gg_p = take( gg_n, gfx_split[ gg_i ] );
            gfx[ gg_i ] = gg_p + 8;
            for ( gg_k = 8; gg_k; gg_k-- )
                *gg_p++ = 0x00;
            for ( gg_c = gg_cols; gg_c; gg_c-- ) {
                for ( gg_k = gg_lines; gg_k; gg_k-- )
                    *gg_p++ = rnd8();
                for ( gg_k = 8; gg_k; gg_k-- )
                    *gg_p++ = 0x00;
            }
        }
#if M_BPL == 2
        else {
            gg_p = take( gg_n << 1, gfx_split[ gg_i ] );
            gfx[ gg_i ] = gg_p + 16;
            for ( gg_k = 8; gg_k; gg_k-- ) {
                *gg_p++ = 0xFF;
                *gg_p++ = 0x00;
            }
            for ( gg_c = gg_cols; gg_c; gg_c-- ) {
                for ( gg_k = gg_lines; gg_k; gg_k-- ) {
                    *gg_p++ = rnd8();   // mask: 1 = transparent
                    *gg_p++ = rnd8();   // graph
#ifdef JSP_MONO_SECOND_PEN              // both bits 1: the sprite's pen without the option, so the same trail
                    gg_p[ -2 ] &= ~gg_p[ -1 ];
#endif
                }
                for ( gg_k = 8; gg_k; gg_k-- ) {
                    *gg_p++ = 0xFF;
                    *gg_p++ = 0x00;
                }
            }
        }
#endif
    }
}

/////////////////////////////////////////////////////////////////////////
// Tiles (JSP_CELL_BYTES each; no ROM font on the CPC)
/////////////////////////////////////////////////////////////////////////

#define NUM_TILES       8
#define TILE_IDX        128     // tile-table indexes 128..135 hold tiles 0..7
static uint8_t *tiles;          // 8 tiles
static uint8_t *xtiles;         // 2 tiles, a page boundary in the middle

#define TILE( k )       ( tiles + (uint16_t)( k ) * JSP_CELL_BYTES )
#define XTILE( k )      ( xtiles + ( k ) )      // a tile-sized window: k = 1..7 lies across the boundary

static void gen_tiles( void ) {
    uint16_t i;
    tiles  = take( NUM_TILES * JSP_CELL_BYTES, 0 );
    xtiles = take( 2 * JSP_CELL_BYTES, JSP_CELL_BYTES );
    for ( i = 0; i < NUM_TILES * JSP_CELL_BYTES; i++ )
        tiles[ i ] = rnd8();
    for ( i = 0; i < 2 * JSP_CELL_BYTES; i++ )
        xtiles[ i ] = rnd8();
    for ( i = 0; i < JSP_CELL_BYTES; i++ ) {
        tiles[ i ] = 0xFF;                                          // tile 0: solid
        tiles[ JSP_CELL_BYTES + i ] = ( i & 1 ) ? 0x55 : 0xAA;      // tile 1: checkerboard
    }
}

// one of the 8 tiles, or a tile across the page boundary
static uint8_t *rnd_tile( void ) {
    uint8_t r = rnd8();
    if ( r & 0x80 )
        return XTILE( r & 7 );
    return TILE( r & 7 );
}

static const uint8_t attr_tab[ 8 ] = { 0x38, 0x78, 0x30, 0x68, 0x28, 0x47, 0x0F, 0x16 };

static uint8_t rnd_attr( void ) {
    uint8_t r = rnd8();
    if ( r & 0x18 )
        return attr_tab[ r & 7 ];
    return rnd8();
}

/////////////////////////////////////////////////////////////////////////
// Sprites ("actors"): 8 static ones and up to 12 from the pool
/////////////////////////////////////////////////////////////////////////

#define NUM_STATIC  8
#define NUM_POOL    12
#define NUM_ACTORS  ( NUM_STATIC + NUM_POOL )

DEFINE_SPRITE( st0, 16, 16, 0, 0, 0, TYPE_M );
DEFINE_SPRITE( st1, 16, 16, 0, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( st2,  8,  8, 0, 0, 0, TYPE_M );
DEFINE_SPRITE( st3,  8,  8, 0, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( st4, 16, 24, 0, 0, 0, TYPE_M );
DEFINE_SPRITE( st5, 24, 16, 0, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( st6, 32, 32, 0, 0, 0, TYPE_M );
DEFINE_SPRITE( st7, 32, 32, 0, 0, 0, JSP_TYPE_LOAD1 );

static struct jsp_sprite_s * const static_sprites[ NUM_STATIC ] = {
    &st0, &st1, &st2, &st3, &st4, &st5, &st6, &st7 };
static const uint8_t static_gfx[ NUM_STATIC ] = { 4, 6, 0, 2, 8, 14, 16, 18 };

static struct jsp_sprite_s *pool;

static void new_pool( uint8_t before ) __z88dk_fastcall {
    pool = (struct jsp_sprite_s *)take( NUM_POOL * sizeof( struct jsp_sprite_s ), before );
    jsp_sprite_pool_init( pool, NUM_POOL );
}

static struct jsp_sprite_s *a_sp[ NUM_ACTORS ];
static uint8_t  a_gfx[ NUM_ACTORS ];
static uint8_t  a_on[ NUM_ACTORS ];
static uint16_t a_x[ NUM_ACTORS ];
static uint8_t  a_y[ NUM_ACTORS ];
static int8_t   a_dx[ NUM_ACTORS ], a_dy[ NUM_ACTORS ];
static struct jsp_rect a_clip[ NUM_ACTORS ];

static uint8_t  ca;
static struct jsp_sprite_s *csp;
static uint16_t cx;
static uint8_t  cy;

// Clip rects (cells), the ZX ones with their columns scaled; in the arena
static const struct jsp_rect clip_init[ 8 ] = {
    {  0,       0,    COLS, 25 },   // the whole screen
    {  4,   C( 4 ), C( 24 ), 16 },
    {  8,  C( 10 ),  C( 6 ),  5 },
    {  5,   C( 5 ),       0, 10 },  // width 0: nothing is drawn
    {  5,   C( 5 ), C( 10 ),  0 },  // height 0: nothing is drawn
    { 20, COLS - 4,      10, 10 },  // beyond the bottom-right corner
    {  0,       0, COLS / 2, 12 },  // top-left quarter
    { 12, COLS / 2, C( 12 ),  8 },
};
static const uint8_t clip_split[ 8 ] = { 0, 1, 2, 0, 0, 0, 0, 3 };
static const uint8_t clip_order[ 8 ] = { 6, 1, 2, 3, 4, 5, 0, 7 };
static struct jsp_rect *clip_rects[ 8 ];

static struct jsp_rect *put_rect( const struct jsp_rect *r, uint8_t before ) {
    struct jsp_rect *q = (struct jsp_rect *)take( sizeof( struct jsp_rect ), before );
    q->row    = r->row;
    q->col    = r->col;
    q->width  = r->width;
    q->height = r->height;
    return q;
}

static void gen_clips( void ) {
    uint8_t i;
    for ( gg_i = 0; gg_i < 8; gg_i++ ) {
        i = clip_order[ gg_i ];
        gg_k = clip_split[ i ];
        if ( gg_k )
            put_rect( &clip_init[ 0 ], gg_k );
        clip_rects[ i ] = put_rect( &clip_init[ i ], gg_k );
        if ( gg_k )
            put_rect( &clip_init[ 0 ], gg_k );
    }
}
static struct jsp_rect clip_offscreen = { 2, COLS + 2, 4, 4 };

static const uint8_t colours[ 16 ] = {
    0x00, 0x00, 0x00, 0xF8, 0x02, 0xF8, 0x47, 0x00,
    0x28, 0x07, 0x05, 0xFF, 0xC6, 0x38, 0x16, 0xC0,
};
static const uint8_t colour_masks[ 4 ] = { 0x00, 0xF8, 0x07, 0xFF };

/////////////////////////////////////////////////////////////////////////
// Phase state
/////////////////////////////////////////////////////////////////////////

#define REGION_FULL     0
#define REGION_PILE     1
#define REGION_EDGES    2

static uint8_t  ph_i, ph_step, ops;
static uint16_t step;

static uint8_t  region;
static uint16_t x_lo, x_hi;
static uint8_t  y_lo, y_hi;

#define FG_MAX  16
static uint8_t fg_row[ FG_MAX ], fg_col[ FG_MAX ];
static uint8_t fg_head, fg_count;

static uint8_t r_row, r_col;
static struct jsp_rect wrect;
static struct jsp_rect full_screen = { 0, 0, COLS, 25 };

/////////////////////////////////////////////////////////////////////////
// Sprite operations
/////////////////////////////////////////////////////////////////////////

static void pick_actor( void ) {
    ca = rnd_n( NUM_ACTORS );
    while ( !a_sp[ ca ] )
        if ( ++ca == NUM_ACTORS )
            ca = 0;
    csp = a_sp[ ca ];
}

static void place( void ) {
    uint8_t v = rnd8() & 63, g = a_gfx[ ca ], r;
    if ( !a_on[ ca ] )
        v &= 7;
    switch ( v ) {
        case 0:
            r = jsp_draw_sprite( csp, cx, cy );
            break;
        case 1:
            r = ( g & GFX_LOAD1 ) ? jsp_draw_sprite_load1( csp, cx, cy )
                                  : draw_sprite_m( csp, cx, cy );
            break;
        case 2:
        case 3:
        case 8:
        case 9:
        case 10:
        case 11:
            g ^= 1;
            r = jsp_move_sprite_frame( csp, gfx[ g ], cx, cy );
            break;
        case 4:
            g = ( g & 0xFC ) | ( rnd8() & 1 );
            r = move_sprite_m_frame( csp, gfx[ g ], cx, cy );
            break;
        case 5:
            g = ( g & 0xFC ) | GFX_LOAD1 | ( rnd8() & 1 );
            r = jsp_move_sprite_load1_frame( csp, gfx[ g ], cx, cy );
            break;
        case 6:
            r = ( g & GFX_LOAD1 ) ? jsp_move_sprite_load1( csp, cx, cy )
                                  : move_sprite_m( csp, cx, cy );
            break;
        default:
            r = jsp_move_sprite( csp, cx, cy );
            break;
    }
    a_gfx[ ca ] = g;
    a_x[ ca ]   = cx;
    a_y[ ca ]   = cy;
    a_on[ ca ]  = 1;
    fold( r );
}

// A position for actor ca: x over the screen width and 48 pixels more, mostly
// 0..215 in y (200 and up is off-screen), the special cases over-represented.
static void gen_pos( void ) {
    uint8_t m = rnd8() & 15;
    uint8_t s = a_gfx[ ca ] >> 2;
    uint16_t w = shape_w[ s ];
    uint8_t  h = shape_h[ s ];
    cx = rnd_n16( SCREEN_W + 48 );
    cy = rnd_n( 216 );
    if ( region == REGION_PILE ) {
        cx = XS( 104 ) + ( cx & 15 );
        cy = 80 + ( cy & 15 );
        return;
    }
    if ( region == REGION_EDGES )
        m &= 7;
    switch ( m ) {
        case 0:
            cx = 0;
            cy = 0;
            break;
        case 1:     // touching or crossing the right edge
            cx = SCREEN_W - 4 - w + ( cx & 7 );
            break;
        case 2:     // touching or crossing the bottom edge
            cy = (uint8_t)( 196 - h + ( cy & 7 ) );
            break;
        case 3:     // off-screen
            cy = 200 + ( cy & 55 );
            break;
        case 4:
            cx = SCREEN_W - 4 - w + ( cx & 7 );
            cy = (uint8_t)( 196 - h + ( cy & 7 ) );
            break;
        case 5:     // cell-aligned x
            cx -= cx % CELL_W;
            break;
        case 6:     // cell-aligned y
            cy &= 0xF8;
            break;
        case 7:     // both, or byte-aligned x
            if ( cy & 8 )
                cx -= cx % CELL_W;
            else
                cx -= cx % SPR_PPB;
            cy &= 0xF8;
            break;
        case 8:     // first cell, every sub-cell offset
            cx &= 7;
            cy &= 7;
            break;
        case 9:     // the whole y range
            cy = rnd8();
            break;
        default:
            break;
    }
}

static void op_teleport( void ) {
    pick_actor();
    gen_pos();
    place();
}

static int16_t mv_t;

static void move_actors( void ) {
    for ( ca = 0; ca < NUM_ACTORS; ca++ ) {
        csp = a_sp[ ca ];
        if ( !csp || !a_on[ ca ] || !( a_dx[ ca ] | a_dy[ ca ] ) )
            continue;
        mv_t = (int16_t)a_x[ ca ] + a_dx[ ca ];
        if ( ( mv_t < (int16_t)x_lo && a_dx[ ca ] < 0 ) || ( mv_t > (int16_t)x_hi && a_dx[ ca ] > 0 ) ) {
            a_dx[ ca ] = -a_dx[ ca ];
            mv_t = (int16_t)a_x[ ca ] + a_dx[ ca ];
        }
        cx = (uint16_t)mv_t;
        mv_t = (int16_t)a_y[ ca ] + a_dy[ ca ];
        if ( ( mv_t < (int16_t)y_lo && a_dy[ ca ] < 0 ) || ( mv_t > (int16_t)y_hi && a_dy[ ca ] > 0 ) ) {
            a_dy[ ca ] = -a_dy[ ca ];
            mv_t = (int16_t)a_y[ ca ] + a_dy[ ca ];
        }
        cy = (uint8_t)mv_t;
        place();
    }
}

static void op_velocity( void ) {
    pick_actor();
    a_dx[ ca ] = (int8_t)( rnd_n( 9 ) - 4 );
    a_dy[ ca ] = (int8_t)( rnd_n( 9 ) - 4 );
    if ( !( rnd8() & 3 ) )
        a_dx[ ca ] = a_dy[ ca ] = 0;
}

static void op_park( void ) {
    pick_actor();
    jsp_sprite_park( csp );
    a_on[ ca ] = 0;
}

static void new_colour( void ) {
    uint8_t k = rnd8() & 15;
    if ( k < 8 )
        jsp_sprite_set_color( csp, colours[ k << 1 ], colours[ ( k << 1 ) + 1 ] );
    else if ( k < 12 )
        jsp_sprite_set_color( csp, rnd8(), colour_masks[ k & 3 ] );
    else
        jsp_sprite_set_color( csp, rnd8(), rnd8() );
}

static void op_colour( void ) {
    pick_actor();
    new_colour();
}

static void op_apply_colour( void ) {
    pick_actor();
    jsp_apply_sprite_color( csp );
}

static struct jsp_rect *oc_r;

static void op_clip( void ) {
    uint8_t k = rnd8() & 15, g, v;
    pick_actor();
    if ( k < 3 )
        oc_r = 0;
    else if ( k < 11 )
        oc_r = clip_rects[ k - 3 ];
    else if ( k == 11 )
        oc_r = &clip_offscreen;
    else {
        oc_r = &a_clip[ ca ];
        g = a_gfx[ ca ] >> 2;
        v = (uint8_t)( ( a_y[ ca ] >> 3 ) + rnd_n( 3 ) );
        oc_r->row    = v ? v - 1 : 0;
        v = (uint8_t)( a_x[ ca ] / CELL_W + rnd_n( 3 ) );
        oc_r->col    = v ? v - 1 : 0;
        oc_r->height = SHAPE_ROWS( g ) + rnd_n( 3 );
        oc_r->width  = SHAPE_CELLS( g ) + rnd_n( 3 );
    }
    jsp_sprite_set_clip( csp, oc_r );
}

static void op_in_rect( void ) {
    pick_actor();
    if ( rnd8() & 1 )
        fold( jsp_sprite_in_rect( csp, clip_rects[ rnd8() & 7 ], a_x[ ca ], a_y[ ca ] ) );
    else
        fold( jsp_sprite_in_rect( csp, clip_rects[ rnd8() & 7 ], rnd_n16( SCREEN_W ), rnd8() ) );
}

/////////////////////////////////////////////////////////////////////////
// Pool operations
/////////////////////////////////////////////////////////////////////////

static void op_pool_alloc( void ) {
    uint8_t s = rnd_n( NUM_SHAPES ), g;
    csp = jsp_sprite_alloc( SHAPE_ROWS( s ), SHAPE_COLS( s ) );
    fold( csp != 0 );
    if ( !csp )
        return;
    for ( ca = NUM_STATIC; a_sp[ ca ]; ca++ )
        ;
    g = (uint8_t)( s << 2 ) | ( rnd8() & 3 );
    csp->pixels   = gfx[ g ];
    csp->type_ptr = ( g & GFX_LOAD1 ) ? JSP_TYPE_LOAD1 : TYPE_M;
    a_sp[ ca ]  = csp;
    a_gfx[ ca ] = g;
    a_on[ ca ]  = 0;
    a_x[ ca ]   = 0;
    a_y[ ca ]   = 0;
    a_dx[ ca ]  = (int8_t)( rnd_n( 9 ) - 4 );
    a_dy[ ca ]  = (int8_t)( rnd_n( 9 ) - 4 );
    if ( rnd8() & 3 ) {
        gen_pos();
        place();
    }
}

static void free_actor( uint8_t i ) __z88dk_fastcall {
    if ( rnd8() & 1 )
        jsp_sprite_park( a_sp[ i ] );
    jsp_sprite_free( a_sp[ i ] );
    a_sp[ i ] = 0;
    a_on[ i ] = 0;
}

static void op_pool_free( void ) {
    uint8_t i = NUM_STATIC + rnd_n( NUM_POOL ), n = NUM_POOL;
    while ( !a_sp[ i ] ) {
        if ( ++i == NUM_ACTORS )
            i = NUM_STATIC;
        if ( !--n )
            return;
    }
    free_actor( i );
}

static void op_stale( void ) {
    csp = &pool[ rnd_n( NUM_POOL ) ];
    if ( !csp->flags.initialized ) {
        if ( rnd8() & 1 )
            jsp_move_sprite( csp, rnd16(), rnd8() );
        else
            jsp_draw_sprite( csp, rnd16(), rnd8() );
    }
}

/////////////////////////////////////////////////////////////////////////
// Background / foreground operations
/////////////////////////////////////////////////////////////////////////

static void rnd_cell( void ) {
    r_row = rnd_n( ROWS );
    r_col = rnd_n( COLS );
}

static void near_cell( void ) {
    uint8_t r, c, g;
    rnd_cell();
    if ( rnd8() & 1 )
        return;
    pick_actor();
    g = a_gfx[ ca ] >> 2;
    r = (uint8_t)( ( a_y[ ca ] >> 3 ) + rnd_n( SHAPE_ROWS( g ) + 3 ) - 1 );
    c = (uint8_t)( a_x[ ca ] / CELL_W + rnd_n( SHAPE_CELLS( g ) + 3 ) - 1 );
    if ( r < ROWS && c < COLS ) {
        r_row = r;
        r_col = c;
    }
}

static void rnd_rect( uint8_t big ) __z88dk_fastcall {
    uint8_t n;
    rnd_cell();
    wrect.row = r_row;
    wrect.col = r_col;
    n = ROWS - r_row;
    if ( !big && n > 6 )
        n = 6;
    wrect.height = 1 + rnd_n( n );
    n = COLS - r_col;
    if ( !big && n > 6 )
        n = 6;
    wrect.width = 1 + rnd_n( n );
}

static void op_bg_tile( void ) {
    near_cell();
    jsp_draw_background_tile( r_row, r_col, rnd_tile() );
}

static void op_bg_delete( void ) {
    near_cell();
    jsp_delete_background_tile( r_row, r_col );
}

static void op_tile_put( void ) {
    uint8_t  t = rnd8();
    uint16_t tile;
    near_cell();
    if ( t < 96 )
        tile = 32 + t;
    else if ( t < 160 )
        tile = TILE_IDX + ( t & 7 );
    else if ( t < 176 )
        tile = 0;
    else
        tile = (uint16_t)rnd_tile();
    jsp_tile_put( r_row, r_col, rnd_attr(), tile );
}

static void op_tile_register( void ) {
    uint8_t r = rnd8();
    if ( r & 0x80 )
        jsp_tile_register( TILE_IDX + ( r & 7 ), rnd_tile() );
    else
        jsp_tile_register( 'G' + rnd_n( 11 ), rnd_tile() );
}

static struct jsp_rect text_rects[ 3 ] = {
    {  2,  C( 3 ), C( 12 ), 4 },
    { 16, C( 20 ),  C( 5 ), 6 },
    { 21,       0,    COLS, 4 },
};
static struct jsp_print_ctx pctx = JSP_PRINT_CTX_INIT( full_screen, 0x38 );

#define NUM_STRINGS 5
static const char * const strings[ NUM_STRINGS ] = {
    "JSP\x7f",
    "STRESS TEST",
    "0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ",
    "not\x01printed\x1f\x80\xfe: skipped!",
    "",
};

static void op_print( void ) {
    uint8_t k = rnd8() & 3;
    if ( k == 3 ) {
        pctx.clip = 0;
        rnd_cell();
    } else {
        pctx.clip = &text_rects[ k ];
        r_row = pctx.clip->row + rnd_n( pctx.clip->height );
        r_col = pctx.clip->col + rnd_n( pctx.clip->width + 1 );
    }
    jsp_print_set_pos( &pctx, r_row, r_col );
    pctx.attr = rnd_attr();
    jsp_print_string( &pctx, strings[ rnd_n( NUM_STRINGS ) ] );
}

static const uint8_t clear_chars[ 4 ] = { ' ', 0, 'H', (uint8_t)( TILE_IDX + 1 ) };

static void op_clear_rect( void ) {
    uint8_t r = rnd8();
    rnd_rect( ( r & 0x70 ) == 0 );
    jsp_clear_rect( &wrect, rnd_attr(), clear_chars[ r & 3 ], ( r >> 2 ) & 3 );
}

static void op_invalidate( void ) {
    uint8_t k = rnd8() & 15;
    if ( k == 0 ) {
        jsp_invalidate_rect( &full_screen );
        return;
    }
    rnd_rect( k == 1 );
    if ( k == 2 ) {                 // from near the bottom-right corner to beyond it
        wrect.row    = 17 + ( r_row & 7 );
        wrect.col    = COLS - 8 + ( r_col & 7 );
        wrect.height = 16;
        wrect.width  = 16;
    } else if ( k == 3 ) {          // wholly below or right of the screen: nothing
        if ( r_row & 1 )
            wrect.row = ROWS + ( r_row & 7 );
        else
            wrect.col = COLS + ( r_col & 7 );
    }
    jsp_invalidate_rect( &wrect );
}

static void op_fg_demote( void ) {
    if ( !fg_count )
        return;
    if ( rnd8() & 1 )
        jsp_draw_background_tile( fg_row[ fg_head ], fg_col[ fg_head ], rnd_tile() );
    else
        jsp_delete_background_tile( fg_row[ fg_head ], fg_col[ fg_head ] );
    fg_head = ( fg_head + 1 ) & ( FG_MAX - 1 );
    fg_count--;
}

static void op_fg_tile( void ) {
    uint8_t i;
    if ( fg_count == FG_MAX )
        op_fg_demote();
    near_cell();
    jsp_draw_foreground_tile( r_row, r_col, rnd_tile() );
    i = ( fg_head + fg_count ) & ( FG_MAX - 1 );
    fg_row[ i ] = r_row;
    fg_col[ i ] = r_col;
    fg_count++;
}

/////////////////////////////////////////////////////////////////////////
// Big sprites: a tall pair, then a wide pair, from the pool (as on the ZX)
/////////////////////////////////////////////////////////////////////////

#define BIG_STEPS   20

// [tall, wide][apart, at the edges][LOAD1, MASK2]
static const uint16_t big_x[ 2 ][ 2 ][ 2 ] = {
    { { XS(  16 ), XS( 120 ) }, { SCREEN_W - 20, SCREEN_W - 16 } },
    { { XS(   8 ), XS( 112 ) }, { SCREEN_W - 60, SCREEN_W - 52 } } };
static const uint8_t big_y[ 2 ][ 2 ][ 2 ] = { { {  8,   8 }, {  68,  76 } }, { { 16, 96 }, { 180, 184 } } };
static struct jsp_sprite_s *big_sp[ 2 ];

static void big( void ) {
    uint8_t i, pair = 0, q = ph_step, edges, xo, yo;
    while ( q >= BIG_STEPS ) {
        q -= BIG_STEPS;
        pair++;
    }
    edges = ( q >= 16 );
    if ( edges ) {
        xo = ( q * 3 ) & 7;
        yo = ( q * 5 ) & 7;
    } else {
        xo = ( q < 8 ) ? 0 : 1 + ( q & 7 ) % 7;
        yo = q & 7;
    }
    for ( i = 0; i < 2; i++ ) {
        if ( !q ) {
            if ( pair ) {
                jsp_sprite_park( big_sp[ i ] );
                jsp_sprite_free( big_sp[ i ] );
            }
            if ( pair == 2 )
                continue;
            csp = jsp_sprite_alloc( SHAPE_ROWS( SHAPE_TALL + pair ), SHAPE_COLS( SHAPE_TALL + pair ) );
            fold( csp != 0 );
            csp->pixels   = gfx[ ( ( SHAPE_TALL + pair ) << 2 ) + ( i ? 0 : GFX_LOAD1 ) ];
            csp->type_ptr = i ? TYPE_M : JSP_TYPE_LOAD1;
            jsp_sprite_set_color( csp, colours[ 4 + ( i << 1 ) ], colours[ 5 + ( i << 1 ) ] );
            big_sp[ i ] = csp;
        }
        fold( jsp_move_sprite( big_sp[ i ], big_x[ pair ][ edges ][ i ] + xo,
                               big_y[ pair ][ edges ][ i ] + yo ) );
    }
}

/////////////////////////////////////////////////////////////////////////
// One cell row: the two 1x1 sprites in cell row 12 while nothing else is on screen
/////////////////////////////////////////////////////////////////////////

#define ROW_STEPS   10
#define ROW_Y       96
static struct jsp_rect row_cells;       // the cells of the first one in steps 2 to 5
static struct jsp_rect row_clip;        // the second of them

static void row( void ) {
    switch ( ph_step ) {
        case 0:
            row_cells.row = row_clip.row = 12;
            row_cells.col = (uint8_t)( XS( 83 ) / CELL_W );
            row_cells.width  = ( 8 + CELL_W - 1 ) / CELL_W + 1;
            row_cells.height = row_clip.height = row_clip.width = 1;
            row_clip.col = row_cells.col + 1;
            fold( jsp_move_sprite( a_sp[ 2 ], XS( 80 ), ROW_Y ) );
            break;
        case 1:
            fold( jsp_move_sprite( a_sp[ 3 ], XS( 160 ), ROW_Y ) );
            break;
        case 2:
            fold( jsp_move_sprite( a_sp[ 2 ], XS( 83 ), ROW_Y ) );
            break;
        case 3:     // its other frame, set in the struct: no call tells the library
            a_sp[ 2 ]->pixels = gfx[ 1 ];
            jsp_invalidate_rect( &row_cells );
            break;
        case 4:
            jsp_sprite_set_color( a_sp[ 2 ], 0x47, 0x00 );
            jsp_invalidate_rect( &row_cells );
            break;
        case 5:
            jsp_sprite_set_clip( a_sp[ 2 ], &row_clip );
            jsp_invalidate_rect( &row_cells );
            break;
        case 6:
            jsp_sprite_set_clip( a_sp[ 2 ], 0 );
            jsp_sprite_park( a_sp[ 3 ] );
            fold( jsp_move_sprite( a_sp[ 2 ], XS( 86 ), ROW_Y ) );
            break;
        case 7:
            fold( jsp_move_sprite( a_sp[ 3 ], XS( 90 ), ROW_Y ) );
            break;
        case 8:
            jsp_sprite_park( a_sp[ 2 ] );
            break;
        default:
            jsp_sprite_park( a_sp[ 3 ] );
            jsp_sprite_set_color( a_sp[ 2 ], 0, 0 );
            a_sp[ 2 ]->pixels = gfx[ 0 ];
            break;
    }
}

/////////////////////////////////////////////////////////////////////////
// Clip sweep: the LOAD1 ball against the three rects across a page boundary
/////////////////////////////////////////////////////////////////////////

#define CLIP_STEPS  ( 3 * 6 + 1 )
static const uint8_t clip_sweep_rects[ 3 ] = { 1, 2, 7 };

#define NUM_IN_RECT 9
static const uint8_t in_rect_tab[ NUM_IN_RECT ][ 3 ] = {
    { 2,  87,  71 }, { 2,  79,  64 }, { 2,  80,  63 },
    { 2, 127, 103 }, { 2, 128,  96 }, { 2, 120, 104 },
    { 6,  96,  72 }, { 6, 104,  72 }, { 6,  96,  80 },
};

static void clip_sweep( void ) {
    uint8_t k = 0, v = ph_step;
    while ( v >= 6 ) {
        v -= 6;
        k++;
    }
    if ( k == 3 ) {
        jsp_sprite_set_clip( a_sp[ 1 ], 0 );
        jsp_sprite_park( a_sp[ 1 ] );
        for ( k = 0; k < NUM_IN_RECT; k++ )
            fold( jsp_sprite_in_rect( a_sp[ in_rect_tab[ k ][ 0 ] ], clip_rects[ 2 ],
                                      in_rect_tab[ k ][ 1 ], in_rect_tab[ k ][ 2 ] ) );
        return;
    }
    oc_r  = clip_rects[ clip_sweep_rects[ k ] ];
    r_row = oc_r->row;
    r_col = oc_r->col;
    switch ( v ) {
        case 1: r_row += oc_r->height - 2; r_col += oc_r->width - SHAPE_CELLS( 1 ); break;
        case 2: r_col--;                        break;
        case 3: r_row--;                        break;
        case 4: r_col += oc_r->width - 1;       break;
        case 5: r_row += oc_r->height - 1;      break;
    }
    jsp_sprite_set_clip( a_sp[ 1 ], oc_r );
    fold( jsp_move_sprite( a_sp[ 1 ], (uint16_t)r_col * CELL_W, (uint8_t)( r_row << 3 ) ) );
    wrect.row    = r_row - 1;
    wrect.col    = r_col - 1;
    wrect.height = 4;
    wrect.width  = SHAPE_CELLS( 1 ) + 2;
    jsp_invalidate_rect( &wrect );
}

/////////////////////////////////////////////////////////////////////////
// Alignment sweeps: the 8 static sprites take every x offset 0..7 and y offset
// 0..7, mid-screen with their surroundings redrawn, then across the edges
/////////////////////////////////////////////////////////////////////////

static const uint16_t sweep_x[ 2 ][ NUM_STATIC ] = {
    { XS(   8 ), XS(  40 ), XS(  72 ), XS(  96 ), XS( 120 ), XS( 152 ), XS( 192 ), XS(  16 ) },
    { XE( 240 ), XS(   8 ), XE( 248 ), XE( 248 ), XS(  64 ), XE( 232 ), XE( 224 ), XS( 120 ) },
};
static const uint8_t sweep_y[ 2 ][ NUM_STATIC ] = {
    {   8,         8,         8,       8,      48,         8,       104,        56 },
    {   8, YE( 176 ), YE( 184 ),      40, YE( 168 ),      96,       128, YE( 160 ) },
};

static void sweep( uint8_t edges ) __z88dk_fastcall {
    uint8_t g;
    for ( ca = 0; ca < NUM_STATIC; ca++ ) {
        a_x[ ca ]  = sweep_x[ edges ][ ca ] + ( ph_step & 7 );
        a_y[ ca ]  = sweep_y[ edges ][ ca ] + ( ph_step >> 3 );
        a_on[ ca ] = 1;
        fold( jsp_move_sprite( a_sp[ ca ], a_x[ ca ], a_y[ ca ] ) );
        if ( !edges ) {
            g = a_gfx[ ca ] >> 2;
            wrect.row    = ( a_y[ ca ] >> 3 ) - 1;
            wrect.col    = (uint8_t)( a_x[ ca ] / CELL_W ) - 1;
            wrect.height = SHAPE_ROWS( g ) + 3;
            wrect.width  = SHAPE_CELLS( g ) + 3;
            jsp_invalidate_rect( &wrect );
        }
    }
}

/////////////////////////////////////////////////////////////////////////
// Colour sweep (colours do nothing on the CPC; one step in four moves)
/////////////////////////////////////////////////////////////////////////

static struct jsp_rect paint_clip_a = { 12, COLS - 2, 5, 2 };
static struct jsp_rect paint_clip_b = { 21, COLS / 2, 2, 2 };

static void paint( void ) {
    for ( ca = 0; ca < NUM_STATIC; ca++ ) {
        csp = a_sp[ ca ];
        if ( ( ( ph_step + ca ) & 3 ) == 3 ) {
            a_x[ ca ]--;
            a_y[ ca ]--;
            fold( jsp_move_sprite( csp, a_x[ ca ], a_y[ ca ] ) );
        } else {
            new_colour();
            jsp_apply_sprite_color( csp );
        }
    }
}

/////////////////////////////////////////////////////////////////////////
// Sentinel steps
/////////////////////////////////////////////////////////////////////////

#define SENT_PIXELS 0x99

static void sentinel_fill( void ) __naked {
    __asm
    ld hl,0xC000
    ld de,0xC001
    ld bc,0x3FFF
    ld (hl),SENT_PIXELS
    ldir
    ret
    __endasm;
}

static void actor( uint8_t i ) __z88dk_fastcall {
    ca  = i;
    csp = a_sp[ i ];
}

static void move_to( void ) {
    fold( jsp_move_sprite( csp, cx, cy ) );
    a_x[ ca ]  = cx;
    a_y[ ca ]  = cy;
    a_on[ ca ] = 1;
}

static void drop_pool( void ) {
    uint8_t i;
    for ( i = NUM_STATIC; i < NUM_ACTORS; i++ )
        if ( a_sp[ i ] ) {
            jsp_sprite_free( a_sp[ i ] );
            a_sp[ i ] = 0;
            a_on[ i ] = 0;
        }
}

#define FP_STEPS    64

static struct jsp_rect fp_clip_top    = { 2, C( 18 ), C( 6 ), 4 };
static struct jsp_rect fp_clip_bottom = { 0,      0, C( 8 ), 2 };

static void footprints( void ) {
    uint8_t spot = ph_step & 1, k = ph_step >> 1, yo;
    yo = ( k & 8 ) ? ( ( k & 16 ) ? 6 : 3 ) : 0;
    if ( ph_step == FP_STEPS / 2 ) {
        jsp_sprite_set_clip( a_sp[ 0 ], &fp_clip_bottom );
        jsp_sprite_set_clip( a_sp[ 1 ], clip_rects[ 6 ] );
        jsp_sprite_set_clip( a_sp[ 2 ], clip_rects[ 5 ] );
        jsp_sprite_set_clip( a_sp[ 4 ], clip_rects[ 6 ] );
        jsp_sprite_set_clip( a_sp[ 5 ], &fp_clip_top );
        jsp_sprite_set_clip( a_sp[ 6 ], clip_rects[ 7 ] );
        jsp_sprite_set_clip( a_sp[ 7 ], clip_rects[ 1 ] );
    }
    for ( ca = 0; ca < NUM_STATIC; ca++ ) {
        csp = a_sp[ ca ];
        switch ( (uint8_t)( ph_step + ca ) % 5 ) {
            case 4:
                jsp_sprite_park( csp );
                a_on[ ca ] = 0;
                break;
            case 2:
                a_x[ ca ]  = sweep_x[ spot ][ ca ] + ( k & 7 );
                a_y[ ca ]  = sweep_y[ spot ][ ca ] + yo;
                a_on[ ca ] = 1;
                fold( jsp_draw_sprite( csp, a_x[ ca ], a_y[ ca ] ) );
                break;
            default:
                cx = sweep_x[ spot ][ ca ] + ( k & 7 );
                cy = sweep_y[ spot ][ ca ] + yo;
                move_to();
                break;
        }
    }
}

#define REJECT_STEPS    10
#define REJ0            16

static struct jsp_rect rej_clip = { 18, COLS - 4, 3, 3 };

static void alloc_actor( uint8_t i ) __z88dk_fastcall {
    uint8_t s = i % NUM_SHAPES, g = (uint8_t)( s << 2 ) | ( i & 3 );
    csp = jsp_sprite_alloc( SHAPE_ROWS( s ), SHAPE_COLS( s ) );
    fold( csp != 0 );
    csp->pixels   = gfx[ g ];
    csp->type_ptr = ( g & GFX_LOAD1 ) ? JSP_TYPE_LOAD1 : TYPE_M;
    a_sp[ i ]  = csp;
    a_gfx[ i ] = g;
    a_on[ i ]  = 0;
    a_dx[ i ]  = a_dy[ i ] = 0;
}

static void reject( void ) {
    switch ( ph_step ) {
        case 0:
            break;
        case 1:
            actor( REJ0 );
            cx = XS( 20 );
            cy = 60;
            move_to();
            break;
        case 2:
            actor( REJ0 + 1 );
            a_x[ ca ] = XS( 200 );
            a_y[ ca ] = 20;
            fold( jsp_draw_sprite( csp, XS( 200 ), 20 ) );
            break;
        case 3:
            actor( REJ0 + 2 );
            jsp_sprite_park( csp );
            a_on[ ca ] = 0;
            break;
        case 4:
            actor( REJ0 + 3 );
            jsp_sprite_set_clip( csp, &rej_clip );
            cx = a_x[ ca ] + 3;
            cy = a_y[ ca ] + 5;
            move_to();
            break;
        case 5:
            jsp_sprite_park( a_sp[ REJ0 + 3 ] );
            a_on[ REJ0 + 3 ] = 0;
            break;
        case 6:
            actor( REJ0 + 2 );
            cx = XS( 100 );
            cy = 178;
            move_to();
            actor( REJ0 + 3 );
            cx = XS( 216 );
            cy = 139;
            move_to();
            break;
        case 7:
            jsp_sprite_free( a_sp[ NUM_STATIC ] );
            a_sp[ NUM_STATIC ] = 0;
            a_on[ NUM_STATIC ] = 0;
            actor( REJ0 );
            cx = a_x[ ca ] + 2;
            cy = a_y[ ca ] + 2;
            move_to();
            break;
        case 8:
            alloc_actor( NUM_STATIC );
            ca = NUM_STATIC;
            cx = XS( 130 );
            cy = 90;
            move_to();
            break;
        default:
            jsp_sprite_free( a_sp[ REJ0 + 1 ] );
            a_sp[ REJ0 + 1 ] = 0;
            a_on[ REJ0 + 1 ] = 0;
            actor( REJ0 + 2 );
            cx = a_x[ ca ] + 4;
            cy = a_y[ ca ] - 4;
            move_to();
            break;
    }
}

/////////////////////////////////////////////////////////////////////////
// Operation menus and phases (as on the ZX)
/////////////////////////////////////////////////////////////////////////

enum {
    OP_TELEPORT, OP_VELOCITY, OP_PARK, OP_COLOUR, OP_APPLY_COLOUR, OP_CLIP,
    OP_IN_RECT, OP_POOL_ALLOC, OP_POOL_FREE, OP_STALE, OP_BG_TILE, OP_BG_DELETE,
    OP_TILE_PUT, OP_TILE_REGISTER, OP_PRINT, OP_CLEAR_RECT, OP_INVALIDATE,
    OP_FG_TILE, OP_FG_DEMOTE
};

static void do_op( uint8_t op ) __z88dk_fastcall {
    switch ( op ) {
        case OP_TELEPORT:       op_teleport();      break;
        case OP_VELOCITY:       op_velocity();      break;
        case OP_PARK:           op_park();          break;
        case OP_COLOUR:         op_colour();        break;
        case OP_APPLY_COLOUR:   op_apply_colour();  break;
        case OP_CLIP:           op_clip();          break;
        case OP_IN_RECT:        op_in_rect();       break;
        case OP_POOL_ALLOC:     op_pool_alloc();    break;
        case OP_POOL_FREE:      op_pool_free();     break;
        case OP_STALE:          op_stale();         break;
        case OP_BG_TILE:        op_bg_tile();       break;
        case OP_BG_DELETE:      op_bg_delete();     break;
        case OP_TILE_PUT:       op_tile_put();      break;
        case OP_TILE_REGISTER:  op_tile_register(); break;
        case OP_PRINT:          op_print();         break;
        case OP_CLEAR_RECT:     op_clear_rect();    break;
        case OP_INVALIDATE:     op_invalidate();    break;
        case OP_FG_TILE:        op_fg_tile();       break;
        case OP_FG_DEMOTE:      op_fg_demote();     break;
    }
}

static const uint8_t menu_bg[] = {
    OP_BG_TILE, OP_BG_TILE, OP_BG_TILE, OP_BG_DELETE, OP_TILE_PUT, OP_TILE_PUT,
    OP_TILE_PUT, OP_TILE_REGISTER, OP_PRINT, OP_PRINT, OP_CLEAR_RECT,
    OP_CLEAR_RECT, OP_INVALIDATE, OP_INVALIDATE, OP_FG_TILE, OP_FG_TILE,
    OP_FG_DEMOTE, OP_IN_RECT, OP_STALE };
static const uint8_t menu_sprites[] = {
    OP_TELEPORT, OP_TELEPORT, OP_TELEPORT, OP_VELOCITY, OP_VELOCITY, OP_VELOCITY,
    OP_PARK, OP_COLOUR, OP_COLOUR, OP_APPLY_COLOUR, OP_CLIP, OP_CLIP, OP_IN_RECT,
    OP_BG_TILE, OP_BG_TILE, OP_BG_DELETE, OP_TILE_PUT, OP_TILE_PUT, OP_PRINT,
    OP_CLEAR_RECT, OP_INVALIDATE, OP_INVALIDATE, OP_FG_TILE, OP_FG_TILE,
    OP_FG_DEMOTE, OP_TILE_REGISTER };
static const uint8_t menu_pile[] = {
    OP_TELEPORT, OP_TELEPORT, OP_TELEPORT, OP_TELEPORT, OP_VELOCITY, OP_VELOCITY,
    OP_PARK, OP_COLOUR, OP_COLOUR, OP_APPLY_COLOUR, OP_FG_TILE, OP_FG_DEMOTE,
    OP_BG_TILE, OP_TILE_PUT, OP_INVALIDATE };
static const uint8_t menu_clip[] = {
    OP_CLIP, OP_CLIP, OP_CLIP, OP_CLIP, OP_TELEPORT, OP_TELEPORT, OP_VELOCITY,
    OP_VELOCITY, OP_COLOUR, OP_APPLY_COLOUR, OP_APPLY_COLOUR, OP_INVALIDATE,
    OP_BG_TILE, OP_IN_RECT, OP_PARK };
static const uint8_t menu_pool[] = {
    OP_POOL_ALLOC, OP_POOL_ALLOC, OP_POOL_ALLOC, OP_POOL_ALLOC, OP_POOL_FREE,
    OP_POOL_FREE, OP_POOL_FREE, OP_TELEPORT, OP_TELEPORT, OP_VELOCITY, OP_COLOUR,
    OP_CLIP, OP_PARK, OP_STALE, OP_INVALIDATE, OP_FG_TILE, OP_BG_TILE };
static const uint8_t menu_all[] = {
    OP_TELEPORT, OP_TELEPORT, OP_TELEPORT, OP_VELOCITY, OP_VELOCITY, OP_PARK,
    OP_COLOUR, OP_COLOUR, OP_APPLY_COLOUR, OP_CLIP, OP_CLIP, OP_IN_RECT,
    OP_POOL_ALLOC, OP_POOL_ALLOC, OP_POOL_FREE, OP_POOL_FREE, OP_STALE,
    OP_BG_TILE, OP_BG_TILE, OP_BG_DELETE, OP_TILE_PUT, OP_TILE_PUT,
    OP_TILE_REGISTER, OP_PRINT, OP_CLEAR_RECT, OP_INVALIDATE, OP_INVALIDATE,
    OP_FG_TILE, OP_FG_TILE, OP_FG_DEMOTE };

enum { SETUP_NONE, SETUP_BIG, SETUP_ROW, SETUP_CLIP_SWEEP, SETUP_SWEEP, SETUP_SWEEP_EDGES,
       SETUP_PAINT, SETUP_WALL, SETUP_CLIPS, SETUP_UNCLIP, SETUP_CROWD, SETUP_REINIT,
       SETUP_EMPTY_POOL, SETUP_FOOTPRINTS, SETUP_REJECT };

struct phase {
    const uint8_t *menu;
    uint8_t        menu_len;
    uint8_t        steps;
    uint8_t        setup;
    uint8_t        region;
    uint8_t        sentinel;
};

#define MENU( m )   m, sizeof( m )

#define NUM_PHASES  24
static const struct phase phases[ NUM_PHASES ] = {
    { 0, 0,   2 * BIG_STEPS + 1, SETUP_BIG,         REGION_FULL  },
    { 0, 0,           ROW_STEPS, SETUP_ROW,         REGION_FULL  },
    { 0, 0,          CLIP_STEPS, SETUP_CLIP_SWEEP,  REGION_FULL  },
    { MENU( menu_bg ),       48, SETUP_NONE,        REGION_FULL  },
    { 0, 0,                  64, SETUP_SWEEP,       REGION_FULL  },
    { 0, 0,                  64, SETUP_SWEEP_EDGES, REGION_FULL  },
    { 0, 0,                  32, SETUP_PAINT,       REGION_FULL  },
    { MENU( menu_sprites ), 128, SETUP_UNCLIP,      REGION_FULL  },
    { MENU( menu_pile ),    128, SETUP_WALL,        REGION_PILE  },
    { MENU( menu_clip ),    128, SETUP_CLIPS,       REGION_FULL  },
    { MENU( menu_sprites ),  96, SETUP_NONE,        REGION_EDGES },
    { MENU( menu_pool ),    128, SETUP_UNCLIP,      REGION_FULL  },
    { MENU( menu_pool ),     96, SETUP_CROWD,       REGION_FULL  },
    { MENU( menu_all ),     128, SETUP_REINIT,      REGION_FULL  },
    { MENU( menu_pile ),     96, SETUP_NONE,        REGION_PILE  },
    { MENU( menu_clip ),     64, SETUP_NONE,        REGION_EDGES },
    { MENU( menu_pool ),     64, SETUP_EMPTY_POOL,  REGION_FULL  },
    { MENU( menu_all ),     128, SETUP_NONE,        REGION_FULL  },
    // sentinel steps: the dirty cells of every step, and nothing else
    { 0, 0,            FP_STEPS, SETUP_FOOTPRINTS,  REGION_FULL,  1 },
    { MENU( menu_sprites ),  48, SETUP_UNCLIP,      REGION_FULL,  1 },
    { 0, 0,   2 * BIG_STEPS + 1, SETUP_BIG,         REGION_FULL,  1 },
    { 0, 0,        REJECT_STEPS, SETUP_REJECT,      REGION_FULL,  1 },
    { MENU( menu_all ),      64, SETUP_CROWD,       REGION_FULL,  1 },
    { MENU( menu_clip ),     48, SETUP_CLIPS,       REGION_EDGES, 1 },
};

static const struct phase *ph;

static void setup_phase( void ) {
    uint8_t i;
    region = ph->region;
    if ( region == REGION_PILE ) {
        x_lo = XS( 88 ); x_hi = XS( 128 ); y_lo = 64; y_hi = 104;
        for ( ca = 0; ca < NUM_ACTORS; ca++ ) {
            csp = a_sp[ ca ];
            if ( csp ) {
                jsp_sprite_set_clip( csp, 0 );
                gen_pos();
                place();
            }
        }
    } else {
        x_lo = 0; x_hi = SCREEN_W + 40; y_lo = 0; y_hi = 215;
    }
    switch ( ph->setup ) {
        case SETUP_SWEEP:
            while ( fg_count )
                op_fg_demote();
            jsp_draw_foreground_tile(  8, C(  3 ), TILE( 0 ) );
            jsp_draw_foreground_tile( 14, C( 25 ), TILE( 0 ) );
            break;
        case SETUP_SWEEP_EDGES:
            for ( ca = 0; ca < NUM_STATIC; ca++ ) {
                csp = a_sp[ ca ];
                a_gfx[ ca ] ^= 3;
                jsp_sprite_set_color( csp, colours[ ca << 1 ], colours[ ( ca << 1 ) + 1 ] );
                if ( a_gfx[ ca ] & GFX_LOAD1 )
                    fold( jsp_move_sprite_load1_frame( csp, gfx[ a_gfx[ ca ] ],
                                                       sweep_x[ 1 ][ ca ], sweep_y[ 1 ][ ca ] ) );
                else
                    fold( move_sprite_m_frame( csp, gfx[ a_gfx[ ca ] ],
                                               sweep_x[ 1 ][ ca ], sweep_y[ 1 ][ ca ] ) );
            }
            break;
        case SETUP_PAINT:
            jsp_draw_foreground_tile(  2, COLS - 1, TILE( 0 ) );
            jsp_draw_foreground_tile( 17, COLS - 3, TILE( 1 ) );
            jsp_draw_foreground_tile( 18, COLS - 1, TILE( 0 ) );
            jsp_draw_foreground_tile( 21, COLS / 2, TILE( 1 ) );
            jsp_draw_foreground_tile( 22,  C(  9 ), TILE( 0 ) );
            jsp_draw_foreground_tile( 24,  C( 18 ), TILE( 1 ) );
            jsp_sprite_set_clip( a_sp[ 1 ], clip_rects[ 3 ] );
            jsp_sprite_set_clip( a_sp[ 2 ], clip_rects[ 5 ] );
            jsp_sprite_set_clip( a_sp[ 5 ], &paint_clip_a );
            jsp_sprite_set_clip( a_sp[ 7 ], &paint_clip_b );
            break;
        case SETUP_WALL:
            for ( i = 6; i < 18; i++ )
                jsp_draw_foreground_tile( i, C( 14 ), TILE( 0 ) );
            for ( i = C( 8 ); i < C( 22 ); i++ )
                jsp_draw_foreground_tile( 11, i, TILE( 1 ) );
            break;
        case SETUP_CLIPS:
            for ( i = 0; i < NUM_ACTORS; i++ )
                if ( a_sp[ i ] )
                    jsp_sprite_set_clip( a_sp[ i ], clip_rects[ 1 + ( i & 1 ) ] );
            break;
        case SETUP_UNCLIP:
            for ( i = 0; i < NUM_ACTORS; i++ )
                if ( a_sp[ i ] )
                    jsp_sprite_set_clip( a_sp[ i ], 0 );
            break;
        case SETUP_CROWD:
            for ( i = 0; i < NUM_POOL + 1; i++ )
                op_pool_alloc();
            for ( ca = 0; ca < NUM_ACTORS; ca++ ) {
                csp = a_sp[ ca ];
                gen_pos();
                place();
                a_dx[ ca ] = (int8_t)( 1 + ( ca & 3 ) );
                a_dy[ ca ] = (int8_t)( ( ca & 4 ) ? -2 : 3 );
            }
            break;
        case SETUP_REINIT:
            jsp_init( TILE( 1 ), 0x30 );
            fg_count = 0;
            break;
        case SETUP_EMPTY_POOL:
            for ( i = NUM_STATIC; i < NUM_ACTORS; i++ )
                if ( a_sp[ i ] )
                    free_actor( i );
            new_pool( sizeof( struct jsp_sprite_s ) + 3 );
            break;
        case SETUP_BIG:
            drop_pool();
            break;
        case SETUP_FOOTPRINTS:
            for ( i = 0; i < NUM_STATIC; i++ )
                jsp_sprite_set_clip( a_sp[ i ], 0 );
            break;
        case SETUP_REJECT:
            drop_pool();
            for ( ca = 0; ca < NUM_ACTORS; ca++ ) {
                if ( ca >= NUM_STATIC )
                    alloc_actor( ca );
                csp = a_sp[ ca ];
                jsp_sprite_set_clip( csp, 0 );
                a_dx[ ca ] = a_dy[ ca ] = 0;
                cx = XS( 8 + ( ca % 5 ) * 48 ) + ca;
                cy = (uint8_t)( 4 + ( ca / 5 ) * 44 );
                move_to();
            }
            break;
    }
}

static void finale( void ) {
    region = REGION_FULL;
    for ( ca = 0; ca < NUM_ACTORS; ca++ ) {
        csp = a_sp[ ca ];
        if ( !csp )
            continue;
        jsp_sprite_set_clip( csp, 0 );
        cx = XS( 8 + ( ca % 5 ) * 48 ) + ca;
        cy = (uint8_t)( 4 + ( ca / 5 ) * 44 );
        place();
    }
    jsp_invalidate_rect( &full_screen );
}

static void next_ints( void ) {
    int_bad = 0;
    ints_on = INTS_ON( step + 1 );
    if ( ints_on )
        intrinsic_ei();
}

static void end_step( void ) {
    chk_ints();
    jsp_redraw();
    chk_ints();
    fold( get_ix() != ix_main );
    fold( int_bad );
    intrinsic_di();                 // hash_screen() walks the memory with SP
    isr_jp = *(uint16_t *)0x0039;   // the JP target, hashed as its distance to stress_isr
    *(uint16_t *)0x0039 = isr_jp - (uint16_t)stress_isr;
    hash_screen();
    *(uint16_t *)0x0039 = isr_jp;
    step++;
    txt_p = txt;
    txt_str( "T " );
    txt_dec( step );
    *txt_p++ = ' ';
    txt_hex( hash_s );
    txt_hex( hash_h );
    txt_out();
#ifdef STRESS_STOP_AT
    if ( step == STRESS_STOP_AT )
        for ( ;; ) ;
#endif
    next_ints();
}

void main( void ) {
    uint8_t *p;
    uint8_t  i, k;
    uint16_t tile;

    intrinsic_di();
    ix_main = get_ix();

    // a known screen, and a known guard zone after it (past the wrap)
    for ( p = (uint8_t *)0xC000; p; p++ )
        *p = 0x00;
    for ( p = (uint8_t *)0x0000; p != (uint8_t *)0x1200; p++ )
        *p = GUARD_VALUE;
    im1_init();

    rnd_state = RND_SEED;
    hash_h = 0x1D0F;
    hash_s = 0x5A17;
    for ( p = (uint8_t *)ARENA_START; p != (uint8_t *)ARENA_END; p++ )
        *p = rnd8();
    arena_p = (uint8_t *)ARENA_START;
    gaps = 0;
    gen_clips();
    gen_gfx();
    gen_tiles();

    next_ints();
    jsp_init( 0, 0x38 );
    for ( i = 0; i < NUM_TILES; i++ )
        jsp_tile_register( TILE_IDX + i, TILE( i ) );
    new_pool( 4 * sizeof( struct jsp_sprite_s ) + 6 );
    for ( i = 0; i < NUM_STATIC; i++ ) {
        a_sp[ i ]  = static_sprites[ i ];
        a_gfx[ i ] = static_gfx[ i ];
        jsp_init_sprite( a_sp[ i ] );
        a_sp[ i ]->pixels = gfx[ a_gfx[ i ] ];
    }

    // every cell one of the registered tiles; one cell in four, a tile that
    // lies across the page boundary instead
    for ( r_row = 0; r_row < ROWS; r_row++ )
        for ( r_col = 0; r_col < COLS; r_col++ ) {
            if ( ( r_row + ( r_col << 1 ) ) & 3 )
                tile = TILE_IDX + ( ( r_row * 7 + r_col * 3 ) & 7 );
            else
                tile = (uint16_t)XTILE( 1 + (uint8_t)( r_row + r_col ) % 7 );
            jsp_tile_put( r_row, r_col, attr_tab[ ( r_row + r_col ) & 7 ], tile );
        }

    for ( ph_i = 0; ph_i < NUM_PHASES; ph_i++ ) {
        ph = &phases[ ph_i ];
        setup_phase();
        for ( ph_step = 0; ph_step < ph->steps; ph_step++ ) {
            if ( ph->sentinel )
                sentinel_fill();
            k = ph_step & 63;
            if ( ph->setup == SETUP_BIG ) {
                big();
            } else if ( ph->setup == SETUP_ROW ) {
                row();
            } else if ( ph->setup == SETUP_CLIP_SWEEP ) {
                clip_sweep();
            } else if ( ph->setup == SETUP_SWEEP || ph->setup == SETUP_SWEEP_EDGES ) {
                sweep( ph->setup == SETUP_SWEEP_EDGES );
            } else if ( ph->setup == SETUP_PAINT ) {
                paint();
            } else if ( ph->setup == SETUP_FOOTPRINTS ) {
                footprints();
            } else if ( ph->setup == SETUP_REJECT ) {
                reject();
            } else if ( k == 1 ) {
                rnd_rect( 0 );
                wrect.height = wrect.width = 1;
                jsp_invalidate_rect( &wrect );
            } else if ( k ) {
                move_actors();
                for ( ops = 1 + ( rnd8() & 3 ); ops; ops-- )
                    do_op( ph->menu[ rnd_n( ph->menu_len ) ] );
                if ( k == 2 )
                    jsp_invalidate_rect( &full_screen );
            }
            end_step();
        }
    }
    finale();
    end_step();
    intrinsic_di();

    txt_p = txt;
#ifndef STRESS_NO_INTS
    if ( !isr_count ) {
        txt_str( "NO INTERRUPTS" );
        txt_out();
        for ( ;; ) ;
    }
#endif
    txt_str( "INTS " );
    txt_dec( isr_count );
    txt_out();

    txt_p = txt;
    txt_str( "STRESS steps=" );
    txt_dec( step );
    txt_str( " hash=" );
    txt_hex( hash_s );
    txt_hex( hash_h );
    txt_out();

    txt_p = txt;
    txt_str( "END" );
    txt_out();
}
