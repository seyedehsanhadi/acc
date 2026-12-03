#!/system/bin/sh
# Replay a dormant UCSI sensor hiding USB input that becomes measurable in hold.
AMPS=${AMPS:?}; AWKF=${AWKF:-${0%/*}/../xf.awk}
W=$(mktemp -d "${TMPDIR:-/tmp}/amps-live.XXXXXX") || exit 1
trap 'rm -rf "$W"' EXIT
for fn in rd read1 san abs sgn is_idle counter_value node_unit rd_current voltage_uv input_sample input_flowing chgin_low classify_held; do
  eval "$(awk -v fn="$fn" '$0 ~ "^" fn "\\(\\)" {p=1; print; next} p && /^[a-zA-Z_][a-zA-Z_0-9]*\(\)/ {exit} p {print}' "$AMPS")"
done
PSY=$W; BATT=$W/battery; CURF=$BATT/current_now; BK=$W/bk; HAVE_TO=0
mkdir -p "$BATT" "$W/aaa-ucsi" "$W/usb" "$BK"
CHGIN=$W/aaa-ucsi/current_now; CHGIN_UNIT=unknown; CUR_UNIT=mA
BLINDV=0; CL=0; CHGDIR=n; IDLE=10000; THR=100000; WEAK_CHARGER=0
online_now(){ [ "$(cat "$W/usb/online")" = 1 ]; }
sleep(){ :; }
w(){ printf '%s\n' "$2" > "$1"; }
P=0; F=0
ck(){ actual=$(classify_held); if [ "$actual" = "$2" ]; then P=$((P+1)); else F=$((F+1)); echo "FAIL $1: $actual != $2"; fi; }
for d in aaa-ucsi usb; do w "$W/$d/online" 1; w "$W/$d/type" USB; w "$W/$d/current_now" 0; w "$W/$d/voltage_now" 5200000; done
w "$CURF" 0
ck dormant CUT
w "$W/usb/current_now" 125000
ck late-usb BYPASS
w "$CHGIN" 122000
ck cached-unknown-recovers BYPASS
w "$CHGIN" 0
w "$W/usb/current_now" -125000
ck negative-export CUT
w "$W/usb/current_now" 125
ck ambiguous-unit CUT
w "$W/usb/current_now" '125 mA'
ck explicit-suffix BYPASS
w "$W/usb/current_now" 125000; w "$W/usb/online" 0
ck offline CUT-input
w "$W/usb/online" 1; w "$W/usb/voltage_now" 0
ck no-voltage CUT
w "$W/usb/voltage_now" 5200000; w "$W/usb/current_now" 999999999999999999999
ck corrupt CUT
w "$W/usb/current_now" 125000; w "$W/usb/type" Battery
ck battery-mirror CUT
w "$W/usb/type" USB; CL=60000
ck battery-draining DRAIN
CL=unknown
ck missing-battery NOT-HELD
CL=0; w "$W/usb/current_now" 125000
printf '%s %s %s\n' "$W/usb/current_now" 125000 -2000000 > "$BK/input-baseline"
ck latched-input CUT
w "$W/usb/current_now" 234000
ck changed-input BYPASS
rm "$BK/input-baseline"
w "$W/usb/current_now" 125000
sleep(){ w "$W/usb/current_now" 0; }
ck transient-input CUT
sleep(){ :; }
w "$W/usb/current_now" 125000
BLINDV=1; BL_ONLINE=1; w "$BATT/charge_counter" 3512000
ck flat-counter-input BYPASS
w "$W/usb/current_now" 0
ck flat-counter-unknown-input CUT
BLINDV=0
AMPS_INPUT_UNIT=mA; w "$CHGIN" 125
ck selected-unit-override BYPASS
w "$CHGIN" 0; w "$W/usb/current_now" 234000
ck override-not-inherited BYPASS
unset AMPS_INPUT_UNIT
w "$W/usb/input_current_now" 0
ck conflicting-input-readings CUT
w "$W/usb/input_current_now" -125000
ck conflicting-export-readings CUT
w "$W/usb/input_current_now" 234000
ck specific-input-flow BYPASS
rm "$W/usb/input_current_now"
w "$W/usb/current_now" 0; CHGIN=$W/usb/current_now; CHGIN_UNIT=uA
w "$W/aaa-ucsi/online" 0
if chgin_low; then P=$((P+1)); else F=$((F+1)); echo 'FAIL known-low'; fi
CHGIN_UNIT=unknown
if chgin_low; then F=$((F+1)); echo 'FAIL unknown-is-not-low'; else P=$((P+1)); fi
echo "t-live-input: $P passed, $F failed"
[ "$F" = 0 ]
