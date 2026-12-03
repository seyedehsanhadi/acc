#!/system/bin/sh
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR:-/tmp}/diag-cause.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0 F=0
check(){ if "$@"; then P=$((P+1)); else echo "FAIL $*"; F=$((F+1)); fi; }
reject(){ ! "$@"; }
_PSB=$W; _vn=0; _V_swn=battery/charging_enabled
echo 14 > "$W/charge_control_limit"; echo 16 > "$W/charge_control_limit_max"
dumpsys(){ echo 'Thermal Status: 0'; }
thermal=$(sed -n '/^  _V_ccl=$(cat/,/^  ;; esac/p' "$D/diag-collect.sh")
[ -n "$thermal" ] || exit 2
eval "$thermal" > "$W/report"
check grep -q '14 of 16' "$W/report"
check reject grep -Eq 'NOT ACC|ROM is limiting|never writes' "$W/report"
check grep -qi 'unproven\|not established' "$W/report"
status=$(sed -n '/^  if .*status=Charging at /p' "$D/diag-collect.sh")
[ -n "$status" ] || exit 2
_V_batt=65; _V_pause=60; _V_status=Charging; _susp=0
eval "$status" > "$W/report"
check reject grep -q 'overcharging now' "$W/report"
check grep -qi 'confirm\|unproven' "$W/report"
echo "diag-cause-evidence: $P passed, $F failed"
[ "$F" = 0 ]
