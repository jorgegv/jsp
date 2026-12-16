#!/usr/bin/env bash
# build.sh <outdir> <name> <lib/cpc source dir> <mode token> <pixel|byte> [z80asm options]
#
# Assembles tools/cpc-oracle/harness.asm and every lib/cpc/*.asm of <source dir>
# for one CPC configuration into <outdir>/<name>.bin + <outdir>/<name>.map,
# linked at 0x1200.  The sources are copied to <outdir>/<name>.src/lib/cpc first
# (lib/cpc/jsp_frame.asm includes "lib/cpc/jsp_cpc_geom.inc" by that path), so
# nothing is written beside them; that copy is deleted after the build.  Options go to the assembler (harness:
# -DREGSIZE=n).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="$1"; name="$2"; src="$3"; mode="$4"; cm="$5"; shift 5
case "$mode" in
    2) def=CPC_MODE2; ph=7 ;;           1) def=CPC_MODE1; ph=3 ;;
    1_mono) def=CPC_MODE1_MONO; ph=3 ;; 0) def=CPC_MODE0; ph=1 ;;
    2_fast) def=CPC_MODE2_FAST; ph=0 ;; 0_fast) def=CPC_MODE0_FAST; ph=0 ;;
    1_fast) def=CPC_MODE1_FAST; ph=0 ;; 1_imask) def=CPC_MODE1_IMASK; ph=3 ;;
    0_imask) def=CPC_MODE0_IMASK; ph=1 ;;
    *) echo "unknown mode token $mode" >&2; exit 1 ;;
esac
case "$cm" in
    pixel) cdef=JSP_CELL_MODEL_PIXEL ;; byte) cdef=JSP_CELL_MODEL_BYTE ;;
    *) echo "unknown cell model $cm" >&2; exit 1 ;;
esac
# the table addresses of the configuration, as the library build places them
# (JSP_CPC_*_ADDR, include/jsp_config.h)
addr() {
    local e
    e=$(printf '#include "jsp_config.h"\n%s\n' "$1" \
        | "${HOSTCC:-cc}" -E -P -x c -I"$here/../../include" -DJSP_TARGET_CPC -D$def -D$cdef -) || exit 1
    echo $(( $(printf '%s\n' "$e" | tail -n1) ))
}
rot=$(addr JSP_CPC_ROTTBL_ADDR); btt=$(addr JSP_CPC_BTT_ADDR)     # one per assignment:
dtt=$(addr JSP_CPC_DTT_ADDR); ftt=$(addr JSP_CPC_FTT_ADDR)        # set -e sees each failure
layout="-DHARNESS_ROTTBL=$rot -DHARNESS_BTT=$btt -DHARNESS_DTT=$dtt -DHARNESS_FTT=$ftt"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
bd="$out/$name.src"
rm -rf "$bd"
mkdir -p "$bd/lib/cpc"
cp "$here/harness.asm" "$bd/"
cp "$src"/*.asm "$src"/*.inc "$bd/lib/cpc/"
cd "$bd"
files=$(ls lib/cpc/*.asm)
# shellcheck disable=SC2086
LANG=C z88dk-z80asm -b -m -r0x1200 -I. -Ilib/cpc -DJSP_TARGET_CPC -D$def -D$cdef -DROTTBL_PHASES=$ph $layout "$@" \
    -o"$out/$name.bin" harness.asm $files
# z80asm names the map after the first source file
[ -f harness.map ] && mv harness.map "$out/$name.map"
[ -f "$out/$name.map" ] || { echo "no map for $name" >&2; exit 1; }
# the copied sources and the objects are not needed any more: a run builds
# thousands of these trees, so they go (the .bin and .map stay)
cd "$out"
rm -rf "$bd"
