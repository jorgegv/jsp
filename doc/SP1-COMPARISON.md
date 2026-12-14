# JSP COMPARISON WITH SP1

## Introduction

The main driver for developing JSP was that SP1's memory usage is so high that I felt it hindered the development of certain games, specially when developing for the 48K Spectrum, where memory is more restricted than its younger but more powerful brothers, the 128K ones.

I really liked the algorithms in SP1, and specifically how it handles the background layer and the sprite layer in an integrated form. But using SP1 with masked sprites, a full featured background, and also allowing the sprites to move at 1-pixel accuracy without preshifting  them, forces us to dedicate almost 12K of the scarce Spectrum's memory to SP1's internal data structures.

So I wanted to design a new sprite library which used SP1-like algorithms, or even reuse some of SP1's highly optimized routines (with slight modifications), to achieve the most used SP1 capabilities, but with a much lighter memory footprint.

So to get a real sense of the magnitudes we are talking about, here is the standard SP1 memory map for a game using SP1 for sprites and background, and pregenerated rotation tables for speedy sprite drawing at any pixel position:

| Range     | Contents                                               |
|-----------|--------------------------------------------------------|
| F200-FFFF | horizontal rotation tables (3584 bytes)                |
| F000-F1FF | tile array (512 bytes)                                 |
| D200-EFFF | update array for full size screen 32x24 (7680 bytes)   |
| D1FF-D1FF | attribute buffer (1 byte)                              |
| D1F7-D1Fe | pixel buffer (8 bytes)                                 |
| D1ED-D1F6 | update list head (10 bytes)                            |
| D1D4-D1EC | FREE (25 bytes)                                        |
| D1D1-D1D3 | JP to IM2 service routine (3 bytes)                    |
| D101-D1D0 | FREE (208 bytes) - Can be used as stack, set SP=0xD1D1 |
| D000-D100 | IM2 vector table (257 bytes, all of them value 0xD1)   |
| 5D00-CFFF | Available for main program (29440 bytes)               |
| 5B00-5CFF | BASIC loader (512 bytes)                               |

(In the reference SP1 memory map the stack is 512 bytes long and is located at 0xCE00-0xCFFF, but I have found that the spare 208 bytes at 0xD101 are usually more than enough, so I set the stack there and enjoy 512 additional bytes)

With that memory map, we see that SP1 data structures take up 11795 bytes (3584+512+7680+1+8+10), contiguous at D1ED-FFFF (the 25 free bytes at D1D4-D1EC lie below them, and are not counted), which is approximately 28% of the 42240 bytes of RAM above the screen (5B00-FFFF).

The goal of JSP is to do away with some of the more memory intensive data structures and make that room available for the main program. The memory map will need to be a bit reorganized, but this is expected.

## Required Functionalities

The following SP1 functionalities are the subset that I deemed essential to be replicated by JSP to serve as a practical alternative. These are all the SP1 functionalities used in my RAGE1 engine (plus some more), so I take it as a good indicator that full-featured games can be developed just with this subset:

- Arbitrary sprite size
- Sprite positioning at 1px granularity
- Background preservation when moving sprites
- Sprites have colors that move with it
- Background has attributes that are preserved
- Sprite priorities which determine which one is visible over another
- Sprites that move behind some background tiles
- Allow MASKED sprites (for optimal visual effect, sprites move over the background preserving it)
- Allow LOAD sprites (for maximum speed, background is not preserved)

The following additional functionalities (not supported by SP1) are nice-to-have:

- Static definition of sprites at compile time (do away with `malloc`, `free` and the heap, and have everything statically allocated)
- Foreground tiles: individual background tiles can be marked as foreground, causing all sprites to pass behind them (implemented via FTT)

The following special functions are explicitly _not_ supported:

- Shuffling of destination screen address for any tile (see SP1 exampLe `ex5e.c` for an explanation of this)
- Complex sprite priorities (in JSP you must handle the priorities instead, and draw the sprites in the order you need)
- Per-sprite Z-ordering against individual background tiles (in JSP foreground tiles apply globally to all sprites via the FTT mechanism)

## JSP Memory Map

The detailed design of JSP sprite and background management is detailed in the [ENGINE.md](ENGINE.md) document. The biggest SP1 data structures are the ones at the top of memory (rotation tables, tile array and update array), so they are the target to be reduced/eliminated in JSP.

If we want to allow 1-pixel positioning and we want to do it quickly, we need to either use preshifted sprites, or have some pregenerated rotation tables that allow to do the shifting in realtime. Since we do not want to impose the huge memory penalty of using preshifted sprites, we will use the rotation tables method, and so we cannot do away with them.

The next structure (the Tile Array) is not needed at a fixed address: JSP places background tiles by the address of their data. For SP1-style 1-byte tile IDs (`jsp_tile_register()`, `jsp_tile_put()`, `jsp_clear_rect()` and the text printing use them) JSP keeps a 256-entry pointer table, `jsp_tile_table` (512 bytes), as an ordinary variable of the program.

Finally, the biggest structure (the Update Array) has been replaced with some more compact structures: the BTT (Background Tile Table) and DTT (Dirty Tiles Table); see [ENGINE.md](ENGINE.md) for the details.

So according to the current design, the JSP memory map for a 48K program is the following one:

| Range     | Contents                                          |
|-----------|---------------------------------------------------|
| F200-FFFF | Rotation tables (3.5 kB, 256-aligned)             |
| EC00-F1FF | Background Tiles Table, BTT (1.5 kB, 256-aligned) |
| EBA0-EBFF | Dirty Tiles Table, DTT (96 bytes)                 |
| EB40-EB9F | Foreground Tiles Table, FTT (96 bytes)            |
| E840-EB3F | Background Attribute Table, BAT (768 bytes)       |
| 5D00-E83F | Available for main program                        |
| 5B00-5CFF | BASIC loader (512 bytes)                          |

