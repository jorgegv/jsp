// test_stress — PRNG-driven stress scenario: the correctness anchor of the
// redraw / compositing / deferred-operation hot paths.
//
// A fixed-seed PRNG drives a long sequence of steps.  A step is a small batch
// of operations on the public JSP API (sprites, tiles, colours, clip rects, the
// pool...), then jsp_redraw(), then the whole display file (0x4000-0x5AFF:
// pixels AND attributes, 6912 bytes) is folded into a 32-bit running hash.  The
// hash after step k therefore depends on every frame rendered up to step k, so
// two libraries that give the same hash after every step have drawn the same
// frames; the first step whose hash differs is the first frame that differs.
// What the draw / move / alloc / in_rect calls return is folded in as well, and
// so are the 256 bytes after the display file (0x5B00-0x5BFF, the 48K printer
// buffer, filled with a guard value first): a write past the attributes shows.
// So does a call that does not give IX back to its caller, or that leaves the
// interrupts enabled or disabled when it did not find them so: both are checked
// at every step, and the result folded in.
//
// Four steps out of five run with the interrupts enabled, and an interrupt
// routine that writes below the stack pointer of whatever it interrupts and
// leaves garbage in AF' ("Interrupts" below).  In the last phases the display
// file is filled with a pattern before the operations of every step ("Sentinel
// steps" below): jsp_redraw() paints the dirty cells only, so the hash of those
// steps pins which cells each operation marks dirty, none missing and none for
// nothing.
//
// Only the public API is used (the part of include/jsp.h above "Internal JSP
// Library functions and library data", plus JSP_TYPE_MASK2 / JSP_TYPE_LOAD1 and
// DEFINE_SPRITE), and nothing depends on timing (the interrupt routine changes
// nothing that is hashed, wherever the interrupts fall) or on uninitialized
// memory: a run is the same on every machine and every time.
//
// Output on the JNEXT magic port (0x00FF, ASCII):
//   T <step> <hash>                one line per step (-DSTRESS_TRAIL builds only)
//   INTS <n>                       interrupts taken (for the record: not in the trail)
//   STRESS steps=<n> hash=<hash>   after the last step
//   END
// The STRESS line is also printed on screen (row 23) through the JSP print
// API, so the screenshot regression (make zx-tests) pins the whole run.
//
//   make zx-stress                 build the -DSTRESS_TRAIL variant, run it and
//                                  compare the trail with tests/refs/zx/test_stress.trail
//   make zx-stress STRESS_UPDATE=1 rewrite that baseline (a deliberate change only)
//   make zx-stress-layouts         the same run once per link layout: the same
//                                  objects at other origins, so that the tables
//                                  of the library lie across page boundaries
//                                  (tools/zx-stress-layouts.pl) and the
//                                  interrupts fall elsewhere (link_delay())
//
// -DSTRESS_STOP_AT=<n> stops right after step n with the screen left as
// rendered, to look at the first step that differs.  Linked with the library
// objects of the normal build (the .scr is the display file as it was hashed,
// without the guard zone; the capture frame must be past the stop):
//   make build/test_stress.tap
//   zcc +zx -compiler=sdcc -SO3 --opt-code-size -Iinclude -lndos -m \
//       -DSTRESS_STOP_AT=<n> tests/zx/test_stress.c build/stress/lib/*.o \
//       build/stress/lib/zx/*.o build/stress/tests/*.o -o build/stop.bin -create-app
//   jnext --headless --machine 48k --load build/stop.tap \
//       --delayed-screenshot build/stop.scr --delayed-screenshot-frames 30000 \
//       --delayed-automatic-exit-frames 30100
//
// -DSTRESS_NO_INTS keeps the interrupts disabled for the whole run (built the
// same way, with -DSTRESS_TRAIL for the trail).  The trail is the same: a
// library that passes only so fails because of an interrupt.
//
// The scenario (phases[] below): a big-sprite sweep, a one-row sequence, a clip
// sweep, two alignment sweeps and a colour sweep (big(), row(), clip_sweep(),
// sweep(), paint()), all laid out by hand, and PRNG-driven phases (do_op());
// then the sentinel steps: two more sequences laid out by hand (footprints(),
// reject()), the big-sprite sweep once more and three PRNG-driven phases.
// 20 sprites, 8 static and 12 from the pool, MASK2 and LOAD1, 1x1 / 2x2 / 3x2 /
// 2x3 / 4x4 cells, plus two pairs of big ones (16x3 and 2x12 cells); the two
// 16x16 ball assets, and sprite and tile graphics made from PRNG data at
// addresses chosen by hand (the arena).

#include <stdint.h>
#include <arch/z80.h>
#include <intrinsic.h>

#include "jsp.h"

extern uint8_t test_sprite_mask2_pixels[];
extern uint8_t test_sprite_load1_pixels[];

#define MAGIC_PORT  0x00FF
#define RND_SEED    0x2A6D      // any value but 0
#define GUARD_VALUE 0xA5        // fills 0x5B00-0x5BFF, which the hash covers too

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

/////////////////////////////////////////////////////////////////////////
// Running hash: 32 bits of state in two 16-bit lanes, updated once per
// 16-bit word (little-endian) of the display file and of the guard zone after
// it (0x4000-0x5BFF, 3584 words):
//
//   h = ( h * x  mod  x^16 + x^5 + x^3 + x^2 + 1 ) + word    (mod 2^16)
//   s = s + h                                                (mod 2^16)
//
// h mixes a Galois-field multiply (a 16-bit LFSR step, period 65535) with an
// integer add, so the weight of a word depends on its position and no pair of
// changes cancels by symmetry; s is the running sum of every h.  Both updates
// are bijections of the state for a given word, so once two runs differ they
// stay different.
//
// SP walks the memory (pop = one word): end_step() disables the interrupts
// first.  About 70 T-states per word, 3.6 frames per call.
/////////////////////////////////////////////////////////////////////////

static uint16_t hash_h, hash_s;
static uint16_t hash_sp;

