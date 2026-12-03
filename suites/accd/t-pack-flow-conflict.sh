#!/system/bin/sh
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR:-/tmp}/flow-conflict.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0 F=0
check(){ if "$@"; then P=$((P+1)); else echo "FAIL $*"; F=$((F+1)); fi; }
for fn in _se_rd _se_int _se_ma _se_pack_flow; do eval "$(sed -n "/^$fn() {/,/^}/p" "$D/state-export.sh")"; done
ACC_PSY=$W; TMPDIR=$W; dataDir=$W
mkdir "$W/battery"
ampFactor_=1000000; _DPOL=-
echo Charging > "$W/battery/status"; echo 900000 > "$W/battery/current_now"
echo 'sv=4 confirmed=inverted cand= n=0' > "$W/.se-polarity"
check test "$(_se_pack_flow)" = unknown
_DPOL=+; echo -900000 > "$W/battery/current_now"
echo 'sv=4 confirmed=normal cand= n=0' > "$W/.se-polarity"
check test "$(_se_pack_flow)" = unknown
_DPOL=-; echo 900000 > "$W/battery/current_now"
echo 'sv=4 confirmed=normal cand= n=0' > "$W/.se-polarity"
check test "$(_se_pack_flow)" = charging
echo 'sv=4 confirmed=unstable cand= n=0' > "$W/.se-polarity"
check test "$(_se_pack_flow)" = unknown
echo 'sv=4 confirmed=inverted cand= n=0' > "$W/.se-polarity"
echo "1000000 $(($(date +%s)-10))" > "$W/.cc_then"
cc_now(){ echo "$counter"; }
counter=999000; check test "$(_se_pack_flow)" = drain
counter=1001000; check test "$(_se_pack_flow)" = charging
echo "pack-flow-conflict: $P passed, $F failed"
[ "$F" = 0 ]
