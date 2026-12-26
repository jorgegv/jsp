# JSP CPC SPEED OPTIMIZATION

Working log of the port of the ZX speed campaign
([SPEED-OPTIMIZATION.md](SPEED-OPTIMIZATION.md)) to the Amstrad CPC target,
`lib/cpc/` (issue #27).  Read the ZX document first: the techniques keep
their IDs (T1-T17) here, and this page only says what is different on the
CPC.

- Goal: the ZX techniques that pay off on the CPC, in every CPC
  configuration (9 mode tokens x 2 cell models = 18 builds).
- Hard constraint: the optimized library renders exactly what the current one
  renders, frame for frame, byte for byte, in every configuration, and leaves
  the same set of cells dirty (see [Correctness](#correctness)).
- The public API (`include/jsp.h`) does not change (two exceptions, in
  C4: X1, the internal `jsp_bat` declaration becomes ZX-only, so the ZX
  header is unchanged after preprocessing; and the stale CPC-only
  declarations are removed or corrected, user decision 2026-12-14), and the ZX target is not touched (every
  ZX binary byte-identical).
- Speed first: a technique with a clear speed gain is kept whatever its
  byte cost, as long as total memory (program image + fixed tables) stays
  well below SP1's.

## STATUS

| Stage | What                                                                                      | State                                                                          |
|-------|-------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------|
| C0    | Measurement tooling, correctness anchors, baseline, analysis, plan                        | done                                                                           |
| C1    | Dirty-table walk and background cells (T1-T5)                                             | done, reviewed, merged                                                         |
| C2    | Covered-cell path: row lists, folded clip, frame entry, register kernels (T6-T9, T14, X3) | done, reviewed, merged                                                         |
| C3    | Deferred operations (T12, T13, T13b, X6)                                                  | done, reviewed, merged                                                         |
| C4    | Direct-to-screen kernels (T10), BAT dropped (X1), memory recovery (T15)                   | done, reviewed, merged                                                         |
| C5    | Multi-sprite cells, Model B blit, MONO expansion (T11, X4, X5)                            | done, reviewed, merged                                                         |
| C6    | Sprite-major pass (T16) and small tunings (T17, X2), decided on measurements              | done, reviewed, merged (T16 not done, on measurements)                         |
| end   | Full `cpc-stress-layouts` on all 18 configurations; NOPs against cap32's wall clock       | done ([End of the campaign](#end-of-the-campaign-full-layouts-and-wall-clock)) |

## HOW SPEED IS MEASURED

Everything runs headless under `z88dk-ticks`, which needs no emulator and no
display and is exact for a Z80 without wait states.

**The benchmark**, `tests/cpc/bench_cpc.c`, is the ZX benchmark's workload
on the CPC library: five 16x16-pixel sprites bouncing (2 MASK2 + 3 LOAD1, or
all five MASK2 with `MASK2=1`), the ZX start positions and steps scaled to
the screen width of the mode.  It is linked with `tests/cpc/ticks_crt0.asm`
(a startup that needs no firmware, code at `0x1200`, stack at `0xA000` as
in the CPC tests since stage C4; `0x9800` before) and has three phases, delimited by marker functions:

| Phase | Work                                       | Figure                       |
|-------|--------------------------------------------|------------------------------|
| A0    | 20 x mark the whole screen dirty           | calibration                  |
| A     | 20 x (mark the whole screen dirty, redraw) | full redraw: `(A - A0) / 20` |
| B     | 1000 x (move the 5 sprites, redraw)        | T-states per iteration       |

`z88dk-ticks -start <marker> -end <marker>` gives the exact T-states of each
phase.  A second run of phase B under the `z88dk-ticks` debugger with
`hotspot on` gives the T-states spent at every instruction address, which
`tools/cpc-profile-report.py` folds into per-module, per-routine and
per-label tables with the `.map` file (the ZX `zx-profile-report.pl`
counterpart).  The hotspot file leaves out the highest address executed
(the end marker), about 50 T per iteration; the report prints that
difference.

    make cpc-bench-profile MODE=2 JSP_CELL_MODEL=pixel    # one config, mixed
    make cpc-bench-profile MODE=0 MASK2=1                 # all MASK2
    make cpc-bench-profile MODE=1 PROF_OPTS=-l            # add the per-label table
    make cpc-bench-all                                    # every config, both workloads, summary lines

**CPC time.**  On the CPC the Gate Array stretches every instruction to a
whole number of 4-T slots ("NOPs", 1 us each), so a saving that does not
cross a 4-T boundary is worth nothing there (`jp` and `jr` are both 3 NOPs;
`ld a,(ix+d)` is 5; `ld hl,(nn)` is 5, `ld de,(nn)` and `ld ix,(nn)` 6).
The reports give a NOP figure next to T, computed per instruction from its
opcode bytes with caprice32's own timing tables (`src/z80.cpp`: `cc_op`,
`cc_cb`, `cc_ed`, `cc_xy`, `cc_xycb`, `cc_ex` and the wait-state extras of
`OUT`, copied into `tools/cpc-profile-report.py` in NOPs); for a
conditional instruction the times it was taken are recovered from its
T-states.  So the NOP figure is the time cap32 gives the same code (not yet
checked against a real CPC).  Techniques are judged on T and on NOPs; the
results log carries both.

There is no worst-iteration figure (the ZX had one from the emulator's
frame counter); wall-clock timing on the emulator stays available with
`make cpc-perf-matrix` (cap32).

## BASELINE

Commit `467b30b` (the library CPC builds and tests have used so far), tools
of this stage, 2026-12-13 (NOPs from the caprice32 model, 2026-12-14; the
T figures are unchanged).  T-states and NOPs per phase-B iteration;
"full redraw" is T per whole-screen redraw (phase A); "image" is the
benchmark program (code + data + bss, `__tail - __head`); "tables" the
fixed tables of that configuration (below).

| Config          | B mixed, T | B mixed, NOPs | B all-MASK2, T | B all-MASK2, NOPs | Full redraw, T |   Image |   Tables |
|-----------------|-----------:|--------------:|---------------:|------------------:|---------------:|--------:|---------:|
| `2` pixel       |    223,930 |        65,193 |        235,951 |            68,519 |      1,449,552 | 6,685 B | 10,084 B |
| `1` pixel       |    282,266 |        81,840 |        306,099 |            88,289 |      1,209,927 | 7,182 B |  4,786 B |
| `1_mono` pixel  |    433,301 |       125,575 |        476,629 |           137,561 |      2,224,927 | 7,027 B |  4,786 B |
| `0` pixel       |    424,305 |       122,943 |        464,356 |           133,828 |      1,052,270 | 7,663 B |  2,162 B |
| `2_fast` pixel  |    194,627 |        56,749 |        202,624 |            58,943 |      1,449,552 | 5,998 B |  6,500 B |
| `0_fast` pixel  |    348,748 |       102,046 |        380,235 |           110,678 |      1,052,270 | 6,991 B |  1,650 B |
| `1_fast` pixel  |    236,876 |        69,194 |        252,703 |            73,534 |      1,209,927 | 6,392 B |  3,250 B |
| `1_imask` pixel |    278,618 |        80,746 |        295,181 |            85,085 |      1,209,927 | 7,234 B |  5,042 B |
| `0_imask` pixel |    414,401 |       120,081 |        447,361 |           128,740 |      1,052,270 | 7,408 B |  2,418 B |
| `2` byte        |    207,379 |        60,317 |        219,387 |            63,643 |      1,449,552 | 6,600 B | 10,084 B |
| `1` byte        |    301,139 |        87,539 |        323,048 |            93,617 |      1,449,552 | 7,031 B |  8,036 B |
| `1_mono` byte   |    451,661 |       131,274 |        493,397 |           142,994 |      2,486,552 | 6,890 B |  8,036 B |
| `0` byte        |    489,621 |       142,272 |        527,623 |           152,783 |      1,449,552 | 7,397 B |  7,012 B |
| `2_fast` byte   |    181,892 |        52,986 |        189,889 |            55,180 |      1,449,552 | 5,918 B |  6,500 B |
| `0_fast` byte   |    422,418 |       123,200 |        453,905 |           131,833 |      1,449,552 | 6,750 B |  6,500 B |
| `1_fast` byte   |    261,859 |        76,338 |        277,687 |            80,678 |      1,449,552 | 6,266 B |  6,500 B |
| `1_imask` byte  |    297,653 |        86,500 |        312,610 |            90,573 |      1,449,552 | 7,088 B |  8,292 B |
| `0_imask` byte  |    479,927 |       139,480 |        511,042 |           147,833 |      1,449,552 | 7,147 B |  7,268 B |

All configurations draw the same five sprites, but a sprite covers 2-3
cell columns in Mode 2 pixel, 4-5 Mode-1 cells in byte model Mode 1, 8-9
in byte model Mode 0, and every pixel-model cell is 1, 2 or 4 bytes wide
(M2, M1, M0).  In Mode 2 the two cell models have the same geometry, but
the pixel model runs its byte-column loop (`cb_kloop`) for a 1-byte cell
(13,000 T more) and finds DTT rows by repeated addition (3,500 T).

### Where the time goes

Mixed workload, T-states per iteration, by module (`deferred ops` is
`jsp_sprite_defer` + `jsp_rowcolindex`; `kernels` all the `jsp_draw_*`
pixel kernels):

| Config          |    B, T | covered cells |   redraw walk |         blit | deferred ops | redraw_begin |      kernels |    bench C |
|-----------------|--------:|--------------:|--------------:|-------------:|-------------:|-------------:|-------------:|-----------:|
| `2` pixel       | 223,930 |  77,897 (35%) |  65,400 (29%) |  19,889 (9%) | 21,732 (10%) |   6,928 (3%) | 25,014 (11%) | 6,649 (3%) |
| `1` pixel       | 282,266 | 105,376 (37%) |  48,010 (17%) | 42,900 (15%) |  21,718 (8%) |   6,848 (2%) | 50,345 (18%) | 6,649 (2%) |
| `1_mono` pixel  | 433,301 | 248,014 (57%) |  48,010 (11%) | 42,900 (10%) |  21,758 (5%) |   6,868 (2%) | 58,682 (14%) | 6,649 (2%) |
| `0` pixel       | 424,305 | 163,556 (39%) |  47,680 (11%) | 82,672 (19%) |  21,780 (5%) |   6,767 (2%) | 94,781 (22%) | 6,648 (2%) |
| `2_fast` pixel  | 194,627 |  63,176 (32%) |  65,400 (34%) | 19,889 (10%) | 21,732 (11%) |   6,924 (4%) |  10,436 (5%) | 6,649 (3%) |
| `0_fast` pixel  | 348,748 | 141,038 (40%) |  47,680 (14%) | 82,672 (24%) |  21,780 (6%) |   6,764 (2%) | 41,746 (12%) | 6,648 (2%) |
| `1_fast` pixel  | 236,876 |  89,461 (38%) |  48,010 (20%) | 42,900 (18%) |  21,718 (9%) |   6,844 (3%) |  20,873 (9%) | 6,649 (3%) |
| `1_imask` pixel | 278,618 | 105,376 (38%) |  48,010 (17%) | 42,900 (15%) |  21,718 (8%) |   6,380 (2%) | 47,165 (17%) | 6,649 (2%) |
| `0_imask` pixel | 414,401 | 163,556 (39%) |  47,680 (12%) | 82,672 (20%) |  21,780 (5%) |   6,300 (2%) | 85,344 (21%) | 6,648 (2%) |
| `2` byte        | 207,379 |  64,899 (31%) |  65,400 (32%) | 19,889 (10%) |  18,179 (9%) |   6,928 (3%) | 25,014 (12%) | 6,649 (3%) |
| `1` byte        | 301,139 | 107,065 (36%) |  80,214 (27%) | 33,310 (11%) |  20,913 (7%) |   6,848 (2%) | 45,720 (15%) | 6,649 (2%) |
| `1_mono` byte   | 451,661 | 249,028 (55%) |  80,214 (18%) |  33,310 (7%) |  20,953 (5%) |   6,868 (2%) | 54,220 (12%) | 6,649 (1%) |
| `0` byte        | 489,621 | 194,308 (40%) | 108,639 (22%) | 59,334 (12%) |  26,491 (5%) |   6,767 (1%) | 87,015 (18%) | 6,648 (1%) |
| `2_fast` byte   | 181,892 |  53,994 (30%) |  65,400 (36%) | 19,889 (11%) | 18,179 (10%) |   6,924 (4%) |  10,436 (6%) | 6,649 (4%) |
| `0_fast` byte   | 422,418 | 172,377 (41%) | 108,639 (26%) | 59,334 (14%) |  26,491 (6%) |   6,764 (2%) | 41,746 (10%) | 6,648 (2%) |
| `1_fast` byte   | 261,859 |  92,637 (35%) |  80,214 (31%) | 33,310 (13%) |  20,913 (8%) |   6,844 (3%) |  20,873 (8%) | 6,649 (3%) |
| `1_imask` byte  | 297,653 | 107,065 (36%) |  80,214 (27%) | 33,310 (11%) |  20,913 (7%) |   6,380 (2%) | 42,702 (14%) | 6,649 (2%) |
| `0_imask` byte  | 479,927 | 194,308 (40%) | 108,639 (23%) | 59,334 (12%) |  26,491 (6%) |   6,300 (1%) | 77,788 (16%) | 6,648 (1%) |

A typical iteration redraws about 49 dirty cells in Mode 2 and in the
pixel model (M2: 49.7, of which 11.0 are trails no sprite covers; M1 pixel
49.1 / 10.0; M0 pixel 47.7 / 8.7), and more in the byte model, where a
16-pixel sprite spans 5 or 9 cells per row (M1 byte 83.3 / 18.3, M0 byte
148.3 / 31.6).
What stands out against the ZX baseline:

- **Every dirty cell takes the covered path** when any sprite is active.
  The CPC walk has no coverage test of its own: `rd_dirty` sends each
  non-foreground dirty cell to `jsp_redraw_covered_cell`, which checks the
  row's sprite list (rebuilt when the row changes), tests every sprite of
  the list against the cell's column, finds none for a trail cell and, at
  `cc_draw` with `cc_covered` still 0, blits the BTT tile straight to the
  screen: no scratch seed, no scratch.  (MONO expands the 1bpp tile into
  `cc_scratch` first, as its background path does.)  A trail cell costs
  about 1,500 T this way in Mode 2 pixel (see T6).  The background-cell
  path (`rd_bg_cell`) is only used for foreground cells and when no sprite
  is active (phase A).
- **The walk** (`jsp_redraw`: 65,400 T in Mode 2; 80,200 and 108,600 T in
  byte model M1 and M0; 48,000 T in the pixel-model M1/M0 grids) is three
  things: the 250 (125, 75) DTT bytes visited one by one with their state
  in memory, 113 T per clean byte (`rd_group` 66 T + `rd_group_next` 47 T;
  about 220 T in the row-padded Mode 0 pixel grid, which also tracks its
  cell base in memory), so about 26,100 T for the 231 clean bytes of a
  Mode-2 iteration (18.9 of the 250 are dirty); the `LDIR` that clears the
  DTT at the end (5,224 T for its 249 bytes, 5,268 T with the set-up); and
  per dirty cell the spills plus the lazy row/column catch-up
  (`rd_rowcatch` / `rd_rowfound`, about 16,000 T per iteration in Mode 2).
- **The covered cell** costs about 1,570 T of set-up in Mode 2 (77,900 T
  for 49.7 cells) before the kernels: row sweep, column test, per-cell clip
  test, graph pointer by repeated addition (`pdc * rowstride`, `i * cs`),
  `__smallc` argument pushes and the rotation table through
  `jsp_current_rottbl_msb`.  In the pixel model the cell is 2 or 4 byte
  columns wide and `cb_kloop` repeats the column test, the graph pointer
  and the call per byte column, with its state in memory: 105,000 T in M1
  and 164,000 T in M0.
- **The blit** (`jsp_draw_screen_tile_saddr`) moves 8, 16 or 32 bytes per
  cell with a looped 8-line copy per byte column: 400 T per Mode-2 cell but
  1,730 T per Mode-0 pixel-model cell (82,700 T per iteration, 19%).  The
  next pixel line is `+0x800`, three instructions (`ld a,d` / `add a,8` /
  `ld d,a`) where the ZX has one `inc h`.
- **MONO** (`1_mono`, 1bpp sprites and tiles on a Mode-1 screen) spends
  248,000 T in the covered path against 105,000 T for Mode 1: every covered
  byte column expands two 1bpp source columns (this one and its left
  neighbour) into scratch Mode-1 cells, and every cell's background tile is
  expanded again (`mono_tile_expand`, 44,900 T) before any sprite is drawn.
- **Deferred operations** are 18,200-26,500 T in every configuration (10
  footprints, 3,600-5,300 T per move): `mark_rect_core` marks cell by cell, the
  pixel model computes the DTT row with `jsp_rowcolindex_dtt`'s repeated
  addition (up to 24 iterations), and every move calls the C
  `jsp_register_sprite`.
- **The kernels** are a fifth of the time or less (5% in the FAST Mode 2
  builds, 22-29% in Mode 0 pixel).  As on the ZX, most of the time is
  dispatch and bookkeeping.

### Memory at baseline

The fixed tables live at fixed addresses in `0x9800-0xBFFF` (10,240 bytes
reserved in every configuration, `lib/jsp_data.c`); what each configuration
uses of it:

| Config                                | Rotation (+ IMASK LUT) |                   BTT |       DTT + FTT |                 BAT |            Total used |
|---------------------------------------|-----------------------:|----------------------:|----------------:|--------------------:|----------------------:|
| `2`, byte or pixel                    |                  3,584 |                 4,000 |             500 |               2,000 |                10,084 |
| `1`, `1_mono`, byte                   |                  1,536 |                 4,000 |             500 |               2,000 |                 8,036 |
| `1`, `1_mono`, pixel                  |                  1,536 |                 2,000 |             250 |               1,000 |                 4,786 |
| `1_imask`, byte / pixel               |                  1,792 |         4,000 / 2,000 |       500 / 250 |       2,000 / 1,000 |         8,292 / 5,042 |
| `0`, byte                             |                    512 |                 4,000 |             500 |               2,000 |                 7,012 |
| `0`, pixel                            |                    512 |                 1,000 |             150 |                 500 |                 2,162 |
| `0_imask`, byte / pixel               |                    768 |         4,000 / 1,000 |       500 / 150 |         2,000 / 500 |         7,268 / 2,418 |
| `*_fast`, byte (all three modes)      |                      0 |                 4,000 |             500 |               2,000 |                 6,500 |
| `2_fast` / `1_fast` / `0_fast`, pixel |                      0 | 4,000 / 2,000 / 1,000 | 500 / 250 / 150 | 2,000 / 1,000 / 500 | 6,500 / 3,250 / 1,650 |

The BAT is allocated but unused on the CPC (there are no attributes; the
library still writes it from `jsp_init.c` and `jsp_tiles.c`): 2,000, 1,000
or 500 bytes, at `0x9800` in every configuration (the CPC addresses of
`lib/jsp_data.c` are the same for all of them).  That is above the stack,
which starts at `0x9800` (`REGISTER_SP`) and grows down into the free RAM
of the program area, so dropping the array alone frees nothing; X1 says
what makes the 2 KB usable.

## CORRECTNESS

Three anchors, all under `z88dk-ticks`, so they run anywhere and need no
display.  Every stage is accepted only with all of them, plus `make
cpc-tests` (cap32 screenshots, run with `CAP32_DISPLAY` set to a free
display).

**1. The differential oracle** (`tools/cpc-oracle/`, `make cpc-oracle`).
The library of git revision `OLD` (default `467b30b`, the baseline; its
`lib/cpc` is exported with `git archive`) and the working tree's `lib/cpc`
are each assembled with a small harness (`harness.asm`: entry points that
load SP, IX (`0x1234`) and AF' (`0x5AA5`) with known values and every other
register (A, F, BC, DE, HL where it is not an argument, IY, BC', DE', HL')
with random bytes drawn per scenario and per chain round, the same in OLD
and NEW; an IM 1 interrupt routine; a C `jsp_register_sprite` stand-in) for
one configuration, and run the same call from the same random 64K image
(`gen.py`: registry, sprite structs with clip rects, graphics, BTT, DTT,
FTT, the type pointers, rotation and IMASK tables).  The C arrays the
library shares with C (`jsp_sprite_registry`, `jsp_frame_sprites`,
`jsp_cc_row_active`) each cross a page boundary, and every configuration is
built in harness layouts derived from the map of a first build of NEW
(`oracle.layouts()`): each moves the library's own code and data by a pad
that puts one of its data objects (`cc_scratch`, the `mono_*` buffers,
`rb_regptr`, `mr_rowptr`, every `rd_` / `cc_` / `defer_` word) across a
page boundary, one layout per byte offset inside every object; there are
16 at least, and round them the `jsp_frame_sprites` boundary falls after 1
.. 16 bytes (every field of its first entry, then between two entries) and
the registry's and `jsp_cc_row_active`'s after 1 .. 16 bytes too (20 to 58
layouts per configuration).  The scenarios of a configuration go round the
layouts one each in turn, across the whole plan.  Afterwards (`diff.py`)
the screen, the DTT, the return value, the registry and the sprite structs
must be the same; IX, SP and AF' must be what the harness loaded (AF'
only in runs without interrupts, whose routine changes it); and nothing else in the 64K may have changed (the image starts
from fixed pseudo-random bytes, so a stray write of any value shows).  It
runs single redraws of 17 kinds of scenario
(default, all dirty, sparse, no sprites, full registry, every sprite
clipped, foreground tiles, piled sprites, aligned, screen edges, tall,
wide, one column, same row, other type pointers, degenerate clips, huge
sprites), chains of four redraws with the same random changes made to both
images in between (including "quiet" rounds that only dirty the lowest
sprite row, for state kept from one redraw to the next), every deferred
operation (move, draw, park, mark_rect; registered or not, initialized or
not, full registry, moves across the edges of the sprite's clip rect and
across exactly one edge of it, on a clean DTT half the time), the same
deferred operations with interrupts on in NEW every 260-1,200 T, and
redraws with interrupts on in NEW every 300-20,000 T (an ISR that uses AF'
and pushes below SP).  About a third of the clip rects have their edges at
the sprite footprint's edges or one cell off.  All of it for each of the 18
configurations and for registry sizes 16, 1 and 20.  The oracle covers
the assembly of `lib/cpc`; the C modules it calls (`jsp_register_sprite`)
are stood in for by the harness, and the C side (tiles, pool, init) is
covered by the stress scenario.  `make cpc-oracle` on the baseline (OLD
and NEW the same library): `ORACLE: PASS (81000 scenarios, 0 mismatches,
827 s)`, deepest stack use 30 bytes (619 s with the four fixed layouts it
had before the map-driven ones).

**2. Planted bugs** (`make cpc-oracle-mutants`,
`tools/cpc-oracle/mutants.py`).  119 single-point bugs (86 written with the
oracle, 20 of the 21 the stage C0 review planted, its 21st being
equivalent, and the 13 of the fix's verifier), each applied to a copy of
`lib/cpc` and run against the pristine one in the configurations its code reaches: the DTT walk, the row
tracking, the Mode-0 row padding, the background blit, the row sweep, the
column and clip tests, the graph pointer, kernel dispatch, Model B's
byte-column loop, every frame-entry field, the clip folding, the row-active
cache, every clamp and mask of the dirty marking, the register call and
return value, the screen blit, every kernel family (MASK2, LOAD1, IMASK,
NR / LB / RB), the MONO expansion, and IX / AF' / below-SP hazards.  All
119 are caught (`MUTANTS: PASS (119/119 caught, 0 survived, 0 errors,
229 s)`; 106 in 84 s with the four fixed layouts).  The first run of the
86 caught 81: one survivor was an equivalent mutant (it only made the clip folding more conservative; replaced by one
that does not), and the other four showed three blind spots of the oracle,
now fixed (unregistered sprites were always generated with the registered
flag set; clipped moves rarely crossed the edges of the clip rect; the
row-active cache was never reused from one redraw to the next).  The
review's mutants showed four more, also fixed: entry registers were zero or
fixed (a library that relied on A = 0 or DE = 0 at entry passed), the C
arrays sat at one address each (only one field of `jsp_frame_sprites`
crossed a page), no deferred operation ran with interrupts on (a read below
SP in `jsp_dtt_mark_rect` passed), and clip rects rarely had an edge
exactly at the footprint's.  The fix's verifier then showed that the four
fixed harness layouts never put the library's own data across a page (three
of its 13 mutants, 8-bit steps into `cc_scratch` and `jsp_frame_sprites`+11,
survived): the layouts are map-driven since.  The list edits the baseline
code by pattern, so each stage replaces the mutants of the code it rewrites with ones for the
new code, keeping every category.

**3. The stress scenario** (`tests/cpc/test_cpc_stress.c`, `make
cpc-stress`), the CPC port of the ZX `test_stress`: the same 1,738 steps of
PRNG-driven public-API calls (both sprite types or IMASK, seven shapes,
every alignment, screen edges, overlaps, clip rects, foreground tiles,
parking, the pool, tiles, menus), and after every `jsp_redraw()` a 32-bit
hash of the whole 16K screen and of everything a write past `0xFFFF` would
hit, `0x0000-0x11FF` (filled with a guard value; the interrupt vector's
`JP` target at `0x0039`, which moves with the link layout, is hashed as its
distance to the interrupt routine, 0 when intact).  Interrupts are on in
four steps out of five (IM 1 every 1,999 T, a routine that writes below SP
and changes AF'), and the last phases fill the screen with a pattern before
each step, so the hash pins the exact set of cells redrawn.  The trail of
every configuration was recorded on the baseline library
(`tests/refs/cpc/stress/*.trail`); `make cpc-stress` reports `PASS` or the
first differing step per configuration, `STRESS_UPDATE=1` rewrites the
trails (a deliberate rendering change only).  A run that never ends is
stopped at 6e9 T (a whole run takes 2.1e9-2.9e9 T).  `make
cpc-stress-layouts` links the scenario again once per layout that
`tools/cpc-stress-layouts.pl` (the port of the ZX `zx-stress-layouts.pl`)
derives from the map of the normal build: every data object of the library
at every byte offset across a page boundary (16 at most), and the tables at
every offset of an entry (`jsp_frame_sprites` 16, `jsp_cc_row_active`, the
registry and the tile table 2, `cc_scratch` 32, its Mode-0 pixel size);
each layout is checked to put its objects on the boundary, runs with
another interrupt period, and must give the baseline trail: a bug that one
link layout hides (an 8-bit pointer step across a page) shows in
another.  The last object of a section (the tile table, last in BSS) ends
at the section's tail.  That is 41-91 layouts per configuration, 1027 in
all.  Mode 0 shapes
are narrower (tall 8x128 and wide 32x16 pixels instead of 16x128 and 64x16)
so that the graphics fit the arena.  Planted bugs from the oracle's list are
caught by it too (see the stage C0 log).

Contracts the optimized library keeps:

- `IX` is preserved by every entry point; `IY` is not.
- `AF'` is never used (the oracle checks it; the oracle's and the stress
  scenario's interrupt routines both change it).
- The alternate `BC'`, `DE'` and `HL'` belong to the library during
  `jsp_redraw`.  Today: the `__smallc` entries of the three-argument
  kernels (`jsp_draw_load1`, `jsp_draw_mask2`, `jsp_draw_imask`) keep their
  return address in `DE'` while they pop their arguments;
  `jsp_draw_mask2lb` and `jsp_draw_mask2rb` (through
  `_JSP_DRAW_MASK2LB_ALT`, rotating case) keep the edge mask in `B'` for the
  whole kernel.  LOAD1 LB / RB / NR, MASK2 NR, IMASK LB / RB / NR, the
  register entries and the rest of `lib/cpc` did not touch the alternate
  set at baseline.  From stage C2 on, `jsp_frame.asm` and the row list in
  `jsp_redraw.asm` use the whole of `BC'` / `DE'` / `HL'` on every redraw
  with a registered sprite.  So a user interrupt routine must
  leave `BC'`, `DE'` and `HL'` as it found them (it may use `AF'`).  The
  CPC firmware's interrupt handler cannot run during a library call: it
  expects `BC'` to hold the Gate Array port (`0x7Fxx`, with the ROM / mode
  selection in `C'`), which the MASK2 border kernels overwrite.  Programs
  call the library with the firmware's interrupts off: `DI`, or an IM 1
  routine of their own that keeps to the rule above.  The cap32 tests run
  with interrupts disabled (`di` in their set-up, never `ei`), the
  benchmark too (`ticks_crt0.asm`); the stress scenario (4 steps in 5) and
  the oracle's `--ints` runs have interrupts on, through their own IM 1
  routine at `0x0038`, which changes `AF'` and writes below SP but leaves
  `BC'` / `DE'` / `HL'` alone.  No test runs the firmware handler.
- No data is kept below SP (an interrupt would overwrite it).
- The set of cells a deferred operation marks dirty is unchanged.

## PLAN: THE TECHNIQUES

Estimated gains are T per iteration of the mixed benchmark in Mode 2
(224,000 T) unless said otherwise; the ZX measurements are the reference
for what each technique delivers.  Bytes are per build (each build links
one mode's kernels).

Summed, the stage C1-C4 estimates took Mode 2 from 224,000 T to roughly
80,000-100,000 T per iteration, the same factor of 2.2-2.8 the ZX got
(201,019 to 82,293 T); Model B (M1/M0 pixel) and MONO have more to gain
from X3-X5.  Measured after stages C1-C3 (see [Stage
C2](#stage-c2-covered-cells-t6-t9-t14-x3)): Mode 2 from 223,930 T (pixel)
and 207,379 T (byte) to 117,916 T in both, a factor of 1.8-1.9 so far;
`2_fast` 98,894 T; the Mode 1 and Mode 0 builds `1` and `0` down to
174,815-291,613 T (factor 1.5-1.7); MONO to about 345,000 T (factor
1.25-1.3).

### Dirty-table walk and background cells (stage C1)

**T1. Skip clean rows.**  Applies.  A CPC DTT row is 10 bytes in the byte
model and in Mode 2 (25 rows, 250 bytes), 5 in Mode 1 pixel, 3 in Mode 0
pixel; the walk is up to 2.6 times longer than the ZX's 96 bytes, so this
matters more.  OR-ing 10 bytes per row costs about 100 T; a per-row dirty
summary kept by the marking code would cost less per redraw but must be
kept by every DTT writer (decide on measurements; see the risk below).  A
clean DTT byte costs 113 T today (`rd_group` 66 T + `rd_group_next`
47 T), and a Mode-2 iteration has 231 clean bytes of 250.  Expected: about
26,000 T of clean walk down to 3,000-5,000 T in the 250-byte grids.

*Risk of a per-row summary.*  It adds a DTT invariant (a row with a dirty
bit has its summary set) that every DTT writer must keep, on the CPC only:
`mark_rect_core` in `lib/cpc/jsp_sprite_defer.asm` (`jsp_dtt_mark_rect`,
the footprints of every move, draw and park, `jsp_invalidate_rect`); the
SMC `jsp_dtt_mark_dirty` / `jsp_dtt_mark_clean` / `jsp_dtt_is_dirty` of
`lib/jsp_dtt.asm`, which the ZX build assembles too (the CPC part goes
inside `IF JSP_TARGET_CPC`, or into a CPC copy, and the ZX object stays
byte-identical); the C code that reaches them (`lib/jsp_tile.c`:
background, foreground and deleted tiles, hence `jsp_tile_put` and
printing; `lib/jsp_tiles.c`: `jsp_clear_rect`, its colour-only path
included); `jsp_init_dtt` (`lib/jsp_init.c`); and the clear at the end of
`jsp_redraw`.  `jsp_dtt_mark_clean` leaves the summary set (harmless if
the summary means "may be dirty"; an exact summary must be updated), and
`jsp_dtt[]` is declared in `jsp.h`, so a program that writes it directly
bypasses the summary.  What checks it: the oracle generates its DTTs
directly (`gen.py`, `mutate`), so it must derive the summary from them (or
NEW skips rows that OLD walks), and it never runs a deferred operation
followed by a redraw; it assembles only `lib/cpc/*.asm`, so neither
`lib/jsp_dtt.asm` nor the C side is in it.  The stress scenario covers a
writer that forgets the summary: it links the whole library (C,
`lib/*.asm`, `lib/cpc`), redraws after every step and pre-fills the
screen in its last phases, so a row left unwalked shows in the trail; its
steps reach tiles, foreground tiles, `jsp_tile_put`, printing,
`jsp_clear_rect` with every flag combination, `jsp_invalidate_rect`,
moves, draws, parks and `jsp_init`.  No anchor covers `jsp_dtt_mark_dirty`,
`jsp_dtt_mark_clean`, `jsp_dtt_is_dirty` or `jsp_dtt_mark_rect` called
directly by a program (the scenario never calls them); the oracle's defer
runs must compare the summary as part of the DTT to catch a missing update
in `lib/cpc`.

**T2. Walk state in registers, early exit per byte.**  Applies as on the
ZX.  The pixel-model Mode 0 grid has 4 dead bits per DTT row (20 cells in
3 bytes); the row loop takes them out of the last byte's count.  (As
built, the walk relies on the dead bits being 0 instead: `mark_rect` clamps
to the grid, and only invalid input — `jsp_dtt_mark_dirty` with a column of
20 or more, or a direct write to `jsp_dtt[]` — can set one.)  Expected,
with T1: the per-dirty-cell walk overhead (spills, catch-up: about 450 T
per dirty cell) down to under 100 T; the lazy row/column catch-up goes
away because the walk knows its row.

**T3. Clear the DTT as it is consumed.**  Applies: 5,268 T per redraw
(the `LDIR` over 249 bytes and its set-up; 2,640 T / 1,590 T in the
smaller grids).

**T4. Inline background blit.**  Applies, in a simpler form: a cell's
screen address is `0xC000 + (cell << CELLSHIFT)` in every configuration, so
no per-row address parts are needed beyond the row's screen base
(`row * 80`).  The line step is `+0x800`: `ld a,h` / `add a,8` / `ld h,a`
(15 T, 4 NOPs) or `add hl,bc` with `BC = 0x0800` (11 T, 3 NOPs).  Model B
blits 2 or 4 byte columns per cell (X4).  No attribute.  Expected: the
background cell from about 1,600 T (covered path) or 725 T (`rd_bg_cell`,
walk included, phase A) to 300-350 T in Mode 2; trails are 11 cells per iteration once T6 sends
them here.

**T5. Foreground test per byte.**  Applies unchanged (FTT has the DTT's
geometry).  Small on the benchmark (no foreground tiles), matters in games.

### Covered cells (stage C2)

**T6. Per-row sprite list, uncovered cells to the background path.**
Applies, and is worth more than on the ZX: today every dirty cell, trail or
not, goes through `jsp_redraw_covered_cell` (the existing `jsp_cc_row_active`
cache is rebuilt per row but tested per cell with memory state).  The
walk builds the row's list once per dirty row and tests each dirty cell's
column against it; a cell no sprite covers takes the T4 blit.  Byte columns
(`c0`, `c1`) are compared in cell units in the pixel model (`>> CELLSHIFT`
precomputed per sprite).  A trail cell costs about 1,500 T in Mode 2 pixel
today: the walk's dispatch, spills and catch-up (454 T, T2's), its share of
the row sweep (160 T, which the row list replaces), the cache check
(57 T), about 200 T for every row sprite that does not cover it (1.4 on
average, in the three trail cells out of four whose row has a sprite), the
BTT lookup and screen address in `cc_draw` (166 T) and the blit (400 T,
T4's).  What T6 itself removes is about 500 T per trail cell, plus the
rejected row sprites of covered cells (about 16 per iteration, 3,200 T)
and the cache check of each of the 38.8 covered cells (2,200 T), less the
new column test.  Expected: 11 x 500 T + 5,400 T: 8,000-11,000 T.  As on
the ZX, the per-row lists grow with the sprites on a row, so with a large
registry (255 sprites, many sharing rows) a redraw can be slower than the
baseline; the same trade-off was accepted there.

**T7. Clip folded into the visible rectangle.**  Applies.  `jsp_frame.asm`
already stores a NULL clip when the footprint lies wholly inside the clip
rect; the full fold (intersect once per frame, cell units in the pixel
model) removes `cc_clip_check` from every covered cell of a clipped sprite.
The benchmark has no clip rects, so its gain does not show there.

**T8. Frame entry laid out for the cell code.**  Applies.  The graph
pointer is built today by two repeated additions per cell (and per byte
column in the pixel model); with a per-frame `GV = pixels - ypos * bpl`
it is `GV + row * cs + pdc * rowstride`, the row part once per row, the
column part an addition per step.  No colour on the CPC.

**T9. Kernels called with register arguments.**  Applies to all four
kernel families (MASK2, LOAD1, IMASK and the FAST `nr` ones): today 2-3
words are pushed per call for `__smallc` entries that pop them (the
three-argument ones through `exx`), and the rotation table goes through
the global `jsp_current_rottbl_msb`.  MASK2 and LOAD1 have a register
entry for every kernel (`_JSP_DRAW_MASK2`, `_JSP_DRAW_MASK2LB` (and
`_ALT`), `_JSP_DRAW_MASK2RB`, `_JSP_DRAW_MASK2NR`, the same for LOAD1);
IMASK has one only for its no-rotate kernel (`_JSP_DRAW_IMASKNR`: HL =
graph, BC = dst).  The IMASK mid, LB and RB kernels need register entries:
a label after their argument pops, where they already work from A
(rotation page), HL (graph), BC (dst) and DE (left graph, mid only), as
the MASK2 ones do.

**X3 (CPC). Model B: only the covered byte columns.**  In the pixel model
`cb_kloop` runs `COLBYTES` times per covered cell (2 in M1, 4 in M0),
testing each byte column against the sprite with its state in memory.
Computing the covered range `[max(B0, c0), min(B0 + COLBYTES - 1, c1)]` once
per cell and looping only over it, with the dispatch (left border / middle /
right border) resolved per range end, removes most of it.  Expected: M0
pixel `cb_*` labels are about 125,000 T of the 163,500 T covered path;
a good part of it.

**T14. `jsp_redraw_begin` in one register-based pass.**  Applies
(6,900 T per iteration, 1,380 T per sprite, mostly memory temporaries).

### Deferred operations (stage C3)

**T12. Mark the footprint by row masks.**  Applies.  The footprint of a
16-pixel sprite is 3 cells wide in Mode 2, up to 9 in byte model Mode 0;
`mark_rect_core` sets them one bit at a time.  Masks computed once per
footprint and OR-ed into each row (2 bytes at most in Mode 2 pixel, 2-3
in byte model Mode 0).  The set of cells marked does not change (the extra
shift-spill column, the old position unclipped, the over-mark by one cell
in the pixel model).

**T13. Cheaper entry.**  Applies: the `registered` flag tested inline
instead of calling the C `jsp_register_sprite` on every move; arguments in
registers.

**T13b. Skip the second mark when it cannot add a cell.**  Applies as on the
ZX (same cell origin, same y-alignment class, already active).

**X6 (CPC). No repeated-addition row index.**  The pixel model finds the
DTT byte of a row with `jsp_rowcolindex_dtt`, `row * ROWBYTES` by repeated
addition (3,400 T per iteration); a shift-and-add (`ROWBYTES` is 10, 5 or
3) or the row base carried by the T12 loop removes it.

Expected for the stage, from the ZX (17,260 T to 7,100 T): 18,000-26,500 T
to 7,000-10,000 T in every configuration.

### Direct-to-screen kernels (stage C4)

**T10. Single-sprite cells straight to the screen.**  Applies, with more
variants than on the ZX, and as new kernel code: `CC_RD` / `CC_WR`
(`jsp_cc_store.inc`) reach only the scratch, at `cc_scratch + n` in
Model A or `(iy+n)` in Model B, where the 8 lines of a byte column are
consecutive bytes; the 8 lines of a screen cell are `0x800` apart, out of
reach of an address offset or a displacement.  A screen variant reads the
background from the BTT tile (8 consecutive bytes per byte column,
column-major in Model B) and writes through a screen pointer stepped by
`+0x800` per line (`ld a,b` / `add a,8` / `ld b,a`, 15 T, against the
ZX's `inc b`), so the gain per byte is smaller than on the ZX; the NR
kernels, which reach their destination through `(ix+n)`, need the same.
In MONO the BTT tile is 1bpp, so a screen variant must expand the
background to Mode 1 as it goes (with X5), or MONO keeps the scratch path.
Kernel sets: MASK2 + LOAD1 in the rotating modes, IMASK + LOAD1 in the
`_imask` modes, NR only in FAST; each build links one set.  Expected: the
scratch seed (8 `ldi`, 128 T; 16 / 32 of them in Model B) and the scratch
blit (400 T per Mode-2 cell), less the dearer line step, for the
single-sprite cells: about 38 per iteration in Mode 2 (the benchmark's
sprites seldom overlap: 0.4 cells per iteration have a second sprite),
15,000-18,000 T in Mode 2, more in Model B.  Cost: about 700 bytes per
build on the ZX, more here (a screen variant of every kernel of the
build's set); kept for its speed (speed first), with T15 recovering part
of it.

**T15. Memory recovery.**  As on the ZX: once T10 lands, the scratch
kernels only serve overlaps and can become compact looped ones.

**X1 (CPC). Drop the BAT.**  2,000 / 1,000 / 500 bytes of fixed table that
the CPC never reads, in a slot (`0x9800-0x9FFF`) that sits above the
stack.  Agreed with the user: the BAT goes on the CPC and the 2 KB go to
the program area, which means moving the stack up.  The change, in C4:

- `lib/jsp_data.c`, CPC layout: no `BAT_ADDR`, and the `jsp_bat`
  definition inside `#ifdef JSP_TARGET_ZX`; the block is
  `0xA000-0xBFFF`; ROTTBL, BTT, DTT and FTT keep their addresses.
- `include/jsp.h`: `extern uint8_t jsp_bat[];` inside
  `#ifdef JSP_TARGET_ZX` (the guard the header already uses for
  target-only declarations; `jsp_target.h` defines `JSP_TARGET_ZX`
  whenever `JSP_TARGET_CPC` is not defined).
- `lib/jsp_init.c` (`jsp_init_bat`, its call in `jsp_init`, the local
  `extern`) and `lib/jsp_tiles.c` (the `jsp_bat` writes of `jsp_tile_put`
  and `jsp_clear_rect`, the local `extern`) inside the same guard.
  `jsp_clear_rect` with `JSP_RFLAG_COLOUR` alone still marks its cells
  dirty on the CPC (the dirty set must not change); the `attr` arguments
  of `jsp_init`, `jsp_tile_put` and `jsp_clear_rect` stay, unused there.
- The stack moves up 2 KB, to just below the FTT: `REGISTER_SP=0xA000`
  in `CPC_CFLAGS` (Makefile, and its comment) and `TAR__register_sp =
  0xA000` in `tests/cpc/ticks_crt0.asm`.  Programs then have
  `0x1200-0x9FFF` for code, data, free RAM and stack: 2,048 bytes more
  in every configuration.
- The other copies of the layout: `tests/cpc/test_cpc_stress.c` keeps
  `ARENA_START` / `ARENA_END` (moving the arena changes its PRNG fill and
  so every trail; only the comment "it starts at 0x9800" changes);
  `tools/cpc-oracle/harness.asm` (`_jsp_bat = 0x9800`) and `cpco.py`
  (`BAT = 0x9800`) can lose the BAT, which no `lib/cpc` code references;
  the oracle's own stack (`0x4F00-0x5000`) and data area (to
  `DATA_HI = 0x9800`) do not move; `tests/cpc/tile_defaults_test.c`
  (host test of `jsp_tiles.c`) defines a `jsp_bat` it no longer needs;
  `doc/CPC-USAGE.md` (the `REGISTER_SP=0x9800` build line and the memory
  map) tells programs the new value.  A program still built with
  `REGISTER_SP=0x9800` keeps working, without the 2 KB.

### Multi-sprite cells, blit and MONO (stage C5)

**T11. Multi-sprite cells.**  As on the ZX (start at the topmost LOAD1,
last sprite to the screen); no attribute merge on the CPC.

**X4 (CPC). Model B blit.**  The pixel-model blit is a looped 8-line copy
per byte column, with a `push`/`pop` of the destination per column:
1,730 T per Mode-0 cell, 82,700 T per iteration (19%).  Unrolled per
column with `add hl,bc` line steps, about 32 T per byte instead of 54:
35,000 T in Mode 0 pixel, 18,000 T in Mode 1 pixel.  Part of it is
needed by T4 already.

**X5 (CPC). MONO expansion in the kernels.**  MONO expands each covered
byte column's two 1bpp source columns into Mode-1 scratch cells, then runs
the Mode-1 kernel, and expands every background tile per cell
(`mono_tile_expand`, 44,900 T).  A 256-byte nibble-expansion table (or a
pair of 16-entry ones) used directly by MONO kernels, and the background
expansion folded into the blit, should bring MONO close to Mode 1:
100,000-140,000 T per iteration.  Bytes: 256-512 of table plus the kernels.

### Sprite-major pass and tunings (stage C6)

**T16. Sprite-major pass for isolated sprites.**  Applies; the CPC rows are
longer (80 cells in the byte model) and a dirty row holds more cells, which
makes the per-row overhead relatively smaller than on the ZX.  Decide on
measurements after C5.

**T17. Small tunings.**  As on the ZX.

**X2 (CPC). NOP-aware tuning.**  On the CPC only savings that cross a 4-T
boundary count.  Each hot loop is reviewed in NOPs: `jp` and `jr` cost the
same (3 NOPs), `jr cc` not taken is 2 against `jp cc`'s 3, `ldi` is 5 NOPs
for a byte (no better than `ld a,(hl)` / `ld (de),a` / `inc l` / `inc e`,
6, unless the counter is needed), `push`/`pop` move 2 bytes in 4/3 NOPs,
`(ix+d)` addressing costs 5-6 NOPs per access.  The profile gives NOPs per
label, so the choice is measured, not guessed.

### Ideas considered and not pursued

| Idea                                                                          | Why not                                                                                                |
|-------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------|
| Everything in the ZX list                                                     | Same reasons on the CPC (stack-pointer reads and interrupts, flicker, memory).                         |
| Pre-shifted sprites per mode                                                  | Memory: Mode 0 graphics are already four times the Mode 2 ones.                                        |
| Unrolling the line step with `set n,h` in Gray-code line order (8 T per step) | The tile and sprite data are stored line by line; reading them in Gray order costs more than it saves. |

## STAGES AND ACCEPTANCE

Stages run in the order of the status table: walk first (it is the base the
covered path hangs from), then the covered path, then the deferred
operations (independent, could run in parallel with C2 in its own
worktree), then the memory-costing kernels with the BAT drop and the
memory recovery, then the measurement-driven rest.  One technique per
commit, each measured.

A stage is accepted when, for every one of the 18 configurations:

- `make cpc-oracle` (OLD = `467b30b`): 0 mismatches, default size
  (`--n 60`, registry sizes 16, 1, 20);
- `make cpc-oracle-mutants`: every mutant caught, with the mutants of the
  rewritten code replaced by mutants of the new code;
- `make cpc-stress`: `PASS`;
- `make cpc-stress-layouts`: `PASS` for the layouts of the data objects the
  stage moves or adds (`CPC_STRESS_LAYOUTS=`, picked from the generator's
  list on the stage's own map), plus the full set on `2:pixel`.  A stage
  that touches tile, clear or colour code (which the oracle does not run)
  runs the full set on every configuration.  The full set on every
  configuration runs once more at the end of the campaign, on the merged
  tree (decided 2026-12-14: the map-driven oracle layouts cover what the
  full per-stage run used to catch, at a fraction of its 4 hours);
- `make cpc-tests`: `PASS` (cap32);
- the results log has T and NOPs per iteration (mixed and all-MASK2) per
  technique, and the bytes it costs, from `make cpc-bench-all`;
- `include/jsp.h` is unchanged (from C4: but for the ZX-only guard around
  `jsp_bat`, X1, and the removal or correction of its stale CPC-only
  declarations, user decision 2026-12-14) and every ZX binary is
  byte-identical;
- program image + fixed tables stay well below SP1's in every
  configuration (speed first: a byte cost is accepted for a clear speed
  gain).

## DECISIONS

The three questions this plan left open, decided by the user after stage
C0:

1. **The NOP model** is caprice32's own timing tables: they are the
   reference (there is no real CPC to check against).  The main agent
   still compares the NOP figures with cap32's wall-clock timing
   (`make cpc-perf-matrix`) once stage C1 is merged.  Every stage reports
   both T-states and NOPs.
2. **Dropping the BAT on the CPC** (X1) is approved: the unused BAT leaves
   the CPC memory map and the freed 2 KB go to the program area (the stack
   moves up to `0xA000`, see X1).  It is done in stage C4 (with T10, which
   it pays for), not before.
3. **MONO** stays with the other configurations, with no stage of its own:
   X5 stays in stage C5.

Decided by the user after the campaign (2026-12-15):

4. **`jsp_frame_sprites` is not aligned to 16 bytes**: the alignment would
   save about 115 NOPs per iteration (0.5% in Mode 2), an estimate of stage
   C6 part 2; it was not built.
5. **MONO keeps the 1bpp rotation tables** of stage C5 (X5), which reverse
   the Phase 6.1 decision.

## RESULTS LOG

| Date | Stage | Config | B mixed, T | B mixed, NOPs | B MASK2, T | Image |
|------|-------|--------|-----------:|--------------:|-----------:|------:|
| 2026-12-13 | C0 baseline (`467b30b`) | all 18 | see [Baseline](#baseline) | | | |
| 2026-12-14 | C1: T1-T5 (`opt-cpc-c1`) | `2` pixel | 180,377 | 52,323 | 192,398 | 6,673 B |
| 2026-12-14 | C1: T1-T5 (`opt-cpc-c1`) | `2` byte | 163,826 | 47,447 | 175,834 | 6,588 B |
| 2026-12-14 | C1: T1-T5 (`opt-cpc-c1`) | `1` pixel | 251,996 | 72,870 | 275,829 | 7,170 B |
| 2026-12-14 | C1: T1-T5 (`opt-cpc-c1`) | `0` pixel | 392,428 | 113,489 | 432,479 | 7,602 B |
| 2026-12-14 | C1: T1-T5 (`opt-cpc-c1`) | all 18 | see [Stage C1](#stage-c1-dirty-table-walk-and-background-cells-t1-t5) | | | |
| 2026-12-14 | C3 deferred operations (`ee2eac3`) | 2 pixel | 208,765 | 60,747 | 220,786 | 6,654 |
| 2026-12-14 | C3 deferred operations (`ee2eac3`) | all 18 | see [Stage C3](#stage-c3-deferred-operations-t12-x6-t13-t13b) | | | |
| 2026-12-14 | C2 covered cells (`opt-cpc-c2`, C1 + C3 merged) | `2` pixel | 117,916 | 33,788 | 129,824 | 6,501 B |
| 2026-12-14 | C2 covered cells (`opt-cpc-c2`, C1 + C3 merged) | `2` byte | 117,916 | 33,788 | 129,824 | 6,495 B |
| 2026-12-14 | C2 covered cells (`opt-cpc-c2`, C1 + C3 merged) | `1` pixel | 188,822 | 53,543 | 212,389 | 7,056 B |
| 2026-12-14 | C2 covered cells (`opt-cpc-c2`, C1 + C3 merged) | `0` pixel | 291,613 | 82,665 | 330,958 | 7,472 B |
| 2026-12-14 | C2 covered cells (`opt-cpc-c2`, C1 + C3 merged) | all 18 | see [Stage C2](#stage-c2-covered-cells-t6-t9-t14-x3) | | | |
| 2026-12-14 | C4 direct-to-screen, BAT dropped, memory recovery (`opt-cpc-c4`) | `2` pixel | 97,748 | 27,691 | 111,262 | 6,807 B |
| 2026-12-14 | C4 direct-to-screen, BAT dropped, memory recovery (`opt-cpc-c4`) | `2` byte | 97,748 | 27,691 | 111,263 | 6,801 B |
| 2026-12-14 | C4 direct-to-screen, BAT dropped, memory recovery (`opt-cpc-c4`) | `1` pixel | 155,041 | 43,886 | 175,558 | 7,394 B |
| 2026-12-14 | C4 direct-to-screen, BAT dropped, memory recovery (`opt-cpc-c4`) | `0` pixel | 237,285 | 67,086 | 268,438 | 7,814 B |
| 2026-12-14 | C4 direct-to-screen, BAT dropped, memory recovery (`opt-cpc-c4`) | all 18 | see [Stage C4](#stage-c4-direct-to-screen-kernels-bat-dropped-memory-recovery-t10-x1-t15) | | | |
| 2026-12-14 | C5 multi-sprite cells, unrolled blit, MONO kernels (`opt-cpc-c5`) | `2` pixel | 96,210 | 27,264 | 110,301 | 6,967 B |
| 2026-12-14 | C5 multi-sprite cells, unrolled blit, MONO kernels (`opt-cpc-c5`) | `2` byte | 96,210 | 27,264 | 110,301 | 6,961 B |
| 2026-12-14 | C5 multi-sprite cells, unrolled blit, MONO kernels (`opt-cpc-c5`) | `1` pixel | 149,970 | 42,543 | 171,733 | 7,580 B |
| 2026-12-14 | C5 multi-sprite cells, unrolled blit, MONO kernels (`opt-cpc-c5`) | `0` pixel | 224,577 | 63,666 | 258,527 | 8,072 B |
| 2026-12-14 | C5 multi-sprite cells, unrolled blit, MONO kernels (`opt-cpc-c5`) | `1_mono` byte | 158,774 | 44,486 | 186,508 | 8,128 B |
| 2026-12-14 | C5 multi-sprite cells, unrolled blit, MONO kernels (`opt-cpc-c5`) | `1_mono` pixel | 165,528 | 46,387 | 193,029 | 8,432 B |
| 2026-12-14 | C5 multi-sprite cells, unrolled blit, MONO kernels (`opt-cpc-c5`) | all 18 | see [Stage C5](#stage-c5-multi-sprite-cells-unrolled-blit-mono-kernels-t11-x4-x5) | | | |
| 2026-12-15 | C6 part 1: small tunings, merged with C5 (`4b93ec3`) | `2` pixel | 93,571 | 26,446 | 107,380 | 7,043 B |
| 2026-12-15 | C6 part 1: small tunings, merged with C5 (`4b93ec3`) | `2` byte | 93,571 | 26,446 | 107,381 | 7,037 B |
| 2026-12-15 | C6 part 1: small tunings, merged with C5 (`4b93ec3`) | `1` pixel | 141,797 | 40,034 | 164,948 | 7,775 B |
| 2026-12-15 | C6 part 1: small tunings, merged with C5 (`4b93ec3`) | `0` pixel | 199,783 | 56,302 | 235,796 | 8,247 B |
| 2026-12-15 | C6 part 1: small tunings, merged with C5 (`4b93ec3`) | `1_mono` byte | 156,176 | 43,710 | 183,910 | 8,203 B |
| 2026-12-15 | C6 part 1: small tunings, merged with C5 (`4b93ec3`) | `1_mono` pixel | 163,865 | 45,892 | 191,366 | 8,457 B |
| 2026-12-15 | C6 part 1: small tunings, merged with C5 (`4b93ec3`) | all 18 | see [Stage C6, part 1](#stage-c6-part-1-small-tunings-t17-x2) | | | |
| 2026-12-15 | C6 part 2: one-sprite rows, MONO, list reuse (`opt-cpc-c6b`) | `2` pixel | 88,773 | 25,048 | 102,606 | 7,227 B |
| 2026-12-15 | C6 part 2: one-sprite rows, MONO, list reuse (`opt-cpc-c6b`) | `2` byte | 88,774 | 25,048 | 102,607 | 7,221 B |
| 2026-12-15 | C6 part 2: one-sprite rows, MONO, list reuse (`opt-cpc-c6b`) | `1` pixel | 137,146 | 38,679 | 160,320 | 7,959 B |
| 2026-12-15 | C6 part 2: one-sprite rows, MONO, list reuse (`opt-cpc-c6b`) | `0` pixel | 195,350 | 55,010 | 231,406 | 8,431 B |
| 2026-12-15 | C6 part 2: one-sprite rows, MONO, list reuse (`opt-cpc-c6b`) | `1_mono` byte | 142,014 | 39,509 | 173,094 | 8,593 B |
| 2026-12-15 | C6 part 2: one-sprite rows, MONO, list reuse (`opt-cpc-c6b`) | `1_mono` pixel | 142,700 | 39,642 | 169,464 | 8,830 B |
| 2026-12-15 | C6 part 2: one-sprite rows, MONO, list reuse (`opt-cpc-c6b`) | all 18 | see [Stage C6, part 2](#stage-c6-part-2-one-sprite-rows-mono-list-reuse-t17-x2-t16-decided) | | | |
| 2026-12-15 | End of the campaign (`736af62`): full layouts, wall clock | all 18 | see [End of the campaign](#end-of-the-campaign-full-layouts-and-wall-clock) | | | |

### Stage C0

Tooling, anchors and baseline (branch `opt-cpc`):

- `tools/cap32-shot.sh`, `tools/cap32-time.sh` take their Xvfb display and
  log from `CAP32_DISPLAY` / `CAP32_LOG` (defaults unchanged).
- `make cpc-bench-profile` / `cpc-bench-all`: the benchmark under
  `z88dk-ticks`, T, NOPs (caprice32's timing tables), per-module profile.
- `make cpc-oracle` / `cpc-oracle-mutants`: the differential oracle and its
  planted bugs.
- `make cpc-stress` / `cpc-stress-layouts`: the stress scenario and its 18
  baseline trails.
- The stage C0 review's findings were fixed in `213a322`..`3ae2418`
  (anchors, NOP model) and in this document.
- `make cpc-oracle`: `ORACLE: PASS (81000 scenarios, 0 mismatches, 619 s)`,
  deepest stack use 30 bytes.
- `make cpc-oracle-mutants`: `MUTANTS: PASS (106/106 caught, 0 survived,
  0 errors, 84 s)`; with the map-driven layouts and the fix verifier's 13:
  `MUTANTS: PASS (119/119 caught, 0 survived, 0 errors, 229 s)`,
  `cpc-oracle` `PASS (81000 scenarios, 0 mismatches, 827 s)`.
- `make cpc-stress`: 18 of 18 `PASS`, three runs identical (trails
  recorded on the baseline library).
- `make cpc-stress-layouts`: 18 of 18 `PASS`, 997 layouts in all (39-91
  per configuration), 5,850 s.
- No file under `lib/` or `include/` changed: every CPC binary of
  `make cpc-tests` builds byte-identical to `467b30b`'s.
- The stress scenario checked by planting 11 of the oracle's mutants
  (walk, row tracking, below-SP data, IX, row-active cache, dirty marking
  over and under, Model B column loop, MASK2 kernel, MONO, Mode-0 row
  padding) in a scratch copy, one at a time: all 11 caught, at step 1 for
  most (step 11 for an under-marking, step 113 for the below-SP read, which
  needs an interrupt at the wrong instruction).
- The review's 20 mutants against the anchors: the oracle catches every
  one; the stress anchors catch 18: `cpc-stress` 17 (9 at step 1;
  `f-entry-inc-l` and `d-markrect-below-sp` hang the run, reported in
  seconds by the 6e9 T bound), `cpc-stress-layouts` one more
  (`c-slot-inc-l`, layout +37 `_jsp_frame_sprites+16`, step 407);
  `f-xor-a-entry` and `f-type-lo-only` only the oracle catches.

### Stage C1: dirty-table walk and background cells (T1-T5)

All in `lib/cpc/jsp_redraw.asm` (rewritten), plus two compile-time layout
checks for the CPC in `lib/jsp_data.c` (the DTT lies in one page; the FTT
has the DTT's low byte).  Branch `opt-cpc-c1`, one commit per technique, in
this order (T2 first: the row loop it introduces is what T1 and T4 hang
from).  T-states per benchmark iteration, mixed workload; the full matrices
are below.

| Technique | What changed | `2` byte, T | `1` pixel, T | `0` pixel, T | Bytes (`2` byte) | Kept |
|-----------|--------------|------------:|-------------:|-------------:|-----------------:|------|
| (baseline) |  | 207,379 | 282,266 | 424,305 | 6,600 |  |
| T2 | Walk state in registers; the walk knows its row, so the cell index and the column come from a per-row constant (no lazy row/column catch-up, no spills); the bit loop of a dirty byte ends at its last dirty bit | 171,973 | 257,869 | 397,276 | 6,586 | yes |
| T1 | A row with no dirty cell costs one OR of its 10 / 5 / 3 DTT bytes (130 T for a 10-byte row, against 113 T per clean byte before) | 169,669 | 255,956 | 395,606 | 6,613 | yes |
| T3 | Each dirty DTT byte is cleared when it is read; the `LDIR` over the whole DTT at the end is gone | 164,590 | 253,494 | 394,186 | 6,602 | yes |
| T4 | Background cell drawn inline (no call to `jsp_draw_screen_tile_saddr`), with the BTT and screen row bases patched once per dirty row; MONO tiles expanded inline (no `cc_scratch`) | 166,163 | 255,199 | 396,023 | 6,676 | yes |
| T5 | Each dirty byte split once with its FTT byte: the foreground cells through the background loop, the others through the covered-cell loop; a frame without sprites never reads the FTT | 163,150 | 252,265 | 393,171 | 6,722 | yes |
| bytes | Paying for C1 in memory: 2 lines per blit pass, the pass loop ended by the carry of the line step (line 0 lies in `0xC0-0xC7`), a `djnz` scan of a dirty row's bytes (was unrolled), cell addresses from the cell index (no per-row BTT / screen patches), `frame_count` tested per dirty byte (was a jump patched per redraw) | 163,826 | 251,996 | 392,428 | 6,588 | yes |

In the benchmark every non-foreground dirty cell still goes to the covered
path (sending the uncovered ones to the background cell is T6, stage C2), so
T4 costs time in phase B (its per-row patches, about 1,600 T) and pays in
the full redraw (1,382,535 to 931,810 T in Mode 2); the "bytes" commit gives
part of that back (1,032,375 T) to keep every configuration within its
baseline image.  With T4 and T5 the image was 74-122 bytes over the
baseline in every configuration: the intermediate commits do not meet the
memory rule, the stage does.

Gain of the stage per iteration, mixed workload: from 7.0% (`1_mono` pixel)
to 23.9% (`2_fast` byte); in NOPs (caprice32 model, `f80b816`), from 7.1% to 24.3%.  The deepest stack use
seen by the oracle is 30 bytes, as at baseline (the redraw saves IX in
memory and keeps HL, B and C in patched operands across the covered-cell
call, so it is no deeper than the old `push ix` / `call`).

Per configuration after the stage (image: code + data + bss; the tables do
not change):

| Config          | B mixed, T | vs baseline | B mixed, NOPs (caprice32 model) | B all-MASK2, T | Full redraw, T | Image (vs baseline) |
|-----------------|-----------:|------------:|--------------------------------:|---------------:|---------------:|--------------------:|
| `2` pixel       |    180,377 |      -19.4% |                          52,323 |        192,398 |      1,032,375 |       6,673 B (-12) |
| `1` pixel       |    251,996 |      -10.7% |                          72,870 |        275,829 |        928,600 |       7,170 B (-12) |
| `1_mono` pixel  |    403,031 |       -7.0% |                         116,606 |        446,359 |        993,600 |       6,988 B (-39) |
| `0` pixel       |    392,428 |       -7.5% |                         113,489 |        432,479 |        832,525 |       7,602 B (-61) |
| `2_fast` pixel  |    151,074 |      -22.4% |                          43,879 |        159,072 |      1,032,375 |       5,986 B (-12) |
| `0_fast` pixel  |    316,871 |       -9.1% |                          92,591 |        348,358 |        832,525 |       6,930 B (-61) |
| `1_fast` pixel  |    206,606 |      -12.8% |                          60,225 |        222,433 |        928,600 |       6,380 B (-12) |
| `1_imask` pixel |    248,348 |      -10.9% |                          71,777 |        264,911 |        928,600 |       7,222 B (-12) |
| `0_imask` pixel |    382,524 |       -7.7% |                         110,626 |        415,484 |        832,525 |       7,347 B (-61) |
| `2` byte        |    163,826 |      -21.0% |                          47,447 |        175,834 |      1,032,375 |       6,588 B (-12) |
| `1` byte        |    248,569 |      -17.5% |                          71,984 |        270,479 |      1,032,375 |       7,019 B (-12) |
| `1_mono` byte   |    399,091 |      -11.6% |                         115,718 |        440,828 |      1,415,375 |       6,879 B (-11) |
| `0` byte        |    419,730 |      -14.3% |                         121,558 |        457,733 |      1,032,375 |       7,385 B (-12) |
| `2_fast` byte   |    138,339 |      -23.9% |                          40,116 |        146,337 |      1,032,375 |       5,906 B (-12) |
| `0_fast` byte   |    352,528 |      -16.5% |                         102,487 |        384,015 |      1,032,375 |       6,738 B (-12) |
| `1_fast` byte   |    209,290 |      -20.1% |                          60,783 |        225,118 |      1,032,375 |       6,254 B (-12) |
| `1_imask` byte  |    245,084 |      -17.7% |                          70,945 |        260,041 |      1,032,375 |       7,076 B (-12) |
| `0_imask` byte  |    410,037 |      -14.6% |                         118,766 |        441,152 |      1,032,375 |       7,135 B (-12) |

Per technique, every configuration (columns are cumulative, in commit
order; "+bytes" is the final state):

**B mixed, T**

| Config          | baseline |      T2 |     +T1 |     +T3 |     +T4 |     +T5 |  +bytes |
|-----------------|---------:|--------:|--------:|--------:|--------:|--------:|--------:|
| `2` pixel       |  223,930 | 188,524 | 186,220 | 181,140 | 182,714 | 179,701 | 180,377 |
| `1` pixel       |  282,266 | 257,869 | 255,956 | 253,494 | 255,199 | 252,265 | 251,996 |
| `1_mono` pixel  |  433,301 | 408,904 | 406,992 | 404,529 | 406,234 | 403,300 | 403,031 |
| `0` pixel       |  424,305 | 397,276 | 395,606 | 394,186 | 396,023 | 393,171 | 392,428 |
| `2_fast` pixel  |  194,627 | 159,221 | 156,917 | 151,838 | 153,411 | 150,398 | 151,074 |
| `0_fast` pixel  |  348,748 | 321,719 | 320,049 | 318,629 | 320,466 | 317,614 | 316,871 |
| `1_fast` pixel  |  236,876 | 212,479 | 210,566 | 208,104 | 209,809 | 206,875 | 206,606 |
| `1_imask` pixel |  278,618 | 254,221 | 252,309 | 249,846 | 251,552 | 248,617 | 248,348 |
| `0_imask` pixel |  414,401 | 387,372 | 385,702 | 384,282 | 386,119 | 383,268 | 382,524 |
| `2` byte        |  207,379 | 171,973 | 169,669 | 164,590 | 166,163 | 163,150 | 163,826 |
| `1` byte        |  301,139 | 258,170 | 255,866 | 250,829 | 252,402 | 247,728 | 248,569 |
| `1_mono` byte   |  451,661 | 408,692 | 406,388 | 401,351 | 402,924 | 398,250 | 399,091 |
| `0` byte        |  489,621 | 432,155 | 429,851 | 424,890 | 426,463 | 418,593 | 419,730 |
| `2_fast` byte   |  181,892 | 146,486 | 144,182 | 139,102 | 140,676 | 137,663 | 138,339 |
| `0_fast` byte   |  422,418 | 364,952 | 362,648 | 357,687 | 359,260 | 351,391 | 352,528 |
| `1_fast` byte   |  261,859 | 218,891 | 216,586 | 211,550 | 213,123 | 208,449 | 209,290 |
| `1_imask` byte  |  297,653 | 254,685 | 252,380 | 247,344 | 248,917 | 244,243 | 245,084 |
| `0_imask` byte  |  479,927 | 422,461 | 420,157 | 415,196 | 416,769 | 408,899 | 410,037 |

**B mixed, NOPs (caprice32 model)**

| Config          | baseline |      T2 |     +T1 |     +T3 |     +T4 |     +T5 |  +bytes | vs baseline |
|-----------------|---------:|--------:|--------:|--------:|--------:|--------:|--------:|------------:|
| `2` pixel       |   65,193 |  54,574 |  53,905 |  52,455 |  52,912 |  52,096 |  52,323 |      -19.7% |
| `1` pixel       |   81,840 |  74,484 |  73,934 |  73,232 |  73,724 |  72,929 |  72,870 |      -11.0% |
| `1_mono` pixel  |  125,575 | 118,219 | 117,669 | 116,967 | 117,460 | 116,665 | 116,606 |       -7.1% |
| `0` pixel       |  122,943 | 114,816 | 114,336 | 113,932 | 114,461 | 113,688 | 113,489 |       -7.7% |
| `2_fast` pixel  |   56,749 |  46,130 |  45,461 |  44,011 |  44,468 |  43,652 |  43,879 |      -22.7% |
| `0_fast` pixel  |  102,046 |  93,918 |  93,439 |  93,034 |  93,563 |  92,790 |  92,591 |       -9.3% |
| `1_fast` pixel  |   69,194 |  61,838 |  61,288 |  60,586 |  61,078 |  60,283 |  60,225 |      -13.0% |
| `1_imask` pixel |   80,746 |  73,391 |  72,840 |  72,139 |  72,631 |  71,836 |  71,777 |      -11.1% |
| `0_imask` pixel |  120,081 | 111,953 | 111,474 | 111,070 | 111,598 | 110,826 | 110,626 |       -7.9% |
| `2` byte        |   60,317 |  49,698 |  49,029 |  47,579 |  48,036 |  47,220 |  47,447 |      -21.3% |
| `1` byte        |   87,539 |  74,634 |  73,965 |  72,528 |  72,984 |  71,710 |  71,984 |      -17.8% |
| `1_mono` byte   |  131,274 | 118,368 | 117,699 | 116,263 | 116,719 | 115,445 | 115,718 |      -11.8% |
| `0` byte        |  142,272 | 124,984 | 124,315 | 122,901 | 123,358 | 121,202 | 121,558 |      -14.6% |
| `2_fast` byte   |   52,986 |  42,367 |  41,698 |  40,248 |  40,705 |  39,889 |  40,116 |      -24.3% |
| `0_fast` byte   |  123,200 | 105,912 | 105,243 | 103,830 | 104,286 | 102,130 | 102,487 |      -16.8% |
| `1_fast` byte   |   76,338 |  63,433 |  62,764 |  61,327 |  61,784 |  60,510 |  60,783 |      -20.4% |
| `1_imask` byte  |   86,500 |  73,594 |  72,926 |  71,489 |  71,945 |  70,672 |  70,945 |      -18.0% |
| `0_imask` byte  |  139,480 | 122,192 | 121,523 | 120,109 | 120,565 | 118,409 | 118,766 |      -14.9% |

**B all-MASK2, NOPs (caprice32 model)**

| Config          | baseline |      T2 |     +T1 |     +T3 |     +T4 |     +T5 |  +bytes | vs baseline |
|-----------------|---------:|--------:|--------:|--------:|--------:|--------:|--------:|------------:|
| `2` pixel       |   68,519 |  57,900 |  57,231 |  55,782 |  56,238 |  55,423 |  55,649 |      -18.8% |
| `1` pixel       |   88,289 |  80,933 |  80,383 |  79,681 |  80,173 |  79,378 |  79,320 |      -10.2% |
| `1_mono` pixel  |  137,561 | 130,205 | 129,655 | 128,953 | 129,445 | 128,650 | 128,592 |       -6.5% |
| `0` pixel       |  133,828 | 125,700 | 125,221 | 124,817 | 125,345 | 124,573 | 124,374 |       -7.1% |
| `2_fast` pixel  |   58,943 |  48,324 |  47,655 |  46,206 |  46,662 |  45,846 |  46,073 |      -21.8% |
| `0_fast` pixel  |  110,678 | 102,550 | 102,071 | 101,667 | 102,195 | 101,423 | 101,223 |       -8.5% |
| `1_fast` pixel  |   73,534 |  66,178 |  65,628 |  64,926 |  65,418 |  64,623 |  64,565 |      -12.2% |
| `1_imask` pixel |   85,085 |  77,730 |  77,179 |  76,477 |  76,970 |  76,175 |  76,116 |      -10.5% |
| `0_imask` pixel |  128,740 | 120,612 | 120,133 | 119,729 | 120,257 | 119,484 | 119,285 |       -7.3% |
| `2` byte        |   63,643 |  53,024 |  52,355 |  50,906 |  51,362 |  50,547 |  50,774 |      -20.2% |
| `1` byte        |   93,617 |  80,712 |  80,043 |  78,606 |  79,062 |  77,788 |  78,062 |      -16.6% |
| `1_mono` byte   |  142,994 | 130,089 | 129,420 | 127,983 | 128,439 | 127,166 | 127,439 |      -10.9% |
| `0` byte        |  152,783 | 135,495 | 134,826 | 133,412 | 133,868 | 131,712 | 132,069 |      -13.6% |
| `2_fast` byte   |   55,180 |  44,561 |  43,892 |  42,443 |  42,899 |  42,084 |  42,310 |      -23.3% |
| `0_fast` byte   |  131,833 | 114,544 | 113,876 | 112,462 | 112,918 | 110,762 | 111,119 |      -15.7% |
| `1_fast` byte   |   80,678 |  67,773 |  67,104 |  65,667 |  66,124 |  64,850 |  65,123 |      -19.3% |
| `1_imask` byte  |   90,573 |  77,668 |  76,999 |  75,562 |  76,019 |  74,745 |  75,018 |      -17.2% |
| `0_imask` byte  |  147,833 | 130,545 | 129,876 | 128,462 | 128,918 | 126,762 | 127,119 |      -14.0% |

**B all-MASK2, T**

| Config          | baseline |      T2 |     +T1 |     +T3 |     +T4 |     +T5 |  +bytes |
|-----------------|---------:|--------:|--------:|--------:|--------:|--------:|--------:|
| `2` pixel       |  235,951 | 200,545 | 198,241 | 193,162 | 194,735 | 191,722 | 192,398 |
| `1` pixel       |  306,099 | 281,702 | 279,790 | 277,327 | 279,032 | 276,098 | 275,829 |
| `1_mono` pixel  |  476,629 | 452,232 | 450,320 | 447,857 | 449,562 | 446,628 | 446,359 |
| `0` pixel       |  464,356 | 437,327 | 435,657 | 434,236 | 436,074 | 433,222 | 432,479 |
| `2_fast` pixel  |  202,624 | 167,219 | 164,915 | 159,835 | 161,408 | 158,396 | 159,072 |
| `0_fast` pixel  |  380,235 | 353,206 | 351,536 | 350,116 | 351,953 | 349,101 | 348,358 |
| `1_fast` pixel  |  252,703 | 228,306 | 226,394 | 223,931 | 225,636 | 222,702 | 222,433 |
| `1_imask` pixel |  295,181 | 270,784 | 268,871 | 266,409 | 268,114 | 265,180 | 264,911 |
| `0_imask` pixel |  447,361 | 420,332 | 418,662 | 417,242 | 419,080 | 416,228 | 415,484 |
| `2` byte        |  219,387 | 183,981 | 181,677 | 176,598 | 178,171 | 175,158 | 175,834 |
| `1` byte        |  323,048 | 280,080 | 277,776 | 272,739 | 274,312 | 269,638 | 270,479 |
| `1_mono` byte   |  493,397 | 450,428 | 448,124 | 443,087 | 444,660 | 439,986 | 440,828 |
| `0` byte        |  527,623 | 470,157 | 467,853 | 462,892 | 464,465 | 456,595 | 457,733 |
| `2_fast` byte   |  189,889 | 154,484 | 152,179 | 147,100 | 148,673 | 145,661 | 146,337 |
| `0_fast` byte   |  453,905 | 396,439 | 394,135 | 389,174 | 390,747 | 382,878 | 384,015 |
| `1_fast` byte   |  277,687 | 234,718 | 232,414 | 227,377 | 228,950 | 224,277 | 225,118 |
| `1_imask` byte  |  312,610 | 269,642 | 267,338 | 262,301 | 263,874 | 259,200 | 260,041 |
| `0_imask` byte  |  511,042 | 453,577 | 451,272 | 446,312 | 447,885 | 440,015 | 441,152 |

**image**

| Config          | baseline |    T2 |   +T1 |   +T3 |   +T4 |   +T5 | +bytes |
|-----------------|---------:|------:|------:|------:|------:|------:|-------:|
| `2` pixel       |    6,685 | 6,671 | 6,698 | 6,687 | 6,761 | 6,807 |  6,673 |
| `1` pixel       |    7,182 | 7,137 | 7,154 | 7,143 | 7,231 | 7,277 |  7,170 |
| `1_mono` pixel  |    7,027 | 6,982 | 6,999 | 6,988 | 7,017 | 7,063 |  6,988 |
| `0` pixel       |    7,663 | 7,561 | 7,574 | 7,563 | 7,652 | 7,698 |  7,602 |
| `2_fast` pixel  |    5,998 | 5,984 | 6,011 | 6,000 | 6,074 | 6,120 |  5,986 |
| `0_fast` pixel  |    6,991 | 6,889 | 6,902 | 6,891 | 6,980 | 7,026 |  6,930 |
| `1_fast` pixel  |    6,392 | 6,347 | 6,364 | 6,353 | 6,441 | 6,487 |  6,380 |
| `1_imask` pixel |    7,234 | 7,189 | 7,206 | 7,195 | 7,283 | 7,329 |  7,222 |
| `0_imask` pixel |    7,408 | 7,306 | 7,319 | 7,308 | 7,397 | 7,443 |  7,347 |
| `2` byte        |    6,600 | 6,586 | 6,613 | 6,602 | 6,676 | 6,722 |  6,588 |
| `1` byte        |    7,031 | 7,017 | 7,044 | 7,033 | 7,107 | 7,153 |  7,019 |
| `1_mono` byte   |    6,890 | 6,874 | 6,901 | 6,890 | 6,939 | 6,985 |  6,879 |
| `0` byte        |    7,397 | 7,383 | 7,410 | 7,399 | 7,473 | 7,519 |  7,385 |
| `2_fast` byte   |    5,918 | 5,904 | 5,931 | 5,920 | 5,994 | 6,040 |  5,906 |
| `0_fast` byte   |    6,750 | 6,736 | 6,763 | 6,752 | 6,826 | 6,872 |  6,738 |
| `1_fast` byte   |    6,266 | 6,252 | 6,279 | 6,268 | 6,342 | 6,388 |  6,254 |
| `1_imask` byte  |    7,088 | 7,074 | 7,101 | 7,090 | 7,164 | 7,210 |  7,076 |
| `0_imask` byte  |    7,147 | 7,133 | 7,160 | 7,149 | 7,223 | 7,269 |  7,135 |

**Full redraw (phase A), T**

| Config          |  baseline |        T2 |       +T1 |       +T3 |       +T4 |       +T5 |    +bytes |
|-----------------|----------:|----------:|----------:|----------:|----------:|----------:|----------:|
| `2` pixel       | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 |   931,810 |   809,891 | 1,032,375 |
| `1` pixel       | 1,209,927 | 1,178,095 | 1,180,028 | 1,178,635 |   829,185 |   768,266 |   928,600 |
| `1_mono` pixel  | 2,224,927 | 2,193,095 | 2,195,028 | 2,193,635 | 1,077,185 | 1,016,266 |   993,600 |
| `0` pixel       | 1,052,270 | 1,027,470 | 1,028,853 | 1,028,010 |   726,835 |   696,216 |   832,525 |
| `2_fast` pixel  | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 |   931,810 |   809,891 | 1,032,375 |
| `0_fast` pixel  | 1,052,270 | 1,027,470 | 1,028,853 | 1,028,010 |   726,835 |   696,216 |   832,525 |
| `1_fast` pixel  | 1,209,927 | 1,178,095 | 1,180,028 | 1,178,635 |   829,185 |   768,266 |   928,600 |
| `1_imask` pixel | 1,209,927 | 1,178,095 | 1,180,028 | 1,178,635 |   829,185 |   768,266 |   928,600 |
| `0_imask` pixel | 1,052,270 | 1,027,470 | 1,028,853 | 1,028,010 |   726,835 |   696,216 |   832,525 |
| `2` byte        | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 |   931,810 |   809,891 | 1,032,375 |
| `1` byte        | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 |   931,810 |   809,891 | 1,032,375 |
| `1_mono` byte   | 2,486,552 | 2,400,995 | 2,404,303 | 2,401,535 | 1,592,810 | 1,470,891 | 1,415,375 |
| `0` byte        | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 |   931,810 |   809,891 | 1,032,375 |
| `2_fast` byte   | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 |   931,810 |   809,891 | 1,032,375 |
| `0_fast` byte   | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 |   931,810 |   809,891 | 1,032,375 |
| `1_fast` byte   | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 |   931,810 |   809,891 | 1,032,375 |
| `1_imask` byte  | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 |   931,810 |   809,891 | 1,032,375 |
| `0_imask` byte  | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 |   931,810 |   809,891 | 1,032,375 |

Mutants: the 11 planted bugs of the old walk, and the 3 of the C0 review
that targeted it, were replaced by 25 for the new code, in the same
categories and more: the row OR, the row count, the clean-cell column step,
the row scan count and its saved counter, the DTT cleared as read, the
row's first cell, the Mode-0 padded row, the background cell's BTT entry,
cell index high byte, screen address, line passes, byte columns and both
MONO halves, the frame-without-sprites test, the FTT split, its rest and
its patched tail, the covered cell's index and column, and the IX / AF' /
below-SP hazards (the below-SP one is caught only with interrupts on).

The NOP figures of this section are from the caprice32 timing model of the
profile report (`f80b816`), baseline included (re-measured on `5df2cc3`,
the same figures as the [Baseline](#baseline) table).

Notes for users of the library:

- `jsp_redraw` now uses IY in the background cells of the pixel model in
  Modes 1 and 0 without MONO (the covered path already used it); IX is
  preserved, as before.
- The dirty table is cleared byte by byte as the redraw reads it: a cell an
  interrupt routine marks dirty during a redraw is now kept for the next
  frame, except in the few instructions between reading its DTT byte and
  clearing it.  Marking cells from an interrupt routine remains unsupported
  (the marking is a read-modify-write); no anchor tests it.
- The redraw code is in section `smc_user` (self-modified operands).

Acceptance on the final commit, merged with the anchors of `3ae2418`
(2026-12-14): `make cpc-oracle` (OLD = `467b30b`): `ORACLE: PASS (81000
scenarios, 0 mismatches)`, deepest stack 30 bytes (as at baseline);
`make cpc-oracle-mutants`: `MUTANTS: PASS (117/117 caught, 0 survived,
0 errors)`, the 25 of the walk included; `make cpc-stress`: 18 of 18
`PASS` against the trails of `578ae2b`, unchanged; `make
cpc-stress-layouts` (map-driven): 16 of 18 `PASS`, 3,092 layouts, none
failed (`1_imask` byte and `0_imask` byte not run: the run was stopped
when the reduced acceptance scheme replaced it); `make cpc-tests`: `PASS`
(artifact and clip AE 0); every ZX binary of `make build` and the 16 ZX
tests byte-identical to `5df2cc3`'s; `include/jsp.h` unchanged.

Acceptance on `32ff333` (merged with the tooling of `86e79f9`, 2026-12-14,
reduced scheme): `make cpc-oracle`: `ORACLE: PASS (81000 scenarios, 0
mismatches)`; `make cpc-oracle-mutants`: `MUTANTS: PASS (130/130 caught)`;
`make cpc-stress`: 18 of 18 `PASS`; `make cpc-stress-layouts`: the layouts
of the data the stage adds (`rd_smc_*`, `rd_bg_tail`, `rd_saved_ix`) and of
`_jsp_tile_table`, 15-16 per configuration, `PASS` in the 17 configurations
other than `2` pixel, and the full set on `2` pixel, `PASS` (197 layouts).
The review's 16 mutants: the oracle catches 14; the two survivors put back
the baseline's clearing of the DTT at the end of the redraw, which no
anchor can tell apart because no anchor's interrupt routine marks the DTT.

### Stage C2: covered cells (T6-T9, T14, X3)

`lib/cpc/jsp_covered.asm`, `lib/cpc/jsp_covered_mono.asm` and
`lib/cpc/jsp_frame.asm` rewritten, the row list and the cell dispatch in
`lib/cpc/jsp_redraw.asm`, register entries in `lib/cpc/jsp_draw_imask.asm`
(branch `opt-cpc-c2`, on C1; C1 + C3 merged in before the acceptance).  One
commit per technique, in this order: T9 first (the cell code calls the
kernels with registers from then on), then T7 and T8 (the frame entry the
cell code reads), T6 (built on that entry), X3, T14.  T-states per benchmark
iteration, each technique measured on its own commit with `make
cpc-bench-profile`.

| Technique | What changed |
|-----------|--------------|
| T9 | Every kernel the cell code calls is entered with registers: the MASK2 / LOAD1 register entries that existed, and new ones for IMASK mid, LB and RB (`_JSP_DRAW_IMASK`, `_JSP_DRAW_IMASKLB`, `_JSP_DRAW_IMASKRB`: A = rotation page, HL = graph, BC = destination, DE = left graph for mid).  No `__smallc` argument pushes, no `jsp_current_rottbl_msb` store per call.  The right border goes through the LB entry with the next page (`_JSP_DRAW_x LB_ALT`, D = page + 1), so the RB kernels of MASK2 and LOAD1 have no caller any more. |
| T7 | `jsp_redraw_begin` intersects each sprite's footprint with its clip rectangle once per frame (rows and cell columns, in 8-bit arithmetic as before, cell units in the pixel model); a sprite with nothing visible gets no entry.  `cc_clip_check` and the per-cell clip test are gone. |
| T8 | The 16-byte frame entry is laid out for the cell code, read in sequence (below).  The graph pointer of a sprite row is `gv + row * cs` once per row (`gv = pixels - ypos * (cs >> 3)`), a column adds `rowstride`; the per-cell repeated additions are gone. |
| T6 | The redraw builds, once per dirty row, the list of the frame entries whose visible rows include it (linked through the entry's `+6`, the head an operand patched in `rd_smc_head`, the end the 2-byte marker `rd_list_end`).  A row without entries is drawn by the background loop only; in a row with entries each dirty cell searches the list (`col - cmin < ncols`, 4 instructions per entry) and an uncovered cell takes the inline background blit of C1, a covered one is composited from that point of the list on. |
| X3 | Pixel model: a covered cell composites only the byte columns the sprite covers: the range `lo = max(B0, c0)`, `n = min(COLBYTES - 1 - slot, w - j0) + 1`, found once per cell and sprite, its slots and graph pointers stepped by additions (was: every byte column of the cell tested against the sprite). |
| T14 | `jsp_redraw_begin` is one register pass: the sprite in IY, the registry walk, count, kind and page in the alternate set, the entry written in field order.  No IX, no memory temporaries (the 14 bytes of `rb_*` are gone). |
| M2 pixel | After the merge with C3: the pixel model's Mode 2 (one byte column per cell, `CELLSHIFT` 0: the byte model's geometry) takes the byte model's covered-cell path and frame entry (`dj` at +11), where X3's range set-up only cost time (+1,800 T); the other 16 builds are byte-identical. |

The frame entry (`struct jsp_sprite_frame` keeps its 16 bytes and its
declaration in `jsp.h`; the assembly reads it as bytes):

| Offset | Field                                                                                            |
|-------:|--------------------------------------------------------------------------------------------------|
|     +0 | `rmin`: first visible row                                                                        |
|     +1 | `nrows`: visible rows (rows capped at 24)                                                        |
|     +2 | `gv` (word) = `pixels - ypos * (cs >> 3)`                                                        |
|     +4 | `cmin`: first visible cell column                                                                |
|     +5 | `ncols`: visible cell columns (capped at COLS - 1)                                               |
|     +6 | `next` (word): the row list link, written by the redraw                                          |
|     +8 | `kind`: bit 7 masked (MASK2 / IMASK), bit 6 shifted with a spill column (MONO: and `cols < 128`) |
|     +9 | `rowgraph` (word): `gv + row * cs`, written by the redraw per row                                |
|    +11 | `dj` = `cmin - c0` (byte model, Mode 2 pixel) / `c0` (pixel model, M1 / M0)                      |
|    +12 | `w` = `c1 - c0`                                                                                  |
|    +13 | `page` = `jsp_rottbl / 256 + 2 * xrot - 2`                                                       |
|    +14 | `rowstride` (word) = `(rows + 1) * cs`                                                           |

**Per technique**, mixed workload, T per iteration (gain against the
previous commit) / image, the six configurations of the per-stage runs;
C1 is `opt-cpc-c1` (`32ff333`), the others the commits of this stage
before the merge with C3:

| Config         |                C1 |                         T9 |                       +T7 |                        +T8 |                        +T6 |                        +X3 |                      +T14 |
|----------------|------------------:|---------------------------:|--------------------------:|---------------------------:|---------------------------:|---------------------------:|--------------------------:|
| `2` pixel      | 180,377 / 6,673 B |  176,274 (-4103) / 6,659 B | 174,746 (-1528) / 6,680 B |  167,734 (-7012) / 6,805 B | 149,298 (-18436) / 6,751 B |  151,133 (+1835) / 6,724 B | 148,547 (-2586) / 6,585 B |
| `1` byte       | 248,569 / 7,019 B |  239,984 (-8585) / 6,998 B | 238,475 (-1509) / 7,025 B | 221,226 (-17249) / 7,149 B | 191,105 (-30121) / 7,097 B |     191,105 (+0) / 7,097 B | 188,445 (-2660) / 6,955 B |
| `0` pixel      | 392,428 / 7,602 B | 380,525 (-11903) / 7,588 B | 378,918 (-1607) / 7,614 B | 357,094 (-21824) / 7,739 B | 329,072 (-28022) / 7,683 B | 309,369 (-19703) / 7,656 B | 306,743 (-2626) / 7,516 B |
| `1_mono` pixel | 403,031 / 6,988 B |  394,234 (-8797) / 6,978 B | 393,003 (-1231) / 7,004 B |  390,466 (-2537) / 7,069 B | 370,134 (-20332) / 7,016 B |  364,413 (-5721) / 7,034 B | 361,787 (-2626) / 6,894 B |
| `0_imask` byte | 410,037 / 7,135 B | 393,646 (-16391) / 7,114 B | 388,967 (-4679) / 7,141 B | 355,041 (-33926) / 7,261 B | 301,685 (-53356) / 7,209 B |     301,685 (+0) / 7,209 B | 299,047 (-2638) / 7,059 B |
| `1_fast` pixel | 206,606 / 6,380 B |  201,733 (-4873) / 6,371 B | 200,639 (-1094) / 6,397 B |  196,140 (-4499) / 6,452 B | 174,271 (-21869) / 6,397 B |  166,072 (-8199) / 6,401 B | 163,455 (-2617) / 6,261 B |

All-MASK2 workload, T per iteration, per technique:

| Config         |      C1 |      T9 |     +T7 |     +T8 |     +T6 |     +X3 |    +T14 |
|----------------|--------:|--------:|--------:|--------:|--------:|--------:|--------:|
| `2` pixel      | 192,398 | 188,295 | 186,767 | 179,814 | 161,228 | 163,026 | 160,420 |
| `1` byte       | 270,479 | 261,894 | 260,385 | 243,124 | 212,853 | 212,853 | 210,172 |
| `0` pixel      | 432,479 | 420,576 | 418,969 | 396,941 | 368,768 | 348,734 | 346,087 |
| `1_mono` pixel | 446,359 | 436,960 | 435,729 | 433,302 | 412,819 | 407,098 | 404,451 |
| `0_imask` byte | 441,152 | 424,761 | 420,083 | 386,016 | 332,661 | 332,661 | 330,008 |
| `1_fast` pixel | 222,433 | 217,561 | 216,467 | 211,910 | 189,890 | 181,524 | 178,886 |

NOPs per iteration, mixed / all-MASK2, per technique (caprice32 model):

| Config         |                C1 |                T9 |               +T7 |               +T8 |               +T6 |               +X3 |              +T14 |
|----------------|------------------:|------------------:|------------------:|------------------:|------------------:|------------------:|------------------:|
| `2` pixel      |   52,323 / 55,649 |   51,008 / 54,335 |   50,617 / 53,944 |   48,829 / 52,188 |   42,962 / 46,271 |   43,353 / 46,651 |   42,538 / 45,833 |
| `1` byte       |   71,984 / 78,062 |   69,252 / 75,330 |   68,954 / 75,032 |   64,459 / 70,553 |   54,953 / 60,997 |   54,953 / 60,997 |   54,118 / 60,159 |
| `0` pixel      | 113,489 / 124,374 | 109,607 / 120,492 | 109,196 / 120,081 | 102,946 / 113,808 |  93,463 / 104,275 |   87,923 / 98,636 |   87,098 / 97,808 |
| `1_mono` pixel | 116,606 / 128,592 | 113,832 / 125,657 | 113,527 / 125,352 | 113,055 / 124,916 | 106,856 / 118,667 | 105,106 / 116,917 | 104,281 / 116,089 |
| `0_imask` byte | 118,766 / 127,119 | 113,561 / 121,914 | 112,444 / 120,797 | 103,386 / 111,731 |   86,637 / 94,982 |   86,637 / 94,982 |   85,812 / 94,154 |
| `1_fast` pixel |   60,225 / 64,565 |   58,677 / 63,017 |   58,406 / 62,746 |   57,252 / 61,595 |   50,041 / 54,333 |   47,637 / 51,862 |   46,812 / 51,034 |

**Before and after, every configuration**: `speed-optimization`
`0cbc6f2` (C1 + C3) -> this stage merged with it (`opt-cpc-c2`), T-states
and NOPs per phase-B iteration, full redraw (phase A) and image (the
tables do not change):

| Config          |         B mixed, T | vs C1 + C3 |     B mixed, NOPs |         B MASK2, T |      B MASK2, NOPs |         Full redraw, T |            Image |
|-----------------|-------------------:|-----------:|------------------:|-------------------:|-------------------:|-----------------------:|-----------------:|
| `2` pixel       | 165,212 -> 117,916 |     -28.6% |  47,877 -> 33,788 | 177,234 -> 129,824 |   51,204 -> 37,094 | 1,032,375 -> 1,027,888 | 6,642 -> 6,501 B |
| `1` pixel       | 237,050 -> 188,822 |     -20.3% |  68,485 -> 53,543 | 260,884 -> 212,389 |   74,934 -> 59,935 |     928,600 -> 926,488 | 7,141 -> 7,056 B |
| `1_mono` pixel  | 388,082 -> 346,838 |     -10.6% | 112,220 -> 99,894 | 431,410 -> 389,502 | 124,206 -> 111,703 |     993,600 -> 991,488 | 6,960 -> 6,866 B |
| `0` pixel       | 377,311 -> 291,613 |     -22.7% | 109,056 -> 82,665 | 417,362 -> 330,958 |  119,941 -> 93,376 |     832,525 -> 831,363 | 7,558 -> 7,472 B |
| `2_fast` pixel  |  135,910 -> 98,894 |     -27.2% |  39,433 -> 28,279 | 143,908 -> 106,747 |   41,627 -> 30,440 | 1,032,375 -> 1,027,888 | 5,955 -> 5,755 B |
| `0_fast` pixel  | 301,754 -> 226,752 |     -24.9% |  88,158 -> 64,911 | 333,241 -> 257,506 |   96,790 -> 73,326 |     832,525 -> 831,363 | 6,886 -> 6,766 B |
| `1_fast` pixel  | 191,660 -> 148,510 |     -22.5% |  55,839 -> 42,426 | 207,488 -> 163,940 |   60,179 -> 46,649 |     928,600 -> 926,488 | 6,351 -> 6,232 B |
| `1_imask` pixel | 233,402 -> 185,072 |     -20.7% |  67,392 -> 52,438 | 249,965 -> 201,674 |   71,731 -> 56,812 |     928,600 -> 926,488 | 7,193 -> 7,096 B |
| `0_imask` pixel | 367,407 -> 281,650 |     -23.3% | 106,194 -> 79,803 | 400,367 -> 314,116 |  114,852 -> 88,352 |     832,525 -> 831,363 | 7,303 -> 7,205 B |
| `2` byte        | 152,215 -> 117,916 |     -22.5% |  44,046 -> 33,788 | 164,223 -> 129,824 |   47,373 -> 37,094 | 1,032,375 -> 1,027,888 | 6,559 -> 6,495 B |
| `1` byte        | 234,950 -> 174,815 |     -25.6% |  68,024 -> 50,158 | 256,860 -> 196,542 |   74,101 -> 56,199 | 1,032,375 -> 1,027,888 | 6,978 -> 6,914 B |
| `1_mono` byte   | 385,468 -> 345,023 |     -10.5% | 111,757 -> 99,846 | 427,204 -> 386,095 | 123,478 -> 111,389 | 1,415,375 -> 1,410,888 | 6,838 -> 6,744 B |
| `0` byte        | 401,248 -> 290,310 |     -27.6% | 116,252 -> 83,298 | 439,250 -> 327,945 |  126,762 -> 93,733 | 1,032,375 -> 1,027,888 | 7,277 -> 7,213 B |
| `2_fast` byte   |  126,727 -> 98,894 |     -22.0% |  36,715 -> 28,279 | 134,725 -> 106,747 |   38,909 -> 30,440 | 1,032,375 -> 1,027,888 | 5,877 -> 5,749 B |
| `0_fast` byte   | 334,046 -> 242,248 |     -27.5% |  97,180 -> 69,691 | 365,532 -> 273,338 |  105,812 -> 78,240 | 1,032,375 -> 1,027,888 | 6,630 -> 6,502 B |
| `1_fast` byte   | 195,670 -> 146,045 |     -25.4% |  56,823 -> 41,943 | 211,497 -> 161,643 |   61,163 -> 46,233 | 1,032,375 -> 1,027,888 | 6,213 -> 6,085 B |
| `1_imask` byte  | 231,464 -> 171,225 |     -26.0% |  66,984 -> 49,106 | 246,422 -> 186,305 |   71,058 -> 53,236 | 1,032,375 -> 1,027,888 | 7,035 -> 6,959 B |
| `0_imask` byte  | 391,554 -> 280,556 |     -28.3% | 113,459 -> 80,505 | 422,670 -> 311,517 |  121,812 -> 88,847 | 1,032,375 -> 1,027,888 | 7,027 -> 6,951 B |

The stage gains 20-29% per iteration over C1 + C3 in every configuration
but MONO (10.5%: its cells are dominated by the 1bpp expansion, X5 of
stage C5), and 25-35% over C1 alone (14% in MONO; the C3 merge included).
T6 is most of it (18,000-53,000 T): every uncovered dirty cell (the
trails) now takes C1's inline background blit, and a covered cell no
longer sweeps the frame's sprites.  T8 (2,500-34,000 T) and T9
(4,100-16,400 T) come next, then X3 in M1 / M0 pixel (5,700-19,700 T;
in M2 pixel it cost 1,800 T; the last commit, which sends M2 pixel down
the byte model's path, takes `2` pixel from 133,383 to 117,916 T and
`2_fast` pixel from 106,932 to 98,894 T) and T14
(2,600 T); T7 gains 1,100-4,700 T in the benchmark, which has no clip
rectangles.  The image is smaller: 64-119 bytes under C1's in the six
configurations measured per technique, 64-200 under C1 + C3's after the
merge.  The plan's estimate for stages C1-C4 together was 80,000-100,000 T
in Mode 2; after C1-C3 the measurement is 117,916 T in Mode 2 (pixel and
byte) and 98,894 T in `2_fast`.

Oracle and mutants for this stage:

- The covered-cell and frame mutants of the old code (45) were replaced by
  86 for the new code: the row list (link, end marker, the
  per-row mode and the patched tails, the first-cell index), the cell search
  (`col - cmin < ncols`, the end marker), X3 (lo, slot, j0, n, the 8-bit
  steps of the slot and graph pointers), the byte model's left / mid / right
  dispatch and its repeated additions, FAST and IMASK kernels, MONO (spill
  column, tile halves, ranges), the frame pass (clip folds at both edges and
  their empty cases, the row and column caps, the 8-bit wraps of `r0 + rows`,
  `c0 + w` and MONO's `2 * cols`, kind, page, gv, rowstride) and the IX,
  AF' and below-SP contracts.  The blit mutants moved to MONO, the only
  caller of `jsp_draw_screen_tile_saddr` left; the RB-kernel mutants were
  dropped (no caller since T9); `k-mask2-aligned` moved to MONO (the only
  path that still reaches the kernels' aligned redirect).
- The oracle's generator reaches the new 8-bit edges on every seed: half of
  the `huge` kind's sprites put `c0 + w` back into `c0`'s cell (MONO: a
  `2 * cols` that wraps), on screen, with dense dirt; `clipdegen` and
  `clipall` draw empty clips at row 0 / column 0 that span the other axis.
  A chain round parks every sprite now and then (a redraw without frame
  entries after one with them).  `cpc-oracle-mutants` goes round the
  harness layouts with a stride, so that each scenario kind meets the
  layouts of every data object (the redraw's labels in `smc_user` are most
  of the layouts, and a short plan used to give `cc_scratch`'s only to
  chain and defer scenarios).

Notes for users of the library:

- `jsp_redraw` now uses the alternate registers (BC', DE', HL') in the
  frame pass and the row list, on every redraw with a registered sprite;
  IX is preserved, AF' too.  Before C2 only some kernels touched the
  alternate set, and the FAST builds (NR kernels only) never did: a FAST
  program that left the CPC firmware's interrupt handler running during
  redraws worked by accident and now breaks.  An interrupt routine that
  relies on the alternate set must not run during a redraw.
- A sprite whose footprint wraps the 8-bit column arithmetic (`c0 + w` past
  255, a MONO sprite 128 columns or wider) is drawn as before (byte for
  byte, as the oracle checks), which is not the sprite's full width.

Not used any more (candidates for C4 / T15, not removed here):
`lib/cpc/jsp_draw_mask2rb.asm` and `lib/cpc/jsp_draw_load1rb.asm` (no
caller since T9), the `__smallc` entries of the MASK2 / LOAD1 / IMASK
kernels and `jsp_current_rottbl_msb` (the redraw passes the page in A),
`jsp_cc_row_active` (32 bytes of bss, declared in `jsp.h`); and
`jsp_draw_screen_tile_saddr` is used by MONO only.

Acceptance on the final commit (`4687468`, `speed-optimization` `0cbc6f2`
merged; the oracle tools of `13e112d`, the same library binaries in every
configuration but `2` and `2_fast` pixel, which were run again):

- `make cpc-oracle` (OLD = `467b30b`, `--n 60`, registry sizes 16, 1, 20):
  `ORACLE: PASS` on `13e112d`, 103,680 scenarios, 0 mismatches, 248-256
  map-driven layouts per configuration; `2` and `2_fast` pixel again on
  `4687468`: 11,520 scenarios, 0 mismatches.  Deepest stack use 28 bytes
  (C1: 30).  The redraw takes 0.41-0.66 of the baseline's T in the oracle's
  scenarios.
- `make cpc-oracle-mutants`: `PASS (190/190 caught)`.
- `make cpc-stress`: 18/18 `PASS` on `b4f7f09` (the library of `13e112d`),
  `2` and `2_fast` pixel again on `4687468`; trails unchanged.
- `make cpc-stress-layouts`: the layouts of the objects this stage adds or
  moves (`_jsp_frame_sprites`, `cc_scratch`, `rd_row_cell`, `rd_saved_ix`,
  the covered cells' and MONO's variables), from each configuration's own
  map: 17/17 `PASS` on `b4f7f09` (33-102 layouts each; `2_fast` pixel
  again on `4687468`, 41 layouts); the full set on `2` pixel:
  `PASS` (243 layouts, on `4687468`).
- `make cpc-tests` (cap32, on `4687468`): `PASS` (artifact and clip AE 0).
- `include/jsp.h` unchanged; the 21 ZX binaries (`main.tap`, the 16
  regression taps, the 4 demos) of `b4f7f09` byte-identical to
  `speed-optimization` `0cbc6f2`'s (no file outside `lib/cpc`, `tools/`
  and `doc/` changed after it).

### Stage C3: deferred operations (T12, X6, T13, T13b)

All in `lib/cpc/jsp_sprite_defer.asm` (branch `opt-cpc-c3`), plus a layout
check in `lib/jsp_data.c`.  One commit per technique, each measured with
`make cpc-bench-all` on its own commit (T-states per benchmark iteration).
`jsp_rowcolindex.asm` is unchanged: the dirty marking no longer calls it, its
other callers (`lib/jsp_dtt.asm`, `lib/jsp_ftt.asm`, `lib/cpc/jsp_screen.asm`)
see the same routine.

| Technique | What changed |
|-----------|--------------|
| T12 | `mark_rect_core` marks a rectangle by row masks: first-byte mask, last-byte mask (from a 9-entry `0xFF << i` table) and `0xFF` between, built once and ORed into each row (1, 2 or more bytes per row; the row step is `+ROWBYTES`), instead of a shifted bit per cell; inputs in registers. |
| X6 | The DTT row of the first cell is `r0 * ROWBYTES` by shift-and-add (10, 5 or 3) instead of `jsp_rowcolindex_dtt`'s repeated addition (pixel model only; the byte model already had the shift-and-add). |
| T13 | Draw/move/park work in A, BC, DE, HL: no memory variables (the 15 bytes of `defer_*`/`mr_*` are gone), no IX or IY; the position is reduced to its first byte column (`low byte of xpos >> PPB_SHIFT`) once; the C `jsp_register_sprite` is called only when the `registered` flag is clear, and last (it neither reads nor changes what the marking uses), so no registers have to be saved around it. |
| T13b | A move that keeps the cell footprint (same `ypos >> 3`, same y alignment class, same first and last cell column) marks it once instead of twice.  In the pixel model (M1, M0) "same first cell column" is tested on xpos bits `3..PPB+7`, and the last cell column is the same when the first byte column is, or when the width is a whole number of cells. |

The set of cells marked is unchanged in every configuration (the extra
shift-spill column, the old position unclipped, the pixel model's over-mark
by one cell, the 8-bit wrap of `c0 + W` and `r0 + rows`, `xpos` past column
255 wrapping): the oracle compares the DTT after every deferred operation and
the stress trails pin the redrawn cells.

**Before and after, every configuration** (baseline `467b30b` -> stage C3,
T-states and NOPs per phase-B iteration, NOPs with the caprice32 timing
model of `f80b816`'s `tools/cpc-profile-report.py`, recomputed from the
hotspot files of the same runs, the baseline from a run of `5df2cc3`; "deferred ops" is the
`jsp_sprite_defer` + `jsp_rowcolindex` modules of the mixed profile, 10
footprints per iteration; image = benchmark program, tables unchanged):

| Config          |         B mixed, T |      B mixed, NOPs |         B MASK2, T |      B MASK2, NOPs | Deferred ops, T |            Image |     Image + tables |
|-----------------|-------------------:|-------------------:|-------------------:|-------------------:|----------------:|-----------------:|-------------------:|
| `2` pixel       | 223,930 -> 208,765 |   65,193 -> 60,747 | 235,951 -> 220,786 |   68,519 -> 64,074 | 21,732 -> 6,937 | 6,685 -> 6,654 B | 16,769 -> 16,738 B |
| `1` pixel       | 282,266 -> 267,320 |   81,840 -> 77,454 | 306,099 -> 291,154 |   88,289 -> 83,904 | 21,718 -> 7,143 | 7,182 -> 7,153 B | 11,968 -> 11,939 B |
| `1_mono` pixel  | 433,301 -> 418,351 | 125,575 -> 121,189 | 476,629 -> 461,679 | 137,561 -> 133,174 | 21,758 -> 7,178 | 7,027 -> 6,999 B | 11,813 -> 11,785 B |
| `0` pixel       | 424,305 -> 409,188 | 122,943 -> 118,510 | 464,356 -> 449,238 | 133,828 -> 129,395 | 21,780 -> 7,032 | 7,663 -> 7,619 B |   9,825 -> 9,781 B |
| `2_fast` pixel  | 194,627 -> 179,463 |   56,749 -> 52,303 | 202,624 -> 187,461 |   58,943 -> 54,497 | 21,732 -> 6,938 | 5,998 -> 5,967 B | 12,498 -> 12,467 B |
| `0_fast` pixel  | 348,748 -> 333,631 |  102,046 -> 97,613 | 380,235 -> 365,118 | 110,678 -> 106,245 | 21,780 -> 7,032 | 6,991 -> 6,947 B |   8,641 -> 8,597 B |
| `1_fast` pixel  | 236,876 -> 221,930 |   69,194 -> 64,808 | 252,703 -> 237,758 |   73,534 -> 69,148 | 21,718 -> 7,143 | 6,392 -> 6,363 B |   9,642 -> 9,613 B |
| `1_imask` pixel | 278,618 -> 263,672 |   80,746 -> 76,361 | 295,181 -> 280,235 |   85,085 -> 80,700 | 21,718 -> 7,142 | 7,234 -> 7,205 B | 12,276 -> 12,247 B |
| `0_imask` pixel | 414,401 -> 399,284 | 120,081 -> 115,648 | 447,361 -> 432,244 | 128,740 -> 124,307 | 21,780 -> 7,032 | 7,408 -> 7,364 B |   9,826 -> 9,782 B |
| `2` byte        | 207,379 -> 195,768 |   60,317 -> 56,916 | 219,387 -> 207,776 |   63,643 -> 60,243 | 18,179 -> 6,938 | 6,600 -> 6,571 B | 16,684 -> 16,655 B |
| `1` byte        | 301,139 -> 287,518 |   87,539 -> 83,579 | 323,048 -> 309,428 |   93,617 -> 89,657 | 20,913 -> 7,663 | 7,031 -> 6,990 B | 15,067 -> 15,026 B |
| `1_mono` byte   | 451,661 -> 438,037 | 131,274 -> 127,313 | 493,397 -> 479,773 | 142,994 -> 139,033 | 20,953 -> 7,700 | 6,890 -> 6,849 B | 14,926 -> 14,885 B |
| `0` byte        | 489,621 -> 471,138 | 142,272 -> 136,965 | 527,623 -> 509,140 | 152,783 -> 147,476 | 26,491 -> 8,378 | 7,397 -> 7,289 B | 14,409 -> 14,301 B |
| `2_fast` byte   | 181,892 -> 170,280 |   52,986 -> 49,585 | 189,889 -> 178,277 |   55,180 -> 51,779 | 18,179 -> 6,937 | 5,918 -> 5,889 B | 12,418 -> 12,389 B |
| `0_fast` byte   | 422,418 -> 403,936 | 123,200 -> 117,894 | 453,905 -> 435,423 | 131,833 -> 126,526 | 26,491 -> 8,378 | 6,750 -> 6,642 B | 13,250 -> 13,142 B |
| `1_fast` byte   | 261,859 -> 248,239 |   76,338 -> 72,378 | 277,687 -> 264,066 |   80,678 -> 76,718 | 20,913 -> 7,663 | 6,266 -> 6,225 B | 12,766 -> 12,725 B |
| `1_imask` byte  | 297,653 -> 284,034 |   86,500 -> 82,540 | 312,610 -> 298,991 |   90,573 -> 86,613 | 20,913 -> 7,663 | 7,088 -> 7,047 B | 15,380 -> 15,339 B |
| `0_imask` byte  | 479,927 -> 461,444 | 139,480 -> 134,173 | 511,042 -> 492,560 | 147,833 -> 142,526 | 26,491 -> 8,378 | 7,147 -> 7,039 B | 14,415 -> 14,307 B |

The module went from 18,200-26,500 T to 6,900-8,400 T per iteration (the
plan's estimate was 7,000-10,000 T): a sprite move from 3,600-5,300 T to
1,400-1,700 T.  The image is 28-108 bytes smaller in every configuration
(the 15 bytes of variables are gone; the code is smaller despite the 9-byte
mask table).

**Per technique**, mixed workload, T per iteration (gain against the
previous commit) / image; each column is `make cpc-bench-all` on that commit:

| Config          |          baseline |                        T12 |                        X6 |                       T13 |                     T13b |      T13b in M0 byte out |
|-----------------|------------------:|---------------------------:|--------------------------:|--------------------------:|-------------------------:|-------------------------:|
| `2` pixel       | 223,930 / 6,685 B |  216,750 (-7180) / 6,720 B | 213,307 (-3443) / 6,726 B | 209,616 (-3691) / 6,591 B | 208,765 (-852) / 6,654 B |   208,765 (+0) / 6,654 B |
| `1` pixel       | 282,266 / 7,182 B |  275,091 (-7175) / 7,217 B | 271,608 (-3483) / 7,222 B | 267,998 (-3610) / 7,081 B | 267,320 (-678) / 7,153 B |   267,320 (+0) / 7,153 B |
| `1_mono` pixel  | 433,301 / 7,027 B |  426,127 (-7174) / 7,062 B | 422,644 (-3483) / 7,067 B | 419,031 (-3612) / 6,926 B | 418,351 (-680) / 6,999 B |   418,351 (+0) / 6,999 B |
| `0` pixel       | 424,305 / 7,663 B |  417,054 (-7251) / 7,696 B | 413,531 (-3523) / 7,700 B | 409,920 (-3611) / 7,551 B | 409,188 (-733) / 7,619 B |   409,188 (+0) / 7,619 B |
| `2_fast` pixel  | 194,627 / 5,998 B |  187,448 (-7179) / 6,033 B | 184,005 (-3443) / 6,039 B | 180,315 (-3690) / 5,904 B | 179,463 (-852) / 5,967 B |   179,463 (+0) / 5,967 B |
| `0_fast` pixel  | 348,748 / 6,991 B |  341,498 (-7250) / 7,024 B | 337,974 (-3523) / 7,028 B | 334,364 (-3610) / 6,879 B | 333,631 (-734) / 6,947 B |   333,631 (+0) / 6,947 B |
| `1_fast` pixel  | 236,876 / 6,392 B |  229,701 (-7175) / 6,427 B | 226,218 (-3483) / 6,432 B | 222,608 (-3610) / 6,291 B | 221,930 (-678) / 6,363 B |   221,930 (+0) / 6,363 B |
| `1_imask` pixel | 278,618 / 7,234 B |  271,444 (-7174) / 7,269 B | 267,961 (-3483) / 7,274 B | 264,351 (-3610) / 7,133 B | 263,672 (-678) / 7,205 B |   263,672 (+0) / 7,205 B |
| `0_imask` pixel | 414,401 / 7,408 B |  407,150 (-7250) / 7,441 B | 403,627 (-3523) / 7,445 B | 400,017 (-3610) / 7,296 B | 399,284 (-734) / 7,364 B |   399,284 (+0) / 7,364 B |
| `2` byte        | 207,379 / 6,600 B |  199,790 (-7589) / 6,631 B |    199,790 (+0) / 6,631 B | 196,620 (-3170) / 6,508 B | 195,768 (-852) / 6,571 B |   195,768 (+0) / 6,571 B |
| `1` byte        | 301,139 / 7,031 B | 290,977 (-10162) / 7,062 B |    290,977 (+0) / 7,062 B | 287,807 (-3170) / 6,931 B | 287,518 (-289) / 6,990 B |   287,518 (+0) / 6,990 B |
| `1_mono` byte   | 451,661 / 6,890 B | 441,499 (-10162) / 6,921 B |    441,499 (+0) / 6,921 B | 438,329 (-3170) / 6,790 B | 438,037 (-292) / 6,849 B |   438,037 (+0) / 6,849 B |
| `0` byte        | 489,621 / 7,397 B | 474,308 (-15313) / 7,428 B |    474,308 (+0) / 7,428 B | 471,138 (-3170) / 7,289 B | 471,479 (+341) / 7,344 B | 471,138 (-341) / 7,289 B |
| `2_fast` byte   | 181,892 / 5,918 B |  174,302 (-7590) / 5,949 B |    174,302 (+0) / 5,949 B | 171,131 (-3171) / 5,826 B | 170,280 (-852) / 5,889 B |   170,280 (+0) / 5,889 B |
| `0_fast` byte   | 422,418 / 6,750 B | 407,106 (-15312) / 6,781 B |    407,106 (+0) / 6,781 B | 403,936 (-3170) / 6,642 B | 404,277 (+341) / 6,697 B | 403,936 (-341) / 6,642 B |
| `1_fast` byte   | 261,859 / 6,266 B | 251,698 (-10161) / 6,297 B |    251,698 (+0) / 6,297 B | 248,528 (-3170) / 6,166 B | 248,239 (-289) / 6,225 B |   248,239 (+0) / 6,225 B |
| `1_imask` byte  | 297,653 / 7,088 B | 287,492 (-10161) / 7,119 B |    287,492 (+0) / 7,119 B | 284,322 (-3170) / 6,988 B | 284,034 (-288) / 7,047 B |   284,034 (+0) / 7,047 B |
| `0_imask` byte  | 479,927 / 7,147 B | 464,614 (-15313) / 7,178 B |    464,614 (+0) / 7,178 B | 461,444 (-3170) / 7,039 B | 461,784 (+340) / 7,094 B | 461,444 (-340) / 7,039 B |


All-MASK2 workload, T per iteration per technique:

| Config          | baseline |     T12 |      X6 |     T13 |    T13b |   final |
|-----------------|---------:|--------:|--------:|--------:|--------:|--------:|
| `2` pixel       |  235,951 | 228,772 | 225,328 | 221,638 | 220,786 | 220,786 |
| `1` pixel       |  306,099 | 298,925 | 295,442 | 291,832 | 291,154 | 291,154 |
| `1_mono` pixel  |  476,629 | 469,455 | 465,972 | 462,360 | 461,679 | 461,679 |
| `0` pixel       |  464,356 | 457,105 | 453,582 | 449,971 | 449,238 | 449,238 |
| `2_fast` pixel  |  202,624 | 195,446 | 192,002 | 188,312 | 187,461 | 187,461 |
| `0_fast` pixel  |  380,235 | 372,984 | 369,461 | 365,851 | 365,118 | 365,118 |
| `1_fast` pixel  |  252,703 | 245,529 | 242,046 | 238,436 | 237,758 | 237,758 |
| `1_imask` pixel |  295,181 | 288,006 | 284,523 | 280,913 | 280,235 | 280,235 |
| `0_imask` pixel |  447,361 | 440,111 | 436,588 | 432,978 | 432,244 | 432,244 |
| `2` byte        |  219,387 | 211,798 | 211,798 | 208,628 | 207,776 | 207,776 |
| `1` byte        |  323,048 | 312,887 | 312,887 | 309,717 | 309,428 | 309,428 |
| `1_mono` byte   |  493,397 | 483,235 | 483,235 | 480,065 | 479,773 | 479,773 |
| `0` byte        |  527,623 | 512,310 | 512,310 | 509,140 | 509,481 | 509,140 |
| `2_fast` byte   |  189,889 | 182,300 | 182,300 | 179,129 | 178,277 | 178,277 |
| `0_fast` byte   |  453,905 | 438,593 | 438,593 | 435,423 | 435,764 | 435,423 |
| `1_fast` byte   |  277,687 | 267,525 | 267,525 | 264,355 | 264,066 | 264,066 |
| `1_imask` byte  |  312,610 | 302,449 | 302,449 | 299,279 | 298,991 | 298,991 |
| `0_imask` byte  |  511,042 | 495,730 | 495,730 | 492,560 | 492,900 | 492,560 |

NOPs per iteration, mixed / all-MASK2, per technique (caprice32 model of
`f80b816`, from the same runs' hotspot files):

| Config          |          baseline |               T12 |                X6 |               T13 |              T13b |             final |
|-----------------|------------------:|------------------:|------------------:|------------------:|------------------:|------------------:|
| `2` pixel       |   65,193 / 68,519 |   63,080 / 66,406 |   62,055 / 65,381 |   60,985 / 64,311 |   60,747 / 64,074 |   60,747 / 64,074 |
| `1` pixel       |   81,840 / 88,289 |   79,728 / 86,178 |   78,693 / 85,143 |   77,643 / 84,093 |   77,454 / 83,904 |   77,454 / 83,904 |
| `1_mono` pixel  | 125,575 / 137,561 | 123,464 / 135,450 | 122,429 / 134,415 | 121,379 / 133,365 | 121,189 / 133,174 | 121,189 / 133,174 |
| `0` pixel       | 122,943 / 133,828 | 120,809 / 131,693 | 119,764 / 130,648 | 118,714 / 129,598 | 118,510 / 129,395 | 118,510 / 129,395 |
| `2_fast` pixel  |   56,749 / 58,943 |   54,636 / 56,830 |   53,611 / 55,805 |   52,541 / 54,735 |   52,303 / 54,497 |   52,303 / 54,497 |
| `0_fast` pixel  | 102,046 / 110,678 |  99,911 / 108,543 |  98,866 / 107,498 |  97,816 / 106,448 |  97,613 / 106,245 |  97,613 / 106,245 |
| `1_fast` pixel  |   69,194 / 73,534 |   67,082 / 71,422 |   66,048 / 70,388 |   64,998 / 69,338 |   64,808 / 69,148 |   64,808 / 69,148 |
| `1_imask` pixel |   80,746 / 85,085 |   78,635 / 82,974 |   77,600 / 81,939 |   76,550 / 80,889 |   76,361 / 80,700 |   76,361 / 80,700 |
| `0_imask` pixel | 120,081 / 128,740 | 117,946 / 126,605 | 116,901 / 125,560 | 115,851 / 124,510 | 115,648 / 124,307 | 115,648 / 124,307 |
| `2` byte        |   60,317 / 63,643 |   58,064 / 61,390 |   58,064 / 61,390 |   57,154 / 60,480 |   56,916 / 60,243 |   56,916 / 60,243 |
| `1` byte        |   87,539 / 93,617 |   84,571 / 90,649 |   84,571 / 90,649 |   83,661 / 89,739 |   83,579 / 89,657 |   83,579 / 89,657 |
| `1_mono` byte   | 131,274 / 142,994 | 128,306 / 140,026 | 128,306 / 140,026 | 127,396 / 139,116 | 127,313 / 139,033 | 127,313 / 139,033 |
| `0` byte        | 142,272 / 152,783 | 137,875 / 148,386 | 137,875 / 148,386 | 136,965 / 147,476 | 137,057 / 147,567 | 136,965 / 147,476 |
| `2_fast` byte   |   52,986 / 55,180 |   50,733 / 52,927 |   50,733 / 52,927 |   49,823 / 52,017 |   49,585 / 51,779 |   49,585 / 51,779 |
| `0_fast` byte   | 123,200 / 131,833 | 118,804 / 127,436 | 118,804 / 127,436 | 117,894 / 126,526 | 117,985 / 126,617 | 117,894 / 126,526 |
| `1_fast` byte   |   76,338 / 80,678 |   73,370 / 77,711 |   73,370 / 77,711 |   72,460 / 76,801 |   72,378 / 76,718 |   72,378 / 76,718 |
| `1_imask` byte  |   86,500 / 90,573 |   83,532 / 87,606 |   83,532 / 87,606 |   82,622 / 86,696 |   82,540 / 86,613 |   82,540 / 86,613 |
| `0_imask` byte  | 139,480 / 147,833 | 135,083 / 143,436 | 135,083 / 143,436 | 134,173 / 142,526 | 134,264 / 142,617 | 134,173 / 142,526 |

The last column takes T13b out again in the byte model's Mode 0 (`0`, `0_fast`,
`0_imask` byte): there a cell is 2 pixels wide, a benchmark sprite (2-3
pixels per frame) never keeps its footprint, and the test cost 340 T per
iteration and 55 bytes.  Elsewhere T13b gains 290 T (byte model Mode 1, where
a cell is 4 pixels) to 850 T (Mode 2) for 59-73 bytes.

Tried and left out:

| Variant | Configs | Result | Why not |
|---------|---------|--------|---------|
| T13b in the byte model's Mode 0 | `0`, `0_fast`, `0_imask` byte | +340 T, +55 B | a move of 2 pixels or more always changes the footprint |
| T13b tested on the first byte column only (xpos bits `PPB..PPB+7`), not on the cell columns | `1`, `0`, `1_mono` pixel | 267,723 / 410,262 / 418,754 T against 267,320 / 409,188 / 418,351 T, 13-14 bytes less | in the pixel model a byte column is 4 or 2 pixels: the cell test keeps 400-1,100 T more |

Notes for users of the library (as on the ZX):

- Stack (by code reading: the oracle's harness pushes the arguments and the
  return address itself, so it cannot see depths under 8 bytes): draw/move/park
  write at most 6 bytes below the stack pointer the caller had before it
  pushed the arguments (`push hl` + `call mark_fp` from the return address),
  as did the baseline in every configuration (`push ix` + `call
  mark_footprint` + `push de` for a clip, or `call jsp_rowcolindex_dtt` in the
  pixel model).  The C `jsp_register_sprite` (first draw/move of a sprite, or
  any while the registry is full) is called 6 bytes down, plus its own use;
  the baseline called it 4 bytes down.
- The module has no variables, but it is not safe to call from an interrupt
  routine: marking is read-modify-write on the dirty table, as before.
- The DTT must lie inside one 256-byte page (true of the CPC layout,
  `0xA100`; `lib/jsp_data.c` now stops the build otherwise).

Oracle and mutants for this stage: the deferred-operation plan gained the
kinds `samefp` (4n: sprites from cell boundaries, y aligned 70% of the time;
mostly moves of an active sprite, half of the small ones inside the same
cell column, y kept or moved up 1-7 from an aligned y, or x moved by a
multiple of 256 pixels with one of the two positions on the screen, so that
the footprint stays or just changes), `aligned`, `huge` and `wide` (n each).
The 19 baseline mutants of `jsp_sprite_defer.asm`, `dtt-index-b` and the
C0 review's 5 deferred-op mutants (`jsp_rowcolindex_dtt` is no longer reached
by the oracle) were replaced by 46 for the new code: clamps, empty tests,
mask table and masks (first, last, last-entry offset), row steps of the 1-,
2- and many-byte loops, the row index of both models, the c0 byte and its
`and`, aligned r1, c1 width, MONO doubling, cell shift, xpos shift, the clip
(r1, c0, c1), the clip pointer, move/draw/uninitialized flags, every T13b
condition, the register call, return values, xpos stores, park (flag, a
dropped clip init), IX, AF' and data below SP under interrupts.

Acceptance (final state `ee2eac3`, anchors of `opt-cpc` `86e79f9` merged):

- `make cpc-oracle`: `ORACLE: PASS (103680 scenarios, 0 mismatches)`, 16-54
  map-driven harness layouts per configuration, deepest stack 30 bytes (as at
  the baseline).
- `make cpc-oracle-mutants`: `PASS (140/140 caught)` (the fix verifier's three
  deferred-op mutants rewritten for the new code: an entry register deciding
  move/draw, AF' carrying it, clip c1 one too low).
- `make cpc-stress`: 18/18 `PASS`; `make cpc-stress-layouts`: 18/18 `PASS`
  (47-100 layouts each, on `3ae2418`'s generator) plus the `_jsp_tile_table`
  layouts of `86e79f9`'s generator from this library's own maps (2 per
  configuration), 18/18 `PASS`; trails unchanged.
- `make cpc-tests` (cap32): `PASS`.
- `include/jsp.h` unchanged; the 21 ZX binaries (`main.tap`, the 16
  regression taps, the 4 demos) byte-identical to `5df2cc3`'s.
- Image smaller than the baseline in every configuration, tables unchanged.

### Stage C4: direct-to-screen kernels, BAT dropped, memory recovery (T10, X1, T15)

Branch `opt-cpc-c4`, on C2 (`4687468`, its final head `e95d1a6` merged).
One commit per technique (T15 in two), each measured with `make
cpc-bench-all` on its own commit, from C2's figures (the "C2" column, the
same library as `4687468`):

| Commit | Technique | What changed |
|--------|-----------|--------------|
| `c9bbca6` | T10 | A dirty cell one sprite covers is drawn straight to the screen.  After the first covering entry of the row list, the sprite loop looks for a second one (`cc_second`, `lib/cpc/jsp_covered.asm`); with none, `dc_single` (`lib/cpc/jsp_draw_direct.asm`, new) draws it with unrolled screen kernels: each byte reads the background from the BTT tile (MASK2 / IMASK; LOAD1 never reads it), is composited, and is written to the screen once, the screen pointer stepped `+0x800` per line (`ld a,b` / `add a,8` / `ld b,a`).  Kernels of the build's set only: LOAD1 + MASK2 in Modes 2, 1, 0 (no rotation, border, middle: 6), LOAD1 + IMASK in the `_imask` modes (6), LOAD1 + MASK2 no rotation in FAST (2).  The byte model (and Mode 2 pixel) jumps into the kernel, whose tail goes back to the sprite loop; the pixel model (M1, M0) copies the tile's byte columns before and after the sprite's range and calls a kernel per byte column of the range.  Cells with two or more sprites keep the scratch; MONO keeps the scratch for every cell (below). |
| `bd04cb5` | X1 | The BAT dropped on the CPC, as the plan's X1 says: `jsp_bat` (its definition in `lib/jsp_data.c`, the declaration in `include/jsp.h`, `jsp_init_bat` and its call in `lib/jsp_init.c`, the writes of `jsp_tile_put` and `jsp_clear_rect` in `lib/jsp_tiles.c`) inside `#ifdef JSP_TARGET_ZX`; `jsp_clear_rect` with `JSP_RFLAG_COLOUR` alone still marks its cells dirty; the stack at `0xA000` (`REGISTER_SP` in `CPC_CFLAGS`, `TAR__register_sp` in `tests/cpc/ticks_crt0.asm`); the oracle harness and `cpco.py` without the BAT, the host tile test without its `jsp_bat`, `doc/CPC-USAGE.md` with the new build line and memory map. |
| `bfdb796` | T15 (dead code) | Deleted: `lib/cpc/jsp_draw_mask2rb.asm` and `lib/cpc/jsp_draw_load1rb.asm` (no caller since C2's T9; checked: no reference in `lib/`, `tests/`, `tools/`, `demos/` other than `include/jsp.h`'s prototypes), the `__smallc` entries of every kernel (`jsp_draw_mask2`, `_mask2nr`, `_mask2lb`, `_load1`, `_load1nr`, `_load1lb`, `_imask`, `_imasknr`, `_imasklb`, `_imaskrb`: nothing calls them), the non-`_ALT` LB register entries, `jsp_current_rottbl_msb` (only those entries read it), the x-aligned redirects at the top of the rotating kernels (the redraw calls them for rotated sprites only; kept in MONO, which calls the middle kernels for any sprite), and the storage of `jsp_cc_row_active` (`lib/jsp_composite.c`; nothing uses it since C2). |
| `74b4ae2` | tools | The C2 review's blind spot: `jsp_frame_sprites`' boundary after 1 .. 32 bytes in the oracle's layouts and the stress-layout sweep; the mutant of the `cc_more` skip path (and MONO's); the oracle and mutant tools delete their build trees (below). |
| `6937046` | T15 (scratch kernels) | The scratch kernels only serve cells with two or more sprites (and MONO), so they are made small: a border column is the middle kernel next to a dummy column (`cc_dummy_m2`: (0xFF, 0) pairs, `cc_dummy_0`: zeros; the left border is (this, dummy), the right border (dummy, the last column)), which draws what the border kernels drew because every CPC rotation page pair has CARRY(p, 0xFF) = ~IN(p, 0xFF) and IN(p, 0) = CARRY(p, 0) = 0 (a rotation moves each pixel either into the byte or out of it); `lib/cpc/jsp_draw_mask2lb.asm`, `lib/cpc/jsp_draw_load1lb.asm` and the IMASK LB / RB kernels deleted.  The MASK2, LOAD1 and IMASK middle kernels and the MASK2 and IMASK x-aligned ones are loops of 8 lines outside MONO (MONO keeps them unrolled: it composites every covered cell in the scratch). |
| `823925f` | `include/jsp.h` | The stale CPC-only declarations gone (user decision 2026-12-14): the `__smallc` kernel prototypes (`jsp_draw_mask2` ... `jsp_draw_load1rb`), `jsp_current_rottbl_msb`, `jsp_cc_row_active`, `jsp_redraw_covered_cell`; the CPC `struct jsp_sprite_frame` with its real fields (those of `lib/cpc/jsp_frame.asm`, still 16 bytes), whose size and offsets `lib/jsp_composite.c` now asserts at compile time; the tools' references to the two removed symbols marked as the OLD library's. |
| `12e1f35` | merge | `speed-optimization` merged in: the C2 review's corrections of this document (STATUS, the alternate-register contract) and `DEMO_N_mask2_25 = 7`, which the ZX identity check's reference taps were built with. |
| `d12fafc` | tools | Mutant fixes from the acceptance run (below). |
| `db5411b` | tests | The stress program's arena one page up, `0x6300-0x9700` (was `0x6200-0x9600`; `tests/cpc/test_cpc_stress.c`, the overlap check of `tools/cpc-stress.sh`): `0` pixel's program ends at `0x6159`, and the stress-layout pads of 167 bytes and more pushed it into the arena (`FAIL - the program (to 0x6201) overlaps the arena`).  A whole page keeps every page offset of the arena's pieces and its PRNG bytes, so the scenario is the same: all 18 trails pass unchanged.  The other configurations end at `0x5FD7` or lower. |
| `5901a9e` | tools | The C4 review's finding: `cc_second`'s three 8-bit-step mutants, which `d12fafc` had dropped, back and killed by a fixed scenario at registry 20 (below). |
| `72bdefc` | docs | `README.md` and `doc/ENGINE.md`: the CPC memory map after X1 (block `0xA000-0xBFFF`, no BAT, `REGISTER_SP=0xA000`). |

**B mixed, T per iteration** (gain against the previous commit; last
column against C2):

| Config          |      C2 |               T10 |            X1 |      T15 dead |      T15 kernels |  vs C2 |
|-----------------|--------:|------------------:|--------------:|--------------:|-----------------:|-------:|
| `2` pixel       | 117,916 |  97,264 (-20,652) |   97,255 (-9) |   97,259 (+4) |    97,748 (+489) | -17.1% |
| `1` pixel       | 188,822 | 154,046 (-34,776) |  154,046 (+0) | 154,017 (-29) | 155,041 (+1,024) | -17.9% |
| `1_mono` pixel  | 346,838 |      346,838 (+0) |  346,835 (-3) |  346,828 (-7) |     346,829 (+1) |  -0.0% |
| `0` pixel       | 291,613 | 234,596 (-57,017) | 234,584 (-12) | 234,506 (-78) | 237,285 (+2,779) | -18.6% |
| `2_fast` pixel  |  98,894 |  83,224 (-15,670) |   83,215 (-9) |   83,212 (-3) |     83,263 (+51) | -15.8% |
| `0_fast` pixel  | 226,752 | 178,606 (-48,146) | 178,616 (+10) |  178,616 (+0) |   179,141 (+525) | -21.0% |
| `1_fast` pixel  | 148,510 | 122,690 (-25,820) |  122,690 (+0) |  122,690 (+0) |    122,770 (+80) | -17.3% |
| `1_imask` pixel | 185,072 | 150,527 (-34,545) |  150,527 (+0) | 150,494 (-33) |   151,468 (+974) | -18.2% |
| `0_imask` pixel | 281,650 | 225,605 (-56,045) |  225,613 (+8) | 225,514 (-99) | 228,092 (+2,578) | -19.0% |
| `2` byte        | 117,916 |  97,264 (-20,652) |   97,255 (-9) |   97,259 (+4) |    97,748 (+489) | -17.1% |
| `1` byte        | 174,815 | 140,018 (-34,797) | 140,031 (+13) | 140,016 (-15) | 141,023 (+1,007) | -19.3% |
| `1_mono` byte   | 345,023 |      345,023 (+0) |  345,022 (-1) |  345,023 (+1) |     345,022 (-1) |  -0.0% |
| `0` byte        | 290,310 | 232,462 (-57,848) |  232,461 (-1) | 232,395 (-66) | 235,040 (+2,645) | -19.0% |
| `2_fast` byte   |  98,894 |  83,224 (-15,670) |  83,212 (-12) |   83,215 (+3) |     83,263 (+48) | -15.8% |
| `0_fast` byte   | 242,248 | 186,597 (-55,651) | 186,585 (-12) |  186,586 (+1) |   186,983 (+397) | -22.8% |
| `1_fast` byte   | 146,045 | 116,172 (-29,873) |  116,172 (+0) |  116,169 (-3) |    116,231 (+62) | -20.4% |
| `1_imask` byte  | 171,225 | 137,137 (-34,088) |  137,146 (+9) | 137,128 (-18) |   138,088 (+960) | -19.4% |
| `0_imask` byte  | 280,556 | 225,460 (-55,096) | 225,470 (+10) | 225,386 (-84) | 227,880 (+2,494) | -18.8% |

**B mixed, NOPs (caprice32 model)**

| Config          |     C2 |              T10 |          X1 |     T15 dead |   T15 kernels |  vs C2 |
|-----------------|-------:|-----------------:|------------:|-------------:|--------------:|-------:|
| `2` pixel       | 33,788 |  27,555 (-6,233) | 27,555 (+0) |  27,554 (-1) | 27,691 (+137) | -18.0% |
| `1` pixel       | 53,543 |  43,594 (-9,949) | 43,594 (+0) |  43,588 (-6) | 43,886 (+298) | -18.0% |
| `1_mono` pixel  | 99,894 |      99,894 (+0) | 99,894 (+0) |  99,894 (+0) |   99,894 (+0) |  +0.0% |
| `0` pixel       | 82,665 | 66,284 (-16,381) | 66,284 (+0) | 66,257 (-27) | 67,086 (+829) | -18.8% |
| `2_fast` pixel  | 28,279 |  23,697 (-4,582) | 23,697 (+0) |  23,697 (+0) |  23,709 (+12) | -16.2% |
| `0_fast` pixel  | 64,911 | 51,099 (-13,812) | 51,099 (+0) |  51,099 (+0) | 51,266 (+167) | -21.0% |
| `1_fast` pixel  | 42,426 |  34,994 (-7,432) | 34,994 (+0) |  34,994 (+0) |  35,022 (+28) | -17.5% |
| `1_imask` pixel | 52,438 |  42,502 (-9,936) | 42,502 (+0) |  42,495 (-7) | 42,774 (+279) | -18.4% |
| `0_imask` pixel | 79,803 | 63,638 (-16,165) | 63,638 (+0) | 63,608 (-30) | 64,350 (+742) | -19.4% |
| `2` byte        | 33,788 |  27,555 (-6,233) | 27,555 (+0) |  27,554 (-1) | 27,691 (+137) | -18.0% |
| `1` byte        | 50,158 | 39,666 (-10,492) | 39,666 (+0) |  39,661 (-5) | 39,945 (+284) | -20.4% |
| `1_mono` byte   | 99,846 |      99,846 (+0) | 99,846 (+0) |  99,846 (+0) |   99,846 (+0) |  +0.0% |
| `0` byte        | 83,298 | 65,658 (-17,640) | 65,658 (+0) | 65,638 (-20) | 66,386 (+748) | -20.3% |
| `2_fast` byte   | 28,279 |  23,697 (-4,582) | 23,697 (+0) |  23,697 (+0) |  23,709 (+12) | -16.2% |
| `0_fast` byte   | 69,691 | 53,346 (-16,345) | 53,346 (+0) |  53,346 (+0) | 53,469 (+123) | -23.3% |
| `1_fast` byte   | 41,943 |  33,194 (-8,749) | 33,194 (+0) |  33,194 (+0) |  33,216 (+22) | -20.8% |
| `1_imask` byte  | 49,106 | 38,746 (-10,360) | 38,746 (+0) |  38,741 (-5) | 39,008 (+267) | -20.6% |
| `0_imask` byte  | 80,505 | 63,579 (-16,926) | 63,579 (+0) | 63,557 (-22) | 64,238 (+681) | -20.2% |

**B all-MASK2, T**

| Config          |      C2 |               T10 |            X1 |       T15 dead |      T15 kernels |  vs C2 |
|-----------------|--------:|------------------:|--------------:|---------------:|-----------------:|-------:|
| `2` pixel       | 129,824 | 110,716 (-19,108) |  110,707 (-9) |   110,712 (+5) |   111,262 (+550) | -14.3% |
| `1` pixel       | 212,389 | 174,366 (-38,023) |  174,366 (+0) |  174,337 (-29) | 175,558 (+1,221) | -17.3% |
| `1_mono` pixel  | 389,502 |      389,502 (+0) |  389,499 (-3) |   389,492 (-7) |     389,493 (+1) |  -0.0% |
| `0` pixel       | 330,958 | 265,092 (-65,866) | 265,079 (-13) |  265,002 (-77) | 268,438 (+3,436) | -18.9% |
| `2_fast` pixel  | 106,747 |  88,954 (-17,793) |   88,945 (-9) |    88,942 (-3) |     89,021 (+79) | -16.6% |
| `0_fast` pixel  | 257,506 | 195,245 (-62,261) |  195,254 (+9) |   195,254 (+0) | 196,655 (+1,401) | -23.6% |
| `1_fast` pixel  | 163,940 | 130,715 (-33,225) |  130,715 (+0) |   130,715 (+0) |   131,000 (+285) | -20.1% |
| `1_imask` pixel | 201,674 | 164,433 (-37,241) |  164,433 (+0) |  164,390 (-43) | 165,408 (+1,018) | -18.0% |
| `0_imask` pixel | 314,116 | 249,959 (-64,157) |  249,968 (+9) | 249,858 (-110) | 252,813 (+2,955) | -19.5% |
| `2` byte        | 129,824 | 110,716 (-19,108) |  110,707 (-9) |   110,712 (+5) |   111,263 (+551) | -14.3% |
| `1` byte        | 196,542 | 163,933 (-32,609) | 163,946 (+13) |  163,930 (-16) | 165,165 (+1,235) | -16.0% |
| `1_mono` byte   | 386,095 |      386,095 (+0) |  386,094 (-1) |   386,095 (+1) |     386,094 (-1) |  -0.0% |
| `0` byte        | 327,945 | 269,832 (-58,113) |  269,830 (-2) |  269,764 (-66) | 273,046 (+3,282) | -16.7% |
| `2_fast` byte   | 106,747 |  88,954 (-17,793) |  88,942 (-12) |    88,945 (+3) |     89,021 (+76) | -16.6% |
| `0_fast` byte   | 273,338 | 210,074 (-63,264) | 210,062 (-12) |   210,064 (+2) | 211,120 (+1,056) | -22.8% |
| `1_fast` byte   | 161,643 | 127,752 (-33,891) |  127,752 (+0) |   127,748 (-4) |   127,962 (+214) | -20.8% |
| `1_imask` byte  | 186,305 | 156,225 (-30,080) |  156,234 (+9) |  156,208 (-26) | 157,259 (+1,051) | -15.6% |
| `0_imask` byte  | 311,517 | 257,891 (-53,626) |  257,900 (+9) |  257,809 (-91) | 260,719 (+2,910) | -16.3% |

**B all-MASK2, NOPs**

| Config          |      C2 |              T10 |           X1 |     T15 dead |     T15 kernels |  vs C2 |
|-----------------|--------:|-----------------:|-------------:|-------------:|----------------:|-------:|
| `2` pixel       |  37,094 |  31,337 (-5,757) |  31,337 (+0) |  31,336 (-1) |   31,490 (+154) | -15.1% |
| `1` pixel       |  59,935 | 49,215 (-10,720) |  49,215 (+0) |  49,210 (-5) |   49,569 (+359) | -17.3% |
| `1_mono` pixel  | 111,703 |     111,703 (+0) | 111,703 (+0) | 111,703 (+0) |    111,703 (+0) |  +0.0% |
| `0` pixel       |  93,376 | 74,862 (-18,514) |  74,862 (+0) | 74,836 (-26) | 75,876 (+1,040) | -18.7% |
| `2_fast` pixel  |  30,440 |  25,451 (-4,989) |  25,451 (+0) |  25,451 (+0) |    25,472 (+21) | -16.3% |
| `0_fast` pixel  |  73,326 | 56,076 (-17,250) |  56,076 (+0) |  56,076 (+0) |   56,522 (+446) | -22.9% |
| `1_fast` pixel  |  46,649 |  37,414 (-9,235) |  37,414 (+0) |  37,414 (+0) |    37,507 (+93) | -19.6% |
| `1_imask` pixel |  56,812 | 46,194 (-10,618) |  46,194 (+0) | 46,184 (-10) |   46,468 (+284) | -18.2% |
| `0_imask` pixel |  88,352 | 70,136 (-18,216) |  70,136 (+0) | 70,103 (-33) |   70,948 (+845) | -19.7% |
| `2` byte        |  37,094 |  31,337 (-5,757) |  31,337 (+0) |  31,336 (-1) |   31,490 (+154) | -15.1% |
| `1` byte        |  56,199 |  46,392 (-9,807) |  46,392 (+0) |  46,388 (-4) |   46,735 (+347) | -16.8% |
| `1_mono` byte   | 111,389 |     111,389 (+0) | 111,389 (+0) | 111,389 (+0) |    111,389 (+0) |  +0.0% |
| `0` byte        |  93,733 | 76,350 (-17,383) |  76,350 (+0) | 76,330 (-20) |   77,264 (+934) | -17.6% |
| `2_fast` byte   |  30,440 |  25,451 (-4,989) |  25,451 (+0) |  25,451 (+0) |    25,472 (+21) | -16.3% |
| `0_fast` byte   |  78,240 | 60,474 (-17,766) |  60,474 (+0) |  60,474 (+0) |   60,807 (+333) | -22.3% |
| `1_fast` byte   |  46,233 |  36,727 (-9,506) |  36,727 (+0) |  36,727 (+0) |    36,798 (+71) | -20.4% |
| `1_imask` byte  |  53,236 |  43,987 (-9,249) |  43,987 (+0) |  43,979 (-8) |   44,259 (+280) | -16.9% |
| `0_imask` byte  |  88,847 | 72,520 (-16,327) |  72,520 (+0) | 72,496 (-24) |   73,277 (+781) | -17.5% |

**Image** (`__tail - __head` of the benchmark, bytes):

| Config          |    C2 |            T10 |           X1 |     T15 dead |  T15 kernels |  vs C2 |
|-----------------|------:|---------------:|-------------:|-------------:|-------------:|-------:|
| `2` pixel       | 6,501 | 7,571 (+1,070) | 7,466 (-105) | 7,335 (-131) | 6,807 (-528) | +306 B |
| `1` pixel       | 7,056 | 8,153 (+1,097) | 8,051 (-102) | 7,920 (-131) | 7,394 (-526) | +338 B |
| `1_mono` pixel  | 6,866 |     6,866 (+0) | 6,764 (-102) | 6,643 (-121) | 6,438 (-205) | -428 B |
| `0` pixel       | 7,472 | 8,571 (+1,099) | 8,471 (-100) | 8,340 (-131) | 7,814 (-526) | +342 B |
| `2_fast` pixel  | 5,755 |   6,045 (+290) | 5,940 (-105) |  5,899 (-41) |  5,827 (-72) |  +72 B |
| `0_fast` pixel  | 6,766 |   7,184 (+418) | 7,084 (-100) |  7,043 (-41) |  6,971 (-72) | +205 B |
| `1_fast` pixel  | 6,232 |   6,648 (+416) | 6,546 (-102) |  6,505 (-41) |  6,433 (-72) | +201 B |
| `1_imask` pixel | 7,096 | 8,147 (+1,051) | 8,045 (-102) | 7,916 (-129) | 7,221 (-695) | +125 B |
| `0_imask` pixel | 7,205 | 8,258 (+1,053) | 8,158 (-100) | 8,029 (-129) | 7,334 (-695) | +129 B |
| `2` byte        | 6,495 | 7,565 (+1,070) | 7,460 (-105) | 7,329 (-131) | 6,801 (-528) | +306 B |
| `1` byte        | 6,914 | 7,984 (+1,070) | 7,879 (-105) | 7,748 (-131) | 7,220 (-528) | +306 B |
| `1_mono` byte   | 6,744 |     6,744 (+0) | 6,639 (-105) | 6,518 (-121) | 6,327 (-191) | -417 B |
| `0` byte        | 7,213 | 8,283 (+1,070) | 8,178 (-105) | 8,047 (-131) | 7,519 (-528) | +306 B |
| `2_fast` byte   | 5,749 |   6,039 (+290) | 5,934 (-105) |  5,893 (-41) |  5,821 (-72) |  +72 B |
| `0_fast` byte   | 6,502 |   6,792 (+290) | 6,687 (-105) |  6,646 (-41) |  6,574 (-72) |  +72 B |
| `1_fast` byte   | 6,085 |   6,375 (+290) | 6,270 (-105) |  6,229 (-41) |  6,157 (-72) |  +72 B |
| `1_imask` byte  | 6,959 | 7,962 (+1,003) | 7,857 (-105) | 7,728 (-129) | 7,026 (-702) |  +67 B |
| `0_imask` byte  | 6,951 | 7,954 (+1,003) | 7,849 (-105) | 7,720 (-129) | 7,018 (-702) |  +67 B |

The full redraw (phase A) is the same in every commit and configuration
(it has no sprite).

**T10.**  The benchmark's covered cells are almost all single-sprite cells,
so T10 takes 15.6-23.0% off the mixed workload outside MONO (`2` pixel
117,916 to 97,264 T, `0` pixel 291,613 to 234,596 T), more than the plan's
15,000-18,000 T in Mode 2 (20,652 T) and much more in the pixel model,
whose cell is 2 or 4 byte columns (34,776 T in `1` pixel, 57,017 T in `0`
pixel).  It costs 1,000-1,100 bytes in the rotating builds (six kernels,
8 lines unrolled, and the handlers), 290-420 in FAST.

**MONO keeps the scratch path** (decided on measurement).  Profiled on C2
(mixed workload), the copy of the scratch to the screen that a direct MONO
cell would save is 25,990 T of 345,023 (7.5%, `1_mono` byte) and 34,145 T
of 346,838 (9.8%, pixel); the expansion of the sprite's 1bpp columns into
Mode-1 scratch cells (`mono_slice_body`, 156,884 / 162,898 T, 45-47%) and of
the background tile stay either way, and they are what X5 (stage C5)
replaces by expanding in the kernels.  A MONO screen path built now would
use kernels that X5 rewrites; it goes with X5.

**X1.**  No time change (±13 T: code moved); 102-105 bytes less code in
every configuration (`jsp_init_bat`, the BAT writes), and the 2,000 / 1,000
/ 500 bytes of the BAT leave the fixed tables.  The memory map (Mode 2, the
largest case; the stack moves 2 KB up):

| Address         | Before C4                                         | After C4                           |
|-----------------|---------------------------------------------------|------------------------------------|
| `0xC000-0xFFFF` | screen                                            | screen                             |
| `0xB200-0xBFFF` | rotation tables (+ IMASK LUT)                     | rotation tables (+ IMASK LUT)      |
| `0xA200-0xB19F` | BTT                                               | BTT                                |
| `0xA100-0xA1F9` | DTT                                               | DTT                                |
| `0xA000-0xA0F9` | FTT                                               | FTT                                |
| `0x9800-0x9FCF` | BAT (unused on the CPC)                           | program, data, free RAM and stack  |
| `0x1200-0x97FF` | program, data, free RAM, stack from `0x9800` down | the same, stack from `0xA000` down |

The fixed tables per configuration lose the BAT column of the
[baseline table](#memory-at-baseline): 8,084 B in Mode 2 (was 10,084),
6,036 / 3,786 B in Mode 1 byte / pixel, 5,012 / 1,662 B in Mode 0 byte /
pixel, 4,500 / 4,500 / 2,250 / 1,150 B in FAST (byte / M2 / M1 / M0
pixel), and 256 bytes more in the `_imask` builds (the LUT).  A program
still built with `REGISTER_SP=0x9800` keeps working, without the 2 KB.

**T15.**  The dead code (`bfdb796`) costs nothing in time (±100 T: code moved)
and saves 121-131 bytes in the rotating and MONO builds, 41 in FAST (the
two deleted RB files were 15 bytes each by then; the rest is the
`__smallc` entries, the LB register entries and the redirects).  The compact scratch kernels (`6937046`) save 526-528
bytes in the rotating builds, 695-702 in the `_imask` ones, 191-205 in MONO
and 72 in FAST, and cost what the plan expected of a loop in the cells
that still use the scratch (two or more sprites, 0.4 cells per iteration
in the benchmark), on the mixed workload: 489 T in Mode 2 (0.5%),
960-1,024 T in Mode 1 (0.6-0.7%), 2,494-2,779 T in Mode 0 (1.1-1.2%),
48-525 T in FAST, none in MONO (which keeps the unrolled kernels); a little
more on the all-MASK2 one.  Together T15 takes back 657-831 bytes of the
1,003-1,099 T10 added outside FAST and MONO; the stage's net image cost
over C2 is 67-342 bytes, and with the BAT gone every configuration uses
less memory than after C2 (table below).  `6937046` is a separate commit
that could revert on its own; the user kept it (decision 2026-12-14: the
bytes are worth the 0.5-1.2% in multi-sprite cells).

Image + fixed tables after the stage (bytes; C2's in brackets):

| Config          |         Image |   Fixed tables |           Total |  vs C2 |
|-----------------|--------------:|---------------:|----------------:|-------:|
| `2` pixel       | 6,807 (6,501) | 8,084 (10,084) | 14,891 (16,585) | -1,694 |
| `1` pixel       | 7,394 (7,056) |  3,786 (4,786) | 11,180 (11,842) |   -662 |
| `1_mono` pixel  | 6,438 (6,866) |  3,786 (4,786) | 10,224 (11,652) | -1,428 |
| `0` pixel       | 7,814 (7,472) |  1,662 (2,162) |   9,476 (9,634) |   -158 |
| `2_fast` pixel  | 5,827 (5,755) |  4,500 (6,500) | 10,327 (12,255) | -1,928 |
| `0_fast` pixel  | 6,971 (6,766) |  1,150 (1,650) |   8,121 (8,416) |   -295 |
| `1_fast` pixel  | 6,433 (6,232) |  2,250 (3,250) |   8,683 (9,482) |   -799 |
| `1_imask` pixel | 7,221 (7,096) |  4,042 (5,042) | 11,263 (12,138) |   -875 |
| `0_imask` pixel | 7,334 (7,205) |  1,918 (2,418) |   9,252 (9,623) |   -371 |
| `2` byte        | 6,801 (6,495) | 8,084 (10,084) | 14,885 (16,579) | -1,694 |
| `1` byte        | 7,220 (6,914) |  6,036 (8,036) | 13,256 (14,950) | -1,694 |
| `1_mono` byte   | 6,327 (6,744) |  6,036 (8,036) | 12,363 (14,780) | -2,417 |
| `0` byte        | 7,519 (7,213) |  5,012 (7,012) | 12,531 (14,225) | -1,694 |
| `2_fast` byte   | 5,821 (5,749) |  4,500 (6,500) | 10,321 (12,249) | -1,928 |
| `0_fast` byte   | 6,574 (6,502) |  4,500 (6,500) | 11,074 (13,002) | -1,928 |
| `1_fast` byte   | 6,157 (6,085) |  4,500 (6,500) | 10,657 (12,585) | -1,928 |
| `1_imask` byte  | 7,026 (6,959) |  6,292 (8,292) | 13,318 (15,251) | -1,933 |
| `0_imask` byte  | 7,018 (6,951) |  5,268 (7,268) | 12,286 (14,219) | -1,933 |

Every configuration's total is 158-2,417 bytes below C2's, whose memory
the earlier stages accepted as well below SP1's.

Mutants: 271 (C2: 190).  87 new: T10's 68 (`t10-*`, `dc-*`, `dcb-*`,
`dk-*`: the second-sprite test, every handler path of both cell models,
every kernel of the three sets, the pixel model's range, copies and column
steps, AF' and below-SP hazards), T15's 17 (`a-*`, `b-*`, `k-dummy-*`,
`kl-*`: the dummy columns and border dispatch, the looped kernels' counts,
steps and operations) and 2 for 8-bit steps of the further-entries scan
(`spr-more-link-inc-l`, the C2 review's, and MONO's
`mono-more-link-inc-l`).  The 6 mutants of the deleted border code
(`a-rb-page`, `a-imask-rb`, `k-mask2lb`, `k-load1lb`, `k-imask-rb`,
`k-imask-border-or`) are gone and `a-mid-left` is rewritten for the new
code; 5 of the unrolled kernels (`k-mask2-mid`, `k-mask2nr`,
`k-load1-mid`, `k-load1-ix5`, `k-mask2-ix3`) are retargeted to MONO, the
only builds that still assemble that code, `k-imask-nr` to the looped
kernel, and `k-imask-lut` plants a page the IMASK file still knows
(`_jsp_imask_tbl/256-1`: T15 took its `_jsp_rottbl` extern).

A page-crossing mutant can now name the harness layouts it runs in
(`mutants.py`: a fifth element, `{'kf': {...}}` for the
`jsp_frame_sprites` boundary, `{'obj': (label, {...})}` for a data object
of the library), so that the run's short plan (n 8) meets the boundary:
after T10 a list-scan step or a Model B slot runs only in cells with two
or more sprites, and `v-b-dst-8bit`, `spr-more-link-inc-l` and
`mono-more-link-inc-l` survived the plan spread over all the layouts; in
their own layouts each is caught.  The three 8-bit-step mutants of
`cc_second`'s scan (`t10-first-link-inc-l`, `t10-second-inc-l`,
`t10-second-link-inc-l`: the first entry's link, the second entry's
`ncols` and link) survive the plan even in the layouts that put the step
across the boundary: at registry 16, the plan's, the wrong pointer reads
the random bytes beyond the table, the scan soon finds something that
looks like a covering entry, and the cell takes the scratch path, which
draws the same image.  They are not equivalent: with a registry of 17 or
more, frame entries k and k + 16 share a page offset, so a wrong step
inside entry 16 reads entry 0's real link, left by an earlier row's list,
reaches the end marker and draws a two-sprite cell with one sprite (the C4
review's reproduction).  `mutants.py` runs them in that scenario instead of
the plan (a fifth element `{'second_scan': (kf, kind)}`, `second_scan()`):
registry 20, `jsp_frame_sprites`' boundary after 6 / 5 / 7 bytes, sprites
0 and 1 on row 0 (entry 0 -> entry 1 -> end), sprites 16 and 17 over one
cell of row 5 (or sprite 2 and 17 over it, sprite 16 elsewhere on the
row).  Each is caught in `2` byte (12-13 screen bytes differ) and in `1`
pixel (7-8); the unmutated library against itself in the same scenario
shows no difference.

Anchors changed by this stage (the C2 review's blind spot): the oracle's
harness layouts now put `jsp_frame_sprites`' page boundary after 1 .. 32
bytes (`oracle.py`: inside entry 0 or entry 1; was 1 .. 16, entry 0
only), and `cpc-stress-layouts` sweeps 32 bytes of it: a list scan past
the first entry (`cc_more`, `cc_second`) steps the fields of a later entry,
which no layout put across a page before.  The stale `jsp_cc_row_active`
entries of `cpc-stress-layouts.pl` and `zx-stress-layouts.pl` are gone (no
library has that table now); the oracle harness keeps it and
`jsp_current_rottbl_msb` for the OLD library (`467b30b`), which uses both.
`tools/cpc-oracle/build.sh` deletes the source
copy of each build, `oracle.py` the binaries of a configuration when it is
done, `mutants.py` its whole output directory (a full run left about
370,000 files).

Acceptance on the final library (`12e1f35`: `lib/` and `include/` as in
`db5411b`, the branch head before this write-up; its images are those of
`6937046`, checked in `2` pixel, `0` pixel and `1_imask` byte: same image
size and the same T and NOPs to the decimal):

- `make cpc-oracle` (OLD = `467b30b`, `--n 60`, registry sizes 16, 1, 20):
  `ORACLE: PASS (103680 scenarios, 0 mismatches)`, 248-256 map-driven
  layouts per configuration.  Deepest stack use 28 bytes (C2: 28).  The
  redraw takes 0.41-0.65 of the baseline's T in the oracle's scenarios.
- `make cpc-oracle-mutants` (on `5901a9e`): `PASS (271/271 caught)`.  The
  run on `12e1f35`'s tools had 264/271 caught: `k-imask-lut` did not build
  (it planted `_jsp_rottbl`, which T15 took out of the IMASK file), and the
  six page-crossing mutants above survived; `d12fafc` fixed the first and
  ran three of the six in their own layouts (caught), `5901a9e` runs the
  other three in the review's scenario (caught).
- `make cpc-stress`: 18/18 `PASS`, trails unchanged, on `12e1f35` and again
  with `db5411b`'s arena (the same hashes).
- `make cpc-stress-layouts`, the full set on every configuration (the stage
  touches tile code, X1): 18/18 `PASS` (214-251 layouts each, trails
  unchanged): 16 on `12e1f35`; `0` pixel failed there on the arena check
  (above) and passed on `db5411b` (244 layouts), where `0` byte ran too.
- `make cpc-tests` (cap32): `PASS` (artifact and clip AE 0).
- `include/jsp.h`: the X1 guard and the cleanup above, nothing else; the
  21 ZX binaries (`main.tap`, the 16 regression taps, the 4 demos) of
  `12e1f35` byte-identical to those built from `speed-optimization` (a
  tree whose files outside `lib/cpc`, `tools/` and `doc/` are those of
  `b838ca3`, the commit merged here).  Before the
  merge of `speed-optimization`, `demo_mask2_25.tap` differed: the branch
  still had `DEMO_N_mask2_25 = 6`.
- Image + fixed tables below C2's in every configuration (table above).

Notes for users of the library:

- `jsp_redraw` now uses IY in every configuration (single-sprite cells:
  the background tile and graph pointers) and the alternate set in the
  `_imask` builds (BC', DE', HL' in the middle kernel), as before; IX and
  AF' are preserved.
- The CPC has no BAT: `jsp_bat` is not declared for the CPC any more (a
  program that used it does not build), the `attr` arguments of
  `jsp_init`, `jsp_tile_put` and `jsp_clear_rect` are ignored, and the stack
  goes to `0xA000` (`-pragma-define:REGISTER_SP=0xA000`).
- `include/jsp.h` no longer declares, for the CPC, the `__smallc` kernel
  wrappers (`jsp_draw_mask2` ... `jsp_draw_load1rb`),
  `jsp_current_rottbl_msb`, `jsp_cc_row_active` and
  `jsp_redraw_covered_cell`, none of which exists any more (a program that
  used them did not link before either), and its CPC
  `struct jsp_sprite_frame` shows the real 16-byte layout (the fields of
  `lib/cpc/jsp_frame.asm`; `lib/jsp_composite.c` asserts its size and
  offsets at compile time).  The acceptance rule's `include/jsp.h`
  exception now covers this cleanup (user decision 2026-12-14); the ZX
  binaries are byte-identical with and without it.

### Stage C5: multi-sprite cells, unrolled blit, MONO kernels (T11, X4, X5)

Branch `opt-cpc-c5`, on `speed-optimization` at `8976f0f` (C1-C4 merged).
One commit per technique, each measured with `make cpc-bench-all` on its
own commit, from C4's figures (the "C4" column: `8976f0f`, the same as
C4's "T15 kernels" column above):

| Commit | Technique | What changed |
|--------|-----------|--------------|
| `7a70308` | T11 | A cell two or more sprites cover: the sprites below the top one are composited into the scratch, in z-order, and the top one is drawn straight to the screen by the direct kernels of T10 with the scratch as its background (`dc_top` in the byte model and Mode 2 pixel, `dc_single_bg` in the pixel model: `lib/cpc/jsp_draw_direct.asm`), so the scratch is never copied to the screen.  Compositing starts at the topmost LOAD1 sprite below the top one that fills the cell (it hides everything below it; the scratch is then not seeded with the tile), and a LOAD1 top sprite that fills the cell is drawn alone (`dc_single`).  "Fills the cell": always in the byte model; in the pixel model the sprite's columns `c0 .. c0 + w` hold every byte column of the cell.  The scan (`lib/cpc/jsp_covered.asm`, after `cc_second`) counts the covering entries and keeps the top and the start in `cc_top` / `cc_start` (+ their column offsets `cc_topa`, `cc_starta`) and the count in `cc_cnt`.  `rd_bg_blit` (the scratch-to-screen copy entry of `lib/cpc/jsp_redraw.asm`) is gone with its last caller.  No attribute merge on the CPC. |
| `05a1d57` | X4 | The background-cell blit (`rd_bg_cell`, `lib/cpc/jsp_redraw.asm`) and the pixel model's tile copy around a sprite's columns (`dcb_copy`, `lib/cpc/jsp_draw_direct.asm`) unrolled: 8 lines per byte column (`RD_BG_COLUMN`), the line step `add hl,bc` with `BC = 0x800` (pixel model; the byte model and Mode 2 keep `ld a,h` / `add a,8` / `ld h,a`, one column, no free pair), line 7 back to line 0 of the next column with `sub 0x38` / `inc l`.  The plan's X4 named the pixel model only; the byte model's blit (a 2-line loop before) is unrolled too, which is where its full redraw gains. |
| `d558d91` | X5 | MONO draws with its own kernels (`lib/cpc/jsp_draw_mono.asm`, new): the 1bpp -> Mode-1 expansion is folded into them, and MONO now has T10's and T11's direct paths (one sprite: straight to the screen; two or more: the sprites below the top one composited into a Mode-1 scratch by `mc_col`, the top one drawn over it to the screen).  The rotation tables of a MONO build are the 1bpp ones (below).  The MONO background cell is unrolled (X4 for MONO).  Deleted: `lib/cpc/jsp_covered_mono.asm` (the old MONO compositor) and `lib/cpc/jsp_cc_store.inc` (the scratch-access macros of the unrolled MONO scratch kernels); `jsp_draw_mask2.asm`, `jsp_draw_load1.asm`, `jsp_draw_mask2nr.asm` and `jsp_draw_load1nr.asm` are not assembled in MONO any more and lose their MONO branches.  The stress program's arena moves three pages up, `0x6600-0x9A00` (MONO pixel's program ends at `0x63E9`). |
| `19e5984` | tools | Mutant fixes from the acceptance run (below). |

**B mixed, T per iteration** (gain against the previous commit; last column against C4):

| Config          |      C4 |              T11 |               X4 |                 X5 |  vs C4 |
|-----------------|--------:|-----------------:|-----------------:|-------------------:|-------:|
| `2` pixel       |  97,748 |    96,902 (-846) |    96,210 (-692) |        96,210 (+0) |  -1.6% |
| `1` pixel       | 155,041 | 152,981 (-2,060) | 149,970 (-3,011) |       149,970 (+0) |  -3.3% |
| `1_mono` pixel  | 346,829 |     346,829 (+0) |     346,829 (+0) | 165,528 (-181,301) | -52.3% |
| `0` pixel       | 237,285 | 231,245 (-6,040) | 224,577 (-6,668) |       224,577 (+0) |  -5.4% |
| `2_fast` pixel  |  83,263 |    83,054 (-209) |  81,650 (-1,404) |        81,650 (+0) |  -1.9% |
| `0_fast` pixel  | 179,141 | 176,673 (-2,468) | 169,175 (-7,498) |       169,175 (+0) |  -5.6% |
| `1_fast` pixel  | 122,770 |   122,261 (-509) | 118,273 (-3,988) |       118,273 (+0) |  -3.7% |
| `1_imask` pixel | 151,468 | 149,496 (-1,972) | 146,477 (-3,019) |       146,477 (+0) |  -3.3% |
| `0_imask` pixel | 228,092 | 222,431 (-5,661) | 215,762 (-6,669) |       215,762 (+0) |  -5.4% |
| `2` byte        |  97,748 |    96,900 (-848) |    96,210 (-690) |        96,210 (+0) |  -1.6% |
| `1` byte        | 141,023 | 138,876 (-2,147) | 137,705 (-1,171) |       137,705 (+0) |  -2.4% |
| `1_mono` byte   | 345,022 |     345,022 (+0) |     345,022 (+0) | 158,774 (-186,248) | -54.0% |
| `0` byte        | 235,040 | 228,189 (-6,851) | 226,170 (-2,019) |       226,170 (+0) |  -3.8% |
| `2_fast` byte   |  83,263 |    83,054 (-209) |  81,650 (-1,404) |        81,650 (+0) |  -1.9% |
| `0_fast` byte   | 186,983 | 183,848 (-3,135) | 181,309 (-2,539) |       181,309 (+0) |  -3.0% |
| `1_fast` byte   | 116,231 |   115,618 (-613) | 113,828 (-1,790) |       113,828 (+0) |  -2.1% |
| `1_imask` byte  | 138,088 | 136,034 (-2,054) | 134,866 (-1,168) |       134,866 (+0) |  -2.3% |
| `0_imask` byte  | 227,880 | 221,627 (-6,253) | 219,617 (-2,010) |       219,617 (+0) |  -3.6% |

**B mixed, NOPs (caprice32 model)**

| Config          |     C4 |             T11 |              X4 |               X5 |  vs C4 |
|-----------------|-------:|----------------:|----------------:|-----------------:|-------:|
| `2` pixel       | 27,691 |   27,450 (-241) |   27,264 (-186) |      27,264 (+0) |  -1.5% |
| `1` pixel       | 43,886 |   43,295 (-591) |   42,543 (-752) |      42,543 (+0) |  -3.1% |
| `1_mono` pixel  | 99,894 |     99,894 (+0) |     99,894 (+0) | 46,387 (-53,507) | -53.6% |
| `0` pixel       | 67,086 | 65,355 (-1,731) | 63,666 (-1,689) |      63,666 (+0) |  -5.1% |
| `2_fast` pixel  | 23,709 |    23,647 (-62) |   23,274 (-373) |      23,274 (+0) |  -1.8% |
| `0_fast` pixel  | 51,266 |   50,546 (-720) | 48,651 (-1,895) |      48,651 (+0) |  -5.1% |
| `1_fast` pixel  | 35,022 |   34,869 (-153) |   33,872 (-997) |      33,872 (+0) |  -3.3% |
| `1_imask` pixel | 42,774 |   42,212 (-562) |   41,459 (-753) |      41,459 (+0) |  -3.1% |
| `0_imask` pixel | 64,350 | 62,742 (-1,608) | 61,054 (-1,688) |      61,054 (+0) |  -5.1% |
| `2` byte        | 27,691 |   27,450 (-241) |   27,264 (-186) |      27,264 (+0) |  -1.5% |
| `1` byte        | 39,945 |   39,324 (-621) |   39,013 (-311) |      39,013 (+0) |  -2.3% |
| `1_mono` byte   | 99,846 |     99,846 (+0) |     99,846 (+0) | 44,486 (-55,360) | -55.4% |
| `0` byte        | 66,386 | 64,402 (-1,984) |   63,866 (-536) |      63,866 (+0) |  -3.8% |
| `2_fast` byte   | 23,709 |    23,647 (-62) |   23,274 (-373) |      23,274 (+0) |  -1.8% |
| `0_fast` byte   | 53,469 |   52,537 (-932) |   51,862 (-675) |      51,862 (+0) |  -3.0% |
| `1_fast` byte   | 33,216 |   33,029 (-187) |   32,553 (-476) |      32,553 (+0) |  -2.0% |
| `1_imask` byte  | 39,008 |   38,421 (-587) |   38,110 (-311) |      38,110 (+0) |  -2.3% |
| `0_imask` byte  | 64,238 | 62,443 (-1,795) |   61,907 (-536) |      61,907 (+0) |  -3.6% |

**B all-MASK2, T**

| Config          |      C4 |              T11 |               X4 |                 X5 |  vs C4 |
|-----------------|--------:|-----------------:|-----------------:|-------------------:|-------:|
| `2` pixel       | 111,262 |   110,994 (-268) |   110,301 (-693) |       110,301 (+0) |  -0.9% |
| `1` pixel       | 175,558 |   174,743 (-815) | 171,733 (-3,010) |       171,733 (+0) |  -2.2% |
| `1_mono` pixel  | 389,493 |     389,493 (+0) |     389,493 (+0) | 193,029 (-196,464) | -50.4% |
| `0` pixel       | 268,438 | 265,195 (-3,243) | 258,527 (-6,668) |       258,527 (+0) |  -3.7% |
| `2_fast` pixel  |  89,021 |     88,959 (-62) |  87,556 (-1,403) |        87,556 (+0) |  -1.6% |
| `0_fast` pixel  | 196,655 | 194,677 (-1,978) | 187,179 (-7,498) |       187,179 (+0) |  -4.8% |
| `1_fast` pixel  | 131,000 |   130,683 (-317) | 126,696 (-3,987) |       126,696 (+0) |  -3.3% |
| `1_imask` pixel | 165,408 |   164,708 (-700) | 161,689 (-3,019) |       161,689 (+0) |  -2.2% |
| `0_imask` pixel | 252,813 | 249,936 (-2,877) | 243,267 (-6,669) |       243,267 (+0) |  -3.8% |
| `2` byte        | 111,263 |   110,991 (-272) |   110,301 (-690) |       110,301 (+0) |  -0.9% |
| `1` byte        | 165,165 |   164,591 (-574) | 163,420 (-1,171) |       163,420 (+0) |  -1.1% |
| `1_mono` byte   | 386,094 |     386,094 (+0) |     386,094 (+0) | 186,508 (-199,586) | -51.7% |
| `0` byte        | 273,046 | 271,323 (-1,723) | 269,303 (-2,020) |       269,303 (+0) |  -1.4% |
| `2_fast` byte   |  89,021 |     88,959 (-62) |  87,556 (-1,403) |        87,556 (+0) |  -1.6% |
| `0_fast` byte   | 211,120 |   210,304 (-816) | 207,764 (-2,540) |       207,764 (+0) |  -1.6% |
| `1_fast` byte   | 127,962 |   127,784 (-178) | 125,994 (-1,790) |       125,994 (+0) |  -1.5% |
| `1_imask` byte  | 157,259 |   156,802 (-457) | 155,634 (-1,168) |       155,634 (+0) |  -1.0% |
| `0_imask` byte  | 260,719 | 259,411 (-1,308) | 257,401 (-2,010) |       257,401 (+0) |  -1.3% |

**B all-MASK2, NOPs**

| Config          |      C4 |           T11 |              X4 |               X5 |  vs C4 |
|-----------------|--------:|--------------:|----------------:|-----------------:|-------:|
| `2` pixel       |  31,490 |  31,415 (-75) |   31,229 (-186) |      31,229 (+0) |  -0.8% |
| `1` pixel       |  49,569 | 49,338 (-231) |   48,585 (-753) |      48,585 (+0) |  -2.0% |
| `1_mono` pixel  | 111,703 |  111,703 (+0) |    111,703 (+0) | 53,811 (-57,892) | -51.8% |
| `0` pixel       |  75,876 | 74,958 (-918) | 73,270 (-1,688) |      73,270 (+0) |  -3.4% |
| `2_fast` pixel  |  25,472 |  25,455 (-17) |   25,082 (-373) |      25,082 (+0) |  -1.5% |
| `0_fast` pixel  |  56,522 | 55,978 (-544) | 54,083 (-1,895) |      54,083 (+0) |  -4.3% |
| `1_fast` pixel  |  37,507 |  37,418 (-89) |   36,421 (-997) |      36,421 (+0) |  -2.9% |
| `1_imask` pixel |  46,468 | 46,275 (-193) |   45,522 (-753) |      45,522 (+0) |  -2.0% |
| `0_imask` pixel |  70,948 | 70,161 (-787) | 68,472 (-1,689) |      68,472 (+0) |  -3.5% |
| `2` byte        |  31,490 |  31,415 (-75) |   31,229 (-186) |      31,229 (+0) |  -0.8% |
| `1` byte        |  46,735 | 46,568 (-167) |   46,257 (-311) |      46,257 (+0) |  -1.0% |
| `1_mono` byte   | 111,389 |  111,389 (+0) |    111,389 (+0) | 51,970 (-59,419) | -53.3% |
| `0` byte        |  77,264 | 76,759 (-505) |   76,223 (-536) |      76,223 (+0) |  -1.3% |
| `2_fast` byte   |  25,472 |  25,455 (-17) |   25,082 (-373) |      25,082 (+0) |  -1.5% |
| `0_fast` byte   |  60,807 | 60,576 (-231) |   59,902 (-674) |      59,902 (+0) |  -1.5% |
| `1_fast` byte   |  36,798 |  36,744 (-54) |   36,269 (-475) |      36,269 (+0) |  -1.4% |
| `1_imask` byte  |  44,259 | 44,133 (-126) |   43,822 (-311) |      43,822 (+0) |  -1.0% |
| `0_imask` byte  |  73,277 | 72,908 (-369) |   72,372 (-536) |      72,372 (+0) |  -1.2% |

**A full redraw, T**

| Config          |        C4 |            T11 |                 X4 |                   X5 |  vs C4 |
|-----------------|----------:|---------------:|-------------------:|---------------------:|-------:|
| `2` pixel       | 1,027,888 | 1,027,888 (+0) | 899,888 (-128,000) |         899,888 (+0) | -12.5% |
| `1` pixel       |   926,488 |   926,488 (+0) | 722,488 (-204,000) |         722,488 (+0) | -22.0% |
| `1_mono` pixel  |   991,488 |   991,488 (+0) |       991,488 (+0) |   819,488 (-172,000) | -17.3% |
| `0` pixel       |   831,363 |   831,363 (+0) | 627,363 (-204,000) |         627,363 (+0) | -24.5% |
| `2_fast` pixel  | 1,027,888 | 1,027,888 (+0) | 899,888 (-128,000) |         899,888 (+0) | -12.5% |
| `0_fast` pixel  |   831,363 |   831,363 (+0) | 627,363 (-204,000) |         627,363 (+0) | -24.5% |
| `1_fast` pixel  |   926,488 |   926,488 (+0) | 722,488 (-204,000) |         722,488 (+0) | -22.0% |
| `1_imask` pixel |   926,488 |   926,488 (+0) | 722,488 (-204,000) |         722,488 (+0) | -22.0% |
| `0_imask` pixel |   831,363 |   831,363 (+0) | 627,363 (-204,000) |         627,363 (+0) | -24.5% |
| `2` byte        | 1,027,888 | 1,027,888 (+0) | 899,888 (-128,000) |         899,888 (+0) | -12.5% |
| `1` byte        | 1,027,888 | 1,027,888 (+0) | 899,888 (-128,000) |         899,888 (+0) | -12.5% |
| `1_mono` byte   | 1,410,888 | 1,410,888 (+0) |     1,410,888 (+0) | 1,130,888 (-280,000) | -19.8% |
| `0` byte        | 1,027,888 | 1,027,888 (+0) | 899,888 (-128,000) |         899,888 (+0) | -12.5% |
| `2_fast` byte   | 1,027,888 | 1,027,888 (+0) | 899,888 (-128,000) |         899,888 (+0) | -12.5% |
| `0_fast` byte   | 1,027,888 | 1,027,888 (+0) | 899,888 (-128,000) |         899,888 (+0) | -12.5% |
| `1_fast` byte   | 1,027,888 | 1,027,888 (+0) | 899,888 (-128,000) |         899,888 (+0) | -12.5% |
| `1_imask` byte  | 1,027,888 | 1,027,888 (+0) | 899,888 (-128,000) |         899,888 (+0) | -12.5% |
| `0_imask` byte  | 1,027,888 | 1,027,888 (+0) | 899,888 (-128,000) |         899,888 (+0) | -12.5% |

**Image** (`__tail - __head` of the benchmark, bytes):

| Config          |    C4 |          T11 |           X4 |             X5 |    vs C4 |
|-----------------|------:|-------------:|-------------:|---------------:|---------:|
| `2` pixel       | 6,807 | 6,932 (+125) |  6,967 (+35) |     6,967 (+0) |   +160 B |
| `1` pixel       | 7,394 | 7,517 (+123) |  7,580 (+63) |     7,580 (+0) |   +186 B |
| `1_mono` pixel  | 6,438 |   6,438 (+0) |   6,438 (+0) | 8,432 (+1,994) | +1,994 B |
| `0` pixel       | 7,814 | 7,937 (+123) | 8,072 (+135) |     8,072 (+0) |   +258 B |
| `2_fast` pixel  | 5,827 | 5,952 (+125) |  5,987 (+35) |     5,987 (+0) |   +160 B |
| `0_fast` pixel  | 6,971 | 7,094 (+123) | 7,229 (+135) |     7,229 (+0) |   +258 B |
| `1_fast` pixel  | 6,433 | 6,556 (+123) |  6,619 (+63) |     6,619 (+0) |   +186 B |
| `1_imask` pixel | 7,221 | 7,344 (+123) |  7,407 (+63) |     7,407 (+0) |   +186 B |
| `0_imask` pixel | 7,334 | 7,457 (+123) | 7,592 (+135) |     7,592 (+0) |   +258 B |
| `2` byte        | 6,801 | 6,926 (+125) |  6,961 (+35) |     6,961 (+0) |   +160 B |
| `1` byte        | 7,220 | 7,345 (+125) |  7,380 (+35) |     7,380 (+0) |   +160 B |
| `1_mono` byte   | 6,327 |   6,327 (+0) |   6,327 (+0) | 8,128 (+1,801) | +1,801 B |
| `0` byte        | 7,519 | 7,644 (+125) |  7,679 (+35) |     7,679 (+0) |   +160 B |
| `2_fast` byte   | 5,821 | 5,946 (+125) |  5,981 (+35) |     5,981 (+0) |   +160 B |
| `0_fast` byte   | 6,574 | 6,699 (+125) |  6,734 (+35) |     6,734 (+0) |   +160 B |
| `1_fast` byte   | 6,157 | 6,282 (+125) |  6,317 (+35) |     6,317 (+0) |   +160 B |
| `1_imask` byte  | 7,026 | 7,151 (+125) |  7,186 (+35) |     7,186 (+0) |   +160 B |
| `0_imask` byte  | 7,018 | 7,143 (+125) |  7,178 (+35) |     7,178 (+0) |   +160 B |


**T11.**  It pays in every configuration with the direct kernels, more
where a cell has more byte columns: on the mixed workload 0.9% in Mode 2
(846-848 T), 1.3-1.5% in Mode 1 (2,060-2,147 T), 2.5-2.9% in Mode 0
(5,661-6,851 T), 0.3-1.7% in FAST; less on the all-MASK2 one, where no
LOAD1 sprite hides what is below it.  The benchmark has few cells with two
or more sprites (0.4 per iteration, see C4), so the gain is that of the
scratch copy and of the LOAD1 shortcuts there.  It costs 123-125 bytes
(the scan and the two entry points).  MONO is unchanged by this commit (it
still had its own compositor; X5 gives it the same path).

**X4.**  The plan's estimate (35,000 T in Mode 0 pixel, 18,000 T in Mode 1
pixel, per iteration) was made on the baseline, where every covered cell
was copied from the scratch; after T10 and T11 the benchmark's sprite phase
blits few cells, and X4 takes 690-693 T in Mode 2, 3,010-3,019 T in Mode 1
pixel, 6,668-6,669 T in Mode 0 pixel, 1,168-2,020 T in the byte model of
Modes 1 and 0, and 1,403-7,498 T in FAST off it (0.6-4.2%).  The full redraw (phase A: every
cell a background cell) is where it shows: 204,000 T less in the pixel
model of Modes 1 and 0 (-22.0% / -24.5%), 128,000 T in the byte model and
Mode 2 (-12.5%).  It costs 35 bytes in the byte model and Mode 2, 63 in
Mode 1 pixel, 135 in Mode 0 pixel.

**X5.**  MONO's sprite phase takes half the time it took: 345,022 to
158,774 T on the mixed workload in the byte model (-54.0%), 346,829 to
165,528 T in the pixel model (-52.3%), 50.4-51.7% less on the all-MASK2 one, and
the full redraw 19.8% / 17.3% less (the unrolled MONO background cell).
MONO is now 15.3% (byte) / 10.4% (pixel) slower than Mode 1 on the mixed
workload, 14.0% / 9.0% in NOPs; the plan's 100,000-140,000 T is not
reached.  Where the time goes now (profile of the mixed workload, `1_mono`
byte, per iteration): the kernels (`km_*`) about 38,000 T, `dc_single`
15,900 T (Mode 1: 9,700 T) and the byte column's dispatch (`dc_col`,
`dc_col_p`, `dc_l1`: the source column, its nibble, the kernel variant)
13,500 T, which Mode 1 does not have; that dispatch is the next thing to
shorten (stage C6, T17).  The kernels are unrolled per variant (MASK2:
rotated, nibble 0 / 1 of the sprite x nibble 0 / 1 of the background,
x-aligned; LOAD1 likewise), which is where the 1,801 / 1,994 bytes go.

MONO's rotation tables are now the 1bpp ones (`IN(s,v) = v >> s`,
`CARRY(s,v) = v << (8-s)`, s = 1..3: the same 1,536 bytes; the formula of
Mode 2, `include/jsp_rottbl_formula.h`), not Mode 1's nibble-plane ones:
the kernels rotate the 1bpp bytes themselves and take a nibble of the
result, which is byte for byte what the expansion, the Mode-1 table and the
Mode-1 kernel gave (`tests/cpc/shift_test_mode1_mono.c` checks both
identities exhaustively: against a monochrome reference and against the C4
pipeline, 3,145,728 cells).  This reverses the Phase 6.1 decision recorded
in `doc/CPC-ASSETS-FORMAT.md` §3.1 (updated); the asset format does not
change.  The oracle gives the NEW library 1bpp tables when it is a MONO
build that defines `JSP_MONO_ROTTBL_1BPP` (`tools/cpc-oracle/cpco.py`), and
the OLD one (`467b30b`) the Mode-1 tables it expects.

`jsp_draw_screen_tile` (`lib/cpc/jsp_screen.asm`, public) is no longer
called inside the library: MONO was its last caller.  It stays (it is the
public API), and the 5 mutants of its blit are dropped: the oracle has no
scenario that calls it, so no mutant of it can be caught there.

Image + fixed tables after the stage (bytes; C4's in brackets; the fixed
tables do not change):

| Config          |         Image | Fixed tables |           Total |  vs C4 |
|-----------------|--------------:|-------------:|----------------:|-------:|
| `2` pixel       | 6,967 (6,807) |        8,084 | 15,051 (14,891) |   +160 |
| `1` pixel       | 7,580 (7,394) |        3,786 | 11,366 (11,180) |   +186 |
| `1_mono` pixel  | 8,432 (6,438) |        3,786 | 12,218 (10,224) | +1,994 |
| `0` pixel       | 8,072 (7,814) |        1,662 |   9,734 (9,476) |   +258 |
| `2_fast` pixel  | 5,987 (5,827) |        4,500 | 10,487 (10,327) |   +160 |
| `0_fast` pixel  | 7,229 (6,971) |        1,150 |   8,379 (8,121) |   +258 |
| `1_fast` pixel  | 6,619 (6,433) |        2,250 |   8,869 (8,683) |   +186 |
| `1_imask` pixel | 7,407 (7,221) |        4,042 | 11,449 (11,263) |   +186 |
| `0_imask` pixel | 7,592 (7,334) |        1,918 |   9,510 (9,252) |   +258 |
| `2` byte        | 6,961 (6,801) |        8,084 | 15,045 (14,885) |   +160 |
| `1` byte        | 7,380 (7,220) |        6,036 | 13,416 (13,256) |   +160 |
| `1_mono` byte   | 8,128 (6,327) |        6,036 | 14,164 (12,363) | +1,801 |
| `0` byte        | 7,679 (7,519) |        5,012 | 12,691 (12,531) |   +160 |
| `2_fast` byte   | 5,981 (5,821) |        4,500 | 10,481 (10,321) |   +160 |
| `0_fast` byte   | 6,734 (6,574) |        4,500 | 11,234 (11,074) |   +160 |
| `1_fast` byte   | 6,317 (6,157) |        4,500 | 10,817 (10,657) |   +160 |
| `1_imask` byte  | 7,186 (7,026) |        6,292 | 13,478 (13,318) |   +160 |
| `0_imask` byte  | 7,178 (7,018) |        5,268 | 12,446 (12,286) |   +160 |

The stage costs 160-258 bytes outside MONO and 1,801-1,994 in MONO;
MONO's totals (12,218 / 14,164 B) stay below Mode 2's (15,051 / 15,045 B),
the largest configuration, whose memory the earlier stages accepted as
well below SP1's.

Mutants: 319 (C4: 271).  T11: 17 new (`t11-*`: the 8-bit link steps of
the scans, with the layouts that put them across a page, the start / top /
count bookkeeping, the LOAD1 "fills the cell" tests, the seed, the top
sprite's background in both cell models, AF'), 2 gone (`spr-more-skip`,
`spr-more-link-inc-l`: C4's further-entries scan, which T11 replaced).
X4: 9 new (`x4-*`: line count and line step, the column step back to line
0, the source and screen column steps, BC around the blit), 3 gone
(`bg-blit-one-pass`, `bg-col-step`, `dcb-copy-lines`: the loops X4
unrolled).  X5: 53 new (`m5-*`, `m5b-*`, `mc-*`: every kernel variant's
nibble moves, the rotation page and carry, the dummy columns, the column
dispatch (source column, nibble, x-aligned, spill column, left border),
the pixel model's slots and background steps, with `cc_scratch` across a
page for its 8-bit step, `mc_col`, the MONO seed, the unrolled MONO
background cell), 26 gone: the 14 of `jsp_covered_mono.asm` (deleted), the
6 of the unrolled MONO scratch kernels (no longer assembled), the 5 of
`jsp_screen.asm`'s blit (above) and `bg-mono-pixel-lo` (the MONO
background loop, rewritten: `m5-bg-pixel-lo`).

The first acceptance run caught 314 of 319 (`19e5984` fixes the other 5):

- `spr-next-inc-l` (`cc_record`'s link step, a C2 mutant): since T11 that
  link is followed only in a cell with three or more sprites; it now runs
  in the layouts that put the step across a page (`jsp_frame_sprites`'
  boundary after 7 / 23 bytes), where the plan catches it.
- `v-imask-nr-inc-e` (the IMASK x-aligned scratch kernel's source step):
  since T11 the scratch kernels draw only the sprites below the top one,
  and the plan of 8 rounds no longer reaches the step across a page; the
  mutant runs a plan of 24 (a new selector, `{'n': 24}`), caught.
- `t11-more-link-inc-l` (`cc_more`'s link step over an entry that does not
  cover the cell, between two composited ones) survives the plan in its
  layouts for the reason C4 gave for `cc_second`'s steps (random bytes
  past the table).  `second_scan()` gains kind `'C'`: sprites 2, 17 and 18
  over one cell of row 5, sprite 16 elsewhere on the row, registry 20,
  boundary after 7 bytes; after sprite 2 is composited the scan steps over
  entry 16, whose wrong step reads entry 0's real link and composites the
  end marker instead of sprite 17.  Caught in `2` byte (16 screen bytes)
  and `1` pixel (a stray write); the unmutated library against itself in
  that scenario shows no difference.
- `t11-start-count` and its MONO twin `m5-t11-start` planted the start of
  the count one too high: that is an equivalent mutant, since the one
  entry more composited is the top one itself, and compositing it into the
  scratch before drawing it over the scratch gives the same bytes
  (`(x & m) | g` is idempotent).  Both now plant it one too low (the
  sprite just below the top one is left out), caught.

Acceptance on the final library (`lib/`, `include/` and `tests/` as in
`d558d91`; tools as in `19e5984`):

- `make cpc-oracle` (OLD = `467b30b`, `--n 60`, registry sizes 16, 1, 20):
  `ORACLE: PASS (103680 scenarios, 0 mismatches, 3164 s)`, 244-256
  map-driven layouts per configuration.  Deepest stack use 32 bytes
  (`1_mono` pixel; every other configuration 28 or less; C4: 28).  The
  redraw takes 0.34-0.51 of the baseline's T in the oracle's scenarios
  (C4: 0.41-0.65).
- `make cpc-oracle-mutants` (on `19e5984`): `MUTANTS: PASS (319/319
  caught, 0 survived, 0 errors, 2084 s)`; the first run (on `d558d91`'s
  tools) had 314/319 (above).
- `make cpc-stress`: 18/18 `PASS`, trails unchanged (the arena's move by
  whole pages keeps the scenario: same hashes).
- `make cpc-stress-layouts`: the full set on `2` pixel (228 layouts),
  `1_mono` byte (246) and `1_mono` pixel (245, its `dcb_*` variables
  included); on the other 15 configurations the layouts that put a C5
  variable (`cc_start`, `cc_starta`, `cc_top`, `cc_topa`, `cc_cnt`) or
  `cc_scratch` across a page boundary (17-34 each): all `PASS`, trails
  unchanged.  The stage touches no tile, clear or colour code.
- `make cpc-tests` (cap32): `PASS` (artifact and clip AE 0, the shift
  tests, MONO's new one included); the `1_mono` sprite test's screenshot
  checked by eye (masked balls over the grid, clean).
- `include/jsp.h` unchanged; `include/jsp_rottbl_formula.h`: MONO moves to
  the 1bpp branch (a comment for the ZX).  The 21 ZX binaries
  (`main.tap`, the 16 regression taps, the 4 demos) of `d558d91`
  byte-identical to those of `8976f0f`.
- Image + fixed tables: every configuration grows by the bytes above and
  stays below Mode 2's total.

Notes for users of the library:

- A MONO build's rotation tables are now the 1bpp ones (same size, same
  place, built by `jsp_init`): a program that fills `jsp_rottbl` itself
  must use the 1bpp formula for MONO.
- Registers: as after C4.  `jsp_redraw` uses IY in every configuration and
  the alternate set only in the `_imask` builds; IX and AF' are preserved
  (MONO's kernels use IX and IY, and save IX around each byte column in
  the pixel model).
- `jsp_draw_screen_tile` is unchanged, but nothing in the library calls it
  any more.

### Stage C6, part 1: small tunings (T17, X2)

Branch `opt-cpc-c6a`, on `speed-optimization` `9e0f599` (stages C1-C4
merged), in parallel with stage C5 (`opt-cpc-c5`).  Scope: T17 and X2 in
the per-frame precompute (`lib/cpc/jsp_frame.asm`), the deferred operations
(`lib/cpc/jsp_sprite_defer.asm`), the DTT row walk and the row list
(`lib/cpc/jsp_redraw.asm`) and the non-MONO single-sprite cells
(`lib/cpc/jsp_draw_direct.asm`); not T16 (decided after C5), the covered /
multi-sprite cell dispatch, the scratch kernels, the blit or anything
MONO-specific (C5's).  Targets were picked from `make cpc-bench-profile
PROF_OPTS=-l` on `9e0f599` (NOPs per label), and a change was kept only if
it lowers the NOPs.  One commit per tuning, each measured with the 36 runs
of `cpc-bench-all` on its own commit:

| Commit | Tuning | What changed |
|--------|--------|--------------|
| `362bc31` | T17 (walk) | A dirty row's DTT bytes are scanned unrolled (`ld a,(hl)` / `or a` / `call nz` / `inc l` per byte, no `djnz`), and byte k calls its own 4-byte entry `rd_byte_k + 4 * k`, which sets the column of its first cell (`ld b,8*k`); `rd_byte` no longer derives k from the bytes left, and no longer saves and restores B.  The profile's `rd_scan` and `rd_byte` (1,740 NOPs per iteration in Mode 2) were the walk's largest items after the list. |
| `b6ebfa3` | X2 (Model B) | Pixel model, M1 / M0: the covered range of a single-sprite cell is drawn by one loop per kind of sprite (LOAD1 / MASK2 / IMASK, x-aligned or rotated), with the entry's fields read once and the graphic, screen and background pointers kept in registers (or on the stack across a kernel) and stepped by additions.  It replaces a loop that kept `dcb_j`, `dcb_n`, `dcb_g`, `dcb_scr`, `dcb_bg` in memory, pushed and popped IX around every kernel and re-dispatched on the kind and on j for every byte column: about 190 NOPs per byte column outside the kernel, now 35-50 (by instruction count).  A rotated range is the left border if it starts at j = 0, the middle columns, the right border if it ends at j = w (w != 0), as before; the rotation page and the rowstride are patched into the middle loops' operands (`section smc_user`); the tile's columns after the range are copied from pointers worked out before it. |
| `267719c` | T17 (list) | The row list's `row * 8` is formed in 8 bits (`row` <= 24) and `row * 16` from it; the IMASK builds (cs = 8 always) no longer form `row * 16`. |
| `f55efea` | T17 (byte cells) | Byte model (and Mode 2 pixel), MASK2 / IMASK cells: the BTT entry's address by an 8-bit add with carry (no `push de` / `ld de` / `pop`), and an x-aligned MASK2 sprite keeps the tile for `dk_mask2_n`'s DE on the stack (was: into IY, then back from IY to DE); rotated MASK2 and IMASK take it into IY as before. |
| `bedeb3b` | tests | `cpc-stress`'s arena one more page up, `0x6400-0x9800` (`tests/cpc/test_cpc_stress.c`, the overlap check of `tools/cpc-stress.sh`): `0` pixel's image grew by 173 bytes, and `cpc-stress-layouts`' largest pads pushed it into the arena (`FAIL - the program (to 0x6305) overlaps the arena (0x6300)`).  As in C4, a whole page keeps the page offsets and the PRNG bytes of the arena's pieces: the trails are unchanged.  Also `list-row8-imask`'s pattern fixed (it split a comment, and the mutant did not build). |
| `fcee774` | tools | The mutant `dc-tile-carry` replaced by `dc-tile-hi` (below). |
| `5d7d97d` | docs | This section (part 1 alone, on C4). |
| `4b93ec3` | merge | `speed-optimization` (`b6ba8d1`, stage C5) merged in (below). |

**The merge with C5** (`4b93ec3`).  Five files conflicted; what was kept:

- `lib/cpc/jsp_draw_direct.asm`: C5's `dc_top` (the byte model's top
  sprite of a multi-sprite cell, T11) entered `dc_mask` at `dc_mask_go`
  with the scratch in IY, where C4's `dc_mask` left the tile; part 1's
  `dc_mask` leaves it in DE (MASK2) or IY (IMASK).  `dc_mask_go` now
  follows that: `dc_top` sets `DE = cc_scratch` in the MASK2 builds and
  `IY = cc_scratch` in the IMASK ones, and the rest (`dc_mask2_nr`'s stack,
  `dc_mask2_rot`'s IY) works as for a tile.  C5's `dc_single_bg` (the pixel
  model's top sprite over the scratch) enters the part-1 range code with
  the same registers as C5's (IX, HL = cell, DE = the background, B = col,
  the loop's BC on the stack); its exit (`dcb_done`) is the same.  One
  conflict git did not show: C5's unrolled `dcb_copy` (X4) uses BC, and
  part 1's range code kept B = j0 across the copy of the columns before
  the range; those columns exist only when the range starts at the
  sprite's column 0, so `ld b,0` after that copy restores it.
- `lib/cpc/jsp_redraw.asm` merged without conflict (C5: the background
  blit, `RD_BG_COLUMN`, no `rd_bg_blit`; part 1: the scan and the list's
  `row * 8`); nothing of C5 reads `rd_smc_scan`, which part 1 removed.
- `tests/cpc/test_cpc_stress.c`, `tools/cpc-stress.sh`: C5's arena,
  `0x6600-0x9A00`, above part 1's `0x6400-0x9800`; the combined programs
  and the layouts' pads fit below it (`cpc-stress-layouts` checks it), and
  the trails are unchanged.
- `tools/cpc-oracle/mutants.py`: both sets; C5's `x4-dcb-copy-*` replace
  part 1's `dcb-copy-lines` (the loop it mutated is gone), and the old
  `dcb-*` mutants C5 still carried stay out (part 1 rewrote that code).
  `t11-top-bg` is split (`t11-top-bg` on IY in `1_imask` byte,
  `t11-top-bg-de` on DE in `2` byte) and `dcb-before-j0` is new (the
  `ld b,0` above).  Every mutant applies to the merged sources.
- This document: STATUS (C5 done, C6 in progress), the RESULTS LOG rows of
  both stages, C5's section before this one.

The register and ISR contract is unchanged: IX is saved by `jsp_redraw` as
before (the pixel-model cells now use it as a counter or a column pointer
without saving it per kernel), IY is not preserved, AF' is never used, and
the alternate set is used as before (the IMASK middle loop keeps the screen
and the background in BC' and HL', as its kernel always did).  The pixel-model
cells keep a graphic pointer (or, in the x-aligned IMASK loop, a rowstride)
on the stack across a kernel call, where the old loop kept IX: deepest stack
use in the oracle 28 bytes, as in C4 (after the merge 32 in `1_mono`
pixel, from C5's MONO kernels, as in C5; 28 or less elsewhere).  `include/jsp.h` is unchanged.

**B mixed, T per iteration**, measured with `make cpc-bench-all` (36
runs) on the merge, `4b93ec3`, and on C5's final library, `b6ba8d1`.
The C4 column is the C4 section's figures (the library of `9e0f599`:
`z88dk-ticks` is exact, and six of its runs repeated on `9e0f599` gave
the same T, NOPs and image); "C6a on C4" is part 1 alone, `f55efea`,
before the merge, in brackets its gain over C4; "C5 + C6a" has in
brackets its gain over C5, the last column the same in percent:

| Config          |      C4 | C6a on C4 (`f55efea`) | C5 (`b6ba8d1`) | C5 + C6a (`4b93ec3`) |  vs C5 |
|-----------------|--------:|----------------------:|---------------:|---------------------:|-------:|
| `2` pixel       |  97,748 |       95,099 (-2,649) |         96,210 |      93,571 (-2,639) |  -2.7% |
| `1` pixel       | 155,041 |      146,965 (-8,076) |        149,970 |     141,797 (-8,174) |  -5.5% |
| `1_mono` pixel  | 346,829 |      345,173 (-1,656) |        165,528 |     163,865 (-1,662) |  -1.0% |
| `0` pixel       | 237,285 |     213,555 (-23,730) |        224,577 |    199,783 (-24,794) | -11.0% |
| `2_fast` pixel  |  83,263 |       80,388 (-2,875) |         81,650 |      78,787 (-2,864) |  -3.5% |
| `0_fast` pixel  | 179,141 |     161,820 (-17,322) |        169,175 |    151,180 (-17,996) | -10.6% |
| `1_fast` pixel  | 122,770 |      115,456 (-7,314) |        118,273 |     110,894 (-7,379) |  -6.2% |
| `1_imask` pixel | 151,468 |      143,686 (-7,782) |        146,477 |     138,621 (-7,856) |  -5.4% |
| `0_imask` pixel | 228,092 |     203,382 (-24,710) |        215,762 |    189,976 (-25,786) | -12.0% |
| `2` byte        |  97,748 |       95,097 (-2,651) |         96,210 |      93,571 (-2,638) |  -2.7% |
| `1` byte        | 141,023 |      137,978 (-3,045) |        137,705 |     134,648 (-3,057) |  -2.2% |
| `1_mono` byte   | 345,022 |      342,426 (-2,596) |        158,774 |     156,176 (-2,598) |  -1.6% |
| `0` byte        | 235,040 |      231,573 (-3,467) |        226,170 |     222,725 (-3,445) |  -1.5% |
| `2_fast` byte   |  83,263 |       80,391 (-2,872) |         81,650 |      78,787 (-2,863) |  -3.5% |
| `0_fast` byte   | 186,983 |      182,580 (-4,403) |        181,309 |     176,913 (-4,395) |  -2.4% |
| `1_fast` byte   | 116,231 |      112,842 (-3,389) |        113,828 |     110,414 (-3,413) |  -3.0% |
| `1_imask` byte  | 138,088 |      135,019 (-3,069) |        134,866 |     131,810 (-3,056) |  -2.3% |
| `0_imask` byte  | 227,880 |      224,413 (-3,467) |        219,617 |     216,149 (-3,468) |  -1.6% |

**B mixed, NOPs (caprice32 model)**

| Config          |     C4 | C6a on C4 (`f55efea`) | C5 (`b6ba8d1`) | C5 + C6a (`4b93ec3`) |  vs C5 |
|-----------------|-------:|----------------------:|---------------:|---------------------:|-------:|
| `2` pixel       | 27,691 |         26,872 (-819) |         27,264 |        26,446 (-818) |  -3.0% |
| `1` pixel       | 43,886 |       41,409 (-2,477) |         42,543 |      40,034 (-2,509) |  -5.9% |
| `1_mono` pixel  | 99,894 |         99,400 (-494) |         46,387 |        45,892 (-494) |  -1.1% |
| `0` pixel       | 67,086 |       60,038 (-7,048) |         63,666 |      56,302 (-7,365) | -11.6% |
| `2_fast` pixel  | 23,709 |         22,828 (-881) |         23,274 |        22,393 (-881) |  -3.8% |
| `0_fast` pixel  | 51,266 |       46,100 (-5,166) |         48,651 |      43,282 (-5,368) | -11.0% |
| `1_fast` pixel  | 35,022 |       32,792 (-2,230) |         33,872 |      31,624 (-2,248) |  -6.6% |
| `1_imask` pixel | 42,774 |       40,400 (-2,374) |         41,459 |      39,054 (-2,405) |  -5.8% |
| `0_imask` pixel | 64,350 |       57,041 (-7,309) |         61,054 |      53,425 (-7,629) | -12.5% |
| `2` byte        | 27,691 |         26,872 (-819) |         27,264 |        26,446 (-818) |  -3.0% |
| `1` byte        | 39,945 |         38,990 (-955) |         39,013 |        38,058 (-955) |  -2.4% |
| `1_mono` byte   | 99,846 |         99,071 (-775) |         44,486 |        43,710 (-775) |  -1.7% |
| `0` byte        | 66,386 |       65,274 (-1,112) |         63,866 |      62,757 (-1,109) |  -1.7% |
| `2_fast` byte   | 23,709 |         22,828 (-881) |         23,274 |        22,393 (-881) |  -3.8% |
| `0_fast` byte   | 53,469 |       52,076 (-1,393) |         51,862 |      50,468 (-1,394) |  -2.7% |
| `1_fast` byte   | 33,216 |       32,155 (-1,061) |         32,553 |      31,492 (-1,062) |  -3.3% |
| `1_imask` byte  | 39,008 |         38,060 (-948) |         38,110 |        37,162 (-948) |  -2.5% |
| `0_imask` byte  | 64,238 |       63,139 (-1,099) |         61,907 |      60,808 (-1,099) |  -1.8% |

**B all-MASK2, T**

| Config          |      C4 | C6a on C4 (`f55efea`) | C5 (`b6ba8d1`) | C5 + C6a (`4b93ec3`) |  vs C5 |
|-----------------|--------:|----------------------:|---------------:|---------------------:|-------:|
| `2` pixel       | 111,262 |      108,327 (-2,935) |        110,301 |     107,380 (-2,921) |  -2.6% |
| `1` pixel       | 175,558 |      168,829 (-6,729) |        171,733 |     164,948 (-6,785) |  -4.0% |
| `1_mono` pixel  | 389,493 |      387,837 (-1,656) |        193,029 |     191,366 (-1,662) |  -0.9% |
| `0` pixel       | 268,438 |     246,636 (-21,802) |        258,527 |    235,796 (-22,731) |  -8.8% |
| `2_fast` pixel  |  89,021 |       85,533 (-3,488) |         87,556 |      84,077 (-3,479) |  -4.0% |
| `0_fast` pixel  | 196,655 |     180,966 (-15,689) |        187,179 |    170,924 (-16,256) |  -8.7% |
| `1_fast` pixel  | 131,000 |      124,193 (-6,807) |        126,696 |     119,838 (-6,858) |  -5.4% |
| `1_imask` pixel | 165,408 |      159,644 (-5,764) |        161,689 |     155,918 (-5,770) |  -3.6% |
| `0_imask` pixel | 252,813 |     229,437 (-23,376) |        243,267 |    218,886 (-24,381) | -10.0% |
| `2` byte        | 111,263 |      108,324 (-2,939) |        110,301 |     107,381 (-2,920) |  -2.6% |
| `1` byte        | 165,165 |      161,615 (-3,550) |        163,420 |     159,872 (-3,548) |  -2.2% |
| `1_mono` byte   | 386,094 |      383,498 (-2,596) |        186,508 |     183,910 (-2,598) |  -1.4% |
| `0` byte        | 273,046 |      268,155 (-4,891) |        269,303 |     264,476 (-4,827) |  -1.8% |
| `2_fast` byte   |  89,021 |       85,536 (-3,485) |         87,556 |      84,078 (-3,478) |  -4.0% |
| `0_fast` byte   | 211,120 |      204,395 (-6,725) |        207,764 |     201,022 (-6,742) |  -3.2% |
| `1_fast` byte   | 127,962 |      123,368 (-4,594) |        125,994 |     121,371 (-4,623) |  -3.7% |
| `1_imask` byte  | 157,259 |      153,880 (-3,379) |        155,634 |     152,268 (-3,366) |  -2.2% |
| `0_imask` byte  | 260,719 |      256,720 (-3,999) |        257,401 |     253,401 (-4,000) |  -1.6% |

**B all-MASK2, NOPs**

| Config          |      C4 | C6a on C4 (`f55efea`) | C5 (`b6ba8d1`) | C5 + C6a (`4b93ec3`) |  vs C5 |
|-----------------|--------:|----------------------:|---------------:|---------------------:|-------:|
| `2` pixel       |  31,490 |         30,548 (-942) |         31,229 |        30,289 (-940) |  -3.0% |
| `1` pixel       |  49,569 |       47,508 (-2,061) |         48,585 |      46,506 (-2,079) |  -4.3% |
| `1_mono` pixel  | 111,703 |        111,208 (-495) |         53,811 |        53,316 (-494) |  -0.9% |
| `0` pixel       |  75,876 |       69,404 (-6,472) |         73,270 |      66,522 (-6,748) |  -9.2% |
| `2_fast` pixel  |  25,472 |       24,376 (-1,096) |         25,082 |      23,985 (-1,097) |  -4.4% |
| `0_fast` pixel  |  56,522 |       51,860 (-4,662) |         54,083 |      49,253 (-4,831) |  -8.9% |
| `1_fast` pixel  |  37,507 |       35,444 (-2,063) |         36,421 |      34,344 (-2,077) |  -5.7% |
| `1_imask` pixel |  46,468 |       44,726 (-1,742) |         45,522 |      43,771 (-1,751) |  -3.8% |
| `0_imask` pixel |  70,948 |       64,042 (-6,906) |         68,472 |      61,270 (-7,203) | -10.5% |
| `2` byte        |  31,490 |         30,548 (-942) |         31,229 |        30,289 (-940) |  -3.0% |
| `1` byte        |  46,735 |       45,564 (-1,171) |         46,257 |      45,092 (-1,166) |  -2.5% |
| `1_mono` byte   | 111,389 |        110,614 (-775) |         51,970 |        51,195 (-775) |  -1.5% |
| `0` byte        |  77,264 |       75,610 (-1,654) |         76,223 |      74,586 (-1,637) |  -2.1% |
| `2_fast` byte   |  25,472 |       24,376 (-1,096) |         25,082 |      23,985 (-1,097) |  -4.4% |
| `0_fast` byte   |  60,807 |       58,598 (-2,209) |         59,902 |      57,686 (-2,216) |  -3.7% |
| `1_fast` byte   |  36,798 |       35,313 (-1,485) |         36,269 |      34,783 (-1,486) |  -4.1% |
| `1_imask` byte  |  44,259 |       43,156 (-1,103) |         43,822 |      42,719 (-1,103) |  -2.5% |
| `0_imask` byte  |  73,277 |       71,913 (-1,364) |         72,372 |      71,008 (-1,365) |  -1.9% |

**Image** (`__tail - __head` of the benchmark, bytes):

| Config          |    C4 | C6a on C4 (`f55efea`) | C5 (`b6ba8d1`) | C5 + C6a (`4b93ec3`) |  vs C5 |
|-----------------|------:|----------------------:|---------------:|---------------------:|-------:|
| `2` pixel       | 6,807 |           6,884 (+77) |          6,967 |          7,043 (+76) |  +76 B |
| `1` pixel       | 7,394 |          7,587 (+193) |          7,580 |         7,775 (+195) | +195 B |
| `1_mono` pixel  | 6,438 |           6,463 (+25) |          8,432 |          8,457 (+25) |  +25 B |
| `0` pixel       | 7,814 |          7,987 (+173) |          8,072 |         8,247 (+175) | +175 B |
| `2_fast` pixel  | 5,827 |           5,901 (+74) |          5,987 |          6,060 (+73) |  +73 B |
| `0_fast` pixel  | 6,971 |           6,987 (+16) |          7,229 |          7,247 (+18) |  +18 B |
| `1_fast` pixel  | 6,433 |           6,469 (+36) |          6,619 |          6,657 (+38) |  +38 B |
| `1_imask` pixel | 7,221 |          7,429 (+208) |          7,407 |         7,617 (+210) | +210 B |
| `0_imask` pixel | 7,334 |          7,522 (+188) |          7,592 |         7,782 (+190) | +190 B |
| `2` byte        | 6,801 |           6,878 (+77) |          6,961 |          7,037 (+76) |  +76 B |
| `1` byte        | 7,220 |           7,297 (+77) |          7,380 |          7,456 (+76) |  +76 B |
| `1_mono` byte   | 6,327 |           6,402 (+75) |          8,128 |          8,203 (+75) |  +75 B |
| `0` byte        | 7,519 |           7,596 (+77) |          7,679 |          7,755 (+76) |  +76 B |
| `2_fast` byte   | 5,821 |           5,895 (+74) |          5,981 |          6,054 (+73) |  +73 B |
| `0_fast` byte   | 6,574 |           6,648 (+74) |          6,734 |          6,807 (+73) |  +73 B |
| `1_fast` byte   | 6,157 |           6,231 (+74) |          6,317 |          6,390 (+73) |  +73 B |
| `1_imask` byte  | 7,026 |           7,100 (+74) |          7,186 |          7,260 (+74) |  +74 B |
| `0_imask` byte  | 7,018 |           7,092 (+74) |          7,178 |          7,252 (+74) |  +74 B |

**Phase A** (the full redraw, no sprite) changes in `362bc31` only, where
every DTT byte is dirty: on C4, 1,027,888 to 1,016,288 T in Mode 2 and the
byte model (-1.1%), 926,488 to 920,513 in `1` pixel, 991,488 to 985,513 in
`1_mono` pixel, 831,363 to 827,638 in `0` pixel; after the merge the same
11,600 / 5,975 / 3,725 T off C5's (899,888 to 888,288 T in Mode 2 and the
byte model, 1,130,888 to 1,119,288 in `1_mono` byte).

Per tuning, measured on C4 before the merge (each commit against the one
before it; the merge keeps every gain, within a few T, and in M0 pixel a
little more, 7,365 against 7,048 NOPs in `0` pixel):

**The scan** (`362bc31`) saves per DTT byte of a dirty row, so it depends on
the row's width: 666-769 NOPs per iteration where a row has 10 DTT bytes
(the byte model, Mode 2 pixel, `2_fast`), 422 in M1 pixel (5 bytes), 317 in
M0 pixel (3), about 2.4% in Mode 2; MONO gets it too (the walk is common).
The unrolled scan and the entries cost 75 / 25 / 5 bytes for 10 / 5 / 3
bytes per row.

**The Model B loops** (`b6ebfa3`) only change the pixel model's M1 and M0
builds (`2` pixel and `2_fast` pixel draw their cells by the byte-model
path): 1,736-1,983 NOPs (3.9-4.7% of T) in Mode 1, 4,777-6,847 NOPs
(9.0-10.2% of T) in Mode 0, where a cell has 4 byte columns; for 168
bytes in the rotating builds, 187 in the `_imask` ones and 11 in FAST
(x-aligned loops only).

**Row * 8** (`267719c`) takes 72 NOPs (252 T) everywhere and 144 NOPs
(528-531 T) in the `_imask` builds, which no longer form `row * 16`; 0 or
-4 bytes.

**The BTT tile** (`f55efea`) only changes byte-model MASK2 and IMASK cells
(LOAD1 never reads the background; the pixel model has its own path):
80-552 NOPs on the mixed workload, 204-1,368 on the all-MASK2 one (most in
Mode 0 and FAST, whose benchmark has the most byte-model MASK2 cells), for
-1 to +3 bytes.

No commit raises the NOPs of any configuration on either workload: each is
a gain or zero in all 18.  The merge over C5, mixed workload: 3.0% of the
NOPs in Mode 2, 1.7-3.8% in the other byte-model builds, 5.8-6.6% in M1
pixel, 11.0-12.5% in M0 pixel, 1.1-1.7% in MONO (the walk and the list
only, the same NOPs as on C4, a larger share of C5's faster MONO); image
+18 to +210 bytes (+73 to +76 in the byte model).

Mutants: 308 on part 1 alone (C4: 271), 358 after the merge (C5's 319, part 1's, and the two of the merge above).  The 8 mutants of the rewritten code are gone
(`scan-b-not-saved`, `dcb-g0`, `dcb-j-step`, `dcb-scr-step`,
`dcb-bg-step`, `dcb-ix-lost`, `dcb-left-borrow`, `dcb-rb-page`) and 45 are
new: 4 of the scan (`scan-hl-not-saved`, `scan-k-col`, `scan-k-entry`,
`scan-k-fallthrough`; `scan-count` rewritten), 36 of the Model B loops
(`dcb-*`: each loop's first graphic, counter, and graphic, screen and
background steps, including the 8-bit steps of a background column that
crosses a page (`dcb-after-bg-8bit`, `dcb-m2r-bg-8bit`, `dcb-m2n-bg-inc-e`),
the left and right borders and their pages, the patched operands
(`dcb-rot-pg-patch`, `dcb-rot-rs-patch`), the columns after the range,
FAST's dispatch, the x-aligned IMASK loop's stacked rowstride
(`dcb-imn-stack`) and a value left below SP (`dcb-below-sp`)), 2 of the
row list (`list-row16`, `list-row8-imask`; `list-row8` rewritten) and 3 of
the BTT tile (`dc-tile-hi`, `dc-m2nr-tile`, `dc-m2rot-tile`; `dc-tile` and
`dc-m2nr-j` rewritten).  The carry of the tile's 8-bit add has no mutant:
the BTT starts a page (`0xA200`), so the low byte's add never carries and
dropping the `adc`'s carry is equivalent (the first `dc-tile-carry`
survived for that reason; `dc-tile-hi` takes the high byte from the wrong
register instead).  The rewritten code reads the frame entry at fixed
offsets from IX, as C4's did, and steps no pointer through
`jsp_frame_sprites`, so no new mutant needs the registry-20 scenario; a
screen byte column is still stepped by `inc c` (a cell never straddles a
256-byte page of the screen, as in C4).

Anchors changed by this part: `cpc-stress`'s arena (`bedeb3b`, above).
The stress-layout generator lists any library label outside the code
section as a data object, so the Model B loops' patched operands
(`section smc_user`) are swept like the other objects.

Candidates for part 2 (not done here; NOPs per iteration of the mixed
workload, Mode 2 unless said, from the `9e0f599` profiles, before C5;
estimates, not measurements; C5 changed `jsp_covered.asm`, so the
`cc_first` / `cc_second` figure wants a new profile):

- **The row list reused for the next row** when no entry starts or ends
  between them, as on the ZX: the list build is about 2,490 NOPs in Mode 2;
  estimated 400-600 saved (1.5-2%).  It needs a per-row start / end test
  in the frame pass and keeps the list across rows, a structural change of
  C2's T6 rather than a small tuning: not attempted in this part.
- **`jsp_frame_sprites` aligned to 16 bytes**, so that every step through
  the entries (frame pass, list build, `cc_first` / `cc_second`) can be
  `inc l` / `add a,n` in 8 bits: tens of NOPs per sprite and per covered
  cell.  It changes the layout contract that the oracle's and the stress
  layouts sweep (the table's page boundary); the user's decision.
- **`cc_first` / `cc_second`** (`lib/cpc/jsp_covered.asm`, out of this
  part's scope): the scan for the first and second covering entries is
  about 2,700 NOPs in Mode 2 (`cc_first`, `cc_second` and their `_found`
  labels), the largest item outside the kernels and the list.
- **The byte model's `j * rowstride` by repeated additions**
  (`dc_*_mul` in `dc_single`): about 3,400 NOPs in `0` byte, 900 in `1`
  byte (the loop runs j times per cell, and Mode 0's sprites have the most
  byte columns); a counter in A instead of B, or the graphic of the
  previous column cached, are the options.  In scope, not attempted in this
  part.
- **The clean-row walk**: about 800 NOPs in Mode 2 for rows whose DTT bytes
  are all clean; a per-row summary was rejected in C1 and an unrolled OR
  of the row's bytes does not pay for itself.
- **The frame pass**: about 10 NOPs per sprite of re-reads through IY.
- **`dk_mask2_b` with the graphic in IX**: 1 NOP per line, but it changes a
  kernel contract that C5's T11 now shares (`dc_top`, `dc_single_bg`).
- **The deferred operations**: shifts and the alignment of the mask table,
  a few NOPs per call.

Acceptance of part 1 alone, before the merge (`lib/` and `include/` of
`f55efea`): `make cpc-oracle` PASS (103,680 scenarios, 0 mismatches,
deepest stack 28 bytes), `make cpc-oracle-mutants` PASS (308/308, on
`fcee774`), `make cpc-stress` 18/18 PASS, `make cpc-stress-layouts` (`2`
pixel the full set, the others the objects part 1 moved or added) 18/18
PASS, `make cpc-tests` PASS, the 21 ZX taps identical to `9e0f599`'s; the
independent review: PASS, no findings.

Acceptance of the merge (`4b93ec3`, `lib/` as committed):

- `make cpc-oracle` (OLD = `467b30b`, `--n 60`, registry sizes 16, 1, 20):
  `ORACLE: PASS (103680 scenarios, 0 mismatches, 3058 s)`, 252-256
  map-driven layouts per configuration.  Deepest stack use 32 bytes
  (`1_mono` pixel, as in C5; every other configuration 28 or less).  The
  redraw takes 0.33-0.50 of the baseline's T in the oracle's scenarios
  (C5: 0.34-0.51).
- `make cpc-oracle-mutants`: `PASS (358/358 caught, 0 survived, 0
  errors)`; the merge's own (`t11-top-bg`, `t11-top-bg-de`,
  `dcb-before-j0`) are caught in `1_imask` byte, `2` byte and `1` pixel.
- `make cpc-stress`: 18/18 `PASS`, trails unchanged (the hashes of C5 and
  of part 1).
- `make cpc-stress-layouts`: 18/18 `PASS`, trails unchanged: `2` pixel the
  full set (234 layouts); every other configuration the layouts that put
  across a page boundary an object of the code part 1 or the merge changed
  (`dcb_*`, `dc_single`, `dc_single_bg`, `rd_byte_k`, `rd_scan`, `rd_byte`,
  `cc_scratch`, `cc_top_draw`): 215-248 layouts in the M1 / M0 pixel
  builds (nearly the full set: the range code is most of their sweep),
  60-72 in the others.  No program reached the arena.
- ZX identity: the 21 ZX taps (`main`, the 16 regression tests, the 4
  demos) byte-identical to `b6ba8d1`'s.
- `make cpc-tests` (cap32): `PASS` (shift unit tests, artifact and clip
  AE 0).

### Stage C6, part 2: one-sprite rows, MONO, list reuse (T17, X2; T16 decided)

Branch `opt-cpc-c6b`, on `speed-optimization` `de73510` (C1-C5 and C6
part 1 merged).  Scope: T16 decided on measurements; MONO's per-column
dispatch and single-sprite cells against Mode 1's; part 1's candidates
(`cc_first` / `cc_second`, the byte model's `dc_*_mul`, the row list
reused); a regression test for the public `jsp_draw_screen_tile`.  Targets
were picked from a fresh `make cpc-bench-profile PROF_OPTS=-l` of
`de73510` (NOPs per label); a change was kept only if it lowers the NOPs.
One commit per technique, each measured with the 36 runs of
`cpc-bench-all` on its own commit:

| Commit | Technique | What changed |
|--------|-----------|--------------|
| `409f489` | tests | `make cpc-scrtile-check` (in `cpc-tests`): `tests/cpc/test_cpc_scrtile.c` blits a checkerboard of an asymmetric tile (pen 1: the first line full, and the left pixel of the other seven) with the public `jsp_draw_screen_tile` and is screenshot in cap32 against `tests/refs/cpc/scrtile/`, in `2`, `1`, `0` pixel and `1_mono` pixel and byte (the call had no test of its own: the redraw's blit is inline). |
| `1877e8f` | T17 (one entry) | A dirty row whose list has one entry sends a covered cell straight to `dc_single`: no scan for a second entry.  The list build counts the entries it links in IXL (IX is free there: `jsp_redraw` saved it) and patches the `jp` after `cc_first_found` (`rd_smc_one`) to `dc_single` or to the second scan (`cc_second_go`).  The profile's `cc_first` / `cc_second` and their `_found` labels were 2,670-2,800 NOPs per iteration in the pixel builds and 7,900 in `0` byte; 8.5 of the 12 dirty rows of an iteration have a list of one entry. |
| `e7b87f4` | T17 (two entries) | A list of two entries that share no column (neither one's `cmin` is a column of the other) does the same: every covered cell of the row is covered by one sprite.  The test runs once per list, at the end of the build (2.3 rows of an iteration in Mode 2, 1.8 in `0` byte). |
| `18d95c2` | X2 (MONO dispatch) | `dc_col` (MONO's sprite column into a byte column) dispatches on the kind first (LOAD1 block, then MASK2), so each kernel is reached by one test of the kind and one of the rotation; a rotated column with ps = 0 (the left half of a byte column) stops its repeated addition of the rowstride at the column on its left (the `this` column is that + rowstride), one copy of that code per kernel (macro `DC_R0`), no kernel address kept on the stack; the rowstride is read once.  The byte model's `dc_single` no longer fetches the tile for a LOAD1 cell (LOAD1 does not read the background) and takes the BTT entry by an 8-bit add, as the other builds do since part 1.  Profile at `de73510`: `dc_single` 4,738 NOPs in `1_mono` byte, `dc_col*` 3,100. |
| `c218665` | X2 (MONO pixel cell) | Pixel model: the two byte columns of a MONO cell (one sprite) are written by straight-line code, one copy for a cell over the tile (`dc_single`) and one for a cell over the scratch (`dc_single_bg`), with the screen, the background and the column's pixel half (pb) in registers: no `dcb_kcol` / `dcb_setcol` subroutines and no `dcb_scr`, `dcb_bg`, `dcb_bgstep` variables (8,780 NOPs per iteration in `dc_single_bg` alone at `de73510`). |
| `6b6500c` | T17 (MONO `cb_g`) | MONO pixel, cells of two or more sprites: `cc_record` no longer works out and steps the graphic of the byte column (`cb_g`), which MONO's `mc_col` never read (it finds its own from j); `IFNDEF CPC_MODE1_MONO`. |
| `cc5ad9d` | T17 (list reuse) | A dirty row right below a listed one reuses that list when no frame entry starts on it and none ended on the row above, as on the ZX: each listed entry's rowgraph is stepped by its cs (8, or 16 for MASK2; always 8 in the IMASK builds), nothing else.  `jsp_redraw` marks, once per redraw, the rows where an entry starts (`rmin`) and the rows after one ends (`rmin + nrows`) in a 26-byte change map (`rd_chg`), tagged with a generation number (`rd_gen`, incremented per redraw) instead of cleared; `rd_last` holds the row of the last list built (0xFE at the start of a redraw, so that row 0 never reuses).  5.4 of the 12 dirty rows of an iteration reuse (simulated on the scenario, all modes). |
| `54338e6` | tests | `cpc-stress`'s arena one more page up, `0x6700-0x9B00` (`tests/cpc/test_cpc_stress.c`, the overlap check of `tools/cpc-stress.sh`): `1_mono` pixel's image grew by 373 bytes, and its largest `cpc-stress-layouts` pad pushed it 1 byte into the arena (`the program (to 0x6601) overlaps the arena (0x6600)`).  As in C4 and C6 part 1, a whole page keeps the page offsets and the PRNG bytes of the arena's pieces: the trails are unchanged. |
| (this) | docs | This section, STATUS, the RESULTS LOG rows. |

`tools/cpc-stress-layouts.pl` lists `rd_chg` in its table of swept
entries (26: the boundary at every offset inside it, not 16 at most).

The C sources above the converted routines (the reference comments of
`jsp_redraw.asm`, `jsp_covered.asm`, `jsp_draw_mono.asm`) follow each
change.  The register and ISR contract is unchanged: IX is saved by
`jsp_redraw` as before, and the list build now uses IXL as its entry
counter; IY is not preserved; AF' is never used; the alternate set is used
as before.  MONO pixel's single-sprite cell keeps the frame entry (IX) and
the column pair (DE) on the stack across `dc_col`; the deepest stack use in
the oracle is 30 bytes in `1_mono` pixel (32 at `de73510`) and 28 or less
elsewhere.  `include/jsp.h` is unchanged.

**B mixed, T per iteration** (`make cpc-bench-all`, 36 runs, on each
commit; the columns between the first and the last are each commit's
change over the one before it, in commit order; "vs C6a" is the last
against the first):

| Config          | C6a (`de73510`) | one entry | two entries | MONO dispatch | MONO pixel cell | MONO `cb_g` | list reuse | final (`cc5ad9d`) | vs C6a |
|-----------------|----------------:|----------:|------------:|--------------:|----------------:|------------:|-----------:|------------------:|-------:|
| `2` pixel       |          93,571 |    -1,270 |      -1,482 |             0 |               0 |           0 |     -2,046 |            88,773 |  -5.1% |
| `1` pixel       |         141,797 |    -1,310 |      -1,299 |             0 |               0 |           0 |     -2,042 |           137,146 |  -3.3% |
| `1_mono` pixel  |         163,865 |    -1,312 |      -1,288 |        -2,427 |         -14,068 |         -53 |     -2,017 |           142,700 | -12.9% |
| `0` pixel       |         199,783 |    -1,368 |      -1,047 |             0 |               0 |           0 |     -2,018 |           195,350 |  -2.2% |
| `2_fast` pixel  |          78,787 |      -662 |        -994 |             0 |               0 |           0 |     -2,014 |            75,117 |  -4.7% |
| `0_fast` pixel  |         151,180 |    -1,244 |      -1,011 |             0 |               0 |           0 |     -2,039 |           146,886 |  -2.8% |
| `1_fast` pixel  |         110,894 |    -1,054 |      -1,132 |             0 |               0 |           0 |     -2,035 |           106,673 |  -3.8% |
| `1_imask` pixel |         138,621 |    -1,310 |      -1,312 |             0 |               0 |           0 |     -1,868 |           134,131 |  -3.2% |
| `0_imask` pixel |         189,976 |    -1,368 |      -1,048 |             0 |               0 |           0 |     -1,884 |           185,676 |  -2.3% |
| `2` byte        |          93,571 |    -1,271 |      -1,482 |             0 |               0 |           0 |     -2,044 |            88,774 |  -5.1% |
| `1` byte        |         134,648 |    -2,699 |      -2,503 |             0 |               0 |           0 |     -2,037 |           127,409 |  -5.4% |
| `1_mono` byte   |         156,176 |    -2,709 |      -2,494 |        -6,935 |               0 |           0 |     -2,024 |           142,014 |  -9.1% |
| `0` byte        |         222,725 |    -5,688 |      -4,159 |             0 |               0 |           0 |     -2,041 |           210,837 |  -5.3% |
| `2_fast` byte   |          78,787 |      -663 |        -981 |             0 |               0 |           0 |     -2,022 |            75,121 |  -4.7% |
| `0_fast` byte   |         176,913 |    -5,213 |      -3,938 |             0 |               0 |           0 |     -2,035 |           165,727 |  -6.3% |
| `1_fast` byte   |         110,414 |    -2,174 |      -2,154 |             0 |               0 |           0 |     -2,020 |           104,066 |  -5.7% |
| `1_imask` byte  |         131,810 |    -2,712 |      -2,504 |             0 |               0 |           0 |     -1,888 |           124,706 |  -5.4% |
| `0_imask` byte  |         216,149 |    -5,690 |      -4,158 |             0 |               0 |           0 |     -1,887 |           204,414 |  -5.4% |

**B mixed, NOPs**

| Config          | C6a (`de73510`) | one entry | two entries | MONO dispatch | MONO pixel cell | MONO `cb_g` | list reuse | final (`cc5ad9d`) | vs C6a |
|-----------------|----------------:|----------:|------------:|--------------:|----------------:|------------:|-----------:|------------------:|-------:|
| `2` pixel       |          26,446 |      -390 |        -448 |             0 |               0 |           0 |       -560 |            25,048 |  -5.3% |
| `1` pixel       |          40,034 |      -402 |        -394 |             0 |               0 |           0 |       -559 |            38,679 |  -3.4% |
| `1_mono` pixel  |          45,892 |      -402 |        -393 |          -663 |          -4,221 |         -14 |       -557 |            39,642 | -13.6% |
| `0` pixel       |          56,302 |      -420 |        -319 |             0 |               0 |           0 |       -553 |            55,010 |  -2.3% |
| `2_fast` pixel  |          22,393 |      -210 |        -300 |             0 |               0 |           0 |       -555 |            21,328 |  -4.8% |
| `0_fast` pixel  |          43,282 |      -383 |        -307 |             0 |               0 |           0 |       -559 |            42,033 |  -2.9% |
| `1_fast` pixel  |          31,624 |      -323 |        -347 |             0 |               0 |           0 |       -559 |            30,395 |  -3.9% |
| `1_imask` pixel |          39,054 |      -402 |        -394 |             0 |               0 |           0 |       -518 |            37,740 |  -3.4% |
| `0_imask` pixel |          53,425 |      -420 |        -318 |             0 |               0 |           0 |       -519 |            52,168 |  -2.4% |
| `2` byte        |          26,446 |      -390 |        -448 |             0 |               0 |           0 |       -560 |            25,048 |  -5.3% |
| `1` byte        |          38,058 |      -818 |        -749 |             0 |               0 |           0 |       -559 |            35,932 |  -5.6% |
| `1_mono` byte   |          43,710 |      -818 |        -748 |        -2,076 |               0 |           0 |       -559 |            39,509 |  -9.6% |
| `0` byte        |          62,757 |    -1,702 |      -1,237 |             0 |               0 |           0 |       -559 |            59,259 |  -5.6% |
| `2_fast` byte   |          22,393 |      -210 |        -300 |             0 |               0 |           0 |       -554 |            21,329 |  -4.8% |
| `0_fast` byte   |          50,468 |    -1,561 |      -1,171 |             0 |               0 |           0 |       -559 |            47,177 |  -6.5% |
| `1_fast` byte   |          31,492 |      -659 |        -646 |             0 |               0 |           0 |       -557 |            29,630 |  -5.9% |
| `1_imask` byte  |          37,162 |      -819 |        -749 |             0 |               0 |           0 |       -519 |            35,075 |  -5.6% |
| `0_imask` byte  |          60,808 |    -1,702 |      -1,237 |             0 |               0 |           0 |       -518 |            57,351 |  -5.7% |

**B all-MASK2, T**

| Config          | C6a (`de73510`) | one entry | two entries | MONO dispatch | MONO pixel cell | MONO `cb_g` | list reuse | final (`cc5ad9d`) | vs C6a |
|-----------------|----------------:|----------:|------------:|--------------:|----------------:|------------:|-----------:|------------------:|-------:|
| `2` pixel       |         107,380 |    -1,270 |      -1,482 |             0 |               0 |           0 |     -2,022 |           102,606 |  -4.4% |
| `1` pixel       |         164,948 |    -1,310 |      -1,300 |             0 |               0 |           0 |     -2,018 |           160,320 |  -2.8% |
| `1_mono` pixel  |         191,366 |    -1,312 |      -1,288 |        -3,074 |         -14,116 |        -131 |     -1,981 |           169,464 | -11.4% |
| `0` pixel       |         235,796 |    -1,368 |      -1,047 |             0 |               0 |           0 |     -1,975 |           231,406 |  -1.9% |
| `2_fast` pixel  |          84,077 |      -662 |        -994 |             0 |               0 |           0 |     -1,971 |            80,450 |  -4.3% |
| `0_fast` pixel  |         170,924 |    -1,244 |      -1,011 |             0 |               0 |           0 |     -2,015 |           166,654 |  -2.5% |
| `1_fast` pixel  |         119,838 |    -1,054 |      -1,132 |             0 |               0 |           0 |     -2,012 |           115,640 |  -3.5% |
| `1_imask` pixel |         155,918 |    -1,310 |      -1,312 |             0 |               0 |           0 |     -1,868 |           151,428 |  -2.9% |
| `0_imask` pixel |         218,886 |    -1,368 |      -1,048 |             0 |               0 |           0 |     -1,884 |           214,586 |  -2.0% |
| `2` byte        |         107,381 |    -1,271 |      -1,483 |             0 |               0 |           0 |     -2,020 |           102,607 |  -4.4% |
| `1` byte        |         159,872 |    -2,698 |      -2,504 |             0 |               0 |           0 |     -2,014 |           152,656 |  -4.5% |
| `1_mono` byte   |         183,910 |    -2,709 |      -2,495 |        -3,611 |               0 |           0 |     -2,001 |           173,094 |  -5.9% |
| `0` byte        |         264,476 |    -5,688 |      -4,158 |             0 |               0 |           0 |     -2,019 |           252,611 |  -4.5% |
| `2_fast` byte   |          84,078 |      -664 |        -981 |             0 |               0 |           0 |     -1,972 |            80,461 |  -4.3% |
| `0_fast` byte   |         201,022 |    -5,214 |      -3,938 |             0 |               0 |           0 |     -2,011 |           189,859 |  -5.6% |
| `1_fast` byte   |         121,371 |    -2,174 |      -2,154 |             0 |               0 |           0 |     -1,983 |           115,060 |  -5.2% |
| `1_imask` byte  |         152,268 |    -2,711 |      -2,504 |             0 |               0 |           0 |     -1,888 |           145,165 |  -4.7% |
| `0_imask` byte  |         253,401 |    -5,690 |      -4,158 |             0 |               0 |           0 |     -1,887 |           241,666 |  -4.6% |

**B all-MASK2, NOPs**

| Config          | C6a (`de73510`) | one entry | two entries | MONO dispatch | MONO pixel cell | MONO `cb_g` | list reuse | final (`cc5ad9d`) | vs C6a |
|-----------------|----------------:|----------:|------------:|--------------:|----------------:|------------:|-----------:|------------------:|-------:|
| `2` pixel       |          30,289 |      -391 |        -447 |             0 |               0 |           0 |       -552 |            28,899 |  -4.6% |
| `1` pixel       |          46,506 |      -402 |        -394 |             0 |               0 |           0 |       -551 |            45,159 |  -2.9% |
| `1_mono` pixel  |          53,316 |      -402 |        -393 |          -899 |          -4,236 |         -35 |       -544 |            46,807 | -12.2% |
| `0` pixel       |          66,522 |      -419 |        -319 |             0 |               0 |           0 |       -540 |            65,244 |  -1.9% |
| `2_fast` pixel  |          23,985 |      -210 |        -300 |             0 |               0 |           0 |       -541 |            22,934 |  -4.4% |
| `0_fast` pixel  |          49,253 |      -383 |        -308 |             0 |               0 |           0 |       -551 |            48,011 |  -2.5% |
| `1_fast` pixel  |          34,344 |      -324 |        -347 |             0 |               0 |           0 |       -551 |            33,122 |  -3.6% |
| `1_imask` pixel |          43,771 |      -402 |        -394 |             0 |               0 |           0 |       -519 |            42,456 |  -3.0% |
| `0_imask` pixel |          61,270 |      -420 |        -319 |             0 |               0 |           0 |       -518 |            60,013 |  -2.1% |
| `2` byte        |          30,289 |      -391 |        -447 |             0 |               0 |           0 |       -552 |            28,899 |  -4.6% |
| `1` byte        |          45,092 |      -819 |        -748 |             0 |               0 |           0 |       -552 |            42,973 |  -4.7% |
| `1_mono` byte   |          51,195 |      -818 |        -749 |        -1,159 |               0 |           0 |       -551 |            47,918 |  -6.4% |
| `0` byte        |          74,586 |    -1,703 |      -1,236 |             0 |               0 |           0 |       -551 |            71,096 |  -4.7% |
| `2_fast` byte   |          23,985 |      -210 |        -300 |             0 |               0 |           0 |       -538 |            22,937 |  -4.4% |
| `0_fast` byte   |          57,686 |    -1,562 |      -1,171 |             0 |               0 |           0 |       -551 |            54,402 |  -5.7% |
| `1_fast` byte   |          34,783 |      -659 |        -646 |             0 |               0 |           0 |       -545 |            32,933 |  -5.3% |
| `1_imask` byte  |          42,719 |      -818 |        -749 |             0 |               0 |           0 |       -519 |            40,633 |  -4.9% |
| `0_imask` byte  |          71,008 |    -1,703 |      -1,236 |             0 |               0 |           0 |       -519 |            67,550 |  -4.9% |

**Image**

| Config          | C6a (`de73510`) | one entry | two entries | MONO dispatch | MONO pixel cell | MONO `cb_g` | list reuse | final (`cc5ad9d`) | vs C6a |
|-----------------|----------------:|----------:|------------:|--------------:|----------------:|------------:|-----------:|------------------:|-------:|
| `2` pixel       |           7,043 |       +23 |         +27 |             0 |               0 |           0 |       +134 |             7,227 | +184 B |
| `1` pixel       |           7,775 |       +23 |         +27 |             0 |               0 |           0 |       +134 |             7,959 | +184 B |
| `1_mono` pixel  |           8,457 |       +23 |         +27 |          +196 |             +23 |         -30 |       +134 |             8,830 | +373 B |
| `0` pixel       |           8,247 |       +23 |         +27 |             0 |               0 |           0 |       +134 |             8,431 | +184 B |
| `2_fast` pixel  |           6,060 |       +23 |         +27 |             0 |               0 |           0 |       +134 |             6,244 | +184 B |
| `0_fast` pixel  |           7,247 |       +23 |         +27 |             0 |               0 |           0 |       +134 |             7,431 | +184 B |
| `1_fast` pixel  |           6,657 |       +23 |         +27 |             0 |               0 |           0 |       +134 |             6,841 | +184 B |
| `1_imask` pixel |           7,617 |       +23 |         +27 |             0 |               0 |           0 |       +129 |             7,796 | +179 B |
| `0_imask` pixel |           7,782 |       +23 |         +27 |             0 |               0 |           0 |       +129 |             7,961 | +179 B |
| `2` byte        |           7,037 |       +23 |         +27 |             0 |               0 |           0 |       +134 |             7,221 | +184 B |
| `1` byte        |           7,456 |       +23 |         +27 |             0 |               0 |           0 |       +134 |             7,640 | +184 B |
| `1_mono` byte   |           8,203 |       +23 |         +27 |          +206 |               0 |           0 |       +134 |             8,593 | +390 B |
| `0` byte        |           7,755 |       +23 |         +27 |             0 |               0 |           0 |       +134 |             7,939 | +184 B |
| `2_fast` byte   |           6,054 |       +23 |         +27 |             0 |               0 |           0 |       +134 |             6,238 | +184 B |
| `0_fast` byte   |           6,807 |       +23 |         +27 |             0 |               0 |           0 |       +134 |             6,991 | +184 B |
| `1_fast` byte   |           6,390 |       +23 |         +27 |             0 |               0 |           0 |       +134 |             6,574 | +184 B |
| `1_imask` byte  |           7,260 |       +23 |         +27 |             0 |               0 |           0 |       +129 |             7,439 | +179 B |
| `0_imask` byte  |           7,252 |       +23 |         +27 |             0 |               0 |           0 |       +129 |             7,431 | +179 B |

**Phase A** (the full redraw, no sprite) changes in `cc5ad9d` only: +49 T
(12 NOPs) in every configuration, the per-redraw set-up of the change map
and `rd_last`.

No commit raises the NOPs of any configuration on either workload: each is
a gain or zero in all 18.  Per technique (mixed workload, NOPs):

- **One entry** (`1877e8f`): 210-420 NOPs in Mode 2 and the pixel
  builds, 650-820 in M1 byte, 1,560-1,700 in M0 byte (whose cells have the
  most covered columns to scan); +23 bytes.
- **Two entries** (`e7b87f4`): 300-450 NOPs in Mode 2 and the pixel
  builds, 650-750 in M1 byte, 1,170-1,240 in M0 byte; +27 bytes.
- **MONO dispatch** (`18d95c2`): 2,075 NOPs (4.9%) in `1_mono` byte, 662
  in `1_mono` pixel (whose single-sprite cells went through `dc_col` too);
  +196 / +206 bytes (one `DC_R0` copy per kernel).
- **MONO pixel cell** (`c218665`): 4,221 NOPs (9.5%) in `1_mono` pixel;
  +23 bytes.
- **MONO `cb_g`** (`6b6500c`): 14 NOPs on the mixed workload, 35 on the
  all-MASK2 one (cells of two or more sprites are few in the benchmark),
  -30 bytes.
- **List reuse** (`cc5ad9d`): 518-560 NOPs in every configuration (the
  list is common code): 2.2-2.5% in Mode 2 (`2`, `2_fast`), 0.9-1.8%
  elsewhere;
  +129 / +134 bytes (26 of them the map).

The whole part, mixed workload: 4.8-5.3% of the NOPs in Mode 2, 3.4-3.9%
in M1 pixel, 2.3-2.9% in M0 pixel, 5.6-6.5% in the M1 / M0 byte builds, 13.6% in
`1_mono` pixel and 9.6% in `1_mono` byte; image +179 to +184 bytes
(+373 / +390 in MONO).

**MONO against Mode 1** (the same scenario, mixed workload, NOPs): at
`de73510` `1_mono` pixel took 45,892 against `1` pixel's 40,034 (+14.6%)
and `1_mono` byte 43,710 against `1` byte's 38,058 (+14.9%); now 39,642
against 38,679 (+2.5%) and 39,509 against 35,932 (+10.0%).  What is left
in the byte model is `dc_col`'s per-column work (MONO composes a byte
column from two sprite columns, each a half byte, where Mode 1 has one
kernel per byte column) and the multi-sprite cells' `mc_col`.

**Not done, on measurements:**

- **T16, the sprite-major pass for isolated sprites.**  Simulated on the
  benchmark's scenario (the same cell counts as the profile): 12.0 dirty
  rows per iteration, 3.2-4.6 isolated sprites; the rows such a pass would
  leave clean for the row walk are 5.4 in Mode 2 (byte columns of 8
  pixels), 4.7 in M1 pixel and MONO pixel, 4.5 in M0 pixel, 2.1 in M1 byte
  and MONO byte, 0.5 in M0 byte (the byte model's cells are wider than a
  sprite's rows are tall: an isolated sprite rarely owns a whole row).  A
  dirty row costs the walk and the list about 364 NOPs in Mode 2, so the
  ceiling is about 1,960 NOPs (7.4%) in Mode 2, before the pass's own
  costs: on the ZX, about 900 T of set-up per sprite, a margin ring of
  cells kept dirty for the ISR's safety, and a realized gain about 1/6 of
  the estimate.  At ~1,300 NOPs at best in Mode 2, near zero in the byte
  model and negative in `0` byte, it does not pay for a second drawing
  path; and the list reuse above takes part of the same rows (a row below
  a listed one costs no list).
- **The byte model's `j * rowstride` by repeated additions** (`dc_*_mul`
  in `dc_single`).  Counted in the `0` byte profile per iteration:
  `dc_nrn_mul` 27.9 calls and 111.5 additions (4.0 per call),
  `dc_midn_mul` 25.4 / 88.9 (3.5), `dc_rb_mul` 4.2 / 29.6 (7): about 380
  additions of 8 NOPs, 3,040 NOPs over about 95 calls.  A counter in A
  saves 1 NOP per addition and costs about 3 per call (net about +100); an
  unrolled pair saves 0.5 per addition (about 190); caching the previous
  column's graphic per row costs about 25 NOPs per cell to check, about what
  it saves.  None was attempted; the one-entry and two-entry rows above
  removed more of the same cells' overhead.
- **`jsp_frame_sprites` aligned to 16 bytes** (the user's decision, not
  committed; estimate only): the steps from entry to entry would lose
  their carry (`jr nc` / `inc h`: 3 NOPs per step, the jump taken).  The
  list build steps through the benchmark's five entries once per list
  built (about 6.6 lists per iteration after the reuse), the change map
  once per redraw: about 38 steps, about 115 NOPs per iteration, 0.5% in
  Mode 2; the frame pass steps by `inc hl` and `cc_first` / `cc_second`
  follow the 16-bit next links, which do not change.
- **`cc_first` / `cc_second` themselves** (not attempted in this part).
  Profile of the final tree (`make cpc-bench-profile PROF_OPTS="-l -n
  400"`, the four labels `cc_first`, `cc_first_found`, `cc_second`,
  `cc_second_found`, mixed workload): 2,668 to 1,341 NOPs per iteration in
  `2` pixel, 2,635 to 1,336 in `1` pixel, 2,559 to 1,304 in `0` pixel,
  4,458 to 2,283 in `1` byte, 7,904 to 4,105 in `0` byte.  The second scan
  is nearly gone (92-475 NOPs); what is left is `cc_first`, which every
  dirty cell of a row with sprites still runs (about 21 NOPs for a covered
  cell of a one-entry row, 37 for an uncovered one, which also visits the
  end marker).  The next candidate: a one-entry row tested against the
  entry's `cmin` / `ncols` patched as immediates when the list is built (a
  covered cell about 14 NOPs, an uncovered one about 11), estimated
  300-600 NOPs in Mode 2 before the patching (about 15 NOPs per list
  built); an estimate, not a measurement.

Mutants: 387 (`de73510`: 358).  The 16 mutants of the rewritten MONO code
are gone (`m5-col-mul`, `m5-col-pb`, `m5-col-spill`, `m5-col-spill-j`,
`m5-col-lb`, `m5-l1-spill`, `m5-l1-lb`, `m5-single-tile`, `m5b-c0-slot`,
`m5b-last`, `m5b-setcol-slot`, `m5b-setcol-scratch`, `m5b-setcol-8bit`,
`m5b-bgcol-lo`, `m5b-bgstep`, `m5b-ix-lost`; `m5-col-ps` rewritten) and 45
are new: 4 of the one-entry rows (`one-init-2`, `one-test-inv`,
`one-target`, `one-a-lost`), 4 of the two-entry rows (`two-first-test`,
`two-second-test`, `two-only`, `two-ncols`), 14 of the MONO dispatch
(`m6-*`: the left column's repeated addition and its count, pb, the spill
column and its dummy, the left border, the `this` column, the pages of
the rotated kernels, the tile of a byte-model cell and its kind test), 10
of the MONO pixel cell (`m6b-*`: the slots, the last column, the next
column and line, the scratch's second slot, the background, pb, IX and DE
kept across `dc_col`, j0) and 13 of the list reuse (`reuse-*`, `chg-*`:
the map's start and end marks and their rows, the row-above test, the
reset of `rd_last`, the cs of MASK2 and IMASK, the rowgraph's carry, the
end marker, the 16-bit step through the entries (`chg-step-inc-h`, in the
registry-16 and -20 scenarios, where the entries cross a page) and an
8-bit index into the map (`chg-index-8bit`, in the layouts that put
`rd_chg` across a page)).  `m5b-setcol-8bit` has no successor: the new
code steps no scratch pointer by 8 bits (each slot's address is a
constant).

Acceptance (`lib/` of `cc5ad9d`, the tests of `54338e6`):

- `make cpc-oracle` (OLD = `467b30b`, `--n 60`, registry sizes 16, 1, 20):
  `ORACLE: PASS (103680 scenarios, 0 mismatches, 3078 s)`, 244-256
  map-driven layouts per configuration.  Deepest stack use 30 bytes
  (`1_mono` pixel; 32 at `de73510`), 28 or less elsewhere.  The redraw
  takes 0.33-0.50 of the baseline's T in the oracle's scenarios.
- `make cpc-oracle-mutants`: `MUTANTS: PASS (387/387 caught, 0 survived, 0
  errors, 1623 s)`; the new ones are caught in `2` byte (`one-*`, `two-*`,
  `reuse-*`, `chg-*`), `1_imask` byte (`reuse-imask-cs`), `1_mono` byte
  (`m6-*`) and `1_mono` pixel (`m6b-*`).
- `make cpc-stress`: 18/18 `PASS`, trails unchanged (the same hashes
  before and after the arena's move).
- `make cpc-stress-layouts`: 18/18 `PASS`, trails unchanged: `2` pixel the
  full set (255 layouts); every other configuration the layouts that put
  across a page boundary a data object this part added or steps through
  differently (`rd_chg`, at its 25 offsets, and `_jsp_frame_sprites`, at
  its 32: 57 layouts; `1_mono` pixel also `cc_scratch`, 88).  The code
  objects of `section smc_user` that changed (`rd_list_*`, `rd_reuse*`,
  `rd_chg_*`, `rd_smc_one`, `cc_second_go`) are reached only by 16-bit
  addresses (`jp`, `ld (nn),hl`), so a page boundary inside them changes
  nothing and they were not swept on their own; the full set of `2` pixel
  covers them.  No program reached the arena (after `54338e6`).
- `make cpc-tests` (cap32): `PASS` (shift unit tests, artifact, clip and
  the new screen-tile regression AE 0).  The screen-tile check fails when
  `jsp_draw_screen_tile` is broken: with its 8-line loops cut to 7 (in a
  copy of the tree) all five shots differ (AE 2,000-24,000).
- ZX identity: the 21 ZX taps (`main`, the 16 regression tests, the 4
  demos) byte-identical to `de73510`'s.

### End of the campaign: full layouts and wall clock

Two checks left for the end of the campaign, run on the merged branch.

**`make cpc-stress-layouts`, the full set, all 18 configurations**
(`196a1e9`; the merges after it change comments and docs only, and their
binaries are byte-identical): 18/18 `PASS`, every trail unchanged, 1738
steps per layout.

| Config          | Layouts |  | Config         | Layouts |
|-----------------|--------:|--|----------------|--------:|
| `2` pixel       |     255 |  | `2` byte       |     255 |
| `1` pixel       |     256 |  | `1` byte       |     254 |
| `1_mono` pixel  |     254 |  | `1_mono` byte  |     237 |
| `0` pixel       |     256 |  | `0` byte       |     254 |
| `2_fast` pixel  |     241 |  | `2_fast` byte  |     241 |
| `0_fast` pixel  |     255 |  | `0_fast` byte  |     225 |
| `1_fast` pixel  |     252 |  | `1_fast` byte  |     225 |
| `1_imask` pixel |     256 |  | `1_imask` byte |     243 |
| `0_imask` pixel |     256 |  | `0_imask` byte |     243 |

**NOPs against cap32's wall clock** (`736af62`, decision 1).  `make
cpc-perf-matrix` runs the sprite test (`tests/cpc/test_cpc_sprite.c`: five
16x16 MASK2 sprites over a grid) for `CYCLES` redraw cycles at unlimited
emulator speed; the time of 1000 cycles is t(2000) − t(1000), which takes
the boot and the set-up out.  Machine idle (no other job; one cap32 at a
time), both cell models.  The workload is not the benchmark's (other
start positions and steps, the IMASK test draws its own sprites), so only
figures of the same mode can be compared: the byte model against the pixel
model, with the benchmark's all-MASK2 NOPs (stage C6 part 2):

| Mode      | wall, pixel (s) | wall, byte (s) | byte / pixel, wall | byte / pixel, NOPs |
|-----------|----------------:|---------------:|-------------------:|-------------------:|
| `2`       |           3.068 |          3.082 |              1.005 |              1.000 |
| `1`       |           5.921 |          5.525 |              0.933 |              0.952 |
| `1_mono`  |           5.121 |          5.126 |              1.001 |              1.024 |
| `0`       |           5.952 |          6.749 |              1.134 |              1.090 |
| `2_fast`  |           2.459 |          2.451 |              0.997 |              1.000 |
| `0_fast`  |           4.904 |          5.530 |              1.128 |              1.133 |
| `1_fast`  |           4.303 |          4.311 |              1.002 |              0.994 |
| `1_imask` |           7.175 |          6.967 |              0.971 |              0.957 |
| `0_imask` |           6.966 |          8.589 |              1.233 |              1.126 |

The wall clock agrees with the NOPs on every mode's direction: equal in
Mode 2, `1_mono` and `1_fast`; the byte model faster in Mode 1 and
`1_imask`; the pixel model faster in every Mode 0 build, by more on the
wall clock than in the NOPs in `0` and `0_imask`.  Across modes the
seconds per thousand benchmark NOPs differ (0.091-0.172): the two workloads
are not the same, so the wall clock checks the NOP model's ordering, not its
scale.

### Coloured MONO sprites (`JSP_MONO_PENS`)

After the campaign (jorgegv/rage1#514): `CPC_MODE1_MONO` with sprites in pens 1
to 3.  The default build keeps its kernels, and its library is byte-identical.
With the option, one general set of kernels (`lib/cpc/jsp_mono_pens.inc`) draws
every pen.  It is smaller and slower than the kernels it replaces.

NOPs per step (move every sprite + redraw), 16x16 sprites, phase B of
`make cpc-bench-profile MODE=<1_mono|1_mono_pens> JSP_CELL_MODEL=<pixel|byte>
SUMMARY=1 CPC_EXTRA_CFLAGS="..."`, with `MASK2=1` or `-DBENCH_ALL_LOAD1`, and
`-DBENCH_SPRITES=n`; "pair" (`-DBENCH_PAIR`): two of them always overlap.  Pens
2 and 3 (`-DBENCH_PENS`) take 0.0 to 0.4 % less than pen 1, which is the one shown.

| Sprites       | pixel, `1_mono` | pixel, pens |  | byte, `1_mono` | byte, pens |  |
|---------------|----------------:|------------:|-------:|---------------:|-----------:|-------:|
| 2 MASK2       |          18,156 |      19,793 |  +9.0 % |         18,870 |     27,675 |   +47 % |
| 3 MASK2       |          28,334 |      30,604 |  +8.0 % |         29,169 |     43,359 |   +49 % |
| 3 MASK2, pair |          33,541 |      36,914 | +10.1 % |         33,704 |     53,484 |   +59 % |
| 4 MASK2       |          37,789 |      40,784 |  +7.9 % |         38,820 |     57,850 |   +49 % |
| 4 MASK2, pair |          42,965 |      47,026 |  +9.5 % |         43,335 |     67,891 |   +57 % |
| 2 LOAD1       |          14,218 |      30,994 |  +118 % |         14,186 |     46,364 |  +227 % |
| 4 LOAD1       |          28,986 |      62,881 |  +117 % |         28,461 |     94,766 |  +233 % |
| 4 LOAD1, pair |          28,017 |      56,600 |  +102 % |         26,882 |     84,563 |  +215 % |
| `lib/cpc`     |     5,087 bytes | 3,065 bytes |  -2,022 |    4,866 bytes | 2,950 bytes |  -1,916 |

- A frame is 19,968 NOPs.  The full-screen redraw does not change.
- LOAD1 has no kernel of its own: its cells take the path of the cells under
  several sprites (composited in memory, then copied).
- `MP_LINES`, the lines unrolled in the kernels, is 2.  With 1, 3 MASK2 sprites
  take 31,563 NOPs and the library 2,845 bytes; with 4, 30,268 and 3,505.
- `lib/cpc` was measured with the oracle's build (`tools/cpc-oracle/build.sh`),
  its harness included in both columns.

Checks: `make cpc-pens-check` (every pixel against a model in Python;
`PENS_OPTS=--mutants`, planted bugs) and `cpc-stress` / `cpc-stress-layouts` with
`1_mono_pens`.

### A second pen (`JSP_MONO_SECOND_PEN`)

One pen for all the sprites, for the pixels of a MASK2 sprite with mask 1 and graph
1.  In each plane, with A the bit of the sprite's pen and B that of the second,
`P = P | g`, and then `& M, | g` (A and B), `& M, ^ g` (only A), `& M` (only B) or
`^ g, & M` (none).  Every kernel does the same work for all the pens: two
instructions a plane, patched when the pens are not those of the last sprite drawn.
Without the option the library is the one it was, byte for byte.

NOPs per step, `MODE=1_mono_pens MASK2=1 SECOND=1`, `-DBENCH_PENS`; the art has no
pixel in the second pen, which makes no difference to the time:

| Sprites       | pens   | second pen |        | `LONE=1` | `LONE=1`, second pen |        |
|---------------|-------:|-----------:|-------:|---------:|---------------------:|-------:|
| 1 MASK2       | 10,143 |     10,544 | +4.0 % |    6,842 |                6,937 | +1.4 % |
| 4 MASK2       | 40,706 |     42,691 | +4.9 % |   27,539 |               28,119 | +2.1 % |
| 4 MASK2, pair | 46,980 |     48,892 | +4.1 % |   35,935 |               36,278 | +1.0 % |
| program, bytes |        |            |    +96 |          |                      |   +121 |

Checks: `make cpc-pens-check SECOND=1` (and `LONE=1`; `PENS_OPTS=--mutants`), every
pixel against the model, which changes the second pen, 0 to 3, between the redraws.
`make cpc-stress CONFIGS="1_mono_pens:pixel 1_mono_pens:byte" SECOND=1` (and
`1_mono_pens:pixel` with `LONE=1`): the kernels of the option with interrupts, all but
that of the groups of lone sprites, which the scenario never runs (`cpc-pens-check` with
`LONE=1` does, every other redraw with interrupts).  There it clears the mask bit of
the pixels of its random art with both bits 1, so they are in the sprite's pen, as
without the option, and the trail has to be the same.

### Lone MONO sprites (`JSP_LONE_SPRITES`)

An option of `CPC_MODE1_MONO` with pixel cells (`lib/cpc/jsp_lone.asm`): a
sprite that moved is drawn in one go, in strips one cell wide, only the lines of
its old and new positions, each byte written once with its final value; sprites
that touch each other are drawn together.  `jsp_move_sprite()` marks no cells: it keeps the
position the sprite was drawn at, and `jsp_redraw()` decides.  A sprite is lone
if no cell is dirty when the redraw starts, no other active sprite touches its
lines and cell columns, and it is MASK2, on the screen, inside its clip
rectangle, over no foreground cell, 8 cells wide at most, and moved less than 16
pixels in x and y.  The others are marked and drawn by the walk, as without the
option.

**Sprites that touch.**  All the sprites whose boxes touch another one are one
group (`lg_group`).  Each of its strips is composited in a buffer of 64 lines, the
tiles and then the sprites in registry order, and copied to the screen.  A strip
where no sprite moved is right as it is and is left out; in the others the sprites
that did not move are drawn too.  The whole group goes to the walk if one of its
sprites fails a test above other than the touching, if two of them share a cell
column but do not touch each other (the gap between may hold another sprite), or
if a strip is over 64 lines.

**Why it pays when T16 did not.**  T16 kept the kernels and the whole cells, and
saved only the walk's work per row.  A MONO kernel makes two screen bytes from
one byte of graphics, and the cell kernels do it a byte at a time; a strip makes
both at once, and leaves out the lines the sprite does not touch.  T16's margin
ring is not needed: the pass never clears a dirty bit, so a cell marked by an
interrupt during the redraw stays marked.

NOPs per step, as in the table above (`LONE=1` turns the option on):

| Sprites                 | without | with   |        |
|-------------------------|--------:|-------:|-------:|
| 2 MASK2                 |  18,156 | 11,729 |  -35 % |
| 2 MASK2, pair           |  23,348 | 18,716 |  -20 % |
| 3 MASK2                 |  28,334 | 18,116 |  -36 % |
| 3 MASK2, pair           |  33,541 | 25,168 |  -25 % |
| 4 MASK2                 |  37,789 | 24,512 |  -35 % |
| 4 MASK2, pair           |  42,965 | 31,845 |  -26 % |
| 5 MASK2                 |  46,789 | 32,093 |  -31 % |
| 5, MASK2 and LOAD1      |  39,620 | 39,666 |    0 % |
| 4 LOAD1                 |  28,986 | 34,815 |  +20 % |
| Full screen (T-states)  | 813,562 | 987,431 | +21 % |
| `lib/cpc`, bytes        |   5,087 |  6,596 | +1,509 |

- The group is 523 bytes of code (554 with `JSP_MONO_PENS`) and 70 bytes of
  variables (134), the buffer in them.  Before it, the pairs took 33,026 and
  39,630 NOPs: a sprite that touched another one was left to the walk.
- To make room, the kernels of the cells and of the background tiles are looped
  with the option: that is what LOAD1 sprites and the full screen pay.
- Three bytes more in each sprite, `oldx` and `oldy`.
- The pass writes the whole box of the two positions, so a corner of it that
  neither position covers gets its tile again.
- A sprite moved twice between two redraws is erased only where it was last
  drawn.  A clip rectangle changed in place applies to a move already made.
- After a redraw `jsp_frame_sprites` and `jsp_frame_count` do not say what was
  drawn (the pass keeps its boxes there); the sprites do (`include/jsp.h`).
- The graphics need the blank lines above and below that the format asks for
  (`doc/CPC-ASSETS-FORMAT.md`).

**With `JSP_MONO_PENS`** the strips are the same, and their kernels put the
graph in the two planes of the sprite's pen, which is patched in them
(`LO_PEN`).  The one-column kernels and the rare ones do a line a turn, and so do
the kernels of the cells, for size.  `MODE=1_mono_pens`, `-DBENCH_PENS`:

| Sprites                 | without | with   |        |
|-------------------------|--------:|-------:|-------:|
| 2 MASK2                 |  19,731 | 13,198 |  -33 % |
| 2 MASK2, pair           |  26,110 | 21,418 |  -18 % |
| 3 MASK2                 |  30,533 | 20,345 |  -33 % |
| 3 MASK2, pair           |  36,876 | 28,560 |  -23 % |
| 4 MASK2                 |  40,706 | 27,539 |  -32 % |
| 4 MASK2, pair           |  46,980 | 35,935 |  -24 % |
| 5 MASK2                 |  50,603 | 36,082 |  -29 % |
| 4 LOAD1                 |  62,856 | 66,316 |   +6 % |
| Full screen (T-states)  | 813,562 | 987,431 | +21 % |
| `lib/cpc`, bytes        |   3,065 |  5,249 | +2,184 |

Checks: `make cpc-stress CONFIGS=1_mono:pixel LONE=1` (and `1_mono_pens:pixel`;
`cpc-stress-layouts` too), against trails of their own, as fewer lines are
written; `make cpc-oracle CONFIGS=1_mono:pixel LONE=1`, screens equal to the
library's without the option; `make cpc-pens-check LONE=1`, every pixel of
moved sprites in pens, alone and in groups, against the model
(`PENS_OPTS=--mutants`, planted bugs).
