#!/system/bin/sh
# Replay the real controller against a ROM-owned node and thermal boundary crossings.
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR:-/data/local/tmp}/cd-state.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0; F=0
ok(){ P=$((P+1)); echo "PASS $*"; }
no(){ F=$((F+1)); echo "FAIL $*"; }
lift(){ awk -v f="  $1() {" '$0==f {p=1} p {print} p && $0=="  }" {exit}' "$D/accd.sh"; }
FNS="$(lift _cdthr_rank)
$(lift _cdthr_room)
$(lift _hr_mark)
$(lift _cdthr_release)
$(lift _cdthr_cycle)
$(lift _cd_due)"
eval "$FNS"
TMPDIR=$W; dataDir=$W
present(){ return 0; }; _lt_pause_cap(){ return 0; }; _cd_check(){ return 0; }
_cdthr_live(){ return 0; }; _cdthr_gone(){ return 1; }; _fs_unsafe(){ return 1; }
_fs_watch(){ :; }; flight_rec(){ :; }; _wlog(){ echo "$*" >> "$W/events"; }
temp_now(){ echo "$temp"; }; date(){ echo "$now"; }; sleep(){ now=$((now+$1)); }
_cd_clock(){ _cdNow=$now; }; _ge_cooldown_cap(){ return 1; }
reset(){
 now=1000; temp=385; temperature=(38 42 37 55); cooldownRatio=(3 0); loopDelay=(3 3)
 _cdthrN=$W/node; _cdthrSet=0; _cdthrT=; _cdthrOwned=false; _cdthrRestore=0; _cdthrEaseT=
 echo 3 > "$W/node"
}
reset; _cdthr_cycle
[ "$_cdthrSet" = 3 ] && [ "$_cdthrOwned" = false ] && ok 'existing ROM level is observed without claiming the write' || no "ROM state was forgotten or claimed: set=$_cdthrSet owned=$_cdthrOwned"
temp=390; _cdthr_cycle
[ "$(cat "$W/node")" = 1 ] && ok 'heating after a ROM-owned level tightens the throttle' || no 'ROM-owned level prevented escalation'
_cdthr_release now
[ "$(cat "$W/node")" = 3 ] && ok 'cleanup restores the ROM restriction after escalation' || no 'cleanup lost the ROM baseline'
reset; echo 1 > "$W/node"; _cdthr_cycle; _cdthr_release now
[ "$(cat "$W/node")" = 1 ] && ok 'stronger ROM restriction survives observation and cleanup' || no 'stronger ROM restriction was weakened'
reset; _cdthr_cycle; temp=379; _cdthr_cycle
[ "$(cat "$W/node")" = 3 ] && ok 'cooling below the trigger does not tighten the throttle' || no 'cooling below trigger escalated'
_cdthr_cycle
[ "$(cat "$W/node")" = 3 ] && ok 'a plateau below cooldown does not escalate' || no 'below-trigger plateau escalated'
# The actual caller must retain an existing throttle until resume, not just pass helper tests.
cycle=$(sed -n '/^        while \[ -n "${cooldownRatio\[0\]-}" \]; do$/,/^        _cdthr_release$/p' "$D/accd.sh")
[ -n "$cycle" ] || { no 'could not extract production caller'; exit 1; }
for spec in '379:1:1' '370:1:0' '379:0:0'; do
 result=$(
  reset; oldIFS=$IFS; IFS=:; set -- $spec; IFS=$oldIFS; temp=$1; _cdthrSet=$2; _cdthrT=385; calls=0
  _cdthr_cycle(){ calls=$((calls+1)); temp=370; return 0; }
  _cdthr_release(){ :; }
  eval "$cycle"
  echo "$calls"
 )
 expected=${spec##*:}
 [ "$result" = "$expected" ] && ok "production thermal gate $spec" || no "production thermal gate $spec calls=$result expected=$expected"
done
reset; temp=375; _cdthrSet=3; _cdthrT=385; : > "$W/.cdthr-bad"
if _cd_due; then no 'unavailable vendor throttle extended the cooldown trigger'; else ok 'failed throttle does not extend the binary trigger'; fi
rm "$W/.cdthr-bad"
result=$(
 reset; temp=379; _cdthrSet=3; _cdthrT=385; attempted=0
 _cdthr_cycle(){ temp=375; return 1; }
 fast_session(){ return 1; }
 _lt_pause_cap(){ attempted=$((attempted+1)); return 1; }
 _cdthr_release(){ :; }
 eval "$cycle"
 echo "$attempted"
)
[ "$result" = 0 ] && ok 'lost throttle cannot enter binary fallback below trigger' || no "below-trigger fallback attempted: $result"
printf 't-cooldown-state: %s passed, %s failed\n' "$P" "$F"
[ "$F" = 0 ]
