#!/system/bin/sh
# t-vfloat - voltage float hold: engages only on a measured hold drain, holds the battery flat by a
# closed loop on the charge counter, and always gives the phone its own values back.
#
# FIELD (Pixel 4 XL coral, rc25, 2026-10-06 float test v1.5): native hold (cc 0) drained 36-52 mA
# with the screen on; FV 4060 mV + FCC on held +9 mA (4050 -34, 4070 +26). The charger rounds FV
# to 10 mV steps, so every comparison must be against the read-back value.
#
# Fixture only: nodes are files, time is a file.

ID=t-vfloat
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }

ARM=${ARM:-${execDir:-/data/adb/vr25/acc}}
W=${W:-/data/local/tmp/t-vfloat}
[ -f "$ARM/accd.sh" ] || { no "no accd.sh in $ARM"; fin; }

rm -rf $W; mkdir -p $W/t $W/d/logs $W/ps/charger $W/ps/battery $W/ps/maxfg
{
  echo "TMPDIR=$W/t; dataDir=$W/d; W=$W; VF_PS=$W/ps; ACC_PSY=$W/ps; battCapacity=$W/ps/maxfg/capacity"
  echo 'date(){ case "$1" in +%s) cat $W/now;; *) command date "$@";; esac; }'
  echo 'present(){ [ ! -f $W/unplugged ]; }'
  echo 'online(){ [ ! -f $W/unplugged ]; }'
  echo '_ge_pause_cap(){ [ "$(batt_cap)" -ge 67 ]; }'
  echo '_le_resume_cap(){ [ "$(batt_cap)" -le 63 ]; }'
  echo 'batt_cap(){ cat $W/ps/maxfg/capacity; }'
  echo 'temp_now(){ cat $W/temp; }'
  echo '_wlog(){ echo "$*" >> $W/ledger; }'
  echo 'temperature=(38 42 37 55); capacity=(5 101 63 67 false); maxChargingVoltage=()'
  for f in _ge_pause_cap_raw _vf_at_limit _vf_log _vf_rd _vf_wr _vf_nodes _vf_bad vfloat_restore vfloat_step; do sed -n "/^  $f() {/,/^  }/p" "$ARM/accd.sh"; done
} > $W/lib.sh
. $W/lib.sh
for f in vfloat_step vfloat_restore _vf_wr; do command -v $f >/dev/null 2>&1 || no "accd.sh has no $f"; done
[ "$F" -eq 0 ] || fin

FV=$W/ps/charger/constant_charge_voltage_max; FC=$W/ps/charger/constant_charge_current_max
CC=$W/ps/battery/charge_counter; VB=$W/ps/battery/voltage_now; CAP=$W/ps/battery/capacity
_vf_wr(){ case "$1" in *voltage_max) echo $(( $2 / 10000 * 10000 )) > "$1";; *) echo "$2" > "$1";; esac; }
setcap(){ echo $1 > $CAP; echo ${2:-$1} > $W/ps/maxfg/capacity; }
reset(){ echo 1000 > $W/now; echo 4400000 > $FV; echo 0 > $FC; echo 2300000 > $CC; echo 4064000 > $VB; setcap 67
  echo 300 > $W/temp; rm -f $W/unplugged $W/d/.vfloat-* $W/t/.vf-* $W/d/logs/vfloat.log $W/ledger; unset _vfOn _vfObs _vfFV _vfFCC; maxChargingVoltage=(); }
pass(){ echo $(( $(cat $W/now) + ${1:-30} )) > $W/now; echo $(( $(cat $CC) + ${2:-0} )) > $CC; vfloat_step; }
hold(){ i=0; while [ $i -lt $1 ]; do pass 30 "$2"; i=$((i+1)); done; }
engage(){ reset; echo 3600000 > $FC; rm -f $W/unplugged; setcap 66; vfloat_step; setcap 67; echo 0 > $FC; hold 21 -200; }

reset; hold 21 0
[ "$(cat $FV)" = 4400000 ] && [ ! -f $W/d/.vfloat-stock ] && ok "a hold that does not drain (Tensor-like) is left alone" || no "float engaged on a flat hold (fv=$(cat $FV))"

engage
[ "$(cat $FV)" = 4060000 ] && [ "$(cat $FC)" = 1000000 ] && ok "10 min of ~20 mA hold drain: float at the resting voltage (4064 -> 4060 mV) with 1 A" || no "did not engage on a draining hold (fv=$(cat $FV) fcc=$(cat $FC))"
[ "$(cat $W/d/.vfloat-stock 2>/dev/null)" = "4400000 0" ] && ok "the phone's own voltage and current are saved before the first write" || no "stock values not saved: $(cat $W/d/.vfloat-stock 2>/dev/null)"
grep -q "engaged" $W/d/logs/vfloat.log && ok "engagement is logged with its reason" || no "nothing in vfloat.log"

