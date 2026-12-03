#!/system/bin/sh
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR:-/tmp}/thermal-evidence.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0 F=0
check(){ if "$@"; then P=$((P+1)); else echo "FAIL $*"; F=$((F+1)); fi; }
reject(){ ! "$@"; }
prog=$(sed -n '/awk -F, -v T="$_cfgT"/,/^      }'"'"'/p' "$D/diag-collect.sh" | sed '1d;$d'; echo '}')
printf '%s\n' '1000,47,1035700,Charging,1,1,false,loop,4900,,DCP,500,85,50,55,100' '1004,47,1034100,Charging,1,1,false,loop,4900,,DCP,500,85,50,55,104' '1018,47,3100,Discharging,1,1,true,loop,5100,,DCP,460,85,50,55,118' > "$W/flight"
report(){ awk -F, -v T='45 50 40 55' -v C='5 101 70 85 false' -v CM=0 -v FL="$W/flight" "$prog" "$W/flight" > "$W/out"; }
report
check reject grep -Eq 'did not pause|limit WORKED|stopped every time' "$W/out"
check grep -q 'consecutive hot' "$W/out"
# A single hot row at EOF cannot certify a cutoff, either.
head -1 "$W/flight" > "$W/one"; mv "$W/one" "$W/flight"; report
check reject grep -Eq 'did not pause|limit WORKED|stopped every time' "$W/out"
printf '%s\n' '1000,47,1035700,Charging,1,1,false,loop,4900,,DCP,550,85,50,55,100' > "$W/flight"; report
check reject grep -q 'NO entry means it did not fire' "$W/out"
# Run the actual decision functions with a separate recorder: logging must not alter policy.
for fn in _thermal_trace _thermal_hold_active _temp_hold; do
  eval "$(sed -n "/^  $fn() {/,/^  }/p" "$D/accd.sh")"
done
dataDir=$W; mkdir "$W/logs"; temp=battery/temp
temperature=(45 50 40 55); mtReached=false
temperature_now(){ echo "$reading"; }
reading=500; check _thermal_hold_active; check test "$mtReached" = true
reading=490; check _thermal_hold_active
reading=401; check _thermal_hold_active
reading=400; check reject _thermal_hold_active
check test "$mtReached" = true
reading=490; check reject _temp_hold
reading=500; check _temp_hold
check grep -q 'predicate=hysteresis.*temp_deci_c=400.*result=free' "$W/logs/thermal-decisions.log"
check grep -q 'predicate=max-guard.*temp_deci_c=500.*result=hold' "$W/logs/thermal-decisions.log"
n=$(wc -l < "$W/logs/thermal-decisions.log" 2>/dev/null)
_temp_hold; check test "$(wc -l < "$W/logs/thermal-decisions.log" 2>/dev/null)" = "$n"
# A logging failure must not defeat a thermal hold.
dataDir=$W/not-a-directory; echo x > "$dataDir"
reading=400; _temp_hold; reading=500; check _temp_hold
echo "thermal-evidence: $P passed, $F failed"
[ "$F" = 0 ]
