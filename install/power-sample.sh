#!/system/bin/sh
# Raw per-tick observations. Unknown fields stay unknown; battery and charger are distinct.
# Diagnostic-only companion: retain each supply's raw controls and cable/type evidence.
# A cached limit while ONLINE=0 is not input flow. These sequential reads do not
# identify the writer; correlate uptime with the ACC ledger and kernel decisions.
power_controls_sample() {
  local ps=${1:-/sys/class/power_supply} sample=${2:-?}
  local d k v up=? rest seen=0
  read -r up rest < /proc/uptime 2>/dev/null || :
  for d in "$ps"/*; do
    [ -r "$d/uevent" ] || continue
    seen=$((seen+1))
    while IFS== read -r k v || [ -n "$k" ]; do
      case "$k" in
        POWER_SUPPLY_STATUS|POWER_SUPPLY_ONLINE|POWER_SUPPLY_PRESENT|POWER_SUPPLY_TYPE|POWER_SUPPLY_USB_TYPE|POWER_SUPPLY_CHARGE_TYPE|POWER_SUPPLY_CURRENT_NOW|POWER_SUPPLY_CURRENT_AVG|POWER_SUPPLY_VOLTAGE_NOW|POWER_SUPPLY_TEMP|POWER_SUPPLY_CAPACITY|POWER_SUPPLY_CHARGE_COUNTER|POWER_SUPPLY_CURRENT_MAX|POWER_SUPPLY_INPUT_CURRENT_LIMIT|POWER_SUPPLY_INPUT_CURRENT_SETTLED|POWER_SUPPLY_CONSTANT_CHARGE_CURRENT_MAX|POWER_SUPPLY_CONSTANT_CHARGE_CURRENT|POWER_SUPPLY_CHARGING_ENABLED|POWER_SUPPLY_INPUT_SUSPEND|POWER_SUPPLY_SYSTEM_TEMP_LEVEL|POWER_SUPPLY_CHARGE_CONTROL_LIMIT|POWER_SUPPLY_CHARGE_CONTROL_LIMIT_MAX)
          printf 'sample=%s up=%s source=%s field=%s raw=%s\n' "$sample" "$up" "$d" "${k#POWER_SUPPLY_}" "$v" ;;
      esac
    done < "$d/uevent" 2>/dev/null || printf 'sample=%s up=%s source=%s evidence=read-failed\n' "$sample" "$up" "$d"
  done
  [ "$seen" -ne 0 ] || printf 'sample=%s up=%s source=%s evidence=unavailable\n' "$sample" "$up" "$ps"
  return 0
}

power_sample() {
  local ps=${1:-/sys/class/power_supply} bat=${2:-/sys/class/power_supply/battery}
  local L=? S=? I=? V=? T=? C=? D=? G=? N=? UV=? CD=? CT=? FC=? FV=? gate=? sup=? online=? present=? up=?
  local k v d stamp chg= charging=? BT=?
  local vendor=${5:-/sys/class/oplus_chg/battery} cd=? normal_cd=? vooc=? mmi=?
  [ -d "$vendor" ] || [ -n "${5:-}" ] || vendor=/sys/devices/virtual/oplus_chg/battery
  for k in cool_down normal_cool_down voocchg_ing mmi_charging_enable; do
    v=?; { read -r v < "$vendor/$k"; } 2>/dev/null || v=?
    case "$k" in cool_down) cd=$v;; normal_cool_down) normal_cd=$v;; voocchg_ing) vooc=$v;; mmi_charging_enable) mmi=$v;; esac
  done
  [ -d "$vendor" ] || vendor=?
  while IFS== read -r k v; do case "$k" in
    POWER_SUPPLY_CAPACITY) L=$v;; POWER_SUPPLY_STATUS) S=$v;; POWER_SUPPLY_CURRENT_NOW) I=$v;;
    POWER_SUPPLY_VOLTAGE_NOW) V=$v;; POWER_SUPPLY_TEMP) T=$v;; POWER_SUPPLY_CHARGE_COUNTER) C=$v;;
    POWER_SUPPLY_CHARGE_DONE) D=$v;; POWER_SUPPLY_CHARGE_TYPE) BT=$v;;
  esac; done < "$bat/uevent" 2>/dev/null
  for d in charger main main-charger; do [ -f "$ps/$d/uevent" ] && { chg=$ps/$d; break; }; done
  if [ -n "$chg" ]; then
    while IFS== read -r k v; do case "$k" in
      POWER_SUPPLY_CHARGE_DONE) CD=$v;; POWER_SUPPLY_CHARGE_TYPE) CT=$v;;
      POWER_SUPPLY_CONSTANT_CHARGE_CURRENT_MAX) FC=$v;;
      POWER_SUPPLY_CONSTANT_CHARGE_VOLTAGE_MAX|POWER_SUPPLY_VOLTAGE_MAX) FV=$v;;
      POWER_SUPPLY_CURRENT_NOW) G=$v;;
    esac; done < "$chg/uevent" 2>/dev/null
    [ ! -r "$chg/charge_disable" ] || { read -r gate < "$chg/charge_disable"; } 2>/dev/null || :
  fi
  [ -z "${3:-}" ] || { read -r gate < "$3"; } 2>/dev/null || :
  for d in usb/input_current_now usb/current_now; do [ -r "$ps/$d" ] && { read -r N < "$ps/$d"; break; }; done 2>/dev/null
  [ ! -r "$ps/usb/voltage_now" ] || { read -r UV < "$ps/usb/voltage_now"; } 2>/dev/null || :
  [ ! -r "$ps/usb/online" ] || { read -r online < "$ps/usb/online"; } 2>/dev/null || :
  [ ! -r "$ps/usb/present" ] || { read -r present < "$ps/usb/present"; } 2>/dev/null || :
  [ ! -r "$bat/input_suspend" ] || { read -r sup < "$bat/input_suspend"; } 2>/dev/null || :
  read -r up k < /proc/uptime 2>/dev/null || :
  case "$S" in Charging) charging=1;; Discharging|Full|"Not charging") charging=0;; esac
  stamp=$up; [ "${4:-}" = uptime ] || stamp=$(date +%H:%M:%S)
  printf '%s up=%s L=%s S=%s I=%s V=%s T=%s C=%s bat_done=%s chg_done=%s chg_type=%s gate=%s sup=%s chg=%s in=%s online=%s present=%s fcc=%s fv=%s bat_charging=%s usb_v=%s cool_down=%s normal_cool_down=%s vooc=%s mmi=%s vendor_source=%s bat_type=%s battery_source=%s charger_source=%s\n' \
    "$stamp" "$up" "$L" "$S" "$I" "$V" "$T" "$C" "$D" "$CD" "$CT" "$gate" "$sup" "$G" "$N" "$online" "$present" "$FC" "$FV" "$charging" "$UV" "$cd" "$normal_cd" "$vooc" "$mmi" "$vendor" "$BT" "$bat" "${chg:-unknown}"
}
