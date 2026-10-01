ID=t-force-below-limit-holds
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }

execDir=${execDir:-/data/adb/vr25/acc}
AC=$execDir/acc.sh
[ -f "$AC" ] || { no "missing $AC"; fin; }

_ac=$(sed 's/^[[:space:]]*#.*//' "$AC")
_blk=$(printf '%s\n' "$_ac" | sed -n '/^[[:space:]]*_hold=false/,/^[[:space:]]*esac/p')
[ -n "$_blk" ] || { no "no _hold block in acc -f"; fin; }

try(){ auto=false; cap=$1; set -A capacity 5 50 $(( $2 - 5 )) $2 false 2>/dev/null || capacity=(5 50 $(( $2 - 5 )) $2 false); eval "$_blk"; echo "$_hold $auto"; }

[ "$(try 75 85)" = "true true" ] && ok "-f 75 under limit 85 holds until unplug" || no "-f 75 under limit 85 -> $(try 75 85)"
[ "$(try 85 85)" = "false false" ] && ok "-f 85 at limit 85 keeps the reach-target end" || no "-f 85 at 85 -> $(try 85 85)"
[ "$(try 100 85)" = "false false" ] && ok "-f 100 over limit 85 keeps the reach-target end" || no "-f 100 at 85 -> $(try 100 85)"
[ "$(try 75 4200)" = "false false" ] && ok "a voltage limit (4200 mV) is not compared as a percent" || no "-f 75 vs 4200 mV -> $(try 75 4200)"

printf '%s\n' "$_ac" | grep -qE '^[[:space:]]*\$_hold \|\| printf .*_ge_pause_cap.*_reexec' \
  && ok "the reach-target hook is skipped while holding" \
  || no "the reach-target hook still fires on a below-limit target, so it charges on to the limit"
printf '%s\n' "$_ac" | grep -qE '^[[:space:]]*! \$auto \|\| printf .*! online' \
  && ok "the unplug hook is written when auto is set" \
  || no "the unplug hook is gone - a hold would never end"
fin