static void hash_screen( void ) __naked {
    __asm
    ld (_hash_sp),sp
    ld sp,0x4000
    ld hl,(_hash_h)
    ld de,(_hash_s)
    exx
    ld b,224            ; 224 * 16 words = 6912 + 256 bytes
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
    dec b
    jp nz,hash_loop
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

// Two things a library call must give back as it found them, and that no
// screen shows: IX, the frame pointer of the sdcc code that calls it, and the
// interrupt state (see "Interrupts" below).  Both are folded in at every step.
static uint16_t ix_main;        // IX in main(), so in end_step() too

static uint16_t get_ix( void ) __naked {
    __asm
    push ix
    pop hl
    ret
    __endasm;
}

// 1 if the interrupts are enabled.  LD A,I copies IFF2 to P/V; a real NMOS Z80
// gives 0 there when it accepts an interrupt during that very instruction, so
// a 0 is asked for twice (two interrupts are a frame apart).
static uint8_t ints_enabled( void ) __naked {
    __asm
    ld l,1
    ld a,i
    ret pe
    ld a,i
    ret pe
    dec l
    ret
    __endasm;
}

/////////////////////////////////////////////////////////////////////////
// Interrupts.  Four steps out of five run with the interrupts enabled, in IM 2
// with an ISR of our own (the ROM one needs IY, which JSP does not preserve:
// doc/ENGINE.md, "IY and the ZX ROM interrupt routine").  The ISR changes
// nothing that a correct library can see, so the hashes are the same as with
// the interrupts disabled; what it does is write 14 bytes below the stack
// pointer of the code it interrupts (the return address, two registers and
// garbage), and leave garbage in AF', which the library never uses and an ISR
// may therefore take without saving it (doc/SPEED-OPTIMIZATION.md,
// CORRECTNESS).  Code that keeps data below SP, or that borrows SP as a data
// pointer without disabling the interrupts, has that data overwritten when an
// interrupt falls there, and code that keeps something in AF' loses it; the
// damage shows in the frames that follow.
// Where the interrupts fall depends on the speed of the library, so this part
// of the anchor is a sample (thousands of interrupts per run), not a sweep.
// Every layout of `make zx-stress-layouts` is another sample: link_delay()
// makes every step begin later by a time that depends on where the program is
// linked.
//
// The other steps run with the interrupts disabled.  A library call must
// leave the interrupt state as it found it, whichever it was: chk_ints() looks
// after the operations of a step and again after its jsp_redraw().
//
// Vector table: 257 bytes of 0xE7 at 0xE600 (I = 0xE6) and a JP to the ISR at
// 0xE7E7, in the free RAM between the program and the JSP tables (0xE840).
/////////////////////////////////////////////////////////////////////////

#define IM2_TABLE   0xE600
#define IM2_VECTOR  0xE7
#define IM2_JP      0xE7E7

// one step in five with the interrupts disabled: a count that shares no factor
// with the 64-step pattern of the menu phases
#ifdef STRESS_NO_INTS
#define INTS_ON( n )    0
#else
#define INTS_ON( n )    ( (n) % 5 != 0 )
#endif

static uint16_t isr_count;      // interrupts taken: it depends on timing, so it is not hashed
static uint8_t  ints_on;        // the interrupt state the current step runs in
static uint8_t  int_bad;        // a library call of the step left another one

static void stress_isr( void ) __naked {
    __asm
    push af
    push hl
    ld hl,(_isr_count)
    inc hl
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

// install stress_isr in IM 2; call with the interrupts disabled
static void im2_init( void ) {
    uint8_t *p;
    for ( p = (uint8_t *)IM2_TABLE; p != (uint8_t *)( IM2_TABLE + 257 ); p++ )
        *p = IM2_VECTOR;
    *(uint8_t *)IM2_JP = 0xC3;                              // JP stress_isr
    *(uint16_t *)( IM2_JP + 1 ) = (uint16_t)stress_isr;
    __asm
    ld a,0xE6           ; I = IM2_TABLE >> 8
    ld i,a
    im 2
    __endasm;
}

static void chk_ints( void ) {
    if ( ints_enabled() != ints_on )
        int_bad = 1;
}

// A delay of 271 T-states per unit of the low byte of an address of the
// program, a frame at most.  Every step begins with one, so that the frame
// interrupts fall elsewhere in every link layout.  One delay at the start of
// the run is not enough (measured: 91 T-states there, and from the 21st
// interrupt on they all fall where they did): the stack and the display file
// are in contended memory, where the ULA holds every access until its own 8
// T-state slot, and two runs that are a little apart end up in step.
static void link_delay( void ) __naked {
    __asm
    ld b,_stress_isr & 0xFF
    inc b
link_delay_loop:
    ld a,16
link_delay_unit:
    dec a
    jr nz,link_delay_unit
    djnz link_delay_loop
    ret
    __endasm;
}

/////////////////////////////////////////////////////////////////////////
// Text output: a line is built in txt[], then sent to the magic port
/////////////////////////////////////////////////////////////////////////

static char  txt[ 40 ];
static char *txt_p;

static const uint16_t pow10[ 5 ] = { 10000, 1000, 100, 10, 1 };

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

// NUL-terminate txt[] and send it to the magic port as one line
static void txt_out( void ) {
    *txt_p = 0;
    for ( txt_p = txt; *txt_p; txt_p++ )
        z80_outp( MAGIC_PORT, *txt_p );
    z80_outp( MAGIC_PORT, '\n' );
}

// Marker for tools/zx-stress.jds: the run is over, END has been sent.  (The
// nop keeps it apart: z88dk aliases every ret-only function to one shared ret.)
void stress_done( void ) __naked {
    __asm
    nop
    ret
    __endasm;
}

/////////////////////////////////////////////////////////////////////////
// The arena.  The data the library reaches through pointers this program
// hands it (sprite graphics, tiles, clip rects, the sprite pool) is laid out
// here by hand instead of being left to the linker, in the RAM below the
// program (free: BASIC does not run again): every piece is at the same address
// in every build, whatever the size of the library, and the pieces that take()
// lays across a page boundary lie across it in every build.  Code that steps
// such a pointer with an 8-bit increment, or keeps only the low byte of an
// offset into it, draws something else.  main() fills the arena with PRNG
// bytes first: what a read outside a piece finds is fixed too, and is neither
// blank nor transparent.
/////////////////////////////////////////////////////////////////////////

#define ARENA_START 0x5E00
#define ARENA_END   0x7E00      // the stack is above: it starts near 0x7FA0, about 60 bytes deep
#define MAX_GAPS    32
static uint8_t  *arena_p;               // next free byte
static uint8_t  *gap_p[ MAX_GAPS ];     // what take() skipped on its way to a page boundary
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
// Sprite graphics.  Layout (tools/gfxgen.pl): 8 padding lines, then for each
// column its rows*8 data lines followed by 8 padding lines; the pixel pointer
// is the first data line of column 0.  MASK2: 2 bytes per line (mask, graph),
// padding (0xFF,0x00).  LOAD1: 1 byte per line, padding 0x00.
/////////////////////////////////////////////////////////////////////////

#define NUM_SHAPES  5       // the shapes of the actors (rows x cols) ...
#define SHAPE_TALL  5       // ... and two more for the big-sprite sweep: the columns
#define SHAPE_WIDE  6       // of their graphics are more than 255 bytes long or apart
static const uint8_t shape_rows[ 7 ] = { 1, 2, 3, 2, 4, 16,  2 };
static const uint8_t shape_cols[ 7 ] = { 1, 2, 2, 3, 4,  3, 12 };

#define M2_PAD      16      // bytes before the pixel pointer
#define L1_PAD      8

// Pixel pointers, indexed by "gfx id" = shape * 4 + type * 2 + frame
// (type 0 = MASK2, 1 = LOAD1; two animation frames each, the big shapes have
// one).  Frame 0 of the 2x2 shape is the ball asset; everything else is PRNG
// data in the arena (gen_gfx).
#define NUM_GFX         ( 7 * 4 )
#define GFX_LOAD1       2       // type bit of a gfx id
#define GFX_BALL_MASK2  4
#define GFX_BALL_LOAD1  6

static uint8_t *gfx[ NUM_GFX ];

// How many bytes of each graphic lie before a page boundary (0: wherever it
// falls).  The boundary then is inside the data of a column, at an even or an
// odd offset, so that every read of every draw kernel crosses a page somewhere
// in the alignment sweeps.
static const uint8_t gfx_split[ NUM_GFX ] = {
     24, 0,  12, 0,     // 1x1: line 4 of the only column
      0, 0,   0, 0,     // 2x2
    104, 0,   0, 0,     // 3x2: second column, line 12
      0, 0,  42, 0,     // 2x3: second column, line 10
     49, 0,   0, 0,     // 4x4: first and last column, between a mask and its graph byte
     16, 0, 108, 0,     // tall: the MASK2 pixel pointer is the first byte of a page
    117, 0,  68, 0,     // wide: third column (MASK2: between a mask and its graph byte)
};

static uint8_t  gg_i, gg_s, gg_c, gg_k, gg_lines;
static uint16_t gg_n;
static uint8_t *gg_p;

static void gen_gfx( void ) {
    for ( gg_i = 0; gg_i < NUM_GFX; gg_i++ ) {
        gg_s = gg_i >> 2;
        if ( gg_i == GFX_BALL_MASK2 ) {
            gfx[ gg_i ] = test_sprite_mask2_pixels;
            continue;
        }
        if ( gg_i == GFX_BALL_LOAD1 ) {
            gfx[ gg_i ] = test_sprite_load1_pixels;
            continue;
        }
        if ( gg_s >= SHAPE_TALL && ( gg_i & 1 ) ) {     // the big shapes have one frame
            gfx[ gg_i ] = gfx[ gg_i - 1 ];
            continue;
        }
        gg_lines = (uint8_t)( shape_rows[ gg_s ] << 3 );
        gg_n     = 8 + (uint16_t)shape_cols[ gg_s ] * ( gg_lines + 8 );     // LOAD1 bytes
        if ( gg_i & GFX_LOAD1 ) {
            gg_p = take( gg_n, gfx_split[ gg_i ] );
            gfx[ gg_i ] = gg_p + L1_PAD;
            for ( gg_k = 8; gg_k; gg_k-- )
                *gg_p++ = 0x00;
            for ( gg_c = shape_cols[ gg_s ]; gg_c; gg_c-- ) {
                for ( gg_k = gg_lines; gg_k; gg_k-- )
                    *gg_p++ = rnd8();
                for ( gg_k = 8; gg_k; gg_k-- )
                    *gg_p++ = 0x00;
            }
        } else {
            gg_p = take( gg_n << 1, gfx_split[ gg_i ] );
            gfx[ gg_i ] = gg_p + M2_PAD;
            for ( gg_k = 8; gg_k; gg_k-- ) {
                *gg_p++ = 0xFF;
                *gg_p++ = 0x00;
            }
            for ( gg_c = shape_cols[ gg_s ]; gg_c; gg_c-- ) {
                for ( gg_k = gg_lines; gg_k; gg_k-- ) {
                    *gg_p++ = rnd8();   // mask: 1 = transparent
                    *gg_p++ = rnd8();   // graph
                }
                for ( gg_k = 8; gg_k; gg_k-- ) {
                    *gg_p++ = 0xFF;
                    *gg_p++ = 0x00;
                }
            }
        }
    }
}

/////////////////////////////////////////////////////////////////////////
// Tiles and attributes
/////////////////////////////////////////////////////////////////////////

#define NUM_TILES       8
#define TILE_IDX        128     // tile-table indexes 128..135 hold tiles 0..7
static uint8_t *tiles;          // 8 tiles of 8 bytes
static uint8_t *xtiles;         // 16 bytes, a page boundary in the middle

#define TILE( k )       ( tiles + (uint8_t)( (k) << 3 ) )
#define XTILE( k )      ( xtiles + (k) )    // an 8-byte window: k = 1..7 lies across the boundary
#define FONT( ch )      ( (uint8_t *)( 0x3D00 + ( (uint16_t)( (ch) - 32 ) << 3 ) ) )   // ROM font

static void gen_tiles( void ) {
    tiles  = take( NUM_TILES * 8, 0 );
    xtiles = take( 16, 8 );
    for ( gg_i = 0; gg_i < NUM_TILES * 8; gg_i++ )
        tiles[ gg_i ] = rnd8();
    for ( gg_i = 0; gg_i < 16; gg_i++ )
        xtiles[ gg_i ] = rnd8();
    for ( gg_i = 0; gg_i < 8; gg_i++ ) {
        tiles[ gg_i ]     = 0xFF;                               // tile 0: solid
        tiles[ 8 + gg_i ] = ( gg_i & 1 ) ? 0x55 : 0xAA;         // tile 1: checkerboard
    }
}

// a ROM font character, one of the 8 tiles, or a tile across the page boundary
static uint8_t *rnd_tile( void ) {
    uint8_t r = rnd8();
    if ( r & 0x80 )
        return FONT( 33 + ( r & 63 ) );
    if ( r & 0x40 )
        return XTILE( r & 7 );
    return TILE( r & 7 );
}

static const uint8_t attr_tab[ 8 ] = { 0x38, 0x78, 0x30, 0x68, 0x28, 0x47, 0x0F, 0x16 };

// 3 in 4: a legible attribute; 1 in 4: any byte (BRIGHT and FLASH included)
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
#define NUM_ACTORS  ( NUM_STATIC + NUM_POOL )   // more than the registry holds

// DEFINE_SPRITE takes width x height in pixels; main() sets the pixel pointers
// (gfx[ static_gfx[] ]: the graphics are in the arena)
DEFINE_SPRITE( st0, 16, 16, 0, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( st1, 16, 16, 0, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( st2,  8,  8, 0, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( st3,  8,  8, 0, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( st4, 16, 24, 0, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( st5, 24, 16, 0, 0, 0, JSP_TYPE_LOAD1 );
DEFINE_SPRITE( st6, 32, 32, 0, 0, 0, JSP_TYPE_MASK2 );
DEFINE_SPRITE( st7, 32, 32, 0, 0, 0, JSP_TYPE_LOAD1 );

static struct jsp_sprite_s * const static_sprites[ NUM_STATIC ] = {
    &st0, &st1, &st2, &st3, &st4, &st5, &st6, &st7 };
static const uint8_t static_gfx[ NUM_STATIC ] = { 4, 6, 0, 2, 8, 14, 16, 18 };

// The pool array, in the arena, one of its sprites across a page boundary.
// new_pool() takes a fresh array: the split is elsewhere the second time.
static struct jsp_sprite_s *pool;

static void new_pool( uint8_t before ) __z88dk_fastcall {
    pool = (struct jsp_sprite_s *)take( NUM_POOL * sizeof( struct jsp_sprite_s ), before );
    jsp_sprite_pool_init( pool, NUM_POOL );
}

static struct jsp_sprite_s *a_sp[ NUM_ACTORS ];     // NULL: pool actor not allocated
static uint8_t  a_gfx[ NUM_ACTORS ];                // gfx id of its current pixels
static uint8_t  a_on[ NUM_ACTORS ];                 // drawn or moved, and not parked since
static uint8_t  a_x[ NUM_ACTORS ], a_y[ NUM_ACTORS ];
static int8_t   a_dx[ NUM_ACTORS ], a_dy[ NUM_ACTORS ];     // smooth-move velocity
static struct jsp_rect a_clip[ NUM_ACTORS ];        // its own clip rect (op_clip)

// the actor an operation works on, and where it goes
static uint8_t  ca;
static struct jsp_sprite_s *csp;
static uint8_t  cx, cy;

// row, col, width, height.  The rects live in the arena (gen_clips).  Three of
// them, all inside the screen, lie across a page boundary, after their first,
// second and third byte; 256 bytes below and above each there is a copy of the
// whole-screen rect, so a pointer that wraps within the page instead of
// crossing the boundary finds a rect that clips nothing, not noise that might
// clip the same.
static const struct jsp_rect clip_init[ 8 ] = {
    {  0,  0, 32, 24 },     // the whole screen: contains every footprint on it
    {  4,  4, 24, 16 },     // rows 4..19, cols 4..27
    {  8, 10,  6,  5 },     // rows 8..12, cols 10..15
    {  5,  5,  0, 10 },     // width 0: nothing is drawn
    {  5,  5, 10,  0 },     // height 0: nothing is drawn
    { 20, 28, 10, 10 },     // reaches beyond the bottom-right corner of the screen
    {  0,  0, 16, 12 },     // top-left quarter
    { 12, 16, 12,  8 },     // rows 12..19, cols 16..27
};
static const uint8_t clip_split[ 8 ] = { 0, 1, 2, 0, 0, 0, 0, 3 };
// The order they are taken in.  The first take of the arena begins a page
// (ARENA_START): the low byte of its address is 0, and code that tests one
// byte of a pointer for NULL takes that rect for no clip at all.  So it goes
// to a rect that cuts sprites (the top-left quarter), not to the whole screen.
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
        if ( gg_k )         // three takes in a row with the same split are 256 bytes apart
            put_rect( &clip_init[ 0 ], gg_k );
        clip_rects[ i ] = put_rect( &clip_init[ i ], gg_k );
        if ( gg_k )
            put_rect( &clip_init[ 0 ], gg_k );
    }
}
static struct jsp_rect clip_offscreen = { 2, 34, 4, 4 };    // wholly right of the screen

// (color, color_mask) pairs
static const uint8_t colours[ 16 ] = {
    0x00, 0x00,     // color 0: no colour management
    0x00, 0xF8,
    0x02, 0xF8,     // red ink; paper, bright and flash kept
    0x47, 0x00,     // the whole attribute replaced
    0x28, 0x07,     // cyan paper; ink kept
    0x05, 0xFF,     // everything kept: no change
    0xC6, 0x38,     // flash, bright, yellow ink; paper kept
    0x16, 0xC0,
};
static const uint8_t colour_masks[ 4 ] = { 0x00, 0xF8, 0x07, 0xFF };

/////////////////////////////////////////////////////////////////////////
// Phase state
/////////////////////////////////////////////////////////////////////////

#define REGION_FULL     0   // teleports anywhere, edge cases mixed in
#define REGION_PILE     1   // teleports into one 16x16 pixel box: everything overlaps
#define REGION_EDGES    2   // teleports to corners, edges and off-screen only

static uint8_t  ph_i, ph_step, ops;         // phase, step within it, operations left in the step
static uint16_t step;                       // steps done so far

static uint8_t region;
static uint8_t x_lo, x_hi, y_lo, y_hi;      // bounds the smooth movers bounce in

// foreground cells drawn by op_fg_tile, oldest first (a ring)
#define FG_MAX  16
static uint8_t fg_row[ FG_MAX ], fg_col[ FG_MAX ];
static uint8_t fg_head, fg_count;

static uint8_t r_row, r_col;                // a cell
static struct jsp_rect wrect;               // a rect for clear / invalidate
static struct jsp_rect full_screen = { 0, 0, 32, 24 };

/////////////////////////////////////////////////////////////////////////
// Sprite operations
/////////////////////////////////////////////////////////////////////////

// a random actor that has a sprite (the static ones always do)
static void pick_actor( void ) {
    ca = rnd_n( NUM_ACTORS );
    while ( !a_sp[ ca ] )
        if ( ++ca == NUM_ACTORS )
            ca = 0;
    csp = a_sp[ ca ];
}

// Draw / move actor ca to (cx,cy) through one of the API variants: mostly a
// plain move; sometimes a draw (which leaves the old image of a sprite that
// is on screen), an animation frame, a type change or a typed wrapper.  A
// sprite that is not on screen (never drawn, or parked) gets them all alike.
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
                                  : jsp_draw_sprite_mask2( csp, cx, cy );
            break;
        case 2:
        case 3:
        case 8:
        case 9:
        case 10:
        case 11:
            g ^= 1;                                     // the other frame
            r = jsp_move_sprite_frame( csp, gfx[ g ], cx, cy );
            break;
        case 4:
            g = ( g & 0xFC ) | ( rnd8() & 1 );          // becomes MASK2
            r = jsp_move_sprite_mask2_frame( csp, gfx[ g ], cx, cy );
            break;
        case 5:
            g = ( g & 0xFC ) | GFX_LOAD1 | ( rnd8() & 1 );      // becomes LOAD1
            r = jsp_move_sprite_load1_frame( csp, gfx[ g ], cx, cy );
            break;
        case 6:
            r = ( g & GFX_LOAD1 ) ? jsp_move_sprite_load1( csp, cx, cy )
                                  : jsp_move_sprite_mask2( csp, cx, cy );
            break;
        default:
            r = jsp_move_sprite( csp, cx, cy );
            break;
    }
    a_gfx[ ca ] = g;
    a_x[ ca ]   = cx;
    a_y[ ca ]   = cy;
    a_on[ ca ]  = 1;
    fold( r );              // 0: the registry was full
}

// A position for actor ca: the whole 0..255 range in x, mostly 0..207 in y
// (192 and up is off-screen), with the special cases over-represented.
static void gen_pos( void ) {
    uint8_t m = rnd8() & 15;
    uint8_t w = (uint8_t)( shape_cols[ a_gfx[ ca ] >> 2 ] << 3 );
    uint8_t h = (uint8_t)( shape_rows[ a_gfx[ ca ] >> 2 ] << 3 );
    cx = rnd8();
    cy = rnd_n( 208 );
    if ( region == REGION_PILE ) {
        cx = 104 + ( cx & 15 );
        cy = 80 + ( cy & 15 );
        return;
    }
    if ( region == REGION_EDGES )
        m &= 7;
    switch ( m ) {
        case 0:     // top-left corner
            cx = 0;
            cy = 0;
            break;
        case 1:     // touching or crossing the right edge
            cx = (uint8_t)( 252 - w + ( cx & 7 ) );
            break;
        case 2:     // touching or crossing the bottom edge
            cy = (uint8_t)( 188 - h + ( cy & 7 ) );
            break;
        case 3:     // off-screen
            cy = 192 + ( cy & 63 );
            break;
        case 4:     // bottom-right corner
            cx = (uint8_t)( 252 - w + ( cx & 7 ) );
            cy = (uint8_t)( 188 - h + ( cy & 7 ) );
            break;
        case 5:     // cell-aligned x
            cx &= 0xF8;
            break;
        case 6:     // cell-aligned y
            cy &= 0xF8;
            break;
        case 7:     // both
            cx &= 0xF8;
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

// Smooth moves: every actor on screen that has a velocity advances by it
// (1-4 pixels per axis), bouncing off the bounds of the phase.
static int16_t mv_t;

static void move_actors( void ) {
    for ( ca = 0; ca < NUM_ACTORS; ca++ ) {
        csp = a_sp[ ca ];
        if ( !csp || !a_on[ ca ] || !( a_dx[ ca ] | a_dy[ ca ] ) )
            continue;
        // turn back when leaving the bounds (not when coming in from outside them)
        mv_t = (int16_t)a_x[ ca ] + a_dx[ ca ];
        if ( ( mv_t < (int16_t)x_lo && a_dx[ ca ] < 0 ) || ( mv_t > (int16_t)x_hi && a_dx[ ca ] > 0 ) ) {
            a_dx[ ca ] = -a_dx[ ca ];
            mv_t = (int16_t)a_x[ ca ] + a_dx[ ca ];
        }
        cx = (uint8_t)mv_t;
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
    if ( !( rnd8() & 3 ) )          // 1 in 4 stands still while the others cross it
        a_dx[ ca ] = a_dy[ ca ] = 0;
}

static void op_park( void ) {
    pick_actor();
    jsp_sprite_park( csp );
    a_on[ ca ] = 0;
}

// a new colour for sprite csp: one of the fixed pairs, any colour with one of
// the four special masks, or any colour and any mask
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

// No clip, one of the fixed rects, or a rect around the sprite's own cells
// that is moved / resized by up to one cell: it contains the sprite or cuts it
// on any side.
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
        v = (uint8_t)( ( a_x[ ca ] >> 3 ) + rnd_n( 3 ) );
        oc_r->col    = v ? v - 1 : 0;
        oc_r->height = shape_rows[ g ] + rnd_n( 3 );
        oc_r->width  = shape_cols[ g ] + rnd_n( 3 );
    }
    jsp_sprite_set_clip( csp, oc_r );
}

static void op_in_rect( void ) {
    pick_actor();
    if ( rnd8() & 1 )
        fold( jsp_sprite_in_rect( csp, clip_rects[ rnd8() & 7 ], a_x[ ca ], a_y[ ca ] ) );
    else
        fold( jsp_sprite_in_rect( csp, clip_rects[ rnd8() & 7 ], rnd8(), rnd8() ) );
}

/////////////////////////////////////////////////////////////////////////
// Pool operations
/////////////////////////////////////////////////////////////////////////

static void op_pool_alloc( void ) {
    uint8_t s = rnd_n( NUM_SHAPES ), g;
    csp = jsp_sprite_alloc( shape_rows[ s ], shape_cols[ s ] );
    fold( csp != 0 );
    if ( !csp )
        return;                     // pool exhausted
    // the pool is as big as the pool half of the actor table: one is free
    for ( ca = NUM_STATIC; a_sp[ ca ]; ca++ )
        ;
    g = (uint8_t)( s << 2 ) | ( rnd8() & 3 );
    csp->pixels   = gfx[ g ];
    csp->type_ptr = ( g & GFX_LOAD1 ) ? JSP_TYPE_LOAD1 : JSP_TYPE_MASK2;
    a_sp[ ca ]  = csp;
    a_gfx[ ca ] = g;
    a_on[ ca ]  = 0;
    a_x[ ca ]   = a_y[ ca ] = 0;
    a_dx[ ca ]  = (int8_t)( rnd_n( 9 ) - 4 );
    a_dy[ ca ]  = (int8_t)( rnd_n( 9 ) - 4 );
    if ( rnd8() & 3 ) {             // 3 in 4: on screen at once
        gen_pos();
        place();
    }
}

// free pool actor i, with or without parking it first (not parked, its image
// stays on screen until something else dirties those cells)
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
            return;                 // none allocated
    }
    free_actor( i );
}

// draw / move on a pool slot that is not allocated: must do nothing
static void op_stale( void ) {
    csp = &pool[ rnd_n( NUM_POOL ) ];
    if ( !csp->flags.initialized ) {
        if ( rnd8() & 1 )
            jsp_move_sprite( csp, rnd8(), rnd8() );
        else
            jsp_draw_sprite( csp, rnd8(), rnd8() );
    }
}

/////////////////////////////////////////////////////////////////////////
// Background / foreground operations
/////////////////////////////////////////////////////////////////////////

static void rnd_cell( void ) {
    r_row = rnd_n( 24 );
    r_col = rnd8() & 31;
}

// 1 in 2: any cell; 1 in 2: a cell under or right next to a sprite
static void near_cell( void ) {
    uint8_t r, c, g;
    rnd_cell();
    if ( rnd8() & 1 )
        return;
    pick_actor();
    g = a_gfx[ ca ] >> 2;
    r = (uint8_t)( ( a_y[ ca ] >> 3 ) + rnd_n( shape_rows[ g ] + 3 ) - 1 );
    c = (uint8_t)( ( a_x[ ca ] >> 3 ) + rnd_n( shape_cols[ g ] + 3 ) - 1 );
    if ( r < 24 && c < 32 ) {
        r_row = r;
        r_col = c;
    }
}

// a rect inside the screen: any size, or up to 6x6 cells
static void rnd_rect( uint8_t big ) __z88dk_fastcall {
    uint8_t n;
    rnd_cell();
    wrect.row = r_row;
    wrect.col = r_col;
    n = 24 - r_row;
    if ( !big && n > 6 )
        n = 6;
    wrect.height = 1 + rnd_n( n );
    n = 32 - r_col;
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

// tile by ROM font character, by registered index, blank, or by pointer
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
    else        // a letter of op_print's strings (none of the final STRESS line's)
        jsp_tile_register( 'G' + rnd_n( 11 ), rnd_tile() );
}

// row, col, width, height: all inside the screen (jsp_tile_put has no bounds)
static struct jsp_rect text_rects[ 3 ] = {
    {  2,  3, 12,  4 },
    { 16, 20,  5,  6 },
    { 21,  0, 32,  3 },
};
static struct jsp_rect      final_rect = { 23, 0, 32, 1 };
static struct jsp_print_ctx pctx = JSP_PRINT_CTX_INIT( final_rect, 0x38 );

#define NUM_STRINGS 5
static const char * const strings[ NUM_STRINGS ] = {
    "JSP\x7f",                        // 127: the last character that is printed
    "STRESS TEST",
    "0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ",
    "not\x01printed\x1f\x80\xfe: skipped!",
    "",
};

static void op_print( void ) {
    uint8_t k = rnd8() & 3;
    if ( k == 3 ) {                 // no clip: the whole screen
        pctx.clip = 0;
        rnd_cell();
    } else {                        // inside a rect, or on its right edge (wraps at once)
        pctx.clip = &text_rects[ k ];
        r_row = pctx.clip->row + rnd_n( pctx.clip->height );
        r_col = pctx.clip->col + rnd_n( pctx.clip->width + 1 );
    }
    jsp_print_set_pos( &pctx, r_row, r_col );
    pctx.attr = rnd_attr();
    jsp_print_string( &pctx, strings[ rnd_n( NUM_STRINGS ) ] );
}

static const uint8_t clear_chars[ 4 ] = { ' ', 0, '#', (uint8_t)( TILE_IDX + 1 ) };

static void op_clear_rect( void ) {
    uint8_t r = rnd8();
    rnd_rect( ( r & 0x70 ) == 0 );          // 1 in 8: any size
    jsp_clear_rect( &wrect, rnd_attr(), clear_chars[ r & 3 ], ( r >> 2 ) & 3 );
}

static void op_invalidate( void ) {
    uint8_t k = rnd8() & 15;
    if ( k == 0 ) {                 // the whole screen
        jsp_invalidate_rect( &full_screen );
        return;
    }
    rnd_rect( k == 1 );             // small; k == 1: any size
    if ( k == 2 ) {                 // from near the bottom-right corner to beyond it
        wrect.row    = 16 + ( r_row & 7 );
        wrect.col    = 24 + ( r_col & 7 );
        wrect.height = 16;
        wrect.width  = 16;
    } else if ( k == 3 ) {          // wholly below or right of the screen: nothing
        if ( r_row & 1 )
            wrect.row = 24 + ( r_row & 7 );
        else
            wrect.col = 32 + ( r_col & 7 );
    }
    jsp_invalidate_rect( &wrect );
}

// oldest foreground cell back to background (a new tile, or the default one)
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
// Big sprites: a tall pair (16 rows x 3 columns), then a wide pair (2 rows x
// 12 columns), from the pool; a LOAD1 one below and a MASK2 one above.  The
// columns of their graphics are more than 255 bytes long or more than 255
// bytes apart, which no other sprite of the scenario has, and they lie across
// several page boundaries (gfx_split).  Each pair goes through every row
// alignment with its columns on cell boundaries, then again between them, the
// two sprites apart and wholly on screen; then one over the other across the
// right and bottom edges; then it is freed.
/////////////////////////////////////////////////////////////////////////

#define BIG_STEPS   20      // per pair

// [tall, wide][apart, at the edges][LOAD1, MASK2]
static const uint8_t big_x[ 2 ][ 2 ][ 2 ] = { { {  16, 120 }, { 228, 232 } }, { {   8, 112 }, { 156, 164 } } };
static const uint8_t big_y[ 2 ][ 2 ][ 2 ] = { { {   8,   8 }, {  60,  72 } }, { {  16,  96 }, { 172, 176 } } };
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
        if ( !q ) {                     // the last pair goes, the next one comes
            if ( pair ) {
                jsp_sprite_park( big_sp[ i ] );
                jsp_sprite_free( big_sp[ i ] );
            }
            if ( pair == 2 )
                continue;
            csp = jsp_sprite_alloc( shape_rows[ SHAPE_TALL + pair ], shape_cols[ SHAPE_TALL + pair ] );
            fold( csp != 0 );
            csp->pixels   = gfx[ ( ( SHAPE_TALL + pair ) << 2 ) + ( i ? 0 : GFX_LOAD1 ) ];
            csp->type_ptr = i ? JSP_TYPE_MASK2 : JSP_TYPE_LOAD1;
            jsp_sprite_set_color( csp, colours[ 4 + ( i << 1 ) ], colours[ 5 + ( i << 1 ) ] );
            big_sp[ i ] = csp;
        }
        fold( jsp_move_sprite( big_sp[ i ], big_x[ pair ][ edges ][ i ] + xo,
                               big_y[ pair ][ edges ][ i ] + yo ) );
    }
}

