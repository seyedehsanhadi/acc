#!/system/bin/sh
# A thermal pause that the selected switch cannot enforce must still stop charging.
# Field report (sweet, M2101K6G, USB_PD): locked switch battery/charging_enabled cut the main
# charger only; the bq2597x charge pump kept -2.7 A flowing from 40.0 to 41.4 C over max_temp 40.

ID=t-thermal-lockfail
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }

execDir=${execDir:-/data/adb/vr25/acc}
AD=$execDir/accd.sh
MF=$execDir/misc-functions.sh
W=${W:-/data/local/tmp/t-thermal-lockfail}
rm -rf "$W"; mkdir -p "$W/battery" "$W/tmp" || exit 2
trap 'rm -rf "$W"' EXIT

xf() {
  awk -v fn="$1" '
    !f { if ($0 ~ "^[ \t]*" fn "\\(\\)[ \t]*\\{") { f=1; ind=""; s=$0
           while (substr(s,1,1)==" " || substr(s,1,1)=="\t") { ind=ind substr(s,1,1); s=substr(s,2) }
           closer=ind "}"; print } next }
    { print; if ($0==closer) exit }' "$2"
}

_s=$(xf leak_backstop "$AD")
[ -n "$_s" ] || { no "could not extract leak_backstop"; fin; }
eval "$_s"

TMPDIR=$W/tmp
chargingSwitch=(battery/charging_enabled 1 0 --)
capacity=(5 101 45 50 false)
temperature=(35 40 35 50)
batt_cap(){ $GAUGE && echo $CAP; }
present(){ $PLUG; }
_thermal_hold_active(){ $HOT; }
# sweet model: input_suspend stops charging only when ISWORKS; the pump node always does.
not_charging(){ { [ "$(cat battery/input_suspend)" = 1 ] && $ISWORKS; } || [ "$(cat bq/charging_enabled)" = 0 ]; }
warn_once_per(){ echo "$3" >> "$W/warn"; }
sw_blacklisted(){ return 1; }
CHG=false; in_charger_mode(){ $CHG; }
cd "$W" || exit 2
mkdir -p bq dc
reset(){
  echo 0 > battery/input_suspend; echo 0 > battery/charging_enabled; echo 1 > bq/charging_enabled; echo 1 > dc/input_suspend
  printf '%s\n' 'battery/charging_enabled 1 0' 'dc/input_suspend 0 1' 'bq/charging_enabled 1 0' 'battery/input_suspend 0 1' 'main/current_max 3000000 0' > tmp/ch-switches
  rm -f tmp/.leakcut tmp/.leakbad.* tmp/.leakcands tmp/.pausefail warn
  capacity=(5 101 45 50 false); CAP=35 HOT=true PLUG=true ISWORKS=true GAUGE=true
}
run(){ if leak_backstop >/dev/null 2>&1; then echo 0; else echo 1; fi; }
is(){ cat battery/input_suspend; }
bq(){ cat bq/charging_enabled; }

reset
[ "$(run)" = 1 ] && [ "$(is)" = 0 ] && [ "$(bq)" = 1 ] \
  && ok "hot but the switch has not failed yet: no backup cut, the switch gets its turn" \
  || no "backup cut fired before the selected switch was tried"

reset; touch tmp/.pausefail
r=$(run)
[ "$r" = 0 ] && [ "$(is)" = 1 ] && [ -f tmp/.leakcut ] \
  && ok "hot, switch failed, below the % limit: input_suspend cut engaged and held" \
  || no "hot, switch failed: charging left running (rc=$r input_suspend=$(is))"
grep -q '40' "$W/warn" 2>/dev/null && ! grep -q 'leaked past' "$W/warn" \
  && ok "warning names the temperature limit, not the % limit" \
  || no "warning text wrong: $(cat "$W/warn" 2>/dev/null)"
r=$(run)
[ "$r" = 0 ] && [ "$(is)" = 1 ] && ok "still hot next loop: the held cut is re-verified and kept" || no "cut dropped while still hot (rc=$r)"
HOT=false; r=$(run)
[ "$r" = 1 ] && [ "$(is)" = 0 ] && [ ! -f tmp/.leakcut ] && [ ! -f tmp/.pausefail ] \
  && ok "cooled below resume_temp: cut released, markers cleared" \
  || no "cooled: cut not released (rc=$r input_suspend=$(is))"

reset; touch tmp/.pausefail; run >/dev/null; PLUG=false; r=$(run)
[ "$r" = 1 ] && [ "$(is)" = 0 ] && [ ! -f tmp/.pausefail ] \
  && ok "unplugged while hot: cut released" || no "unplugged: cut kept (rc=$r)"

reset; touch tmp/.pausefail; ISWORKS=false; r=$(run)
[ "$r" = 0 ] && [ "$(is)" = 0 ] && [ "$(bq)" = 0 ] && [ -f tmp/.leakbad.battery_input_suspend ] \
  && ok "input_suspend re-enabled by firmware: reverted, the pump switch from ch-switches holds" \
  || no "fallback to the phone's own switch failed (rc=$r is=$(is) bq=$(bq))"
[ "$(cat battery/charging_enabled)" = 0 ] && ok "the configured switch is never written by the backstop" || no "backstop touched the configured switch"
[ "$(cat dc/input_suspend)" = 1 ] && ok "a node already at its cut value is foreign and left alone" || no "foreign cut node was rewritten"
r=$(run)
[ "$r" = 0 ] && [ "$(bq)" = 0 ] && ok "next loop: the pump cut is re-verified and kept" || no "pump cut dropped on the next loop (rc=$r)"
HOT=false; r=$(run)
[ "$r" = 1 ] && [ "$(bq)" = 1 ] && [ ! -f tmp/.leakcut ] \
  && ok "cooled: the pump switch is restored to its previous value" || no "pump switch not restored (bq=$(bq))"