hold 3 0; hold 5 500
[ "$(cat $FV)" = 4050000 ] && ok "battery charging under the float: one 10 mV step down" || no "no step down while charging (fv=$(cat $FV))"
hold 5 -500
[ "$(cat $FV)" = 4060000 ] && ok "battery draining under the float: one 10 mV step up" || no "no step up while draining (fv=$(cat $FV))"

hold 4 0; c=$(grep -c "phone changed" $W/d/logs/vfloat.log)
[ "$c" = 0 ] && ok "the charger's 10 mV rounding is not taken as the phone rewriting the value" || no "rounding counted as rewrites ($c)"

engage; i=0; while [ $i -lt 70 ]; do pass 30 -400; i=$((i+1)); done
[ "$(cat $FV)" = 4400000 ] && [ -f $W/t/.vf-skip ] && [ ! -f $W/d/.vfloat-bad ] && ok "still draining at the ceiling for 20 min (load beyond the charger): released until the next plug, not banned" || no "ceiling case wrong (fv=$(cat $FV), bad=$(cat $W/d/.vfloat-bad 2>/dev/null))"
touch $W/unplugged; pass 30 0; [ ! -f $W/t/.vf-skip ] && ok "the next plug may try again" || no "skip survived an unplug"

engage; for k in 1 2 3; do echo 4400000 > $FV; pass 300 0; done
[ "$(cat $FV)" != 4400000 ] && [ ! -f $W/d/.vfloat-bad ] && ok "3 rewrites spread over 15 min: set again, not banned" || no "spread rewrites banned the float"
engage; for k in 1 2 3 4; do echo 4400000 > $FV; pass 30 0; done
[ "$(cat $FV)" = 4400000 ] && grep -q "rewrote" $W/d/.vfloat-bad 2>/dev/null && ok "the phone keeps rewriting the voltage: released and learned" || no "fought the phone (bad=$(cat $W/d/.vfloat-bad 2>/dev/null))"

engage; setcap 69; pass 30 0
[ "$(cat $FV)" = 4400000 ] && [ -f $W/t/.vf-skip ] && ok "battery 2% over the limit: released at once, not retried this boot" || no "float kept running above the limit (fv=$(cat $FV))"

engage; touch $W/unplugged; pass 30 0
[ "$(cat $FV)" = 4400000 ] && [ "$(cat $FC)" = 3600000 ] && [ ! -f $W/d/.vfloat-stock ] && ok "unplug: stock voltage back and the charging current the phone used" || no "unplug left fv=$(cat $FV) fcc=$(cat $FC)"

engage; setcap 63; pass 30 0
[ "$(cat $FV)" = 4400000 ] && ok "resume level reached: released so the phone can charge normally" || no "float still on at the resume level"

engage; echo 385 > $W/temp; pass 30 0
[ "$(cat $FV)" = 4400000 ] && ok "battery at the cooldown temperature: released" || no "float kept on a warm battery"

engage; maxChargingVoltage=(4200); pass 30 0
[ "$(cat $FV)" = 4400000 ] && ok "user voltage limit set: released, the user's setting wins" || no "float overrode a user voltage limit"

reset; echo "4400000 0" > $W/d/.vfloat-stock; echo 4060000 > $FV; vfloat_step
[ "$(cat $FV)" = 4400000 ] && [ ! -f $W/d/.vfloat-stock ] && ok "left over from a crash or restart: restored on the first pass" || no "stale float never restored (fv=$(cat $FV))"

reset; touch $W/d/.vfloat-off; hold 21 -200
[ "$(cat $FV)" = 4400000 ] && ok ".vfloat-off disables it" || no ".vfloat-off ignored"

reset; maxChargingVoltage=(4200); hold 21 -200
[ "$(cat $FV)" = 4400000 ] && ok "never engages over a user voltage limit" || no "engaged over a user voltage limit"

engage; vfloat_restore exit
[ "$(cat $FV)" = 4400000 ] && [ "$(cat $FC)" = 0 ] && ok "daemon exit while held: stock voltage and the phone's hold current (0) back" || no "exit restore wrong fv=$(cat $FV) fcc=$(cat $FC)"

reset; setcap 67 66; hold 21 -200
[ "$(cat $FV)" = 4060000 ] && ok "coral: firmware holds at battery/capacity 67 while maxfg reads 66, the draining hold still engages" || no "gauge one point under the firmware level blocked the float (fv=$(cat $FV))"

engage; hold 21 0
grep -q ', holding$' $W/d/logs/vfloat.log && [ -f $W/d/.vfloat-learned ] && ok "a float that holds the battery flat for 10 min is learned for this phone" || no "holding float not learned (learned=$(cat $W/d/.vfloat-learned 2>/dev/null))"

reset; unset _vfSeed; hold 3 0
[ "$(cat $FV)" = 4400000 ] && ok "not learned: a fresh plug still waits for a measured drain" || no "engaged without a drain or a learned marker (fv=$(cat $FV))"

