#!/usr/bin/env bash
# cpc-stress.sh [-u] [-l "<shift> ..."] <mode token> <cell model> <asset .asm files...>
#
# Builds tests/cpc/test_cpc_stress.c with the CPC library for one configuration
# (mode token x cell model), runs it under z88dk-ticks and compares its trail
# (one "T <step> <hash>" line per step) with the committed baseline
# tests/refs/cpc/stress/<mode>_<cell model>.trail.  Prints one line:
#   STRESS <mode> <cell model>: PASS (<n> steps, hash <h>)
#   STRESS <mode> <cell model>: FAIL - first differing step <k> | <why>
# and exits 1 on a failure.
#   -u   write the baseline instead (a deliberate rendering change only)
#   -l   link layouts: link the same objects again at origin 0x1200 + <shift>
#        for every shift given, each run with another interrupt period, and
#        require the baseline trail from every one (the hashes depend neither
#        on where the program is nor on where the interrupts fall)
# The compiler flags come from the environment: CPC_CFLAGS (the Makefile's, for
# the library and the assets) and STRESS_CFLAGS (for the scenario itself).
# Objects are kept in build/ticks/stress_<mode>_<cm>/ and rebuilt when a source,
# a header or a CPC include is newer.  Make targets: cpc-stress, cpc-stress-layouts.
set -euo pipefail

update=; layouts=
while [ $# -gt 0 ]; do
    case "$1" in
        -u) update=1; shift ;;
        -l) layouts="$2"; shift 2 ;;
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
COUNTER=40000000000     # bound for a run that never reaches its end
tag="${mode}_${cm}"
dir="build/ticks/stress_$tag"
ref="tests/refs/cpc/stress/$tag.trail"
mkdir -p "$dir"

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
    [ $(( 0x$tail )) -le $(( 0x6200 )) ] || { echo "STRESS $mode $cm: FAIL - the program (to 0x$tail) overlaps the arena (0x6200)"; exit 1; }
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
        echo "no trail ($(grep -a -m1 -v '^T ' "${1%.trail}.out" || echo 'z88dk-ticks printed nothing'))"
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
if [ -z "$layouts" ]; then
    echo "STRESS $mode $cm: PASS ($summary)"
    exit 0
fi
n=0
for sh in $layouts; do
    org=$(printf '0x%04X' $(( ORG + sh )))
    period=$(( PERIOD + 2 * sh + 1 ))
    link "$org" "$dir/layout"
    run "$org" "$dir/layout" "$period"
    if ! cmp -s "$ref" "$dir/layout.trail"; then
        echo "STRESS LAYOUTS $mode $cm: FAIL - origin $org, interrupt period $period: $(why "$dir/layout.trail")"; exit 1
    fi
    n=$((n + 1))
done
echo "STRESS LAYOUTS $mode $cm: PASS ($n layouts, $summary)"
