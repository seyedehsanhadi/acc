#!/system/bin/sh
# t-mcc-never-raises - a maximum charging current may only ever LOWER a node.
#
# FIELD REPORT (munch / Poco F4, rc25): two hard power-offs while charging, boot reason
# shutdown,thermal,battery, unclean filesystem. maxChargingCurrent=4000 was written into
# main/constant_charge_current_max and battery/constant_charge_current while the phone itself held
# them at 2500000 (its own throttle), so the cap RAISED charging to a flat 3.7 A up to 87% until the
# hardware cut power. On 09-25 the same nodes read 5000000 and the same cap lowered them.
#
# Fixture only: nodes are files under $W, write() is a recorder.

ID=t-mcc-never-raises
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }

ARM=${ARM:-${execDir:-/data/adb/vr25/acc}}
W=${W:-/data/local/tmp/t-mcc-never-raises}
[ -f "$ARM/misc-functions.sh" ] || { no "no misc-functions.sh in $ARM"; fin; }

N=main/constant_charge_current_max
# $1 live value before  $2 cap (uA)  $3 ACC-owned value marker ("" = none)  $4 arg (value|default)
run(){
  rm -rf $W; mkdir -p $W/t $W/ps/main
  echo "$1" > $W/ps/$N
  : > $W/t/.mcc-custom
  [ -n "$3" ] && echo "$3" > "$W/t/.mccw-$(echo "$W/ps/$N" | sed 's|/|_|g')"
  echo "$N::v000::5000000" > $W/t/ch-curr-ctrl-files
  {
    echo "TMPDIR=$W/t"
    echo "PS=$W/ps"
    echo 'applyOnPlug=(); maxChargingVoltage=(); chargingSwitch=()'
    if [ "${4:-value}" != default ]; then echo "maxChargingCurrent=($(( $2 / 1000 )) $N::$2::5000000)"
    else echo 'maxChargingCurrent=()'; fi
    echo 'write(){ _v=$(eval echo $1); echo "$_v" > "$2"; }'
    echo '_wlog(){ :; }; warn_once_per(){ :; }'
    sed -n '/^apply_on_plug() {/,/^}/p' "$ARM/misc-functions.sh"
    echo "apply_on_plug $([ "${4:-value}" = stop ] && echo default || echo ${4:-value}) >/dev/null 2>&1"
  } > $W/run.sh
  /system/bin/sh $W/run.sh 2>$W/stderr
  cat $W/ps/$N
}
is(){ _g=$(run "$3" "$4" "$5" "${6:-value}"); [ "$_g" = "$2" ] && ok "$1 ($_g)" || no "$1: got $_g, want $2"; }

is "1 the phone holds 2.5 A itself: a 4 A cap leaves it alone"            2500000 2500000 4000000 ""
is "2 the phone allows 5 A: a 4 A cap lowers it"                           4000000 5000000 4000000 ""
is "3 ACC's own earlier 3 A cap: raising the cap to 4 A follows"           4000000 3000000 4000000 3000000
is "4 3 A the phone chose (not ACC's): a 4 A cap leaves it alone"          3000000 3000000 4000000 4000000
is "5 already exactly at the cap: unchanged"                               4000000 4000000 4000000 ""
is "6 releasing the cap still lifts the node"                              5000000 4000000 4000000 4000000 default
is "7 daemon stop: ACC's own 4 A is lifted"                                5000000 4000000 4000000 4000000 stop
is "8 daemon stop: 2.5 A the phone holds itself is not raised"             2500000 2500000 4000000 "" stop
is "9 daemon stop after an rc25 upgrade: ACC's 4 A without a marker lifts"  5000000 4000000 4000000 "" stop
is "10 daemon stop: the phone lowered ACC's 4 A to 2 A, left at 2 A"       2000000 2000000 4000000 4000000 stop

fin
