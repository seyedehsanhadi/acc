#!/system/bin/sh
# Replay live config edits through the production cooldown loop, not just its predicates.
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR:-/data/local/tmp}/cd-config.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
TMPDIR=$W; dataDir=$W; config=$W/config.txt
P=0; F=0
ok(){ P=$((P+1)); echo "PASS $*"; }
no(){ F=$((F+1)); echo "FAIL $*"; }
lift(){ awk -v f="  $1() {" '$0==f {p=1} p {print} p && $0=="  }" {exit}' "$D/accd.sh"; }
. "$D/cfg-guard.sh"
for fn in _srcsafe _srcgood _srccfg _temp_shutdown_check _thermal_hold_active _ge_pause_cap _ge_cooldown_cap _cd_due _cd_check _cd_wait _cdthr_rank _cdthr_release _cdthr_cycle; do eval "$(lift "$fn")"; done
cycle=$(sed -n '/^        while \[ -n "${cooldownRatio\[0\]-}" \]; do$/,/^        _cdthr_release$/p' "$D/accd.sh")
[ -n "$cycle" ] || exit 2
temp_now(){ echo "$temp"; }; batt_cap(){ echo "$level"; }; volt_now(){ echo 4100; }
temperature_now(){ echo "$temp"; }
_lt_pause_cap(){ ! _ge_pause_cap; }
present(){ [ "$now" -lt 180 ]; }; online(){ present; }
_cdthr_live(){ [ "$mode" = vendor ]; }; _cdthr_gone(){ return 1; }
_fs_watch(){ :; }; _fs_unsafe(){ return 1; }; flight_rec(){ :; }
_wlog(){ echo "$*" >> "$W/events"; }
_resume_check(){ :; }; shutdown(){ :; }; dsys_batt(){ :; }
_temp_hold(){ _thermal_hold_active; }; fast_session(){ return 1; }
is_charging(){ _srccfg; return 0; }
disable_charging(){ cuts=$((cuts+1)); cutSwitch="${chargingSwitch[*]}"; chDisabledByAcc=true; }
enable_charging(){ enables=$((enables+1)); chDisabledByAcc=false; }
set_ch_curr(){ :; }; set_temp_level(){ :; }
date(){ echo "$now"; }; _cd_clock(){ _cdNow=$now; }
write_config(){
 cat > "$config.new" <<EOF
capacity=(5 40 55 $pause false)
temperature=(35 $maxt 34 55)
cooldownRatio=($ratio)
chargingSwitch=($switch)
maxChargingCurrent=($mcc)
EOF
 mv "$config.new" "$config"
}
sleep(){
 now=$((now+$1))
 if [ "$changed" = false ] && [ "$now" -ge 6 ]; then
  changed=true
  case "$event" in
   limit) pause=61; switch='new-switch 1 0 --';;
   voltage) pause=4050;;
   thermal) maxt=30;;
   disable) ratio=;;
   current) mcc=1500;;
   switch) switch='new-switch 1 0 --';;
   malformed) echo 'capacity=(' > "$config"; return 0;;
  esac
  write_config
 fi
 [ "$now" -lt 180 ] || temp=550
}
reset(){
 now=0; temp=310; level=61; pause=75; maxt=38; ratio='50 10'; switch='old-switch 1 0 --'; mcc=
 changed=false; cuts=0; enables=0; cutSwitch=; _cdReload=false; _cfgStamp=; _cfggood=
 cooldown=true; cooldownCurrent=; loopDelay=(3 3); mtReached=false; chDisabledByAcc=false
 _cdthrN=$W/node; _cdthrSet=3; _cdthrT=310; _cdthrOwned=false; _cdthrRestore=0
 [ "$mode" = vendor ] || { _cdthrN=; _cdthrSet=0; }
 _cdFreeze=false; _cdFreezeSw="$switch"; _presentF=fixture
 rm -f "$W/.config-good" "$W/.cdthr-bad"
 echo 3 > "$W/node"
 write_config; _srccfg
}
for mode in vendor binary current; do
 for event in limit voltage thermal disable current switch; do
  reset
  [ "$mode" != current ] || cooldownCurrent=500
  eval "$cycle"
  if [ "$now" -le 9 ]; then ok "$mode notices $event edit within one poll ($now s)"; else no "$mode ignores $event edit ($now s)"; fi
  case $event in
   limit) expected='new-switch 1 0 --'; [ "$mode" != binary ] || expected='old-switch 1 0 --'
          [ "$cutSwitch" = "$expected" ] && [ "${capacity[3]}" = 61 ] && ok "$mode enforces the new limit with the active switch" || no "$mode used stale limit or forgot held switch";;
   thermal|voltage) $chDisabledByAcc && ok "$mode preserves $event pause" || no "$mode resumed across $event edit";;
  esac
 done
done
mode=binary; event=switch; reset; eval "$cycle"
[ "${chargingSwitch[*]}" = 'old-switch 1 0 --' ] && ok 'held switch remains available for release after a config edit' || no 'held switch was forgotten'
switch='third-switch 1 0 --'; write_config; _srccfg
[ "${chargingSwitch[*]}" = 'old-switch 1 0 --' ] && ok 'multiple edits retain the one active hold' || no 'second edit replaced active hold'
[ "$(sed -n '/^chargingSwitch=/p' "$config")" = 'chargingSwitch=(third-switch 1 0 --)' ] && ok 'deferring selection preserves desired switch on disk' || no 'desired switch overwritten'
chDisabledByAcc=false; _srccfg
[ "${chargingSwitch[*]}" = 'third-switch 1 0 --' ] && ok 'confirmed release adopts latest requested switch' || no 'released hold blocks requested switch'
mode=vendor; reset; chDisabledByAcc=true; nativeLimit=true; switch='new-switch 1 0 --'; write_config; _srccfg
[ "${chargingSwitch[*]}" = 'new-switch 1 0 --' ] && ok 'native controller retains its own switch handover path' || no 'binary deferral interferes with native handover'
nativeLimit=false
# Identical rewrites must not end the cycle; content, not filesystem timestamp, is the policy.
mode=vendor; event=same; reset; _cdthr_cycle
[ "$now" = 60 ] && ok 'identical rewrite keeps vendor cycle timing' || no "identical rewrite ended at $now"
# An incomplete external write must preserve the last complete policy and stay alive.
mode=vendor; event=malformed; reset; _cdthr_cycle
[ "${capacity[3]}" = 75 ] && [ "$now" -le 9 ] && ok 'malformed edit exits to policy loop with the last valid limit' || no 'malformed edit dropped policy or stayed in cooldown'
echo "t-cooldown-config: $P passed, $F failed"
[ "$F" = 0 ]
