#!/usr/bin/env bash
# cpc-bench-profile.sh <base> [-s] [report options]
#
# Runs a z88dk-ticks build of tests/cpc/bench_cpc.c (<base>.bin + <base>.map,
# origin 0x1200, see tests/cpc/ticks_crt0.asm) and prints:
#   - phase B: exact T-states per iteration (5 sprite moves + 1 redraw), from
#     z88dk-ticks -start bench_m3 -end bench_m4, and the CPC time in NOPs
#   - phase A: T-states per full-screen redraw, (A - A0) / 20
#   - the image size (__tail - __head of the map: code + data + bss)
#   - unless -s: the per-module / per-routine profile of phase B, per iteration
#     (tools/cpc-profile-report.py; any further option goes to it, e.g. -l)
# One summary line "CPCBENCH ..." carries the figures for scripts.
# Make target: cpc-bench-profile (and cpc-bench-all for the whole matrix).
set -euo pipefail

base="$1"; shift
summary_only=
if [ "${1:-}" = "-s" ]; then summary_only=1; shift; fi
bin="$base.bin"; map="$base.map"
here="$(cd "$(dirname "$0")" && pwd)"
TICKS="${TICKS:-z88dk-ticks}"
ITER=1000       # BENCH_SPRITE_FRAMES
FULL=20         # BENCH_FULL_REDRAWS
for f in "$bin" "$map"; do [ -f "$f" ] || { echo "MISSING: $f" >&2; exit 1; }; done

ticks() {   # ticks <start> <end> [extra options...] : T-states between the two markers
    local s="$1" e="$2"; shift 2
    "$TICKS" -x "$map" -l 0x1200 "$@" -start "$s" -end "$e" -counter 4000000000 "$bin" </dev/null | tail -n1
}

tb=$(ticks _bench_m3 _bench_m4)
ta0=$(ticks _bench_m0 _bench_m1)
ta=$(ticks _bench_m1 _bench_m2)
case "$tb$ta0$ta" in *[!0-9]*|'') echo "FAIL: z88dk-ticks did not reach the markers (B=$tb A0=$ta0 A=$ta)" >&2; exit 1;; esac

head=$(sed -n 's/^__head *= *\$\([0-9A-Fa-f]*\).*/\1/p' "$map")
tail=$(sed -n 's/^__tail *= *\$\([0-9A-Fa-f]*\).*/\1/p' "$map")
image=$(( 0x$tail - 0x$head ))

# phase B profile: the debugger stops at bench_m3, turns the hotspot counters on
# and runs to bench_m4; z88dk-ticks writes ./hotspots when it exits
pdir="$base.prof"
rm -rf "$pdir"; mkdir -p "$pdir"
printf 'break _bench_m3\ncont\nhotspot on\ncont\n' > "$pdir/prof.scr"
( cd "$pdir" && "$TICKS" -x "../$(basename "$map")" -l 0x1200 -d -script prof.scr \
      -start _bench_m3 -end _bench_m4 -counter 4000000000 "../$(basename "$bin")" </dev/null >ticks.out )
[ -s "$pdir/hotspots" ] || { echo "FAIL: no hotspots file" >&2; exit 1; }
report=$(python3 "$here/cpc-profile-report.py" -m "$map" -d "$ITER" -t "$tb" "$@" < "$pdir/hotspots")
nops=$(echo "$report" | sed -n 's/^total: .* T, \([0-9.]*\) NOPs.*/\1/p')

per_b=$(awk "BEGIN{printf \"%.1f\", $tb/$ITER}")
per_a=$(awk "BEGIN{printf \"%.1f\", ($ta-$ta0)/$FULL}")
echo "CPCBENCH name=$(basename "$base") B_T=$per_b B_NOPS=$nops A_T=$per_a image=$image"
if [ -z "$summary_only" ]; then
    echo "  phase B: $per_b T per iteration ($ITER iterations, exact), $nops NOPs (CPC timing model)"
    echo "  phase A: $per_a T per full-screen redraw ((A - A0) / $FULL)"
    echo "  image:   $image bytes (code + data + bss)"
    echo "$report"
fi
