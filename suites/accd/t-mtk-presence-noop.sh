#!/system/bin/sh
# Replay angelica's unplugged topology and zero/zero switch using shipped functions.
execDir=${execDir:-/data/adb/vr25/acc}
W=${TMPDIR:-/tmp}/acc-mtk-$$
mkdir -p "$W" || exit 2
trap 'cd /; rm -rf "$W"' EXIT
P=0 F=0
check(){ if "$@"; then P=$((P+1)); else F=$((F+1)); echo "FAIL: $*"; fi; }
load(){ eval "$(sed -n "/^$1() {/,/^}/p" "$2")"; }
BI=$execDir/batt-interface.sh MF=$execDir/misc-functions.sh SE=$execDir/state-export.sh
for fn in present_node present present_f online online_f read_status; do load "$fn" "$BI"; done
for fn in _se_supply_nodes _se_plugged; do
  eval "$(sed -n "/^$fn() {/,/^}/p" "$SE" | sed "s|/sys/class/power_supply|$W|g")"
done
_SE_SUPPLY='^ac/|^usb/|^mtk-.*(chg|charger)/|^wireless/|ucsi.*pmic'
cd "$W" || exit 2
for n in ac usb mtk-master-charger battery; do mkdir "$n"; echo 0 > "$n/online"; done
echo Charging > battery/status; battStatus=battery/status
echo 1 > mtk-master-charger/present
unset _presentF _onlineF
present; r=$?; check test "$r" = 1
check test "$(_se_plugged)" = false
echo 1 > ac/online
check present; check test "$(_se_plugged)" = true
echo 0 > ac/online; echo 1 > usb/present; unset _presentF
check present; check test "$(_se_plugged)" = true
echo 0 > usb/present
mkdir ucsi-source-psy-pmic; echo 1 > ucsi-source-psy-pmic/online; unset _onlineF
check present; check test "$(_se_plugged)" = true
echo 0 > ucsi-source-psy-pmic/online
echo unknown > mtk-master-charger/online
check present; check test "$(_se_plugged)" = true

for fn in flip_sw parse_value; do load "$fn" "$MF"; done
TMPDIR=$W; currFile=$W/current; curThen=$W/before; echo 200000 > "$currFile"
write(){ eval "value=$1"; [ "$2" != "$W/fail" ] || return 1; printf '%s=%s\n' "$2" "$value" >> "$W/writes"; printf '%s\n' "$value" > "$2"; }
echo 0 > "$W/switch"; echo 0 > "$W/max"
chargingSwitch=("$W/switch" 0 "$W/max")
flip_sw off; r=$?; check test "$r" != 0
check test ! -s "$W/writes"
flip_sw on; check test "$?" = 0
: > "$W/max"; : > "$W/writes"
flip_sw off; r=$?; check test "$r" != 0
check test ! -s "$W/writes"
flip_sw on; check test "$?" = 0
echo 1 > "$W/max"; : > "$W/writes"
flip_sw off; check test "$?" = 0; check test "$(cat "$W/switch")" = 1
# Setup writes in real multi-node switches are not effective cuts, but must execute in order.
echo 1 > "$W/setup"; echo 0 > "$W/effective"; : > "$W/writes"
chargingSwitch=("$W/setup" 0 0 "$W/effective" 0 1 "$W/setup" 1 1)
flip_sw off; check test "$?" = 0
check test "$(cat "$W/setup")" = 1; check test "$(wc -l < "$W/writes" | tr -d ' ')" = 3
echo 0 > "$W/fail"; : > "$W/writes"
chargingSwitch=("$W/setup" 0 0 "$W/fail" 0 1 "$W/setup" 1 1)
flip_sw off; r=$?; check test "$r" != 0
check test "$(wc -l < "$W/writes" | tr -d ' ')" = 2
chargingSwitch=("$W/switch" 0::0 0::1)
flip_sw off; check test "$?" = 0; check test "$(cat "$W/switch")" = '0 1'
chargingSwitch=("$W/switch" enabled disabled)
flip_sw off; check test "$?" = 0; check test "$(cat "$W/switch")" = disabled

