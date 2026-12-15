# JSP-CPC — Cell/Tile-Size Model: Design, Implementation & Decision

**Status: DECIDED — pixel-cell (Model B) is the default; byte-cell (Model A)
stays available.** Settled by measurement (2026-06-04). This document is the
single record of the byte-cell vs pixel-cell question: the analysis, the
implementation of both models, the performance comparison, and the decision.
The CPC speed campaign (`doc/CPC-SPEED-OPTIMIZATION.md`, stages C1-C6,
December 2026) rewrote most of both models' redraw code; §3 gives the
comparison after it, next to the original one.
(It supersedes the former `CPC-TILE-SIZE-ANALYSIS.md`, `CPC-TILE-SIZE-PERF.md`
and `CPC-TILE-SIZE-MODELB-PLAN.md`.)

Select the model at build time:

```
make ... JSP_CELL_MODEL=pixel   # default (Model B)
make ... JSP_CELL_MODEL=byte    # Model A
```

which passes `-DJSP_CELL_MODEL_PIXEL` / `-DJSP_CELL_MODEL_BYTE` to C and asm.
`include/jsp_config.h` errors if both are set and defaults to pixel if neither.
ZX always uses its native 8×8 layout and ignores these.

---

## 1. The two models

CPC framebuffer is always **80 bytes/line × 200 lines = 16000 bytes** at
`0xC000`, in every mode; the mode only changes pixels-per-byte
(`ppb` = 2/4/8 for M0/M1/M2).

| | **Model A — "byte-cell"** | **Model B — "pixel-cell"** |
|---|---|---|
| Cell | 8 lines × **1 byte** = 8 bytes (always) | **8×8 pixels** (always) |
| Cell byte size | 8 B (all modes) | M0 = 32 B, M1 = 16 B, M2 = 8 B |
| Cell pixel width | M0 = 2, M1 = 4, M2 = 8 px | 8 px (all modes) |
| Grid | **80×25 = 2000** (all modes) | M0 **20×25=500**, M1 **40×25=1000**, M2 **80×25=2000** |
| `cols` unit | bytes (2-px units in M0) | 8-px tiles (== ZX) |

Two facts frame the whole decision:

1. **Mode 2 is geometrically identical in both models** — 8 px = 8 bytes = a
   1-byte cell, 80×25, either way. (Output is identical, and since stage C2 of
   the speed campaign the pixel model's Mode 2 takes the byte model's code
   paths, so the speed is the same too; see §3.) The choice materially affects
   **Mode 0 and Mode 1**.
2. **Total pixel work is constant** — the screen is always 16000 bytes and each
   dirty pixel is written once. So this is *not* a "cheap walk vs expensive
   blit" trade; the blit pixel-work is equal. What varies is **per-cell
   overhead** (cell addressing, coverage test, clip test, scratch seed) — paid
   per *cell*, not per *pixel*.

Consequence: Model B's Mode 0 has **4× fewer cells** (Mode 1 = 2×) for the same
pixels, so it pays per-cell overhead 4×/2× less — likely *faster* in M0/M1, the
opposite of the naive "coarser cell = pricier blit" intuition.

### Where each model wins

- **Model B (pixel-cell):** tilemap/text/sprite-footprint fidelity (1 cell = 1
  char = 1 tile = 8×8 px in every mode, like ZX); less per-cell overhead and
  less table RAM in M0/M1.
- **Model A (byte-cell):** simplest ZX-like compositor (cell = byte-column =
  sprite-column); clean grid math (80 is a multiple of 8 → flat byte-packed
  DTT); uniform geometry. Mode 0's 20 columns is *not* a multiple of 8, the one
  real wrinkle for Model B (resolved with a row-aligned DTT, §3).

### History

Phase 7 of the CPC port chose Model A *provisionally*, because by the time
Mode 0 was reached Modes 1+2 were already verified in Model A and there was no
CPC profiler to justify reopening verified code ("measure, not argue" could not
be executed). This study built the measurement harness, implemented Model B as
a guarded alternative, measured both, and reversed the default to pixel-cell.

---

## 2. Implementation (Model B as a guarded alternative)

Model B is **additive and compile-time-guarded** — every Model-A and ZX code
path is byte-identical when `JSP_CELL_MODEL_PIXEL` is not set, so the regression
suite was never rebaselined. The engine was already parameterised
(`jsp_config.h` anticipated this), so the grid derives from `ppb`:
`GRID_COLS = 10·ppb` (20/40/80) and `CELL_BYTES = 64/ppb` (32/16/8); M2 yields
80/8 in both models. The screen byte-offset of a cell is `COLBYTES · cell_index`
because `COLS·COLBYTES = 80` always (`COLBYTES = 8/ppb` = 1/2/4).

Key pieces (all guarded):

- **`include/jsp_config.h` / `lib/cpc/jsp_cpc_geom.inc`** — grid/cell/DTT
  geometry from `ppb`; `JSP_CELL_COLBYTES`, `JSP_GEOM_CELLSHIFT = log2(COLBYTES)`,
  row-aligned DTT size.
