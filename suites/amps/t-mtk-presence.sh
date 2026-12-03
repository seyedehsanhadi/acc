#!/system/bin/sh
AMPS=${AMPS:-./acc-compat.sh}
AWKF=${AWKF:-${0%/*}/../xf.awk}
W=${W:-${TMPDIR:-/tmp}/amps-presence-$$}
mkdir -p "$W/usb" "$W/ac" "$W/mtk-master-charger" || exit 2
trap 'rm -rf "$W"' EXIT
PSY=$W; P=0; F=0
check(){ if "$@"; then P=$((P+1)); else F=$((F+1)); echo "FAIL $*"; fi; }
ex(){ [ -f "$1" ]; }; rd(){ cat "$1" 2>/dev/null; }; read_st(){ echo Charging; }
input_sample(){ echo "${FLOW:-unknown}"; }
for fn in online_now present_now; do
  eval "$(sed -n "/^$fn(){/,/^}/p" "$AMPS")"
done
eval "$(sed -n '/^online_f()/,/^online_now()/{ /^online_now()/!p; }' "$AMPS")"
eval "$(sed -n '/^learn_chgdir()/,/^node_unit()/{ /^node_unit()/!p; }' "$AMPS")"
echo 1 > "$W/mtk-master-charger/present"
for n in usb ac mtk-master-charger; do echo 0 > "$W/$n/online"; done
present_now; r=$?; check test "$r" = 1
echo 1 > "$W/ac/online"; check present_now
echo 0 > "$W/ac/online"; echo 1 > "$W/usb/present"; check present_now
echo 0 > "$W/usb/present"; present_now; r=$?; check test "$r" = 1
# duchamp unplugged: usb/present=1 beside online=0 and 0V is the chip, not a cable.
echo 1 > "$W/usb/present"; echo 0 > "$W/usb/voltage_now"; present_now; r=$?; check test "$r" = 1
# An input cut keeps VBUS (munch, input_suspend=1): still plugged.
echo 4806744 > "$W/usb/voltage_now"; check present_now
rm -f "$W/usb/voltage_now"; check present_now
# duchamp test63: voltage_now latched 5018 unplugged. Once ACC has seen a Type-C partner as a sink
# with the supply online (its .typec-ok marker), the partner decides; an OTG partner is no charger.
TYPEC=$W/typec TYPEC_OK=$W/tcok; mkdir -p "$W/typec/port0"; echo 'source [sink]' > "$W/typec/port0/power_role"; : > "$TYPEC_OK"
echo 5018 > "$W/usb/voltage_now"; present_now; r=$?; check test "$r" = 1
mkdir "$W/typec/port0-partner"; echo 0 > "$W/usb/voltage_now"; check present_now
echo '[source] sink' > "$W/typec/port0/power_role"; echo 5000000 > "$W/usb/voltage_now"; present_now; r=$?; check test "$r" = 1
rm -f "$TYPEC_OK"; check present_now
rm -rf "$W/typec" "$W/usb/voltage_now"; unset TYPEC TYPEC_OK
echo 0 > "$W/usb/present"
FLOW='flowing 100000'; check present_now; FLOW=unknown
rm -f "$W"/*/present "$W"/*/online
check present_now # Sensorless legacy devices retain the last-resort status fallback.
echo unknown > "$W/usb/present"; check present_now
rm -f "$W/usb/present"
check test "$(learn_chgdir Charging n 1)" = 'n med'
check test "$(learn_chgdir Discharging n 1)" = 'p med'
check test "$(learn_chgdir Charging p 0)" = 'p low'
eval "$(sed -n '/^test_switch(){/,/^}/p' "$AMPS")"
ACTIVE=1; over(){ return 1; }; log(){ :; }
kernel_owned_probe(){ PROBED=1; return 0; }
echo 0 > "$W/control"
PROBED=0; test_switch no-op "$W/control" 0 0; check test "$PROBED" = 0
PROBED=0; test_switch empty "$W/control" 0 ''; check test "$PROBED" = 0
PROBED=0; test_switch real "$W/control" 1 0; check test "$PROBED" = 1
# Execute the real baseline arbitration; no ACC bootstrap may promote its own guess.
eval "$(sed -n '/^acca_sign()/,/^base_state_safe()/{ /^base_state_safe()/!p; }' "$AMPS")"
sgn(){ case "$1" in -*) echo n;; *) echo p;; esac; }
counter_value(){ echo ''; }; warn(){ :; }
RAW=100000; ABSB=100000; THR=50000; BATT=$W; _cc0=; SIGN_UNSTABLE=0
ST_POL=inverted; ST_POL_SRC=bootstrap; EFFST=Full
arbitrate(){ eval "$(sed -n '/^CS=/,/^POLARITY=/{ /^POLARITY=/!p; }' "$AMPS")"; }
arbitrate; check test "$CHGDIR:$SIGN_CONF" = p:med
ST_POL_SRC=learned; EFFST=Charging
arbitrate; check test "$CHGDIR:$SIGN_CONF" = p:med
EFFST=Unknown
arbitrate; check test "$CHGDIR:$SIGN_CONF" = n:high
check test "$(pol_conflict n p 1 med)" = 1
check test "$(pol_conflict n p 1 low)" = 0
echo "amps-mtk-presence: $P passed, $F failed"
[ "$F" = 0 ]