/////////////////////////////////////////////////////////////////////////
// One cell row: the two 1x1 sprites, y-aligned, come, move, change and go in
// cell row 12 while nothing else is on screen.  Every covered cell of every
// frame is in that one row, so whatever a redraw keeps for the next one about
// the row (which sprites are in it, where, with what graphics, colour or
// clip) is stale, and shows unless it is worked out again.
/////////////////////////////////////////////////////////////////////////

#define ROW_STEPS   10
#define ROW_Y       96                                      // cell row 12
static struct jsp_rect row_cells = { 12, 10, 2, 1 };        // the cells of the first one in steps 2 to 5
static struct jsp_rect row_clip  = { 12, 11, 1, 1 };        // the second of them

static void row( void ) {
    switch ( ph_step ) {
        case 0:     // the MASK2 one, alone
            fold( jsp_move_sprite( a_sp[ 2 ], 80, ROW_Y ) );
            break;
        case 1:     // the LOAD1 one comes into the row, ten columns away
            fold( jsp_move_sprite( a_sp[ 3 ], 160, ROW_Y ) );
            break;
        case 2:     // the first moves within the row
            fold( jsp_move_sprite( a_sp[ 2 ], 83, ROW_Y ) );
            break;
        case 3:     // its other frame, set in the struct: no call tells the library
            a_sp[ 2 ]->pixels = gfx[ 1 ];
            jsp_invalidate_rect( &row_cells );
            break;
        case 4:     // a colour
            jsp_sprite_set_color( a_sp[ 2 ], 0x47, 0x00 );
            jsp_invalidate_rect( &row_cells );
            break;
        case 5:     // a clip rect that keeps its second cell only
            jsp_sprite_set_clip( a_sp[ 2 ], &row_clip );
            jsp_invalidate_rect( &row_cells );
            break;
        case 6:     // unclipped; the second goes, the first moves on
            jsp_sprite_set_clip( a_sp[ 2 ], 0 );
            jsp_sprite_park( a_sp[ 3 ] );
            fold( jsp_move_sprite( a_sp[ 2 ], 86, ROW_Y ) );
            break;
        case 7:     // the second comes back, over the second cell of the first
            fold( jsp_move_sprite( a_sp[ 3 ], 90, ROW_Y ) );
            break;
        case 8:     // the first goes: the second stays on the cell they shared
            jsp_sprite_park( a_sp[ 2 ] );
            break;
        default:    // both gone, and the first as it was
            jsp_sprite_park( a_sp[ 3 ] );
            jsp_sprite_set_color( a_sp[ 2 ], 0, 0 );
            a_sp[ 2 ]->pixels = gfx[ 0 ];
            break;
    }
}

