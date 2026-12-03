#!/system/bin/sh
# Pixel 4a 5G (bramble, lito), 11-13 diag: with charge_stop_level=40 the google,charger driver cut
# input whenever the gauge ticked 41 and drained back to 40, so the gauge sat on the 40/41 edge and
# Android played the plug-in sound eight times in 45 minutes. Idle at or below the pause, the stop
# level is raised one point; it drops back once charging runs, the pack reaches the resume level,
# or the cable is out. Tensor (ro.soc.manufacturer=Google) and holds are left alone.
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR:-/tmp}/nsm.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0 F=0
check(){ if "$@"; then P=$((P+1)); echo "PASS $*"; else echo "FAIL $*"; F=$((F+1)); fi; }
eval "$(tr -d '\r' < "$D/accd.sh" | sed -n '/^  sync_native_limit() {/,/^  }/p')"
TMPDIR=$W; gcsl=$W/stop; gcst=$W/start
_wlog(){ :; }; warn_once_per(){ :; }
batt_cap(){ echo "$cap"; }
read_status(){ echo "$st"; }
present(){ $plugged; }
temperature_now(){ echo "$temp"; }
volt_now(){ echo 3900; }
run(){
  capacity=(5 101 35 ${pause:-40} false); temperature=(45 50 40 55)
  cap=$1; st=$2; echo "$3" > "$gcsl"; echo 35 > "$gcst"
  plugged=${4:-true}; nativeMargin=${5:-true}; temp=${6:-200}; _ntHot=0; _nvHeld=0
  sync_native_limit; cat "$gcsl"
}
check test "$(run 40 Idle 40)" = 41
check test "$(run 41 Idle 41)" = 41
check test "$(run 38 Discharging 41)" = 41
check test "$(run 44 Idle 40)" = 40
check test "$(run 42 Idle 41)" = 40
check test "$(run 38 Charging 41)" = 40
check test "$(run 35 Idle 41)" = 40
check test "$(run 40 Idle 41 false)" = 40
check test "$(run 40 Idle 40 true false)" = 40
check test "$(run 40 Idle 40 true true 520)" = 35
pause=98; check test "$(run 98 Idle 98)" = 99
pause=99; check test "$(run 99 Idle 99)" = 99
pause=100; check test "$(run 99 Idle 100)" = 100
pause=4200; check test "$(run 40 Idle 100)" = 100
pause=
off(){ run "$@" >/dev/null; echo "$nativeMargin $(cat "$gcsl")"; }
check test "$(off 40 Charging 41)" = 'false 40'
check test "$(off 41 Charging 41)" = 'false 40'
check test "$(off 38 Charging 41)" = 'true 40'
check test "$(tr -d '\r' < "$D/accd.sh" | grep -c 'ro.soc.manufacturer')" -ge 1
echo "native-stop-margin: $P passed, $F failed"
[ "$F" = 0 ]
