# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

JSP (Jorge's Sprite Library) is an experimental sprite and background tile management library for the ZX Spectrum and the Amstrad CPC, from one API (`include/jsp.h`), built with the Z88DK toolchain (C + Z80 Assembly). It implements the same algorithms as SP1 but with ~6 KB less memory overhead. See `doc/SP1-COMPARISON.md` and `doc/ENGINE.md` for design rationale.

## Build Commands

The Makefile is self-documenting: `make` with no target prints the list of
available targets and what each does.

The top-level Makefile keeps a small curated target set (ZX targets are
`zx-*`-prefixed; the whole CPC mode matrix is collapsed into `cpc-run-test` /
`cpc-tests`). All artifacts go to `build/`.

```bash
make build   # alias of build-zx: clean rebuild → produces build/main.tap
make zx-run  # Build and launch build/main.tap in FUSE emulator
make clean   # Remove build/ + per-source intermediates
```

Requires: Z88DK with `zcc` in PATH, and FUSE emulator for `make zx-run`.

Asset generation (regenerate sprite ASM from PNG):
```bash
make tests/test_sprite_mask2.asm
make tests/test_sprite_load1.asm
```

Showcase demos (ZX): four builds of `demos/zx/demo_sprites.c` — MASK2 or LOAD1
sprites at 50 or 25 fps, each with the most 16x16 sprites that never miss a
frame (`DEMO_N_*` in the Makefile; see `doc/SPEED-OPTIMIZATION.md`).
```bash
make zx-demos                    # build/demo_{mask2,load1}_{50,25}.tap
make zx-run-demo DEMO=load1_25   # build one demo and launch it in FUSE
make zx-demos-max                # measure the counts headless; fails if a demo's count is not the measured one or a demo misses frames
make zx-demos-max-sp1            # the same measurement on SP1 (comparison only)
```
After a change in library speed, run `make zx-demos-max` and update `DEMO_N_*`.

## Running Tests

Tests are integration tests run on the emulator. Both platforms have an
automated screenshot-regression suite (`make zx-tests` / `make cpc-tests`): each
test is run headless, captured at a deterministic frame and compared to a
committed reference in `tests/refs/` with `magick compare -metric AE` (0 = pass).
Test programs are split by platform, mirroring `lib/`: shared generated sprite
assets live in `tests/` (like `lib/*.asm`), ZX test programs in `tests/zx/`, CPC
test programs in `tests/cpc/`.

All build artifacts (taps, dsks, named binaries, screenshots) are emitted into
the `build/` directory; `make clean` is just `rm -rf build/`.

```bash
make zx-tests                     # Build + run every ZX test headless in JNEXT, diff vs tests/refs/zx
make build/test_NAME.tap          # Build a single ZX test
make zx-run-test TEST=test_NAME   # Build and launch a single ZX test in FUSE
make zx-stress                    # Stress scenario: hash the display after every redraw, diff vs tests/refs/zx/test_stress.trail
make zx-rect-equiv                # jsp_clear_rect / jsp_tile_put / jsp_draw_background_tile vs the former per-cell C (tables + screen)
make zx-bench-enter               # exact T-states of a full-screen enter (clear_rect, tile_put per cell, redraw)
```

Available ZX tests: `test_dtt`, `test_btt_contents`, `test_btt_redraw`, `test_sprite_draw`, `test_sprite_move`, `test_pool_and_colour`, `test_tiles_and_print`, `test_foreground_tiles`, `test_redraw_bench`, `test_clear_rect_tiles`, `test_artifact`, `test_registry_limit`, `test_aligned_attr`, `test_sprite_clip`, `test_attr_bounds`, `test_stress`.

`test_stress` is the rendering anchor: a PRNG-driven scenario that hashes the
display file after every `jsp_redraw()`. `make zx-tests` only checks its last
frame; `make zx-stress` checks every step against the committed trail and names
the first step that differs (`STRESS_UPDATE=1` rewrites the trail — only when a
rendering change is intended).

CPC tests (`zcc +cpc`, headless cap32 screenshot via the `caprice-testing` skill)
are driven by one parametrized target, `cpc-run-test TEST=<name> [MODE=<token>]`,
plus `cpc-tests` which builds every config and runs the regressions:

```bash
make cpc-tests                       # build every sprite config + host unit tests + artifact, clip and scrtile regressions
make cpc-run-test TEST=bg            # Mode 2 background-tile test (build + screenshot)
make cpc-run-test TEST=sprite        # Mode 2 sprite test (MODE defaults to 2)
make cpc-run-test TEST=sprite MODE=1_fast   # a specific sprite mode
make cpc-run-test TEST=demo          # Mode 2 sprite demo (bounces continuously);
                                     #   watch: cap32 -a 'run"CPCSPRD.' build/CPCSPRD.dsk
```

`TEST` ∈ `sprite artifact clip scrtile shift bg foreground btt-redraw demo`; for
`sprite`/`artifact`/`clip`/`scrtile`/`shift`, `MODE` selects the variant (sprite: `2 1 1_mono 1_mono_pens 0
2_fast 0_fast 1_fast 1_imask 0_imask`; the others: a subset). `JSP_CELL_MODEL=byte`
selects the byte-cell model (default `pixel`). `SHOT=0` skips the screenshot
(build only). Further CPC targets (all listed by `make help`):
- screenshot regressions: `cpc-artifact-check` (AE per mode), `cpc-clip-check`
  (frame clip, both cell models), `cpc-scrtile-check` (`jsp_draw_screen_tile`),
  `cpc-screenbase-check` (those three with the screen at `0x4000`:
  `CPC_SCREEN_BASE=` / `CPC_DATA_TOP=`, doc/CPC-USAGE.md §8);
- headless under `z88dk-ticks`: `cpc-stress` (PRNG scenario, per-step screen
  hashes vs `tests/refs/cpc/stress/*.trail`, every configuration),
  `cpc-stress-layouts` (the same at other link layouts), `cpc-rect-equiv`
  (`jsp_clear_rect` / `jsp_tile_put` vs the former per-cell C), `cpc-bench-enter`
  (T-states of a full-screen enter), `cpc-oracle` (redraw
  and deferred ops vs an older `lib/cpc`), `cpc-oracle-mutants` (the oracle
  catches every planted bug), `cpc-pens-check` (MONO sprites in pens 1 to 3
  vs a model of the pixels; `PENS_OPTS=--mutants`: planted bugs), `cpc-bench-profile` (T-state profile of the
  benchmark), `cpc-bench-all` (the benchmark in every configuration);
- `cpc-perf-matrix` (wall-clock redraw timing in cap32), `cpc-cell-model-archive`
  (rebuild the byte/pixel `.dsk` archive).

## Code Structure

- `lib/` — Library source files (C and Z80 ASM): `lib/*` is shared by both platforms; `lib/zx/` and `lib/cpc/` hold the per-platform layer (redraw, per-frame precompute, deferred sprite ops, kernels): the `zx-*` targets build `lib/zx/`, the `cpc-*` targets build `lib/cpc/` with `-DJSP_TARGET_CPC`
- `include/jsp.h` — Public API (single header)
- `main.c` — Test harness
- `demos/zx/` — ZX showcase demo (most sprites at a locked frame rate)
- `doc/ENGINE.md` — Core algorithm reference (read this before modifying rendering)
- `assets/` — PNG source images for sprites/tiles

## Architecture

JSP uses a **deferred recompositing** model (see `doc/legacy/RECOMPOSITE-REDESIGN.md`):
drawing/moving a sprite only updates its descriptor and marks cells dirty;
`jsp_redraw()` recomputes the screen from the background tables plus *live*
sprite state. Nothing is baked, so overlapping/moving/animated sprites
render correctly (SP1-equivalent semantics).

The engine manages four memory tables (sizes for the ZX's 32x24 cells; the
CPC sizes them to its own grid, and has no attribute RAM, so no BAT):

| Table                            | Size   | Purpose                                                                                                       |
|----------------------------------|--------|---------------------------------------------------------------------------------------------------------------|
| BTT (Background Tiles Table)     | 1536 B | 768 pointers to background tile data (one per cell); for a foreground cell, holds the foreground tile graphic |
| DTT (Dirty Tiles Table)          | 96 B   | Bit per cell: 1 = needs redraw this frame                                                                     |
| FTT (Foreground Tiles Table)     | 96 B   | Bit per cell: 1 = foreground tile; painted from BTT, never composited over by sprites                         |
| BAT (Background Attribute Table) | 768 B  | One attribute byte per cell; painted for every dirty cell by `jsp_redraw`                                     |

Sprites have no per-sprite drawing buffers — they composite straight to the
screen during `jsp_redraw`.

**Draw cycle** (per frame):
1. Deferred ops: `jsp_draw_sprite`/`jsp_move_sprite`/`jsp_sprite_park` update
   the sprite descriptor and mark old/new footprint cells dirty. Sprites
   self-register in a bounded registry on first draw/move.
2. `jsp_redraw()` — single-pass, flicker-free. `jsp_redraw_begin()` first
   precomputes each active sprite's visible rectangle (footprint cut to the
   screen and to its clip rectangle) + compositing constants into one frame
   entry (ZX: `jsp_zx_frames[]`, CPC: `jsp_frame_sprites[]`). The asm walk
   then goes over the DTT a row at a time, clearing each dirty DTT byte as it
   reads it; for a dirty row with sprites it first builds the row's sprite
   list, in z-order (the row below reuses it when no sprite starts or ends
   between them). A foreground or uncovered dirty cell is blitted straight
   from its BTT tile (plus its BAT attribute on the ZX; the common case — no
   scratch). A cell covered by one sprite is drawn straight to the screen
   (`lib/<platform>/jsp_draw_direct.asm`; CPC MONO: `lib/cpc/jsp_draw_mono.asm`);
   in a cell covered by several (`lib/<platform>/jsp_covered.asm`) a LOAD1 top
   sprite is drawn alone (CPC pixel-cell model: if it fills the cell), and
   any other top sprite is drawn to the screen over a scratch (8 bytes per byte column of the cell) where the sprites
   below it were composited over the BTT tile. Each screen byte is written
   exactly once — no intermediate background-only state.