/////////////////////////////////////////////////////////////////////////
// Clip sweep: the LOAD1 ball (2x2 cells, cell-aligned) is clipped in turn by
// the three rects that lie across a page boundary.  For each it goes to the
// top-left and bottom-right corners of the rect (wholly inside), then one
// cell out across its left, top, right and bottom edge.  The cells around the
// sprite are redrawn at every step, so a cell drawn outside the rect shows.
// The last step also asks jsp_sprite_in_rect() about the edges of a rect.
/////////////////////////////////////////////////////////////////////////

#define CLIP_STEPS  ( 3 * 6 + 1 )
static const uint8_t clip_sweep_rects[ 3 ] = { 1, 2, 7 };       // the split ones

// jsp_sprite_in_rect() and clip_rects[ 2 ] (rows 8..12, cols 10..15): actor, x, y
#define NUM_IN_RECT 9
static const uint8_t in_rect_tab[ NUM_IN_RECT ][ 3 ] = {
    { 2,  87,  71 },    // 1x1: the top-left cell (where in the cell does not count)
    { 2,  79,  64 },    //      one pixel left of it: the cell before
    { 2,  80,  63 },    //      one pixel above it: the cell above
    { 2, 127, 103 },    //      the bottom-right cell
    { 2, 128,  96 },    //      one cell right of it
    { 2, 120, 104 },    //      one cell below it
    { 6,  96,  72 },    // 4x4: its right and bottom edges on those of the rect
    { 6, 104,  72 },    //      one cell right
    { 6,  96,  80 },    //      one cell down
};

