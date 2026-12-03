#!/usr/bin/env bash
set -u
execDir=${execDir:?}
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
DC=$execDir/diag-collect.sh
prog=$(sed -n '/awk -F, -v T="$_cfgT"/,/^      }'"'"'/p' "$DC" | sed '1d;$d'; echo '}')
printf '%s\n' '1791728471 x start' '1791728488 x start' '1791728490 x start' > "$W/events"
printf '%s\n' \
'1791728472,64,-2859,Charging,1,1,false,loop,8,1,DCP,332,61,38,40,1201' \
'1791728489,65,-2854,Charging,1,1,false,loop,8,1,DCP,332,61,38,40,1218' \
'1791728491,65,-2822,Charging,1,1,false,loop,8,1,DCP,332,61,38,40,1220' \
'1791728511,65,0,Idle,1,1,true,loop,5,1,DCP,328,61,38,40,1240' > "$W/flight"
run(){ awk -v T='35 38 34 40' -v C='5 40 60 67 false' -v FL="$W/flight" "$prog" FS=' ' "$W/events" FS=, "$W/flight"; }
out=$(run)
if grep -q 'limit did not hold' <<< "$out"; then echo 'FAIL restart samples counted as continuous enforcement'; exit 1; fi
# A real consecutive breach in the same run must still fail.
echo '1791728500,65,-2800,Charging,1,1,false,loop,8,1,DCP,332,61,38,40,1229' >> "$W/flight2"
head -n3 "$W/flight" > "$W/new"; cat "$W/flight2" >> "$W/new"; mv "$W/new" "$W/flight"
run | grep -q 'limit did not hold' || { echo 'FAIL continuous breach hidden'; exit 1; }
echo 'PASS restart boundary and continuous enforcement breach'
