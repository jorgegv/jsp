# JSP Sprite Library

JSP (Jorge's Sprite Library) is an experimental sprite and background-tile
library for the **ZX Spectrum** and the **Amstrad CPC**, built with the
[Z88DK toolchain](https://www.z88dk.org) (C + Z80 assembly). It is based on the
same algorithms as the [SP1 Sprite Library](https://github.com/z88dk/z88dk/wiki/LIBRARY-SP1-Software-Sprites-(sp1.h))
by Alvin Albrecht, but with much smaller fixed tables (6,080 bytes against SP1's
11,795 on the ZX) and, on the ZX, a faster redraw (about 1.4 times SP1's speed
on a benchmark of the same workload; see [doc/SP1-COMPARISON.md](doc/SP1-COMPARISON.md)).
Some of its internal routines are derived from SP1's (thanks Alvin!).

## How it works

JSP uses a **deferred recompositing** model: drawing or moving a sprite never
touches the screen — it only updates the sprite descriptor and marks the
affected cells "dirty". A single `jsp_redraw()` call per frame then recomputes
just the changed cells from the background tables plus the *live* sprite state.
Nothing is baked, so overlapping, independently moving and animated sprites all
render correctly — the same observable semantics as SP1.

The engine keeps a small set of fixed tables (background tile pointers, dirty
bits, foreground bits, and — on the ZX — a background attribute table) in one
contiguous block, with the program and free RAM below it. There are no
per-sprite drawing buffers: a sprite is a ~13-byte descriptor that composites
straight to the screen during the redraw. Sprites can be of any size in whole
8×8 cells, with 1-pixel horizontal positioning (via rotation tables, no
preshifting), masked (`MASK2`) or opaque (`LOAD1`) drawing, z-ordering, and
foreground tiles that sprites pass behind.

Further reading:
- [doc/ENGINE.md](doc/ENGINE.md) — core algorithm reference and memory maps
  (read this before modifying rendering).
- [doc/SP1-COMPARISON.md](doc/SP1-COMPARISON.md) — feature, speed and memory comparison with SP1.
- [doc/SPEED-OPTIMIZATION.md](doc/SPEED-OPTIMIZATION.md) — how the ZX speed is
  measured, and the measurements.
- [doc/legacy/RECOMPOSITE-REDESIGN.md](doc/legacy/RECOMPOSITE-REDESIGN.md) — full design rationale.

## One API, two platforms

The public API (`include/jsp.h`) is the same on the ZX Spectrum and on every
Amstrad CPC screen mode: a program written against it builds for either, and
only the screen layout, the colour model and the coordinate width differ,
because the hardware does. What changes from one platform to the other is the
build flags, the graphics (each in its screen's pixel format) and, on the CPC,
the screen mode and palette, which the program sets itself.

**Shared by both platforms**

- The public API and its semantics: deferred draw/move/park, one `jsp_redraw()`
  per frame, sprite pool and registry, z-order, per-cell clip rectangles,
  background and foreground tiles, the tile table, `jsp_clear_rect()`,
  `jsp_invalidate_rect()`.
- The engine sources in `lib/` (C and Z80 assembly): initialisation, tables,
  tiles, the sprite pool and registry, the C side of the deferred operations.
- The sprite types: `MASK2` (mask + graphic) and `LOAD1` (graphic only, opaque).
  `DEFINE_SPRITE()` takes the sprite size in pixels and works out the rest for
  the target, so one definition builds on every platform and mode.
- The cell grid: one background tile per 8×8-pixel cell (on the CPC, in the
  default cell model; see [Cell model](#cell-model-internal-perf-option)).

**Per platform**

- The platform layer, `lib/zx/` or `lib/cpc/`: the redraw loop, the per-frame
  sprite precompute, the compositing of sprite-covered cells and its drawing
  kernels, and the deferred operations' cell marking, all in assembly. A build
  compiles `lib/` plus the platform's directory.
- The geometry of each target and mode, in `include/jsp_config.h`.
- The sprite and tile byte formats, which follow each screen's pixel format
  (one generator, `tools/gfxgen.pl --platform zx|cpc`, makes both).

**Where they differ**

|                         | ZX Spectrum                                  | Amstrad CPC                                                      |
|-------------------------|----------------------------------------------|------------------------------------------------------------------|
| Build                   | `zcc +zx -compiler=sdcc`, no target macro → `.tap` | `zcc +cpc -compiler=sdcc -DJSP_TARGET_CPC` + one `CPC_MODE*` guard (each also passed to the assembler with `-Ca-D…`) → `.dsk` |
| Screen modes            | one                                          | nine configurations (see [Screen modes](#screen-modes))          |
| Cell grid               | 32×24                                        | 80×25 / 40×25 / 20×25 in Mode 2 / 1 / 0 (default cell model)      |
| Sprite X / Y            | 8-bit / 8-bit                                | 16-bit (Mode 2 is 640 px wide) / 8-bit                           |
| Horizontal positioning  | 1 px                                         | 1 px; byte-aligned in the `_FAST` modes                           |
| Sprite descriptor       | 13 bytes                                     | 14 bytes                                                         |
| Sprite types            | `MASK2`, `LOAD1`                             | `MASK2`, `LOAD1`; in the `_IMASK` modes `IMASK` (pen 0 transparent) takes `MASK2`'s place |
| Colour                  | attribute RAM: per-cell attributes (BAT), sprite colour that moves with the sprite | in the pixels, through the palette: colour arguments and the `jsp_*_color` API have no effect |
| Text                    | `jsp_print_string()` with the ROM font by default | `jsp_print_string()` works, but the default glyphs are blank: register a font with `jsp_tile_register()` |
| Data block placement    | `JSPDATA_SLOT3` (default) or `JSPDATA_SLOT2` | fixed, below the screen (see [CPC-specific differences](#cpc-specific-differences)) |
| Emulator / tests        | JNEXT headless: screenshot regression, stress trail | cap32 headless screenshots; stress trails and oracle under `z88dk-ticks` |

## Copyright

Copyright 2024-2026 ZXjogv <zx@jogv.es> (Jorge Gonzalez Villalonga), based on SP1
works by Alvin Albrecht.

## License

JSP is released under the MIT License: see [LICENSE](LICENSE).

## Source layout

- `include/jsp.h` — public API (single header), plus `jsp_config.h` / `jsp_target.h`.
- `lib/` — shared, platform-independent engine sources (C and Z80 ASM).
- `lib/zx/` — ZX Spectrum platform layer.
- `lib/cpc/` — Amstrad CPC platform layer.
- `tests/` — shared generated sprite assets; `tests/zx/` and `tests/cpc/` test programs.
- `demos/zx/` — ZX showcase demo (the most sprites at a locked frame rate).
- `tools/` — the vendored asset generator (PNG → ASM) and the scripts behind the
  test, benchmark and profiling targets.
- `main.c` — ZX test harness.

The Makefile is self-documenting: run `make` with no target to print the list of
available targets and what each does. All build artifacts go to `build/`;
`make clean` is just `rm -rf build/` (plus per-source intermediates).

---

# ZX Spectrum

The original target. Colour uses the Spectrum's **attribute RAM**: the engine
keeps a Background Attribute Table (BAT) with one attribute byte per cell, the
`jsp_*_color` API moves a sprite's colour with it, and a text/print API is
available. The cell grid is the standard 32×24; X and Y coordinates are 8-bit.

## Building and running

```bash
make build         # clean rebuild → produces build/main.tap
make zx-run        # build and launch build/main.tap in the FUSE emulator
make zx-run-jnext  # build and launch in the JNEXT emulator (GUI)
make clean         # remove build/
```

Ensure you have a recent Z88DK build with `zcc` on `PATH`, and the
[FUSE emulator](https://fuse-emulator.sourceforge.net/) installed for `make zx-run`.
Edit `main.c` to comment/uncomment the desired test, then `make build`. The
resulting `build/main.tap` runs on any ZX Spectrum emulator.

To use JSP in your own program, compile it together with `lib/*.c`,
`lib/*.asm` and `lib/zx/*.asm` (plus your sprite assets) in one
`zcc +zx -compiler=sdcc -Iinclude` run, with the Makefile's `CFLAGS` and
`LDFLAGS`: that is how most tests in `tests/zx/` are built (the
`build/%.tap` rule; `test_stress` links the same sources from per-source
objects, and `bench_sp1.c` is an SP1 program with no JSP in it). Your program and its stack must not overlap the JSP data
block (see [Memory layout](#memory-layout)).

## Tests

ZX test programs (in `tests/zx/`) are integration tests. `make zx-tests` is an
automated regression suite (the analogue of `cpc-tests`): it builds every test,
runs each headless in JNEXT, captures a screenshot at a deterministic frame and
compares it to the committed reference in `tests/refs/zx/` with `magick compare
-metric AE` (0 = pass; any pixel diff fails the run). It includes `test_artifact`,
which guards the bottom cell-row over-render bug.

```bash
make zx-tests                     # build + run every ZX test, diff vs tests/refs/zx
make build/test_NAME.tap          # build a single ZX test
make zx-run-test TEST=test_NAME   # build + launch a single ZX test in FUSE
make zx-stress                    # stress scenario: per-step display hashes vs the baseline trail
make zx-stress-layouts            # the same, once per link layout (library tables across page boundaries)
```

Available ZX tests: `test_dtt`, `test_btt_contents`, `test_btt_redraw`,
`test_sprite_draw`, `test_sprite_move`, `test_pool_and_colour`,
`test_tiles_and_print`, `test_foreground_tiles`, `test_redraw_bench`,
`test_clear_rect_tiles`, `test_registry_limit`, `test_artifact`,
`test_aligned_attr`, `test_sprite_clip`, `test_attr_bounds`, `test_stress`.

`test_stress` is a PRNG-driven scenario that hashes the display file after every
`jsp_redraw()`. `make zx-tests` checks its last frame like any other test;
`make zx-stress` compares the hash of every step with the committed
`tests/refs/zx/test_stress.trail` and reports the first step that differs.
`make zx-stress-layouts` repeats that run with the same objects linked at other
origins, so that every table of the library lies across a page boundary and the
frame interrupts fall elsewhere (about 50 runs).

Speed is measured headless in JNEXT with a redraw benchmark that runs the same
kind of workload on JSP and on SP1: `make zx-bench` / `zx-bench-mask2` (JSP),
`make zx-bench-sp1` / `zx-bench-sp1-mask2` (SP1), and `make zx-bench-profile` /
`zx-bench-sp1-profile` for the exact T-states per iteration and where they go.
`make zx-profile` gives a T-state heatmap of `build/main.tap`. On that
benchmark an iteration (move five 16×16 sprites, redraw) takes JSP 78,730
T-states and SP1 109,317: JSP runs at 139% of SP1's speed; see
[doc/SP1-COMPARISON.md](doc/SP1-COMPARISON.md) and
[doc/SPEED-OPTIMIZATION.md](doc/SPEED-OPTIMIZATION.md).

## Demos

Four showcase demos, all builds of `demos/zx/demo_sprites.c`, put on screen the
most 16x16 sprites that the library moves, all of them on every update, without
ever missing a frame: MASK2 or LOAD1 sprites, at 50 or 25 updates per second.
An update that misses its frame turns the border red.

```bash
make zx-demos                    # build/demo_{mask2,load1}_{50,25}.tap
make zx-run-demo DEMO=load1_25   # build one demo and launch it in FUSE
make zx-demos-max                # measure the sprite counts headless, check the four demos
make zx-demos-max-sp1            # the same measurement with SP1 in place of JSP
```

Sprites each demo holds: the JSP column is what the demos are built with
(`DEMO_N_*` in the Makefile, checked by `make zx-demos-max`); the SP1 column
is the result of `make zx-demos-max-sp1` recorded in
[doc/SPEED-OPTIMIZATION.md](doc/SPEED-OPTIMIZATION.md#showcase-demos):

| Demo            | JSP | SP1 |
|-----------------|----:|----:|
| MASK2 at 50 fps |   3 |   2 |
| MASK2 at 25 fps |   7 |   5 |
| LOAD1 at 50 fps |   4 |   3 |
| LOAD1 at 25 fps |   9 |   6 |

How the sprite counts are defined and measured is in
[doc/SPEED-OPTIMIZATION.md](doc/SPEED-OPTIMIZATION.md#showcase-demos).

## Memory layout

JSP keeps its five internal tables (rotation tables, BTT, DTT, FTT, BAT) in one
contiguous block at a fixed address. Where that block sits is a **compile-time
choice**:

- **`JSPDATA_SLOT3`** (the default) — the block lives at `0xE840–0xFFFF`, in
  slot 3 (the top 16K, `0xC000–0xFFFF`).
- **`JSPDATA_SLOT2`** — the block lives at `0xA840–0xBFFF`, in slot 2
  (`0x8000–0xBFFF`), keeping slot 3 entirely free of JSP data so it stays
  available for 128K bank switching.

The names refer to the Z80's four 16K memory slots. Despite the names, this flag
does **not** select a "48K" or "128K" machine mode: either setting works in 48K
or 128K mode without restriction — it only governs where the JSP data is located.
Define the desired flag at build time (e.g. `-DJSPDATA_SLOT2`); with no flag,
`JSPDATA_SLOT3` is used. See [doc/ENGINE.md](doc/ENGINE.md) for the full memory maps.

---

# Amstrad CPC

JSP also targets the Amstrad CPC, keeping the high-level engine identical and
swapping only the thin per-mode platform layer (`lib/cpc/`).

**Building your own CPC program?** Start with the
[CPC usage guide](doc/CPC-USAGE.md) — build setup, the API call sequence,
screen mode + palette, and making your own sprites/tiles from PNG.

## Screen modes

Nine CPC configs are supported, selected by exactly one compile guard:

| Compile guard    | px/byte | colours | screen W | sprite X positioning   | notes                          |
|------------------|---------|---------|----------|------------------------|--------------------------------|
| `CPC_MODE2`      | 8       | 2       | 640 px   | 1 px                   | closest to ZX; mono ink/paper  |
| `CPC_MODE1`      | 4       | 4       | 320 px   | 1 px                   | per-pixel colour (4 pens)      |
| `CPC_MODE0`      | 2       | 16      | 160 px   | 1 px                   | per-pixel colour (16 pens)     |
| `CPC_MODE1_MONO` | 4       | 2       | 320 px   | 1 px                   | 1bpp assets on a Mode-1 screen; with `JSP_MONO_PENS`, each sprite in pen 1, 2 or 3; with `JSP_LONE_SPRITES`, faster redraws |
| `CPC_MODE2_FAST` | 8       | 2       | 640 px   | **8 px** (byte-aligned)| no shift table — smallest/fastest |
| `CPC_MODE0_FAST` | 2       | 16      | 160 px   | **2 px** (byte-aligned)| no shift table                 |
| `CPC_MODE1_FAST` | 4       | 4       | 320 px   | **4 px** (byte-aligned)| no shift table                 |
| `CPC_MODE1_IMASK`| 4       | 4       | 320 px   | 1 px                   | `IMASK` sprites: pen 0 transparent, half the size of `MASK2` |
| `CPC_MODE0_IMASK`| 2       | 16      | 160 px   | 1 px                   | `IMASK` sprites: pen 0 transparent, half the size of `MASK2` |

The **FAST** variants force byte-aligned horizontal positioning and drop the
rotation table and the rotating kernels: a smaller program and a faster redraw
than the same mode with 1-px positioning (on the benchmark of
[doc/CPC-SPEED-OPTIMIZATION.md](doc/CPC-SPEED-OPTIMIZATION.md)), at a coarser
granularity. The **IMASK** variants replace `MASK2` sprites with graphic-only
`IMASK` ones (`JSP_TYPE_IMASK`, `jsp_draw_sprite_imask()` /
`jsp_move_sprite_imask()`), whose mask is derived from the pixels: pen 0 is
transparent, so it is no longer an opaque sprite colour (see
[doc/CPC-IMASK-DESIGN.md](doc/CPC-IMASK-DESIGN.md)). Vertical positioning is
always 1 px.

## CPC-specific differences

- **No attribute RAM.** Colour is baked into the pixel bits and read through the
  gate-array palette. On CPC the BAT is dropped, and the `jsp_*_color` /
  `jsp_apply_sprite_color` API and the colour arguments (`jsp_init`'s default
  attribute, the `attr` of `jsp_tile_put`, `jsp_clear_rect` and the print
  context) have no effect — set colour via the palette plus the pixel data
  (produced by the asset converter).
- **No ROM font.** Tile table entries 33-127 start as the blank cell (on ZX they
  point to the ROM font), so `jsp_print_string()` draws blanks until the program
  registers its own glyphs with `jsp_tile_register()`.
- **A program must set the screen mode + program the palette before the
  first `jsp_redraw()`** (the firmware boots in Mode 1). This is deliberately left
  to your `main`, never the library.
- **Everything is pixel-based.** Sprite X is a pixel coordinate (16-bit, since
  Mode 2 is 640 px wide), Y is a pixel row (8-bit). Cells are 8×8 px, exactly like
  the ZX, so the tile grid is the screen width ÷ 8: **80×25 / 40×25 / 20×25** in
  Mode 2 / 1 / 0. You never deal with bytes-per-pixel or shift phases — the engine
  handles them internally.
- **Memory map / linking:** JSP's data block lives just below the `0xC000`
  screen, packed for the built mode (it starts at `0xA066` in Mode 2, the
  largest case, and higher in the others; see `doc/CPC-USAGE.md` §8). The build
  forces `-pragma-define:REGISTER_SP=<block start>` (stack grows down below the
  block), keeps interrupts disabled from the startup on
  (`-pragma-define:CRT_ENABLE_EIDI=1`) and keeps both ROMs off with code placed
  low (≈`0x1200`).

### Cell model (internal perf option)

The 8×8-px grid above is JSP's default **pixel-cell** model. There is also an
internal compile-time switch, `JSP_CELL_MODEL=byte`, that lays cells out as single
screen bytes (an 80×25 grid in every mode) and loses the 1-cell = 1-tile
fidelity. Mode 2 is the same in both models. In Modes 1 and 0 neither model is
faster everywhere: on the benchmark of
[doc/CPC-SPEED-OPTIMIZATION.md](doc/CPC-SPEED-OPTIMIZATION.md) (five moving
16×16 sprites) the byte model is faster in Mode 1 and the pixel model in Mode 0,
and a full-screen redraw is cheaper in the pixel model, which has half / a
quarter of the cells. The cell model **does not change the pixel-based API** —
most programs never touch it. Full analysis and measurements:
[doc/CPC-TILE-SIZE-DESIGN.md](doc/CPC-TILE-SIZE-DESIGN.md).

## Building and running

The Makefile drives the whole matrix through one parametrized target plus a few
maintenance targets:

```bash
make cpc-run-test TEST=sprite              # build + screenshot Mode 2 in cap32
make cpc-run-test TEST=sprite MODE=2_fast  # MODE ∈ 2 1 1_mono 1_mono_pens 0 2_fast 0_fast 1_fast 1_imask 0_imask
make cpc-run-test TEST=demo                # Mode 2 sprite demo (bounces continuously)
make cpc-tests                             # build every CPC config + run the regressions
```

`TEST` ∈ `sprite artifact clip scrtile shift bg foreground btt-redraw demo`; for
`sprite`/`artifact`/`clip`/`scrtile`/`shift`, `MODE` selects the variant. `SHOT=0` skips the
screenshot (build only). `TEST=shift` (`MODE=2|1|1_mono|0`),
`TEST=imask MODE=1_imask|0_imask` and `TEST=tiles` run host unit tests
(`cpc-tests` runs them too).

`cpc-tests` is the **automated regression suite**: it builds every sprite config
and the utility tests, runs the host unit tests (shift tables, the `IMASK` mask
table, the default tile table), and runs `cpc-artifact-check`, `cpc-clip-check`
and `cpc-scrtile-check`, which screenshot their tests headless and compare them to the
committed refs in `tests/refs/cpc/` (`magick compare -metric AE`, 0 = pass).
The sprite and utility tests' screenshots in `tests/refs/cpc/{byte,pixel}/` are
references to compare by eye; no target checks them.

Under `z88dk-ticks` (a headless Z80 simulator, no emulator):

- `cpc-stress` / `cpc-stress-layouts` — the CPC stress scenario in every
  configuration, per-step screen hashes vs the trails in `tests/refs/cpc/stress/`;
- `cpc-bench-profile` / `cpc-bench-all` — the CPC benchmark's T-states per
  iteration and where they go;
- `cpc-oracle` / `cpc-oracle-mutants` — the redraw of `lib/cpc` against an older
  revision's, and the check that the oracle catches planted bugs;
- `cpc-pens-check` — MONO sprites in pens 1 to 3 (`JSP_MONO_PENS`), every pixel
  against a model in Python (`cpc-tests` runs it too); `SECOND=1`: with the second
  pen (`JSP_MONO_SECOND_PEN`).

Further measurement targets: `cpc-perf-matrix` (wall-clock redraw timing) and
`cpc-cell-model-archive` (rebuild the committed cell-model `.dsk` archive).

CPC programs are built with `zcc +cpc` and run/screenshotted headless in the
[Caprice32 (`cap32`)](http://www.cpcwiki.eu/index.php/Caprice32) emulator via the
`caprice-testing` skill.

## Assets

One vendored, in-repo PNG → ASM generator (no external dependency), with a
`--platform` switch selecting the byte format:

- **`tools/gfxgen.pl --platform cpc --mode 0|1`** — Mode 0 / Mode 1 planar byte format.
- **`tools/gfxgen.pl --platform zx`** — the 1bpp byte format used by Mode 2 (and
  `CPC_MODE1_MONO`, `CPC_MODE2_FAST`).

See [doc/CPC-USAGE.md](doc/CPC-USAGE.md) §7 for invocation examples.

## Further CPC reading

- [doc/CPC-USAGE.md](doc/CPC-USAGE.md) — practical getting-started guide.
- [doc/legacy/CPC-TARGET-PLAN.md](doc/legacy/CPC-TARGET-PLAN.md) — full design rationale.
- [doc/CPC-ASSETS-FORMAT.md](doc/CPC-ASSETS-FORMAT.md) — exact per-mode byte formats.
- [doc/CPC-TILE-SIZE-DESIGN.md](doc/CPC-TILE-SIZE-DESIGN.md) — cell/tile-size design notes.
- [doc/CPC-IMASK-DESIGN.md](doc/CPC-IMASK-DESIGN.md) — the implicit-mask (`_IMASK`) modes.
- [doc/CPC-MONO-PENS.md](doc/CPC-MONO-PENS.md) — how MONO sprites get two and three
  colours, bit by bit.
- [doc/CPC-SPEED-OPTIMIZATION.md](doc/CPC-SPEED-OPTIMIZATION.md) — how the CPC
  speed is measured, and the measurements.
- The CPC section of [doc/ENGINE.md](doc/ENGINE.md) — memory map and colour divergence.
