#!/system/bin/sh
# BatteryService simulation must be reported separately from hardware power flow.
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR_T:-${TMPDIR:-/data/local/tmp}}/framework-report.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0; F=0
ok(){ P=$((P+1)); echo "PASS $*"; }
no(){ F=$((F+1)); echo "FAIL $*"; }
fn=$(sed -n '/^_diag_framework() {/,/^}/p' "$D/diag-collect.sh")
if [ -z "$fn" ]; then echo 'FAIL frozen framework state is not assessed'; exit 1; fi
eval "$fn"
mkdir -p "$W/battery" "$W/runtime"
T=$W/runtime; _PSB=$W/battery; _V_cap='5 101 86 95 true'
printf '%s\n' Charging > "$W/battery/status"
printf '%s\n' 60 > "$W/battery/capacity"
printf '%s\n' 3332 > "$W/battery/current_now"
printf '%s\n' 2605203 > "$W/battery/charge_counter"
cat > "$W/framework" <<'EOF'
captured_epoch=1000
Current Battery Service state:
  (UPDATES STOPPED -- use 'reset' to restart)
  AC powered: true
  Charge counter: 3836457
  status: 2
  level: 61
EOF
touch "$T/.mask-on" "$T/.dsys-override"
out=$(_diag_framework "$W/framework")
printf '%s' "$out" | grep -q 'updates=stopped' && ok 'detects frozen charging snapshot even when status is charging' || no 'frozen snapshot hidden'
printf '%s' "$out" | grep -q 'capacity_mask=true' && ok 'shows requested masking policy' || no 'mask policy absent'
printf '%s' "$out" | grep -q 'status=2.*level=61.*counter=3836457' && ok 'keeps framework evidence' || no 'framework evidence missing'
printf '%s' "$out" | grep -q 'status=Charging.*level=60.*current_raw=3332.*counter_raw=2605203' && ok 'keeps independent hardware evidence without guessing units' || no 'hardware evidence missing'
printf '%s' "$out" | grep -q 'vendor charging details' && ok 'names the unrefreshed vendor fields limitation' || no 'mask limitation absent'
printf '%s' "$out" | grep -q 'captured_epoch=1000' && ok 'retains framework sample timestamp' || no 'capture time absent'
_V_cap='5 101 86 95 false'; rm -f "$T/.mask-on" "$T/.dsys-override"
out=$(_diag_framework "$W/framework")
printf '%s' "$out" | grep -q 'ACC mask marker=no.*override marker=no' && ok 'does not assign unowned simulation to ACC' || no 'unowned override assigned to ACC'
printf '%s' "$out" | grep -q 'disabling Capacity Mask' && no 'advises disabling an already disabled mask' || ok 'unowned freeze has no mask-disable advice'
sed '/UPDATES STOPPED/d' "$W/framework" > "$W/live"
out=$(_diag_framework "$W/live")
printf '%s' "$out" | grep -q 'updates=live' && ok 'recognizes live framework updates' || no 'live state missing'
printf '%s' "$out" | grep -q 'vendor charging details' && no 'warns about freeze when updates are live' || ok 'no freeze warning for live data'
: > "$W/empty"; out=$(_diag_framework "$W/empty")
printf '%s' "$out" | grep -q 'updates=unknown' && ok 'missing snapshot is unknown, never live' || no 'missing snapshot mislabeled'
# Exercise the actual quick-tier selector, not its source text.
eval "$(sed -n '/^_QUICK=/,/^# opt-in verbose/p' "$D/diag-collect.sh" | sed '$d')"
MODE=quick
echo "t-framework-report: $P passed, $F failed"
[ "$F" = 0 ]
