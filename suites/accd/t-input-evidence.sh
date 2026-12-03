#!/usr/bin/env bash
# Exercise production readers with measured OnePlus values and alternate sensor conventions.
set -u
execDir=${execDir:?}; MF=$execDir/misc-functions.sh
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
export ACC_PSY=$W TMPDIR=$W dataDir=$W
mkdir -p "$W/battery" "$W/usb"
cd "$W"
. "$execDir/state-export.sh"
eval "$(sed -n '/^_iin_ma() {/,/^}/p' "$MF")"
currFile=$W/battery/current_now; battStatus=$W/battery/status; battCapacity=$W/battery/capacity
# Use the production counter reader, matching the daemon anchor's source.
for fn in _cc_uevent cc_now; do eval "$(sed -n "/^$fn() {/,/^}/p" "$execDir/batt-interface.sh")"; done
ampFactor=1000; _DPOL=+; P=0; F=0
check(){ if "$@"; then P=$((P+1)); echo "PASS $*"; else F=$((F+1)); echo "FAIL $*"; fi; }
read_is(){ local got; got=$(_iin_ma) || got=unknown; [ "$got" = "$1" ]; }
flow_is(){ [ "$(_se_pack_flow)" = "$1" ]; }
echo 1 > usb/online; echo 8300000 > usb/voltage_now; echo 0 > usb/current_now
echo Charging > battery/status; echo -2569 > battery/current_now
check read_is unknown
check flow_is charging
# No current reaching the input, but a real draining battery: recovery remains possible.
echo Discharging > battery/status; echo 516 > battery/current_now
check read_is 0
check flow_is drain
# Reversed current convention.
_DPOL=-; echo -516 > battery/current_now
check flow_is drain
echo 2569 > battery/current_now; echo Charging > battery/status
check read_is unknown
# Unknown polarity/units never provides permission to repair.
unset _DPOL; ampFactor=auto
check flow_is unknown
# A moving counter arbitrates against stale status and sign (mode-changing hardware).
ampFactor=1000; _DPOL=+; echo Charging > battery/status; echo -516 > battery/current_now
echo "3000000 $(($(date +%s)-10))" > .cc_then; echo 2998000 > battery/charge_counter
check flow_is drain
echo 3002000 > battery/charge_counter
check flow_is charging
# Zero/stub current cannot conceal counter-proven charging.
echo 0 > battery/current_now
check read_is unknown
# Uevent-selected and exported counters must not be mixed with a stale attribute.
echo uevent > .cc-src; echo POWER_SUPPLY_CHARGE_COUNTER=3002000 > battery/uevent
echo 2800000 > battery/charge_counter
check flow_is charging
rm -f .cc_then
echo "3000000 $(($(date +%s)-10))" > .se-cc
check flow_is charging
rm -f .se-cc .cc-src battery/uevent
# A stale counter must not arbitrate.
echo "3000000 $(($(date +%s)-100))" > .cc_then; echo 516 > battery/current_now; echo Discharging > battery/status
check flow_is drain
# Healthy input current is never filtered by the low-input consistency guard.
echo 2000000 > usb/current_now
check read_is 2000
# Unknown inputs remain unknown; no fabricated zeros.
echo invalid > usb/current_now
check read_is unknown
# Export follows the same evidence rule and retains valid bus voltage.
echo 0 > usb/current_now; echo -2800 > battery/current_now; echo Charging > battery/status
check test "$(_se_input)" = '"input":{"voltageMv":8300,"currentMa":null}'
# Drive the daemon's actual five-pass recovery block; no copied discriminator.
BLOCK=$(sed -n '/! -f \$TMPDIR\/\.hvrecover/,/^        fi$/p' "$execDir/accd.sh")
chDisabledByAcc=false; _ge_pause_cap(){ return 1; }; online(){ return 0; }
_wlog(){ :; }; _hv_lift(){ echo lift >> "$W/lifts"; }
recover_is(){
  rm -f "$W/.hvrecover" "$W/.hvzero" "$W/lifts"
  for ((step=0;step<5;step++)); do eval "$BLOCK"; done
  if [ "$1" = yes ]; then test -f "$W/lifts"; else test ! -f "$W/lifts"; fi
}
echo 0 > usb/current_now; echo -2569 > battery/current_now; echo Charging > battery/status
check recover_is no
echo 516 > battery/current_now; echo Discharging > battery/status
check recover_is yes
chDisabledByAcc=true
check recover_is no
chDisabledByAcc=false; _iclHeld=1
check recover_is no
unset _iclHeld; ampFactor=unknown
check recover_is no
# A pause/offline/policy change interrupts the consecutive collapse window.
ampFactor=1000; _DPOL=+; echo 516 > battery/current_now; echo Discharging > battery/status
for interruption in pause limit thermal offline; do
 rm -f "$W/.hvrecover" "$W/lifts"; echo 4 > "$W/.hvzero"
 chDisabledByAcc=false; _iclHeld=0; cap=1; on=0
 _ge_pause_cap(){ return "$cap"; }; online(){ return "$on"; }
 case "$interruption" in pause) chDisabledByAcc=true;; limit) cap=0;; thermal) _iclHeld=1;; offline) on=1;; esac
 eval "$BLOCK"
 chDisabledByAcc=false; _iclHeld=0; cap=1; on=0
 eval "$BLOCK"
 check test ! -f "$W/lifts"
done
printf '%s passed, %s failed\n' "$P" "$F"
[ "$F" = 0 ]
