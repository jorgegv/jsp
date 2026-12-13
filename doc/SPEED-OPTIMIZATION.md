# JSP SPEED OPTIMIZATION

Working log of the campaign to bring JSP's redraw speed up to (and, if
possible, past) SP1's, without giving up what JSP is for: a smaller memory
footprint, the SP1 screen/sprite model and a compatible API.

- Floor: JSP at 90% of SP1's speed on the sprite benchmark.
- Stretch: JSP faster than SP1, API-compatible, still smaller than SP1.
- Hard constraint: the optimized library must render exactly what the
  current one renders, pixel for pixel and attribute for attribute, on
  every frame (see [Correctness](#correctness)).

Everything here is about the ZX Spectrum target (`lib/zx/`).  The CPC
target has its own platform layer and is not touched.

## STATUS

| Stage | What | State |
|-------|------|-------|
| 0 | Measurement tooling, baseline, analysis, plan | done |
| 0b | Equivalence stress test (correctness anchor) | in progress |
| 1 | Dirty-table walk + background-cell blit | planned |
| 2 | Covered-cell path (row lists, folded clip, register kernel calls) | planned |
| 3 | Direct-to-screen kernels for single-sprite cells | planned |
| 4 | Deferred operations (move/draw/park, dirty marking) | planned |
| 5 | Memory recovery, leftovers | planned |

## HOW SPEED IS MEASURED

Two instruments, both headless under JNEXT and both independent of the
host machine's speed.

**1. The benchmarks** (they already existed).  `tests/zx/test_redraw_bench.c`
runs on JSP and `tests/zx/bench_sp1.c` runs the same workload on SP1; time
is counted in 50 Hz frames with the ROM `FRAMES` counter.

| Phase | Work | Meaning |
|-------|------|---------|
| A0 | 200 x mark the whole screen dirty | calibration |
| A  | 200 x (mark the whole screen dirty, redraw) | background path: `A - A0` |
| B  | 1000 x (move 5 sprites of 16x16, redraw) | sprite path |

    make zx-bench            # JSP, 2 MASK2 + 3 LOAD1 sprites
    make zx-bench-mask2      # JSP, 5 MASK2 sprites
    make zx-bench-sp1        # SP1, same workloads
    make zx-bench-sp1-mask2

**2. The T-state profile** (new).  Frames are a coarse unit, and they do
not say where the time goes.  A `-DBENCH_PROF` build of either benchmark
runs only phase B, with interrupts disabled, and calls two empty marker
functions around each iteration.  `tools/zx-bench-profile.jds` (a JNEXT
debugger script) hooks the markers and reads the emulator's cycle counter,
which gives the exact number of T-states per iteration; the same run feeds
JNEXT's per-instruction profiler, and `tools/zx-profile-report.pl` folds
that histogram into per-module, per-routine and per-label tables using the
z88dk `.map` file.

    make zx-bench-profile                 # JSP, mixed workload
    make zx-bench-profile MASK2=1         # JSP, all MASK2
    make zx-bench-sp1-profile [MASK2=1]   # SP1
    make zx-bench-profile PROF_OPTS=-l    # add the per-label table

All T-state figures below are per phase-B iteration (five sprite moves
plus one redraw), averaged over the 1000 iterations.

## BASELINE

Commit `53f61e9`, 2026-12-13.

| Benchmark | JSP | SP1 | JSP speed vs SP1 |
|-----------|----:|----:|-----------------:|
| A - A0, frames (200 full redraws) | 1375 | 1314 | 96% |
| B mixed, frames (1000 sprite frames) | 2960 | 1587 | 54% |
| B all-MASK2, frames | 3134 | 1741 | 56% |
| B mixed, T-states per iteration | 203,937 | 109,317 | 54% |
| B all-MASK2, T-states per iteration | 215,970 | 119,929 | 56% |
| B mixed, worst iteration | 237,497 | 138,401 | |

So the background path was already on par with SP1, and the sprite path ran
at a bit over half of SP1's speed.  The targets for phase B (mixed) are
121,463 T per iteration for the 90% floor and 109,317 T for parity.

### Where JSP's time went

Mixed workload, T-states per iteration.  A typical iteration redraws about
55 dirty cells: 44.5 covered by a sprite and 10.5 background-only (trails).

| Part | T-states | Share | What it is |
|------|---------:|------:|------------|
| `jsp_redraw_covered_cell` | 69,455 | 34% | per covered cell: row sweep, column and clip tests, graph pointer, argument passing, colour, attribute |
| `jsp_redraw` | 62,266 | 31% | walk of the 96 dirty-table bytes, coverage test of every dirty cell against every sprite, state spills |
| Pixel kernels (8 routines) | 25,800 | 13% | the actual rotate + mask + merge (SP1's code) |
| Deferred ops (`jsp_move_sprite`, dirty marking) | 17,408 | 9% | 5 moves, each marking the old and the new footprint cell by cell |
| Cell blit to the screen | 14,562 | 7% | `jsp_draw_screen_tile` + `asm_zx_cxy2saddr` |
| Benchmark's own C code | 7,142 | 4% | not library code |
| `jsp_redraw_begin` | 6,688 | 3% | per-frame precompute, 1,340 T per sprite |

Only about a fifth of the time (kernels + blit) moves pixels.  The rest,
about 76%, is dispatch and bookkeeping: finding out which cells are dirty,
which sprite covers each one, and setting up each kernel call.

Per dirty cell, `jsp_redraw` spends about 1,130 T finding the cell and
deciding who covers it.  Each covered cell then costs another 1,560 T of
set-up in `jsp_redraw_covered_cell`, against 580 T of kernel work and
265 T of blit.

### Where SP1's time goes

| Part | T-states | Share |
|------|---------:|------:|
| Moving sprites (`sp1_MoveSprAbs` and helpers) | 42,297 | 39% |
| Update list walk + per-cell draw (`SP1DrawUpdateStruct`, `sp1_UpdateNow`) | 37,637 | 34% |
| Pixel kernels | 24,033 | 22% |
| Benchmark's own C code | 5,834 | 5% |

SP1 pays for its speed at redraw time when the sprite moves: every move
relinks the sprite's character structs into the per-cell update structs.
JSP's move is cheap by design (it only updates the descriptor and marks
cells).  That is the opening: if JSP's per-cell redraw overhead drops to
something close to SP1's, JSP comes out ahead, because it never pays
SP1's 42,000 T of sprite moving.

### Memory at baseline

| | JSP | SP1 |
|-|----:|----:|
| Benchmark program image (code + data + bss) | 9,167 B | 7,530 B |
| Fixed tables | 6,080 B | 13,612 B |
| Total | 15,247 B | 21,142 B |

JSP links every library module (SP1's figure only has the routines the
benchmark uses), and SP1 additionally takes heap for its per-sprite
structs, so the real gap is somewhat larger than the 5.9 KB shown.  This
is the number to protect: every technique below is costed in bytes as well
as in T-states.

## PLAN: THE TECHNIQUES

Each technique has an ID so that the results log below can say which ones
were tried, what each one bought, and which were dropped.

### Dirty-table walk and background cells (stage 1)

**T1. Skip clean rows four bytes at a time.**  The dirty table (DTT) holds
4 bytes per character row.  Today the walk visits all 96 bytes one by one,
each with its own pointer arithmetic: 113 T per byte even when clean,
10,800 T per redraw before any cell is drawn.  OR-ing the four bytes of a
row and testing once makes a clean row cost about 64 T (1,500 T for a
clean screen).

**T2. Walk state in registers, early exit per byte.**  Today the loop state
lives in memory and is spilled and reloaded around each cell.  The new loop
keeps the column and the remaining dirty bits in `B` and `C`, shifts with
`srl c` and leaves the byte as soon as no dirty bit is left, so the bits
above the last dirty one cost nothing.

**T3. Clear the dirty table as it is consumed.**  Each dirty byte is zeroed
when read; the 2,035 T `LDIR` that clears all 96 bytes at the end of every
redraw goes away.

**T4. Inline background blit with per-row address parts.**  On the Spectrum,
for a cell at (row, col):

- pixel address: high byte `0x40 | (row & 0x18)`, low byte `((row & 7) << 5) | col`
- attribute address: high byte `0x58 | (row >> 3)`, same low byte
- BTT entry (table is 256-aligned): high byte `btt_hi + (row >> 2)`, low byte `((row & 3) << 6) | (col << 1)`
- BAT entry: low byte is the attribute low byte plus a constant, high byte is a per-row constant

Everything that depends on the row is computed once per dirty row and
patched into the operands of the cell code (self-modifying code, kept in
z88dk's `smc_user` section).  A cell then needs an `or` with the column to
form each address, an 8-byte copy
(`ld a,(de)` / `ld (hl),a` / `inc de` / `inc h`) and the attribute store:
an estimated 330 to 340 T per background cell against 625 T today, with no
call to `jsp_draw_screen_tile` or `asm_zx_cxy2saddr`.

**T5. Foreground test per byte, not per bit.**  Today the foreground table
(FTT) byte is rotated alongside the dirty byte for all 8 bits of every
dirty byte.  A foreground cell and an uncovered cell are drawn the same way
(BTT tile + BAT attribute), so the FTT only matters where a sprite could
cover the cell.  The dirty byte is split once into its foreground and
non-foreground bits, each handled by its own loop; in rows no sprite
touches, the FTT is not read at all.

### Sprite-covered cells (stage 2)

**T6. Per-row sprite list.**  Today every dirty cell is tested against the
rectangle of every active sprite (`rd_is_covered`, about 400 T per cell
with five sprites), and covered cells then run a second, lazy row sweep.
Instead, when the walk enters a dirty row it builds, once, the list of
sprites whose rows include it (one unsigned compare per sprite:
`(row - rmin) < nrows`).  A dirty cell is then tested only against that
list, with an unsigned column compare per entry
(`ld a,b` / `sub (hl)` / `cp (hl)`).  Rows with no sprite skip all of it.

**T7. Clip rectangle folded into the sprite's visible rectangle.**  The
per-cell clip test goes away: `jsp_redraw_begin` intersects the footprint
with the clip rectangle once per frame, reproducing the current 8-bit
arithmetic exactly, and stores the result as the rectangle the walk tests
against.  A cell that every covering sprite clips out is then simply an
uncovered cell.

**T8. Frame entry laid out for the cell code.**  The 16-byte per-sprite
frame entry is reordered so the cell code reads its fields in sequence;
the row-dependent part of the graphic pointer is computed once per row
instead of by repeated addition in every cell; and the sprite colour is
stored pre-merged (`color & ~mask`, with mask `0xFF` when the sprite has no
colour), so the attribute merge is a branch-free `and` / `or`.

**T9. Kernels called with register arguments.**  Today each kernel call
pushes three words for a `__smallc` entry that pops them again, and passes
the rotation table through a global.  The kernels already have register
entry points; the cell code will use them.

### Direct-to-screen kernels (stage 3)

**T10. Single-sprite cells are drawn straight to the screen.**  Today every
covered cell is composed in an 8-byte scratch buffer: the background tile
is copied in (128 T), the kernels work on the buffer, and the buffer is
copied to the screen (about 270 T).  That is needed when several sprites
overlap in a cell, which is the rare case.  For a cell covered by exactly
one sprite, a kernel that reads the background tile through `IY` and writes
each finished byte to the screen (`ld (bc),a` / `inc b`) makes both copies
unnecessary, and still writes every screen byte exactly once (no flicker).
A LOAD1 sprite never reads the background, so its direct kernels skip the
tile lookup too.

**T11. Multi-sprite cells.**  They keep the scratch buffer.  Candidates:
start compositing at the topmost LOAD1 sprite (everything below it is
overwritten anyway), and let the last sprite write to the screen directly,
reading the buffer as its background.

### Deferred operations (stage 4)

**T12. Mark the footprint by row masks.**  `jsp_move_sprite` marks the old
and the new footprint in the dirty table one cell at a time (about 1,460 T
per footprint of 3x3 cells).  A footprint spans at most a few bytes per
row with the same bit pattern in every row, so the masks can be computed
once and OR-ed into each row.

**T13. Cheaper entry.**  Test the `registered` flag inline instead of
calling the C `jsp_register_sprite` on every move; keep arguments in
registers instead of memory temporaries.

### Per-frame precompute and leftovers (stages 2 and 5)

**T14. `jsp_redraw_begin` in one register-based pass** per sprite, writing
the new frame entry (today 1,340 T per sprite, mostly memory temporaries).

**T15. Memory recovery.**  If the direct kernels (T10) prove their worth,
the scratch kernels are only used for overlaps and can be replaced by
compact looped versions, giving back most of the bytes T10 costs.

### Ideas considered and not pursued

| Idea | Why not |
|------|---------|
| Reading tile data with the stack pointer (`pop`) | An interrupt during the copy would push its return address into the tile data. |
| Reading the background back from the screen instead of the BTT | The screen would show an intermediate state: flicker. |
| Second sprite of an overlap drawn over the first one on screen | Same: the cell would be written twice. |
| Pre-shifted sprites, or a per-frame rotated copy of each sprite | Memory: it is what JSP exists to avoid; a per-frame copy does the same table lookups, only earlier. |
| Page-aligning the BAT or the scratch tables | Changes the memory map for little gain. |
| Sorting sprites by row, per-row buckets | Extra tables and code; the per-row list (T6) gets most of the benefit. |
| Drawing by sprite instead of by cell (walk each sprite's cells in a row, with per-row coverage bitmasks) | Saves an estimated 150 T per covered cell but needs 32-bit column masks per row; kept in reserve. |

## CORRECTNESS

The optimized library must be indistinguishable from the current one.  The
existing regression suite (`make zx-tests`) compares one screenshot per
test; that is not enough for a rewrite of the redraw.

A new test, `tests/zx/test_stress.c`, drives the public API with a
pseudo-random scenario (both sprite types, several sizes, every sub-cell
alignment, screen edges, overlaps, clip rectangles, colours, foreground
tiles, parking, the pool, tile and print operations) and, after every
`jsp_redraw()`, folds the whole display file (pixels and attributes) into a
running hash.  The hash trail produced by the baseline library is
committed; `make zx-stress` replays the scenario and reports the first step
whose hash differs.  The test itself is validated by mutation: single-line
bugs are planted in the library one at a time and each must be caught.

Every stage is accepted only if `make zx-stress` and `make zx-tests` pass,
and `make cpc-tests` still passes for the CPC target.

## RESULTS LOG

To be filled in as each stage lands: date, commit, T-states per iteration
(mixed and all-MASK2), benchmark frames, bytes, and for each technique
whether it was kept.

| Date | Stage | B mixed, T | B MASK2, T | vs SP1 (mixed) | A - A0, frames | Image size |
|------|-------|-----------:|-----------:|---------------:|---------------:|-----------:|
| 2026-12-13 | baseline | 203,937 | 215,970 | 54% | 1375 | 9,167 B |
