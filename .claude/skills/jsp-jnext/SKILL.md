---
name: jsp-jnext
description: JSP's own jnext workflow for the ZX build — the Makefile targets that run jnext (zx-tests, zx-stress, zx-profile, zx-bench-profile, zx-run-jnext), headless screenshots of JSP test taps, and the T-state profile joined to the JSP map. Use with the generic jnext-emulation skill when building, screenshotting, profiling or verifying a JSP ZX tap.
---

# jnext in JSP

The generic jnext reference (options, boot frame floors, the exit bound,
SD cards, debugger scripts) is the user-level **`jnext-emulation`** skill
and the official manual it points to. This skill holds only what is
specific to JSP.

## Makefile targets

The Makefile runs the installed `jnext` with `--machine 48k`. Every JSP
ZX build is 48K: always pass `--machine 48k` by hand too.

- `make zx-tests` / `make zx-stress` / `make zx-stress-layouts` — headless
  regression runs (see CLAUDE.md).
- `make zx-run-jnext` — GUI run of `build/main.tap`.
- `make zx-profile` — headless profile of `build/main.tap`, prints the
  hottest functions.
- `make zx-bench-profile [MASK2=1]` — T-state profile of the benchmark's
  sprite phase (the figures in `doc/SPEED-OPTIMIZATION.md`).
- `JNEXT_SD=/path/card.img` mounts another SD card. **Parallel runs need
  one card each**: two jnext on one card collide and give spurious
  "MISSING screenshot" / "no trail" failures that look like code bugs.

## Screenshot a test tap

```bash
make build/test_sprite_move.tap
jnext --headless --machine 48k \
  --load build/test_sprite_move.tap \
  --delayed-screenshot /tmp/move.png --delayed-screenshot-frames 400 \
  --delayed-automatic-exit-frames 450
# then read /tmp/move.png
```

To study an animation or a slow redraw, capture a sweep of frame counts
(for example 165, 200, 300, 400) in separate runs.

## Profile joined to the JSP map

`--profile` writes a per-address T-state histogram; join its logical-address
column against a z88dk map with the bundled tool to get a per-function
heatmap:

```bash
make build          # build/main.tap + build/main.map
jnext --headless --machine 48k --load build/main.tap \
  --profile --profile-output /tmp/jsp_profile.dat \
  --delayed-automatic-exit 8
tools/get-function-heatmap.pl -m build/main.map < /tmp/jsp_profile.dat | head -20
```

- The histogram covers the whole run (boot, load and program): let the
  program reach the code path you care about before the exit.
- The tool keeps `type=addr` symbols in `code*` sections; T-states below the
  first code label (ROM, CRT0) are reported on stderr as `# skipped …`,
  which is normal.
- Test taps get their map alongside the tap.
