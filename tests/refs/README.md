# Reference screenshots and trails (regression baseline)

Committed references for the JSP test programs: PNG screenshots, all captured
at a **deterministic frame** so they are reproducible, and the per-step hash
trails of the stress scenarios.

## Layout

- `cpc/byte/`     — CPC tests, byte-cell model (`JSP_CELL_MODEL=byte`)
- `cpc/pixel/`    — CPC tests, pixel-cell model (the default), `JSP_CELL_MODEL=pixel`
- `cpc/artifact/` — CPC bottom-line artifact regression (CPCART/1/0/M, see below)
- `cpc/clip/`     — CPC frame clip regression (CPCCLIP0/M, see below)
- `cpc/scrtile/`  — CPC `jsp_draw_screen_tile` regression (CPCST*, see below)
- `cpc/stress/`   — CPC stress scenario trails, one per configuration
  (`<mode>_<cell model>.trail`, see below)
- `zx/`           — ZX Spectrum tests (48K), incl. `test_artifact.png`, and the
  stress trail `test_stress.trail`

What checks each one:

| References                         | Checked by                                    |
|------------------------------------|-----------------------------------------------|
| `zx/*.png`                         | `make zx-tests` (AE, 0 = pass)                |
| `zx/test_stress.trail`             | `make zx-stress`, `make zx-stress-layouts`    |
| `cpc/artifact/`                    | `make cpc-artifact-check` (run by `cpc-tests`) |
| `cpc/clip/`                        | `make cpc-clip-check` (run by `cpc-tests`)    |
| `cpc/scrtile/`                     | `make cpc-scrtile-check` (run by `cpc-tests`) |
| `cpc/stress/`                      | `make cpc-stress`, `make cpc-stress-layouts`  |
| `cpc/byte/`, `cpc/pixel/`          | no target: compare by eye                     |

The CPC `byte/` and `pixel/` images are **pixel-identical per test** (the cell
model is internal) — both are kept to document that parity. CPC files are named
after the AMSDOS run name (CPCSPR2 = Mode 2 sprite, CPCSPR1 = Mode 1, CPCSPR1M =
Mode 1 MONO, CPCSPR0 = Mode 0, CPCSPR2F/0F/1F = FAST, CPCBG/CPCFG/CPCTILE = the
Mode-2 background / foreground / btt-redraw utilities).

## Regenerating

**CPC** (768×540 — cap32's own F3 framebuffer dump = the full CPC raster
*including the border in all directions*, no Xvfb window/letterbox/scaling).
Build the **default** (non-`TIME_LIMITED`) test — it ends in `for(;;)`, a tight
spin that *holds* the rendered frame — and run cap32 at **unlimited speed** so the
slower cell model also reaches the frozen final frame (240 for the animated tests)
within the wait. (Do NOT use a `TIME_LIMITED` build for screenshots: its `rst 0`
is the CPC firmware reset, which blanks the screen to blue.)

```sh
make cpc-run-test TEST=<test> MODE=<mode> SHOT=0 JSP_CELL_MODEL=<byte|pixel>
CAP32_SHOT_OPTS='-O system.limit_speed=0' CAP32_SHOT_WAIT=10 \
  tools/cap32-shot.sh build/<NAME>.dsk <NAME>    # shot.png = the F3 dump
cp shot.png tests/refs/cpc/<model>/<NAME>.png
```

**ZX** (640×512 JNEXT headless dump at frame 300; the tests that animate a
fixed number of steps and then stop are captured later, at their
`ZX_SHOT_FRAMES_<test>` frame in the Makefile; set `f` below to that frame,
and the exit follows it 100 frames later). `make zx-tests` leaves each shot in
`build/<test>.png`:

```sh
t=<test>; f=300    # f = ZX_SHOT_FRAMES_<test> if the Makefile sets one (e.g. 1200)
make build/$t.tap
jnext --headless --machine 48k \
  --load build/$t.tap \
  --delayed-screenshot tests/refs/zx/$t.png --delayed-screenshot-frames $f \
  --delayed-automatic-exit-frames $((f + 100))
```

## Bottom-line artifact regression (`yrot==0`)

`cpc/artifact/` and `zx/test_artifact.png` guard the *"spurious bottom cell-row
when a sprite is cell-aligned vertically"* bug (`lib/{zx,cpc}/jsp_frame.asm`,
`r1 = r0 + (yrot ? rows : rows-1)`). They park **LOAD1** sprites at `ypos % 8 == 0`
over a fully-lit background: pre-fix, the over-render erased a whole cell-row of
background one cell below each sprite (a black gap); a correct frame keeps the
background intact below every sprite.

LOAD (not MASK) sprites are used deliberately — the MASK artifact is only the
single overflow scanline (sub-pixel, position/background/link-order dependent,
*not* a reliable regression), whereas a LOAD sprite's blank pad erases a whole
cell-row, giving a large deterministic diff in every mode.

