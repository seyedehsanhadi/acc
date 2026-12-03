#!/system/bin/sh
# Run production cooldown helpers against changing sensors and a simulated clock.
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR_T:-${TMPDIR:-/data/local/tmp}}/cd-safety.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
TMPDIR=$W; dataDir=$W
P=0; F=0
ok(){ P=$((P+1)); echo "PASS $*"; }
no(){ F=$((F+1)); echo "FAIL $*"; }
lift(){ awk -v name="$1" '$0 ~ "^ *" name "\\(\\) \\{" {match($0,/^ */); indent=substr($0,1,RLENGTH); p=1} p{print} p && $0==indent "}"{exit}' "$2"; }
for fn in _temp_shutdown_check _thermal_hold_active _ge_pause_cap _cd_due _cd_check _cd_wait _cdthr_rank _cdthr_room _hr_mark _cdthr_gone _cdthr_release _cdthr_cycle; do eval "$(lift "$fn" "$D/accd.sh")"; done
temperature_now(){ echo "$temp"; }
temp_now(){ echo "$temp"; }
batt_cap(){ echo "$level"; }
volt_now(){ echo "$mv"; }
_lt_pause_cap(){ ! _ge_pause_cap; }
present(){ $plugged; }
_cd_held(){ $plugged; }
_fs_watch(){ :; }
flight_rec(){ samples=$((samples+1)); }
_wlog(){ :; }
_fs_unsafe(){ return 1; }
_cdthr_live(){ $live; }
_cdthr_why(){ :; }
shutdown(){ shutdowns=$((shutdowns+1)); }
disable_charging(){ cuts=$((cuts+1)); chDisabledByAcc=true; }
not_charging(){ ! $flow; }
switch_release_observed(){ $released; }
_resume_check(){ :; }
date(){ echo "$clockNow"; }
_cd_clock(){ _cdNow=$clockNow; }
sleep(){
 clockNow=$((clockNow+$1))
 if [ "$event" = romloss ] && [ "$clockNow" -ge 5 ]; then echo 1 > "$W/node"; live=false; fi
 if [ "$clockNow" -ge 6 ]; then
  case $event in temp) temp=420;; shutdown) temp=550;; capacity) level=90;; voltage) mv=4200;; romloss) echo 1 > "$W/node"; live=false;; recover) live=true; flow=true;; unplug) plugged=false;; esac
 fi
}
reset(){
 clockNow=0; temp=380; level=89; mv=4100; plugged=true; live=false; flow=false; released=false
 cuts=0; shutdowns=0; samples=0; mtReached=false; chDisabledByAcc=false; _resumePending=false
 temperature=(38 42 37 55); capacity=(10 101 85 90 false); cooldownRatio=(60 30); loopDelay=(3 3)
 _cdthrN=$W/node; _cdthrSet=0; _cdthrT=; _cdthrEaseT=; _cdthrOwned=false; _cdthrRestore=0; echo 0 > "$W/node"
 rm -f "$W/.cdthr-bad"
}
for mode in vendor charge hold; do
 for event in temp shutdown capacity voltage; do
  reset; [ "$event" != voltage ] || capacity[3]=4200
  case $mode in vendor) live=true; _cdthr_cycle;; charge) _cd_wait 60;; hold) chDisabledByAcc=true; _cd_wait 30 _cd_held;; esac
  if [ "$clockNow" -le 9 ] && [ "$cuts" -gt 0 ]; then ok "$mode stops promptly on $event ($clockNow seconds)"; else no "$mode misses $event: elapsed=$clockNow cuts=$cuts"; fi
  if [ "$event" = shutdown ]; then [ "$shutdowns" -gt 0 ] && ok "$mode reaches shutdown check" || no "$mode skipped shutdown"; fi
 done
