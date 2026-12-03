#!/system/bin/sh
# duchamp (2311DRK48G, mt6897): AMPS handed back at 92% with constant_charge_current holding
# 0 mA and the status node reading Charging; eight loops later ACC said charging did not stop.
ID=t-statusheal-handover
P=0; F=0
execDir=${execDir:-/data/adb/vr25/acc}
W=${W:-${TMPDIR:-/data/local/tmp}/t-statusheal-handover.$$}
rm -rf "$W"; mkdir -p "$W" || exit 2
trap 'rm -rf "$W"' EXIT
BLK=$(tr -d '\r' < "$execDir/accd.sh" | awk '
  index($0, "if online && _ge_pause_cap && [ \"$(read_status)\" = Charging ]; then") { f=1 }
  f { print }
  f && index($0, "rm $TMPDIR/.statusheal $TMPDIR/.statusheal-gaveup") { g=1; next }
  g && f { exit }' | sed 's/^\( *\)continue$/\1return 0/')
[ "$(printf '%s\n' "$BLK" | wc -l)" -gt 10 ] || { echo "$ID: block not found"; exit 1; }
eval "blk(){
$BLK
return 1; }"

TMPDIR=$W; capacity=(5 101 79 80 false); loopDelay=(10 10)
online(){ true; }; read_status(){ echo "$KST"; }
_ge_pause_cap(){ [ "$(batt_cap)" -ge "${capacity[3]}" ]; }
disable_charging(){ :; }; force_off(){ :; }; _nap(){ :; }
batt_cap(){ cat $W/cap; }
warn_once_per(){ echo "$3" >> $W/warn; }

sim(){
  local start=$1 rise_every=$2 i=1 first=; KST=${3:-Charging}
  rm -f $W/.statusheal* $W/warn; echo $start > $W/cap
  while [ $i -le 30 ]; do
    blk >/dev/null 2>&1
    [ -z "$first" ] && [ -s $W/warn ] && first=$i
    [ "$rise_every" = 0 ] || [ $(( i % rise_every )) -ne 0 ] || echo $(( $(cat $W/cap) + 1 )) > $W/cap
    i=$((i+1))
  done
  echo "warned=$( [ -s $W/warn ] && echo yes || echo no ) first=${first:--}"
}
expect(){ case "$3" in $2) P=$((P+1)); echo "  PASS  $1";; *) F=$((F+1)); echo "  FAIL  $1 :: want [$2] got [$3]";; esac; }
expect "handed back at 92%, switch holds: no warning"        "warned=no first=-" "$(sim 92 0)"
expect "81%, switch holds: no warning"                       "warned=no first=-" "$(sim 81 0)"
expect "real leak from 80%: warned on loop 8"                "warned=yes first=8" "$(sim 80 3)"
expect "real leak from 92%: warned on loop 8"                "warned=yes first=8" "$(sim 92 3)"
expect "below the limit: no warning"                         "warned=no first=-" "$(sim 79 0)"
expect "kernel says Discharging: no warning"                 "warned=no first=-" "$(sim 92 0 Discharging)"
rm -f $W/.statusheal*; echo 92 > $W/cap; KST=Charging; blk >/dev/null 2>&1; KST=Discharging; blk >/dev/null 2>&1
[ ! -f $W/.statusheal-cap0 ] && P=$((P+1)) && echo "  PASS  start level cleared with the counter" || { F=$((F+1)); echo "  FAIL  start level left behind"; }
echo "$ID: $P passed, $F failed"
[ "$F" = 0 ]
