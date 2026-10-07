#!/system/bin/sh
ID=t-write-war
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }

ARM=${ARM:-${execDir:-/data/adb/vr25/acc}}
W=${W:-/data/local/tmp/t-write-war}
SH=${SH:-/system/bin/sh}
[ -f "$ARM/misc-functions.sh" ] || { no "no misc-functions.sh in $ARM"; fin; }

passes(){
  rm -rf $W; mkdir -p $W/t $W/d $W/ps/battery $W/ps/qcom-battery
  echo "$2" > $W/ps/$1
  : > $W/t/.mcc-custom; : > $W/t/.volt-custom; : > $W/writes
  {
    echo "TMPDIR=$W/t; dataDir=$W/d; PS=$W/ps; W=$W"
    echo 'applyOnPlug=(); chargingSwitch=()'
    case $1 in
      *voltage*) echo "maxChargingVoltage=(4000 $1::4000000::4200000); maxChargingCurrent=()";;
      *) echo "maxChargingCurrent=(925 $1::925000::3800000); maxChargingVoltage=()";;
    esac
    echo 'write(){ _v=$(eval echo $1); [ "$(cat "$2")" = "$_v" ] && return 0; echo "$_v" > "$2"; echo "$2" >> $W/writes; }'
    echo '_wlog(){ :; }; warn_once_per(){ :; }; isAccd=true'
    echo 'read_status(){ echo "${ST:-Charging}"; }; current_now(){ cat $W/curr 2>/dev/null || echo 0; }'
    sed -n '/^_se_int() {/,/^}/p;/^_se_ma() {/,/^}/p' "$ARM/state-export.sh"
    sed -n '/^apply_on_plug() {/,/^}/p' "$ARM/misc-functions.sh"
    echo "i=0; while [ \$i -lt ${4:-12} ]; do apply_on_plug value >/dev/null 2>&1; [ -z \"$3\" ] || echo $3 > $W/ps/$1; i=\$((i+1)); done"
  } > $W/run.sh
  $SH $W/run.sh 2>$W/stderr
  wc -l < $W/writes | tr -d ' '
}

n=$(passes battery/constant_charge_voltage 4200000 4200000)
[ "$n" -le 6 ] && ok "a voltage the phone resets after every write stops being rewritten ($n writes in 12 passes)" || no "voltage write war: $n writes in 12 passes"
n=$(passes battery/constant_charge_current 3800000 3800000)
[ "$n" -le 6 ] && ok "a current the phone resets after every write stops being rewritten ($n writes in 12 passes)" || no "current write war: $n writes in 12 passes"
n=$(passes battery/constant_charge_current 3800000 "")
[ "$n" = 1 ] && ok "a node that keeps ACC's value is written once" || no "held node written $n times"
n=$(passes battery/constant_charge_current 3800000 3800000 40)
[ "$n" -ge 7 ] && [ "$n" -le 10 ] && ok "a node that keeps refusing is still retried now and then ($n writes in 40 passes)" || no "retry cadence: $n writes in 40 passes"
rq(){
  rm -rf $W; mkdir -p $W/t $W/d $W/ps/usb $W/ps/qcom-battery $W/ps/tcpm-source-psy-usbpd0
  echo 925000 > $W/ps/qcom-battery/restrict_cur; echo 1 > $W/ps/qcom-battery/restrict_chg; echo 3000000 > $W/ps/usb/current_max
  echo 2000000 > $W/ps/usb/input_current_max; echo 3000000 > $W/ps/tcpm-source-psy-usbpd0/current_max
  echo "$1" > $W/curr; : > $W/t/.mcc-custom; : > $W/writes
  {
    echo "TMPDIR=$W/t; dataDir=$W/d; PS=$W/ps; W=$W"
    echo 'applyOnPlug=(); chargingSwitch=(); maxChargingVoltage=()'
    echo "maxChargingCurrent=(925 $W/ps/qcom-battery/restrict_cur::925000::1000000 usb/current_max::925000::2000000 usb/input_current_max::925000::650000 tcpm-source-psy-usbpd0/current_max::925000::2000000)"
    echo 'write(){ _v=$(eval echo $1); [ "$(cat "$2")" = "$_v" ] && return 0; echo "$_v" > "$2"; echo "$2" >> $W/writes; }'
    echo '_wlog(){ :; }; warn_once_per(){ :; }; isAccd=true'
    echo 'read_status(){ echo Charging; }; current_now(){ cat $W/curr; }; _vbus_mv(){ echo 8800; }'
    sed -n '/^_se_int() {/,/^}/p;/^_se_ma() {/,/^}/p' "$ARM/state-export.sh"
    sed -n '/^apply_on_plug() {/,/^}/p' "$ARM/misc-functions.sh"
    echo 'i=0; while [ $i -lt 4 ]; do apply_on_plug value >/dev/null 2>&1; i=$((i+1)); done'
  } > $W/run.sh
  $SH $W/run.sh 2>$W/stderr
  echo "usb=$(cat $W/ps/usb/current_max) pd=$(cat $W/ps/tcpm-source-psy-usbpd0/current_max) icl=$(cat $W/ps/usb/input_current_max) nobind=$([ -f $W/d/.restrict-nobind ] && echo yes || echo no)"
}
r=$(rq 3300000)
[ "$r" = "usb=3000000 pd=3000000 icl=450000 nobind=yes" ] && ok "bramble: restrict does not bind - the input limit carries the cap at the bus voltage (925 mA battery = 450 mA in at 8.8 V), the PD negotiation nodes are not touched" || no "fallback cap wrong: $r"
r=$(rq 900000)
[ "$r" = "usb=3000000 pd=3000000 icl=2000000 nobind=no" ] && ok "Mi A3: restrict_cur holds the battery at the cap - input nodes left alone" || no "binding restrict second-guessed: $r"

fin
