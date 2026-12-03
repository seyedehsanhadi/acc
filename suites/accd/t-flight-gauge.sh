#!/system/bin/sh
# Run the actual recorder; independent gauge sources must survive without changing old fields.
set -eu
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR:-/tmp}/flight-gauge.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
dataDir=$W/d; TMPDIR=$W/t; mkdir -p "$dataDir/logs" "$TMPDIR" "$W/battery"
echo fixture > "$TMPDIR/.batt-interface.sh"
battCapacity=$W/battery/capacity; currFile=$W/current; temp=$W/temp
echo 67 > "$battCapacity"; echo 5000 > "$currFile"; echo 250 > "$temp"
echo 999999 > "$W/battery/charge_counter"
printf 'POWER_SUPPLY_CHARGE_COUNTER=2300000\nPOWER_SUPPLY_VOLTAGE_NOW=4442000\n' > "$W/battery/uevent"
batt_cap(){ echo 67; }; read_status(){ echo 'Not charging'; }; online(){ return 0; }; present(){ return 0; }
capacity=(5 101 63 67 false); temperature=(38 42 37 55); chDisabledByAcc=false
eval "$(sed -n '/^  flight_rec(){/,/^  }/p' "$D/accd.sh")"
flight_rec native
line=$(tail -1 "$dataDir/logs/flight.log")
[ "$(printf '%s\n' "$line" | awk -F, '{print NF, $2, $8, $13, $17, $18, $19}')" = '19 67 native 67 2300000 4442000 999999' ] || { echo "FAIL raw gauge fields: $line"; exit 1; }
rm "$W/battery/uevent" "$W/battery/charge_counter"
flight_rec native
line=$(tail -1 "$dataDir/logs/flight.log")
[ "$(printf '%s\n' "$line" | awk -F, '{print NF; print $17 $18 $19}')" = '19' ] || { echo "FAIL missing gauge fields: $line"; exit 1; }
echo 't-flight-gauge: 2 passed, 0 failed'
