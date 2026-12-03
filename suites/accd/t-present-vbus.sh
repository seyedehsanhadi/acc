#!/system/bin/sh
# FIELD (duchamp, test62, MT6897): unplugged, usb/present stays 1 while usb/online=0 and
# usb/voltage_now=0. ACC took the phone for plugged for 11h: no unplug event, a "replug the cable"
# warning every 30min on battery. A present node is a cable only when its own supply shows input or
# voltage; the corpus replays below are the cable-in cases that same rule has to keep.
execDir=${execDir:-/data/adb/vr25/acc}
W=${TMPDIR:-/tmp}/acc-vbus-$$
mkdir -p "$W" || exit 2
trap 'cd /; rm -rf "$W"' EXIT
P=0 F=0
check(){ if "$@"; then P=$((P+1)); else F=$((F+1)); echo "FAIL: $*"; fi; }
load(){ eval "$(sed -n "/^$1() {/,/^}/p" "$2" | tr -d '\r')"; }
BI=$execDir/batt-interface.sh SE=$execDir/state-export.sh
load(){ eval "$(sed -n "/^$1() {/,/^}/p" "$2" | tr -d '\r' | sed "s|/sys/class/typec|$W/typec|g")"; }
for fn in present_node present present_f online online_f read_status; do load "$fn" "$BI"; done
for fn in _se_supply_nodes _se_plugged; do
  eval "$(sed -n "/^$fn() {/,/^}/p" "$SE" | tr -d '\r' | sed "s|/sys/class/power_supply|$W|g; s|/sys/class/typec|$W/typec|g")"
done
_SE_SUPPLY='^ac/|^usb/|^mtk-.*(chg|charger)/|^wireless/|ucsi.*pmic'
cd "$W" || exit 2
mkdir battery; battStatus=battery/status

topo(){
  rm -rf usb wireless mtk-master-charger
  mkdir usb; echo "$2" > usb/present; echo "$3" > usb/online
  [ "$4" = - ] || echo "$4" > usb/voltage_now
  echo "$1" > battery/status
  unset _presentF _onlineF
}
plugged(){ present; r1=$?; r2=$(_se_plugged); [ $r1 = 0 ] && [ "$r2" = true ] && return 0; [ $r1 != 0 ] && [ "$r2" = false ] && return 1; echo "DISAGREE present=$r1 _se_plugged=$r2"; return 2; }

topo Discharging 1 0 0
mkdir mtk-master-charger; echo 1 > mtk-master-charger/present; echo 0 > mtk-master-charger/online; echo 0 > mtk-master-charger/voltage_now
plugged; check test $? = 1

topo Charging 1 0 5009680
plugged; check test $? = 0

topo Discharging 1 0 4806744; echo 1 > usb/input_suspend
plugged; check test $? = 0

topo 'Not charging' 1 0 4728498
plugged; check test $? = 0

topo Discharging 1 1 0
plugged; check test $? = 0

topo Discharging 1 0 -
plugged; check test $? = 0

topo Discharging 1 0 ''
plugged; check test $? = 0

topo Discharging 1 0 0; mkdir wireless; echo 1 > wireless/present; echo 0 > wireless/online; unset _presentF _onlineF
plugged; check test $? = 0

# "Charge once" ends at unplug by watching the present nodes it saw attached. On duchamp usb/present
# never drops, so the session would outlive the unplug.
eval "$(sed -n '/^  _charge_once_unplugged() {/,/^  }/p' "$execDir/accd.sh" | tr -d '\r')"
rm -rf wireless; unset _oncePresentF
topo Charging 1 1 4950
_charge_once_unplugged; check test $? = 1
check test "$_oncePresentF" = " usb/present"
topo Discharging 1 0 4806744
_charge_once_unplugged; check test $? = 1
topo Discharging 1 0 0
_charge_once_unplugged; check test $? = 0

# acc -t tells an unplugged owner to plug in; it read usb/present=1 as a cable.
eval "$(sed -n '/^    _t_plugged() {/,/^    }/p' "$execDir/acc.sh" | tr -d '\r' | sed "s|/sys/class/power_supply|$W|g")"
topo Discharging 1 0 0
_t_plugged; check test $? = 1
topo Charging 1 1 4950
_t_plugged; check test $? = 0
topo 'Not charging' 1 0 4728498
_t_plugged; check test $? = 0

# FIELD (duchamp, test63): usb/voltage_now is no VBUS proof either. Unplugged it latched 5018 for 77min
# with usb/present=1 and online=0; charging on PD it read 0 in 575 of 591 samples. The Type-C class
# records attachment itself: port0-partner exists only while something is attached (Pixel 6a: it
# drops 1s before usb/online on unplug), and power_role says whether the phone is the sink. It is
# trusted only after this boot has seen partner + sink with the supply online, so a kernel that
# registers ports but never partners cannot end an input-cut hold.
export TMPDIR=$W/t; mkdir -p "$TMPDIR"; rm -f "$TMPDIR/.typec-ok"
tcport(){ rm -rf typec; mkdir -p typec/port0; echo "$1" > typec/port0/power_role; [ "$2" = partner ] && mkdir typec/port0-partner; :; }

tcport "source [sink]" none; topo Discharging 1 0 4806744
plugged; check test $? = 0
check test ! -f "$TMPDIR/.typec-ok"

tcport "source [sink]" partner; topo Charging 1 1 0
plugged; check test $? = 0
check test -f "$TMPDIR/.typec-ok"

tcport "source [sink]" none; topo Discharging 1 0 5018
plugged; check test $? = 1

tcport "source [sink]" partner; topo Discharging 1 0 0
plugged; check test $? = 0

tcport "[source] sink" partner; topo Discharging 1 0 5000000
plugged; check test $? = 1

tcport "[sink]" partner; topo "Not charging" 1 0 4728498
plugged; check test $? = 0

rm -rf typec; topo Discharging 1 0 0
plugged; check test $? = 1
topo Discharging 1 0 4806744
plugged; check test $? = 0

tcport "source [sink]" none; mkdir wireless; echo 1 > wireless/present; echo 0 > wireless/online; unset _presentF _onlineF; echo 0 > usb/present
plugged; check test $? = 0
rm -rf typec wireless "$TMPDIR/.typec-ok"

echo "present-vbus: $P passed, $F failed"
[ "$F" = 0 ]
