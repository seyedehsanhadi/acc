#!/system/bin/sh
ROOT=${ROOT:-${0%/*}/../..}
W=${TMPDIR:-/tmp}/power-controls-$$
mkdir -p "$W/mtk-master-charger" "$W/usb" "$W/battery" "$W/charger" || exit 2
trap 'rm -rf "$W"' EXIT
. "$ROOT/install/power-sample.sh"
F=0
check(){ if "$@"; then :; else echo "FAIL $*"; F=$((F+1)); fi; }
printf '%s\n' POWER_SUPPLY_ONLINE=1 POWER_SUPPLY_PRESENT=1 POWER_SUPPLY_CONSTANT_CHARGE_CURRENT_MAX=480000 POWER_SUPPLY_INPUT_CURRENT_LIMIT=500000 > "$W/mtk-master-charger/uevent"
printf '%s\n' 'POWER_SUPPLY_USB_TYPE=Unknown SDP [DCP] CDP' POWER_SUPPLY_CURRENT_MAX=500000 > "$W/usb/uevent"
printf '%s\n' POWER_SUPPLY_CURRENT_NOW=414000 POWER_SUPPLY_TEMP=360 POWER_SUPPLY_CAPACITY=25 POWER_SUPPLY_CHARGE_CONTROL_LIMIT=0 POWER_SUPPLY_CHARGE_CONTROL_LIMIT_MAX=0 POWER_SUPPLY_SERIAL_NUMBER=never-collect > "$W/battery/uevent"
printf '%s' POWER_SUPPLY_CONSTANT_CHARGE_CURRENT_MAX=2000000 > "$W/charger/uevent"
command -v power_controls_sample >/dev/null || { echo 'FAIL missing control sampler'; exit 1; }
before=$(cksum "$W"/*/uevent)
power_controls_sample "$W" 7 > "$W/out"
check grep -q 'sample=7 up=' "$W/out"
check grep -q "source=$W/mtk-master-charger field=CONSTANT_CHARGE_CURRENT_MAX raw=480000" "$W/out"
check grep -q 'field=INPUT_CURRENT_LIMIT raw=500000' "$W/out"
check grep -Fq 'field=USB_TYPE raw=Unknown SDP [DCP] CDP' "$W/out"
check grep -q 'field=CHARGE_CONTROL_LIMIT_MAX raw=0' "$W/out"
check grep -q 'field=CURRENT_NOW raw=414000' "$W/out"
check grep -q "source=$W/charger field=CONSTANT_CHARGE_CURRENT_MAX raw=2000000" "$W/out"
check test "$(cksum "$W"/*/uevent)" = "$before"
if grep -q 'never-collect\|SERIAL_NUMBER' "$W/out"; then echo 'FAIL non-charging field collected'; F=$((F+1)); fi
power_controls_sample "$W/missing" 8 > "$W/out"
check grep -q 'evidence=unavailable' "$W/out"
printf '%s\n' POWER_SUPPLY_ONLINE=0 POWER_SUPPLY_CONSTANT_CHARGE_CURRENT_MAX=480000 > "$W/mtk-master-charger/uevent"
power_controls_sample "$W" 9 > "$W/out"
check grep -q "source=$W/mtk-master-charger field=ONLINE raw=0" "$W/out"
check grep -q 'field=CONSTANT_CHARGE_CURRENT_MAX raw=480000' "$W/out"
echo "power-controls-sample: $F failed"
[ "$F" = 0 ]
