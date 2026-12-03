#!/system/bin/sh
AMPS=${AMPS:-./amps.sh}
F=0
check(){ if "$@"; then echo "PASS $*"; else echo "FAIL $*"; F=$((F+1)); fi; }
# Use the same predicates and expressions as every discovery lane.
eval "$(sed -n '/^NAME_RE=/p; /^DENY_RE=/p; /^DANGER_RE=/p; /^SUPERDENY_RE=/p; /^SHAPEDENY_RE=/p' "$AMPS")"
eval "$(sed -n '/^safe_to_write()/,/^flag_observe()/{ /^flag_observe()/!p; }' "$AMPS")"
eval "$(sed -n '/^EFFECT_RE=/p; /^TRUST_RE=/p' "$AMPS")"
UNKNOWN=0
bl_has(){ return 1; }
reject(){ ! "$@"; }
for name in deep_dischg_count_cali battery_ui_soh battery_ui_cc battery_used_flag sili_spare_power_enable item_id; do
  for gate in safe_to_write super_safe; do
    check reject "$gate" "/sys/class/oplus_chg/battery/$name"
  done
done
check reject super_safe /sys/class/power_supply/usb/device/data
check reject super_safe /sys/class/power_supply/battery/arbitrary_boolean
check reject super_safe /sys/class/power_supply/battery/arbitrary_boolean
for name in mmi_charging_enable charging_enabled input_suspend; do
  for gate in safe_to_write super_safe; do
    check "$gate" "/sys/class/power_supply/battery/$name"
  done
done
# Plausible new charge controls remain discoverable; value-only nodes do not.
check super_safe /sys/class/unknown_charger/charging_gate_enable
check super_safe /sys/class/unknown_charger/charging_gate_enable
# Sensor names are vendor-defined; casing cannot turn a measurement into a control.
for name in ADC_Charger_Voltage adc_charger_voltage Adc_Charger_Voltage CURRENT_MAX Current_Max current_max; do
  for gate in safe_to_write super_safe; do
    check reject "$gate" "/sys/devices/platform/charger/$name"
  done
done
check reject safe_to_write /sys/class/power_supply/battery/constant_charge_current_max
check safe_to_write /sys/class/power_supply/battery/charge_control_limit
check reject grep -q 'test_switch "\[SHAPE\]' "$AMPS"
echo "discovery-controls: $F failed"
[ "$F" = 0 ]
