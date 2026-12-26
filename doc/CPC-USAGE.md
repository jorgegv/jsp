# Using JSP on the Amstrad CPC — a getting-started guide

This is the **third-party usage guide** for building an Amstrad CPC program with
JSP. It assumes you can write C + a little Z80 and have the
[z88dk](https://www.z88dk.org) toolchain installed. For *why* the engine works
the way it does, see [ENGINE.md](ENGINE.md) (the CPC section) and the design
record in [CPC-TARGET-PLAN.md](legacy/CPC-TARGET-PLAN.md); for the exact sprite/tile
**byte formats**, see [CPC-ASSETS-FORMAT.md](CPC-ASSETS-FORMAT.md). This document
is the practical "how do I actually use it" path.

The high-level API is identical to the ZX build — only the screen mode, the
colour model and the coordinate width differ (all described below).

---

## 1. What you get

A deferred-recompositing sprite + tile engine: you place background tiles and
move sprites (which only update state and mark cells dirty), then call
`jsp_redraw()` once per frame to repaint just the changed cells, flicker-free.
Sprites are **pixel-accurately positioned** horizontally (sub-byte shifting) and
composite with per-pixel masking. The engine's fixed tables take at most
8,084 bytes (Mode 2; less in Modes 1 and 0), in a block just below the
`0xC000` screen that is packed for the built mode (§8).

---

## 2. Prerequisites

- **z88dk** with `zcc` on `PATH`, built with the **sdcc** C compiler backend
  (`zcc +cpc -compiler=sdcc`). This is mandatory — JSP's asm kernels use the SDCC
  calling convention.
- **Perl + the GD module** (`libgd`), only if you regenerate sprite/tile assets
  from PNGs (§7). The asset generators are vendored in `tools/` — JSP has no
  external tool dependency.
- **Caprice32 (`cap32`)** is optional, for visually testing `.dsk` builds (see
  the `caprice-testing` skill / `tools/cap32-shot.sh`).

---

## 3. Pick a screen mode

Choose **exactly one** mode at compile time via a `-D` guard. The mode fixes the
colour count, horizontal resolution and sub-pixel positioning granularity:

| Compile guard     | px/byte | colours              | screen W | sprite X positioning    | notes                                               |
|-------------------|---------|----------------------|----------|-------------------------|-----------------------------------------------------|
| `CPC_MODE2`       | 8       | 2                    | 640 px   | 1 px (7 shift phases)   | closest to ZX; mono ink/paper                       |
| `CPC_MODE1`       | 4       | 4                    | 320 px   | 1 px (3 shift phases)   | per-pixel colour (4 pens)                           |
| `CPC_MODE0`       | 2       | 16                   | 160 px   | 1 px (1 shift phase)    | per-pixel colour (16 pens)                          |
| `CPC_MODE1_MONO`  | 4       | 2                    | 320 px   | 1 px                    | 1bpp assets on a Mode-1 screen                      |
| `CPC_MODE2_FAST`  | 8       | 2                    | 640 px   | **8 px** (byte-aligned) | no shift table — smallest/fastest                   |
| `CPC_MODE0_FAST`  | 2       | 16                   | 160 px   | **2 px** (byte-aligned) | no shift table                                      |
| `CPC_MODE1_FAST`  | 4       | 4                    | 320 px   | **4 px** (byte-aligned) | no shift table                                      |
| `CPC_MODE1_IMASK` | 4       | 4 (pen 0 = transp.)  | 320 px   | 1 px (3 shift phases)   | implicit-mask sprites: half-size, pen 0 transparent |
| `CPC_MODE0_IMASK` | 2       | 16 (pen 0 = transp.) | 160 px   | 1 px (1 shift phase)    | implicit-mask sprites: half-size, pen 0 transparent |

The **FAST** variants force byte-aligned positioning (no sub-byte shift); they
drop the rotation table and the rotating kernels: a smaller program and a faster
redraw (on the benchmark of [CPC-SPEED-OPTIMIZATION.md](CPC-SPEED-OPTIMIZATION.md))
at coarser horizontal granularity. Vertical positioning is always 1 px in every mode.

The **IMASK** variants (Mode 0/1 only) make **pen 0 transparent** and store
sprites graph-only (no explicit mask), so masked sprites are **half the size**
(M1 = ZX size). Use `JSP_TYPE_IMASK` + `-g sprite_imask` assets (§7); pen 0 is no
longer available as an opaque sprite colour. See `doc/CPC-IMASK-DESIGN.md`.

**Coloured MONO sprites.** Add `-DJSP_MONO_PENS -Ca-DJSP_MONO_PENS` to
`CPC_MODE1_MONO` to draw each sprite in pen 1, 2 or 3 of the Mode-1 screen, from
the same 1bpp assets. `jsp_sprite_set_color( sp, pen, 0 )` chooses it: the low 2
bits are the pen, and 0, the value of a new sprite, is pen 1. A changed pen shows
when the sprite's cells are next redrawn. Tiles and text stay in pen 1 on pen 0.
Set the inks of pens 2 and 3 yourself, as those of pens 0 and 1. Without the
option the library is the one it was, byte for byte.

All the sprites pay for it, those in pen 1 too. With pixel cells a redraw of moving
MASK2 sprites takes 8 to 10 % longer than without the option, but one of LOAD1
sprites about twice as long, so use MASK2. With byte cells
(`-DJSP_CELL_MODEL_BYTE`) MASK2 takes about 50 % longer and LOAD1 three times as
long. The library is about 2 KB smaller. Figures: `CPC-SPEED-OPTIMIZATION.md`,
"Coloured MONO sprites".

**Three colours a sprite.** Add `-DJSP_MONO_SECOND_PEN -Ca-DJSP_MONO_SECOND_PEN`
to `JSP_MONO_PENS` (it is an error without it) to give the MASK2 sprites a second
pen, one for all of them. A pixel with its mask bit 1 is transparent if its graph
bit is 0 and, with the option, in the second pen if it is 1; with mask bit 0 it is
pen 0 or the sprite's pen, as always. So the art rule is: black, the sprite's pen
and the second pen, in any pixel. LOAD1 sprites do not have it.

`jsp_mono_second_pen`, a byte, is the second pen, 0 to 3; it is 1 at the start.
The library only reads it when it draws a sprite: a change shows in each sprite
when its cells are next redrawn. To see it at once, call `jsp_move_sprite()` for
every active sprite with the place where it is, and then `jsp_redraw()`.

Art made for MASK2 with both bits 1 in some pixels, which are drawn in the sprite's
pen without the option, changes colour with it: look for them before you turn it on.
It costs about 100 bytes and 1 to 5 % of the time of a redraw. Figures:
`CPC-SPEED-OPTIMIZATION.md`, "A second pen". How it works: `CPC-MONO-PENS.md`.

**Lone MONO sprites.** Add `-DJSP_LONE_SPRITES -Ca-DJSP_LONE_SPRITES` to
`CPC_MODE1_MONO` with pixel cells to draw a moving MASK2 sprite in one go: about a
third less time for a redraw, a fifth less for two that touch. It costs about
1.5 KB, 2.2 KB with `JSP_MONO_PENS`. LOAD1 sprites take 20 % longer (6 % with
`JSP_MONO_PENS`), a redraw of the full screen 21 % (43 ms). A move is drawn by
the next `jsp_redraw()`, as always; only the cells are marked later, so do not
read the dirty table after a move, nor `jsp_frame_sprites` after a redraw
(`include/jsp.h`). Figures:
`CPC-SPEED-OPTIMIZATION.md`, "Lone MONO sprites".

---

## 4. Build your own program

JSP is a source library — you compile its sources together with yours in one
`zcc` invocation. The platform layer is selected by directory: compile
`lib/*.{c,asm}` (shared engine) **plus** `lib/cpc/*.asm` (the CPC layer).

```sh
JSP=/path/to/jsp            # the JSP checkout
MODE=CPC_MODE2              # one of the §3 guards
SP=0xA066                   # the block start of that mode (§8)

zcc +cpc -compiler=sdcc \
    -DJSP_TARGET_CPC -Ca-DJSP_TARGET_CPC \
    -D$MODE       -Ca-D$MODE \
    -pragma-define:REGISTER_SP=$SP \
    -pragma-define:CRT_ENABLE_EIDI=1 \
    -SO2 --max-allocs-per-node200000 \
    -I$JSP/include -Ca-I$JSP \
    -create-app -subtype=dsk \
    mygame.c mygame_sprites.asm \
    $JSP/lib/*.c $JSP/lib/*.asm $JSP/lib/cpc/*.asm \
    -o MYGAME -m
```

Key points:

- **`-DJSP_TARGET_CPC` AND `-Ca-DJSP_TARGET_CPC`** — the macro must reach both the
  C compiler (`-D`) and the assembler (`-Ca-D`). Same for the mode guard.
- **`-I$JSP/include`** (C headers) **and `-Ca-I$JSP`** (assembler include path).
  Both are required: the C sources include `jsp.h`/`jsp_config.h` from
  `include/`, and a couple of CPC asm files pull in `lib/cpc/jsp_cpc_geom.inc` by
  a JSP-root-relative path, so the assembler's include root must be the JSP
  checkout. (The bundled `Makefile` omits `-Ca-I` only because it runs *from* the
  JSP root; building from your own directory needs it.)
- **`-pragma-define:REGISTER_SP=<block start>`** — JSP's data block ends just
  below the `0xC000` screen and starts at an address that depends on the mode
  and cell model (the table in §8); the firmware-default stack sits high and
  would corrupt it, so the stack is forced below the block. **Do not omit
  this.**  Any lower value also works, without the RAM above it: `0xA000` is
  below the block in every build (it was the block start before the block was
  packed per mode, and `0x9800` before the BAT was dropped).
- **`-pragma-define:CRT_ENABLE_EIDI=1`** — keeps interrupts disabled from the
  startup on (z88dk's CPC startup enables them before `main` by default). The
  block, and in most builds the stack, are in the RAM the firmware uses for
  its own state, so the firmware's interrupt handler must never run once the
  program has started: it would read that state corrupted and crash (a Mode 0
  build without this pragma does not reach `main`). Install your own
  interrupt handler before enabling interrupts, as you already must once
  `jsp_init` has written the block. If your program uses the firmware before
  `jsp_init` (for example to load files through AMSDOS), build instead with
  `REGISTER_SP=0xA000` and without `CRT_ENABLE_EIDI=1`: the stack then stays
  out of the firmware's RAM, at the cost of the RAM between `0xA000` and the
  block start.
- **`-subtype=dsk`** emits a cap32-loadable `.dsk`. The AMSDOS catalog name is the
  `-o` name, uppercased, ≤8 chars, with an *empty* extension, so it launches with
  a **trailing dot**: `RUN"MYGAME.` (note the `.`). `-subtype=none` gives a tape.
- Both ROMs are kept off and code is placed low (≈`0x1200`); JSP renders from its
  own tile/sprite data, never the firmware font, so you don't page in any ROM.

The repository `Makefile` is a working reference for all of this (see the
`cpc-run-test` target and `CPC_CFLAGS`).

---

## 5. Program structure

Every CPC JSP program follows the same shape. **The order matters**: you must set
the screen mode and program the palette *before* the first `jsp_redraw()`, because
on the CPC colour lives in the pixels interpreted through the gate-array palette
(there is no attribute RAM — see §6).

```c
#include <stdint.h>
#include "jsp.h"

void main( void ) {
    cpc_set_mode_and_palette();   // 1. mode + palette  (YOUR code, see below)
    jsp_init( default_tile, 0 );  // 2. init engine (default_attr unused on CPC)

    // 3. paint the background grid of 8x8-px cells (80/40/20 cols x 25 rows
    //    in Mode 2/1/0 — use the macros to stay mode-independent)
    for ( r = 0; r < JSP_GRID_ROWS; r++ )
        for ( c = 0; c < JSP_GRID_COLS; c++ )
            jsp_draw_background_tile( r, c, my_tile );

    // 4. game loop
    for (;;) {
        jsp_move_sprite( &player, x, y );   // deferred: just marks cells dirty
        // ... move other sprites, place/remove tiles ...
        jsp_redraw();                       // 5. repaint changed cells, once/frame
        // ... wait for frame / vsync, read input ...
    }
}
```

### Setting the mode + palette (your harness, not the library)

This is the one piece JSP deliberately leaves to you. Program the gate array
directly. RMR value `0x8E / 0x8D / 0x8C` selects mode `2 / 1 / 0` with **both
ROMs off** (full RAM). Pen `p` is set by writing `p` then `0x40|hw_ink` to port
`0x7F00`:

```c
// Mode 2 (2 colours): pen0 = black, pen1 = bright white.
static void cpc_set_mode_and_palette( void ) {
    __asm
    di
    ld bc,0x7f00
    ld a,0x00            ; select pen 0
    out (c),a
    ld a,0x54            ; pen 0 = black      (0x40 | hw ink)
    out (c),a
    ld a,0x01            ; select pen 1
    out (c),a
    ld a,0x4b            ; pen 1 = bright white
    out (c),a
    ld a,0x8e            ; RMR: mode 2, both ROMs OFF
    out (c),a
    __endasm;
}
```

For Mode 0/1, loop over all 4/16 pens the same way (see
`tests/cpc/test_cpc_sprite_mode0.c` for a 16-pen loop). The hardware-ink values
are the standard CPC gate-array inks `0x40 | hw`.

### Defining and placing sprites

Declare a sprite statically with `DEFINE_SPRITE`, or allocate from a pool
(`jsp_sprite_pool_init` / `jsp_sprite_alloc`):

```c
extern uint8_t ball_pixels[];   // emitted asset (see §7)

//             name    width height pixels       x  y  type
DEFINE_SPRITE( player, 16,   16,    ball_pixels,  0, 0, JSP_TYPE_MASK2 );
```

- **Size is in pixels** — width then height (W×H), both a whole number of 8×8 cells.
  The macro derives the internal `rows`/`cols` for the active mode at compile
  time, so the **same source builds unchanged on ZX and every CPC mode** (a
  16×16 sprite is `16, 16` everywhere — no per-mode `cols` to look up). Non-8×8
  multiples are rejected at compile time (a `jsp_dimcheck_*` typedef goes
  negative).
- **`type`** = `JSP_TYPE_MASK2` (transparent, per-pixel mask) or `JSP_TYPE_LOAD1`
  (opaque, overwrites the background). In a `_IMASK` build, transparent sprites
  use `JSP_TYPE_IMASK` instead of `JSP_TYPE_MASK2` (pen 0 = transparent,
  half-size; place with `jsp_draw_sprite_imask` / `jsp_move_sprite_imask`).

> Pool sprites still take cell counts (`jsp_sprite_alloc(rows, cols)`); convert
> from pixels with `JSP_SPRITE_ROWS(h_px)` / `JSP_SPRITE_COLS(w_px)`.

Then each frame:

```c
jsp_move_sprite( &player, x, y );   // x = pixel X, y = pixel Y
```

`x` is a **pixel** coordinate (`jsp_xcoord_t`, 16-bit on CPC: 0..639 / 0..319 /
0..159 for Mode 2 / 1 / 0). `y` is 8-bit (0..199). `jsp_move_sprite` defers: it
updates the descriptor and dirties the old + new footprint; nothing is drawn
until `jsp_redraw()`. To make a sprite stop being drawn use `jsp_sprite_park()`.

### Background and foreground tiles

```c
jsp_draw_background_tile( row, col, pix );   // row 0..24, col 0..79/39/19 (Mode 2/1/0)
jsp_delete_background_tile( row, col );      // restore the default tile
jsp_draw_foreground_tile( row, col, pix );   // sprites pass BEHIND this cell
```

A cell is **8×8 px**, exactly like the ZX, so the grid is the screen width ÷ 8:
**80 / 40 / 20 columns × 25 rows** in Mode 2 / 1 / 0 (`JSP_GRID_COLS` × `JSP_GRID_ROWS`
if you want to loop generically). A tile is therefore one 8×8-px cell —
`JSP_CELL_BYTES` bytes: **8 in Mode 2, 16 in Mode 1, 32 in Mode 0** (the extra
bytes carry the per-pixel colour; see CPC-ASSETS-FORMAT.md for the exact
encoding). Build tiles with the asset tool (§7), or by hand for simple shapes.

`jsp_tile_put()`, `jsp_clear_rect()` and `jsp_print_string()` take a character
code and look its tile up in `jsp_tile_table`. On CPC the default table is
**blank**: `jsp_init()` points entries 0 and 32-127 at the blank cell, since there
is no font in CPC cell format to point them at (on ZX, 33-127 default to the ROM
font). A program that prints text or puts tiles by code registers its own
font/tiles first, with `jsp_tile_register( ch, pix )` (`JSP_CELL_BYTES` bytes each).

---

## 6. Colour and coordinates — CPC specifics

- **No attribute RAM.** Colour is baked into the pixel bits and read through the
  gate-array palette. `jsp_init`'s `default_attr` and the `jsp_*_color` API are
  ZX-only and are no-ops on CPC — set colour via the palette + the pixel data
  (except the pen of a MONO sprite with `JSP_MONO_PENS`, §3).
- **Mode 2 is monochrome** per screen (ink/paper from two palette registers).
  **Mode 1/0 carry a real per-pixel palette index** (4 / 16 pens).
- **X is 16-bit, Y is 8-bit** on CPC, both **pixel** coordinates — the engine
  handles the byte-column / sub-pixel-shift split internally; you never deal with
  it.
- **The cell grid is 8×8-px cells**, like the ZX, so it is **80 / 40 / 20 columns
  × 25 rows** in Mode 2 / 1 / 0 (screen width ÷ 8).

---

## 7. Make your own sprites and tiles (from PNG)

JSP ships one vendored, in-repo generator (no external dependency), with a
`--platform` switch selecting the byte format:

- **`tools/gfxgen.pl --platform cpc --mode 0|1`** — emits the Mode 0 / Mode 1 planar byte format.
- **`tools/gfxgen.pl --platform zx`** — emits the 1bpp byte format used by **Mode 2** (and
  `CPC_MODE1_MONO`, `CPC_MODE2_FAST`).

Example — convert a 16×16 region of a PNG into a Mode-1 masked sprite:

```sh
tools/gfxgen.pl --platform cpc -i art/ball.png -x 0 -y 0 --width 16 --height 16 \
    -m FF0000 -f FFFFFF -b 000000 --mode 1 \
    -s _ball_pixels -g sprite_mask --extra-bottom-row --extra-top-rows > ball.asm
```

- `-m/-f/-b` = the **mask / foreground / background** RGB colours in the source
  PNG (mask colour marks transparent pixels).
- `-s` = the emitted C-linkable symbol (`extern uint8_t _ball_pixels[];` — refer
  to it in C without the leading underscore: `ball_pixels`).
- `-g sprite_mask` (→ `JSP_TYPE_MASK2`), `-g sprite_load` (→ `JSP_TYPE_LOAD1`), or
  `-g sprite_imask` (→ `JSP_TYPE_IMASK`, Mode 0/1: graph-only, pen 0 transparent,
  half-size).
- **`--extra-bottom-row --extra-top-rows` are required for sprites** — they emit
  the sub-cell-Y padding the engine relies on. (Omit them only for tiles.)

For Mode 2, call `tools/gfxgen.pl --platform zx` with the same `-i/-x/-y/--width/--height/-m/-f/-b`
options plus `--code-type asm -l columns -g sprite_mask|sprite_load
--extra-bottom-row --extra-top-rows`. The repository `Makefile` (`$(TESTS_DIR)/...`
asset rules) shows the exact invocations for all modes.

### Multicolour sprites/tiles (Mode 0 = 16 pens, Mode 1 = 4 pens)

By default `--platform cpc` maps 2-colour art (background → pen 0, foreground → pen 1).
Add **`--multicolor`** to use the full palette: every PNG pixel is mapped to the
nearest of the 27 CPC hardware inks and assigned a pen (pen 0 = the `-b`
background ink, the `-m` mask ink stays transparent, the rest get pens 1, 2, …
in first-appearance order). It errors if an asset needs more than **4** pens
(Mode 1) or **16** pens (Mode 0). Because the CPC has no attribute RAM, all
on-screen sprites/tiles share one palette, so program the screen palette to match
the asset — pass **`--palette-symbol SYM`** to also emit that palette as a
linkable array of Gate-Array ink bytes (`0x40 | hw_ink`, padded to the mode's pen
count) that the harness writes straight to the gate array:

```sh
tools/gfxgen.pl --platform cpc -i art/ball.png --width 16 --height 16 \
    -m FF0000 -b 000000 --mode 0 --multicolor \
    -s _ball_pixels --palette-symbol _ball_palette \
    -g sprite_mask --extra-bottom-row --extra-top-rows > ball.asm
# C: extern uint8_t ball_pixels[], ball_palette[]; then for pen p: OUT &7F00, p
#    then OUT &7F00, ball_palette[p].  See tests/cpc/test_cpc_sprite_mode0.c.
```

Author the PNG in exact CPC RGB (the 27 inks use the three levels 0/128/255 per
channel) so the nearest-ink mapping is exact. `tests/cpc/test_cpc_sprite_mode0.c`
and `…_mode1.c` are worked examples (assets `assets/ball_m0.png` / `ball_m1.png`).

> `--multicolor` works for both **sprites** (`-g sprite_mask` / `sprite_load`) and
> **background tiles** (`-g tile`) — the engine's tile blit is pen-agnostic, so a
> multi-pen tile renders like any other (verified in pixel-cell Mode 1).
> (`--platform zx` / Mode 2 remain inherently 2-colour.)

---

## 8. Memory map

Largest case, Mode 2:

```
0xC000-0xFFFF   screen (16 KB)
0xB200-0xBFFF   rotation tables   (3584 B in Mode 2)
0xB106-0xB1FF   DTT (dirty bits, 250 B)
0xB006-0xB0FF   FTT (foreground bits, 250 B)
0xA066-0xB005   BTT (background tile pointers, 4000 B)
below 0xA066    your program + data; stack grows down from 0xA066
~0x1200         code origin (both ROMs off)
```

The block is packed for the built mode and cell model (`include/jsp_config.h`,
`JSP_CPC_*_ADDR`), from the top down: the rotation tables (and, in the
`_IMASK` builds, the 256-byte mask table after them, at `0xBF00` with the default top), the DTT,
the FTT one page below the DTT, then the BTT. The sizes per mode:

- rotation tables: 3584 B in Mode 2, 1536 B in Mode 1 and MONO, 512 B in
  Mode 0, none in FAST;
- BTT / DTT / FTT, pixel-cell model: 4000 / 250 / 250 B in Mode 2, 2000 / 125
  / 125 B in Mode 1 and 1000 / 75 / 75 B in Mode 0 (a Mode-0 cell row takes
  3 DTT bytes). In the byte-cell model every mode has the Mode 2 sizes.

The block start, which is the `REGISTER_SP` value to build with:

| Build    | Pixel-cell model | Byte-cell model |
|----------|------------------|-----------------|
| Mode 2   | `0xA066`         | `0xA066`        |
| Mode 1   | `0xB0B3`         | `0xA866`        |
| MONO     | `0xB0B3`         | `0xA866`        |
| Mode 0   | `0xB8CD`         | `0xAC66`        |
| 2 FAST   | `0xAE66`         | `0xAE66`        |
| 1 FAST   | `0xB6B3`         | `0xAE66`        |
| 0 FAST   | `0xBACD`         | `0xAE66`        |
| 1 IMASK  | `0xAFB3`         | `0xA766`        |
| 0 IMASK  | `0xB7CD`         | `0xAB66`        |

Everything below the block start is yours. The repository `Makefile` computes
the value for each build from `JSP_CPC_DATA_START`; your own build can do the
same with the host preprocessor:

```sh
printf '#include "jsp_config.h"\nJSP_CPC_DATA_START\n' \
    | cc -E -P -x c -I$JSP/include -DJSP_TARGET_CPC -D$MODE - | tail -n1
```

(add `-DJSP_CELL_MODEL_BYTE` for the byte-cell model; the output is an
expression, `$(( ... ))` in the shell evaluates it). Keep the stack modest:
it grows down from the block start. There is no attribute table on the CPC:
the `attr` arguments of `jsp_init`, `jsp_tile_put` and `jsp_clear_rect` are
accepted and ignored.

### Screen elsewhere than `0xC000`

The screen base and the top of the block are build-time settings:

- `JSP_CPC_SCREEN_BASE` (default `0xC000`, 16 KB aligned): where JSP draws.
  Pass it to the compiler and to the assembler, with the same value:
  `-DJSP_CPC_SCREEN_BASE=0x4000 -Ca-DJSP_CPC_SCREEN_BASE=0x4000`.
- `JSP_CPC_DATA_TOP` (default: the screen base, 256-aligned): the block ends
  just below it, so by default it moves with the screen. C only:
  `-DJSP_CPC_DATA_TOP=<addr>`.

Pass the same `-D`s to the preprocessor command above, as the block start
follows them: with the screen at `0x4000`, the Mode 1 block is
`0x30B3-0x3FFF`. JSP does not program the CRTC: pointing the display at the
screen (CRTC register 12) and clearing it is up to the program, and so is
keeping the program, its data and its stack out of the screen's 16 KB. In the
repository `Makefile` these are `CPC_SCREEN_BASE=` and `CPC_DATA_TOP=`, and
`make cpc-screenbase-check` runs the artifact, clip and screen tile
regressions with the screen at `0x4000`.

---

## 9. API quick reference

| Function                                                          | Purpose                                                      |
|-------------------------------------------------------------------|--------------------------------------------------------------|
| `jsp_init(default_tile, attr)`                                    | initialise the engine (attr unused on CPC)                   |
| `jsp_redraw()`                                                    | repaint all dirty cells — call once per frame                |
| `DEFINE_SPRITE(name,width_px,height_px,pixels,x,y,type)`          | declare a static sprite (size in pixels W×H, multiples of 8) |
| `jsp_draw_sprite(sp,x,y)` / `jsp_move_sprite(sp,x,y)`             | deferred place/move; 0 = registry full, undefined if uninit. |
| `jsp_draw_sprite_imask(sp,x,y)` / `jsp_move_sprite_imask(sp,x,y)` | place / move an implicit-mask sprite (`_IMASK` builds)       |
| `jsp_sprite_park(sp)`                                             | stop drawing a sprite                                        |
| `jsp_draw_background_tile(row,col,pix)`                           | place a background tile (`JSP_CELL_BYTES` bytes; MONO: 8)    |
| `jsp_delete_background_tile(row,col)`                             | restore the default tile                                     |
| `jsp_draw_foreground_tile(row,col,pix)`                           | tile that sprites pass behind                                |
| `jsp_sprite_pool_init` / `jsp_sprite_alloc` / `jsp_sprite_free`   | dynamic sprites                                              |
| `jsp_sprite_set_clip(sp,rect)`                                    | clip a sprite to a cell rectangle                            |
| `jsp_move_sprite_frame(sp,frame,x,y)`                             | move + swap the pixel frame (animation)                      |

`jsp_*_color` / `jsp_apply_sprite_color` are ZX-oriented (attribute colour) and
have no effect on the current CPC build. The text/print API draws only the tiles
you register: the default tile table is blank on CPC (§5).

A complete, runnable example is `tests/cpc/test_cpc_sprite.c` (Mode 2) — copy it
as a starting skeleton; it sets the mode + palette, inits, paints a background and
animates several masked sprites.

---

## 10. See also

- [ENGINE.md](ENGINE.md) — engine model + the CPC memory/screen/colour notes.
- [CPC-ASSETS-FORMAT.md](CPC-ASSETS-FORMAT.md) — exact per-mode tile/sprite byte
  formats (authoritative).
- [CPC-TARGET-PLAN.md](legacy/CPC-TARGET-PLAN.md) — full design rationale.
- `tests/cpc/*.c` — working examples for every mode.
