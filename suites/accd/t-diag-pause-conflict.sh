#!/system/bin/sh

ID=t-diag-pause-conflict
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ]; }

E=$(cd "$(dirname "$0")/../../install" 2>/dev/null && pwd)
[ -n "$E" ] && [ -f "$E/diag-collect.sh" ] || { no "install/diag-collect.sh not found"; fin; exit $?; }
W=$(mktemp -d 2>/dev/null) || W=${TMPDIR:-/data/local/tmp}/$ID.$$
mkdir -p "$W"
trap 'rm -rf "$W"' EXIT

prog=$(sed -n '/awk -F, -v T="$_cfgT"/,/^      }'"'"'/p' "$E/diag-collect.sh" | tr -d '\r' | sed '1d;$d'; echo '}')
run(){ awk -F, -v T='45 50 40 55' -v C='5 101 75 80 false' -v CM=0 -v FL="$1" "$prog" "$1"; }

row(){ printf '%s,%s,500000,%s,1,1,%s,loop,5000000,2000000,USB_PD,300,80,50,55,%s,%s,4300000,%s\n' "$1" "$2" "$3" "$4" "$1" "$5" "$5"; }

{ t=1000; c=3000000
  for cap in 74 75 76 77 78 79; do row $t $cap Charging false $c; t=$((t+30)); c=$((c+15000)); done
  row $t 48 Charging true $c; t=$((t+30))
  row $t 80 Charging true $c; t=$((t+30))
  for i in 1 2 3 4 5 6 7 8; do row $t 80 Idle true $c; t=$((t+30)); done
} > "$W/transition"
out=$(run "$W/transition")
case "$out" in *'conflicting pause state'*) no "one lagging Charging sample at the pause edge blocks the limit verdict";; *) ok "a single lagging sample at the pause edge does not block the limit verdict";; esac
case "$out" in *'no recorded Charging state above the pause limits in force'*) ok "the limit verdict is given";; *) no "no limit verdict: $(printf '%s' "$out" | grep 'limit ')";; esac
case "$out" in *'(!) state'*) no "a below-limit or edge sample is flagged as a state conflict";; *) ok "no (!) state line without charging evidence at the limit";; esac

{ t=1000; c=3000000
  for cap in 76 77 78 79 80; do row $t $cap Charging false $c; t=$((t+30)); c=$((c+15000)); done
  for cap in 81 82 83 84 85; do row $t $cap Charging true $c; t=$((t+30)); c=$((c+15000)); done
} > "$W/overshoot"
out=$(run "$W/overshoot")
case "$out" in *'(!) limit'*'charge counter'*) ok "Charging above the limit with a rising counter while ACC recorded a cut is reported as a failed hold";; *) no "real overshoot not reported: $(printf '%s' "$out" | grep 'limit ')";; esac

{ t=1000; c=3000000
  for cap in 77 78 79 80; do row $t $cap Charging false $c; t=$((t+30)); c=$((c+15000)); done
  for i in 1 2 3; do row $t 80 Charging true $c; t=$((t+30)); done
  for i in 1 2 3 4; do row $t 80 Idle true $c; t=$((t+30)); done
} > "$W/flat"
out=$(run "$W/flat")
case "$out" in *'no recorded Charging state above the pause limits in force'*) ok "Charging status with a flat counter at the limit does not block the verdict";; *) no "flat counter at the limit: $(printf '%s' "$out" | grep 'limit ')";; esac

# FIELD (duchamp, test62): flight.log is trimmed to its last 1500 lines, so the window opened on a
# held sample at 80% with a counter but nothing before it. The next 20 held samples kept the counter
# flat, and the verdict still said the limit could not be confirmed.
{ t=1000; c=3356000
  for i in 1 2 3 4 5 6; do row $t 80 Charging true $c; t=$((t+10)); done
  for cap in 79 78; do row $t $cap Discharging true $c | sed 's/,1,1,true,/,0,0,true,/'; t=$((t+30)); c=$((c-9000)); done
} > "$W/windowstart"
out=$(run "$W/windowstart")
case "$out" in *'conflicting pause state'*|*'(!) state'*) no "a held sample opening the window is flagged as a conflict: $(printf '%s' "$out" | grep -E 'state|limit ')";; *) ok "a held sample opening the window is judged by the samples after it";; esac
case "$out" in *'no recorded Charging state above the pause limits in force'*) ok "the limit verdict is given for a window that opens mid-hold";; *) no "no limit verdict: $(printf '%s' "$out" | grep 'limit ')";; esac

{ t=1000; c=3356000
  row $t 80 Charging true $c; t=$((t+10)); c=$((c+20000))
  row $t 80 Charging true $c
} > "$W/windowstart-rise"
out=$(run "$W/windowstart-rise")
case "$out" in *'(!) limit'*'charge counter'*) ok "a rise right after the opening sample is still a failed hold";; *) no "rise after the opening sample missed: $(printf '%s' "$out" | grep 'limit ')";; esac

{ t=1000
  for cap in 77 78 79 80; do row $t $cap Charging false 3000000 | cut -d, -f1-16; t=$((t+30)); done
  for i in 1 2 3; do row $t 81 Charging true 3000000 | cut -d, -f1-16; t=$((t+30)); done
} > "$W/nocounter"
out=$(run "$W/nocounter")
case "$out" in *'conflicting pause state'*) ok "without counter evidence an at-limit conflict stays undecided";; *) no "no-counter conflict decided anyway: $(printf '%s' "$out" | grep 'limit ')";; esac

{ t=1000
  for i in 1 2 3 4 5; do row $t 70 Charging true 3000000 | cut -d, -f1-12; t=$((t+30)); done
} > "$W/oldlines"
out=$(run "$W/oldlines")
case "$out" in *'5 samples written under unrecorded limits'*) ok "conflicts on lines without recorded limits stay visible";; *) no "old-line conflicts dropped: $(printf '%s' "$out" | grep state)";; esac
case "$out" in *'(!) state'*) no "old-line conflicts raise an alarm they cannot support";; *) ok "old-line conflicts are a note, not an alarm";; esac

fin
