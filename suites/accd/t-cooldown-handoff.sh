#!/system/bin/sh
# Test50 lost the charge interval when vendor throttling returned and disappeared again.
# Execute the production caller and wait; only hardware, policy inputs and time are fixtures.
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR:-/data/local/tmp}/cd-handoff.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0; F=0
ok(){ P=$((P+1)); echo "PASS $*"; }
no(){ F=$((F+1)); echo "FAIL $*"; }
lift(){ awk -v f="  $1() {" '$0==f {p=1} p {print} p && $0=="  }" {exit}' "$D/accd.sh"; }
eval "$(lift _cd_wait)"
cycle=$(sed -n '/^        while \[ -n "${cooldownRatio\[0\]-}" \]; do$/,/^        _cdthr_release$/p' "$D/accd.sh")
[ -n "$cycle" ] || exit 2
_cd_clock(){
 case "$mode" in
  missing) return 1;;
  lost) [ "$now" -lt 55 ] || return 1;;
  frozen) _cdNow=0; return 0;;
  backward) if [ "$now" -ge 55 ]; then _cdNow=$((now-1000)); return 0; fi;;
 esac
 _cdNow=$now
}
date(){ echo "$now"; }
sleep(){ now=$((now+$1)); }
present(){ [ "$mode" != unplug ] || [ "$now" -lt 60 ]; }
temp_now(){ echo 390; }
_cd_due(){ :; }; _lt_pause_cap(){ :; }; is_charging(){ :; }; online(){ :; }
_temp_hold(){ return 1; }; fast_session(){ return 1; }
_fs_watch(){ :; }; flight_rec(){ :; }; dsys_batt(){ :; }; _wlog(){ :; }
_cd_refresh(){ :; }; _cdthr_release(){ :; }
_cdthr_live(){
 if [ "$mode" = bounce ]; then
  { [ "$now" -ge 36 ] && [ "$now" -lt 40 ]; } || { [ "$now" -ge 60 ] && [ "$now" -lt 65 ]; }
 else [ "$mode" != ordinary ] && [ "$now" -ge 36 ] && [ "$vendorDone" = false ]; fi
}
_cdthr_cycle(){
 if _cdthr_live; then
  now=$((now+vendorSpan)); vendorDone=true
 fi
 return 1
}
_cd_check(){
 checks=$((checks+1))
 cuts=0; while IFS= read -r cutTime; do cuts=$((cuts+1)); done < "$W/cuts"
 [ "$checks" -lt 150 ] || return 1
 [ "$cuts" -lt 2 ] || return 1
 case "$mode" in
  safety|config) [ "$now" -lt 60 ] || { interrupted=true; return 1; };;
 esac
 return 0
}
disable_charging(){
 echo "$now" >> "$W/cuts"
 cuts=$((cuts+1)); chDisabledByAcc=true
 if [ "$cuts" = 2 ]; then secondCut=$now; fi
}
enable_charging(){ enabledAt=$now; chDisabledByAcc=false; }
set_ch_curr(){
 if [ "$1" = 500 ]; then disable_charging; else enable_charging; fi
}
reset(){
 now=0; checks=0; cuts=0; secondCut=; enabledAt=; vendorDone=false; vendorSpan=19; interrupted=false
 TMPDIR=$W; dataDir=$W; cooldownRatio=(60 30); temperature=(38 42 37 55); capacity=(10 101 85 90 false)
 loopDelay=(3 3); cooldownCurrent=; maxChargingCurrent=(); chargingSwitch=(); _presentF=fixture
 _cdFreeze=false; _cdFreezeSw=; _cdReload=false; _cdChargeUntil=; _cdthrN=$W/node; chDisabledByAcc=false
 : > "$W/cuts"
}
for backend in switch current; do
 for mode in handoff bounce ordinary missing lost frozen backward long safety config unplug; do
  reset
  [ "$backend" != current ] || cooldownCurrent=500
  [ "$mode" != long ] || vendorSpan=70
  [ "$mode" != bounce ] || vendorSpan=6
  eval "$cycle"
  cuts=$(wc -l < "$W/cuts"); secondCut=$(sed -n '2p' "$W/cuts")
  case "$mode" in
   safety|config|unplug)
    [ "$cuts" = 1 ] && [ "$now" -le 62 ] && ok "$backend: $mode interrupts handoff wait" || no "$backend: $mode cuts=$cuts elapsed=$now";;
   *)
    bound=111; case "$mode" in lost|frozen|backward) bound=151;; esac
    if [ -n "$secondCut" ] && [ "$secondCut" -ge 90 ] && [ "$secondCut" -le "$bound" ]; then
     ok "$backend: $mode preserves 60 seconds before next cooldown (cut=$secondCut)"
    else no "$backend: $mode shortened or stalled charge interval (cut=${secondCut:-none})"; fi;;
  esac
 done
done
echo "t-cooldown-handoff: $P passed, $F failed"
[ "$F" = 0 ]
