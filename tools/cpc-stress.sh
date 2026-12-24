#!/usr/bin/env bash
# cpc-stress.sh [-u] [-l "[<shift> ...]"] <mode token> <cell model> <asset .asm files...>
#
# Builds tests/cpc/test_cpc_stress.c with the CPC library for one configuration
# (mode token x cell model), runs it under z88dk-ticks and compares its trail
# (one "T <step> <hash>" line per step) with the committed baseline
# tests/refs/cpc/stress/<mode>_<cell model>[_lone].trail.  Prints one line:
#   STRESS <mode> <cell model>: PASS (<n> steps, hash <h>)
#   STRESS <mode> <cell model>: FAIL - first differing step <k> | <why>
# and exits 1 on a failure.
#   -u   write the baseline instead (a deliberate rendering change only)
#   -l   link layouts: link the same objects again at origin 0x1200 + <shift>
#        for every layout tools/cpc-stress-layouts.pl derives from the map of
#        the normal build (every data object of the library across a page
#        boundary at every byte offset, tables at every offset of an entry), or
#        for the shifts given only, each run with another interrupt period;
#        every layout is checked to put its objects on the boundary, and must
#        give the baseline trail (the hashes depend neither on where the program
#        is nor on where the interrupts fall).  One line per layout, then
#          STRESS LAYOUTS <mode> <cell model>: PASS (<n> layouts, ...)
# The compiler flags come from the environment: CPC_CFLAGS (the Makefile's, for
# the library and the assets) and STRESS_CFLAGS (for the scenario itself).
# Objects are kept in build/ticks/stress_<mode>_<cm>/ (-l: stress-layouts_...,
# so that the two can run at once) and rebuilt when a source, a header or a CPC
# include is newer, all of them when the flags change.  Make targets:
# cpc-stress, cpc-stress-layouts.
set -euo pipefail

update=; do_layouts=; layouts=
while [ $# -gt 0 ]; do
    case "$1" in
        -u) update=1; shift ;;
        -l) do_layouts=1; layouts="$2"; shift 2 ;;
        *) break ;;
    esac
done
mode="$1"; cm="$2"; shift 2
assets="$*"
: "${CPC_CFLAGS:?CPC_CFLAGS not set}"
: "${STRESS_CFLAGS:?STRESS_CFLAGS not set}"
TICKS="${TICKS:-z88dk-ticks}"
ORG=0x1200
PERIOD=1999             # T-states between interrupts (a prime: they fall everywhere)
ARENA=0x6700            # ARENA_START of tests/cpc/test_cpc_stress.c
lone=                   # JSP_LONE_SPRITES (LONE=1): a baseline of its own, as fewer lines are written
case "$CPC_CFLAGS" in *JSP_LONE_SPRITES*) ARENA=0x7300; lone=_lone ;; esac
COUNTER=6000000000      # bound for a run that never reaches its end (a whole run: 2.1e9-2.9e9 T)
tag="${mode}_${cm}$lone"
dir="build/ticks/stress${do_layouts:+-layouts}_$tag"
ref="tests/refs/cpc/stress/$tag.trail"
mkdir -p "$dir"
# the object cache is only good for the flags it was built with
flags="$CPC_CFLAGS | $STRESS_CFLAGS | $assets | $(command -v zcc)"
if [ "$(cat "$dir/flags" 2>/dev/null)" != "$flags" ]; then
    rm -f "$dir"/*.o
    printf '%s\n' "$flags" > "$dir/flags"
fi

deps=$(ls include/*.h lib/cpc/*.inc)
newest_dep=$(ls -t $deps | head -n1)
objs=()
compile() {     # compile <src> <flags...>
    local src="$1"; shift
    local obj="$dir/$(echo "$src" | tr '/' '_' | sed 's/\.[a-z]*$//').o"
    if [ ! -f "$obj" ] || [ "$src" -nt "$obj" ] || [ "$newest_dep" -nt "$obj" ]; then
        rm -f "$obj"
        # shellcheck disable=SC2086
        zcc +cpc -compiler=sdcc "$@" -c "$src" -o "$obj" 2>&1 | grep -v 'EVELYN' >&2 || true
        [ -f "$obj" ] || { echo "STRESS $mode $cm: FAIL - $src does not build"; exit 1; }
        touch "$obj"
    fi
    objs+=("$obj")
}
# shellcheck disable=SC2086
compile tests/cpc/test_cpc_stress.c $STRESS_CFLAGS
for s in lib/*.c lib/*.asm lib/cpc/*.asm $assets; do
    # shellcheck disable=SC2086
    compile "$s" $CPC_CFLAGS
done

# link <org> <out base>
link() {
    rm -f "$2.bin" "$2.map"
    # shellcheck disable=SC2086
    zcc +cpc -compiler=sdcc $CPC_CFLAGS -crt0=tests/cpc/ticks_crt0.asm \
        -pragma-define:CRT_ORG_CODE="$1" "${objs[@]}" -o "$2.bin" -m >/dev/null 2>&1 \
        || { echo "STRESS $mode $cm: FAIL - link at $1"; exit 1; }
    local tail
    tail=$(sed -n 's/^__tail *= *\$\([0-9A-Fa-f]*\).*/\1/p' "$2.map")
    [ $(( 0x$tail )) -le $(( ARENA )) ] || { echo "STRESS $mode $cm: FAIL - the program (to 0x$tail) overlaps the arena ($ARENA)"; exit 1; }
}