done
reset; event=none; _cd_wait 60
[ "$clockNow" = 60 ] && ok 'ordinary charge keeps the configured duration' || no "ordinary duration $clockNow"
reset; event=recover; _cd_wait 60
[ "$clockNow" -le 9 ] && ok 'returning vendor session promptly re-enters cooldown policy' || no "vendor recovery waited $clockNow seconds"
reset; event=recover; : > "$W/.cdthr-bad"; _cd_wait 60
[ "$clockNow" = 60 ] && ok 'failed vendor throttle retains binary fallback timing' || no 'failed throttle retries early'
reset; event=unplug; _cd_wait 60
[ "$clockNow" -le 9 ] && ok 'unplug interrupts charge wait' || no 'unplug waits full cycle'
reset; event=none; temp=395; mtReached=true; _cd_wait 60
[ "$clockNow" = 0 ] && [ "$cuts" -gt 0 ] && ok 'thermal hysteresis remains held' || no 'thermal hysteresis released'
reset; event=none; temp=garbage; _cd_wait 3
[ "$shutdowns" = 0 ] && ok 'unreadable temperature never triggers shutdown' || no 'unreadable sensor caused shutdown'
# Borrowing a ROM throttle value does not give ACC permission to clear it later.
reset; live=true; event=none; _cdthrSet=1; _cdthrT=390; _cdthrOwned=true; echo 5 > "$W/node"
_cdthr_cycle; live=false; _cdthr_release now
[ "$(cat "$W/node")" = 5 ] && ok 'release preserves a followed ROM value' || no 'release erased the ROM throttle'
# Cleanup must restore the restriction that existed before ACC tightened it.
reset; live=true; event=none; echo 5 > "$W/node"
_cdthr_cycle; _cdthr_release now
[ "$(cat "$W/node")" = 5 ] && ok 'release restores the previous ROM restriction' || no 'release removed the previous ROM restriction'
echo 0 > "$W/node"; _cdthr_cycle; _cdthr_release now
[ "$(cat "$W/node")" = 0 ] && ok 'new ownership snapshots the new session baseline' || no 'new session inherited the previous restore value'
reset; live=true; event=none; echo 4 > "$W/node"
_cdthr_cycle; clockNow=$((clockNow+15)); _cdthr_release
[ "$(cat "$W/node")" = 4 ] && [ "$_cdthrSet" = 0 ] && ok 'gradual release stops at the previous restriction' || no 'gradual release weakened the previous restriction'
reset; live=true; event=romloss
_cdthr_cycle
[ "$(cat "$W/node")" = 1 ] && ok 'failed-session cleanup preserves a newer ROM restriction' || no 'failed-session cleanup erased a newer ROM restriction'
# A concurrent ROM update during an easing write must not fall through to a weaker release.
reset; live=true; event=none; clockNow=30; _cdthrSet=3; _cdthrOwned=true; _cdthrRestore=7; echo 3 > "$W/node"
intercept=false
echo(){ if [ "${1-}" = 5 ] && ! $intercept; then intercept=true; command echo 1; else command echo "$@"; fi; }
_cdthr_release
unset -f echo
[ "$(cat "$W/node")" = 1 ] && ok 'failed easing preserves the concurrent ROM update' || no 'failed easing fell through and overwrote ROM update'
_cdthr_release now
[ "$(cat "$W/node")" = 1 ] && ok 'cleanup rereads ownership after an easing conflict' || no 'cleanup overwrote the lost ownership'
# A successful write remains ours even if the immediate readback fails.
reset; live=true; event=none; reads=0
read(){ reads=$((reads+1)); [ "$reads" != 2 ] || return 1; builtin read "$@"; }
_cdthr_cycle
unset -f read
_cdthr_release now
[ "$(cat "$W/node")" = 0 ] && ok 'failed initial readback restores the accepted throttle' || no 'accepted throttle orphaned after readback failure'
# A temporarily unreadable owned node must remain eligible for later cleanup.
reset; live=true; event=none; _cdthrSet=3; _cdthrOwned=true; echo 3 > "$W/node"
read(){ return 1; }
_cdthr_release now
unset -f read
_cdthr_release now
[ "$(cat "$W/node")" = 0 ] && ok 'cleanup retries after a failed ownership read' || no 'cleanup forgot ownership after a read failure'
reset; live=true; event=none; _cdthrSet=3; _cdthrOwned=true; echo 3 > "$W/node"
read(){ v=; return 0; }
_cdthr_release now
unset -f read
_cdthr_release now
[ "$(cat "$W/node")" = 0 ] && ok 'empty ownership read retains cleanup responsibility' || no 'empty read forgot ownership'
# A different ROM value after the failed read must never be overwritten.
reset; live=true; event=none; reads=0
read(){ reads=$((reads+1)); if [ "$reads" = 2 ]; then echo 1 > "$W/node"; return 1; fi; builtin read "$@"; }
_cdthr_cycle
unset -f read
_cdthr_release now
[ "$(cat "$W/node")" = 1 ] && ok 'failed readback preserves a concurrent stronger ROM value' || no 'failed readback overwrote the ROM'
# Easing is also a write: failed verification must not orphan the new value.
for conflict in no yes; do
 reset; live=true; event=none; clockNow=30; reads=0
 _cdthrSet=3; _cdthrOwned=true; _cdthrRestore=7; echo 3 > "$W/node"
 read(){ reads=$((reads+1)); if [ "$reads" = 2 ]; then [ "$conflict" != yes ] || echo 1 > "$W/node"; return 1; fi; builtin read "$@"; }
 _cdthr_release
 unset -f read
 _cdthr_release now
 expected=7; [ "$conflict" != yes ] || expected=1
 [ "$(cat "$W/node")" = "$expected" ] && ok "failed easing readback cleans up without overwriting ROM (conflict=$conflict)" || no "easing lost ownership (conflict=$conflict node=$(cat "$W/node"))"
