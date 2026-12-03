#!/usr/bin/env bash
set -u
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
mkdir -p "$W/battery" "$W/charger" "$W/usb" "$W/vendor"
printf '%s\n' POWER_SUPPLY_CAPACITY=67 'POWER_SUPPLY_STATUS=Charging' POWER_SUPPLY_CURRENT_NOW=50000 POWER_SUPPLY_VOLTAGE_NOW=4080000 POWER_SUPPLY_TEMP=260 POWER_SUPPLY_CHARGE_COUNTER=2314000 POWER_SUPPLY_CHARGE_DONE=0 > "$W/battery/uevent"
printf '%s\n' POWER_SUPPLY_CHARGE_DONE=1 'POWER_SUPPLY_CHARGE_TYPE=None' POWER_SUPPLY_CONSTANT_CHARGE_CURRENT_MAX=1000000 POWER_SUPPLY_CONSTANT_CHARGE_VOLTAGE_MAX=4080000 > "$W/charger/uevent"
echo 9000000 > "$W/usb/voltage_now"
echo 0 > "$W/charger/charge_disable"; echo 1 > "$W/usb/online"; echo 1 > "$W/usb/present"; echo 250000 > "$W/usb/current_now"
if [ -f "$ROOT/install/power-sample.sh" ]; then . "$ROOT/install/power-sample.sh"; else power_sample(){ echo 'D=0'; }; fi
row=$(power_sample "$W" "$W/battery" "" "" "$W/vendor")
F=0
for field in 'bat_done=0' 'chg_done=1' 'chg_type=None' 'gate=0' 'fcc=1000000' 'fv=4080000' 'online=1' 'present=1' 'C=2314000' 'in=250000' 'usb_v=9000000'; do
  case " $row " in *" $field "*) ;; *) echo "FAIL missing $field: $row"; F=$((F+1));; esac
done
rm "$W/charger/uevent"
row=$(power_sample "$W" "$W/battery" "" "" "$W/vendor")
case " $row " in *' chg_done=? '*) ;; *) echo "FAIL missing charger data presented as known"; F=$((F+1));; esac
for field in 'cool_down=?' 'normal_cool_down=?' 'vooc=?' 'mmi=?'; do
 case " $row " in *" $field "*) ;; *) echo "FAIL unavailable vendor evidence not marked unknown: $field"; F=$((F+1));; esac
done
echo 1 > "$W/vendor/cool_down"; echo 3 > "$W/vendor/normal_cool_down"
echo 1 > "$W/vendor/voocchg_ing"; echo 0 > "$W/vendor/mmi_charging_enable"
row=$(power_sample "$W" "$W/battery" "" "" "$W/vendor")
for field in 'cool_down=1' 'normal_cool_down=3' 'vooc=1' 'mmi=0' "vendor_source=$W/vendor"; do
 case " $row " in *" $field "*|*" $field") ;; *) echo "FAIL missing vendor evidence: $field"; F=$((F+1));; esac
done
printf 'power-sample: %s failed\n' "$F"; [ "$F" = 0 ]
