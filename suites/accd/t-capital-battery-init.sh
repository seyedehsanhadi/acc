#!/system/bin/sh
# FIELD REPORT (Huawei STK-L22, rc25, 2026-09-30): the supply is "Battery", not "battery". accd read
# /sys/class/power_supply/battery/capacity with a bare $(cat ...) at init, the cat failed, and set -e
# ended the daemon on every start: exit code 1, no flight log, charging unmanaged since rc21.
ID=t-capital-battery-init
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }
AD=${execDir:-${0%/*}/../../install}/accd.sh
[ -f "$AD" ] || { no "accd.sh not found"; fin; }
blk=$(sed -n '/^  case "\${battCapacity:-battery\/capacity}" in/,/^  _icl=; /p' "$AD")
[ -n "$blk" ] || { no "init level block not found"; fin; }
W=${TMPDIR:-/data/local/tmp}/$ID.$$; mkdir -p "$W"; echo 42 > "$W/capacity"
out=$( set -eu; battCapacity=$W/missing; eval "$blk"; echo "alive:${_icl:-empty}" ) 2>/dev/null
[ "$out" = alive:empty ] && ok "a missing level node leaves the daemon alive" || no "daemon would exit on a missing level node ($out)"
out=$( set -eu; battCapacity=$W/capacity; eval "$blk"; echo "alive:${_icl:-empty}" ) 2>/dev/null
[ "$out" = alive:42 ] && ok "the resolved battCapacity path is read" || no "resolved path not read ($out)"
grep -nE '=\$\(cat /sys/class/power_supply/battery/[^)]*\)[[:space:]]*$' "$AD" | grep -v '||' > "$W/bare"
[ -s "$W/bare" ] && no "bare hardcoded battery reads left: $(cat "$W/bare")" || ok "no bare hardcoded battery/ read can end the daemon"
rm -rf "$W"
fin
