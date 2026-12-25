# JSP top-level Makefile.
#
# Deliberately small, curated target set (see `make` / `make help`):
#   help                     this list
#   default                  incremental ZX build (build/main)
#   build / build-zx         clean ZX rebuild -> build/main.tap  (build is an alias)
#   clean                    remove build/ + per-source intermediates
#   zx-run / zx-run-jnext    launch build/main.tap in FUSE / JNEXT
#   zx-profile               headless T-state heatmap of build/main.tap
#   zx-tests                 build every ZX test + run the ZX regressions
#   zx-run-test  TEST=…      build + launch one ZX test in FUSE
#   zx-stress                stress scenario: per-step display hashes vs the baseline trail
#   zx-stress-layouts        the same, once per link layout (library tables across page boundaries)
#   zx-bench[-mask2]         JSP redraw benchmarks (headless JNEXT)
#   zx-bench-sp1[-mask2]     SP1 comparison benchmarks
#   zx-bench[-sp1]-profile   T-state profile of a benchmark's sprite phase
#   zx-bench-enter           exact T-states of a full-screen enter (clear_rect, tile_put, redraw)
#   zx-demos                 build the four showcase demos (most sprites at 50/25 fps)
#   zx-run-demo  DEMO=…      build + launch one showcase demo in FUSE
#   zx-demos-max[-sp1]       measure the sprite counts the showcase demos can hold (JSP / SP1)
#   cpc-tests                build every CPC test + run the CPC regressions
#   cpc-run-test TEST=… [MODE=…]   build + screenshot ONE CPC test
#   cpc-bench-profile / cpc-bench-all   CPC benchmark T-states + profile under z88dk-ticks
#   cpc-bench-enter          CPC full-screen enter T-states under z88dk-ticks
#   cpc-stress[-layouts]     CPC stress scenario under z88dk-ticks, per-step hashes vs the baseline trails
#   cpc-oracle[-mutants]     CPC differential old-vs-new oracle under z88dk-ticks (+ its planted-bug check)
#   cpc-pens-check           CPC MONO sprites in pens 1-3, every pixel vs a model, under z88dk-ticks
#
# The whole CPC mode matrix is collapsed into cpc-run-test (parametrised by
# TEST + MODE) and cpc-tests; per-mode lookup tables drive it (see "CPC matrix"
# below).  Five further CPC maintenance/measurement targets (cpc-artifact-check,
# cpc-clip-check, cpc-scrtile-check, cpc-perf-matrix, cpc-cell-model-archive)
# round out the set.
# All artifacts land in build/ (see `clean`).

ZCC		= zcc +zx -compiler=sdcc
CFLAGS		= -vn -SO3 --opt-code-size --max-allocs-per-node200000 --list -s --c-code-in-asm -I$(INCLUDE_DIR)
LDFLAGS		= -lndos -m

BIN		= main
FUSE		= fuse

# All final build artifacts (ZX main.tap, CPC .dsk + named binaries, test taps,
# host unit-test binaries, emulator screenshots) are emitted into $(BUILD_DIR).
# Per-source z88dk intermediates (.o/.lis/.lst/.sym/.map) stay beside sources.
BUILD_DIR	= build
# Order-only stamp ensuring $(BUILD_DIR) exists (a target literally named `build`
# would collide with the phony `build` target, so we depend on a file inside it).
BUILD_STAMP	= $(BUILD_DIR)/.stamp
TAP		= $(BUILD_DIR)/$(BIN).tap

# Headless cap32 screenshots land in $(BUILD_DIR) too (cap32-shot.sh honours
# CAP32_SHOT_OUT; exported so every cpc screenshot recipe inherits it).
export CAP32_SHOT_OUT = $(CURDIR)/$(BUILD_DIR)/shot.png

# JNEXT emulator: the installed jnext, which uses its own SD card. Set JNEXT_SD
# to mount another card (parallel runs need one card each).
JNEXT		?= jnext
JNEXT_SD	?=
JNEXT_SDARG	= $(if $(JNEXT_SD),--sdcard $(JNEXT_SD))
JNEXT_MACHINE	= 48k
JNEXT_HEATMAP	= tools/get-function-heatmap.pl

# CPU T-state profiler tunables (override on the command line)
PROFILE_DAT	= /tmp/$(BIN)_profile.dat
PROFILE_EXIT	= 8
PROFILE_TOP	= 25

INCLUDE_DIR	= include

# Platform selection: compile lib/ (platform-independent) plus the platform
# layer in lib/$(JSP_TARGET)/.  Defaults to the ZX target.
JSP_TARGET	?= zx
PLATDIR		= lib/$(JSP_TARGET)