The five JSP tables are packed into a single contiguous block at the top
of RAM (E840-FFFF), with the main program area and free RAM contiguous
below it. Building with `-DJSPDATA_SLOT2` moves the same block to
A840-BFFF, leaving C000-FFFF free of JSP data.

With this memory map JSP's fixed tables take 6080 bytes against SP1's
11795: there are no per-sprite drawing buffers and no update array, and
JSP's fixed data is a bit over half of SP1's (5715 bytes less).

## Memory, measured

The same two benchmark programs give the whole memory each library needs
for the same job (ZX, final library, 2026-12-14):

|                                              |      JSP |      SP1 |
|----------------------------------------------|---------:|---------:|
| Program image (code + data + bss)            |  9,957 B |  7,530 B |
| of which the heap for SP1's sprite structures |          |  3,000 B |
| Fixed tables                                 |  6,080 B | 11,795 B |
| Total                                        | 16,037 B | 19,325 B |

- The SP1 program reserves a 3,000-byte heap for SP1's sprite structures
  (`CLIB_MALLOC_HEAP_SIZE`), which the z88dk new C library places in the
  program's bss, so it is part of SP1's image. The five sprites need
  about 1,480 bytes of it: each is one `struct sp1_ss` (20 bytes) and
  nine `struct sp1_cs` (24 bytes; 3 columns x 3 rows of cells for a
  16x16 sprite), 5 x (20 + 9 x 24) = 1,180 bytes, plus the allocator's
  6-byte header on each of the 50 blocks (300 bytes) and a few bytes of
  heap bookkeeping. JSP's sprites are 13-byte descriptors, in the JSP
  image.
- JSP's image has every JSP module linked, whether the benchmark uses it
  or not; SP1's has only the routines the benchmark calls.
- JSP's image includes its 512-byte tile table (`jsp_tile_table`), the
  counterpart of SP1's tile array, which is in SP1's fixed tables.

So the fixed tables are where JSP saves memory (5,715 bytes); JSP's
program image is bigger than SP1's, and on this program the total saving
is 3,288 bytes, measured. With SP1's heap sized to fit its five sprites
(about 1,500 bytes instead of 3,000) SP1's total would be about 17,800
bytes, and the saving about 1.8 KB.

## Speed

Speed is measured on the ZX with two programs that run the same kind of workload,
one on each library: `tests/zx/test_redraw_bench.c` (JSP) and
`tests/zx/bench_sp1.c` (SP1). Each iteration moves five 16x16 sprites and
redraws the screen, 1000 times; the mixed workload has 2 masked and 3
opaque sprites, the all-MASK2 one 5 masked sprites. The profile builds
(`make zx-bench-profile`, `make zx-bench-sp1-profile`, `MASK2=1` for the
all-MASK2 workload) run only that loop with interrupts disabled, and the
emulator's cycle counter gives the exact T-states of every iteration. How
it is measured, and how JSP got there, is in
[SPEED-OPTIMIZATION.md](SPEED-OPTIMIZATION.md).

| Benchmark                                 |    JSP |     SP1 | JSP speed vs SP1 |
|-------------------------------------------|-------:|--------:|-----------------:|
| Mixed workload, T-states per iteration    | 78,730 | 109,317 |             139% |
| Mixed workload, worst iteration           | 92,965 | 138,401 |             149% |
| All-MASK2 workload, T-states per iteration | 91,847 | 119,929 |             131% |
| Background redraw of the whole screen, frames for 200 | 748 | 1,314 |    176% |

"JSP speed vs SP1" is SP1's time over JSP's: above 100%, JSP is faster.
JSP's figures are those of the final ZX library (2026-12-14); SP1's were
measured with the same method (SP1 has not changed).

What the comparison does and does not include:

- The same kind of work, not the same frames: five 16x16 sprites of the
  same types, bouncing around the screen at 1 to 3 pixels per iteration
  on each axis, but from each program's own starting positions and with
  its own bounce code, so the sprites do not follow the same paths. The
  showcase demos below do run identical movement on both libraries.
- SP1's benchmark draws its opaque sprites with SP1's `LOAD2` type, whose
  graphic carries a mask that is not used; JSP's with `LOAD1`. The
  showcase demos use `LOAD1` on both.
- The time of a move is included. That is where the two libraries differ
  most: SP1 relinks the sprite into its per-cell update structures when
  it moves, JSP only updates the descriptor and marks cells dirty, and
  does the rest in `jsp_redraw()`.
- Each benchmark keeps its stack in uncontended RAM (JSP at `0xE600`, SP1
  at `0xD000`).

### Showcase demos

The showcase demos (`demos/zx/demo_sprites.c`) put on screen the most
16x16 sprites that a library moves, all of them on every update, without
ever missing a frame; the same source builds on SP1 with the same
graphics and movement (`make zx-demos-max`, `make zx-demos-max-sp1`):

| Demo            | JSP | SP1 |
|-----------------|----:|----:|
| MASK2 at 50 fps |   3 |   2 |
| MASK2 at 25 fps |   7 |   5 |
| LOAD1 at 50 fps |   4 |   3 |
| LOAD1 at 25 fps |   9 |   6 |

How the counts are defined and measured is in
[SPEED-OPTIMIZATION.md](SPEED-OPTIMIZATION.md#showcase-demos).

The CPC version of JSP is not compared with SP1 (SP1 does not run on the
CPC).