done
# Execute the production binary cooldown loop, including its return-to-charge caller.
cycle=$(sed -n '/^        while \[ -n "${cooldownRatio\[0\]-}" \]; do$/,/^        _cdthr_release$/p' "$D/accd.sh")
if [ -z "$cycle" ]; then no 'could not extract the production cooldown loop'; else
 (
  _cdthr_cycle(){ return 1; }
  fast_session(){ return 1; }
  _ge_cooldown_cap(){ return 1; }
  is_charging(){ return 0; }
  online(){ return 0; }
  _temp_hold(){ return 1; }
  dsys_batt(){ :; }
  enable_charging(){ enables=$((enables+1)); chDisabledByAcc=false; }
  for event in temp shutdown capacity voltage; do
   reset; enables=0; _cdFreeze=false; _cdFreezeSw=; _presentF=fixture; chargingSwitch=(); cooldownCurrent=
   [ "$event" != voltage ] || capacity[3]=4200
   eval "$cycle"
   if [ "$enables" = 0 ] && [ "$clockNow" -le 9 ] && $chDisabledByAcc; then
    command echo "PASS binary loop stays cut across $event"
   else command echo "FAIL binary loop resumed across $event: enables=$enables elapsed=$clockNow"; fi
  done
 ) > "$W/cycle-result"
 while IFS= read -r result; do
  case "$result" in PASS*) ok "${result#PASS }";; *) no "$result";; esac
 done < "$W/cycle-result"
fi
# Delayed recovery must be reconciled without clearing an unsolicited or failed cut.
resume=$(lift _resume_check "$D/misc-functions.sh")
if [ -z "$resume" ]; then no 'no shared delayed-resume reconciliation'; else
 eval "$resume"
 reset; chDisabledByAcc=true; _resumePending=true; _resume_check
 $chDisabledByAcc && ok 'failed resume keeps ownership' || no 'failed resume lost ownership'
 flow=true; _resume_check
 ! $chDisabledByAcc && ok 'observed delayed charging clears ownership' || no 'delayed charging still marked cut'
 reset; chDisabledByAcc=true; flow=true; _resume_check
 $chDisabledByAcc && ok 'unsolicited charging does not clear a commanded cut' || no 'unsolicited resume excused'
 reset; chDisabledByAcc=true; _resumePending=true; released=true; _resume_check
 ! $chDisabledByAcc && ok 'verified input-cut release remains supported' || no 'input-cut release regressed'
 reset; chDisabledByAcc=true; _resumePending=true; plugged=false; _resume_check
 ! $chDisabledByAcc && ok 'unplug clears pending resume ownership' || no 'unplug retains stale ownership'
 if ( set -u; unset chDisabledByAcc; _resumePending=true
      not_charging(){ return 0; }; present(){ return 0; }; switch_release_observed(){ return 1; }
      _resume_check; [ "$_resumePending" = false ] ) 2>/dev/null; then
  ok 'CLI resume tolerates an unset daemon ownership flag'
 else no 'CLI resume aborted on an unset daemon ownership flag'; fi
fi
echo "t-cooldown-safety: $P passed, $F failed"
[ "$F" = 0 ]
