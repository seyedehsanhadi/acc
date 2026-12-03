#!/usr/bin/env bash
set -u
AMPS=${AMPS:?}; AWKF=${AWKF:-${0%/*}/../xf.awk}
# This fixture evaluates only speed-reporting code; cleanup has its own suite.
restore(){ :; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
P=0; F=0
check(){ if "$@"; then P=$((P+1)); echo "PASS $*"; else F=$((F+1)); echo "FAIL $*"; fi; }
PSY=$W; BATT=$W/battery; CURF=$BATT/current_now; HAVE_TO=0
mkdir -p "$BATT" "$W/usb" "$W/bk"
BK=$W/bk; ACTIVE=1; DANGER_RE=; SUPERDENY_RE='^never$'
eval "$(sed -n '/^DANGER_RE=/p' "$AMPS")"
eval "$(sed -n '/^node_unit(){/,/^}/p' "$AMPS"; grep -E '^(rd|read1|san|abs|rd_current|rd_ma|voltage_mv|voltage_uv|power_mw)\(\)' "$AMPS")"
eval "$(awk -v fn=test_switch -f "$AWKF" "$AMPS")"
CUR_UNIT=mA; POLARITY=inverted; IN_UNIT=unknown
log(){ printf '%s\n' "$*"; }
over(){ return 1; }; ex(){ test -f "$1"; }; kernel_owned_probe(){ return 1; }
gate(){ echo reached > "$W/probe"; return 1; }
for off in 0 10000; do
 echo 1000000 > "$W/restrict_cur"; rm -f "$W/probe"
 test_switch ceiling "$W/restrict_cur" 1000000 "$off"
 check test ! -f "$W/probe"
done
# The real switch still reaches the probe gate.
echo 1 > "$W/mmi_charging_enable"
test_switch switch "$W/mmi_charging_enable" 1 0
check test -f "$W/probe"
echo 1 > "$W/usb/online"; echo 2000000 > "$W/usb/current_max"
echo 8439000 > "$W/usb/voltage_now"; echo 0 > "$W/usb/current_now"
echo DCP > "$W/usb/type"; echo Charging > "$BATT/status"; echo Fast > "$BATT/charge_type"
echo -2808 > "$CURF"; echo 4199000 > "$BATT/voltage_now"
BLOCK=$(sed -n '/^_csr()/,/^log "+===/p' "$AMPS" | sed '$d')
OUT=$(eval "$BLOCK")
check grep -q 'input.*unavailable' <<< "$OUT"
check test "$(grep -c 'Iin=0mA' <<< "$OUT")" = 0
printf '%s passed, %s failed\n' "$P" "$F"
[ "$F" = 0 ]