static void clip_sweep( void ) {
    uint8_t k = 0, v = ph_step;
    while ( v >= 6 ) {
        v -= 6;
        k++;
    }
    if ( k == 3 ) {             // the sprite goes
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
        case 1: r_row += oc_r->height - 2; r_col += oc_r->width - 2; break;
        case 2: r_col--;                        break;
        case 3: r_row--;                        break;
        case 4: r_col += oc_r->width - 1;       break;
        case 5: r_row += oc_r->height - 1;      break;
    }
    jsp_sprite_set_clip( a_sp[ 1 ], oc_r );
    fold( jsp_move_sprite( a_sp[ 1 ], (uint8_t)( r_col << 3 ), (uint8_t)( r_row << 3 ) ) );
    wrect.row    = r_row - 1;
    wrect.col    = r_col - 1;
    wrect.height = 4;
    wrect.width  = 4;
    jsp_invalidate_rect( &wrect );
}

/////////////////////////////////////////////////////////////////////////
// Alignment sweeps: the 8 static sprites, apart from each other, take every
// sub-cell alignment in turn, one per step: x offset = step & 7, y offset =
// step >> 3.  First in the middle of the screen (straddling the screen
// thirds), with the cells around each sprite redrawn at every step: anything
// composited next to a sprite shows at once.  Then - types swapped, so both
// sweeps together draw every shape as MASK2 and as LOAD1, and each with its
// own colour - across the right and bottom edges, where only the cells the
// moves mark dirty are redrawn: a cell left unmarked shows as a trail.  A
// kernel that fails for one alignment fails at that step.
/////////////////////////////////////////////////////////////////////////

