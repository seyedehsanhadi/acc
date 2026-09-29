#!/system/bin/sh
# RMX3370 rc25 field trace, config temperature=(38 41 37 55), switch mmi_charging_enable 1 0 --:
# cut at 41.7C, then at 37.0C ACC wrote the switch back on, 3.5A lifted the pack to 37.8C before the
# next pass, and ACC cut again. Ten 20-second bursts in twenty minutes, cutByAcc=true throughout.
# enable_charging leaves chDisabledByAcc set when current has not shown up yet at its own check, and
# the charging branch clears mtReached only once that flag is false, so the latch outlived its release.
execDir=${execDir:-/data/adb/vr25/acc}
AD=$execDir/accd.sh
W=${TMPDIR_T:-/data/local/tmp}/thermal-relatch-$$
mkdir -p "$W" && cd "$W" || exit 2
TMPDIR=$W; dataDir=$W
trap 'cd /; rm -rf "$W"' EXIT
for fn in _le_resume_cap _lt_pause_cap _ge_pause_cap _temp_hold mt_reached _thermal_hold_active; do
  body=$(sed -n "/^  $fn() {/,/^  }/p" "$AD")
  [ -n "$body" ] || { echo "FAIL missing $fn"; exit 2; }
  eval "$body"
done
route=$(sed -n '/^      if is_charging.*; then/p' "$AD")
head=$(sed -n '/^        xIdle=false$/,/^        # disable charging after a reboot/p' "$AD" | sed '$d')
pause=$(sed -n '/^        if .* || _ge_pause_cap; then/p' "$AD")
resume=$(sed -n '/^        elif _le_resume_cap && /,/^        # auto-shutdown/p' "$AD" | sed '$d')
for block in "$route" "$head" "$pause" "$resume"; do
  [ -n "$block" ] || { echo 'FAIL missing source block'; exit 2; }
done
temperature_now(){ echo "$temp"; }
temp_now(){ echo "$temp"; }
batt_cap(){ echo "$level"; }
volt_now(){ echo 3800; }
is_charging(){ $flow; }
not_charging(){ ! $flow; }
present(){ :; }
online(){ :; }
sleep(){ :; }
cc_now(){ echo 0; }
rekick_charger(){ :; }
warn_once_per(){ :; }
_wlog(){ :; }
disable_charging(){ cuts=$((cuts+1)); chDisabledByAcc=true; }
enable_charging(){ released=$((released+1)); not_charging || chDisabledByAcc=false; }
xIdle=false; maxChargingCurrent=(); loopDelay=(0 0)
capacity=(5 101 81 86 false); temperature=(38 41 37 55)
chargingSwitch=(/sys/devices/virtual/oplus_chg/battery/mmi_charging_enable 1 0 --)
P=0; F=0
ok(){ P=$((P+1)); echo "PASS $*"; }
no(){ F=$((F+1)); echo "FAIL $*"; }
tick(){
  cuts=0; released=0
  eval "$route
    $head
    $pause
      disable_charging || :
    fi
  else
    if false; then :;
    $resume
  fi"
}

level=35; mtReached=false; chDisabledByAcc=false; flow=true; temp=417
tick
[ "$cuts/$mtReached" = 1/true ] && ok 'max_temp cut latches' || no 'max_temp cut did not latch'
flow=false; temp=374; tick
[ "$cuts/$released" = 0/0 ] && ok 'hold kept inside the cooling band' || no 'hold broken above resume_temp'
temp=370; tick
[ "$released" = 1 ] && ok 'release at resume_temp' || no 'no release at resume_temp'
flow=true; temp=378; tick
[ "$cuts" = 0 ] && ok 'released charge is not re-cut below max_temp' || no 'released charge re-cut at 37.8C (field bug)'
tick; tick
[ "$chDisabledByAcc" = false ] && ok 'ownership clears once current flows' || no 'ownership stuck after release'
temp=412; tick
[ "$cuts" = 1 ] && ok 'next max_temp crossing still cuts' || no 'max_temp no longer cuts after a release'

level=84; mtReached=true; chDisabledByAcc=true; flow=false; temp=370
tick
[ "$released" = 1 ] && ok 'thermal pause above resume_capacity still releases at resume_temp' || no 'thermal pause stranded above resume_capacity'
flow=true; temp=378; tick
[ "$cuts" = 0 ] && ok 'no re-cut after an above-resume thermal release' || no 're-cut after an above-resume thermal release'

level=84; mtReached=true; chDisabledByAcc=true; flow=false; temp=375
tick
[ "$released/$mtReached" = 0/true ] && ok 'latch survives while still above resume_temp' || no 'latch dropped inside the band'

level=86; mtReached=false; chDisabledByAcc=false; flow=true; temp=300
tick
[ "$cuts" = 1 ] && ok 'capacity pause unaffected' || no 'capacity pause regressed'
echo "t-thermal-release-relatch: $P passed, $F failed"
[ "$F" = 0 ]