load _se_trust "$SE"
check test "$(_se_trust Charging charging -230000 bootstrap flat true)" = unverified
check test "$(_se_trust Discharging drain 230000 unstable flat true)" = unverified
check test "$(_se_trust Charging charging 230000 physics flat true)" = trusted
check test "$(_se_trust Charging charging 230000 bootstrap rising true)" = trusted
check test "$(_se_trust Charging discharging -230000 bootstrap flat false)" = measured
check test "$(_se_trust 'Not charging' bypass 0 bootstrap flat true)" = trusted

# Discovery must not adopt an already stopped battery after a failed/no-op write.
load cycle_switches "$MF"
kernel_owned_level_switch(){ return 1; }
journal_blacklisted(){ return 1; }
journal_arm(){ echo armed > "$dataDir/.probe-pending"; }
journal_disarm(){ rm -f "$dataDir/.probe-pending"; }
current_now(){ cat "$currFile"; }
not_charging(){ echo called >> "$W/observed"; return 0; }
hand_back_or_hold(){ echo restore >> "$W/cleanup"; flip_sw on || :; }
release_unowned_probes(){ :; }
isAccd=false; acc_t=true; dataDir=$W/data; mkdir -p "$dataDir" "$W/fake-install"
realExec=$execDir; execDir=$W/fake-install; echo ':' > "$execDir/write-config.sh"
echo 0 > "$W/max"
printf '%s\n' "$W/switch 0 $W/max" > "$W/ch-switches"
cycle_switches off '' false
check test ! -f "$dataDir/.last-good-switch"
check test ! -f "$dataDir/.probe-pending"
check test ! -s "$W/observed"
check test -s "$W/cleanup"
echo 1 > "$W/max"
cycle_switches off '' false
check test -s "$dataDir/.last-good-switch"
check test -s "$W/observed"
execDir=$realExec

# Real cleanup path: at the pause limit, release a failed partial group after no adoption.
load hand_back_or_hold "$MF"; load release_unowned_probes "$MF"
at_or_above_pause(){ return 0; }
write(){ eval "value=$1"; { [ "$2" != "$W/fail" ] || [ "$value" != 1 ]; } || return 1; printf '%s=%s\n' "$2" "$value" >> "$W/writes"; printf '%s\n' "$value" > "$2"; }
rm -f "$dataDir/.last-good-switch" "$W/observed"; : > "$W/writes"
echo 1 > "$W/fail"
printf '%s\n' "$W/setup 1 1 $W/fail 0 1" > "$W/ch-switches"
execDir=$W/fake-install
cycle_switches off '' false
execDir=$realExec
check test ! -f "$dataDir/.last-good-switch"
check test ! -s "$W/observed"
check test ! -f "$W/.sweep-held"
check test "$(cat "$W/fail")" = 0
check test ! -f "$dataDir/.probe-pending"

# The CLI must also reject every failed OFF result, restore, and never print works.
load test_charging_switch_ "$execDir/acc.sh"
not_charging(){ echo called >> "$W/observed"; [ "$flip" = off ]; }
switch_fails(){ echo rejected > "$W/rejected"; return 10; }
print_switch_works(){ echo works > "$W/works"; }
_status=Idle; blacklisted=false
rm -f "$W/observed"; echo 0 > "$W/max"; : > "$W/writes"
test_charging_switch_ "$W/switch" 0 "$W/max" >/dev/null; r=$?
check test "$r" = 10
check test -f "$W/rejected"
check test ! -f "$W/works"
check test ! -s "$W/observed"
check test -s "$W/writes"
echo "mtk-presence-noop: $P passed, $F failed"
[ "$F" = 0 ]
