#!/system/bin/sh
# moto g86 5G (nice, mt6878): a 275 mA cap was also written to primary_chg/input_current_limit (mA)
# and primary_chg/current_max, so the charger input sat at 275 mA x 5 V, about the phone's own load:
# plugged at 32% the battery stayed at 0 mA ("idle") below the resume level. At 500 mA it flipped
# between charging, draining and idle with screen load. mtk-master-charger/constant_charge_current_max
# held the cap (the next write read back 275000), so the battery-side limit was already in place.
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR:-/tmp}/mtk-fcc.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0 F=0
check(){ if "$@"; then P=$((P+1)); echo "PASS $*"; else echo "FAIL $*"; F=$((F+1)); fi; }
reject(){ ! "$@"; }
eval "$(tr -d '\r' < "$D/misc-functions.sh" | sed -n '/^apply_on_plug() {/,/^}/p')"
for fn in _se_int _se_ma; do eval "$(tr -d '\r' < "$D/state-export.sh" | sed -n "/^$fn() {/,/^}/p")"; done
TMPDIR=$W/t; dataDir=$W/d; PS=$W/ps
mkdir -p "$TMPDIR" "$dataDir" "$PS/mtk-master-charger" "$PS/primary_chg" "$PS/main"
applyOnPlug=(); maxChargingVoltage=(); chargingSwitch=(mtk-master-charger/current_max 0 1 --)
isAccd=true; ampFactor_=1000000
RO=
write(){ local v; v=$(eval echo "$1"); [ "$2" = "$RO" ] && return 0; printf '%s\n' "$v" > "$2"; }
_wlog(){ :; }; warn_once_per(){ :; }
read_status(){ echo "$status"; }
current_now(){ echo "$current"; }
_se_pack_flow(){ echo "$flow"; }
_vbus_mv(){ echo 5000; }
M=$PS/mtk-master-charger/constant_charge_current_max
ICL=$PS/primary_chg/input_current_limit; CM=$PS/primary_chg/current_max; CC=$PS/primary_chg/constant_charge_current
nice(){
  rm -rf "$TMPDIR" "$dataDir"; mkdir -p "$TMPDIR" "$dataDir"; RO=
  echo 5500000 > "$M"; echo 3000 > "$ICL"; echo 3225000 > "$CM"; echo 3150 > "$CC"
  true > "$TMPDIR/.mcc-custom"
  maxChargingCurrent=(${1:-275} mtk-master-charger/constant_charge_current_max::${1:-275}000::5500000 primary_chg/constant_charge_current::${1:-275}::3150 primary_chg/current_max::${1:-275}000::3225000 primary_chg/input_current_limit::${1:-275}::3000)
  status=Charging; current=${2:-270000}; flow=charging; chDisabledByAcc=false
}
ticks(){ for step in 1 2 3; do apply_on_plug value; done; }

nice; ticks
check test "$(cat "$M")" = 275000
check test "$(cat "$CC")" = 275
check test "$(cat "$ICL")" = 3000
check test "$(cat "$CM")" = 3225000
check reject test -e "$dataDir/.mtkfcc-nobind"
check reject test -e "$TMPDIR/.mccrej-${ICL//\//_}"
check reject test -e "$TMPDIR/.mccrej-${CM//\//_}"

nice 500 450000; ticks
check test "$(cat "$M")" = 500000
check test "$(cat "$ICL")" = 3000

nice 275 2000000; ticks
check test -s "$dataDir/.mtkfcc-nobind"
apply_on_plug value
check test "$(cat "$ICL")" = 275
check test "$(cat "$CM")" = 275000

nice; echo 'battery 2000 mA with constant_charge_current_max at 275000' > "$dataDir/.mtkfcc-nobind"; ticks
check test "$(cat "$ICL")" = 275

nice 275 2000000; flow=drain; ticks
check reject test -e "$dataDir/.mtkfcc-nobind"
nice 275 2000000; chDisabledByAcc=true; ticks
check reject test -e "$dataDir/.mtkfcc-nobind"
nice 275 2000000; apply_on_plug value; apply_on_plug value
maxChargingCurrent=(500 mtk-master-charger/constant_charge_current_max::500000::5500000 primary_chg/current_max::500000::3225000 primary_chg/input_current_limit::500::3000)
apply_on_plug value
check reject test -e "$dataDir/.mtkfcc-nobind"

nice; RO=$M; ticks
check test "$(cat "$M")" = 5500000
check test "$(cat "$ICL")" = 275

nice; rm -f "$M"; ticks
check test "$(cat "$ICL")" = 275

rm -rf "$TMPDIR" "$dataDir"; mkdir -p "$TMPDIR" "$dataDir"; true > "$TMPDIR/.mcc-custom"
echo 1500000 > "$PS/main/input_current_limit"
maxChargingCurrent=(500 main/input_current_limit::500000::1500000)
status=Charging; current=400000; flow=charging; chDisabledByAcc=false; ticks
check test "$(cat "$PS/main/input_current_limit")" = 500000

nice; ticks; apply_on_plug default
check test "$(cat "$M")" = 5500000
check reject test "$(cat "$ICL")" = 275
echo "mtk-fcc-input: $P passed, $F failed"
[ "$F" = 0 ]
