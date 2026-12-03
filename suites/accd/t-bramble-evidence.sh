#!/system/bin/sh
# A native limit has no binary gate; displayed overshoot is not proof of charging.
set -u
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}
E=$ROOT/install
W=$(mktemp -d) || exit 1
trap 'rm -rf "$W"' EXIT
P=0; F=0
check(){ if "$@"; then P=$((P+1)); else echo "FAIL: $*"; F=$((F+1)); fi; }
prog=$(sed -n '/awk -F, -v T="$_cfgT"/,/^      }'"'"'/p' "$E/diag-collect.sh" | sed '1d;$d'; echo '}')
run(){ awk -F, -v T='45 50 40 55' -v C='5 101 35 40 false' -v CM=0 -v FL="$1" "$prog" "$1"; }
# Actual bramble sequence: counter declines while the displayed level still rises.
printf '%s\n' \
 '1791904969,40,4272,Idle,1,1,false,loop,8954320,2000000,USB_PD,331,40,50,55,55371,835102,3865490,835102' \
 '1791905032,41,4882,Idle,0,1,false,loop,8976112,2000000,USB_PD,309,40,50,55,55434,835102,3854785,835102' \
 '1791905064,42,-173950,Idle,0,1,false,loop,8978192,2000000,USB_PD,307,40,50,55,55466,834495,3794448,834495' > "$W/flight"
run "$W/flight" > "$W/summary"
check grep -q 'observed capacity reached 42%' "$W/summary"
check grep -q 'epoch 1791905064.*state=Idle.*counter_raw=834495' "$W/summary"
if grep -q 'never charged past' "$W/summary"; then echo 'FAIL: overshoot hidden'; F=$((F+1)); else P=$((P+1)); fi
check grep -q 'no recorded Charging state above' "$W/summary"
printf '%s\n' '100,41,100000,Charging,1,1,false,loop,9,1,USB_PD,300,40,50,55' '101,42,100000,Charging,1,1,false,loop,9,1,USB_PD,300,40,50,55' > "$W/flight"
run "$W/flight" > "$W/summary"
check grep -q 'in force at the time on 1 samples' "$W/summary"
# Do not compare an older, higher pause setting against the saved current one.
printf '%s\n' '100,75,100000,Charging,1,1,false,loop,9,1,USB_PD,300,80,50,55' > "$W/flight"
run "$W/flight" > "$W/summary"
if grep -q 'observed capacity reached' "$W/summary"; then echo 'FAIL: old policy misjudged'; F=$((F+1)); else P=$((P+1)); fi

mkdir -p "$W/ps/battery" "$W/ps/main" "$W/ps/usb" "$W/vendor"
printf '%s\n' POWER_SUPPLY_CAPACITY=40 POWER_SUPPLY_STATUS=Charging POWER_SUPPLY_CURRENT_NOW=3662 POWER_SUPPLY_CHARGE_COUNTER=819315 POWER_SUPPLY_CHARGE_DONE=0 POWER_SUPPLY_CHARGE_TYPE=Fast > "$W/ps/battery/uevent"
printf '%s\n' POWER_SUPPLY_CONSTANT_CHARGE_CURRENT_MAX=0 POWER_SUPPLY_VOLTAGE_MAX=4200000 > "$W/ps/main/uevent"
. "$E/power-sample.sh"
power_sample "$W/ps" "$W/ps/battery" '' uptime "$W/vendor" > "$W/row"
check grep -q 'chg_done=? chg_type=?' "$W/row"
check grep -q 'bat_type=Fast' "$W/row"
check grep -q "charger_source=$W/ps/main" "$W/row"
check grep -q "battery_source=$W/ps/battery" "$W/row"
echo "bramble-evidence checks=$P failures=$F"
test "$F" = 0
