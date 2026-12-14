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
target has its own platform layer (`lib/cpc/`, its own copies of the same
modules) and is not touched: it gains nothing from this work and must keep
behaving as before.  Porting the techniques to it is left for an issue, to
be filed once the ZX work is done and tested (stage 8).

## STATUS

| Stage | What                                                                     | State                                                                      |
|-------|--------------------------------------------------------------------------|----------------------------------------------------------------------------|
| 0     | Measurement tooling, baseline, analysis, plan                            | done                                                                       |
| 0b    | Equivalence stress test (correctness anchor)                             | done, merged (review fixes included)                                       |
| 0c    | Design review: two independent critiques, one with a working prototype   | done                                                                       |
| 1     | Dirty-table walk + background-cell blit (T1-T5)                          | done, merged                                                               |
| 2     | Covered-cell path: row lists, folded clip, new frame entry (T6-T9, T14)  | done, merged                                                               |
| 3     | Direct-to-screen kernels for single-sprite cells (T10)                   | done, merged                                                               |
| 4     | Deferred operations: move/draw/park, dirty marking (T12, T13, T13b)      | done, merged                                                               |
| 5     | Multi-sprite cells and memory recovery (T11, T15)                        | done, merged; the nine unused scratch-kernel files deleted                 |
| 6     | Sprite-major pass (T16) and small tunings (T17), decided on measurements | done, merged: T17 kept, T16 rejected                                       |
| 7     | Showcase demos: maximum sprites at 25 and 50 fps, MASK2 and LOAD1        | done; final counts 3 / 7 / 4 / 9 (see [Showcase demos](#showcase-demos))   |
| 8     | CPC: file an issue for porting these techniques to `lib/cpc/`            | issue #27 filed; stage C0 (tooling, anchors, baseline, plan) merged; see `doc/CPC-SPEED-OPTIMIZATION.md` |

## HOW SPEED IS MEASURED

Two instruments, both headless under JNEXT and both independent of the
host machine's speed.

**1. The benchmarks** (they already existed).  `tests/zx/test_redraw_bench.c`
runs on JSP and `tests/zx/bench_sp1.c` runs the same workload on SP1; time
is counted in 50 Hz frames with the ROM `FRAMES` counter.

| Phase | Work                                        | Meaning                   |
|-------|---------------------------------------------|---------------------------|
| A0    | 200 x mark the whole screen dirty           | calibration               |
| A     | 200 x (mark the whole screen dirty, redraw) | background path: `A - A0` |
| B     | 1000 x (move 5 sprites of 16x16, redraw)    | sprite path               |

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

**Stack placement.**  Until commit `e1b368e` the JSP benchmark ran with its
stack where the BASIC loader leaves it, just below `0x8000`, in contended
memory: every `push`, `pop`, `call` and `ret` paid ULA contention, which
the SP1 benchmark (stack at `0xD000`) does not.  The JSP benchmark now sets
its stack at `0xE600`.  That is worth 2,900 T per iteration, and it is a
property of the test, not a library improvement, so the baseline is given
with the corrected stack and the first measurement is kept as a note.

## BASELINE

Commit `e1b368e` (the library of `53f61e9`, benchmark stack corrected),
2026-12-13.

| Benchmark                            |     JSP |     SP1 | JSP speed vs SP1 |
|--------------------------------------|--------:|--------:|-----------------:|
| A - A0, frames (200 full redraws)    |    1364 |    1314 |              96% |
| B mixed, frames (1000 sprite frames) |    2917 |    1587 |              54% |
| B all-MASK2, frames                  |    3092 |    1741 |              56% |
| B mixed, T-states per iteration      | 201,019 | 109,317 |              54% |
| B all-MASK2, T-states per iteration  | 213,018 | 119,929 |              56% |
| B mixed, worst iteration             | 233,537 | 138,401 |                  |

With the stack in contended memory, as first measured: 203,937 and
215,970 T per iteration, 2960 and 3134 frames, A - A0 = 1375 frames.

So the background path was already on par with SP1, and the sprite path ran
at a bit over half of SP1's speed.  The targets for phase B (mixed) are
121,463 T per iteration for the 90% floor and 109,317 T for parity.

### Where JSP's time went

Mixed workload, T-states per iteration.  A typical iteration redraws about
49 dirty cells in 12 dirty rows: 38.5 covered by a sprite (0.8 of them by
two) and 10.4 background-only (trails).  A 16x16 sprite covers 7.7 cells on
average, not 9, because its x or y is cell-aligned part of the time.  (The
first version of this page said 55 / 44.5 / 10.5; the design review
recounted the cells from three independent sources.)

| Part | T-states | Share | What it is |
|------|---------:|------:|------------|
| `jsp_redraw_covered_cell` | 68,488 | 34% | per covered cell: row sweep, column and clip tests, graph pointer, argument passing, colour, attribute |
| `jsp_redraw` | 61,919 | 31% | walk of the 96 dirty-table bytes, coverage test of every dirty cell against every sprite, state spills |
| Pixel kernels (8 routines) | 25,233 | 13% | the actual rotate + mask + merge (SP1's code) |
| Deferred ops (`jsp_move_sprite`, dirty marking) | 17,260 | 9% | 5 moves, each marking the old and the new footprint cell by cell |
| Cell blit to the screen | 14,262 | 7% | `jsp_draw_screen_tile` + `asm_zx_cxy2saddr` |
| Benchmark's own C code | 7,037 | 4% | not library code |
| `jsp_redraw_begin` | 6,635 | 3% | per-frame precompute, 1,330 T per sprite |

Only about a fifth of the time (kernels + blit) moves pixels.  The rest,
about 77%, is dispatch and bookkeeping: finding out which cells are dirty,
which sprite covers each one, and setting up each kernel call.

Per dirty cell, `jsp_redraw` spends about 1,270 T finding the cell and
deciding who covers it.  Each covered cell then costs another 1,780 T of
set-up in `jsp_redraw_covered_cell`, against 655 T of kernel work and
290 T of blit.

### Where SP1's time goes

| Part                                                                      | T-states | Share |
|---------------------------------------------------------------------------|---------:|------:|
| Moving sprites (`sp1_MoveSprAbs` and helpers)                             |   42,297 |   39% |
| Update list walk + per-cell draw (`SP1DrawUpdateStruct`, `sp1_UpdateNow`) |   37,637 |   34% |
| Pixel kernels                                                             |   24,033 |   22% |
| Benchmark's own C code                                                    |    5,834 |    5% |

SP1 pays for its speed at redraw time when the sprite moves: every move
relinks the sprite's character structs into the per-cell update structs.
JSP's move is cheap by design (it only updates the descriptor and marks
cells).  That is the opening: if JSP's per-cell redraw overhead drops to
something close to SP1's, JSP comes out ahead, because it never pays
SP1's 42,000 T of sprite moving.

### Memory at baseline

|                                             |      JSP |      SP1 |
|---------------------------------------------|---------:|---------:|
| Benchmark program image (code + data + bss) |  9,170 B |  7,530 B |
| Fixed tables                                |  6,080 B | 11,795 B |
| Total                                       | 15,250 B | 19,325 B |

JSP links every library module (SP1's figure only has the routines the
benchmark uses).  SP1's image already includes its 3,000-byte malloc heap
for the per-sprite structs (`__malloc_block` in its bss), of which the
benchmark's five sprites use about 1.5 KB (structs plus allocator headers).  (Corrected 2026-12-14: this
table first gave SP1's fixed tables as 13,612 B, an addition error, and
said the heap came on top; SP1's tables are 11,795 B, `0xD1ED-0xFFFF` per
z88dk's `config_sp1.m4`.)  This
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
keeps the cell's low address byte and the remaining dirty bits in `B` and
`C`, shifts with `srl c` (22 T per clean bit) and leaves the byte as soon
as no dirty bit is left, so the bits above the last dirty one cost nothing.

**T3. Clear the dirty table as it is consumed.**  Each dirty byte is zeroed
when read; the 2,035 T `LDIR` that clears all 96 bytes at the end of every
redraw goes away.

**T4. Inline background blit with per-row address parts.**  On the Spectrum,
for a cell at (row, col), with `L0 = ((row & 7) << 5) | col`:

- pixel address: high byte `0x40 | (row & 0x18)`, low byte `L0`
- attribute address: high byte `0x58 | (row >> 3)`, low byte `L0`
- BTT entry (table is 256-aligned): high byte `btt_hi + (row >> 2)`, low byte `L0 << 1`
- BAT entry (the table's low byte is `0x40`): high byte `bat_hi + ((row + 2) >> 3)`, low byte `L0 + 0x40`

With `L0` in a register, the four high bytes are all that depends on the
row.  They are computed once per dirty row and patched into the operands
of the cell code (self-modifying code, kept in z88dk's `smc_user` section).
A background cell is then 273 T: the tile pointer from the BTT (37 T), an
8-byte copy at 24 T per byte (`ld a,(de)` / `ld (hl),a` / `inc de` /
`inc h`) and the attribute (43 T), against 625 T today, with no call to
`jsp_draw_screen_tile` or `asm_zx_cxy2saddr`.  (The first version of this
plan kept the column in the register and estimated 330 to 340 T; the `L0`
form came out of the design review.)

**T5. Foreground test per byte, not per bit.**  Today the foreground table
(FTT) byte is rotated alongside the dirty byte for all 8 bits of every
dirty byte.  A foreground cell and an uncovered cell are drawn the same way
(BTT tile + BAT attribute), so the FTT only matters where a sprite could
cover the cell.  The dirty byte is split once into its foreground and
non-foreground bits, each handled by its own loop (and each tested for
zero first: a bit loop entered with no bits would not end); in rows no
sprite touches, the FTT is not read at all.

### Sprite-covered cells (stage 2)

**T6. Per-row sprite list.**  Today every dirty cell is tested against the
rectangle of every active sprite (`rd_is_covered`, about 400 T per cell
with five sprites), and covered cells then run a second, lazy row sweep.
Instead, when the walk enters a dirty row it builds, once, the list of
sprites whose rows include it (one unsigned compare per sprite:
`(row - rmin) < nrows`).  A dirty cell is then tested only against that
list, with an unsigned column compare per entry
(`ld a,b` / `sub (hl)` / `cp (hl)`).  The list ends with a sentinel entry
that every column hits and that means "background cell", so the scan needs
no end test.  Rows with no sprite skip all of it.

**T7. Clip rectangle folded into the sprite's visible rectangle.**  The
per-cell clip test goes away: `jsp_redraw_begin` intersects the footprint
with the clip rectangle once per frame, reproducing the current 8-bit
arithmetic exactly, and stores the result as the rectangle the walk tests
against.  A cell that every covering sprite clips out is then simply an
uncovered cell.  The design review checked the folding against the current
per-cell test for all 58.7 million single-axis cases: no difference.

**T8. Frame entry laid out for the cell code.**  The per-sprite frame entry
is reordered so the cell code reads its fields in sequence.  The
row-dependent part of the graphic pointer is computed once per row instead
of by repeated addition in every cell, and without a multiplication: with
`GV = pixels - ypos * bytes_per_line` stored per frame, the pointer for any
row is `GV + row * cs`, clipped or not.  The sprite colour is stored
pre-merged (`color & ~mask`, with mask `0xFF` when the sprite has no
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
tile lookup too.  Six kernels, 8 lines unrolled, T-states per byte:

| Kernel                  | MASK2 | LOAD1 |
|-------------------------|------:|------:|
| Left or right border    |    86 |    31 |
| Middle column           |   142 |    69 |
| No rotation (x aligned) |    50 |    24 |

The design review assembled these sequences and compared them with the
existing kernels on 2,800 random cases: same bytes.

**T11. Multi-sprite cells** (stage 5).  They keep the scratch buffer.  Candidates:
start compositing the pixels at the topmost LOAD1 sprite (everything below
it is overwritten anyway), and let the last sprite write to the screen
directly, reading the buffer as its background.  The attribute is another
matter: it has to be merged over every covering sprite in z-order, because
a lower sprite's colour survives under an upper sprite that has no colour
or a partial colour mask.

### Deferred operations (stage 4)

**T12. Mark the footprint by row masks.**  `jsp_move_sprite` marks the old
and the new footprint in the dirty table one cell at a time (about 1,460 T
per footprint of 3x3 cells).  A footprint spans at most a few bytes per
row with the same bit pattern in every row, so the masks can be computed
once and OR-ed into each row.  The set of cells marked must not change:
it is deliberately larger than the set the redraw composites (one extra
column for cell-aligned sprites, old position marked without the clip
rectangle), and a cell marked "for nothing" is still recomposited from live
sprite state.  A prototype of the marking measured 478 T per footprint.

**T13. Cheaper entry.**  Test the `registered` flag inline instead of
calling the C `jsp_register_sprite` on every move; keep arguments in
registers instead of memory temporaries.

**T13b. Skip the second mark when it cannot add a cell.**  If the sprite
was already active and its cell origin and y-alignment class are unchanged,
the new footprint is the old one intersected with the clip rectangle: the
old-position mark has already covered it.  That is 35% of the benchmark's
moves, and most moves of a slow sprite.

### Per-frame precompute and leftovers (stages 2 and 5)

**T14. `jsp_redraw_begin` in one register-based pass** per sprite, writing
the new frame entry (today 1,340 T per sprite, mostly memory temporaries).

**T15. Memory recovery.**  If the direct kernels (T10) prove their worth,
the scratch kernels are only used for overlaps and can be replaced by
compact looped versions, giving back most of the bytes T10 costs.  The
review's prototype does it in 112 bytes against 738: two rotating kernels
that treat a border as a middle column with a dummy neighbour, plus two
unrotated ones.

### Candidates that came out of the design review (stage 6)

**T16. Sprite-major pass for isolated sprites.**  After T1-T10 the largest
overhead left is per dirty row, not per cell: row constants, list build and
byte loop cost about 1,350 T per dirty row, and a dirty row holds only 4
dirty cells on this workload.  A sprite whose visible rectangle touches no
other sprite's can instead walk its own cells, draw the dirty ones with the
same handlers and kernels, and clear their dirty bits; the cell-driven walk
then only finds trails, foreground cells and overlapping sprites.  The
dirty table itself is the to-do list, so no extra masks are needed.
Measured on the prototype: 10,500 T per iteration less at 16x16, more with
larger sprites or more sprites per row, for about 350 bytes.

**T17. Small tunings**, each to be measured on its own: a per-row "no two
sprites overlap here" flag that ends the scan at the first hit, a
"foreground tiles in use" flag that skips the FTT read, the offset of the
last column stored in the frame entry, work tables aligned so that 8-bit
pointer steps are safe.

### Ideas considered and not pursued

| Idea | Why not |
|------|---------|
| Reading tile data with the stack pointer (`pop`) | An interrupt during the copy would push its return address into the tile data. |
| Reading the background back from the screen instead of the BTT | The screen would show an intermediate state: flicker. |
| Second sprite of an overlap drawn over the first one on screen | Same: the cell would be written twice. |
| Pre-shifted sprites, or a per-frame rotated copy of each sprite | Memory: it is what JSP exists to avoid; a per-frame copy does the same table lookups, only earlier. |
| Page-aligning the BAT | Changes the memory map for little gain. |
| Sorting sprites by row, per-row buckets | Extra tables and code; the per-row list (T6) gets most of the benefit. |
| Drawing by sprite instead of by cell, with 32-bit column masks per row to detect overlaps | The masks are not needed: see T16, which uses the dirty table itself and leaves overlaps to the cell-driven walk. |
| Keeping per-cell sprite lists up to date at move time, as SP1 does | It is what makes SP1's moves cost 42,000 T; JSP's whole advantage is not paying it. |
| Looping the direct kernels instead of unrolling them | Saves about 105 bytes per kernel and costs 38% of the kernel time. |
| A table of per-row constants instead of computing them | 1.5% for 50 bytes; revisit only if bytes are left over. |
| Code stubs embedded in the frame entries (SP1 style) | About 2% for 160 to 640 bytes of RAM. |
| One bounding box for the old and the new footprint of a move | Marks cells that are not marked today on diagonal moves. |

## DESIGN REVIEW

Before any library code changed, the plan was attacked by two independent
reviewers that worked from the code and did not see each other's results.

**Equivalence.**  The first ran unmodified copies of the current assembly
under `z88dk-ticks` and compared them with a model of the design: 96,000
random redraws (49.5 million cells, with odd clip rectangles, off-screen
and tall sprites, foreground tiles, tiles and sprite data straddling
pages), every single-axis case of the clip folding, the six direct kernel
sequences against the real kernels, and 6,000 deferred operations.  The
design draws the same bytes as the current code for every sprite with at
least one row and one column, with two exceptions and a list of traps.

**Performance.**  The second built a working prototype of the new redraw
and replayed the benchmark's 1000 frames on it, every frame compared byte
for byte with a reference renderer, then profiled it.

What changed in the plan as a result:

| Finding | Consequence |
|---------|-------------|
| Starting an overlap at the topmost LOAD1 sprite gives the right pixels but loses the colour of the sprites below it | The attribute is always merged over every covering sprite (T11) |
| A sprite with 0 columns at a cell-aligned x would render differently | `rows >= 1` and `cols >= 1` become a documented precondition |
| `ex af,af'` in a kernel would make AF' live in main code for the first time; an interrupt routine that uses it as a quick save would corrupt sprites | No AF' anywhere in the library; the AF'-free middle kernel turned out 4 T per byte cheaper |
| The marked set and the composited set differ on purpose in five ways | T12 is written from the marking rules, not from the frame entry; the dirty table before each redraw becomes part of what the tests compare |
| Byte masks built before the clamp to column 31 would mark the next row, and for row 23 write into the BTT | Clamp first; at most 4 masks per row |
| 8-bit arithmetic for the row offset breaks for MASK2 sprites 17 rows tall | 16-bit, and no multiplication at all with `GV` (T8) |
| The existing kernels' register entry points need the destination in `BC` on every call | Loaded before each call |
| `test_registry_limit` inspects a table that disappears, and the new list needs one more slot for the sentinel | Test rewritten for the new list; its reference screenshot stays |
| The frame entry and its tables are declared in files the CPC target shares | ZX-only declarations; the CPC ones are left as they are |
| A bit loop entered with no bits does not end | Each half of the foreground split is tested first (T5) |
| With the cell's low address byte in the register, the row constants of the background cell are single-byte immediates | 273 T per background cell (T4) |
| Per-dirty-row work is the largest overhead left after the redesign | T16 |
| The benchmark iteration has 49 dirty cells, not 55 | Baseline text corrected |
| The JSP benchmark's stack was in contended memory | Benchmark fixed, baseline re-measured |

Projection, nominal T-states per iteration.  These are prototype figures,
not library results; what the library really does is in the results log.

|                                                        | Mixed | All MASK2 |
|--------------------------------------------------------|------:|----------:|
| Baseline                                               |  201K |      213K |
| SP1                                                    |  109K |      120K |
| The plan as first written (estimate)                   |   72K |       88K |
| Prototype of the plan, untuned (redraw measured)       |   82K |       95K |
| Same, with the tunings found in the review             |   77K |       89K |
| Prototype with the sprite-major pass (T16), untuned    |   73K |       85K |
| Same, tuned                                            |   66K |       79K |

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

After its review the scenario also runs with interrupts on in four steps
out of five (an IM 2 routine that writes below the stack and changes AF'),
and its last 275 steps fill the display with a pattern before each step,
so that the hash pins the exact set of cells redrawn.  `make
zx-stress-layouts` links the same scenario again at other origins, one per
position that puts a library table or object across a 256-byte page
boundary, and every run must give the same trail: it catches bugs such as
an 8-bit pointer step that one link layout hides.  With the stages 1-4
library: `STRESS: PASS (1738 steps, hash E56759D5)` and `STRESS LAYOUTS:
PASS (122 layouts)`.  With the final library (stages 1-6 merged): `STRESS:
PASS (1738 steps, hash E56759D5)` and `STRESS LAYOUTS: PASS (226 layouts,
1738 steps, hash E56759D5)`; the differential run `ACCEPT: 133080
scenarios, 0 mismatches` and all 107 planted bugs of stages 5 and 6 (the
implementers' and the reviewers') caught.

During development every stage is also checked by a differential run under
`z88dk-ticks`, which needs no emulator and does thousands of cases per
minute: the baseline assembly and the new assembly execute one redraw (or
one deferred operation) from the same random memory image, and afterwards
the display file, the dirty table, the registers at exit and everything
else in the 64K are compared.  That catches what a screen hash cannot see:
a stray write, or a different set of cells marked dirty.

Every stage is accepted only if the differential run, `make zx-stress`
and `make zx-tests` pass, and `make cpc-tests` still passes for the CPC
target.  `make zx-stress-layouts` ran per stage up to stage 4; from stages
5 and 6 on it runs once, on the merged tree at the end of the ZX work
(decided 2026-12-14, to shorten the stages; the differential run already
places the library's tables across page boundaries).

Contracts the optimized library keeps or adds:

- `IX` is preserved by every entry point; `IY` is not (as today).
- The alternate `BC`/`DE`/`HL` set is used inside `jsp_redraw` (as today):
  an interrupt routine must preserve it.  `AF'` is never used.
- A sprite has at least one row and one column.

## SHOWCASE DEMOS

Four demo programs show how many sprites the library keeps on screen at a
locked frame rate: MASK2 and LOAD1 sprites, at 50 fps (one update per frame)
and at 25 fps (one update every two frames).  An update moves every sprite
and then calls `jsp_redraw()`.  The four are builds of one source,
`demos/zx/demo_sprites.c`:

```bash
make zx-demos                    # build/demo_{mask2,load1}_{50,25}.tap
make zx-run-demo DEMO=load1_25   # build one and launch it in FUSE
make zx-demos-max                # measure the counts and check the demos
```

What "the most sprites" means here:

- The sprites are 16x16 pixels and every one moves on every update, in both
  axes: 1 pixel per update at 50 fps and 2 pixels at 25 fps, which is the
  same speed on screen.
- No two sprites ever share a character cell.  They move in five lanes of 32
  pixel rows.  A lane's sprites cross the screen side by side, 32 pixels
  apart, bouncing off its edges while they bob up and down; alternate lanes
  go opposite ways.  Sprite number i runs in lane i mod 5, so the sprites
  spread over the lanes instead of sharing rows.  With free overlap the cost
  of an update would depend on the worst pile-up of the run, and so would
  the count.
- All sprites change cell at the same time, so most updates are worst
  cases: every sprite lies over 3x3 cells in 7 updates of 8 at 50 fps and in
  3 of 4 at 25 fps.
- An update misses its frame when the frame interrupt that should end it
  arrives before the update is over.  The demo counts frames in its own IM 2
  routine, counts the late updates and turns the border red on each.
- The whole movement repeats exactly (every 480 updates at 50 fps with up
  to five sprites, sooner with more).  `make zx-demos-max` runs a build of
  the demo that tries 1, 2, 3... sprites, each for one whole repeat, until
  an update is late; the last count with none is the result.  It then runs
  each of the four demos for 3000 updates and fails if one is late, or if a
  demo is not built with the count just measured (`DEMO_N_*` in the
  Makefile).

The same source also builds on SP1 (`-DDEMO_SP1`), with the same graphics
(JSP takes SP1's sprite format), the same movement and the same measurement;
`make zx-demos-max-sp1` runs the search on those builds.  The SP1 sprites are
3x3-cell sprites of the matching types (MASK2LB/MASK2/MASK2RB and
LOAD1LB/LOAD1/LOAD1RB).

Sprites each demo holds:

| Demo            | SP1 | JSP, baseline library | JSP, after stages 1-4 | JSP, optimized library |
|-----------------|----:|----------------------:|----------------------:|-----------------------:|
| MASK2 at 50 fps |   2 |                     1 |                     3 |                      3 |
| MASK2 at 25 fps |   5 |                     2 |                     6 |                      7 |
| LOAD1 at 50 fps |   3 |                     1 |                     4 |                      4 |
| LOAD1 at 25 fps |   6 |                     3 |                     9 |                      9 |

The optimized library is stages 1-6 merged (`make zx-demos-max` on the
merged tree, 2026-12-14).  Stage 5 left the counts as they were (the demos
never overlap sprites, and stage 5 only changes cells under two or more).
Stage 6 raised MASK2 at 25 fps to 7.  On its way it also held 10 LOAD1
sprites at 25 fps (head `2fe785a`), but the fix of the review's worst case
(see stage 6 below) gave back part of that gain, and 10 sprites then ran 12
updates late in the search: LOAD1 at 25 fps is 9 again, the price of
removing a 2x slowdown on staircase layouts.

Longest update of the optimized library at its counts (T-states, demo run
of 3000 updates; the limit is 69,888 at 50 fps and 139,776 at 25 fps):
MASK2 3 sprites 61,223 and 7 sprites 136,324; LOAD1 4 sprites 59,995 and
9 sprites 126,789.  One more sprite does not fit: MASK2 4 at 50 fps
80,716, MASK2 8 at 25 fps 155,238, LOAD1 5 at 50 fps 74,980, LOAD1 10 at
25 fps 140,344.

Longest update in T-states by number of sprites.  An update has 69,888
T-states at 50 fps and 139,776 at 25 fps, less the roughly 300 that the
demo's own frame synchronisation takes outside the measured part.  JSP is
the baseline library (figures of the 25 fps searches):

| Sprites | JSP MASK2 | JSP LOAD1 | SP1 MASK2 | SP1 LOAD1 |
|--------:|----------:|----------:|----------:|----------:|
| 1       |    55,964 |    51,245 |    27,219 |    22,569 |
| 2       |    98,526 |    89,177 |    54,098 |    44,842 |
| 3       |   144,785 |   130,681 |    80,866 |    66,990 |
| 4       |           |   171,857 |   107,756 |    89,122 |
| 5       |           |           |   134,548 |   111,372 |
| 6       |           |           |   161,448 |   133,602 |
| 7       |           |           |           |   155,832 |

In the baseline JSP about 13,000 T-states of the first sprite's update are
the fixed cost of a redraw (the walk over a clean dirty-cell table); each
further sprite adds about 44,000 (MASK2) or 40,000 (LOAD1), of which about
4,200 are the move itself (the demo's loop and `jsp_move_sprite`).  SP1 has
almost no fixed cost and adds about 26,900 (MASK2) or 22,200 (LOAD1) per
sprite.

## RESULTS LOG

To be filled in as each stage lands: date, commit, T-states per iteration
(mixed and all-MASK2), benchmark frames, bytes, and for each technique
whether it was kept.

| Date       | Stage                                                                 | B mixed, T | B MASK2, T | vs SP1 (mixed) | A - A0, frames | Image size |
|------------|-----------------------------------------------------------------------|-----------:|-----------:|---------------:|---------------:|-----------:|
| 2026-12-13 | baseline, as first measured (benchmark stack in contended memory)     |    203,937 |    215,970 |            54% |           1375 |    9,167 B |
| 2026-12-13 | baseline, benchmark stack at `0xE600` (`e1b368e`)                     |    201,019 |    213,018 |            54% |           1364 |    9,170 B |
| 2026-12-13 | stage 4 merged: deferred operations, T12 + T13 + T13b (`d1370cf`)     |    189,775 |    201,771 |            58% |           1364 |    9,060 B |
| 2026-12-13 | stages 1-3 on their branch, without stage 4 (`opt-redraw`, `50fc6cb`) |     93,535 |    105,793 |           117% |            755 |   10,087 B |
| 2026-12-13 | stages 1-3 merged with stage 4 (`2048549`)                            |     82,293 |     94,550 |           133% |            755 |    9,977 B |
| 2026-12-14 | stage 5 on its branch, before the deletion (`opt-stage5`, `b014cb0`)  |     81,567 |     94,644 |           134% |            755 |   10,404 B |
| 2026-12-14 | stage 5 merged, nine unused kernel files deleted (`f718ce1`)          |     81,567 |     94,643 |           134% |            755 |    9,571 B |
| 2026-12-14 | stage 6 on its branch, without stage 5 (`opt-stage6`, `5bb1e48`)      |     79,455 |     91,758 |           138% |            748 |   10,363 B |
| 2026-12-14 | stages 5 and 6 merged: the final ZX library (`aa2f408`)               |     78,730 |     91,847 |           139% |            748 |    9,957 B |

### ZX final: stages 1-6 merged

Measured on the merged tree (`aa2f408` library) on 2026-12-14, with the
same benchmarks and profile as the rows above.  SP1's figures are the
baseline ones (SP1 did not change).

| Benchmark                            | Baseline |   Final |     SP1 | Final vs baseline | Final vs SP1 |
|--------------------------------------|---------:|--------:|--------:|------------------:|-------------:|
| A - A0, frames (200 full redraws)    |     1364 |     748 |    1314 |      1.82x faster |         176% |
| B mixed, frames (1000 sprite frames) |     2917 |    1142 |    1587 |      2.55x faster |         139% |
| B all-MASK2, frames                  |     3092 |    1332 |    1741 |      2.32x faster |         131% |
| B mixed, T-states per iteration      |  201,019 |  78,730 | 109,317 |      2.55x faster |         139% |
| B all-MASK2, T-states per iteration  |  213,018 |  91,847 | 119,929 |      2.32x faster |         131% |
| B mixed, worst iteration             |  233,537 |  92,965 | 138,401 |      2.51x faster |         149% |
| B all-MASK2, worst iteration         |          | 109,375 |         |                   |              |

"vs SP1" is SP1's time over JSP's: above 100%, JSP is faster.  Both the
floor (90% of SP1) and the stretch goal (faster than SP1) are met on every
benchmark, by 31% to 76%.

Memory, the same measure as [Memory at baseline](#memory-at-baseline):

|                                             | JSP baseline | JSP final |      SP1 |
|---------------------------------------------|-------------:|----------:|---------:|
| Benchmark program image (code + data + bss) |      9,170 B |   9,957 B |  7,530 B |
| Fixed tables                                |      6,080 B |   6,080 B | 11,795 B |
| Total                                       |     15,250 B |  16,037 B | 19,325 B |

The optimized library costs 787 bytes more than the baseline (the unrolled
direct kernels of stage 3, the unrolled kernels below the top sprite of
stage 5, the tunings of stage 6) and stays 3,288 bytes below SP1 on this
benchmark, SP1's heap included (corrected 2026-12-14, see
[Memory at baseline](#memory-at-baseline); `doc/SP1-COMPARISON.md` has the
detail).

With a registry of 255 sprites (600 random redraws under `z88dk-ticks`,
the harness of the stage reviews, measured on the merged tree), a redraw
of the final library is at most 1.142 times as long as with stages 1-4
(median 0.981): the worst is the same pile of every sprite in one row
(3,485,810 -> 3,979,389 T), the cost of stage 5's first pass over the
covering records (about 130 T per record, see stage 5; stage 5 alone
reached 1.201 there, stage 6 brings it down), accepted as documented;
every other redraw sampled is at most 1.093
times as long, all but two at most 1.052.  Against the original baseline
the worst 255-sprite redraw is 1.225 times as long (1.557 with stages
1-4; median 0.426).  With the default registry of 16 the differential
runs of the acceptance show the final library at 0.39 to 0.46 of the
baseline's T-states on the default, all-dirty and sparse mixes.

### Stage 6: small tunings (T17); the sprite-major pass (T16) rejected

All in `lib/zx/jsp_redraw.asm`, on branch `opt-stage6`, measured per
commit on top of stages 1-4 (`692942a`, without stage 5) by the
implementer and again by the reviewer (same figures).  T-states per
benchmark iteration, mean / worst; bytes are `test_redraw_bench.bin`.

| Technique | What changed | Mixed, T | All-MASK2, T | Bytes | Kept |
|-----------|--------------|---------:|-------------:|------:|------|
| (stages 1-4) |  | 82,293 / 96,165 | 94,550 / 111,688 | 9,977 |  |
| T17-D | A frame without frame entries (no active sprite) sets up its dirty rows for the background cell only: the walk jump is patched once per redraw | 82,198 / 96,017 | 94,456 / 111,524 | +62 | yes |
| T17-C | A row whose sprite records share no column stops the cell's scan at the first record that holds the cell (pair test when the row's list is built; own loop `rd_sprd_bits`) | 81,809 / 95,394 | 94,069 / 110,892 | +120 | yes |
| T17-P | A dirty row of a row pair (rows 2m, 2m+1) whose four address high bytes are already set skips setting them | 81,270 / 94,885 | 93,531 / 110,385 | +29 | yes |
| T17-R | A dirty row right below a listed one reuses its sprite list when no frame entry starts or ends between them: each record's `L0` base is stepped by `0x20` and each entry's row graphic pointer by 16 (MASK2) or 8 (LOAD1) | 79,431 / 93,100 | 91,732 / 108,376 | +104 | yes, reworked below |
| T17-R2 | The rows to the next change tracked as 256 - n (no `NEG` per entry) | 79,146 / 92,905 | 91,448 / 108,178 | -5 | replaced below |
| review: cap | The shared-column test of T17-C only for lists of 2 to 3 records (`RD_DJ_MAX = 3`); longer lists take the shared loop untested | 79,152 / 92,975 | 91,456 / 108,302 | +9 | yes |
| review: change map | T17-R decided by a 25-byte change map built once per redraw, when a row first could reuse a list: `rd_chg[r]` holds the current generation number if an entry starts at row r or ends at row r - 1, so the map is never cleared (a stale byte can only read as "changed", which rebuilds the list); the per-entry tracking in the list build is gone | 79,455 / 93,384 | 91,758 / 108,833 | +67 (10,363) | yes |

Stage 6 alone: mixed -2,838 T (-3.4%), worst -2,781; all-MASK2 -2,792
(-3.0%), worst -2,855; `zx-bench` B 1194 -> 1152 frames, A 783 -> 776;
386 bytes more.

The review found that T17-C, as first committed, was O(n²) per list
build: every pair of records was compared (about 99 T per pair), with no
cap.  On hand-built staircase layouts (16 one-column sprites staggered by
a row, one dirty cell per row), where an entry starts or ends on every row
so the list is rebuilt every time and T17-R cannot help, one redraw took
2.02 times as long as stages 1-4 (stair16, 146,132 -> 294,614 T), and
1.55 times on the touching variant.  The two review commits above fix it:
every such layout is now at most 1.043 times stages 1-4 (stair16 1.031,
stair16s 1.043, stair16o 1.038, scatter12 1.005; band16 0.689 and stair8
0.890 are faster), with identical screens.  The fix gives back about 300 T
of the benchmark gain (79,146 -> 79,455) and one LOAD1 sprite at 25 fps
(see [Showcase demos](#showcase-demos)): the price of removing the worst
case.

Tried and left out:

| Technique | Measured | Why not |
|-----------|----------|---------|
| T16, sprite-major pass for isolated sprites (four versions; v3 best, v4 final) | v3 80,465 / 97,428 mixed, 92,774 / 112,072 all-MASK2; v4 80,776 / 98,047 and 93,087 / 112,602; +596 bytes | Faster only on the benchmark mean.  The worst iteration gets worse; against stages 1-4 in the differential harness every other scene is slower (1.02 to 1.18 times: default 1.039, sixteen sprites 1.064, idle scenes 1.177), from a fixed set-up of about 900 T per sprite.  The prototype's 10,500 T gain left that set-up out and excluded cells near other sprites in a way that draws cells an interrupt routine marks dirty during the redraw wrong; the safe form needs a margin ring around each sprite.  The patch is kept outside the repository |
| T17, "foreground tiles in use" flag that skips the FTT split | upper bound -600 T (hack, wrong with foreground tiles) | A real flag breaks the public `jsp_ftt[]` contract (it is written directly) and needs changes in files the CPC build shares |
| T17, offset of the last column in the frame entry | not built | Needs an 18-byte frame entry; collides with stage 5's use of the entry |
| T17, per-row sprite bitmask | not built | Building the mask costs more per record than it saves |

Review: 125,460 old-against-new scenarios under `z88dk-ticks` with
new scenario kinds for this stage (sprites side by side at gaps of -1 to
3 cells, across the screen edges, over foreground tiles, clipped, 15 to
17 sprites; chains of 8 redraws alternating frames with and without
sprites over the same rows; tall staggered sprites with alternating dirty
rows for list reuse; an interrupt routine that marks cells dirty during
the redraw), plus the reviewer's runs with every patched operand and the
change map filled with garbage before each redraw: no mismatch.  87
planted bugs of the implementer, all reported, and 8 of the reviewer: 7
reported, the eighth (the generation stepping by 0x80) can only force
extra list rebuilds, never change the output.  Notes that apply to users of the library:

- With a registry of 255 sprites, stage 6 makes a redraw at most 1.052
  times as long as the code below it (median 0.982, 600 random redraws;
  the same figures on top of stages 1-4 and on top of stage 5): the worst
  case is a redraw with nothing dirty, about 211 T of fixed overhead
  (4,051 -> 4,262 T).  This slowdown was accepted.  For the merged
  library with 255 sprites see the end of
  [ZX final](#zx-final-stages-1-6-merged).

### Stage 5: multi-sprite cells and memory recovery (T11, T15)

Mostly in `lib/zx/jsp_covered.asm` (plus four handler entry points made
public in `lib/zx/jsp_draw_direct.asm`, F8 in `lib/zx/jsp_frame.asm`, and
the deletion's declarations in `include/jsp.h` and `lib/jsp_data.c`), on branch `opt-stage5`, measured
per commit on top of stages 1-4 (`15c8555`, the same library as
`692942a`) by the implementer and again by the reviewer (same figures).
T-states per benchmark iteration, mean / worst; bytes are
`test_redraw_bench.bin` with the old kernel files still linked (the
Makefile picks `lib/zx/*.asm` by wildcard) until the last row.

| Technique | What changed | Mixed, T | All-MASK2, T | Bytes | Kept |
|-----------|--------------|---------:|-------------:|------:|------|
| (stages 1-4) |  | 82,293 / 96,165 | 94,550 / 111,688 | 9,977 |  |
| T15 | Cells with two or more sprites composited by four looped kernels (MASK2 and LOAD1, rotated or not); a border column is drawn as a middle one next to a dummy column; the eight old scratch kernels are no longer called | 83,569 / 109,836 | 95,946 / 127,014 | 9,938 | yes, kernels reworked below |
| T11 | A first pass over the cell's covering records writes the attribute (folded over all of them in z-order) and finds the top one.  A LOAD1 sprite on top hides everything below: it is drawn alone, straight to the screen, by the direct handlers.  A MASK2 sprite on top is drawn by the direct handlers too, reading the 8-byte scratch (the sprites below it) as its background | 81,739 / 99,376 | 95,336 / 119,229 | 10,027 | yes |
| (reorder) | Multi-sprite path reordered, relative jumps where in range | 81,739 / 99,368 | 95,332 / 119,209 | 10,021 | yes |
| F8 | Dead `exx` at the end of `jsp_redraw_begin` removed | 81,734 / 99,357 | 95,327 / 119,142 | 10,020 | yes |
| unrolled MASK2 | The MASK2 middle and border kernels for the sprites below the top one unrolled (as fast as the old ones: 144 T per byte middle, 90 border); no MASK2 dummy column | 81,604 / 97,250 | 94,787 / 112,770 | 10,332 | yes |
| unrolled MASK2 x-aligned | The x-aligned MASK2 kernel unrolled | 81,604 / 97,211 | 94,780 / 112,756 | 10,377 | yes |
| no seed | The scratch is not seeded with the BTT tile: the bottom sprite reads the tile, the ones above it read the scratch | 81,576 / 96,801 | 94,677 / 112,298 | 10,391 | yes |
| top test | The "is this the top record" test moves to the scan, which gets a loop of its own | 81,567 / 96,643 | 94,644 / 112,187 | 10,404 | yes |
| deletion (`f718ce1`) | The nine files stage 5 leaves unused deleted: `lib/zx/jsp_draw_{mask2,load1}{,lb,nr,rb}.asm` and `lib/zx/jsp_screen.asm` (with the z88dk address routines it pulled in); their declarations made CPC-only | 81,567 / 96,643 | 94,643 / 112,187 | 9,571 | yes |

Stage 5 alone: mixed -726 T, all-MASK2 +94 T; 406 bytes fewer than
stages 1-4 (9,977 -> 9,571), 401 more than the original baseline.  The
deletion alone is worth 833 bytes (10,404 -> 9,571); the four follow-up
commits took back 384 of them (the unrolled kernels 357).

Accepted regression: cells where a MASK2 sprite lies over another MASK2
sprite now pay a first pass over the covering records (about 130 T per
record) and a second scan of the row list, which the old path did not.
On all-MASK2 the mean is 94 T and the worst iteration 499 T slower than
stages 1-4; on mixed the worst iteration is 478 T slower, while the mixed
mean is 726 T faster (most of its multi-sprite cells have a LOAD1 on top,
which now skips compositing altogether).  The showcase demos never overlap
sprites, so their counts do not move.

Tried and left out:

| Technique | Measured | Why not |
|-----------|----------|---------|
| Top sprite drawn through the looped middle kernels with dummy borders, instead of the direct handlers | 82,068 / 101,420 mixed, 95,622 / 122,841 all-MASK2 | 18 bytes smaller, but the handlers save 329 T (mixed) and 286 T (all-MASK2) |
| No "LOAD1 on top hides the rest" shortcut | 83,060 / 103,307 mixed | The shortcut saves 1,326 T for 2 bytes: kept |
| Keep the first covering record's position instead of scanning again | on the final code: mixed +28 / +27 T, all-MASK2 -20 / -40 T, +25 bytes | Slower on mixed |
| Take "second record - 4" as the first record's position | oracle mismatches | Wrong: the covering records need not be adjacent in the list |
| Looped MASK2 kernel unrolled by 2 | 81,744 / 99,000 mixed, 95,238 / 118,146 all-MASK2 | Superseded by the full unroll |
| x-aligned MASK2 top drawn through the handler | estimate: -18 bytes, +42 T mixed, +107 T all-MASK2 | Slower |
| Start compositing at a LOAD1 sprite in the middle of a pile (not only on top) | not built | Never happens in either benchmark workload |

The dummy columns reproduce the old border masks exactly because the ZX
rotation tables satisfy CARRY(p, 0xFF) = ~IN(p, 0xFF) and IN(p, 0) =
CARRY(p, 0) = 0; only the LOAD1 one is left.  Not to be ported to a CPC
mode without checking that property.

Review: 108,080 old-against-new scenarios under `z88dk-ticks`, with a
new scenario kind for this stage (2 to 8 sprites piled 0 to 8 pixels
apart, both types in any order, x-aligned, wide and clipped), interrupts,
both table layouts and registry sizes 1, 16 and 20, every branch of the
multi-sprite path reached; 68 planted bugs of the implementer and 22 of
the reviewer, all reported.  The deepest stack use of `jsp_redraw` is down
to 10 bytes below its caller (was 14; 12 at the original baseline), in the
multi-sprite path.

The stage 5 review could not run a registry of 255 sprites (its harness
holds about 23); measured afterwards on its code (`b014cb0`): with 255
sprites stage 5 makes a redraw up to 1.201 times as long as stages 1-4
(median 1.000, 600 random redraws).  Eight of the nine redraws above
1.03 put every registered sprite in the same screen row (cells covered by
many sprites), which fits the per-record cost of the first pass of the
multi-sprite path (about 130 T per record).

### Stage 4: deferred operations (T12, T13, T13b)

All in `lib/zx/jsp_sprite_defer.asm`.  Measured per commit by the
implementer and again, independently, by the reviewer (same figures); the
merged branch gives the same totals.  T-states are per benchmark iteration,
mixed workload.

| Technique | What changed | Iteration, T | Gain, T | Bytes | Kept |
|-----------|--------------|-------------:|--------:|------:|------|
| (baseline) |  | 201,019 |  | 9,170 |  |
| T12 | A rectangle is marked dirty by row masks: first-byte mask, last-byte mask and `0xFF` between, built once from a 9-entry table and ORed into each row, instead of rotating and ORing one bit per cell | 193,454 | 7,565 | 9,199 | yes |
| T13 (1/2) | Move/draw test the "registered" flag inline and call the C registry function only when it is clear | 193,098 | 356 | 9,205 | yes |
| T13 (2/2) | The deferred operations work in registers: no memory temporaries, no IX or IY | 190,649 | 2,449 | 9,034 | yes |
| T13b | A move that keeps the sprite's cell footprint marks it once instead of twice (old and new are the same cells) | 189,775 | 874 | 9,060 | yes |

A sprite move went from about 3,530 to 1,272 T-states; the module from
17,260 to 6,361 T-states per iteration, and from 458 + 16 bytes to 364
bytes with no variables.

Tried and left out as not worth their bytes: a second mark entry without
the NULL test (125 T per iteration for 21 bytes), a combined flags test on
the hot path (105 to 185 T for 12 to 21 bytes), out-of-line clamps (82 T
for 4 bytes).

Review: no defect in the library over about 28 million old-against-new
calls (random sequences, exhaustive sweeps per axis, interrupts at
arbitrary instructions, both table layouts) and 58 planted bugs, all
reported.  Notes that apply to users of the library:

- Draw/move of a sprite that is not yet registered (its first draw or
  move, or any draw/move while the registry is full) uses 6 bytes of stack
  below the caller's; every other path uses none.
- The module has no variables, but it is not safe to call from an
  interrupt routine: marking is read-modify-write on the dirty table, as
  before.
- The dirty table must lie inside one 256-byte page (true of both shipped
  layouts).

Showcase demos after this stage: MASK2 at 25 fps holds 3 sprites (was 2);
the other three are unchanged (1, 1, 3).

### Stages 1-3: the redraw (T1-T10, T14)

Done on branch `opt-redraw` in three stages, each technique committed and
measured on top of the previous one (so the order below is the commit
order, not the numbering).  Files: `lib/zx/jsp_redraw.asm`,
`lib/zx/jsp_frame.asm`, `lib/zx/jsp_covered.asm`, the new
`lib/zx/jsp_draw_direct.asm`, `lib/jsp_composite.c`, `lib/jsp_data.c`
(compile-time layout checks), the internal part of `include/jsp.h`.
T-states per benchmark iteration, mixed workload, without stage 4.

| Technique | What changed | Iteration, T | Gain, T | Bytes | Kept |
|-----------|--------------|-------------:|--------:|------:|------|
| (baseline) |  | 201,019 |  | 9,170 |  |
| T1 | The dirty-table walk tests the 4 bytes of a row at once; a clean row costs 61 T (was 113 per clean byte). No row counter: the walk ends when the pointer wraps past the last byte of its page | 197,778 | 3,241 | 9,193 | yes |
| T3 | Each dirty byte is cleared when it is read; the 96-byte `LDIR` at the end of the redraw is gone | 195,913 | 1,865 | 9,182 | yes |
| T4 | Background cell drawn inline (273 T): tile and attribute straight to the screen, the four row-dependent address high bytes patched once per dirty row | 194,294 | 1,619 | 9,165 | yes |
| T2 | Walk state in registers; the loop over a dirty byte ends at its last set bit instead of running 8 times | 184,551 | 9,743 | 9,147 | yes |
| T5 | Each dirty byte is split with its FTT byte: foreground cells take the background path, and a frame without sprites never reads the FTT | 180,172 | 4,379 | 9,191 | yes |
| T9 | The compositor calls the drawing kernels at their register entry points instead of pushing `__smallc` arguments | 176,060 | 4,112 | 9,185 | yes |
| T7 | `jsp_redraw_begin` folds the clip rectangle and the screen edges into each sprite's visible rectangle; no per-cell clip test | 175,586 | 474 | 9,206 | yes |
| T6 | A list of the sprites on each dirty row; a dirty cell looks only at its row's list, and a row without sprites runs the background loop | 132,759 | 42,827 | 9,162 | yes |
| T8 | The 16-byte frame entry laid out in the order the code reads it, read sequentially through HL (no IX); colour pre-merged | 116,356 | 16,403 | 9,173 | yes |
| T14 | `jsp_redraw_begin` in one pass in registers, no memory temporaries, short path when there is no clip rectangle | 112,988 | 3,368 | 9,061 | yes |
| T10 (prep) | Cell part of the frame entry reordered for the direct kernels; costs time alone, kept because T10 needs it | 113,472 | -484 | 9,069 | yes |
| T10 | A cell covered by exactly one sprite is drawn straight to the screen by one of six new kernels (MASK2/LOAD1, rotated or not, borders); cells with two or more sprites still go through the 8-byte scratch | 96,642 | 16,830 | 9,996 | yes |
| T10 (one record) | A row with one sprite gets its own loop: no end-marker scan, no search for a second sprite | 94,806 | 1,836 | 10,056 | yes |
| T10 (patched rows) | The direct cell's row constants are patched once per dirty row, as in the background cell | 93,892 | 914 | 10,060 | yes |
| T10 (inline tail) | The cell tail repeated at the end of each kernel instead of a jump to a shared copy | 93,535 | 357 | 10,087 | yes |

The full-screen redraw (A - A0) went from 1364 to 755 frames: 1.81 times
faster.  The biggest single gain is T6 (the per-row sprite list), then T10
and T8.

Merged with stage 4 the benchmark gives 82,293 T per iteration mixed
(worst 96,165) and 94,550 all-MASK2 (worst 111,688): 133% and 127% of
SP1's speed (109,317 and 119,929).  That is what the two branches' gains
add up to (about 82,300): the two stages do not overlap.  The image is
9,977 bytes, 807 more than the baseline: the direct kernels cost about 930
bytes, which stage 5 is meant to recover.

Review: two independent reviews (rendering equivalence; contracts, memory
and comments), one fix round and an independent final verification.  No
input was found on which the new redraw draws anything different from the
baseline: about 600,000 old-against-new redraws under `z88dk-ticks` from
random memory images and random entry registers, both table layouts,
registry sizes 1 to 255, with periodic interrupts, plus 48 planted bugs all
caught.  The fixes added compile-time checks of the frame entry's field
offsets and corrected comments; no code byte changed.  Notes that apply to
users of the library:

- `jsp_redraw` now changes IY on every call with at least one registered
  sprite (it already had to be treated as changed by any JSP call).  A
  program that leaves the ROM's IM 1 interrupt routine enabled during JSP
  calls, which was never supported, now gets sprite structs and tile data
  corrupted, not just system variables.
- The dirty table is cleared byte by byte as the redraw reads it, not at
  the end: a cell an interrupt routine marks dirty during a redraw is now
  drawn in the next frame instead of being lost.
- The deepest stack use of `jsp_redraw` is 14 bytes below its caller (was
  12).
- A sprite must have at least one row and one column (always assumed, now
  relied on).
- The new code uses the undocumented `IXH`/`IXL`/`IYH`/`IYL` instructions,
  which every Spectrum and emulator supports.
- With a registry of 255 sprites, many of them sharing rows, a redraw can be
  slower than the baseline (up to 1.38 times in the reviewer's sample): the
  per-row lists grow with the number of sprites on a row.  With registries
  of 16 or 20 no redraw was slower.
- With `JSPDATA_SLOT2` (tables at `0xA840`) the program must end below the
  tables: at the default origin `test_dtt` no longer fits, and `test_stress`
  never did; with `-zorg=24576` 15 of the 16 tests pass.

About 193 bytes linked into every ZX binary are no longer reached
(`jsp_screen.asm`, the right-border kernels, the `__smallc` entries of the
kernels and a few dead tests); they go in stage 5.

Showcase demos after stages 1-4: MASK2 holds 3 sprites at 50 fps and 6 at
25 fps; LOAD1 holds 4 and 9.  SP1 holds 2, 5, 3 and 6.
