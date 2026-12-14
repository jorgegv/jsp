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
| C1    | Dirty-table walk and background cells (T1-T5)                                 | done (`opt-cpc-c1`) |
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
[Decisions](#decisions)).  Techniques are judged on T and on NOPs;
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
memory-map change, approved for stage C4 (see [Decisions](#decisions)).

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

## DECISIONS

The three questions this plan left open, as decided after stage C0:

1. **The NOP model** is checked against cap32 wall-clock timing
   (`make cpc-perf-matrix`) by the main agent after stage C1; until then
   every stage reports both T-states and NOPs.
2. **Dropping the BAT on the CPC** (X1) is approved: the unused BAT leaves
   the CPC memory map, and the freed memory goes to the program area.  It is
   done in stage C4 (with T10, which it pays for), not before.
3. **MONO** gets no stage of its own: X5 stays in stage C5.

## RESULTS LOG

| Date | Stage | Config | B mixed, T | B mixed, NOPs | B MASK2, T | Image |
|------|-------|--------|-----------:|--------------:|-----------:|------:|
| 2026-12-13 | C0 baseline (`467b30b`) | all 18 | see [Baseline](#baseline) | | | |
| 2026-12-14 | C1: T1-T5 (`opt-cpc-c1`) | `2` pixel | 180,377 | 52,323 | 192,398 | 6,673 B |
| 2026-12-14 | C1: T1-T5 (`opt-cpc-c1`) | `2` byte | 163,826 | 47,447 | 175,834 | 6,588 B |
| 2026-12-14 | C1: T1-T5 (`opt-cpc-c1`) | `1` pixel | 251,996 | 72,870 | 275,829 | 7,170 B |
| 2026-12-14 | C1: T1-T5 (`opt-cpc-c1`) | `0` pixel | 392,428 | 113,489 | 432,479 | 7,602 B |
| 2026-12-14 | C1: T1-T5 (`opt-cpc-c1`) | all 18 | see [Stage C1](#stage-c1-dirty-table-walk-and-background-cells-t1-t5) | | | |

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

| Config | B mixed, T | vs baseline | B mixed, NOPs (caprice32 model) | B all-MASK2, T | Full redraw, T | Image (vs baseline) |
|--------|-----------:|------------:|--------------:|---------------:|---------------:|------:|
| `2` pixel | 180,377 | -19.4% | 52,323 | 192,398 | 1,032,375 | 6,673 B (-12) |
| `1` pixel | 251,996 | -10.7% | 72,870 | 275,829 | 928,600 | 7,170 B (-12) |
| `1_mono` pixel | 403,031 | -7.0% | 116,606 | 446,359 | 993,600 | 6,988 B (-39) |
| `0` pixel | 392,428 | -7.5% | 113,489 | 432,479 | 832,525 | 7,602 B (-61) |
| `2_fast` pixel | 151,074 | -22.4% | 43,879 | 159,072 | 1,032,375 | 5,986 B (-12) |
| `0_fast` pixel | 316,871 | -9.1% | 92,591 | 348,358 | 832,525 | 6,930 B (-61) |
| `1_fast` pixel | 206,606 | -12.8% | 60,225 | 222,433 | 928,600 | 6,380 B (-12) |
| `1_imask` pixel | 248,348 | -10.9% | 71,777 | 264,911 | 928,600 | 7,222 B (-12) |
| `0_imask` pixel | 382,524 | -7.7% | 110,626 | 415,484 | 832,525 | 7,347 B (-61) |
| `2` byte | 163,826 | -21.0% | 47,447 | 175,834 | 1,032,375 | 6,588 B (-12) |
| `1` byte | 248,569 | -17.5% | 71,984 | 270,479 | 1,032,375 | 7,019 B (-12) |
| `1_mono` byte | 399,091 | -11.6% | 115,718 | 440,828 | 1,415,375 | 6,879 B (-11) |
| `0` byte | 419,730 | -14.3% | 121,558 | 457,733 | 1,032,375 | 7,385 B (-12) |
| `2_fast` byte | 138,339 | -23.9% | 40,116 | 146,337 | 1,032,375 | 5,906 B (-12) |
| `0_fast` byte | 352,528 | -16.5% | 102,487 | 384,015 | 1,032,375 | 6,738 B (-12) |
| `1_fast` byte | 209,290 | -20.1% | 60,783 | 225,118 | 1,032,375 | 6,254 B (-12) |
| `1_imask` byte | 245,084 | -17.7% | 70,945 | 260,041 | 1,032,375 | 7,076 B (-12) |
| `0_imask` byte | 410,037 | -14.6% | 118,766 | 441,152 | 1,032,375 | 7,135 B (-12) |

Per technique, every configuration (columns are cumulative, in commit
order; "+bytes" is the final state):

**B mixed, T**

| Config | baseline | T2 | +T1 | +T3 | +T4 | +T5 | +bytes |
|--------|---------:|---------:|---------:|---------:|---------:|---------:|---------:|
| `2` pixel | 223,930 | 188,524 | 186,220 | 181,140 | 182,714 | 179,701 | 180,377 |
| `1` pixel | 282,266 | 257,869 | 255,956 | 253,494 | 255,199 | 252,265 | 251,996 |
| `1_mono` pixel | 433,301 | 408,904 | 406,992 | 404,529 | 406,234 | 403,300 | 403,031 |
| `0` pixel | 424,305 | 397,276 | 395,606 | 394,186 | 396,023 | 393,171 | 392,428 |
| `2_fast` pixel | 194,627 | 159,221 | 156,917 | 151,838 | 153,411 | 150,398 | 151,074 |
| `0_fast` pixel | 348,748 | 321,719 | 320,049 | 318,629 | 320,466 | 317,614 | 316,871 |
| `1_fast` pixel | 236,876 | 212,479 | 210,566 | 208,104 | 209,809 | 206,875 | 206,606 |
| `1_imask` pixel | 278,618 | 254,221 | 252,309 | 249,846 | 251,552 | 248,617 | 248,348 |
| `0_imask` pixel | 414,401 | 387,372 | 385,702 | 384,282 | 386,119 | 383,268 | 382,524 |
| `2` byte | 207,379 | 171,973 | 169,669 | 164,590 | 166,163 | 163,150 | 163,826 |
| `1` byte | 301,139 | 258,170 | 255,866 | 250,829 | 252,402 | 247,728 | 248,569 |
| `1_mono` byte | 451,661 | 408,692 | 406,388 | 401,351 | 402,924 | 398,250 | 399,091 |
| `0` byte | 489,621 | 432,155 | 429,851 | 424,890 | 426,463 | 418,593 | 419,730 |
| `2_fast` byte | 181,892 | 146,486 | 144,182 | 139,102 | 140,676 | 137,663 | 138,339 |
| `0_fast` byte | 422,418 | 364,952 | 362,648 | 357,687 | 359,260 | 351,391 | 352,528 |
| `1_fast` byte | 261,859 | 218,891 | 216,586 | 211,550 | 213,123 | 208,449 | 209,290 |
| `1_imask` byte | 297,653 | 254,685 | 252,380 | 247,344 | 248,917 | 244,243 | 245,084 |
| `0_imask` byte | 479,927 | 422,461 | 420,157 | 415,196 | 416,769 | 408,899 | 410,037 |

**B mixed, NOPs (caprice32 model)**

| Config | baseline | T2 | +T1 | +T3 | +T4 | +T5 | +bytes | vs baseline |
|--------|---------:|---------:|---------:|---------:|---------:|---------:|---------:|---------:|
| `2` pixel | 65,193 | 54,574 | 53,905 | 52,455 | 52,912 | 52,096 | 52,323 | -19.7% |
| `1` pixel | 81,840 | 74,484 | 73,934 | 73,232 | 73,724 | 72,929 | 72,870 | -11.0% |
| `1_mono` pixel | 125,575 | 118,219 | 117,669 | 116,967 | 117,460 | 116,665 | 116,606 | -7.1% |
| `0` pixel | 122,943 | 114,816 | 114,336 | 113,932 | 114,461 | 113,688 | 113,489 | -7.7% |
| `2_fast` pixel | 56,749 | 46,130 | 45,461 | 44,011 | 44,468 | 43,652 | 43,879 | -22.7% |
| `0_fast` pixel | 102,046 | 93,918 | 93,439 | 93,034 | 93,563 | 92,790 | 92,591 | -9.3% |
| `1_fast` pixel | 69,194 | 61,838 | 61,288 | 60,586 | 61,078 | 60,283 | 60,225 | -13.0% |
| `1_imask` pixel | 80,746 | 73,391 | 72,840 | 72,139 | 72,631 | 71,836 | 71,777 | -11.1% |
| `0_imask` pixel | 120,081 | 111,953 | 111,474 | 111,070 | 111,598 | 110,826 | 110,626 | -7.9% |
| `2` byte | 60,317 | 49,698 | 49,029 | 47,579 | 48,036 | 47,220 | 47,447 | -21.3% |
| `1` byte | 87,539 | 74,634 | 73,965 | 72,528 | 72,984 | 71,710 | 71,984 | -17.8% |
| `1_mono` byte | 131,274 | 118,368 | 117,699 | 116,263 | 116,719 | 115,445 | 115,718 | -11.8% |
| `0` byte | 142,272 | 124,984 | 124,315 | 122,901 | 123,358 | 121,202 | 121,558 | -14.6% |
| `2_fast` byte | 52,986 | 42,367 | 41,698 | 40,248 | 40,705 | 39,889 | 40,116 | -24.3% |
| `0_fast` byte | 123,200 | 105,912 | 105,243 | 103,830 | 104,286 | 102,130 | 102,487 | -16.8% |
| `1_fast` byte | 76,338 | 63,433 | 62,764 | 61,327 | 61,784 | 60,510 | 60,783 | -20.4% |
| `1_imask` byte | 86,500 | 73,594 | 72,926 | 71,489 | 71,945 | 70,672 | 70,945 | -18.0% |
| `0_imask` byte | 139,480 | 122,192 | 121,523 | 120,109 | 120,565 | 118,409 | 118,766 | -14.9% |

**B all-MASK2, NOPs (caprice32 model)**

| Config | baseline | T2 | +T1 | +T3 | +T4 | +T5 | +bytes | vs baseline |
|--------|---------:|---------:|---------:|---------:|---------:|---------:|---------:|---------:|
| `2` pixel | 68,519 | 57,900 | 57,231 | 55,782 | 56,238 | 55,423 | 55,649 | -18.8% |
| `1` pixel | 88,289 | 80,933 | 80,383 | 79,681 | 80,173 | 79,378 | 79,320 | -10.2% |
| `1_mono` pixel | 137,561 | 130,205 | 129,655 | 128,953 | 129,445 | 128,650 | 128,592 | -6.5% |
| `0` pixel | 133,828 | 125,700 | 125,221 | 124,817 | 125,345 | 124,573 | 124,374 | -7.1% |
| `2_fast` pixel | 58,943 | 48,324 | 47,655 | 46,206 | 46,662 | 45,846 | 46,073 | -21.8% |
| `0_fast` pixel | 110,678 | 102,550 | 102,071 | 101,667 | 102,195 | 101,423 | 101,223 | -8.5% |
| `1_fast` pixel | 73,534 | 66,178 | 65,628 | 64,926 | 65,418 | 64,623 | 64,565 | -12.2% |
| `1_imask` pixel | 85,085 | 77,730 | 77,179 | 76,477 | 76,970 | 76,175 | 76,116 | -10.5% |
| `0_imask` pixel | 128,740 | 120,612 | 120,133 | 119,729 | 120,257 | 119,484 | 119,285 | -7.3% |
| `2` byte | 63,643 | 53,024 | 52,355 | 50,906 | 51,362 | 50,547 | 50,774 | -20.2% |
| `1` byte | 93,617 | 80,712 | 80,043 | 78,606 | 79,062 | 77,788 | 78,062 | -16.6% |
| `1_mono` byte | 142,994 | 130,089 | 129,420 | 127,983 | 128,439 | 127,166 | 127,439 | -10.9% |
| `0` byte | 152,783 | 135,495 | 134,826 | 133,412 | 133,868 | 131,712 | 132,069 | -13.6% |
| `2_fast` byte | 55,180 | 44,561 | 43,892 | 42,443 | 42,899 | 42,084 | 42,310 | -23.3% |
| `0_fast` byte | 131,833 | 114,544 | 113,876 | 112,462 | 112,918 | 110,762 | 111,119 | -15.7% |
| `1_fast` byte | 80,678 | 67,773 | 67,104 | 65,667 | 66,124 | 64,850 | 65,123 | -19.3% |
| `1_imask` byte | 90,573 | 77,668 | 76,999 | 75,562 | 76,019 | 74,745 | 75,018 | -17.2% |
| `0_imask` byte | 147,833 | 130,545 | 129,876 | 128,462 | 128,918 | 126,762 | 127,119 | -14.0% |

**B all-MASK2, T**

| Config | baseline | T2 | +T1 | +T3 | +T4 | +T5 | +bytes |
|--------|---------:|---------:|---------:|---------:|---------:|---------:|---------:|
| `2` pixel | 235,951 | 200,545 | 198,241 | 193,162 | 194,735 | 191,722 | 192,398 |
| `1` pixel | 306,099 | 281,702 | 279,790 | 277,327 | 279,032 | 276,098 | 275,829 |
| `1_mono` pixel | 476,629 | 452,232 | 450,320 | 447,857 | 449,562 | 446,628 | 446,359 |
| `0` pixel | 464,356 | 437,327 | 435,657 | 434,236 | 436,074 | 433,222 | 432,479 |
| `2_fast` pixel | 202,624 | 167,219 | 164,915 | 159,835 | 161,408 | 158,396 | 159,072 |
| `0_fast` pixel | 380,235 | 353,206 | 351,536 | 350,116 | 351,953 | 349,101 | 348,358 |
| `1_fast` pixel | 252,703 | 228,306 | 226,394 | 223,931 | 225,636 | 222,702 | 222,433 |
| `1_imask` pixel | 295,181 | 270,784 | 268,871 | 266,409 | 268,114 | 265,180 | 264,911 |
| `0_imask` pixel | 447,361 | 420,332 | 418,662 | 417,242 | 419,080 | 416,228 | 415,484 |
| `2` byte | 219,387 | 183,981 | 181,677 | 176,598 | 178,171 | 175,158 | 175,834 |
| `1` byte | 323,048 | 280,080 | 277,776 | 272,739 | 274,312 | 269,638 | 270,479 |
| `1_mono` byte | 493,397 | 450,428 | 448,124 | 443,087 | 444,660 | 439,986 | 440,828 |
| `0` byte | 527,623 | 470,157 | 467,853 | 462,892 | 464,465 | 456,595 | 457,733 |
| `2_fast` byte | 189,889 | 154,484 | 152,179 | 147,100 | 148,673 | 145,661 | 146,337 |
| `0_fast` byte | 453,905 | 396,439 | 394,135 | 389,174 | 390,747 | 382,878 | 384,015 |
| `1_fast` byte | 277,687 | 234,718 | 232,414 | 227,377 | 228,950 | 224,277 | 225,118 |
| `1_imask` byte | 312,610 | 269,642 | 267,338 | 262,301 | 263,874 | 259,200 | 260,041 |
| `0_imask` byte | 511,042 | 453,577 | 451,272 | 446,312 | 447,885 | 440,015 | 441,152 |

**image**

| Config | baseline | T2 | +T1 | +T3 | +T4 | +T5 | +bytes |
|--------|---------:|---------:|---------:|---------:|---------:|---------:|---------:|
| `2` pixel | 6,685 | 6,671 | 6,698 | 6,687 | 6,761 | 6,807 | 6,673 |
| `1` pixel | 7,182 | 7,137 | 7,154 | 7,143 | 7,231 | 7,277 | 7,170 |
| `1_mono` pixel | 7,027 | 6,982 | 6,999 | 6,988 | 7,017 | 7,063 | 6,988 |
| `0` pixel | 7,663 | 7,561 | 7,574 | 7,563 | 7,652 | 7,698 | 7,602 |
| `2_fast` pixel | 5,998 | 5,984 | 6,011 | 6,000 | 6,074 | 6,120 | 5,986 |
| `0_fast` pixel | 6,991 | 6,889 | 6,902 | 6,891 | 6,980 | 7,026 | 6,930 |
| `1_fast` pixel | 6,392 | 6,347 | 6,364 | 6,353 | 6,441 | 6,487 | 6,380 |
| `1_imask` pixel | 7,234 | 7,189 | 7,206 | 7,195 | 7,283 | 7,329 | 7,222 |
| `0_imask` pixel | 7,408 | 7,306 | 7,319 | 7,308 | 7,397 | 7,443 | 7,347 |
| `2` byte | 6,600 | 6,586 | 6,613 | 6,602 | 6,676 | 6,722 | 6,588 |
| `1` byte | 7,031 | 7,017 | 7,044 | 7,033 | 7,107 | 7,153 | 7,019 |
| `1_mono` byte | 6,890 | 6,874 | 6,901 | 6,890 | 6,939 | 6,985 | 6,879 |
| `0` byte | 7,397 | 7,383 | 7,410 | 7,399 | 7,473 | 7,519 | 7,385 |
| `2_fast` byte | 5,918 | 5,904 | 5,931 | 5,920 | 5,994 | 6,040 | 5,906 |
| `0_fast` byte | 6,750 | 6,736 | 6,763 | 6,752 | 6,826 | 6,872 | 6,738 |
| `1_fast` byte | 6,266 | 6,252 | 6,279 | 6,268 | 6,342 | 6,388 | 6,254 |
| `1_imask` byte | 7,088 | 7,074 | 7,101 | 7,090 | 7,164 | 7,210 | 7,076 |
| `0_imask` byte | 7,147 | 7,133 | 7,160 | 7,149 | 7,223 | 7,269 | 7,135 |

**Full redraw (phase A), T**

| Config | baseline | T2 | +T1 | +T3 | +T4 | +T5 | +bytes |
|--------|---------:|---------:|---------:|---------:|---------:|---------:|---------:|
| `2` pixel | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 | 931,810 | 809,891 | 1,032,375 |
| `1` pixel | 1,209,927 | 1,178,095 | 1,180,028 | 1,178,635 | 829,185 | 768,266 | 928,600 |
| `1_mono` pixel | 2,224,927 | 2,193,095 | 2,195,028 | 2,193,635 | 1,077,185 | 1,016,266 | 993,600 |
| `0` pixel | 1,052,270 | 1,027,470 | 1,028,853 | 1,028,010 | 726,835 | 696,216 | 832,525 |
| `2_fast` pixel | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 | 931,810 | 809,891 | 1,032,375 |
| `0_fast` pixel | 1,052,270 | 1,027,470 | 1,028,853 | 1,028,010 | 726,835 | 696,216 | 832,525 |
| `1_fast` pixel | 1,209,927 | 1,178,095 | 1,180,028 | 1,178,635 | 829,185 | 768,266 | 928,600 |
| `1_imask` pixel | 1,209,927 | 1,178,095 | 1,180,028 | 1,178,635 | 829,185 | 768,266 | 928,600 |
| `0_imask` pixel | 1,052,270 | 1,027,470 | 1,028,853 | 1,028,010 | 726,835 | 696,216 | 832,525 |
| `2` byte | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 | 931,810 | 809,891 | 1,032,375 |
| `1` byte | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 | 931,810 | 809,891 | 1,032,375 |
| `1_mono` byte | 2,486,552 | 2,400,995 | 2,404,303 | 2,401,535 | 1,592,810 | 1,470,891 | 1,415,375 |
| `0` byte | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 | 931,810 | 809,891 | 1,032,375 |
| `2_fast` byte | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 | 931,810 | 809,891 | 1,032,375 |
| `0_fast` byte | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 | 931,810 | 809,891 | 1,032,375 |
| `1_fast` byte | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 | 931,810 | 809,891 | 1,032,375 |
| `1_imask` byte | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 | 931,810 | 809,891 | 1,032,375 |
| `0_imask` byte | 1,449,552 | 1,381,995 | 1,385,303 | 1,382,535 | 931,810 | 809,891 | 1,032,375 |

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
profile report (`f80b816`), baseline included (re-measured on `5df2cc3`);
the [Baseline](#baseline) table above still has the first model's.

Notes for users of the library:

- `jsp_redraw` now uses IY in the background cells of the pixel model (the
  covered path already used it); IX is preserved, as before.
- The dirty table is cleared byte by byte as the redraw reads it: a cell an
  interrupt routine marks dirty during a redraw is drawn in the next frame
  instead of being lost.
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