# run <org> <out base> <period> : the trail goes to <out base>.trail
run() {
    "$TICKS" -x "$2.map" -l "$1" -iochar 35 -int "$3" -end ticks_exit -counter "$COUNTER" "$2.bin" \
        </dev/null > "$2.out" 2>&1 || true
    grep -a -x -E 'T [0-9]+ [0-9A-F]{8}|STRESS steps=[0-9]+ hash=[0-9A-F]{8}|END' "$2.out" > "$2.trail" || true
}

# why <trail> : what is wrong with it (not the baseline)
why() {
    if ! grep -q '^T ' "$1"; then
        # the first other line z88dk-ticks printed, escaped (cat -v): a run gone wrong may print binary
        local first
        first=$(grep -a -m1 -v '^T ' "${1%.trail}.out" | head -c 200 | LC_ALL=C cat -v || true)
        echo "no trail (${first:-z88dk-ticks printed nothing})"
    else
        local k
        k=$(diff "$ref" "$1" | awk '/^[<>] T /{ print $3; exit }')
        local w="first differing step ${k:-none}"
        grep -q -x END "$1" || w="$w (the run did not reach END)"
        echo "$w"
    fi
}

link "$ORG" "$dir/stress"
run "$ORG" "$dir/stress" "$PERIOD"
trail="$dir/stress.trail"
summary=$(sed -n 's/^STRESS steps=\(.*\) hash=\(.*\)$/\1 steps, hash \2/p' "$trail")

if [ -n "$update" ]; then
    grep -q -x END "$trail" || { echo "STRESS $mode $cm: FAIL - baseline not updated: $(why "$trail")"; exit 1; }
    mkdir -p "$(dirname "$ref")"
    cp "$trail" "$ref"
    echo "STRESS $mode $cm: baseline updated ($summary)"
    exit 0
fi
[ -f "$ref" ] || { echo "STRESS $mode $cm: FAIL - no baseline $ref (STRESS_UPDATE=1 writes it)"; exit 1; }
if ! cmp -s "$ref" "$trail" || ! grep -q -x END "$trail"; then
    echo "STRESS $mode $cm: FAIL - $(why "$trail")"; exit 1
fi
if [ -z "$do_layouts" ]; then
    echo "STRESS $mode $cm: PASS ($summary)"
    exit 0
fi
# shellcheck disable=SC2086
perl tools/cpc-stress-layouts.pl "$dir/stress.map" $layouts > "$dir/layouts.list" \
    || { echo "STRESS LAYOUTS $mode $cm: FAIL - no layout list"; exit 1; }
n=0
while read -r sh org what <&3; do
    org=$(printf '0x%04X' "$org")
    period=$(( PERIOD + 2 * sh + 1 ))
    link "$org" "$dir/layout"
    # shellcheck disable=SC2086
    perl tools/cpc-stress-layouts.pl --check "$dir/layout.map" $what \
        || { echo "STRESS LAYOUTS $mode $cm: FAIL - layout +$sh ($what) does not put its objects on a page boundary"; exit 1; }
    run "$org" "$dir/layout" "$period"
    if ! cmp -s "$ref" "$dir/layout.trail"; then
        echo "STRESS LAYOUTS $mode $cm: FAIL - origin $org (+$sh: $what), interrupt period $period: $(why "$dir/layout.trail")"; exit 1
    fi
    printf '  +%-3s  %s\n' "$sh" "$what"
    n=$((n + 1))
done 3< "$dir/layouts.list"
echo "STRESS LAYOUTS $mode $cm: PASS ($n layouts, $summary)"
