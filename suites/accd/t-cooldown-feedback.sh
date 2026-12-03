#!/system/bin/sh
# Reproduce Test48's warm ROM relaxation and delayed thermal feedback with production helpers.
AD=${AD:-${execDir:-/data/adb/vr25/acc}/accd.sh}
W=${TMPDIR:-/data/local/tmp}/cooldown-feedback.$$
mkdir -p "$W"
trap 'rm -rf "$W"' EXIT
P=0; F=0
ok(){ P=$((P+1)); echo "PASS $*"; }
no(){ F=$((F+1)); echo "FAIL $*"; }
lift(){ awk -v f="  $1() {" '$0==f {p=1} p {print} p && $0=="  }" {exit}' "$AD"; }
for fn in _cdthr_rank _cdthr_room _hr_mark _cdthr_cycle _cdthr_release _cdthr_gone; do eval "$(lift "$fn")"; done
command -v _cdthr_cycle >/dev/null || exit 2
reset(){
 TMPDIR=$W; _cdthrN=$W/node; echo 3 > "$_cdthrN"
 _cdthrSet=3; _cdthrT=413; _cdthrOwned=true; _cdthrRestore=0; _cdthrEaseT=0
 temperature=(38 42 37 55); cooldownRatio=(60 30)
 now=100; temp=412; mode=; veto=; checks=0; cutoff=999; noClock=false
 rm -f "$W/.cdthr-bad"; : > "$W/log"
}
temp_now(){ echo "$temp"; }
_cd_clock(){ $noClock && return 1; _cdNow=$now; }
date(){ [ "$1" = +%s ] && echo "$now" || command date "$@"; }
sleep(){
 now=$((now+$1))
 case "$mode" in
  hot) temp=416;;
  cool) temp=375;;
  weaker) echo 5 > "$_cdthrN";;
  stronger) echo 1 > "$_cdthrN";;
  unknown) echo 9 > "$_cdthrN";;
 esac
}
_cd_check(){ checks=$((checks+1)); [ "$checks" -lt "$cutoff" ]; }
_lt_pause_cap(){ :; }; present(){ :; }; _cdthr_live(){ :; }
_fs_watch(){ :; }; flight_rec(){ :; }; _cdthr_why(){ :; }
_fs_unsafe(){ [ -n "$veto" ] && [ "$1" = "$veto" ]; }
_wlog(){ echo "$*" >> "$W/log"; }

reset; _cdthrSet=1; echo 3 > "$_cdthrN"; _cdthr_cycle
[ "$(cat "$_cdthrN")" = 1 ] && ok 'warm but falling temperature retains the stronger ACC throttle at entry' || no 'entry relaxed at 41.2C'
reset; _cdthrSet=1; echo 1 > "$_cdthrN"; mode=weaker; _cdthr_cycle
[ "$(cat "$_cdthrN")" = 1 ] && ok 'warm ROM overwrite is restored during the wait' || no 'wait relaxed at 41.2C'
reset; _cdthrSet=1; temp=370; echo 5 > "$_cdthrN"; _cdthr_cycle
[ "$(cat "$_cdthrN")" = 5 ] && ok 'configured recovery temperature permits ROM relaxation' || no 'recovered pack could not relax'
reset; mode=hot; _cdthr_cycle; elapsed=$((now-100)); _cdthr_cycle
[ "$elapsed" -ge 15 ] && [ "$elapsed" -le 20 ] && [ "$(cat "$_cdthrN")" = 1 ] && ok 'continued heating tightens after settling, before the 90-second boundary' || no "late thermal feedback: elapsed=$elapsed node=$(cat "$_cdthrN")"
reset; mode=hot; noClock=true; _cdthr_cycle; elapsed=$((now-100)); _cdthr_cycle
[ "$elapsed" -ge 15 ] && [ "$elapsed" -le 20 ] && [ "$(cat "$_cdthrN")" = 1 ] && ok 'feedback remains bounded when the monotonic clock is unavailable' || no "clock fallback: elapsed=$elapsed"
reset; mode=cool; _cdthr_cycle
[ "$now" -ge 190 ] && [ "$(cat "$_cdthrN")" = 3 ] && ok 'effective cooling does not trigger an early stronger throttle' || no 'cooling escalated'
reset; mode=stronger; _cdthr_cycle
[ "$(cat "$_cdthrN")" = 1 ] && ok 'stronger ROM throttle survives' || no 'stronger ROM throttle overwritten'
reset; mode=unknown; _cdthr_cycle
[ "$(cat "$_cdthrN")" = 9 ] && ok 'unknown ROM value is left untouched' || no 'unknown ROM value overwritten'
reset; mode=hot; _cdthr_cycle; veto='cooldown throttle: cool_down <- 1'; _cdthr_cycle
[ -f "$W/.cdthr-bad" ] && [ "$(cat "$_cdthrN")" != 1 ] && ok 'learned unsafe tightening still takes the fallback path' || no 'unsafe tightening attempted'
reset; mode=hot; cutoff=4; _cdthr_cycle; rc=$?
[ "$rc" = 1 ] && [ "$now" -lt 115 ] && ok 'policy/safety preemption precedes feedback' || no 'safety check delayed'
echo "t-cooldown-feedback: $P passed, $F failed"
[ "$F" = 0 ]
