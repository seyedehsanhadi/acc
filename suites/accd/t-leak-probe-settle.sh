#!/system/bin/sh
# duchamp (2311DRK48G, mt6897): the daemon came back at 92% after an AMPS scan and an acc -f run,
# wrote battery/input_suspend and usb/input_suspend, read status once, saw the old charging
# current and charge-counter window, and marked both working cuts bad.
ID=t-leak-probe-settle
P=0; F=0
execDir=${execDir:-/data/adb/vr25/acc}
W=${W:-${TMPDIR:-/data/local/tmp}/t-leak-probe-settle.$$}
rm -rf "$W"; mkdir -p "$W" || exit 2
trap 'rm -rf "$W"' EXIT
xf() {
  tr -d '\r' < "$2" | awk -v fn="$1" '
    !f { if ($0 ~ "^[ \t]*" fn "\\(\\)[ \t]*\\{") { f=1; ind=""; s=$0
           while (substr(s,1,1)==" " || substr(s,1,1)=="\t") { ind=ind substr(s,1,1); s=substr(s,2) }
           closer=ind "}"; print } next }
    { print; if ($0==closer) exit }'
}
for fn in not_charging status idle_discharging; do eval "$(xf $fn "$execDir/batt-interface.sh")"; done
eval "$(xf leak_backstop "$execDir/accd.sh")"
command -v leak_backstop >/dev/null 2>&1 || { echo "$ID: could not extract leak_backstop"; exit 1; }

vt(){ cat $W/vt; }
date(){ vt; }
sleep(){ echo $(( $(vt) + ${1%.*} )) > $W/vt; }
cut_on(){ [ "$(cat $W/battery/input_suspend)" = 1 ] || [ "$(cat $W/usb/input_suspend)" = 1 ]; }
track(){
  if cut_on && [ "$WORKS" = 1 ]; then
    [ -f $W/tw ] || { echo $(vt) > $W/tw; if [ "$PRE" = held ]; then echo $C0 > $W/cw; else echo $(( C0 + 1167 * ($(vt) - T0) )) > $W/cw; fi; }
  else
    [ ! -f $W/tw ] || { rm -f $W/tw; T0=$(vt); C0=$(cat $W/cw); }
  fi
}
cc_now(){ track; if [ -f $W/tw ]; then echo $(( $(cat $W/cw) - 107 * ($(vt) - $(cat $W/tw)) )); elif [ "$PRE" = held ]; then echo $C0; else echo $(( C0 + 1167 * ($(vt) - T0) )); fi; }
current_now(){
  track
  if [ "$LIAR" = 1 ] && cut_on; then echo 385000
  elif [ -f $W/tw ] && [ $(( $(vt) - $(cat $W/tw) )) -ge "$LAG" ]; then echo 385000
  elif [ "$PRE" = held ]; then echo 0
  else echo -4200000; fi
}
read_status(){ track; if [ -f $W/tw ]; then echo "$KST"; else echo Charging; fi; }
current_factor(){ echo 1000000; }
present(){ true; }; online(){ true; }; batt_cap(){ echo 92; }
_thermal_hold_active(){ false; }; in_charger_mode(){ false; }; sw_blacklisted(){ return 1; }
warn_once_per(){ echo "$3" >> $W/warn; }
eq(){ _eqv=$1; eval "case \"\$_eqv\" in $2) return 0;; esac"; return 1; }

TMPDIR=$W/tmp; dataDir=$W; ampFactor=1000000; currFile=$W/battery/current_now
battStatusWorkaround=true; battStatusOverride=; _DPOL=+; curThen=$W/curthen; echo null > $curThen
chargingSwitch=(/sys/class/power_supply/battery/constant_charge_current 4300000 0 --)
capacity=(5 101 79 80 false); temperature=(45 50 40 55)

run(){
  local anchor=$1; LAG=$2; KST=$3; WORKS=$4; PRE=$5; LIAR=${6:-0}
  rm -rf $W/battery $W/usb $W/tmp $W/warn $W/tw $W/cw; mkdir -p $W/battery $W/usb $W/tmp
  echo 0 > $W/battery/input_suspend; echo 0 > $W/usb/input_suspend
  echo 'usb/input_suspend 0 1' > $W/tmp/ch-switches
  echo 1000 > $W/vt; T0=1000; C0=3800000; chDisabledByAcc=false; _acc_nopromo=
  [ "$PRE" = held ] && chDisabledByAcc=true
  _lbBase=91; [ "$PRE" = held ] || touch $W/tmp/.pausefail
  [ "$anchor" = 0 ] || { status >/dev/null 2>&1; sleep "$anchor"; }
  cd $W
  local t0=$(vt) rc
  leak_backstop >/dev/null 2>&1; rc=$?
  echo "rc=$rc held=$(cut -d' ' -f1 $W/tmp/.leakcut 2>/dev/null || echo -) bad=$(ls $W/tmp/.leakbad.* 2>/dev/null | wc -l | tr -d ' ') warn=$(cat $W/warn 2>/dev/null | grep -c 'did not stop') secs=$(( $(vt) - t0 ))"
}
expect(){ case "$3" in $2) P=$((P+1)); echo "  PASS  $1";; *) F=$((F+1)); echo "  FAIL  $1 :: want [$2] got [$3]";; esac; }
HELD='rc=0 held=battery/input_suspend bad=0 warn=0'
expect "duchamp: 3s sensor lag, counter window from before the cut: held" "$HELD *" "$(run 5 3 Discharging 1 charging)"
expect "instant sensor, counter window from before the cut: held"         "$HELD *" "$(run 5 0 Discharging 1 charging)"
expect "sensor lag alone: held"                                           "$HELD *" "$(run 0 3 Discharging 1 charging)"
expect "cut confirmed at once: no added wait"                             "$HELD secs=0" "$(run 0 0 Discharging 1 charging)"
expect "already holding 0 mA before the cut: no added wait"               "$HELD secs=0" "$(run 5 0 Discharging 1 held)"
expect "cut that never stops charging: both rejected, at most 20s"        "rc=1 held=- bad=2 warn=2 secs=20" "$(run 5 0 Discharging 0 charging)"
expect "current sign lies, kernel says Charging, cut ineffective: rejected" "rc=1 held=- bad=2 *" "$(run 5 0 Charging 0 charging 1)"
echo "$ID: $P passed, $F failed"
[ "$F" = 0 ]
