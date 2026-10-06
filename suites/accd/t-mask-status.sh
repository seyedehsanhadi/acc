#!/system/bin/sh
# t-mask-status - with Capacity Mask on, Android must see the real charging status, not a frozen one.
#
# FIELD (Kal, Galaxy Z Fold5 q5q, rc26 test23): lock screen stopped showing charging info.
# dumpsys battery: "(UPDATES STOPPED)", AC powered: true, status: 3 (discharging) while the flight log
# read Charging at 3.4 A. The mask writes ac/level/temp through `dumpsys battery set`, which freezes
# Android's whole battery snapshot at the first write; status was never written, so it stayed at
# whatever it was when the override began (10.5 days of uptime earlier).
#
# Fixture only: dsys_batt is a recorder.

ID=t-mask-status
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }

ARM=${ARM:-${execDir:-/data/adb/vr25/acc}}
W=${W:-/data/local/tmp/t-mask-status}
[ -f "$ARM/accd.sh" ] || { no "no accd.sh in $ARM"; fin; }
rm -rf $W; mkdir -p $W/t
TMPDIR=$W/t
eval "$(sed -n '/^  mask_capacity() {/,/^  }/p' "$ARM/accd.sh")"
is_android(){ :; }
calc(){ awk "BEGIN {print $*}"; }
batt_cap(){ cat $W/cap; }
temp_now(){ echo 300; }
present(){ [ -f $W/plugged ]; }
read_status(){ cat $W/st; }
dsys_batt(){ echo "$*" >> $W/calls; }
capacity=(5 101 86 95 true)

run(){ : > $W/calls; mask_capacity; }
echo 60 > $W/cap; touch $W/plugged; echo Charging > $W/st
run
grep -qx "set status 2" $W/calls && ok "plugged and charging: Android is told status 2 (charging)" || no "charging status not written: $(tr '\n' '|' < $W/calls)"

echo Discharging > $W/st; rm -f $W/plugged
run
grep -qx "set status 3" $W/calls && ok "unplugged: status 3 (discharging)" || no "discharging status not written: $(tr '\n' '|' < $W/calls)"

touch $W/plugged; echo Charging > $W/st; run
echo Idle > $W/st
run
grep -qx "set status 4" $W/calls && ok "a status change alone (same level, plug, temp) is pushed: Idle -> 4" || no "status change with nothing else changed was not pushed: $(tr '\n' '|' < $W/calls)"

echo 95 > $W/cap; echo Idle > $W/st; run
grep -qx "set status 5" $W/calls && ok "held at the pause level, masked 100%: shown as full (5)" || no "masked 100% while held not shown full: $(tr '\n' '|' < $W/calls)"

echo Discharging > $W/st; run
grep -qx "set status 5" $W/calls && ok "held by a drain switch at masked 100% while plugged: shown as full" || no "drain hold at 100% shown as discharging: $(tr '\n' '|' < $W/calls)"

echo Unknown > $W/st; echo 61 > $W/cap; run
grep -q "set status" $W/calls && no "an unknown status was written: $(tr '\n' '|' < $W/calls)" || ok "an unknown status is not invented"

fin
