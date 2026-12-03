#!/system/bin/sh
# moto g86 5G (nice, mt6878), test73: mtk-master-charger/constant_charge_current_max reads -1 (no
# thermal limit) after a boot, and discovery dropped every node whose value starts with '-'. The
# rebuilt list held only the primary_chg/cp-master nodes, which the divider charger ignores, so a
# 500 mA cap ran at 3.9 A on a 9 V PPS charger.
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR:-/tmp}/mtk-disc.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0 F=0
check(){ if "$@"; then P=$((P+1)); echo "PASS $*"; else echo "FAIL $*"; F=$((F+1)); fi; }
reject(){ ! "$@"; }
PS=$W/ps; T=$W/t
mkdir -p "$PS/mtk-master-charger" "$PS/primary_chg" "$PS/usb" "$PS/cp-master" "$T"
tr -d '\r' < "$D/read-ch-curr-ctrl-files-p2.sh" | sed "s|cd /sys/class/power_supply|cd $PS|" > "$W/p2.sh"
tr -d '\r' < "$D/ctrl-files.sh" > "$W/ctrl-files.sh"
: > "$W/empty.conf"
disc(){
  rm -rf "$T"; mkdir -p "$T"; : > "$T/ch-volt-ctrl-files"
  ( TMPDIR=$T execDir=$W currentWorkaround=${1:-false} config=$W/empty.conf; . "$W/p2.sh" )
}
echo -1 > "$PS/mtk-master-charger/constant_charge_current_max"
echo -1 > "$PS/mtk-master-charger/input_current_limit"
echo 0 > "$PS/mtk-master-charger/current_max"
echo 3000 > "$PS/primary_chg/input_current_limit"
echo 3225000 > "$PS/primary_chg/current_max"
echo 2000000 > "$PS/cp-master/constant_charge_current"
echo -1 > "$PS/usb/current_max"
disc
L=$T/ch-curr-ctrl-files
check grep -qx 'mtk-master-charger/constant_charge_current_max::v000::-1' "$L"
check grep -qx 'primary_chg/input_current_limit::v::3000' "$L"
check grep -qx 'cp-master/constant_charge_current::v000::2000000' "$L"
check reject grep -q '^mtk-master-charger/input_current_limit' "$L"
check reject grep -q '^usb/current_max' "$L"
check reject grep -q 'constant_charge_current_max' "$T/ch-switches"
check test "$(sed 's|::v|::500|' "$L" | grep '^mtk-master')" = 'mtk-master-charger/constant_charge_current_max::500000::-1'

echo 5500000 > "$PS/mtk-master-charger/constant_charge_current_max"; disc
check grep -qx 'mtk-master-charger/constant_charge_current_max::v000::5500000' "$L"

echo -1 > "$PS/mtk-master-charger/constant_charge_current_max"; disc true
check reject grep -q '^mtk-master-charger' "$L"

eval "$(tr -d '\r' < "$D/misc-functions.sh" | sed -n '/^apply_on_plug() {/,/^}/p')"
write(){ local v; v=$(eval echo "$1"); printf '%s\n' "$v" > "$2"; }
_wlog(){ :; }; warn_once_per(){ :; }; isAccd=false
TMPDIR=$T; dataDir=$W/d; mkdir -p "$dataDir"; applyOnPlug=(); maxChargingVoltage=(); maxChargingCurrent=()
echo -1 > "$PS/mtk-master-charger/constant_charge_current_max"; disc
echo 500000 > "$PS/mtk-master-charger/constant_charge_current_max"
apply_on_plug default
check test "$(cat "$PS/mtk-master-charger/constant_charge_current_max")" = -1
echo "mtk-fcc-discovery: $P passed, $F failed"
[ "$F" = 0 ]
