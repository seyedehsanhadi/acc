#!/system/bin/sh
# FIELD REPORT (SM-G935V, rc26-test5, 2026-09-29): the diag said "charging continued above
# pause_capacity (60%) on 151 samples". Those samples were from the day before, when the limit was
# 80%. The verdict held the whole window to the config at collection time. Each flight line now
# carries the limits in force (fields 13-15); older lines count only after the last config change.

ID=t-diag-per-line-limits
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }

D=${0%/*}/../../install
[ -f "$D/diag-collect.sh" ] || D=${execDir:-/data/adb/vr25/acc}
DC=$D/diag-collect.sh
[ -f "$DC" ] || { no "diag-collect.sh not found"; fin; }
prog=$(sed -n '/awk -F, -v T="$_cfgT"/,/^      }'"'"'/p' "$DC" | sed '1d;$d'; echo '}')
[ -n "$prog" ] || { no "could not extract the flight verdict awk"; fin; }
T=${TMPDIR:-/data/local/tmp}/$ID.$$; mkdir -p "$T"
run(){ awk -F, -v T="45 50 40 60" -v C="4 101 40 60 false" -v CM="$1" -v FL="$2" "$prog" "$2"; }

printf '%s\n' "100,75,1000,Charging,1,1,false,loop,5,1,U,300,80,50,60" \
  "101,61,1000,Charging,1,1,false,loop,5,1,U,300,60,50,60" \
  "102,62,1000,Charging,1,1,false,loop,5,1,U,300,60,50,60" > "$T/new.log"
run 999999 "$T/new.log" | grep -q 'in force at the time on 1 samples' \
  && ok "75% under an 80% limit is not a breach; 62% still charging a loop after 61% is" \
  || no "per-line pause_capacity not honoured: $(run 999999 "$T/new.log" | grep limit)"

printf '%s\n' "100,75,1000,Charging,1,1,false,loop,5,1,U,300" \
  "200,59,1000,Charging,1,1,false,loop,5,1,U,300" > "$T/old.log"
out=$(run 150 "$T/old.log")
printf '%s' "$out" | grep -q '1 older samples predate' && printf '%s' "$out" | grep -q 'no recorded Charging state above' \
  && ok "an old-format line before the config change is skipped, not judged against today's limit" \
  || no "old-format line before config change still judged: $out"
run 0 "$T/old.log" | grep -q 'no limit verdict' \
  && ok "no mtime and no per-line limits: no verdict instead of a guess" \
  || no "judged a window it has no limits for"

printf '%s\n' "100,40,-3000,Charging,1,1,false,loop,8,1,U,510,60,50,60" \
  "103,40,0,Idle,1,1,true,loop,8,1,U,505,60,50,60" > "$T/hot.log"
run 999999 "$T/hot.log" | grep -q '; 0 consecutive hot Charging pairs' \
  && ok "a hot sample paused on the next loop is not a thermal defect" \
  || no "one-loop pause latency reported as a defect"
printf '%s\n' "100,40,-3000,Charging,1,1,false,loop,8,1,U,510,60,50,60" \
  "103,40,-3000,Charging,1,1,false,loop,8,1,U,512,60,50,60" > "$T/hot2.log"
run 999999 "$T/hot2.log" | grep -q '; 1 consecutive hot Charging pairs' \
  && ok "two hot charging samples in a row are still reported" \
  || no "real thermal defect not reported"
printf '%s\n' "100,86,-3700,Charging,1,1,false,loop,8,1,U,340,87,37,44" \
  "104,88,-3747,Charging,1,1,false,loop,8,1,U,340,87,37,44" \
  "138,88,93,Discharging,0,1,true,loop,8,1,U,340,87,37,44" > "$T/jump.log"
run 999999 "$T/jump.log" | grep -q 'continuous enforcement failure not established' \
  && ok "munch: the gauge jumped 86 -> 88 past an 87% limit and the next loop cut - the limit held" \
  || no "gauge jump paused on the next loop reported as a breach: $(run 999999 "$T/jump.log" | grep limit)"
# FIELD (bramble, test62): the owner raised the limit to 75, charged to 43%, and set it back to 40.
# The diag then listed 54 "above-limit readings, largest 44% against pause 40": a battery that was
# already above the new limit and drained down to it.
printf '%s\n' "100,42,2800000,Charging,1,1,false,loop,5,1,U,300,75,50,60,1,880000" \
  "110,43,2600000,Charging,1,1,false,loop,5,1,U,300,75,50,60,2,883000" \
  "120,43,-860000,Idle,1,1,false,loop,5,1,U,300,40,50,60,3,883000" \
  "130,44,-440000,Idle,0,1,false,loop,5,1,U,300,40,50,60,4,887000" \
  "140,43,-290000,Idle,0,1,false,loop,5,1,U,300,40,50,60,5,881000" \
  "150,42,-330000,Discharging,0,0,false,loop,5,1,U,300,40,50,60,6,870000" > "$T/lowered.log"
out=$(run 999999 "$T/lowered.log")
printf '%s' "$out" | grep -q 'above-limit readings' \
  && no "a limit lowered below the battery is reported as an excursion: $(printf '%s' "$out" | grep capacity)" \
  || ok "readings above a limit lowered below the battery are not excursions"
printf '%s' "$out" | grep -q 'lowered below the battery' \
  && ok "the lowered-limit readings are named for what they are" \
  || no "lowered-limit readings not explained: $(printf '%s' "$out" | grep capacity)"
printf '%s\n' "100,43,2600000,Charging,1,1,false,loop,5,1,U,300,75,50,60,1,883000" \
  "110,43,-860000,Idle,1,1,false,loop,5,1,U,300,40,50,60,2,883000" \
  "120,45,900000,Charging,1,1,false,loop,5,1,U,300,40,50,60,3,893000" > "$T/lowered-rise.log"
run 999999 "$T/lowered-rise.log" | grep -q 'above-limit readings; largest excursion: observed capacity reached 45%' \
  && ok "a rise past the level the limit was lowered under is still an excursion" \
  || no "rise after a lowered limit missed: $(run 999999 "$T/lowered-rise.log" | grep capacity)"
rm -rf "$T"
fin