reset; unset _vfSeed; echo "4060 mV at 67%" > $W/d/.vfloat-learned; hold 3 0
[ "$(cat $FV)" = 4060000 ] && [ "$(cat $FC)" = 1000000 ] && grep -q 'engaged at 67% (learned)' $W/d/logs/vfloat.log && ok "learned: the next plug floats within ~1 min of reaching the limit, no drain test" || no "learned float did not engage early (fv=$(cat $FV))"
touch $W/unplugged; pass 30 0
[ "$(cat $FV)" = 4400000 ] && [ -f $W/d/.vfloat-learned ] && ok "learned float still gives the stock voltage back on unplug, and stays learned" || no "learned unplug wrong (fv=$(cat $FV))"

reset; unset _vfSeed; echo "10-06 18:32:28 window 616s: battery 5 mA at 4060 mV, holding" > $W/d/logs/vfloat.log; hold 3 0
[ -f $W/d/.vfloat-learned ] && [ "$(cat $FV)" = 4060000 ] && ok "coral upgrade: a float that held on an older build is learned from vfloat.log" || no "existing holding record not learned (fv=$(cat $FV))"

reset; unset _vfSeed; echo "4060 mV at 67%" > $W/d/.vfloat-learned; echo 4088000 > $VB; hold 3 0
[ "$(cat $FV)" = 4060000 ] && ok "coral 10-08: right after charging the pack reads 4088 mV; a learned engage starts at the 4060 mV that held, not above rest" || no "learned engage started above the voltage that held (fv=$(cat $FV))"

reset; unset _vfSeed; echo "4060 mV at 80%" > $W/d/.vfloat-learned; echo 4088000 > $VB; hold 3 0
[ "$(cat $FV)" = 4080000 ] && ok "a voltage learned at another charge level is not used" || no "learned voltage from 80% applied at 67% (fv=$(cat $FV))"

reset; unset _vfSeed; echo "from vfloat.log" > $W/d/.vfloat-learned
printf '%s\n' "10-07 23:10:20 engaged at 66%: the hold lost 7 mAh in 10 min (41 mA); resting 4057 mV (20 samples); float 4050 mV, 1000 mA; phone's own: 4400000 uV / 0 uA" "10-07 23:58:58 window 707s: battery 0 mA at 4060 mV, holding" > $W/d/logs/vfloat.log
vfloat_step
[ "$(cat $W/d/.vfloat-learned)" = "4060 mV at 66%" ] && ok "coral upgrade: the holding voltage and level come back from vfloat.log" || no "learned voltage not recovered: $(cat $W/d/.vfloat-learned)"

reset; unset _vfSeed; echo "from vfloat.log" > $W/d/.vfloat-learned
printf '%s\n' "10-07 23:10:20 engaged at 66%: x" "10-07 23:58:58 window 707s: battery 0 mA at 4060 mV, holding" "10-08 00:01:47 released (unplugged): x" \
  "10-08 09:00:00 engaged at 80%: x" "10-08 09:04:00 window 240s: battery -40 mA, float now 4160 mV" "10-08 09:10:00 released (unplugged): x" > $W/d/logs/vfloat.log
vfloat_step
[ "$(cat $W/d/.vfloat-learned)" = "4060 mV at 66%" ] && ok "a later session at 80% that never held does not lend its level to the 66% holding voltage" || no "voltage and level paired across sessions: $(cat $W/d/.vfloat-learned)"

reset; unset _vfSeed; echo "from vfloat.log" > $W/d/.vfloat-learned
printf '%s\n' "10-07 23:58:58 window 707s: battery 0 mA at 4060 mV, holding" "10-08 00:01:47 released (unplugged): x" > $W/d/logs/vfloat.log
vfloat_step
[ "$(cat $W/d/.vfloat-learned)" = "from vfloat.log" ] && ok "a holding line whose engage was trimmed from the log teaches no voltage" || no "voltage learned without its level: $(cat $W/d/.vfloat-learned)"

engage; hold 21 0; _vfTgt=4050000; _vfAct=4050000; echo 4050000 > $FV; hold 21 0
[ "$(cat $W/d/.vfloat-learned)" = "4050 mV at 67%" ] && ok "every holding window refreshes the learned voltage" || no "learned voltage not refreshed: $(cat $W/d/.vfloat-learned)"

reset; unset _vfSeed; echo x > $W/d/.vfloat-learned; echo "rewrote" > $W/d/.vfloat-bad; hold 3 0
[ "$(cat $FV)" = 4400000 ] && ok "learned never overrides a phone marked bad" || no "learned float engaged on a bad phone"

reset; unset _vfSeed; echo x > $W/d/.vfloat-learned; setcap 66 66; hold 3 0
[ "$(cat $FV)" = 4400000 ] && ok "learned still waits for the limit: no float while charging toward it" || no "learned float engaged below the limit"

fin