Regenerate / check (CPC, all 4 modes — `make cpc-artifact-check` prints AE per
mode, 0 = pass):

```sh
make cpc-run-test TEST=artifact MODE=2        # CPCART.dsk  -> cpc/artifact/CPCART.png
make cpc-run-test TEST=artifact MODE=1        # CPCART1.dsk -> CPCART1.png
make cpc-run-test TEST=artifact MODE=0        # CPCART0.dsk -> CPCART0.png
make cpc-run-test TEST=artifact MODE=1_mono   # CPCARTM.dsk -> CPCARTM.png
make cpc-artifact-check                       # build all + screenshot + compare to refs
```

ZX: `make build/test_artifact.tap` then the JNEXT capture above into
`zx/test_artifact.png`.

## Frame clip regression (`#4`)

`cpc/clip/` guards the CPC frame clip shortcut (`lib/cpc/jsp_frame.asm`: a
sprite whose footprint lies wholly inside its clip rect gets a NULL frame clip;
the inside test shifts the byte columns c0/c1 to cells by `JSP_GEOM_CELLSHIFT`).
`tests/cpc/test_cpc_clip.c` draws LOAD1 sprites inside, crossing and outside one
clip rect on a lit background; the screen is the one per-cell clipping gives.
Mode 0 (CPCCLIP0) and Mode 1 MONO (CPCCLIPM), each checked in both cell models
against one ref (the images are identical):

```sh
make cpc-run-test TEST=clip MODE=0        # CPCCLIP0.dsk -> cpc/clip/CPCCLIP0.png
make cpc-run-test TEST=clip MODE=1_mono   # CPCCLIPM.dsk -> cpc/clip/CPCCLIPM.png
make cpc-clip-check                       # build both models + screenshot + compare
```

## Screen tile regression (`cpc/scrtile/`)

`tests/cpc/test_cpc_scrtile.c` draws a checkerboard of an asymmetric tile (a
top bar and a left bar) with the public `jsp_draw_screen_tile`, which the
redraw no longer calls (its background blit is inline), so nothing else runs
it. One ref per configuration of `CPC_SCRTILE_CONFIGS` in the Makefile, named
`CPCST<mode><P|B>` (pixel / byte cell model): Mode 2, 1 and 0 pixel, MONO
pixel and byte.

```sh
make cpc-run-test TEST=scrtile MODE=1 JSP_CELL_MODEL=pixel   # CPCST1P.dsk -> cpc/scrtile/CPCST1P.png
make cpc-scrtile-check                                       # build all + screenshot + compare
```

## Stress scenario (`zx/test_stress.trail`, `zx/test_stress.png`)

`tests/zx/test_stress.c` drives the whole public API from a fixed-seed PRNG and
hashes the display file (plus a guard zone just past the attributes) after every
`jsp_redraw()`. Two references pin it:

- `zx/test_stress.trail` — the hash of every step (`T <step> <hash>`), the final
  `STRESS steps=<n> hash=<hex>` line and `END`, as the program writes them to
  the emulator's magic port. `make zx-stress` compares a fresh run with it and
  names the first step that differs. `make zx-stress-layouts` compares it with
  one run per link layout (the same objects linked at other origins): the trail
  depends neither on where the program is nor on where the interrupts fall.
- `zx/test_stress.png` — the last frame, which shows the final hash; checked by
  `make zx-tests` like every other ZX test.

Both describe what the library renders, so they are regenerated only when a
rendering change is intended, never to make a failing run pass:

```sh
make zx-stress STRESS_UPDATE=1    # rewrites zx/test_stress.trail
```

and the JNEXT capture above with `t=test_stress` for the PNG. Some cells of the
last frame have the FLASH bit set, so the PNG also depends on the capture frame:
take it at exactly `ZX_SHOT_FRAMES_test_stress`. If the scenario gets longer,
raise `ZX_SHOT_FRAMES_test_stress` (at least twice the frame the run ends at)
and `STRESS_MAX_FRAMES` in the Makefile.

## CPC stress scenario (`cpc/stress/*.trail`)

`tests/cpc/test_cpc_stress.c` is the CPC counterpart of the ZX scenario, run
under `z88dk-ticks` (`tools/cpc-stress.sh`) in every configuration (mode token
x cell model, 18 trails). Each trail has the same format as the ZX one.
`make cpc-stress` compares a fresh run of every configuration with its trail
and names the first step that differs (`CONFIGS="2:pixel ..."` runs some only);
`make cpc-stress-layouts` does the same once per link layout. As on the ZX, a
trail is rewritten only when a rendering change is intended:

```sh
make cpc-stress STRESS_UPDATE=1    # rewrites cpc/stress/*.trail (CONFIGS= to restrict)
```
