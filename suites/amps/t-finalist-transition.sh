#!/system/bin/sh
# Exercise the production finalist against asynchronous hardware, not Android labels.
AMPS=${AMPS:-./amps.sh}
W=$(mktemp -d) || exit 1
trap 'rm -rf "$W"' EXIT
eval "$(sed -n '/^fstress_verdict()/,/^note_for()/{ /^note_for()/!p; }' "$AMPS")"
F=0
check(){ if "$@"; then echo "PASS $*"; else echo "FAIL $*"; F=$((F+1)); fi; }
BK=$W; BATT=$W; PSY=$W; CAP=50; ACTIVE=1; BLINDV=0; CUR_USABLE=1; TMAX=450; TEMPF=$W/temp
STRESS_HITS=12; STRESS_CYCLES=2; STRESS_CYCLE_HOLD=6; STRESS_HANDSOFF=20
node=$W/mmi_charging_enable
read1(){ if [ "$mode" = capacity-tick ] && [ "$clock" -gt 20 ] && [ "$1" = "$BATT/capacity" ]; then echo 51; else cat "$1"; fi; }; rd(){ cat "$1"; }; san(){ echo "$1"; }; snap_add(){ :; }
now(){ echo "$clock"; }; sleep(){ clock=$((clock+$1)); }; stop_check(){ :; }
over(){ [ "$mode" = deadline ] && [ "$clock" -ge 12 ]; }
batt_temp(){ if [ "$mode" = heat ] && [ "$clock" -ge 12 ]; then echo 460; else echo 300; fi; }
log(){ printf '%s\n' "$*" >> "$W/log"; }; recover_online(){ :; }
drop_finalist(){ dropped=1; }
wr(){
  [ "$mode" = write-fail ] && [ "$2" = 0 ] && return 1
  previous=$(cat "$1")
  printf '%s\n' "$2" > "$1"
  if [ "$previous" != "$2" ] || { [ "$mode" = retrigger ] && [ "$2" = 0 ]; }; then
    if [ "$2" = 0 ]; then off_at=$clock; off_count=$((off_count+1)); else on_at=$clock; fi
  fi
  last_write=$clock
}
med_cur(){
  if [ "$(cat "$node")" = 1 ]; then
    [ "$mode" = no-baseline ] && { echo 0; return; }
    [ "$mode" = resume-fail ] && [ "$off_count" -gt 0 ] && { echo 0; return; }
    [ "$mode" = slow-resume ] && [ "$off_count" -gt 0 ] && [ "$((clock-on_at))" -lt 36 ] && { echo 0; return; }
    echo -2000000; return
  fi
  age=$((clock-off_at))
  [ "$mode" = unknown ] && { echo unknown; return; }
  [ "$mode" = never-off ] && { echo -2000000; return; }
  [ "$mode" = leak ] && [ "$age" -ge 15 ] && { echo -2000000; return; }
  [ "$mode" = rearm-only ] && [ "$((clock-last_write))" -gt 4 ] && { echo -2000000; return; }
  [ "$age" -lt 7 ] && { echo -2000000; return; }
  echo 0
}
is_charging(){ [ "$1" = -2000000 ] && echo 1 || echo 0; }
chg_now(){ is_charging "$(med_cur)"; }
read_st(){ echo Charging; }
for mode in delayed retrigger slow-resume capacity-tick leak never-off resume-fail unknown deadline heat write-fail no-baseline rearm-only; do
  clock=0; off_at=0; on_at=0; last_write=0; off_count=0; dropped=0; _FS_SEEN=; _FS_UNVERIFIED=
  REASSERT=; STUCKS=; RESUMES=; le_enf=; SIGN_CONF=high
  echo 1 > "$node"; echo 50 > "$W/capacity"; : > "$W/log"
  finalist_stress mmi_charging_enable "$node 1 0" cut; rc=$?
  check test "$(cat "$node")" = 1
  case "$mode" in
    delayed|retrigger|slow-resume) check test "$rc:$dropped:$_FS_UNVERIFIED" = 0:0:;;
    capacity-tick) check test "$rc:$dropped:$_FS_UNVERIFIED" = 0:0:mmi_charging_enable;;
    no-baseline) check test "$off_count:$_FS_UNVERIFIED" = 0:mmi_charging_enable;;
    *) check test -n "$_FS_UNVERIFIED";;
  esac
  case "$mode" in
    leak|never-off|write-fail|rearm-only) check test "$dropped" = 1;;
  esac
  case "$mode" in
    resume-fail) check test -n "$STUCKS";;
    *) check test -z "$STUCKS";;
  esac
  echo "CASE $mode rc=$rc dropped=$dropped"
done
echo "finalist-transition: $F failed"
[ "$F" = 0 ]
