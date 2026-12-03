#!/system/bin/sh
# Execute the production current-cap path with private controls and physical-flow evidence.
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR:-/tmp}/restrict-flow.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0 F=0
check(){ if "$@"; then P=$((P+1)); else echo "FAIL $*"; F=$((F+1)); fi; }
reject(){ ! "$@"; }
eval "$(sed -n '/^apply_on_plug() {/,/^}/p' "$D/misc-functions.sh")"
for fn in _se_int _se_ma; do eval "$(sed -n "/^$fn() {/,/^}/p" "$D/state-export.sh")"; done
TMPDIR=$W/t; dataDir=$W/d; PS=$W/ps
mkdir -p "$TMPDIR" "$dataDir" "$PS/qcom-battery" "$PS/main"
applyOnPlug=(); maxChargingVoltage=(); chargingSwitch=(battery/charging_enabled 1 0 --)
isAccd=true; ampFactor_=1000000
write(){ local v; v=$(eval echo "$1"); printf '%s\n' "$v" > "$2"; }
_wlog(){ :; }
warn_once_per(){ :; }
read_status(){ echo "$status"; }
current_now(){ echo "$current"; }
_se_pack_flow(){ echo "$flow"; }
_vbus_mv(){ echo 5000; }
reset(){
  rm -f "$dataDir/.restrict-nobind"* "$TMPDIR/.rq-over"*
  echo 500000 > "$PS/qcom-battery/restrict_cur"
  echo 1 > "$PS/qcom-battery/restrict_chg"
  echo 1500000 > "$PS/main/input_current_limit"
  true > "$TMPDIR/.mcc-custom"
  maxChargingCurrent=(500 "$PS/qcom-battery/restrict_cur::500000::1000000" main/input_current_limit::500000::1500000)
  status=Charging; current=1000000; flow=charging; chDisabledByAcc=false
}
ticks(){ for step in 1 2 3; do apply_on_plug value; done; }
reset; flow=drain; ticks
check reject test -e "$dataDir/.restrict-nobind"
check test "$(cat "$PS/main/input_current_limit")" = 1500000
reset; flow=unknown; ticks
check reject test -e "$dataDir/.restrict-nobind"
reset; chDisabledByAcc=true; ticks
check reject test -e "$dataDir/.restrict-nobind"
reset; ticks
check test -s "$dataDir/.restrict-nobind"
check grep -q '^v2 ' "$dataDir/.restrict-nobind"
check test "$(cat "$PS/main/input_current_limit")" = 400000
reset; current=-1000000; ticks
check test -s "$dataDir/.restrict-nobind"
reset; apply_on_plug; apply_on_plug; flow=drain; apply_on_plug
flow=charging; apply_on_plug
check reject test -e "$dataDir/.restrict-nobind"
reset; apply_on_plug; apply_on_plug
maxChargingCurrent=(600 "$PS/qcom-battery/restrict_cur::600000::1000000" main/input_current_limit::600000::1500000)
apply_on_plug
check reject test -e "$dataDir/.restrict-nobind"
reset; apply_on_plug; apply_on_plug
rm "$PS/qcom-battery/restrict_chg"; apply_on_plug
echo 1 > "$PS/qcom-battery/restrict_chg"; apply_on_plug
check reject test -e "$dataDir/.restrict-nobind"
reset; echo 'battery 1000 mA with restrict_cur at 500000' > "$dataDir/.restrict-nobind"
flow=drain; ticks
check grep -q '^battery 1000 ' "$dataDir/.restrict-nobind"
check test "$(cat "$PS/main/input_current_limit")" = 400000
reset; echo 'v2 battery 1000 mA with restrict_cur at 500000' > "$dataDir/.restrict-nobind"
flow=drain; apply_on_plug
check test -s "$dataDir/.restrict-nobind"
check test "$(cat "$PS/main/input_current_limit")" = 400000
echo "restrict-flow: $P passed, $F failed"
[ "$F" = 0 ]