C_SRCS		= $(wildcard lib/*.c) $(wildcard $(PLATDIR)/*.c) $(wildcard *.c)
ASM_SRCS	= $(wildcard lib/*.asm) $(wildcard $(PLATDIR)/*.asm) $(wildcard *.asm)
C_OBJS		= $(C_SRCS:.c=.o)
ASM_OBJS	= $(ASM_SRCS:.asm=.o)

# sprite pixel data referenced by the main.c test harness; these .asm files live
# under tests/ (generated from PNGs), not picked up by the wildcards above.
BIN_ASSET_ASMS	= tests/test_sprite_mask2.asm tests/test_sprite_load1.asm
BIN_ASSET_OBJS	= $(BIN_ASSET_ASMS:.asm=.o)

.SILENT:
MAKEFLAGS 	+= --no-print-directory -j4

.PHONY: help default build build-zx clean zx-run zx-run-jnext zx-profile zx-stress zx-stress-layouts \
	zx-tests zx-run-test zx-bench zx-bench-mask2 zx-bench-sp1 zx-bench-sp1-mask2 \
	zx-bench-profile zx-bench-sp1-profile zx-bench-enter zx-rect-equiv zx-demos zx-run-demo zx-demos-max zx-demos-max-sp1 \
	cpc-tests cpc-run-test cpc-artifact-check cpc-clip-check cpc-scrtile-check cpc-perf-matrix cpc-cell-model-archive \
	cpc-bench-profile cpc-bench-all cpc-bench-enter cpc-rect-equiv cpc-rect-equiv-one cpc-stress cpc-stress-one cpc-stress-layouts \
	cpc-oracle cpc-oracle-mutants cpc-pens-check

## Self-documenting help — `make` with no target lists every target that has a
## `#` comment on the line immediately above it (names print in bold red).
.DEFAULT_GOAL := help

# Show this help
help:
	@if [ -t 1 ] && [ -z "$$NO_COLOR" ]; then c='\033[1;31m'; r='\033[0m'; else c=; r=; fi; \
	awk -v c="$$c" -v r="$$r" 'BEGIN { FS = ":"; n = 0; w = 0 } \
		/^# / { desc = substr($$0, 3); next } \
		/^[a-zA-Z0-9][a-zA-Z0-9_.-]*:($$|[^=])/ { \
			if (desc != "") { name[n] = $$1; text[n] = desc; \
				if (length($$1) > w) w = length($$1); n++; desc = "" } \
			next \
		} \
		{ desc = "" } \
		END { for (i = 0; i < n; i++) \
			printf "  %s%-*s%s  %s\n", c, w, name[i], r, text[i] }' $(MAKEFILE_LIST)

## generic rules

# Create the build output directory (order-only prerequisite for artifact targets).
$(BUILD_STAMP):
	mkdir -p $(BUILD_DIR)
	touch $@

%.o: %.c
	echo Compiling $*.c...
	$(ZCC) $(CFLAGS) -c $*.c

%.o: %.asm
	echo Assembling $*.asm...
	$(ZCC) $(CFLAGS) -c $*.asm

## ============================================================================
## ZX build
## ============================================================================

# Incremental ZX build (build/main)
default: $(BUILD_DIR)/$(BIN)

# Clean ZX rebuild — produces build/main.tap
build-zx:
	$(MAKE) clean
	$(MAKE) $(TAP)
	echo Build successful

# Alias for build-zx
build: build-zx

# Remove all build artifacts (build/) plus per-source z88dk intermediates
clean:
	echo Cleaning up...
	# All final artifacts live in $(BUILD_DIR) — one recursive rm does it.
	-rm -rf $(BUILD_DIR) 2>/dev/null
	# Per-source z88dk intermediates are kept beside their sources; clean them too.
	-rm -f *.{map,lst,o,lis,sym,bin,c.asm} 2>/dev/null
	-rm -f lib/*.{map,lst,o,lis,sym,bin} 2>/dev/null
	-rm -f lib/zx/*.{map,lst,o,lis,sym,bin} lib/cpc/*.{map,lst,o,lis,sym,bin} 2>/dev/null
	-rm -f $(TESTS_DIR)/*.{map,lst,o,lis,sym,bin} 2>/dev/null
	-rm -f $(ZXTEST_DIR)/*.{map,lst,o,lis,sym,bin} $(CPCTEST_DIR)/*.{map,lst,o,lis,sym,bin} 2>/dev/null
	-rm -f $(DEMO_DIR)/*.{map,lst,o,lis,sym,bin} 2>/dev/null

$(BUILD_DIR)/$(BIN): $(ASM_OBJS) $(C_OBJS) $(BIN_ASSET_OBJS) | $(BUILD_STAMP)
	echo Linking $@...
	$(ZCC) $(LDFLAGS) $(ASM_OBJS) $(C_OBJS) $(BIN_ASSET_OBJS) -o $(BUILD_DIR)/$(BIN) -create-app
	echo Created $(TAP)

$(TAP): $(BUILD_DIR)/$(BIN)

# Launch build/main.tap in the FUSE emulator
zx-run: $(TAP)
	$(FUSE) $(TAP)

# Launch build/main.tap in the JNEXT emulator (GUI)
zx-run-jnext: $(TAP)
	$(JNEXT) --machine $(JNEXT_MACHINE) $(JNEXT_SDARG) $(TAP)

# Profile build/main.tap headless and print the hottest functions (T-state heatmap)
zx-profile: $(TAP)
	echo Profiling $(TAP) for $(PROFILE_EXIT)s...
	$(JNEXT) --headless --machine $(JNEXT_MACHINE) $(JNEXT_SDARG) \
		--load $(TAP) --profile --profile-output $(PROFILE_DAT) \
		--delayed-automatic-exit $(PROFILE_EXIT) >/dev/null 2>&1
	echo "Top $(PROFILE_TOP) functions by T-states:"
	$(JNEXT_HEATMAP) -m $(BUILD_DIR)/$(BIN).map < $(PROFILE_DAT) 2>/dev/null | head -$(PROFILE_TOP)

## ============================================================================
## ZX tests + benchmarks
## ============================================================================

TESTS_DIR	= tests
ZXTEST_DIR	= tests/zx
CPCTEST_DIR	= tests/cpc
LIB_SRCS	= $(wildcard lib/*.c) $(wildcard lib/*.asm) \
		  $(wildcard $(PLATDIR)/*.c) $(wildcard $(PLATDIR)/*.asm)

SPRITE_MASK2_ASM    = $(TESTS_DIR)/test_sprite_mask2.asm
SPRITE_LOAD1_ASM    = $(TESTS_DIR)/test_sprite_load1.asm
SPRITE_MASK2_M1_ASM = $(TESTS_DIR)/test_sprite_mask2_m1.asm
SPRITE_LOAD1_M1_ASM = $(TESTS_DIR)/test_sprite_load1_m1.asm
SPRITE_MASK2_M0_ASM = $(TESTS_DIR)/test_sprite_mask2_m0.asm
SPRITE_LOAD1_M0_ASM = $(TESTS_DIR)/test_sprite_load1_m0.asm
# Implicit-mask balls (graph-only, pen 0 transparent; CPC _IMASK modes).
SPRITE_IMASK_M1_ASM = $(TESTS_DIR)/test_sprite_imask_m1.asm
SPRITE_IMASK_M0_ASM = $(TESTS_DIR)/test_sprite_imask_m0.asm
# Multicolour balls (4 pens Mode 1 / many pens Mode 0): pixels + emitted palette.
BALL_M1_ASM         = $(TESTS_DIR)/test_ball_m1.asm
BALL_M0_ASM         = $(TESTS_DIR)/test_ball_m0.asm

TESTS		= test_dtt test_btt_contents test_btt_redraw test_sprite_draw \
		  test_sprite_move test_pool_and_colour test_tiles_and_print \
		  test_foreground_tiles test_redraw_bench test_clear_rect_tiles \
		  test_registry_limit
TEST_TAPS	= $(TESTS:%=$(BUILD_DIR)/%.tap)

## ZX regression set: every test that has a committed reference screenshot in
## tests/refs/zx/.  test_artifact (the bottom-line over-render guard) is built
## by its own prereq rule below and is not part of the FUSE-runnable TESTS list.
ZXTEST_REFS	= tests/refs/zx
ZX_REGRESSION	= $(TESTS) test_artifact test_aligned_attr test_sprite_clip test_attr_bounds \
		  test_stress
ZX_REGRESSION_TAPS = $(ZX_REGRESSION:%=$(BUILD_DIR)/%.tap)
# deterministic capture frame (matches how the refs were generated)
ZX_SHOT_FRAMES	?= 300
# tests that animate a fixed number of steps and then stop: captured well after
# the stop (about twice the frames they need today), so the screen depends only
# on what is drawn, not on redraw speed
ZX_SHOT_FRAMES_test_sprite_move      = 1200
ZX_SHOT_FRAMES_test_pool_and_colour  = 1200
ZX_SHOT_FRAMES_test_foreground_tiles = 1200
# the bench's sprites stop after phase B (about frame 4500); before that the
# screen is phase A's blank full redraws
ZX_SHOT_FRAMES_test_redraw_bench     = 9000
# the stress scenario ends at about frame 16800 (18500 at most: its per-step
# delay depends on where it is linked); its last frame shows the final hash, so
# this one screenshot stands for the whole run
ZX_SHOT_FRAMES_test_stress           = 37000

## NOTE: --delayed-screenshot-frames and --delayed-automatic-exit-frames are both
## EMULATED frames; the exit must outlast the capture frame, else no PNG is written:
## the old shot is removed first so a missing capture fails instead of comparing a
## stale PNG.
# Build every ZX test + run each headless in JNEXT, diff vs reference screenshots (AE; 0 = pass)
zx-tests: $(ZX_REGRESSION_TAPS)
	@echo "== ZX regression — frame $(ZX_SHOT_FRAMES) screenshot (or per-test), AE vs $(ZXTEST_REFS) (0 = pass) =="
	@fail=0; for tf in $(foreach t,$(ZX_REGRESSION),$(t):$(or $(ZX_SHOT_FRAMES_$(t)),$(ZX_SHOT_FRAMES))); do \
		t=$${tf%:*}; f=$${tf#*:}; \
		rm -f $(BUILD_DIR)/$$t.png; \
		$(JNEXT) --headless --machine $(JNEXT_MACHINE) $(JNEXT_SDARG) \
			--load $(BUILD_DIR)/$$t.tap \
			--delayed-screenshot $(BUILD_DIR)/$$t.png \
			--delayed-screenshot-frames $$f \
			--delayed-automatic-exit-frames $$((f + 100)) >/dev/null 2>&1; \
		ref="$(ZXTEST_REFS)/$$t.png"; \
		if [ -f $(BUILD_DIR)/$$t.png ] && [ -f "$$ref" ]; then \
			ae=$$(magick compare -metric AE "$$ref" $(BUILD_DIR)/$$t.png null: 2>&1); \
			printf "  %-22s AE=%s\n" "$$t" "$$ae"; \
			[ "$${ae%% *}" = "0" ] || fail=1; \
		else printf "  %-22s MISSING (shot or ref)\n" "$$t"; fail=1; fi; \
	done; \
	if [ $$fail -eq 0 ]; then echo "ZX regression: all pass"; \
	else echo "ZX regression: FAILURES"; exit 1; fi
	@echo "== ZX: jsp_clear_rect / jsp_tile_put equivalence =="
	@$(MAKE) zx-rect-equiv

## Pattern rule: compile test + all lib sources in one zcc invocation
$(BUILD_DIR)/%.tap: $(ZXTEST_DIR)/%.c $(LIB_SRCS) | $(BUILD_STAMP)
	echo Building $@...
	$(ZCC) $(CFLAGS) $(LDFLAGS) $^ -o $(@:.tap=.bin) -create-app

## Extra sprite-data prerequisites for tests that use sprites
$(BUILD_DIR)/test_sprite_draw.tap: $(SPRITE_MASK2_ASM)
$(BUILD_DIR)/test_sprite_move.tap: $(SPRITE_MASK2_ASM) $(SPRITE_LOAD1_ASM)
$(BUILD_DIR)/test_pool_and_colour.tap: $(SPRITE_MASK2_ASM)
$(BUILD_DIR)/test_foreground_tiles.tap: $(SPRITE_MASK2_ASM)
$(BUILD_DIR)/test_redraw_bench.tap: $(SPRITE_MASK2_ASM) $(SPRITE_LOAD1_ASM)
$(BUILD_DIR)/test_artifact.tap: $(SPRITE_LOAD1_ASM)		# bottom-line artifact regression
$(BUILD_DIR)/test_registry_limit.tap: $(SPRITE_MASK2_ASM)
## test_registry_limit runs with a registry larger than the default 16
$(BUILD_DIR)/test_registry_limit.tap: CFLAGS += -DJSP_SPRITE_REGISTRY_SIZE=20
$(BUILD_DIR)/test_aligned_attr.tap: $(SPRITE_MASK2_ASM)	# aligned sprite: row below keeps its attribute
$(BUILD_DIR)/test_sprite_clip.tap: $(SPRITE_MASK2_ASM)	# sprites inside / crossing / outside a clip rect

# Build + launch one ZX test in FUSE (usage: make zx-run-test TEST=test_dtt)
zx-run-test: $(BUILD_DIR)/$(TEST).tap
	fuse $(BUILD_DIR)/$(TEST).tap

## ---- stress scenario (tests/zx/test_stress.c) --------------------------------
## Built from per-source objects kept in build/stress/, not by the pattern rule
## above (which recompiles the whole library in one zcc run, about 40 s): after
## an edit only the changed sources are rebuilt, so `make zx-stress` fits an
## edit-test loop.  The library objects take the same CFLAGS as everywhere else.
## The scenario itself is compiled without --max-allocs-per-node: at the 200000
## of CFLAGS sdcc spends two minutes on it, for code whose speed does not matter.
STRESS_DIR	= $(BUILD_DIR)/stress
STRESS_LIB_SRCS	= $(LIB_SRCS) $(SPRITE_MASK2_ASM) $(SPRITE_LOAD1_ASM)
STRESS_LIB_OBJS	= $(patsubst %,$(STRESS_DIR)/%.o,$(basename $(STRESS_LIB_SRCS)))
STRESS_CFLAGS	= $(filter-out --max-allocs-per-node%,$(CFLAGS))
STRESS_HDRS	= $(wildcard $(INCLUDE_DIR)/*.h)

$(STRESS_DIR)/%.o: %.c $(STRESS_HDRS)
	mkdir -p $(@D)
	echo Compiling $<...
	$(ZCC) $(CFLAGS) -c $< -o $@

$(STRESS_DIR)/%.o: %.asm
	mkdir -p $(@D)
	echo Assembling $<...
	$(ZCC) $(CFLAGS) -c $< -o $@

## two builds of the scenario: plain (the screenshot regression of zx-tests) and
## with the per-step trail on the magic port (zx-stress)
$(STRESS_DIR)/test_stress.o: $(ZXTEST_DIR)/test_stress.c $(STRESS_HDRS)
	mkdir -p $(@D)
	echo Compiling $<...
	$(ZCC) $(STRESS_CFLAGS) -c $< -o $@

$(STRESS_DIR)/test_stress_trail.o: $(ZXTEST_DIR)/test_stress.c $(STRESS_HDRS)
	mkdir -p $(@D)
	echo Compiling $< with the trail...
	$(ZCC) $(STRESS_CFLAGS) -DSTRESS_TRAIL -c $< -o $@

$(BUILD_DIR)/test_stress.tap $(BUILD_DIR)/test_stress_trail.tap: $(BUILD_DIR)/%.tap: $(STRESS_DIR)/%.o $(STRESS_LIB_OBJS)
	echo Linking $@...
	$(ZCC) $(LDFLAGS) $^ -o $(@:.tap=.bin) -create-app

## The trail: one "T <step> <hash>" line per step, then "STRESS steps=<n>
## hash=<hash>" and "END".  tools/zx-stress.jds ends the run at END; the frame
## bound only stops a run that never gets there (the trail then has no END).
## --silent: jnext skips the sound synthesis, which makes the run a third shorter.
STRESS_REF	= $(ZXTEST_REFS)/test_stress.trail
STRESS_TRAIL	= $(BUILD_DIR)/test_stress.trail
STRESS_MAX_FRAMES = 40000
STRESS_UPDATE	?=

## $(call STRESS_RUN,<tap>,<map>,<out>): shell commands that run a trail build of
## the scenario; the trail goes to <out>.trail, the exit status of jnext to $$rc
define STRESS_RUN
$(JNEXT) --headless --silent --machine $(JNEXT_MACHINE) $(JNEXT_SDARG) \
	--load $(1) --map $(2) --script tools/zx-stress.jds \
	--magic-port 0x00FF --magic-port-mode ascii \
	--log-file $(3).log \
	--delayed-automatic-exit-frames $(STRESS_MAX_FRAMES) </dev/null >/dev/null 2>$(3).err; \
rc=$$?; \
grep -a -x -E 'T [0-9]+ [0-9A-F]{8}|STRESS steps=[0-9]+ hash=[0-9A-F]{8}|END' $(3).err > $(3).trail
endef

## $(call STRESS_WHY,<out>): shell commands that set $$why to what is wrong with
## <out>.trail, which is not the baseline.  No step at all and an exit status
## that is neither the script's (0) nor the frame bound's (3): jnext did not run.
define STRESS_WHY
if ! grep -q '^T ' $(1).trail && [ $$rc -ne 0 ] && [ $$rc -ne 3 ]; then \
	why="the emulator produced no trail (jnext exit status $$rc)"; \
else \
	k=$$(diff $(STRESS_REF) $(1).trail | awk '/^[<>] T /{ print $$3; exit }'); \
	why="first differing step $${k:-none}"; \
	grep -q -x END $(1).trail || why="$$why (the run did not reach END; jnext exit status $$rc)"; \
fi
endef

# Build + run the stress scenario headless, compare its per-step display hashes with the baseline trail (STRESS_UPDATE=1: rewrite the baseline)
zx-stress: $(BUILD_DIR)/test_stress_trail.tap
	$(call STRESS_RUN,$<,$(BUILD_DIR)/test_stress_trail.map,$(BUILD_DIR)/test_stress); \
	if [ -n "$(STRESS_UPDATE)" ]; then \
		grep -q -x END $(STRESS_TRAIL) || { echo "STRESS: FAIL - baseline not updated (the run did not reach END; jnext exit status $$rc)"; exit 1; }; \
		cp $(STRESS_TRAIL) $(STRESS_REF); \
		sed -n 's/^STRESS steps=\(.*\) hash=\(.*\)$$/STRESS: baseline updated (\1 steps, hash \2)/p' $(STRESS_TRAIL); \
	elif [ ! -f $(STRESS_REF) ]; then \
		echo "STRESS: FAIL - no baseline trail $(STRESS_REF) (make zx-stress STRESS_UPDATE=1 writes it)"; exit 1; \
	elif cmp -s $(STRESS_REF) $(STRESS_TRAIL) && grep -q -x END $(STRESS_TRAIL); then \
		sed -n 's/^STRESS steps=\(.*\) hash=\(.*\)$$/STRESS: PASS (\1 steps, hash \2)/p' $(STRESS_TRAIL); \
	else \
		$(call STRESS_WHY,$(BUILD_DIR)/test_stress); \
		echo "STRESS: FAIL - $$why"; exit 1; \
	fi

## Link layouts.  The scenario lays out by hand, across page boundaries, the
## data it hands to the library; where the library's own data falls is up to
## the linker.  Here the same objects are linked again at other origins, chosen
## by tools/zx-stress-layouts.pl from the map of the normal build so that every
## table, buffer and 16-bit variable of the library lies across a page boundary
## (a table: at every byte offset of an entry), and the scenario is run once
## per origin.  Every trail must be the baseline: the hashes do not depend on
## where the program is.  The frame interrupts fall elsewhere in every run too
## (link_delay() in the test).  About 50 runs; the first that differs ends the
## sweep.
STRESS_LAYOUT	= $(STRESS_DIR)/layout
STRESS_LAYOUTS	?=

# Run the stress scenario once per link layout (the same objects at other origins: every table of the library across a page boundary), each trail vs the baseline (STRESS_LAYOUTS="<shift> ...": those origins only)
zx-stress-layouts: $(BUILD_DIR)/test_stress_trail.tap
	[ -f $(STRESS_REF) ] || { echo "STRESS LAYOUTS: FAIL - no baseline trail $(STRESS_REF) (make zx-stress STRESS_UPDATE=1 writes it)"; exit 1; }; \
	perl tools/zx-stress-layouts.pl $(BUILD_DIR)/test_stress_trail.map $(STRESS_LAYOUTS) > $(STRESS_LAYOUT).list \
		|| { echo "STRESS LAYOUTS: FAIL - no layout list"; exit 1; }; \
	n=0; while read -r shift org what <&3; do \
		$(ZCC) $(LDFLAGS) -zorg=$$org $(STRESS_DIR)/test_stress_trail.o $(STRESS_LIB_OBJS) -o $(STRESS_LAYOUT).bin -create-app </dev/null \
			&& perl tools/zx-stress-layouts.pl --check $(STRESS_LAYOUT).map $$what \
			|| { echo "STRESS LAYOUTS: FAIL - layout +$$shift ($$what) could not be built"; exit 1; }; \
		$(call STRESS_RUN,$(STRESS_LAYOUT).tap,$(STRESS_LAYOUT).map,$(STRESS_LAYOUT)); \
		if ! cmp -s $(STRESS_REF) $(STRESS_LAYOUT).trail; then \
			$(call STRESS_WHY,$(STRESS_LAYOUT)); \
			echo "STRESS LAYOUTS: FAIL - layout +$$shift ($$what): $$why"; exit 1; \
		fi; \
		printf "  +%-3s  %s\n" "$$shift" "$$what"; \
		n=$$((n + 1)); \
	done 3< $(STRESS_LAYOUT).list; \
	sed -n 's/^STRESS steps=\(.*\) hash=\(.*\)$$/STRESS LAYOUTS: PASS ('$$n' layouts, \1 steps, hash \2)/p' $(STRESS_REF)

# Build + run the JSP redraw benchmark headless in JNEXT
zx-bench: $(BUILD_DIR)/test_redraw_bench.tap
	$(JNEXT) --headless --machine $(JNEXT_MACHINE) $(JNEXT_SDARG) \
		--load $< --magic-port 0x00FF --magic-port-mode ascii \
		--delayed-automatic-exit 300 2>&1 | grep -E '^(A0?=|B=|END)'

# Run the JSP redraw benchmark with an all-MASK2 sprite workload
zx-bench-mask2: $(SPRITE_MASK2_ASM) | $(BUILD_STAMP)
	echo Building all-MASK2 JSP benchmark...
	$(ZCC) $(CFLAGS) $(LDFLAGS) -DBENCH_ALL_MASK2 \
		$(ZXTEST_DIR)/test_redraw_bench.c $(LIB_SRCS) $(SPRITE_MASK2_ASM) \
		-o $(BUILD_DIR)/test_redraw_bench_mask2.bin -create-app
	$(JNEXT) --headless --machine $(JNEXT_MACHINE) $(JNEXT_SDARG) \
		--load $(BUILD_DIR)/test_redraw_bench_mask2.tap \
		--magic-port 0x00FF --magic-port-mode ascii \
		--delayed-automatic-exit 300 2>&1 | grep -E '^(A0?=|B=|END)'

## SP1 benchmark — standalone SP1 program, built with the z88dk new C library
## (-clib=sdcc_iy): sdcc keeps IX as its frame pointer and SP1's asm uses IY
## instead of IX, so it does not corrupt C frames.  No JSP sources.
$(BUILD_DIR)/bench_sp1.tap: $(ZXTEST_DIR)/bench_sp1.c | $(BUILD_STAMP)
	echo Building $@...
	$(ZCC) -vn -SO3 --max-allocs-per-node200000 -startup=31 -clib=sdcc_iy -m \
		$< -o $(@:.tap=.bin) -create-app

# Build + run the SP1 redraw benchmark headless (JSP-vs-SP1 comparison)
zx-bench-sp1: $(BUILD_DIR)/bench_sp1.tap
	$(JNEXT) --headless --machine $(JNEXT_MACHINE) $(JNEXT_SDARG) \
		--load $< --magic-port 0x00FF --magic-port-mode ascii \
		--delayed-automatic-exit 600 2>&1 | grep -E '^(A0?=|B=|END)'

# Run the SP1 redraw benchmark with an all-MASK2 sprite workload
zx-bench-sp1-mask2: | $(BUILD_STAMP)
	echo Building all-MASK2 SP1 benchmark...
	$(ZCC) -vn -SO3 --max-allocs-per-node200000 -startup=31 -clib=sdcc_iy -m \
		-DBENCH_ALL_MASK2 $(ZXTEST_DIR)/bench_sp1.c \
		-o $(BUILD_DIR)/bench_sp1_mask2.bin -create-app
	$(JNEXT) --headless --machine $(JNEXT_MACHINE) $(JNEXT_SDARG) \
		--load $(BUILD_DIR)/bench_sp1_mask2.tap \
		--magic-port 0x00FF --magic-port-mode ascii \
		--delayed-automatic-exit 600 2>&1 | grep -E '^(A0?=|B=|END)'

## Benchmark T-state profiles (doc/SPEED-OPTIMIZATION.md): a -DBENCH_PROF build
## runs only the benchmark's sprite phase, with interrupts disabled.
## tools/zx-bench-profile.jds prints the exact T-states per iteration, then
## tools/zx-profile-report.pl prints where they went (per iteration).
## MASK2=1 selects the all-MASK2 workload; PROF_OPTS=-l adds the per-label table.
PROF_ITERATIONS	= 1000
PROF_OPTS	?=
PROF_DEFS	= -DBENCH_PROF $(if $(MASK2),-DBENCH_ALL_MASK2)
define prof_run
	$(JNEXT) --headless --machine $(JNEXT_MACHINE) $(JNEXT_SDARG) \
		--load $(BUILD_DIR)/$(1).tap --map $(BUILD_DIR)/$(1).map \
		--script tools/zx-bench-profile.jds \
		--profile --profile-output $(BUILD_DIR)/$(1).prof \
		--delayed-automatic-exit-frames 20000 2>&1 | grep -o 'PROF .*'
	tools/zx-profile-report.pl -m $(BUILD_DIR)/$(1).map -d $(PROF_ITERATIONS) $(PROF_OPTS) \
		< $(BUILD_DIR)/$(1).prof
endef

# T-state profile of the JSP benchmark's sprite phase (MASK2=1: all-MASK2 sprites)
zx-bench-profile: $(SPRITE_MASK2_ASM) $(SPRITE_LOAD1_ASM) | $(BUILD_STAMP)
	echo Building JSP benchmark profile build...
	$(ZCC) $(CFLAGS) $(LDFLAGS) $(PROF_DEFS) \
		$(ZXTEST_DIR)/test_redraw_bench.c $(LIB_SRCS) $(SPRITE_MASK2_ASM) $(SPRITE_LOAD1_ASM) \
		-o $(BUILD_DIR)/prof_jsp.bin -create-app
	$(call prof_run,prof_jsp)

# jsp_clear_rect / jsp_tile_put / jsp_draw_background_tile vs the former per-cell C (tables + screen), headless JNEXT
zx-rect-equiv: $(BUILD_DIR)/test_rect_equiv.tap
	r=$$($(JNEXT) --headless --machine $(JNEXT_MACHINE) $(JNEXT_SDARG) \
		--load $< --map $(BUILD_DIR)/test_rect_equiv.map --script tools/zx-rect-equiv.jds \
		--magic-port 0x00FF --magic-port-mode ascii \
		--delayed-automatic-exit-frames 30000 2>&1 | grep -a '^RECTEQ'); \
	echo "  ZX: $${r:-RECTEQ FAIL no result}"; \
	case "$$r" in "RECTEQ PASS"*) ;; *) exit 1;; esac

$(BUILD_DIR)/test_rect_equiv.tap: $(TESTS_DIR)/test_rect_equiv.c $(LIB_SRCS) | $(BUILD_STAMP)
	echo Building $@...
	$(ZCC) $(CFLAGS) $(LDFLAGS) $^ -o $(@:.tap=.bin) -create-app

# Exact T-states of a full-screen enter: jsp_clear_rect, jsp_tile_put per cell, jsp_redraw
zx-bench-enter: $(BUILD_DIR)/bench_enter.tap
	$(JNEXT) --headless --machine $(JNEXT_MACHINE) $(JNEXT_SDARG) \
		--load $< --map $(BUILD_DIR)/bench_enter.map \
		--script tools/zx-bench-enter.jds \
		--delayed-automatic-exit-frames 3000 2>&1 | grep -o 'ENTER .*'

# T-state profile of the SP1 benchmark's sprite phase (MASK2=1: all-MASK2 sprites)
zx-bench-sp1-profile: | $(BUILD_STAMP)
	echo Building SP1 benchmark profile build...
	$(ZCC) -vn -SO3 --max-allocs-per-node200000 -startup=31 -clib=sdcc_iy -m \
		$(PROF_DEFS) $(ZXTEST_DIR)/bench_sp1.c \
		-o $(BUILD_DIR)/prof_sp1.bin -create-app
	$(call prof_run,prof_sp1)

## ============================================================================
## ZX showcase demos (doc/SPEED-OPTIMIZATION.md): the most 16x16 sprites, all
## moving, that hold the frame rate.  One source, four builds: MASK2 or LOAD1
## sprites, at 50 or 25 fps.
## ============================================================================

DEMO_DIR	= demos/zx
DEMO_SRC	= $(DEMO_DIR)/demo_sprites.c
DEMOS		= mask2_50 mask2_25 load1_50 load1_25
DEMO		?= mask2_50
## Sprites in each demo: the most that never miss a frame, as measured by
## `make zx-demos-max` (which fails when one of these no longer matches).
DEMO_N_mask2_50	= 3
DEMO_N_mask2_25	= 7
DEMO_N_load1_50	= 4
DEMO_N_load1_25	= 9
## sprite type and frame rate from the target's stem, e.g. load1_25
DEMO_VARIANT	= $(if $(findstring load1,$*),-DDEMO_LOAD1) -DDEMO_FPS=$(lastword $(subst _, ,$*))
## the demo source places up to 35 sprites (DEMO_MAX)
DEMO_CFLAGS	= -DJSP_SPRITE_REGISTRY_SIZE=35 $(DEMO_VARIANT)

## prerequisites that are not compiled: the headers, and the Makefile because
## the sprite counts and the flags are set in it
DEMO_DEPS	= Makefile $(wildcard $(INCLUDE_DIR)/*.h)

$(BUILD_DIR)/demo_%.tap: $(DEMO_SRC) $(LIB_SRCS) $(SPRITE_MASK2_ASM) $(SPRITE_LOAD1_ASM) $(DEMO_DEPS) | $(BUILD_STAMP)
	echo Building $@...
	$(ZCC) $(CFLAGS) $(LDFLAGS) $(DEMO_CFLAGS) -DDEMO_SPRITES=$(DEMO_N_$*) \
		$(filter-out $(DEMO_DEPS),$^) -o $(@:.tap=.bin) -create-app

## the same demo, searching for its largest sprite count (zx-demos-max)
$(BUILD_DIR)/democal_%.tap: $(DEMO_SRC) $(LIB_SRCS) $(SPRITE_MASK2_ASM) $(SPRITE_LOAD1_ASM) $(DEMO_DEPS) | $(BUILD_STAMP)
	echo Building $@...
	$(ZCC) $(CFLAGS) $(LDFLAGS) $(DEMO_CFLAGS) -DDEMO_CALIBRATE \
		$(filter-out $(DEMO_DEPS),$^) -o $(@:.tap=.bin) -create-app

# Build the four showcase demos: the most MASK2 / LOAD1 sprites at 50 and 25 fps (build/demo_*.tap)
zx-demos: $(DEMOS:%=$(BUILD_DIR)/demo_%.tap)

# Build + launch one showcase demo in FUSE (usage: make zx-run-demo DEMO=mask2_50)
zx-run-demo: $(BUILD_DIR)/demo_$(DEMO).tap
	$(FUSE) $(BUILD_DIR)/demo_$(DEMO).tap

## zx-demos-max runs two things per demo.  The -DDEMO_CALIBRATE build tries 1,
## 2, 3... sprites, each for one whole repeat of the movement, until an update
## misses its frame (tools/zx-demo-max.jds prints the longest update of every
## count).  Then the demo itself runs 3000 updates (tools/zx-demo-check.jds).
DEMO_RUN	= $(JNEXT) --headless --machine $(JNEXT_MACHINE) $(JNEXT_SDARG) \
		  --delayed-automatic-exit-frames 40000
DEMO_GREP	= grep -o 'DEMO [a-z_]*=[0-9]*\( [a-z_]*=[0-9]*\)*'

# Measure headless the most sprites each showcase demo can hold, and check the four demos hold theirs
zx-demos-max: $(DEMOS:%=$(BUILD_DIR)/democal_%.tap) $(DEMOS:%=$(BUILD_DIR)/demo_%.tap)
	@echo "== ZX showcase demos: longest update in T-states (a frame is 69888, about 300 of them outside the update), updates that missed their frame =="
	@fail=0; for d in $(DEMOS); do \
		out=$$($(DEMO_RUN) --load $(BUILD_DIR)/democal_$$d.tap --map $(BUILD_DIR)/democal_$$d.map \
			--script tools/zx-demo-max.jds 2>&1 | $(DEMO_GREP)); \
		echo "$$out" | sed -n "s/^DEMO sprites=/  $$d  search: sprites=/p"; \
		max=$$(echo "$$out" | sed -n 's/^DEMO max=//p'); \
		chk=$$($(DEMO_RUN) --load $(BUILD_DIR)/demo_$$d.tap --map $(BUILD_DIR)/demo_$$d.map \
			--script tools/zx-demo-check.jds 2>&1 | $(DEMO_GREP)); \
		echo "  $$d  demo:   $${chk#DEMO }"; \
		case "$$chk" in *" late=0") ;; *) echo "  $$d  FAIL: the demo missed frames (or did not run)"; fail=1 ;; esac; \
		has=$$(echo "$$chk" | sed -n 's/^DEMO sprites=\([0-9]*\) .*/\1/p'); \
		if [ -n "$$max" ] && [ "$$max" = "$$has" ]; then echo "  $$d  most sprites: $$max"; \
		else echo "  $$d  FAIL: most sprites: $${max:-unknown (the search did not run)}, the demo has $${has:-?}"; fail=1; fi; \
	done; \
	if [ $$fail -eq 0 ]; then echo "ZX showcase demos: all four hold their frame rate with the most sprites they can"; \
	else echo "ZX showcase demos: FAILURES — see DEMO_N_* in the Makefile"; exit 1; fi

## The same demo on SP1 (-DDEMO_SP1; z88dk new C library, as the SP1 benchmark),
## searching for its largest sprite count.  No JSP sources.
$(BUILD_DIR)/democal_sp1_%.tap: $(DEMO_SRC) $(SPRITE_MASK2_ASM) $(SPRITE_LOAD1_ASM) Makefile | $(BUILD_STAMP)
	echo Building $@...
	$(ZCC) -vn -SO3 --max-allocs-per-node200000 -startup=31 -clib=sdcc_iy -m \
		-DDEMO_SP1 -DDEMO_CALIBRATE $(DEMO_VARIANT) $(filter-out Makefile,$^) -o $(@:.tap=.bin) -create-app

# Measure headless the most sprites SP1 holds in the same four demos (JSP-vs-SP1 comparison)
zx-demos-max-sp1: $(DEMOS:%=$(BUILD_DIR)/democal_sp1_%.tap)
	@echo "== SP1 in the showcase demos: longest update in T-states (a frame is 69888, about 300 of them outside the update), updates that missed their frame =="
	@fail=0; for d in $(DEMOS); do \
		out=$$($(DEMO_RUN) --load $(BUILD_DIR)/democal_sp1_$$d.tap --map $(BUILD_DIR)/democal_sp1_$$d.map \
			--script tools/zx-demo-max.jds 2>&1 | $(DEMO_GREP)); \
		echo "$$out" | sed -n "s/^DEMO sprites=/  $$d  search: sprites=/p"; \
		max=$$(echo "$$out" | sed -n 's/^DEMO max=//p'); \
		if [ -n "$$max" ]; then echo "  $$d  most sprites: $$max"; \
		else echo "  $$d  FAIL: the search did not run"; fail=1; fi; \
	done; exit $$fail

## ============================================================================
## CPC compile configuration
## ============================================================================

# REGISTER_SP places the stack just below the JSP data block: the firmware
# default SP sits high and would overlap the rottbl, corrupting it.  The block
# is packed for the mode and cell model, so its start (JSP_CPC_DATA_START,
# include/jsp_config.h) is evaluated per build with the host preprocessor.
# The stack is then inside the firmware's RAM, so the firmware's interrupt
# handler must never run on it: CRT_ENABLE_EIDI=1 keeps interrupts disabled
# from the startup on (z88dk enables them before main by default).
CPC_MODE	?= 2
# Screen base (16 KB aligned) and top of the JSP data block (256-aligned):
# empty = the defaults in include/jsp_config.h (0xC000, and the screen base).
CPC_SCREEN_BASE	?=
CPC_DATA_TOP	?=
CPC_LAYOUT_DEFS	= $(if $(CPC_SCREEN_BASE),-DJSP_CPC_SCREEN_BASE=$(CPC_SCREEN_BASE)) \
		  $(if $(CPC_DATA_TOP),-DJSP_CPC_DATA_TOP=$(CPC_DATA_TOP))
HASH		:= \#
# Empty when the preprocessor fails, and then CPC_CFLAGS stops the build.
CPC_DATA_START	= $(shell e=$$(printf '$(HASH)include "jsp_config.h"\nJSP_CPC_DATA_START\n' \
		  | $(HOSTCC) -E -P -x c -I$(INCLUDE_DIR) -DJSP_TARGET_CPC -DCPC_MODE$(CPC_MODE) $(CPC_LAYOUT_DEFS) \
		    -DJSP_CELL_MODEL_$(if $(filter byte,$(JSP_CELL_MODEL)),BYTE,PIXEL) -) \
		  && printf '0x%04X' $$(( $$(printf '%s\n' "$$e" | tail -n1) )))
CPC_CFLAGS	= -DJSP_TARGET_CPC -Ca-DJSP_TARGET_CPC \
		  -DCPC_MODE$(CPC_MODE) -Ca-DCPC_MODE$(CPC_MODE) \
		  $(CPC_LAYOUT_DEFS) $(if $(CPC_SCREEN_BASE),-Ca-DJSP_CPC_SCREEN_BASE=$(CPC_SCREEN_BASE)) \
		  -pragma-define:REGISTER_SP=$(or $(CPC_DATA_START),$(error CPC data block start not computed (CPC_MODE='$(CPC_MODE)', HOSTCC='$(HOSTCC)'))) \
		  -pragma-define:CRT_ENABLE_EIDI=1 \
		  -SO2 --max-allocs-per-node200000 -I$(INCLUDE_DIR) \
		  $(CPC_EXTRA_CFLAGS)
# Appended to CPC_CFLAGS for ad-hoc/perf builds (e.g. CPC_EXTRA_CFLAGS=-DTIME_LIMITED=1000).
CPC_EXTRA_CFLAGS ?=

# MODE=1_mono_pens: 1_mono with sprites in pen 1, 2 or 3 (JSP_MONO_PENS).
CPC_CFLAGS	+= $(if $(filter 1_mono_pens,$(MODE)),-DJSP_MONO_PENS -Ca-DJSP_MONO_PENS)
# SECOND=1: with JSP_MONO_SECOND_PEN (1_mono_pens).
CPC_CFLAGS	+= $(if $(SECOND),-DJSP_MONO_SECOND_PEN -Ca-DJSP_MONO_SECOND_PEN)
# LONE=1: with JSP_LONE_SPRITES (1_mono and 1_mono_pens, pixel cells).
CPC_CFLAGS	+= $(if $(LONE),-DJSP_LONE_SPRITES -Ca-DJSP_LONE_SPRITES)

# Cell model (CPC): "pixel" (DEFAULT) or "byte"; see doc/CPC-TILE-SIZE-DESIGN.md.
JSP_CELL_MODEL ?= pixel
ifeq ($(JSP_CELL_MODEL),pixel)
CPC_CFLAGS += -DJSP_CELL_MODEL_PIXEL -Ca-DJSP_CELL_MODEL_PIXEL
else ifeq ($(JSP_CELL_MODEL),byte)
CPC_CFLAGS += -DJSP_CELL_MODEL_BYTE -Ca-DJSP_CELL_MODEL_BYTE
else
$(error JSP_CELL_MODEL must be 'pixel' or 'byte' (got '$(JSP_CELL_MODEL)'))
endif
CPC_LIB_SRCS	= $(wildcard lib/*.c) $(wildcard lib/*.asm) $(wildcard lib/cpc/*.asm)
HOSTCC		?= cc

# NB: keep these comments on their own line — a `#` after a tab would be
# captured into the value (make only strips a single trailing space).
# cpc-perf-matrix cycles/config
CYCLES		?= 1000
# LOAD-sprite artifact regression test source
ARTIFACT_SRC	= test_cpc_artifact.c
# frame clip regression test source
CLIP_SRC	= test_cpc_clip.c

# Single-mode CPC test disk names
CPC_BG_NAME	= CPCBG
CPC_FG_NAME	= CPCFG
CPC_TILE_NAME	= CPCTILE
CPC_SPRD_NAME	= CPCSPRD

## --- CPC matrix: per-mode lookup tables --------------------------------------
## cpc-run-test / cpc-tests turn a mode token into the things a CPC build needs
## (the -DCPC_MODE guard, the test .c, the sprite asset, the disk name).
## Mode tokens (also accepted as MODE=…): sprite uses all of them; artifact and
## shift-test use a subset.
MODE			?= 2
CPC_SPRITE_MODES	= 2 1 1_mono 1_mono_pens 0 2_fast 0_fast 1_fast 1_imask 0_imask
CPC_ARTIFACT_MODES	= 2 1 0 1_mono 1_mono_pens
CPC_CLIP_MODES		= 0 1_mono 1_mono_pens
CPC_SHIFT_MODES		= 2 1 1_mono 0
CPC_IMASK_MODES		= 1_imask 0_imask

m_def_2 = 2
m_def_1 = 1
m_def_1_mono = 1_MONO
m_def_1_mono_pens = 1_MONO
m_def_0 = 0
m_def_2_fast = 2_FAST
m_def_0_fast = 0_FAST
m_def_1_fast = 1_FAST
m_def_1_imask = 1_IMASK
m_def_0_imask = 0_IMASK

m_src_2 = test_cpc_sprite.c
m_src_1 = test_cpc_sprite_mode1.c
m_src_1_mono = test_cpc_sprite_mode1_mono.c
m_src_1_mono_pens = test_cpc_sprite_mode1_mono.c
m_src_0 = test_cpc_sprite_mode0.c
m_src_2_fast = test_cpc_sprite.c
m_src_0_fast = test_cpc_sprite_mode0.c
m_src_1_fast = test_cpc_sprite_mode1.c
m_src_1_imask = test_cpc_sprite_imask.c
m_src_0_imask = test_cpc_sprite_imask.c

m_mask_2 = $(SPRITE_MASK2_ASM)
m_mask_1 = $(SPRITE_MASK2_M1_ASM) $(BALL_M1_ASM)
m_mask_1_mono = $(SPRITE_MASK2_ASM)
m_mask_1_mono_pens = $(SPRITE_MASK2_ASM)
m_mask_0 = $(SPRITE_MASK2_M0_ASM) $(BALL_M0_ASM)
m_mask_2_fast = $(SPRITE_MASK2_ASM)
m_mask_0_fast = $(SPRITE_MASK2_M0_ASM) $(BALL_M0_ASM)
m_mask_1_fast = $(SPRITE_MASK2_M1_ASM) $(BALL_M1_ASM)
m_mask_1_imask = $(SPRITE_IMASK_M1_ASM)
m_mask_0_imask = $(SPRITE_IMASK_M0_ASM)

m_load_2 = $(SPRITE_LOAD1_ASM)
m_load_1 = $(SPRITE_LOAD1_M1_ASM)
m_load_1_mono = $(SPRITE_LOAD1_ASM)
m_load_1_mono_pens = $(SPRITE_LOAD1_ASM)
m_load_0 = $(SPRITE_LOAD1_M0_ASM)
m_load_2_fast = $(SPRITE_LOAD1_ASM)
m_load_0_fast = $(SPRITE_LOAD1_M0_ASM)
m_load_1_fast = $(SPRITE_LOAD1_M1_ASM)
m_load_1_imask = $(SPRITE_LOAD1_M1_ASM)
m_load_0_imask = $(SPRITE_LOAD1_M0_ASM)

m_name_2 = CPCSPR2
m_name_1 = CPCSPR1
m_name_1_mono = CPCSPR1M
m_name_1_mono_pens = CPCSPR1P
m_name_0 = CPCSPR0
m_name_2_fast = CPCSPR2F
m_name_0_fast = CPCSPR0F
m_name_1_fast = CPCSPR1F
m_name_1_imask = CPCSPR1I
m_name_0_imask = CPCSPR0I

m_artname_2 = CPCART
m_artname_1 = CPCART1
m_artname_0 = CPCART0
m_artname_1_mono = CPCARTM
## sprites with no colour set are in pen 1: the images of 1_mono
m_artname_1_mono_pens = CPCARTM

m_clipname_0 = CPCCLIP0
m_clipname_1_mono = CPCCLIPM
m_clipname_1_mono_pens = CPCCLIPM

## screen-tile test (jsp_draw_screen_tile): disk CPCST<mode><P|B> per cell
## model (<mode token>:<cell model>:<disk> in cpc-scrtile-check)
CPC_SCRTILE_CONFIGS	= 2:pixel:CPCST2P 1:pixel:CPCST1P 0:pixel:CPCST0P \
			  1_mono:pixel:CPCSTMP 1_mono:byte:CPCSTMB
m_stname_2 = CPCST2
m_stname_1 = CPCST1
m_stname_0 = CPCST0
m_stname_1_mono = CPCSTM

m_shiftdef_2 =
m_shiftdef_1 = -DCPC_MODE1
m_shiftdef_1_mono = -DCPC_MODE1_MONO
m_shiftdef_0 = -DCPC_MODE0

# every sprite asset (cpc-run-test depends on these so the needed .asm exists)
ALL_CPC_ASSETS = $(SPRITE_MASK2_ASM) $(SPRITE_LOAD1_ASM) \
		 $(SPRITE_MASK2_M1_ASM) $(SPRITE_LOAD1_M1_ASM) \
		 $(SPRITE_MASK2_M0_ASM) $(SPRITE_LOAD1_M0_ASM) \
		 $(SPRITE_IMASK_M1_ASM) $(SPRITE_IMASK_M0_ASM)

## ============================================================================
## CPC tests
## ============================================================================

TEST	?= sprite
SHOT	?= 1
# Build + screenshot ONE CPC test: TEST=sprite|artifact|clip|scrtile|shift|bg|foreground|btt-redraw|demo, MODE=<token> (sprite/artifact/clip/shift), SHOT=0 to skip screenshot
cpc-run-test: CPC_MODE := $(m_def_$(MODE))
cpc-run-test: $(ALL_CPC_ASSETS) | $(BUILD_STAMP)
	@set -e; \
	case "$(TEST)" in \
	shift) \
		echo "CPC shift/mask unit test [MODE=$(MODE)]..."; \
		$(HOSTCC) -O2 -Wall $(m_shiftdef_$(MODE)) -I$(INCLUDE_DIR) \
			-o $(BUILD_DIR)/shift_test_mode$(MODE) $(CPCTEST_DIR)/shift_test_mode$(MODE).c; \
		$(BUILD_DIR)/shift_test_mode$(MODE) $(m_mask_$(MODE)); \
		exit 0 ;; \
	imask) \
		echo "CPC _IMASK LUT unit test [MODE=$(MODE)]..."; \
		$(HOSTCC) -O2 -Wall -DCPC_MODE$(m_def_$(MODE)) -I$(INCLUDE_DIR) \
			-o $(BUILD_DIR)/imask_test_$(MODE) $(CPCTEST_DIR)/imask_test.c; \
		$(BUILD_DIR)/imask_test_$(MODE); \
		exit 0 ;; \
	gfxgen) \
		perl $(CPCTEST_DIR)/gfxgen_mode0_test.pl $(BUILD_DIR); \
		exit 0 ;; \
	tiles) \
		echo "CPC default tile table unit test [MODE=$(MODE)]..."; \
		$(HOSTCC) -O2 -Wall -Wno-int-to-pointer-cast -DJSP_TARGET_CPC -DCPC_MODE$(CPC_MODE) \
			-D__z88dk_fastcall= -D__smallc= -D__z88dk_callee= -I$(INCLUDE_DIR) \
			-o $(BUILD_DIR)/tile_defaults_test $(CPCTEST_DIR)/tile_defaults_test.c lib/jsp_tiles.c; \
		$(BUILD_DIR)/tile_defaults_test; \
		exit 0 ;; \
	sprite)     src=$(m_src_$(MODE));      asset="$(m_mask_$(MODE))"; name="$(m_name_$(MODE))" ;; \
	artifact)   src=$(ARTIFACT_SRC);       asset="$(m_load_$(MODE))"; name="$(m_artname_$(MODE))" ;; \
	clip)       src=$(CLIP_SRC);           asset="$(m_load_$(MODE))"; name="$(m_clipname_$(MODE))" ;; \
	scrtile)    src=test_cpc_scrtile.c;    asset="";                  name="$(if $(m_stname_$(MODE)),$(m_stname_$(MODE))$(if $(filter pixel,$(JSP_CELL_MODEL)),P,B))" ;; \
	bg)         src=test_cpc_bg.c;         asset="";                  name="$(CPC_BG_NAME)" ;; \
	foreground) src=test_cpc_foreground.c; asset="$(SPRITE_MASK2_ASM)"; name="$(CPC_FG_NAME)" ;; \
	btt-redraw) src=test_cpc_btt_redraw.c; asset="";                  name="$(CPC_TILE_NAME)" ;; \
	demo)       src=test_cpc_sprite_demo.c; asset="$(SPRITE_MASK2_ASM)"; name="$(CPC_SPRD_NAME)" ;; \
	*) echo "unknown TEST='$(TEST)' — pick: sprite artifact clip scrtile shift bg foreground btt-redraw demo"; exit 1 ;; \
	esac; \
	[ -n "$$name" ] || { echo "no config for TEST=$(TEST) MODE=$(MODE)"; exit 1; }; \
	[ -n "$(CPC_MODE)" ] || { echo "invalid MODE='$(MODE)' (no CPC_MODE guard); pick: $(CPC_SPRITE_MODES)"; exit 1; }; \
	echo "Building CPC $(TEST) [MODE=$(MODE)] -> $$name.dsk"; \
	zcc +cpc -compiler=sdcc $(CPC_CFLAGS) -create-app -subtype=dsk \
		$(CPCTEST_DIR)/$$src $$asset $(CPC_LIB_SRCS) -o $(BUILD_DIR)/$$name -m; \
	if [ "$(TEST)" = demo ]; then \
		echo "Built $(BUILD_DIR)/$$name.dsk  (demo animates; run: cap32 -a 'run\"$$name.' $(BUILD_DIR)/$$name.dsk)"; \
	elif [ "$(SHOT)" = 1 ]; then \
		./tools/cap32-shot.sh $(BUILD_DIR)/$$name.dsk $$name; \
	else echo "Built $(BUILD_DIR)/$$name.dsk"; fi

# Run all CPC tests: build every config (smoke) + shift unit tests + artifact regression
cpc-tests:
	@echo "== CPC: build every sprite config + utility tests =="
	@for m in $(CPC_SPRITE_MODES); do $(MAKE) cpc-run-test TEST=sprite MODE=$$m SHOT=0 || exit 1; done
	@for t in bg foreground btt-redraw; do $(MAKE) cpc-run-test TEST=$$t SHOT=0 || exit 1; done
	@echo "== CPC: shift/mask host unit tests =="
	@for m in $(CPC_SHIFT_MODES); do $(MAKE) cpc-run-test TEST=shift MODE=$$m || exit 1; done
	@echo "== CPC: _IMASK LUT host unit tests =="
	@for m in $(CPC_IMASK_MODES); do $(MAKE) cpc-run-test TEST=imask MODE=$$m || exit 1; done
	@echo "== CPC: default tile table host unit test =="
	@$(MAKE) cpc-run-test TEST=tiles
	@echo "== CPC: gfxgen Mode 0 pen layout host unit test =="
	@$(MAKE) cpc-run-test TEST=gfxgen
	@echo "== CPC: bottom-line artifact regression =="
	@$(MAKE) cpc-artifact-check
	@echo "== CPC: frame clip regression =="
	@$(MAKE) cpc-clip-check
	@echo "== CPC: screen tile regression =="
	@$(MAKE) cpc-scrtile-check
	@echo "== CPC: screen base 0x4000 regression =="
	@$(MAKE) cpc-screenbase-check
	@echo "== CPC: jsp_clear_rect / jsp_tile_put equivalence =="
	@$(MAKE) cpc-rect-equiv
	@echo "== CPC: MONO sprites in pens 1 to 3 =="
	@$(MAKE) cpc-pens-check
	@$(MAKE) cpc-pens-check SECOND=1
	@$(MAKE) cpc-pens-check SECOND=1 LONE=1
	@echo "CPC tests complete."

## --- CPC maintenance / measurement targets -----------------------------------

# The artifact, clip and screen tile regressions with the screen at 0x4000 (data block kept below 0xC000), against the same refs
cpc-screenbase-check:
	@fail=0; for t in cpc-artifact-check cpc-clip-check cpc-scrtile-check; do \
		$(MAKE) $$t CPC_SCREEN_BASE=0x4000 CPC_DATA_TOP=0xC000 || fail=1; done; exit $$fail

CPC_ARTIFACT_PAIRS = $(foreach m,$(CPC_ARTIFACT_MODES),$(m):$(m_artname_$(m)))
# Build the 4 artifact disks, screenshot, compare to committed refs (AE; 0 = pass, any diff fails)
cpc-artifact-check:
	@echo "CPC bottom-line artifact regression (AE vs tests/refs/cpc/artifact; 0 = pass)"
	@fail=0; for pair in $(CPC_ARTIFACT_PAIRS); do m=$${pair%%:*}; n=$${pair##*:}; \
		$(MAKE) cpc-run-test TEST=artifact MODE=$$m SHOT=0 JSP_CELL_MODEL=$(JSP_CELL_MODEL) >/dev/null 2>&1 \
			|| { echo "  $$n BUILD-FAIL"; fail=1; continue; }; \
		CAP32_SHOT_OPTS='-O system.limit_speed=0' CAP32_SHOT_WAIT=6 \
			./tools/cap32-shot.sh $(BUILD_DIR)/$$n.dsk $$n >/dev/null 2>&1; \
		ref="tests/refs/cpc/artifact/$$n.png"; \
		if [ -f $(BUILD_DIR)/shot.png ] && [ -f "$$ref" ]; then \
			ae=$$(magick compare -metric AE "$$ref" $(BUILD_DIR)/shot.png null: 2>&1); \
			printf "  %-10s AE=%s\n" "$$n" "$$ae"; \
			[ "$${ae%% *}" = "0" ] || fail=1; \
		else echo "  $$n MISSING (shot or ref)"; fail=1; fi; \
	done; \
	if [ $$fail -eq 0 ]; then echo "CPC artifact regression: all pass"; \
	else echo "CPC artifact regression: FAILURES"; exit 1; fi

CPC_CLIP_PAIRS = $(foreach m,$(CPC_CLIP_MODES),$(m):$(m_clipname_$(m)))
# Build the clip test disks in both cell models, screenshot, compare to committed refs (AE; 0 = pass)
cpc-clip-check:
	@echo "CPC frame clip regression (AE vs tests/refs/cpc/clip; 0 = pass)"
	@fail=0; for cm in pixel byte; do for pair in $(CPC_CLIP_PAIRS); do m=$${pair%%:*}; n=$${pair##*:}; \
		$(MAKE) cpc-run-test TEST=clip MODE=$$m SHOT=0 JSP_CELL_MODEL=$$cm >/dev/null 2>&1 \
			|| { echo "  $$n ($$cm) BUILD-FAIL"; fail=1; continue; }; \
		CAP32_SHOT_OPTS='-O system.limit_speed=0' CAP32_SHOT_WAIT=6 \
			./tools/cap32-shot.sh $(BUILD_DIR)/$$n.dsk $$n >/dev/null 2>&1; \
		ref="tests/refs/cpc/clip/$$n.png"; \
		if [ -f $(BUILD_DIR)/shot.png ] && [ -f "$$ref" ]; then \
			ae=$$(magick compare -metric AE "$$ref" $(BUILD_DIR)/shot.png null: 2>&1); \
			printf "  %-10s %-6s AE=%s\n" "$$n" "$$cm" "$$ae"; \
			[ "$${ae%% *}" = "0" ] || fail=1; \
		else echo "  $$n ($$cm) MISSING (shot or ref)"; fail=1; fi; \
	done; done; \
	if [ $$fail -eq 0 ]; then echo "CPC clip regression: all pass"; \
	else echo "CPC clip regression: FAILURES"; exit 1; fi

# Build the jsp_draw_screen_tile test disks (CPC_SCRTILE_CONFIGS), screenshot, compare to committed refs (AE; 0 = pass)
cpc-scrtile-check:
	@echo "CPC screen tile regression (AE vs tests/refs/cpc/scrtile; 0 = pass)"
	@fail=0; for c in $(CPC_SCRTILE_CONFIGS); do m=$${c%%:*}; n=$${c##*:}; cm=$${c#*:}; cm=$${cm%%:*}; \
		$(MAKE) cpc-run-test TEST=scrtile MODE=$$m SHOT=0 JSP_CELL_MODEL=$$cm >/dev/null 2>&1 \
			|| { echo "  $$n BUILD-FAIL"; fail=1; continue; }; \
		CAP32_SHOT_OPTS='-O system.limit_speed=0' CAP32_SHOT_WAIT=6 \
			./tools/cap32-shot.sh $(BUILD_DIR)/$$n.dsk $$n >/dev/null 2>&1; \
		ref="tests/refs/cpc/scrtile/$$n.png"; \
		if [ -f $(BUILD_DIR)/shot.png ] && [ -f "$$ref" ]; then \
			ae=$$(magick compare -metric AE "$$ref" $(BUILD_DIR)/shot.png null: 2>&1); \
			printf "  %-10s %-6s AE=%s\n" "$$n" "$$cm" "$$ae"; \
			[ "$${ae%% *}" = "0" ] || fail=1; \
		else echo "  $$n MISSING (shot or ref)"; fail=1; fi; \
	done; \
	if [ $$fail -eq 0 ]; then echo "CPC screen tile regression: all pass"; \
	else echo "CPC screen tile regression: FAILURES"; exit 1; fi

CPC_SPRITE_PAIRS = $(foreach m,$(CPC_SPRITE_MODES),$(m):$(m_name_$(m)))
# Wall-clock redraw timing of every sprite config (override cycles with CYCLES=)
cpc-perf-matrix:
	@echo "CPC redraw timing — $(CYCLES) cycles/config (wall-clock s, lower is faster)"
	@for pair in $(CPC_SPRITE_PAIRS); do m=$${pair%%:*}; n=$${pair##*:}; \
		$(MAKE) cpc-run-test TEST=sprite MODE=$$m SHOT=0 CPC_EXTRA_CFLAGS="-DTIME_LIMITED=$(CYCLES)" >/dev/null \
			|| { echo "BUILD FAILED MODE=$$m"; exit 1; }; \
		printf "%-24s " "$$n"; \
		./tools/cap32-time.sh $(BUILD_DIR)/$$n.dsk $$n 2>/dev/null || echo "RUN FAILED"; \
	done

# Build every CPC test in BOTH cell models, archiving .dsk into cpc-cell-model/{byte,pixel}/
cpc-cell-model-archive:
	for cm in byte pixel; do \
		mkdir -p cpc-cell-model/$$cm; \
		rm -f $(BUILD_DIR)/*.dsk; \
		for m in $(CPC_SPRITE_MODES); do \
			$(MAKE) cpc-run-test TEST=sprite MODE=$$m SHOT=0 JSP_CELL_MODEL=$$cm >/dev/null \
				|| { echo "FAILED: sprite MODE=$$m ($$cm)"; exit 1; }; \
		done; \
		for t in bg foreground btt-redraw; do \
			$(MAKE) cpc-run-test TEST=$$t SHOT=0 JSP_CELL_MODEL=$$cm >/dev/null \
				|| { echo "FAILED: $$t ($$cm)"; exit 1; }; \
		done; \
		cp -f $(BUILD_DIR)/*.dsk cpc-cell-model/$$cm/; \
		echo "cpc-cell-model/$$cm: $$(ls cpc-cell-model/$$cm/*.dsk | wc -l) .dsk built"; \
	done

## ============================================================================
## CPC under z88dk-ticks (doc/CPC-SPEED-OPTIMIZATION.md): the program and the
## library are built for +cpc as everywhere else (CPC_CFLAGS), with the startup
## tests/cpc/ticks_crt0.asm, which needs no firmware, and run headless in
## z88dk-ticks: exact T-states, no emulator, no display.
## ============================================================================

CPC_TICKS_DIR	= $(BUILD_DIR)/ticks
CPC_TICKS_CRT0	= $(CPCTEST_DIR)/ticks_crt0.asm
CPC_BENCH_NAME	= bench_$(MODE)_$(JSP_CELL_MODEL)$(if $(MASK2),_mask2)
## every configuration of the CPC library: mode token x cell model
CPC_CONFIGS	= $(foreach cm,pixel byte,$(foreach m,$(CPC_SPRITE_MODES),$(m):$(cm)))

# T-state profile of the CPC benchmark under z88dk-ticks (MODE=<token>, JSP_CELL_MODEL=pixel|byte, MASK2=1: all MASK2, PROF_OPTS=-l: per-label table)
cpc-bench-profile: CPC_MODE := $(m_def_$(MODE))
cpc-bench-profile: $(ALL_CPC_ASSETS) | $(BUILD_STAMP)
	[ -n "$(CPC_MODE)" ] || { echo "invalid MODE='$(MODE)'; pick: $(CPC_SPRITE_MODES)"; exit 1; }
	mkdir -p $(CPC_TICKS_DIR)
	echo "Building CPC benchmark [MODE=$(MODE) $(JSP_CELL_MODEL)$(if $(MASK2), all MASK2)] -> $(CPC_TICKS_DIR)/$(CPC_BENCH_NAME).bin"
	zcc +cpc -compiler=sdcc $(CPC_CFLAGS) -crt0=$(CPC_TICKS_CRT0) $(if $(MASK2),-DBENCH_ALL_MASK2) \
		$(CPCTEST_DIR)/bench_cpc.c $(m_mask_$(MODE)) $(m_load_$(MODE)) $(CPC_LIB_SRCS) \
		-o $(CPC_TICKS_DIR)/$(CPC_BENCH_NAME).bin -m
	tools/cpc-bench-profile.sh $(CPC_TICKS_DIR)/$(CPC_BENCH_NAME) $(if $(SUMMARY),-s) $(PROF_OPTS)

# Exact T-states of a full-screen enter under z88dk-ticks (MODE=<token>, JSP_CELL_MODEL=pixel|byte): jsp_clear_rect, jsp_tile_put per cell, jsp_redraw
cpc-bench-enter: CPC_MODE := $(m_def_$(MODE))
cpc-bench-enter: | $(BUILD_STAMP)
	[ -n "$(CPC_MODE)" ] || { echo "invalid MODE='$(MODE)'; pick: $(CPC_SPRITE_MODES)"; exit 1; }
	mkdir -p $(CPC_TICKS_DIR)
	zcc +cpc -compiler=sdcc $(CPC_CFLAGS) -crt0=$(CPC_TICKS_CRT0) \
		$(CPCTEST_DIR)/bench_cpc_enter.c $(CPC_LIB_SRCS) \
		-o $(CPC_TICKS_DIR)/enter_$(MODE)_$(JSP_CELL_MODEL).bin -m
	b=$(CPC_TICKS_DIR)/enter_$(MODE)_$(JSP_CELL_MODEL); t() { z88dk-ticks -x $$b.map -l 0x1200 \
		-start $$1 -end $$2 -counter 4000000000 $$b.bin </dev/null | tail -n1; }; \
	c=$$(t _enter_m0 _enter_m1); p=$$(t _enter_m1 _enter_m2); r=$$(t _enter_m2 _enter_m3); \
	echo "CPCENTER MODE=$(MODE) $(JSP_CELL_MODEL) clear_rect=$$c tile_put=$$p redraw=$$r total=$$((c + p + r))"

## tests/test_rect_equiv.c: one configuration per DTT/FTT row geometry (Mode 0 /
## 1 / 2 pixel-cell, the byte-cell model) plus MONO, with and without pens, and IMASK
RECT_EQUIV_CONFIGS ?= 0:pixel 1:pixel 2:pixel 1_mono:pixel 1_mono_pens:pixel 1_imask:pixel 1:byte

# jsp_clear_rect / jsp_tile_put / jsp_draw_background_tile vs the former per-cell C (tables + screen), under z88dk-ticks (RECT_EQUIV_CONFIGS="<mode>:<cell model> ...")
cpc-rect-equiv:
	@fail=0; for c in $(RECT_EQUIV_CONFIGS); do m=$${c%%:*}; cm=$${c##*:}; \
		$(MAKE) cpc-rect-equiv-one MODE=$$m JSP_CELL_MODEL=$$cm || fail=1; \
	done; exit $$fail

cpc-rect-equiv-one: CPC_MODE := $(m_def_$(MODE))
cpc-rect-equiv-one: | $(BUILD_STAMP)
	[ -n "$(CPC_MODE)" ] || { echo "invalid MODE='$(MODE)'; pick: $(CPC_SPRITE_MODES)"; exit 1; }
	mkdir -p $(CPC_TICKS_DIR)
	zcc +cpc -compiler=sdcc $(CPC_CFLAGS) -crt0=$(CPC_TICKS_CRT0) \
		$(TESTS_DIR)/test_rect_equiv.c $(CPC_LIB_SRCS) \
		-o $(CPC_TICKS_DIR)/rect_equiv_$(MODE)_$(JSP_CELL_MODEL).bin -m
	b=$(CPC_TICKS_DIR)/rect_equiv_$(MODE)_$(JSP_CELL_MODEL); \
	r=$$(z88dk-ticks -x $$b.map -l 0x1200 -iochar 35 -end ticks_exit -counter 4000000000 $$b.bin </dev/null | grep -a '^RECTEQ'); \
	echo "  MODE=$(MODE) $(JSP_CELL_MODEL): $${r:-RECTEQ FAIL no result}"; \
	case "$$r" in "RECTEQ PASS"*) ;; *) exit 1;; esac

# The CPC benchmark in every configuration, both workloads: one summary line each (T per iteration, NOPs, full redraw, image size)
cpc-bench-all:
	@for c in $(CPC_CONFIGS); do m=$${c%%:*}; cm=$${c##*:}; for w in "" 1; do \
		$(MAKE) cpc-bench-profile MODE=$$m JSP_CELL_MODEL=$$cm MASK2=$$w SUMMARY=1 2>/dev/null | grep '^CPCBENCH' \
			|| { echo "CPCBENCH FAIL MODE=$$m $$cm MASK2=$$w"; exit 1; }; \
	done; done

## The CPC stress scenario (tests/cpc/test_cpc_stress.c) under z88dk-ticks: one
## trail per configuration in tests/refs/cpc/stress/<mode>_<cell model>.trail.
## CONFIGS="<mode>:<cell model> ..." restricts a run (default: all 20).  The
## scenario is compiled without --max-allocs-per-node, as on the ZX.
CONFIGS		?= $(CPC_CONFIGS)
STRESS_UPDATE	?=
## link layouts of cpc-stress-layouts: empty = every one tools/cpc-stress-layouts.pl
## derives from the map (each data object of the library across a page boundary
## at each byte offset); "<shift> ...": those origins (0x1200 + shift) only
CPC_STRESS_LAYOUTS ?=

## $(call CPC_STRESS_LOOP,<cpc-stress.sh options>): run the scenario for every
## configuration of $(CONFIGS), with the flags that configuration builds with
define CPC_STRESS_LOOP
	@fail=0; for c in $(CONFIGS); do m=$${c%%:*}; cm=$${c##*:}; \
		$(MAKE) cpc-stress-one MODE=$$m JSP_CELL_MODEL=$$cm STRESS_OPTS='$(1)' || fail=1; \
	done; exit $$fail
endef

cpc-stress-one: CPC_MODE := $(m_def_$(MODE))
cpc-stress-one: $(ALL_CPC_ASSETS)
	[ -n "$(CPC_MODE)" ] || { echo "invalid MODE='$(MODE)'; pick: $(CPC_SPRITE_MODES)"; exit 1; }
	CPC_CFLAGS='$(CPC_CFLAGS)' STRESS_CFLAGS='$(filter-out --max-allocs-per-node%,$(CPC_CFLAGS))' \
		tools/cpc-stress.sh $(STRESS_OPTS) $(MODE) $(JSP_CELL_MODEL) $(m_mask_$(MODE)) $(m_load_$(MODE))

# CPC stress scenario under z88dk-ticks, every configuration: per-step screen hashes vs the baseline trails (CONFIGS="2:pixel ...": some only; STRESS_UPDATE=1: rewrite the baselines)
cpc-stress:
	$(call CPC_STRESS_LOOP,$(if $(STRESS_UPDATE),-u))

# The CPC stress scenario once per link layout (every data object of the library across a page boundary, another interrupt period each), every trail vs the baseline (CPC_STRESS_LAYOUTS="<shift> ...": those origins only)
cpc-stress-layouts:
	$(call CPC_STRESS_LOOP,-l "$(CPC_STRESS_LAYOUTS)")

## The CPC differential oracle (tools/cpc-oracle): OLD = lib/cpc of git
## revision $(OLD) (default: the C0 baseline), exported into build/oracle;
## NEW = the working tree's lib/cpc.  CONFIGS restricts the configurations
## (not 1_mono_pens, which OLD does not have: cpc-pens-check is its check),
## ORACLE_OPTS goes to oracle.py (e.g. --n 20 --regsizes 16).
OLD		?= 467b30b
ORACLE_OPTS	?=

# CPC differential oracle under z88dk-ticks: redraw + deferred ops of lib/cpc vs git revision OLD (default 467b30b), every configuration (CONFIGS=, ORACLE_OPTS=)
cpc-oracle:
	@rm -rf build/oracle/old-src && mkdir -p build/oracle/old-src
	git archive $(OLD) lib/cpc | tar -x -C build/oracle/old-src
	python3 -B tools/cpc-oracle/oracle.py --old-src build/oracle/old-src/lib/cpc --new-src lib/cpc \
		--out build/oracle --configs "$(filter-out 1_mono_pens:%,$(CONFIGS))" --quiet $(if $(LONE),--lone) $(ORACLE_OPTS)

# Prove the CPC oracle's sensitivity: plant each bug of tools/cpc-oracle/mutants.py in a copy of lib/cpc; every one must be caught
cpc-oracle-mutants:
	$(if $(LONE),$(error cpc-oracle-mutants does not take LONE))
	python3 -B tools/cpc-oracle/mutants.py --src lib/cpc --out build/oracle/mutants

# CPC MONO sprites in pens 1-3 (JSP_MONO_PENS) under z88dk-ticks: every pixel vs a model in Python (PENS_OPTS=, e.g. --mutants)
cpc-pens-check:
	python3 -B tools/cpc-oracle/pens.py $(if $(LONE),--lone) $(if $(SECOND),--second) $(PENS_OPTS)

## ============================================================================
## Sprite assets (generated from assets/*.png via the unified vendored
## tools/gfxgen.pl: --platform zx for the ZX 1bpp mask2/load1 byte format,
## --platform cpc for the CPC paths).  CPC Mode 2 reuses the ZX files unchanged;
## Mode 0/1 are re-quantised planar encodings of the same art.
## ============================================================================

$(TESTS_DIR)/test_sprite_mask2.asm:
	tools/gfxgen.pl --platform zx -i assets/ball.png -x 0 -y 0 --width 16 --height 16 \
		-m FF0000 -f FFFFFF -b 000000 \
		--code-type asm -s _test_sprite_mask2_pixels \
		-g sprite_mask -l columns --extra-bottom-row --extra-top-rows > $@

$(TESTS_DIR)/test_sprite_load1.asm:
	tools/gfxgen.pl --platform zx -i assets/ball.png -x 0 -y 0 --width 16 --height 16 \
		-m FF0000 -f FFFFFF -b 000000 \
		--code-type asm -s _test_sprite_load1_pixels \
		-g sprite_load -l columns --extra-bottom-row --extra-top-rows > $@

$(TESTS_DIR)/test_sprite_mask2_m1.asm:
	tools/gfxgen.pl --platform cpc -i assets/ball.png -x 0 -y 0 --width 16 --height 16 \
		-m FF0000 -f FFFFFF -b 000000 --mode 1 \
		-s _test_sprite_mask2_m1_pixels \
		-g sprite_mask --extra-bottom-row --extra-top-rows > $@

$(TESTS_DIR)/test_sprite_load1_m1.asm:
	tools/gfxgen.pl --platform cpc -i assets/ball.png -x 0 -y 0 --width 16 --height 16 \
		-m FF0000 -f FFFFFF -b 000000 --mode 1 \
		-s _test_sprite_load1_m1_pixels \
		-g sprite_load --extra-bottom-row --extra-top-rows > $@

$(TESTS_DIR)/test_sprite_mask2_m0.asm:
	tools/gfxgen.pl --platform cpc -i assets/ball.png -x 0 -y 0 --width 16 --height 16 \
		-m FF0000 -f FFFFFF -b 000000 --mode 0 \
		-s _test_sprite_mask2_m0_pixels \
		-g sprite_mask --extra-bottom-row --extra-top-rows > $@

$(TESTS_DIR)/test_sprite_load1_m0.asm:
	tools/gfxgen.pl --platform cpc -i assets/ball.png -x 0 -y 0 --width 16 --height 16 \
		-m FF0000 -f FFFFFF -b 000000 --mode 0 \
		-s _test_sprite_load1_m0_pixels \
		-g sprite_load --extra-bottom-row --extra-top-rows > $@

## Implicit-mask balls (graph-only, pen 0 transparent): same art as mask2, half
## the size.  CPC _IMASK modes (sprite_imask gfx-type).
$(TESTS_DIR)/test_sprite_imask_m1.asm:
	tools/gfxgen.pl --platform cpc -i assets/ball.png -x 0 -y 0 --width 16 --height 16 \
		-m FF0000 -f FFFFFF -b 000000 --mode 1 \
		-s _test_sprite_imask_m1_pixels \
		-g sprite_imask --extra-bottom-row --extra-top-rows > $@

$(TESTS_DIR)/test_sprite_imask_m0.asm:
	tools/gfxgen.pl --platform cpc -i assets/ball.png -x 0 -y 0 --width 16 --height 16 \
		-m FF0000 -f FFFFFF -b 000000 --mode 0 \
		-s _test_sprite_imask_m0_pixels \
		-g sprite_imask --extra-bottom-row --extra-top-rows > $@

## Multicolour balls — same ball shape, interior recoloured with several CPC
## colours (Mode 1 = 4 pens, Mode 0 = many).  --multicolor maps each PNG pixel to
## the nearest CPC ink; --palette-symbol also emits the Gate-Array palette the
## test harness programs (red FF0000 = transparent mask, black = pen 0).
$(TESTS_DIR)/test_ball_m1.asm:
	tools/gfxgen.pl --platform cpc -i assets/ball_m1.png -x 0 -y 0 --width 16 --height 16 \
		-m FF0000 -b 000000 --mode 1 --multicolor \
		-s _ball_m1_pixels --palette-symbol _ball_m1_palette \
		-g sprite_mask --extra-bottom-row --extra-top-rows > $@

$(TESTS_DIR)/test_ball_m0.asm:
	tools/gfxgen.pl --platform cpc -i assets/ball_m0.png -x 0 -y 0 --width 16 --height 16 \
		-m FF0000 -b 000000 --mode 0 --multicolor \
		-s _ball_m0_pixels --palette-symbol _ball_m0_palette \
		-g sprite_mask --extra-bottom-row --extra-top-rows > $@
