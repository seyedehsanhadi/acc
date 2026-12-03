#!/system/bin/sh
D=${execDir:-$(cd "${0%/*}/../../install" && pwd)}
W=$(mktemp -d "${TMPDIR:-/tmp}/lrc.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0 F=0
check(){ if "$@"; then P=$((P+1)); echo "PASS $*"; else echo "FAIL $*"; F=$((F+1)); fi; }
fn(){ tr -d '\r' < "$D/$1" | sed -n "/^$2() {/,/^}/p"; }
eval "$(fn misc-functions.sh _cap_node)"
eval "$(fn misc-functions.sh _hv_lift)"
cd "$W"; mkdir main usb
for n in main/current_max main/input_current_limit main/input_current_settled; do echo 900000 > $n; done
write(){ echo "$1" > "$2"; }
lift(){ for n in main/current_max main/input_current_limit main/input_current_settled; do echo 900000 > $n; done; _hv_lift; cat main/current_max main/input_current_limit | tr '\n' ' '; }
restrictCurr=false
maxChargingCurrent=(); applyOnPlug=()
check test "$(lift)" = "5000000 5000000 "
maxChargingCurrent=(500 main/current_max::500000::2000000)
check test "$(lift)" = "900000 5000000 "
maxChargingCurrent=(500 /sys/class/power_supply/main/input_current_limit::500000::2000000)
check test "$(lift)" = "5000000 900000 "
maxChargingCurrent=(500)
check test "$(lift)" = "900000 900000 "
maxChargingCurrent=(500 -)
check test "$(lift)" = "900000 900000 "
maxChargingCurrent=(); applyOnPlug=(main/current_max::1000000)
check test "$(lift)" = "900000 5000000 "
applyOnPlug=(); restrictCurr=true
check test "$(lift)" = "900000 900000 "
restrictCurr=false; maxChargingCurrent=(500 battery/constant_charge_current_max::500000::2000000)
check test "$(lift)" = "5000000 5000000 "
check test "$(tr -d '\r' < "$D/accd.sh" | grep -c '_cap_node "$_mcf" && continue')" = 1
check test "$(tr -d '\r' < "$D/misc-functions.sh" | grep -c '_cap_node "$_rkn" && continue')" = 1
echo "lift-respects-cap: $P passed, $F failed"
[ "$F" = 0 ]