reset; touch tmp/.pausefail; ISWORKS=false; echo 0 > bq/charging_enabled; echo 1 > bq/charging_enabled
printf '%s\n' 'main/current_max 3000000 0' > tmp/ch-switches; r=$(run)
[ "$r" = 1 ] && [ "$(is)" = 0 ] && ok "no binary candidate holds: nothing claimed, current nodes never used" || no "claimed a cut with no working node (rc=$r)"

reset; touch tmp/.pausefail; ISWORKS=false; mkdir -p x1 x2 x3
for d in x1 x2 x3; do echo 1 > $d/charging_enabled; done
printf '%s\n' 'x1/charging_enabled 1 0' 'x2/charging_enabled 1 0' 'x3/charging_enabled 1 0' 'bq/charging_enabled 1 0' > tmp/ch-switches
r1=$(run); r2=$(run)
[ "$r1" = 1 ] && [ "$r2" = 0 ] && [ "$(bq)" = 0 ] && [ "$(cat x1/charging_enabled)" = 1 ] \
  && ok "at most 3 new candidates per loop, the rest next loop; failed ones restored" \
  || no "candidate cap wrong (r1=$r1 r2=$r2 bq=$(bq))"

reset; touch tmp/.pausefail; ISWORKS=false; chargingSwitch=(battery/charging_enabled 1 0 bq/charging_enabled 1 0 --); r=$(run)
[ "$r" = 1 ] && [ "$(bq)" = 1 ] && ok "every node of a multi-node switch is excluded" || no "backstop wrote a node of the selected switch"
chargingSwitch=(battery/charging_enabled 1 0 --)

reset; touch tmp/.pausefail; CHG=true; r=$(run)
[ "$r" = 1 ] && [ "$(is)" = 0 ] && [ "$(bq)" = 1 ] && ok "offline charging mode: no backup cut (a cut there powers the phone off)" || no "backup cut fired in offline charging mode"
CHG=false
reset; touch tmp/.pausefail; capacity=(5 101 4000 4100 false); r=$(run)
[ "$r" = 0 ] && [ "$(is)" = 1 ] && ok "millivolt pause mode still gets the thermal cut" || no "mV mode: no thermal cut (rc=$r)"
HOT=false; r=$(run)
[ "$r" = 1 ] && [ "$(is)" = 0 ] && ok "millivolt mode: cut released on cooling" || no "mV mode: cut not released"
reset; capacity=(5 101 4000 4100 false); r=$(run)
[ "$r" = 1 ] && [ "$(is)" = 0 ] && ok "millivolt mode without a thermal failure: untouched, as before" || no "mV mode changed without a thermal failure"

reset; touch tmp/.pausefail; GAUGE=false; r=$(run)
[ "$r" = 0 ] && [ "$(is)" = 1 ] && ok "unreadable gauge: the thermal cut still applies" || no "unreadable gauge blocked the thermal cut"

reset; touch tmp/.pausefail; HOT=false; CAP=52; r=$(run)
[ "$r" = 0 ] && [ "$(is)" = 1 ] && ok "capacity leak path unchanged (52% over a 50% pause)" || no "capacity leak path broke (rc=$r)"
CAP=50; r=$(run)
[ "$r" = 1 ] && [ "$(is)" = 0 ] && ok "capacity leak released back at the limit" || no "capacity leak not released"

_d=$(xf disable_charging "$MF")
printf '%s\n' "$_d" | awk '/\.pausefail/{t=1} /return 7/{if(t)f=1} END{exit !f}' \
  && ok "disable_charging marks .pausefail before reporting total failure" \
  || no "disable_charging does not mark .pausefail on total failure"
printf '%s\n' "$_d" | awk '/rm -f \$TMPDIR\/\.pausefail/{r=1} /chDisabledByAcc=true/{if(r)f=1} END{exit !f}' \
  && ok "a confirmed pause clears .pausefail" \
  || no "a confirmed pause does not clear .pausefail"
reset; HOT=false; CAP=63; chDisabledByAcc=true; _lbBase=63; r=$(run)
[ "$r" = 1 ] && [ "$(is)" = 0 ] && [ ! -s "$W/warn" ]   && ok "sweet: limit lowered below the battery while the switch holds idle: no cut, no leak warning"   || no "a lowered limit was reported as a leak"
reset; HOT=false; CAP=64; chDisabledByAcc=true; _lbBase=63; r=$(run)
[ "$r" = 0 ] && grep -q 'leaked past' "$W/warn"   && ok "the battery rising after the pause is still caught as a leak"   || no "a real leak above the limit was missed"
reset; HOT=false; CAP=63; chDisabledByAcc=false; _lbBase=; r=$(run)
[ "$r" = 1 ] && [ ! -s "$W/warn" ]   && ok "limit lowered while still charging: the normal pause runs first"   || no "the backstop jumped ahead of the normal pause"
reset; touch tmp/.pausefail; HOT=false; CAP=63; chDisabledByAcc=false; _lbBase=; r=$(run)
[ "$r" = 0 ]   && ok "a pause that could not be confirmed still gets the backup cut"   || no "a failed pause lost its backup cut"
fin
