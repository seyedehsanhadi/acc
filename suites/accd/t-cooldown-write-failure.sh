#!/system/bin/sh
# An unusable vendor backend must not keep winning handoffs over the timed fallback.
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR:-/data/local/tmp}/cd-write.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0; F=0
ok(){ P=$((P+1)); command echo "PASS $*"; }
no(){ F=$((F+1)); command echo "FAIL $*"; }
lift(){ awk -v f="  $1() {" '$0==f {p=1} p {print} p && $0=="  }" {exit}' "$D/accd.sh"; }
for fn in _cd_wait _cdthr_rank _cdthr_release _cdthr_gone _cdthr_cycle; do eval "$(lift "$fn")"; done
_cd_clock(){ _cdNow=$now; }; date(){ command echo "$now"; }
_cd_check(){ :; }; present(){ :; }; _lt_pause_cap(){ :; }; _cdthr_live(){ :; }
_fs_unsafe(){ return 1; }; _fs_watch(){ :; }; flight_rec(){ :; }; _cdthr_why(){ :; }
temp_now(){ command echo 390; }
_wlog(){ printf '%s\n' "$*" >> "$W/events"; }
sleep(){ now=$((now+$1)); case "$mode" in initial|tighten) ;; *) command echo 5 > "$W/node";; esac; }
reset(){
 now=100; TMPDIR=$W; dataDir=$W; temperature=(38 42 37 55); cooldownRatio=(60 30); loopDelay=(3 3)
 _cdthrN=$W/node; _cdthrSet=0; _cdthrOwned=false; _cdthrRestore=0; _cdthrT=; _cdthrEaseT=
 rm -f "$W/.cdthr-bad"; : > "$W/events"; command echo 0 > "$W/node"
}
for mode in initial tighten corrective ignored; do
 reset
 if [ "$mode" != initial ]; then
  _cdthrSet=1; _cdthrOwned=true; _cdthrT=400; command echo 1 > "$W/node"
 fi
 if [ "$mode" = tighten ]; then _cdthrSet=3; _cdthrT=390; command echo 3 > "$W/node"; fi
 # Preserve the hardware's old value on rejection; ordinary files would otherwise truncate.
 echo(){
  case "$mode:$1" in
   initial:3) command echo 0; return 1;;
   tighten:1) command echo 3; return 1;;
   corrective:1) command echo 5; return 1;;
   ignored:1) command echo 5; return 0;;
   *) command echo "$@";;
  esac
 }
 _cdthr_cycle; result=$?
 unset -f echo
 [ "$result" = 1 ] && [ -f "$W/.cdthr-bad" ] && ok "$mode: unconfirmed vendor write selects fallback" || no "$mode: vendor backend remains eligible"
 if [ "$mode" = tighten ]; then
  [ "$(cat "$W/node")" = 3 ] && ok 'failed tightening preserves the existing restriction' || no 'failed tightening released a warm pack to full current'
 fi
 start=$now; _cd_wait 30
 [ "$now" -ge $((start+30)) ] && ok "$mode: fallback waits rather than immediately handing back" || no "$mode: fallback spins without elapsed time"
 if [ "$mode" = corrective ] || [ "$mode" = ignored ]; then
  [ "$(cat "$W/node")" = 5 ] && ok "$mode: failed correction preserves the phone's value" || no "$mode: cleanup erased the phone's value"
 fi
done
echo "t-cooldown-write-failure: $P passed, $F failed"
[ "$F" = 0 ]