- **`jsp_rowcolindex.asm`** — cell index `row*COLS+col`; row-aligned DTT byte
  index `row*ROWBYTES + col/8`.
- **Wide-cell tile** — the tile is **column-major** (col0's 8 bytes, then
  col1's…), blitted as one 8-line run per byte-column to `dst+k`: inline and
  unrolled in `jsp_redraw.asm` (`rd_bg_cell`), and in `jsp_screen.asm` for the
  public `jsp_draw_screen_tile`. `COLBYTES==1` keeps the 1-byte-column blit.
- **`jsp_redraw.asm`** — screen address `cell << CELLSHIFT`; DTT counts from the
  geometry; each dirty row's first cell index (`row * COLS`) is a per-row
  constant, so Mode 0's row-padded DTT needs no special case in the walk.
- **`jsp_draw_direct.asm`** — a cell one sprite covers is drawn straight to the
  screen; in Model B M1/M0 the tile's byte columns before and after the
  sprite's range are copied and a kernel is called per byte column of the range.
- **scratch kernels** (`jsp_draw_load1`, `jsp_draw_mask2`, their `nr` forms,
  `jsp_draw_imask`; only for the sprites below the top one in a cell with
  several) — the SP1 kernels hard-coded `cc_scratch+n`; since stage C4 (T15)
  they are 8-line loops entered with `BC` = dst in both models (`cc_scratch` in
  Model A / M2, the byte column's scratch slot in Model B M1/M0), writing
  through IY (rotating kernels), IX (`jsp_draw_mask2nr`) or DE
  (`jsp_draw_load1nr`, `ldi`).
- **`jsp_covered.asm`** — in a cell with several sprites it loops the cell's
  COLBYTES byte-columns: for each screen byte-column the sprite covers, it
  composites source byte-column `(bc-c0)` into wide-scratch slot `(bc-B0)·8`.
  Model A stays under `ELSE`.
- **`jsp_sprite_defer.asm`** — dirty-marks CELLS (`byte_col >> CELLSHIFT`); the
  Mode-0 DTT is **row-aligned at 3 bytes/row** (24 bits, 4 dead) so each row
  starts byte-aligned and the constant-mask-per-row mark optimisation survives;
  the dead bits are never marked, so the redraw never visits them.

### Model-B completeness

The pieces this study left out exist now: the pixel-cell tile emitter
(`tools/gfxgen.pl --platform cpc -g tile`, `doc/CPC-ASSETS-FORMAT.md` §6) and
the pixel-cell MONO build.  Text is `jsp_print_string` with one glyph per cell,
from glyphs the program registers (`jsp_tile_register`, `JSP_CELL_BYTES`
bytes each; 8-byte 1bpp tiles in MONO): the CPC has no built-in font.

---

## 3. Performance measurement

### After the speed campaign (z88dk-ticks)

The benchmark of `doc/CPC-SPEED-OPTIMIZATION.md` (five 16×16 sprites moving,
2 MASK2 + 3 LOAD1 in the mixed workload; T-states per iteration under
`z88dk-ticks`; stage C6 part 2, the final figures of the campaign):

| Config | mixed, pixel | mixed, byte | all-MASK2, pixel | all-MASK2, byte |
|--------|-------------:|------------:|-----------------:|----------------:|
| `2`       |  88,773 |  88,774 | 102,606 | 102,607 |
| `2_fast`  |  75,117 |  75,121 |  80,450 |  80,461 |
| `1`       | 137,146 | 127,409 | 160,320 | 152,656 |
| `1_mono`  | 142,700 | 142,014 | 169,464 | 173,094 |
| `1_fast`  | 106,673 | 104,066 | 115,640 | 115,060 |
| `1_imask` | 134,131 | 124,706 | 151,428 | 145,165 |
| `0`       | 195,350 | 210,837 | 231,406 | 252,611 |
| `0_fast`  | 146,886 | 165,727 | 166,654 | 189,859 |
| `0_imask` | 185,676 | 204,414 | 214,586 | 241,666 |

- **Mode 2:** the same in both models.
- **Mode 1:** the byte model is faster on this workload (up to 7% fewer
  T-states), except MONO with all-MASK2 sprites, where the pixel model is.
- **Mode 0:** the pixel model is faster (7-12% fewer T-states).
- **A full-screen redraw** (every cell dirty, no sprite) is cheaper in the
  pixel model, which has half / a quarter of the cells: after stage C5,
  722,488 T in `1` pixel and 627,363 T in `0` pixel against 899,888 T in `1`
  and `0` byte (MONO: 819,488 T pixel, 1,130,888 T byte).  C6 part 1 took a
  further 11,600 T off the byte model and Mode 2, 5,975 T off `1` / `1_mono`
  pixel and 3,725 T off `0` pixel, and C6 part 2 added 49 T to every
  configuration: the comparison is unchanged.

### Wall-clock comparison, 2026-06-04 (before the speed campaign)

The measurements that settled the decision, kept as the record of it; the
code they measured has since been rewritten (see above).

#### Method

- **Harness:** each sprite test built with `-DTIME_LIMITED=N` runs exactly N
  `jsp_redraw()` cycles then `di; rst 0` (N ≤ 65535, a uint16 counter; build-time
  `#error` guards larger).
- **Runner:** `tools/cap32-time.sh` runs the `.dsk` headless in cap32 at
  **unlimited speed** (`-O system.limit_speed=0`) with the autocmd
  `run"NAME.` → `CAP32_WAITBREAK` (Z80 breakpoint at addr 0) → `CAP32_EXIT`;
  cap32 stops itself at the `rst 0` and the script prints wall-clock seconds.
- **Boot-free metric:** redraw cost = **t(2000 cycles) − t(1000 cycles)** =
  wall-clock for exactly 1000 redraw cycles, cancelling the constant ~1 s CPC
  boot + one-time background-fill. Wall-clock-on-host proxy (not T-states) — the
  **ratio** is the meaningful figure; ~1–2 % run-to-run noise. Timing runs are
  kept serial (parallel runs contend for CPU and corrupt the numbers).
- **Driver:** `make cpc-perf-matrix [CYCLES=N] [JSP_CELL_MODEL=...]`.

> **Re-measured 2026-06-04** after the bottom-line-artifact fix (`yrot==0`
> `r1` over-render) and the covered-cell perf round (per-cell divide removed).
> Both models got faster; the byte-vs-pixel **ratios** shifted, and Mode 2 is
> **no longer a tie** — see the per-mode summary below.

#### Comparison — byte-cell (A) vs pixel-cell (B), all modes

Boot-free redraw cost (t2000−t1000 = 1000 redraw cycles), same sprite
count/art/motion in both models (same test source built `JSP_CELL_MODEL=byte`
vs `=pixel`); only the cell model differs. Lower = faster; ~1–2 % wall-clock noise.

| Config | Model A (byte) | Model B (pixel) | Faster model |
|--------|---------------:|----------------:|:-------------|
| **Mode 2**        | 5.93 s  | 6.35 s  | **byte** (pixel ≈ 7 % slower) |
| **Mode 2 FAST**   | 5.12 s  | 5.53 s  | **byte** (pixel ≈ 8 % slower) |
| **Mode 1**        | 8.79 s  | 8.19 s  | **pixel** ≈ 7 % faster |
| **Mode 1 MONO**   | 13.89 s | 12.88 s | **pixel** ≈ 7 % faster |
| **Mode 1 FAST**   | 7.76 s  | 6.94 s  | **pixel** ≈ 11 % faster |
| **Mode 0**        | 11.21 s | 9.61 s  | **pixel** ≈ 14 % faster |
| **Mode 0 FAST**   | 10.01 s | 8.19 s  | **pixel** ≈ 18 % faster |

#### Which model is faster in which mode (summary)

| Mode | Faster model | Margin | Why |
|------|--------------|--------|-----|
| **Mode 0** (incl. FAST) | **pixel (B)** | 14–18 % faster | 4× fewer cells → 4× less per-cell overhead |
| **Mode 1** (incl. MONO, FAST) | **pixel (B)** | 7–11 % faster | 2× fewer cells → 2× less per-cell overhead |
| **Mode 2** (incl. FAST) | **byte (A)** | pixel ≈ 7–8 % slower | same 8 px = 1 byte = 1 cell geometry, but the pixel compositor still runs its per-byte-column dispatch loop (once, at COLBYTES==1) — pure overhead the byte single-column core avoids |

#### Reading the result

Model B was faster in every Mode-0/Mode-1 configuration, and the win grew as
the cell count dropped: constant pixel work, so the coarser grid won by paying
per-cell overhead (DTT walk, coverage test, cell→address, scratch seed) 2×/4×
less.  Mode 2 was the exception: the same geometry in both models, but the
pixel compositor ran its per-byte-column loop even for a 1-byte cell.  Stage
C2 of the speed campaign routed pixel Mode 2 through the byte model's paths,
which removed that gap.

---

## 4. Decision

**Pixel-cell (Model B) is the default for all CPC modes**, decided on the
2026-06-04 measurements:

- **Mode 0:** pixel ≈ 14–18 % faster → pixel.
- **Mode 1 (incl. MONO/FAST):** pixel ≈ 7–11 % faster → pixel.
- **Mode 2 (incl. FAST):** byte ≈ 7–8 % faster then, but pixel kept the default
  anyway, for **consistency** (one model across all modes) and tilemap/text
  **fidelity** (1 cell = 8×8 px = one tile/char, like ZX).

After the speed campaign (§3) Mode 2 is the same in both models and Mode 0
still favours the pixel model, but on the sprite benchmark Mode 1 favours the
byte model (full-screen redraws still favour the pixel one).

Output is pixel-identical between the two models in Mode 2.  Byte-cell remains
available in every mode via `JSP_CELL_MODEL=byte` (in Modes 1 and 0 its tiles
are the 8-byte byte-cell tiles, `doc/CPC-ASSETS-FORMAT.md` §0).
