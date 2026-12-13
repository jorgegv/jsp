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
- The public API (`include/jsp.h`) does not change, the ZX target is not
  touched, and no configuration uses more memory (program image + fixed
  tables) than at the baseline.

## STATUS

| Stage | What                                                                          | State   |
|-------|-------------------------------------------------------------------------------|---------|
| C0    | Measurement tooling, correctness anchors, baseline, analysis, plan           | done    |
| C1    | Dirty-table walk and background cells (T1-T5)                                 | planned |
| C2    | Covered-cell path: row lists, folded clip, frame entry, register kernels (T6-T9, T14, X3) | planned |
| C3    | Deferred operations (T12, T13, T13b, X6)                                      | planned |
| C4    | Direct-to-screen kernels (T10), with the memory to pay for them (X1, T15)     | planned |
| C5    | Multi-sprite cells, Model B blit, MONO expansion (T11, X4, X5)                | planned |
| C6    | Sprite-major pass (T16) and small tunings (T17, X2), decided on measurements  | planned |

## HOW SPEED IS MEASURED

Everything runs headless under `z88dk-ticks`, which needs no emulator and no
display and is exact for a Z80 without wait states.

**The benchmark**, `tests/cpc/bench_cpc.c`, is the ZX benchmark's workload
on the CPC library: five 16x16-pixel sprites bouncing (2 MASK2 + 3 LOAD1, or
all five MASK2 with `MASK2=1`), the ZX start positions and steps scaled to
the screen width of the mode.  It is linked with `tests/cpc/ticks_crt0.asm`
(a startup that needs no firmware, code at `0x1200`, stack at `0x9800` as
in the CPC tests) and has three phases, delimited by marker functions:

