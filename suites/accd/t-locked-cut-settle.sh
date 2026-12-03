#!/system/bin/sh
# A failed observation of a manual cut must not undo the cut we are trying to hold.
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR:-/tmp}/locked-cut.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0 F=0
check(){ if "$@"; then P=$((P+1)); else echo "FAIL $*"; F=$((F+1)); fi; }
eval "$(sed -n '/^disable_charging() {/,/^}/p' "$D/misc-functions.sh")"
dataDir=$W; TMPDIR=$W; isAccd=true; capacity=(5 101 45 50 false)
chargingSwitch=("$W/gate" 1 0 --); echo 1 > "$W/gate"
in_charger_mode(){ return 1; }
flip_sw(){ echo "$1" >> "$W/events"; case "$1" in off) echo 0 > "$W/gate";; on) echo 1 > "$W/gate";; esac; }
sw_holds(){ return 1; }
not_charging(){ $confirmed; }
warn_once_per(){ :; }
unset_switch(){ unset_called=true; }
cycle_switches_off(){ discovery=true; }
true > "$W/.user-locked"; confirmed=false; unset_called=false; discovery=false
disable_charging; result=$?
check test "$result" = 7
check test "$(cat "$W/gate")" = 0
check test "$(cat "$W/events")" = off
check test "$unset_called/$discovery" = false/false
disable_charging; check test "$(cat "$W/gate")" = 0
confirmed=true; disable_charging
check test "$chDisabledByAcc" = true
check test "$(cat "$W/gate")" = 0
rm "$W/.user-locked"; confirmed=false; true > "$W/events"
disable_charging
check test "$unset_called/$discovery" = true/true
check test "$(tail -1 "$W/events")" = on
echo "locked-cut-settle: $P passed, $F failed"
[ "$F" = 0 ]