**Foreground tiles**: `jsp_draw_foreground_tile()` stores the tile in BTT,
sets the FTT bit and marks the cell dirty. `jsp_redraw` blits foreground
cells from BTT and never composites sprites onto them, so sprites pass
behind. Use `jsp_draw_background_tile()` to demote a foreground tile back
to background.

**Memory layout (48K)** — the five JSP tables form one contiguous block
at the top of RAM, with the program area and free RAM contiguous below it:
```
F200-FFFF  Rotation tables (3.5 kB, 256-aligned)
EC00-F1FF  BTT (1.5 kB)
EBA0-EBFF  DTT (96 bytes)
EB40-EB9F  FTT (96 bytes)
E840-EB3F  BAT (768 bytes)
5D00-E83F  Program code/data + free
```
On the CPC the block ends at `BFFF`, below the `C000` screen, packed per mode
and cell model (`JSP_CPC_*_ADDR` in `include/jsp_config.h`), from the top down:
rotation tables (`jsp_imask_tbl` after them in the IMASK modes), DTT, FTT one
page below the DTT, BTT; no BAT. Mode 2: rotation tables `B200`, DTT `B106`,
FTT `B006`, BTT `A066`. The Makefile forces `REGISTER_SP` to the block start
(`JSP_CPC_DATA_START`, evaluated per build) and keeps interrupts disabled from
the startup on (`CRT_ENABLE_EIDI=1`: the stack is in the firmware's RAM). See the CPC section of `doc/ENGINE.md`.

**Key implementation files**:
- `lib/zx/jsp_redraw.asm` — Single-pass flicker-free redraw: the row-by-row DTT walk, the per-row sprite lists, the inline background-cell blit (assembly)
- `lib/zx/jsp_frame.asm` — `jsp_redraw_begin()` (per-frame per-sprite precompute) (assembly)
- `lib/zx/jsp_covered.asm` — cells covered by several sprites: the sprites below the top one are composited into a scratch, then the top sprite is drawn straight to the screen (assembly)
- `lib/zx/jsp_draw_direct.asm` — direct-to-screen MASK2/LOAD1 kernels (rotated, border, x-aligned); a cell with one sprite is drawn by these alone
- `lib/zx/jsp_sprite_defer.asm` — Deferred draw/move/park and DTT rectangle marking (assembly)
- `lib/jsp_sprite_c.c` — Sprite registry, type and frame wrappers of the deferred ops, clip rectangle
- `lib/jsp_tile.c` — Background/foreground tile placement (deferred)
- `lib/jsp_bgtile.asm` — `jsp_draw_background_tile` / `jsp_tile_put` (a cell's BTT entry, FTT and DTT bits in one pass) and `jsp_clear_rect` (a rect by row runs and byte masks) (assembly)
- `lib/jsp_color.c` — `jsp_apply_sprite_color()`: writes sprite attributes, skipping FTT-protected cells
- `lib/jsp_pool.c` — Dynamic sprite allocation
- `lib/jsp_init.c` — Engine initialization
- `lib/cpc/jsp_redraw.asm` — CPC redraw: the DTT walk, the row lists (linked through the frame entries) and their reuse, the inline background cell
- `lib/cpc/jsp_frame.asm` — CPC `jsp_redraw_begin()`
- `lib/cpc/jsp_covered.asm` — CPC sprite loop of a dirty byte: single-sprite dispatch, and cells covered by several sprites (scratch + top sprite)
- `lib/cpc/jsp_draw_direct.asm` — CPC direct-to-screen kernels (`dc_single`, `dc_top` / `dc_single_bg`); not MONO
- `lib/cpc/jsp_draw_mono.asm` — `CPC_MODE1_MONO` direct kernels (1bpp expanded as they draw) and `mc_col` (scratch compositing)
- `lib/cpc/jsp_mono_pens.inc` — with `JSP_MONO_PENS`, the MONO kernels for sprites in pens 1 to 3, and with `JSP_MONO_SECOND_PEN` a second pen for all of them
- `lib/cpc/jsp_lone.asm` — with `JSP_LONE_SPRITES`, the MONO sprites that moved, each with those that touch it, drawn in one go
- `lib/cpc/jsp_sprite_defer.asm` — CPC deferred draw/move/park and DTT rectangle marking
- `lib/cpc/jsp_cpc_geom.inc` — per-mode CPC geometry constants (pixels per byte, cell width), shared by the CPC asm
- `lib/cpc/jsp_rowcolindex.asm` — CPC cell / DTT index helpers
- `lib/cpc/jsp_screen.asm` — CPC `jsp_draw_screen_tile` (cell blit)
- `lib/cpc/jsp_draw_mask2*.asm`, `lib/cpc/jsp_draw_load1*.asm` — CPC scratch kernels, for cells with two or more sprites: a rotated (middle) and an x-aligned (`nr`) kernel each; a border column is the middle kernel next to a dummy column; the rotated ones are not assembled in the FAST modes (the rotated MASK2 one not in the IMASK modes either), none in MONO
- `lib/cpc/jsp_draw_imask.asm` — CPC implicit-mask scratch kernels (middle / `nr`): graph-only sprites, pen 0 transparent, mask derived per byte from `jsp_imask_tbl` LUT; `screen = (bg & imask[graph]) | graph`. Built only in `CPC_MODE0_IMASK` / `CPC_MODE1_IMASK` builds (replace MASK2 there). See `doc/CPC-IMASK-DESIGN.md`.

The redraw is assembly throughout: the DTT walk, the per-frame precompute
and the covered-cell compositing; the pixel rotation/masking kernels derive
from the original SP1 assembler. New library code is written in C first and
selectively moved to assembly once correct.

## Development Requirements

- Refactor or make changes in a way that each change can be tested if possible
- Do small commits, ideally one per task
- Keep commit messages concise but informative
- Ask for feedback when verification of visual/emulator behavior is needed
- Work autonomously but avoid large untested modifications
- Do not add Co-authored-by in commit messages
- Beware when calling functions between C and ASM. SDCC may use IX register as a base pointer, and some ASM functions may use it and corrupt it. Take this interactions into account, errors with this are quite difficult to track.
- When you need to do independent tasks, launch a team of agents in parallel, up to a maximum of 3 agents. Each agent works in its own worktree, not on the regular branch, so parallel builds and edits don't collide; the main agent does the merges.
- Standing authorization: when an issue's work is finished and merged to main (or, for an issue of an epic, to the epic's branch), close the GitHub issue with a short note (the fixing commits), and remove its merged working branch and its clean worktree, without asking. Pushes still need their own authorization.
- After developing a task, launch an independent agent for review. Review agents should not wait to other tasks, thety should launch as soon as the task to be reviewed finishes.

## Development guidelines

- Spectrum memory maps tend to have a small stack (typically 100-150 bytes). Avoid allocating lots of variables, or big variables (e.g. arrays) on the stack. If a function needs to have several local variables, allocate them as global variables just beside the function, and initialize them manually inside the function if needed. Try to keep only counters and similar as local variables.
- If a function receives a single argument (8/16 bits) always declare it with `__z88dk_fastcall` qualifier, for speed.
- When converting a C function to assembly for efficiency, the C source shall be preserved as a comment block just above the converted ASM function, for reference.