| Phase | Work                                         | Figure                      |
|-------|----------------------------------------------|-----------------------------|
| A0    | 20 x mark the whole screen dirty             | calibration                 |
| A     | 20 x (mark the whole screen dirty, redraw)   | full redraw: `(A - A0) / 20` |
| B     | 1000 x (move the 5 sprites, redraw)          | T-states per iteration      |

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
`ld a,(ix+d)` is 5).  The reports give a NOP figure next to T: `ceil(T/4)`
per instruction, with the known exceptions (`push` 4, `ldi` 5, `djnz` 4/3,
`ex (sp),hl` 6, `out (c)` 4, conditional jumps and returns per outcome,
...; the list is in the script).  It is a timing model, not a measurement:
it has not been checked against an emulator yet (see
[Open questions](#open-questions)).  Techniques are judged on T and on NOPs;
the results log carries both.

There is no worst-iteration figure (the ZX had one from the emulator's
frame counter); wall-clock timing on the emulator stays available with
`make cpc-perf-matrix` (cap32).

## BASELINE

Commit `467b30b` (the library CPC builds and tests have used so far), tools
of this stage, 2026-12-13.  T-states and NOPs per phase-B iteration;
"full redraw" is T per whole-screen redraw (phase A); "image" is the
benchmark program (code + data + bss, `__tail - __head`); "tables" the
fixed tables of that configuration (below).

| Config | B mixed, T | B mixed, NOPs | B all-MASK2, T | B all-MASK2, NOPs | Full redraw, T | Image | Tables |
|--------|-----------:|--------------:|---------------:|------------------:|---------------:|------:|-------:|
| `2` pixel | 223,930 | 64,022 | 235,951 | 67,296 | 1,449,552 | 6,685 B | 10,084 B |
| `1` pixel | 282,266 | 80,552 | 306,099 | 87,001 | 1,209,927 | 7,182 B | 4,786 B |
| `1_mono` pixel | 433,301 | 124,307 | 476,629 | 136,293 | 2,224,927 | 7,027 B | 4,786 B |
| `0` pixel | 424,305 | 121,176 | 464,356 | 132,060 | 1,052,270 | 7,663 B | 2,162 B |
| `2_fast` pixel | 194,627 | 55,696 | 202,624 | 57,890 | 1,449,552 | 5,998 B | 6,500 B |
| `0_fast` pixel | 348,748 | 100,421 | 380,235 | 109,054 | 1,052,270 | 6,991 B | 1,650 B |
| `1_fast` pixel | 236,876 | 68,003 | 252,703 | 72,343 | 1,209,927 | 6,392 B | 3,250 B |
| `1_imask` pixel | 278,618 | 79,458 | 295,181 | 83,797 | 1,209,927 | 7,234 B | 5,042 B |
| `0_imask` pixel | 414,401 | 118,313 | 447,361 | 126,972 | 1,052,270 | 7,408 B | 2,418 B |
| `2` byte | 207,379 | 59,303 | 219,387 | 62,577 | 1,449,552 | 6,600 B | 10,084 B |
| `1` byte | 301,139 | 86,030 | 323,048 | 92,055 | 1,449,552 | 7,031 B | 8,036 B |
| `1_mono` byte | 451,661 | 129,660 | 493,397 | 141,380 | 2,486,552 | 6,890 B | 8,036 B |
| `0` byte | 489,621 | 139,772 | 527,623 | 150,249 | 1,449,552 | 7,397 B | 7,012 B |
| `2_fast` byte | 181,892 | 52,045 | 189,889 | 54,239 | 1,449,552 | 5,918 B | 6,500 B |
| `0_fast` byte | 422,418 | 120,851 | 453,905 | 129,483 | 1,449,552 | 6,750 B | 6,500 B |
| `1_fast` byte | 261,859 | 74,918 | 277,687 | 79,258 | 1,449,552 | 6,266 B | 6,500 B |
| `1_imask` byte | 297,653 | 85,018 | 312,610 | 89,091 | 1,449,552 | 7,088 B | 8,292 B |
| `0_imask` byte | 479,927 | 137,015 | 511,042 | 145,368 | 1,449,552 | 7,147 B | 7,268 B |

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

| Config | B, T | covered cells | redraw walk | blit | deferred ops | redraw_begin | kernels | bench C |
|--------|-----:|--------------:|------------:|-----:|-------------:|-------------:|--------:|--------:|
| `2` pixel | 223,930 | 77,897 (35%) | 65,400 (29%) | 19,889 (9%) | 21,732 (10%) | 6,928 (3%) | 25,014 (11%) | 6,649 (3%) |
| `1` pixel | 282,266 | 105,376 (37%) | 48,010 (17%) | 42,900 (15%) | 21,718 (8%) | 6,848 (2%) | 50,345 (18%) | 6,649 (2%) |
| `1_mono` pixel | 433,301 | 248,014 (57%) | 48,010 (11%) | 42,900 (10%) | 21,758 (5%) | 6,868 (2%) | 58,682 (14%) | 6,649 (2%) |
| `0` pixel | 424,305 | 163,556 (39%) | 47,680 (11%) | 82,672 (19%) | 21,780 (5%) | 6,767 (2%) | 94,781 (22%) | 6,648 (2%) |
| `2_fast` pixel | 194,627 | 63,176 (32%) | 65,400 (34%) | 19,889 (10%) | 21,732 (11%) | 6,924 (4%) | 10,436 (5%) | 6,649 (3%) |
| `0_fast` pixel | 348,748 | 141,038 (40%) | 47,680 (14%) | 82,672 (24%) | 21,780 (6%) | 6,764 (2%) | 41,746 (12%) | 6,648 (2%) |
| `1_fast` pixel | 236,876 | 89,461 (38%) | 48,010 (20%) | 42,900 (18%) | 21,718 (9%) | 6,844 (3%) | 20,873 (9%) | 6,649 (3%) |
| `1_imask` pixel | 278,618 | 105,376 (38%) | 48,010 (17%) | 42,900 (15%) | 21,718 (8%) | 6,380 (2%) | 47,165 (17%) | 6,649 (2%) |
| `0_imask` pixel | 414,401 | 163,556 (39%) | 47,680 (12%) | 82,672 (20%) | 21,780 (5%) | 6,300 (2%) | 85,344 (21%) | 6,648 (2%) |
| `2` byte | 207,379 | 64,899 (31%) | 65,400 (32%) | 19,889 (10%) | 18,179 (9%) | 6,928 (3%) | 25,014 (12%) | 6,649 (3%) |
| `1` byte | 301,139 | 107,065 (36%) | 80,214 (27%) | 33,310 (11%) | 20,913 (7%) | 6,848 (2%) | 45,720 (15%) | 6,649 (2%) |
| `1_mono` byte | 451,661 | 249,028 (55%) | 80,214 (18%) | 33,310 (7%) | 20,953 (5%) | 6,868 (2%) | 54,220 (12%) | 6,649 (1%) |
| `0` byte | 489,621 | 194,308 (40%) | 108,639 (22%) | 59,334 (12%) | 26,491 (5%) | 6,767 (1%) | 87,015 (18%) | 6,648 (1%) |
| `2_fast` byte | 181,892 | 53,994 (30%) | 65,400 (36%) | 19,889 (11%) | 18,179 (10%) | 6,924 (4%) | 10,436 (6%) | 6,649 (4%) |
| `0_fast` byte | 422,418 | 172,377 (41%) | 108,639 (26%) | 59,334 (14%) | 26,491 (6%) | 6,764 (2%) | 41,746 (10%) | 6,648 (2%) |
| `1_fast` byte | 261,859 | 92,637 (35%) | 80,214 (31%) | 33,310 (13%) | 20,913 (8%) | 6,844 (3%) | 20,873 (8%) | 6,649 (3%) |
| `1_imask` byte | 297,653 | 107,065 (36%) | 80,214 (27%) | 33,310 (11%) | 20,913 (7%) | 6,380 (2%) | 42,702 (14%) | 6,649 (2%) |
| `0_imask` byte | 479,927 | 194,308 (40%) | 108,639 (23%) | 59,334 (12%) | 26,491 (6%) | 6,300 (1%) | 77,788 (16%) | 6,648 (1%) |

A typical iteration redraws about 49 dirty cells in Mode 2 and in the
pixel model (M2: 49.7, of which 11.0 are trails no sprite covers; M1 pixel
49.1 / 10.0; M0 pixel 47.7 / 8.7), and more in the byte model, where a
16-pixel sprite spans 5 or 9 cells per row (M1 byte 83.3 / 18.3, M0 byte
148.3 / 31.6).
What stands out against the ZX baseline:

- **Every dirty cell takes the covered path** when any sprite is active.
  The CPC walk has no coverage test of its own: `rd_dirty` sends each
  non-foreground dirty cell to `jsp_redraw_covered_cell`, which scans the
  row's sprite list, finds nothing for a trail cell and draws the BTT tile
  through the scratch path.  The background-cell path (`rd_bg_cell`) is
  only used for foreground cells and when no sprite is active (phase A).
- **The walk** (`jsp_redraw`: 65,400 T in Mode 2; 80,200 and 108,600 T in
  byte model M1 and M0; 48,000 T in the pixel-model M1/M0 grids) is three
  things: the 250 (125, 75) DTT bytes
  visited one by one with their state in memory, about 140 T per clean
  byte; the `LDIR` that clears the DTT at the end (5,245 T for 250 bytes);
  and per dirty cell the spills plus the lazy row/column catch-up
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

| Config | Rotation (+ IMASK LUT) | BTT | DTT + FTT | BAT | Total used |
|--------|-----------------------:|----:|----------:|----:|-----------:|
| `2`, byte or pixel                | 3,584 | 4,000 | 500 | 2,000 | 10,084 |
| `1`, `1_mono`, byte               | 1,536 | 4,000 | 500 | 2,000 |  8,036 |
| `1`, `1_mono`, pixel              | 1,536 | 2,000 | 250 | 1,000 |  4,786 |
| `1_imask`, byte / pixel           | 1,792 | 4,000 / 2,000 | 500 / 250 | 2,000 / 1,000 | 8,292 / 5,042 |
| `0`, byte                         |   512 | 4,000 | 500 | 2,000 |  7,012 |
| `0`, pixel                        |   512 | 1,000 | 150 |   500 |  2,162 |
| `0_imask`, byte / pixel           |   768 | 4,000 / 1,000 | 500 / 150 | 2,000 / 500 | 7,268 / 2,418 |
| `*_fast`, byte (all three modes)  |     0 | 4,000 | 500 | 2,000 |  6,500 |
| `2_fast` / `1_fast` / `0_fast`, pixel | 0 | 4,000 / 2,000 / 1,000 | 500 / 250 / 150 | 2,000 / 1,000 / 500 | 6,500 / 3,250 / 1,650 |

The BAT is allocated but unused on the CPC (there are no attributes; the
library still writes it from `jsp_init.c` and `jsp_tiles.c`): 2,000, 1,000 or 500 bytes that
can pay for new code (X1).

## CORRECTNESS

Three anchors, all under `z88dk-ticks`, so they run anywhere and need no
display.  Every stage is accepted only with all of them, plus `make
cpc-tests` (cap32 screenshots, run with `CAP32_DISPLAY` set to a free
display).

**1. The differential oracle** (`tools/cpc-oracle/`, `make cpc-oracle`).
The library of git revision `OLD` (default `467b30b`, the baseline; its
`lib/cpc` is exported with `git archive`) and the working tree's `lib/cpc`
are each assembled with a small harness (`harness.asm`: entry points that
load every register with a known value, an IM 1 interrupt routine, a C
`jsp_register_sprite` stand-in) for one configuration, and run the same
call from the same random 64K image (`gen.py`: registry, sprite structs
with clip rects, graphics, BTT, DTT, FTT, the type pointers, rotation and
IMASK tables).  Afterwards (`diff.py`) the screen, the DTT, the return
value, the registry and the sprite structs must be the same; IX, SP and
AF' must be what the harness loaded; and nothing else in the 64K may have
changed (the image starts from fixed pseudo-random bytes, so a stray write
of any value shows).  It runs single redraws of 17 kinds of scenario
(default, all dirty, sparse, no sprites, full registry, every sprite
clipped, foreground tiles, piled sprites, aligned, screen edges, tall,
wide, one column, same row, other type pointers, degenerate clips, huge
sprites), chains of four redraws with the same random changes made to both
images in between (including "quiet" rounds that only dirty the lowest
sprite row, for state kept from one redraw to the next), every deferred
operation (move, draw, park, mark_rect; registered or not, initialized or
not, full registry, moves across the edges of the sprite's clip rect), and
redraws with interrupts on in NEW every 300-20,000 T (an ISR that uses AF'
and pushes below SP).  All of it for each of the 18 configurations and for
registry sizes 16, 1 and 20.  The oracle covers the assembly of `lib/cpc`;
the C modules it calls (`jsp_register_sprite`) are stood in for by the
harness, and the C side (tiles, pool, init) is covered by the stress
scenario.  `make cpc-oracle` on
the baseline (OLD and NEW the same library): `ORACLE: PASS (71280
scenarios, 0 mismatches, 559 s)`, deepest stack use 30 bytes.

**2. Planted bugs** (`make cpc-oracle-mutants`, `tools/cpc-oracle/mutants.py`).
86 single-point bugs, each applied to a copy of `lib/cpc` and run against
the pristine one in the configurations its code reaches: the DTT walk, the
row tracking, the Mode-0 row padding, the background blit, the row sweep,
the column and clip tests, the graph pointer, kernel dispatch, Model B's
byte-column loop, every frame-entry field, the clip folding, the
row-active cache, every clamp and mask of the dirty marking, the register
call and return value, the screen blit, every kernel family (MASK2, LOAD1,
IMASK, NR / LB / RB), the MONO expansion, and IX / AF' / below-SP
hazards.  All 86 are caught.  The first run caught 81 of them: one
survivor was an equivalent mutant (it only made the clip folding more
conservative; replaced by one that does not), and the other four showed
three blind spots of the oracle, now fixed (unregistered sprites were
always generated with the registered flag set; clipped moves rarely
crossed the edges of the clip rect; the row-active cache was never reused
from one redraw to the next).  The list edits the
baseline code by pattern, so each stage replaces the mutants of the code it
rewrites with ones for the new code, keeping every category.

**3. The stress scenario** (`tests/cpc/test_cpc_stress.c`, `make
cpc-stress`), the CPC port of the ZX `test_stress`: the same 1,738 steps
of PRNG-driven public-API calls (both sprite types or IMASK, seven shapes,
every alignment, screen edges, overlaps, clip rects, foreground tiles,
parking, the pool, tiles, menus), and after every `jsp_redraw()` a 32-bit
hash of the whole 16K screen and of the guard zone a write past `0xFFFF`
would hit (`0x0100-0x11FF`; page 0 holds the interrupt vector, whose
target moves with the link layout).  Interrupts are on in four steps out of five
(IM 1 every 1,999 T, a routine that writes below SP and changes AF'), and
the last phases fill the screen with a pattern before each step, so the
hash pins the exact set of cells redrawn.  The trail of every configuration
was recorded on the baseline library (`tests/refs/cpc/stress/*.trail`);
`make cpc-stress` reports `PASS` or the first differing step per
configuration, `STRESS_UPDATE=1` rewrites the trails (a deliberate
rendering change only).  `make cpc-stress-layouts` links the scenario again
at 20 other origins (`0x1200 + shift`, a different interrupt period each)
and requires the same trail: a bug that one link layout hides (an 8-bit
pointer step across a page) shows in another.  Mode 0 shapes are narrower
(tall 8x128 and wide 32x16 pixels instead of 16x128 and 64x16) so that the
graphics fit the arena.  Planted bugs from the oracle's list are caught
by it too (see the stage C0 log).

Contracts the optimized library keeps:

- `IX` is preserved by every entry point; `IY` is not.
- `AF'` is never used (the oracle checks it); the kernels use `DE'`
  through `exx` (as today).
- No data is kept below SP (an interrupt would overwrite it).
- The set of cells a deferred operation marks dirty is unchanged.

## PLAN: THE TECHNIQUES

Estimated gains are T per iteration of the mixed benchmark in Mode 2
(224,000 T) unless said otherwise; the ZX measurements are the reference
for what each technique delivers.  Bytes are per build (each build links
one mode's kernels).

Summed, the stage C1-C4 estimates take Mode 2 from 224,000 T to roughly
80,000-100,000 T per iteration, the same factor of 2.2-2.8 the ZX got
(201,019 to 82,293 T); Model B (M1/M0 pixel) and MONO have more to gain
from X3-X5.  These are estimates from the baseline profile, to be replaced
by measurements stage by stage.

### Dirty-table walk and background cells (stage C1)

**T1. Skip clean rows.**  Applies.  A CPC DTT row is 10 bytes in the byte
model and in Mode 2 (25 rows, 250 bytes), 5 in Mode 1 pixel, 3 in Mode 0
pixel; the walk is up to 2.6 times longer than the ZX's 96 bytes, so this
matters more.  OR-ing 10 bytes per row costs about 100 T; a per-row dirty
summary kept by the marking code would cost less per redraw but touches
every mark (decide on measurements).  Expected: 35,000 T of clean walk
down to 3,000-5,000 T in the 250-byte grids.

**T2. Walk state in registers, early exit per byte.**  Applies as on the
ZX.  The pixel-model Mode 0 grid has 4 dead bits per DTT row (20 cells in
3 bytes); the row loop takes them out of the last byte's count.  Expected,
with T1: the per-dirty-cell walk overhead (spills, catch-up: about 450 T
per dirty cell) down to under 100 T; the lazy row/column catch-up goes
away because the walk knows its row.

**T3. Clear the DTT as it is consumed.**  Applies: 5,245 T per redraw
(250 bytes; 2,600 T / 1,550 T in the smaller grids).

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
precomputed per sprite).  Expected: 11 trail cells x about 1,300 T, plus
the per-cell sweep and column tests: 20,000-25,000 T.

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
words are pushed per call for `__smallc` entries that pop them through
`exx`, and the rotation table goes through the global
`jsp_current_rottbl_msb`.  The kernels already have register entry points
(`_JSP_DRAW_*`).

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
variants than on the ZX: the kernels' destination is already abstracted by
`CC_RD` / `CC_WR` (`jsp_cc_store.inc`: absolute scratch in Model A,
`(iy+n)` in Model B), so a screen variant reads the background from the
BTT tile and writes to the screen address.  The line step is `+0x800`
(`ld a,b` / `add a,8` / `ld b,a`, against the ZX's `inc b`), so the gain
per byte is smaller than on the ZX.  Kernel sets: MASK2 + LOAD1 in the
rotating modes, IMASK + LOAD1 in the `_imask` modes, NR only in FAST; each
build links one set.  Expected: the scratch seed (8 `ldi`, 128 T; 16 / 32 of them in
Model B) and the scratch blit (400 T per Mode-2 cell) for about 30
single-sprite cells per iteration: 15,000-17,000 T in Mode 2, more in
Model B.  Cost: about 700 bytes per build on the ZX; paid for with T15
and X1 (memory must not rise).

**T15. Memory recovery.**  As on the ZX: once T10 lands, the scratch
kernels only serve overlaps and can become compact looped ones.

**X1 (CPC). Drop the BAT.**  2,000 / 1,000 / 500 bytes of fixed table that
the CPC never reads.  Removing it (and the BAT writes in the shared C code,
`jsp_init.c` and `jsp_tiles.c`, behind the CPC target switch) frees that memory below `0xA000`; it is a
memory-map change, so it needs the user's agreement (see
[Open questions](#open-questions)).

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

| Idea | Why not |
|------|---------|
| Everything in the ZX list | Same reasons on the CPC (stack-pointer reads and interrupts, flicker, memory). |
| Pre-shifted sprites per mode | Memory: Mode 0 graphics are already four times the Mode 2 ones. |
| Unrolling the line step with `set n,h` in Gray-code line order (8 T per step) | The tile and sprite data are stored line by line; reading them in Gray order costs more than it saves. |

## STAGES AND ACCEPTANCE

Stages run in the order of the status table: walk first (it is the base the
covered path hangs from), then the covered path, then the deferred
operations (independent, could run in parallel with C2 in its own
worktree), then the memory-costing kernels with the memory that pays for
them, then the measurement-driven rest.  One technique per commit, each
measured.

A stage is accepted when, for every one of the 18 configurations:

- `make cpc-oracle` (OLD = `467b30b`): 0 mismatches, default size
  (`--n 60`, registry sizes 16, 1, 20);
- `make cpc-oracle-mutants`: every mutant caught, with the mutants of the
  rewritten code replaced by mutants of the new code;
- `make cpc-stress` and `make cpc-stress-layouts`: `PASS`;
- `make cpc-tests`: `PASS` (cap32);
- the results log has T and NOPs per iteration (mixed and all-MASK2) per
  technique, and the bytes it costs, from `make cpc-bench-all`;
- `include/jsp.h` is unchanged and every ZX binary is byte-identical;
- program image + fixed tables are not above the baseline in any
  configuration.

## OPEN QUESTIONS

1. **The NOP model** has not been checked against real CPC timing.  A
   check with cap32 (`make cpc-perf-matrix`, wall clock) after the first
   stage would say whether T or NOPs predict the CPC better.
2. **Dropping the BAT on the CPC** (X1) changes the CPC memory map
   (`lib/jsp_data.c` addresses) and the shared C tile code; it is the
   cheapest way to pay for T10.  Is that acceptable, and should the freed
   memory go to the program area or the stack?
3. **MONO** (X5) is the slowest configuration by far (433,000 T against
   282,000 T for Mode 1); is it worth its own stage, or should it just
   follow the others?

## RESULTS LOG

| Date | Stage | Config | B mixed, T | B mixed, NOPs | B MASK2, T | Image |
|------|-------|--------|-----------:|--------------:|-----------:|------:|
| 2026-12-13 | C0 baseline (`467b30b`) | all 18 | see [Baseline](#baseline) | | | |

### Stage C0

Tooling, anchors and baseline (branch `opt-cpc`):

- `tools/cap32-shot.sh`, `tools/cap32-time.sh` take their Xvfb display and
  log from `CAP32_DISPLAY` / `CAP32_LOG` (defaults unchanged).
- `make cpc-bench-profile` / `cpc-bench-all`: the benchmark under
  `z88dk-ticks`, T, NOPs, per-module profile.
- `make cpc-oracle` / `cpc-oracle-mutants`: the differential oracle and its
  planted bugs (86 of 86 caught).
- `make cpc-stress` / `cpc-stress-layouts`: the stress scenario and its 18
  baseline trails.
- No file under `lib/` or `include/` changed: every CPC binary of
  `make cpc-tests` builds byte-identical to `467b30b`'s.
- The stress scenario checked by planting 11 of the oracle's mutants
  (walk, row tracking, below-SP data, IX, row-active cache, dirty marking
  over and under, Model B column loop, MASK2 kernel, MONO, Mode-0 row
  padding) in a scratch copy, one at a time: all 11 caught, at step 1 for
  most (step 11 for an under-marking, step 113 for the below-SP read, which
  needs an interrupt at the wrong instruction).
- Determinism: the trails were recorded once and replayed twice, 18 of 18
  `PASS` each time.
- `make cpc-stress-layouts` on six configurations (`2` byte, `1` pixel,
  `0` pixel, `1_mono` byte, `0_imask` pixel, `1_fast` byte): `PASS` with
  20 layouts each.  Its first run failed in every layout: the hash covered
  page 0, where the IM 1 vector's `JP` holds the address of the interrupt
  routine, which moves with the origin.  The hash now covers
  `0x0100-0x11FF` past the wrap and the trails were re-recorded.
