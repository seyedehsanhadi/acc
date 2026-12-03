#!/system/bin/sh
# Execute real wait helpers with sensor latency and suspend-inclusive elapsed time.
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR_T:-${TMPDIR:-/data/local/tmp}}/cd-deadline.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0; F=0
ok(){ P=$((P+1)); echo "PASS $*"; }
no(){ F=$((F+1)); echo "FAIL $*"; }
lift(){ awk -v f="  $1() {" '$0==f {p=1} p {print} p && $0=="  }" {exit}' "$D/accd.sh"; }
for fn in _cd_wait _cdthr_rank _cdthr_room _hr_mark _cdthr_gone _cdthr_release _cdthr_cycle; do eval "$(lift "$fn")"; done
_cd_clock(){ [ "$mode" != missing ] || return 1; _cdNow=$now; }
date(){ echo "$now"; }
present(){ return 0; }; _lt_pause_cap(){ return 0; }
_cdthr_live(){ [ "$live" = true ]; }; _fs_watch(){ if [ "$mode" = latency ]; then now=$((now+2)); mode=none; fi; }; _fs_unsafe(){ return 1; }; _wlog(){ :; }; flight_rec(){ :; }
temp_now(){ echo 380; }
_cd_check(){ checks=$((checks+1)); [ "$mode" != overhead ] || now=$((now+2)); [ "$mode" != hot ] || [ "$now" -lt 100 ]; }
sleep(){
 sleeps=$((sleeps+1)); now=$((now+$1))
 if { [ "$live" = false ] && [ "$sleeps" = 1 ]; } || { [ "$live" = true ] && [ "$sleeps" = 2 ]; }; then
  case "$mode" in suspend|hot) now=$((now+120));; backward) now=$((now-100));; esac
 fi
}
reset(){ now=1000; sleeps=0; checks=0; live=false; TMPDIR=$W; dataDir=$W; loopDelay=(3 3); temperature=(38 42 37 55); cooldownRatio=(60 30); _cdthrN=$W/node; _cdthrSet=0; _cdthrOwned=false; _cdthrRestore=0; _cdthrT=; _cdthrEaseT=; echo 0 > "$W/node"; }
reset; mode=suspend; _cd_wait 30 present
[ "$sleeps" = 1 ] && ok 'expired wait does not add the remaining sleeps after suspension' || no "suspension added $sleeps sleeps"
reset; mode=overhead; _cd_wait 30
[ "$now" -le 1035 ] && ok 'sensor work counts toward the configured wait' || no "30 second wait took $((now-1000)) seconds"
reset; mode=missing; _cd_wait 30
[ "$sleeps" = 10 ] && ok 'unavailable elapsed clock retains bounded legacy wait' || no 'clock failure changed fallback'
reset; mode=backward; _cd_wait 30
[ "$sleeps" = 10 ] && ok 'clock rollback cannot extend a wait' || no 'clock rollback extended wait'
reset; mode=hot; now=0; _cd_wait 30; status=$?
[ "$status" = 1 ] && [ "$sleeps" = 1 ] && ok 'safety is rechecked before an expired wait returns' || no 'expired deadline bypassed safety'
reset; mode=suspend; live=true; _cdthr_cycle
[ "$sleeps" = 2 ] && [ "$_cdthrSet" = 3 ] && [ "$(cat "$W/node")" = 3 ] && ok 'throttle reassessment uses elapsed time across suspension' || no "throttle reassessment added $sleeps sleeps"
# Below the thermal trigger (capacity-triggered cooldown), no early heat reassessment applies.
reset; mode=latency; live=true; temp_now(){ echo 379; }; _cdthr_cycle
[ "$now" = 1095 ] && ok 'throttle uses a short final sleep after elapsed-time adjustment' || no "throttle deadline overran: $now"
echo "t-cooldown-deadline: $P passed, $F failed"
[ "$F" = 0 ]