static const uint8_t sweep_x[ 2 ][ NUM_STATIC ] = {
    {   8,  40,  72,  96, 120, 152, 192,  16 },
    { 240,   8, 248, 248,  64, 232, 224, 120 },     // 240 and up: over the right edge
};
static const uint8_t sweep_y[ 2 ][ NUM_STATIC ] = {
    {   8,   8,   8,   8,  48,   8, 104,  56 },
    {   8, 176, 184,  40, 168,  96, 128, 160 },     // 160 and up: over the bottom edge
};

static void sweep( uint8_t edges ) __z88dk_fastcall {
    uint8_t g;
    for ( ca = 0; ca < NUM_STATIC; ca++ ) {
        a_x[ ca ]  = sweep_x[ edges ][ ca ] + ( ph_step & 7 );
        a_y[ ca ]  = sweep_y[ edges ][ ca ] + ( ph_step >> 3 );
        a_on[ ca ] = 1;
        fold( jsp_move_sprite( a_sp[ ca ], a_x[ ca ], a_y[ ca ] ) );
        if ( !edges ) {         // its cells and one more on every side
            g = a_gfx[ ca ] >> 2;
            wrect.row    = ( a_y[ ca ] >> 3 ) - 1;
            wrect.col    = ( a_x[ ca ] >> 3 ) - 1;
            wrect.height = shape_rows[ g ] + 3;
            wrect.width  = shape_cols[ g ] + 3;
            jsp_invalidate_rect( &wrect );
        }
    }
}

/////////////////////////////////////////////////////////////////////////
// Colour sweep: the 8 static sprites start where the edge sweep left them,
// over the right and bottom edges; four stand on foreground cells and four
// are clipped.  At every step each of them either gets a new colour, which
// jsp_apply_sprite_color() writes straight into the attributes, or (one step
// in four) moves one pixel up and left, back across the edge.  A sprite that
// does not move leaves no cell dirty, so the hash sees exactly what that call
// wrote: its cells, and any cell it should not have touched.
/////////////////////////////////////////////////////////////////////////

static struct jsp_rect paint_clip_a = { 12, 30, 5, 2 };     // rows 12..13, cols 30..34: over the right edge
static struct jsp_rect paint_clip_b = { 21, 16, 2, 2 };     // rows 21..22, cols 16..17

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
// Sentinel steps.  In the phases above a cell that is painted for nothing, or
// that is not painted when the library paints it today, shows only where the
// screen happens to hold something stale.  A phase with `sentinel` set fills
// the whole display file, before the operations of each of its steps, with a
// pattern that no cell of the scenario holds.  jsp_redraw() then paints the
// dirty cells and leaves the pattern everywhere else, so the hash of the step
// pins the set of cells its operations marked dirty, exactly.
/////////////////////////////////////////////////////////////////////////

#define SENT_PIXELS 0x99
#define SENT_ATTR   0x5A

static void sentinel_fill( void ) __naked {
    __asm
    ld hl,0x4000
    ld de,0x4001
    ld bc,0x17FF
    ld (hl),SENT_PIXELS
    ldir
    ld hl,0x5800
    ld de,0x5801
    ld bc,0x02FF
    ld (hl),SENT_ATTR
    ldir
    ret
    __endasm;
}

// actor i is the one the next calls work on
static void actor( uint8_t i ) __z88dk_fastcall {
    ca  = i;
    csp = a_sp[ i ];
}

// actor ca to (cx,cy) with a plain move
static void move_to( void ) {
    fold( jsp_move_sprite( csp, cx, cy ) );
    a_x[ ca ]  = cx;
    a_y[ ca ]  = cy;
    a_on[ ca ] = 1;
}

// every pool actor is freed as it is: not parked, so no cell is marked
static void drop_pool( void ) {
    uint8_t i;
    for ( i = NUM_STATIC; i < NUM_ACTORS; i++ )
        if ( a_sp[ i ] ) {
            jsp_sprite_free( a_sp[ i ] );
            a_sp[ i ] = 0;
            a_on[ i ] = 0;
        }
}

/////////////////////////////////////////////////////////////////////////
// Footprints (sentinel steps): the 8 static sprites jump back and forth
// between their two places of the alignment sweeps, mid-screen and across
// the right and bottom edges, with every x offset and y offsets 0, 3 and 6.
// The two places of a sprite are apart, so each step shows the cells it left
// and the cells it came to as two separate blocks.  Each sprite in turn is
// moved (the cells it leaves, unclipped, and the ones it comes to, clipped),
// moved again, drawn (the ones it comes to, only), moved, and parked where it
// is (its cells, unclipped; the move that follows marks no cell behind it).
// No clip rect in the first half; in the second half seven of them have one:
// it cuts the sprite on the right, on the left, above or below, or contains
// it, mid-screen, and leaves nothing of it at the edges (sprite 2: the other
// way round).
/////////////////////////////////////////////////////////////////////////

#define FP_STEPS    64

static struct jsp_rect fp_clip_top    = { 2, 18, 6, 4 };    // rows 2..5, cols 18..23
static struct jsp_rect fp_clip_bottom = { 0,  0, 8, 2 };    // rows 0..1, cols 0..7

static void footprints( void ) {
    uint8_t spot = ph_step & 1, k = ph_step >> 1, yo;
    yo = ( k & 8 ) ? ( ( k & 16 ) ? 6 : 3 ) : 0;
    if ( ph_step == FP_STEPS / 2 ) {
        jsp_sprite_set_clip( a_sp[ 0 ], &fp_clip_bottom );      // its first row only
        jsp_sprite_set_clip( a_sp[ 1 ], clip_rects[ 6 ] );      // contains it
        jsp_sprite_set_clip( a_sp[ 2 ], clip_rects[ 5 ] );      // the corner cell and beyond
        jsp_sprite_set_clip( a_sp[ 4 ], clip_rects[ 6 ] );      // its first column only
        jsp_sprite_set_clip( a_sp[ 5 ], &fp_clip_top );         // all but its first row
        jsp_sprite_set_clip( a_sp[ 6 ], clip_rects[ 7 ] );      // all but its last column
        jsp_sprite_set_clip( a_sp[ 7 ], clip_rects[ 1 ] );      // all but its first two columns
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

/////////////////////////////////////////////////////////////////////////
// Rejected sprites (sentinel steps): the pool is full and the registry too,
// with the 8 static sprites and the first 8 of the pool; the last 4 of the
// pool were moved without getting in.  A rejected sprite is not drawn, but
// its moves, draws and parks mark cells dirty like those of any other sprite,
// and here that is all there is to see of them.  One gets in when a slot of
// the registry is freed, and the sprite that takes the freed pool slot is
// rejected in its turn.
/////////////////////////////////////////////////////////////////////////

#define REJECT_STEPS    10
#define REJ0            16      // the first of the four rejected actors

static struct jsp_rect rej_clip = { 18, 28, 3, 3 };     // rows 18..20, cols 28..30

// a pool sprite for actor i; shape, type and frame follow from i
static void alloc_actor( uint8_t i ) __z88dk_fastcall {
    uint8_t s = i % NUM_SHAPES, g = (uint8_t)( s << 2 ) | ( i & 3 );
    csp = jsp_sprite_alloc( shape_rows[ s ], shape_cols[ s ] );
    fold( csp != 0 );
    csp->pixels   = gfx[ g ];
    csp->type_ptr = ( g & GFX_LOAD1 ) ? JSP_TYPE_LOAD1 : JSP_TYPE_MASK2;
    a_sp[ i ]  = csp;
    a_gfx[ i ] = g;
    a_on[ i ]  = 0;
    a_dx[ i ]  = a_dy[ i ] = 0;
}

static void reject( void ) {
    switch ( ph_step ) {
        case 0:     // no more than the setup: 20 sprites came to their places
            break;
        case 1:     // a rejected sprite moves far: the cells it leaves, the cells it comes to
            actor( REJ0 );
            cx = 20;
            cy = 60;
            move_to();
            break;
        case 2:     // another is drawn elsewhere: the cells it comes to, and no others
            actor( REJ0 + 1 );
            a_x[ ca ] = 200;
            a_y[ ca ] = 20;
            fold( jsp_draw_sprite( csp, 200, 20 ) );
            break;
        case 3:     // another is parked: its cells
            actor( REJ0 + 2 );
            jsp_sprite_park( csp );
            a_on[ ca ] = 0;
            break;
        case 4:     // the last one (4x4) gets a clip rect inside its cells and moves a few
                    // pixels: all the cells it leaves, and those it comes to inside the rect
            actor( REJ0 + 3 );
            jsp_sprite_set_clip( csp, &rej_clip );
            cx = a_x[ ca ] + 3;
            cy = a_y[ ca ] + 5;
            move_to();
            break;
        case 5:     // and is parked: all its cells, whatever the rect
            jsp_sprite_park( a_sp[ REJ0 + 3 ] );
            a_on[ REJ0 + 3 ] = 0;
            break;
        case 6:     // the two parked ones come back, still rejected: the cells they come to
            actor( REJ0 + 2 );
            cx = 100;
            cy = 170;                   // across the bottom edge
            move_to();
            actor( REJ0 + 3 );
            cx = 216;
            cy = 139;
            move_to();
            break;
        case 7:     // a registered pool sprite is freed as it is (no cell marked); the first
                    // rejected one moves two pixels and gets in
            jsp_sprite_free( a_sp[ NUM_STATIC ] );
            a_sp[ NUM_STATIC ] = 0;
            a_on[ NUM_STATIC ] = 0;
            actor( REJ0 );
            cx = a_x[ ca ] + 2;
            cy = a_y[ ca ] + 2;
            move_to();
            break;
        case 8:     // the freed pool slot is taken again: the newcomer is rejected in its turn
            alloc_actor( NUM_STATIC );
            ca = NUM_STATIC;
            cx = 130;
            cy = 90;
            move_to();
            break;
        default:    // a rejected sprite is freed as it is (no cell marked), another moves on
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
// Operation menus and phases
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

// An operation is picked uniformly from the menu of the phase: repeats are weights.
static const uint8_t menu_bg[] = {      // no sprite on screen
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
static const uint8_t menu_pile[] = {    // overlapping sprites
    OP_TELEPORT, OP_TELEPORT, OP_TELEPORT, OP_TELEPORT, OP_VELOCITY, OP_VELOCITY,
    OP_PARK, OP_COLOUR, OP_COLOUR, OP_APPLY_COLOUR, OP_FG_TILE, OP_FG_DEMOTE,
    OP_BG_TILE, OP_TILE_PUT, OP_INVALIDATE };
static const uint8_t menu_clip[] = {    // clip rects
    OP_CLIP, OP_CLIP, OP_CLIP, OP_CLIP, OP_TELEPORT, OP_TELEPORT, OP_VELOCITY,
    OP_VELOCITY, OP_COLOUR, OP_APPLY_COLOUR, OP_APPLY_COLOUR, OP_INVALIDATE,
    OP_BG_TILE, OP_IN_RECT, OP_PARK };
static const uint8_t menu_pool[] = {    // sprites enter and leave the registry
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

// what a phase does before its first step
enum { SETUP_NONE, SETUP_BIG, SETUP_ROW, SETUP_CLIP_SWEEP, SETUP_SWEEP, SETUP_SWEEP_EDGES,
       SETUP_PAINT, SETUP_WALL, SETUP_CLIPS, SETUP_UNCLIP, SETUP_CROWD, SETUP_REINIT,
       SETUP_EMPTY_POOL, SETUP_FOOTPRINTS, SETUP_REJECT };

struct phase {
    const uint8_t *menu;
    uint8_t        menu_len;
    uint8_t        steps;
    uint8_t        setup;
    uint8_t        region;
    uint8_t        sentinel;    // sentinel steps (sentinel_fill)
};

#define MENU( m )   m, sizeof( m )

#define NUM_PHASES  24
static const struct phase phases[ NUM_PHASES ] = {
    { 0, 0,   2 * BIG_STEPS + 1, SETUP_BIG,         REGION_FULL  }, // big-sprite sweep (no menu)
    { 0, 0,           ROW_STEPS, SETUP_ROW,         REGION_FULL  }, // one cell row (no menu)
    { 0, 0,          CLIP_STEPS, SETUP_CLIP_SWEEP,  REGION_FULL  }, // clip sweep (no menu)
    { MENU( menu_bg ),       48, SETUP_NONE,        REGION_FULL  }, // background only
    { 0, 0,                  64, SETUP_SWEEP,       REGION_FULL  }, // alignment sweep (no menu)
    { 0, 0,                  64, SETUP_SWEEP_EDGES, REGION_FULL  }, // the same, over the screen edges
    { 0, 0,                  32, SETUP_PAINT,       REGION_FULL  }, // colour sweep (no menu)
    { MENU( menu_sprites ), 128, SETUP_UNCLIP,      REGION_FULL  }, // the static sprites move about
    { MENU( menu_pile ),    128, SETUP_WALL,        REGION_PILE  }, // all in one box, behind a foreground wall
    { MENU( menu_clip ),    128, SETUP_CLIPS,       REGION_FULL  }, // every sprite clipped
    { MENU( menu_sprites ),  96, SETUP_NONE,        REGION_EDGES }, // corners, edges, off-screen
    { MENU( menu_pool ),    128, SETUP_UNCLIP,      REGION_FULL  }, // pool sprites come and go
    { MENU( menu_pool ),     96, SETUP_CROWD,       REGION_FULL  }, // more sprites than the registry holds
    { MENU( menu_all ),     128, SETUP_REINIT,      REGION_FULL  }, // jsp_init again, everything mixed
    { MENU( menu_pile ),     96, SETUP_NONE,        REGION_PILE  }, // the crowd in one box
    { MENU( menu_clip ),     64, SETUP_NONE,        REGION_EDGES }, // clip rects at the screen edges
    { MENU( menu_pool ),     64, SETUP_EMPTY_POOL,  REGION_FULL  }, // the pool again, from empty
    { MENU( menu_all ),     128, SETUP_NONE,        REGION_FULL  },
    // sentinel steps: the dirty cells of every step, and nothing else
    { 0, 0,            FP_STEPS, SETUP_FOOTPRINTS,  REGION_FULL,  1 }, // footprints (no menu)
    { MENU( menu_sprites ),  48, SETUP_UNCLIP,      REGION_FULL,  1 }, // few sprites, every kind of operation
    { 0, 0,   2 * BIG_STEPS + 1, SETUP_BIG,         REGION_FULL,  1 }, // the big-sprite sweep again: its footprints
    { 0, 0,        REJECT_STEPS, SETUP_REJECT,      REGION_FULL,  1 }, // rejected sprites (no menu)
    { MENU( menu_all ),      64, SETUP_CROWD,       REGION_FULL,  1 }, // more sprites than the registry holds
    { MENU( menu_clip ),     48, SETUP_CLIPS,       REGION_EDGES, 1 }, // every sprite clipped, at the screen edges
};

static const struct phase *ph;

static void setup_phase( void ) {
    uint8_t i;
    region = ph->region;
    if ( region == REGION_PILE ) {
        x_lo = 88; x_hi = 128; y_lo = 64; y_hi = 104;
        for ( ca = 0; ca < NUM_ACTORS; ca++ ) {     // every sprite goes into the box, unclipped
            csp = a_sp[ ca ];
            if ( csp ) {
                jsp_sprite_set_clip( csp, 0 );
                gen_pos();
                place();
            }
        }
    } else {
        x_lo = 0; x_hi = 255; y_lo = 0; y_hi = 207;
    }
    switch ( ph->setup ) {
        case SETUP_SWEEP:       // no foreground cell but one inside each 4x4 sprite: every
                                // other cell of every sprite is drawn at every alignment
            while ( fg_count )
                op_fg_demote();
            jsp_draw_foreground_tile(  8,  3, TILE( 0 ) );
            jsp_draw_foreground_tile( 14, 25, TILE( 0 ) );
            break;
        case SETUP_SWEEP_EDGES: // the other type (and frame) for every static sprite, and a colour
            for ( ca = 0; ca < NUM_STATIC; ca++ ) {
                csp = a_sp[ ca ];
                a_gfx[ ca ] ^= 3;
                jsp_sprite_set_color( csp, colours[ ca << 1 ], colours[ ( ca << 1 ) + 1 ] );
                if ( a_gfx[ ca ] & GFX_LOAD1 )
                    fold( jsp_move_sprite_load1_frame( csp, gfx[ a_gfx[ ca ] ],
                                                       sweep_x[ 1 ][ ca ], sweep_y[ 1 ][ ca ] ) );
                else
                    fold( jsp_move_sprite_mask2_frame( csp, gfx[ a_gfx[ ca ] ],
                                                       sweep_x[ 1 ][ ca ], sweep_y[ 1 ][ ca ] ) );
            }
            break;
        case SETUP_PAINT:       // foreground cells under four of the sprites, clip rects on four
            jsp_draw_foreground_tile(  2, 31, TILE( 0 ) );
            jsp_draw_foreground_tile( 17, 29, TILE( 1 ) );
            jsp_draw_foreground_tile( 18, 31, TILE( 0 ) );
            jsp_draw_foreground_tile( 21, 16, TILE( 1 ) );
            jsp_draw_foreground_tile( 22,  9, TILE( 0 ) );
            jsp_draw_foreground_tile( 23, 18, TILE( 1 ) );
            jsp_sprite_set_clip( a_sp[ 1 ], clip_rects[ 3 ] );      // width 0: nothing is coloured
            jsp_sprite_set_clip( a_sp[ 2 ], clip_rects[ 5 ] );      // the corner cell and beyond
            jsp_sprite_set_clip( a_sp[ 5 ], &paint_clip_a );
            jsp_sprite_set_clip( a_sp[ 7 ], &paint_clip_b );
            break;
        case SETUP_WALL:        // foreground cells across the box the sprites pile up in
            for ( i = 6; i < 18; i++ )
                jsp_draw_foreground_tile( i, 14, TILE( 0 ) );
            for ( i = 8; i < 22; i++ )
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
        case SETUP_CROWD:       // the whole pool allocated, every sprite on screen and moving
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
        case SETUP_REINIT:      // a new default tile and attribute; sprites stay as they are
            jsp_init( TILE( 1 ), 0x30 );
            fg_count = 0;
            break;
        case SETUP_EMPTY_POOL:
            for ( i = NUM_STATIC; i < NUM_ACTORS; i++ )
                if ( a_sp[ i ] )
                    free_actor( i );
            new_pool( sizeof( struct jsp_sprite_s ) + 3 );      // its second sprite across the boundary
            break;
        case SETUP_BIG:         // room in the pool for the two pairs (the first time it is empty)
            drop_pool();
            break;
        case SETUP_FOOTPRINTS:  // the static sprites unclipped; the pool ones stay as they are
            for ( i = 0; i < NUM_STATIC; i++ )
                jsp_sprite_set_clip( a_sp[ i ], 0 );
            break;
        case SETUP_REJECT:      // an empty registry but for the static sprites, then a full pool:
                                // actors 0..15 fill the registry, 16..19 are rejected; all
                                // unclipped and standing still, each at a place of its own
            drop_pool();
            for ( ca = 0; ca < NUM_ACTORS; ca++ ) {
                if ( ca >= NUM_STATIC )
                    alloc_actor( ca );
                csp = a_sp[ ca ];
                jsp_sprite_set_clip( csp, 0 );
                a_dx[ ca ] = a_dy[ ca ] = 0;
                cx = (uint8_t)( 8 + ( ca % 5 ) * 48 + ca );
                cy = (uint8_t)( 4 + ( ca / 5 ) * 44 );
                move_to();
            }
            break;
    }
}

// The last step: every sprite on a grid, unclipped, and the whole screen redrawn.
static void finale( void ) {
    region = REGION_FULL;
    for ( ca = 0; ca < NUM_ACTORS; ca++ ) {
        csp = a_sp[ ca ];
        if ( !csp )
            continue;
        jsp_sprite_set_clip( csp, 0 );
        cx = (uint8_t)( 8 + ( ca % 5 ) * 48 + ca );
        cy = (uint8_t)( 4 + ( ca / 5 ) * 44 );
        place();
    }
    jsp_invalidate_rect( &full_screen );
}

// the interrupt state of the step that begins; call with the interrupts disabled
static void next_ints( void ) {
    link_delay();
    int_bad = 0;
    ints_on = INTS_ON( step + 1 );
    if ( ints_on )
        intrinsic_ei();
}

static void end_step( void ) {
    chk_ints();                     // after the operations of the step ...
    jsp_redraw();
    chk_ints();                     // ... and after its redraw
    fold( get_ix() != ix_main );    // a call of this step did not give IX back
    fold( int_bad );                // or changed the interrupt state
    intrinsic_di();                 // hash_screen() walks the screen with SP
    hash_screen();
    step++;
#ifdef STRESS_TRAIL
    txt_p = txt;
    txt_str( "T " );
    txt_dec( step );
    *txt_p++ = ' ';
    txt_hex( hash_s );
    txt_hex( hash_h );
    txt_out();
#endif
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

    intrinsic_di();     // the ROM IM 1 ISR needs IY = 0x5C3A, JSP changes IY (doc/ENGINE.md):
    im2_init();         // ours takes its place
    ix_main = get_ix();

    // the tape loader leaves text on the screen: start from a known display file,
    // and from a known guard zone after it
    for ( p = (uint8_t *)0x4000; p != (uint8_t *)0x5800; p++ )
        *p = 0x00;
    for ( ; p != (uint8_t *)0x5B00; p++ )
        *p = 0x38;
    for ( ; p != (uint8_t *)0x5C00; p++ )
        *p = GUARD_VALUE;

    rnd_state = RND_SEED;
    hash_h = 0x1D0F;
    hash_s = 0x5A17;
    for ( p = (uint8_t *)ARENA_START; p != (uint8_t *)ARENA_END; p++ )
        *p = rnd8();
    arena_p = (uint8_t *)ARENA_START;
    gaps = 0;
    gen_clips();        // the pieces that skip most first: what follows fills the gaps
    gen_gfx();
    gen_tiles();

    next_ints();        // from here on, the interrupt state of step 1
    jsp_init( 0, 0x38 );
    for ( i = 0; i < NUM_TILES; i++ )
        jsp_tile_register( TILE_IDX + i, TILE( i ) );
    new_pool( 4 * sizeof( struct jsp_sprite_s ) + 6 );      // its fifth sprite across the boundary
    for ( i = 0; i < NUM_STATIC; i++ ) {
        a_sp[ i ]  = static_sprites[ i ];
        a_gfx[ i ] = static_gfx[ i ];
        jsp_init_sprite( a_sp[ i ] );
        a_sp[ i ]->pixels = gfx[ a_gfx[ i ] ];
    }

    // every cell one of 8 attributes and its own character; one cell in four, a
    // tile that lies across the page boundary instead
    for ( r_row = 0; r_row < 24; r_row++ )
        for ( r_col = 0; r_col < 32; r_col++ ) {
            if ( ( r_row + ( r_col << 1 ) ) & 3 )
                tile = 33 + ( ( r_row * 7 + r_col * 3 ) & 63 );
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
            } else if ( k == 1 ) {      // one dirty cell
                rnd_rect( 0 );
                wrect.height = wrect.width = 1;
                jsp_invalidate_rect( &wrect );
            } else if ( k ) {           // k == 0: nothing at all (but the phase setup)
                move_actors();
                for ( ops = 1 + ( rnd8() & 3 ); ops; ops-- )
                    do_op( ph->menu[ rnd_n( ph->menu_len ) ] );
                if ( k == 2 )           // the whole screen, whatever is on it
                    jsp_invalidate_rect( &full_screen );
            }
            end_step();
        }
    }
    finale();
    end_step();
    intrinsic_di();                     // off for good

    txt_p = txt;
#ifndef STRESS_NO_INTS
    if ( !isr_count ) {                 // IM 2 never fired: the run proved less than it says, no END
        txt_str( "NO INTERRUPTS" );
        txt_out();
        for ( ;; ) ;
    }
#endif
    txt_str( "INTS " );                 // for the record: not part of the trail
    txt_dec( isr_count );
    txt_out();

    txt_p = txt;
    txt_str( "STRESS steps=" );
    txt_dec( step );
    txt_str( " hash=" );
    txt_hex( hash_s );
    txt_hex( hash_h );
    txt_out();                          // txt[] is left NUL-terminated
    jsp_clear_rect( &final_rect, 0x38, ' ', JSP_RFLAG_TILE | JSP_RFLAG_COLOUR );
    jsp_print_set_pos( &pctx, 23, 0 );
    pctx.clip = &final_rect;
    pctx.attr = 0x38;
    jsp_print_string( &pctx, txt );
    jsp_redraw();

    txt_p = txt;
    txt_str( "END" );
    txt_out();
    stress_done();
    for ( ;; ) ;
}
