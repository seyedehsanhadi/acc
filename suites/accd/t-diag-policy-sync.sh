#!/system/bin/sh
# A healthy old limit is not evidence that a newly saved limit was applied.
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR:-/data/local/tmp}/diag-policy.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
prog=$(sed -n '/awk -F, -v T="$_cfgT"/,/^      }'"'"'/p' "$D/diag-collect.sh" | sed '1d;$d'; echo '}')
P=0; F=0
run(){ awk -F, -v T='35 38 34 55' -v C='5 40 55 61 false' -v CM="$1" -v FL="$W/flight" "$prog" "$W/flight"; }
ok(){ P=$((P+1)); echo "PASS $*"; }; no(){ F=$((F+1)); echo "FAIL $*"; }
printf '%s\n' '100,61,-1800,Charging,1,1,false,cd-thr,8,1,U,310,75,38,55' '103,62,-1800,Charging,1,1,false,cd-thr,8,1,U,310,75,38,55' > "$W/flight"
out=$(run 99)
if echo "$out" | grep -q 'saved pause=61.*recorded daemon pause=75'; then ok 'exposes saved/daemon policy mismatch after config change'; else no 'missed stale daemon policy'; fi
if echo "$out" | grep -q 'no recorded Charging state above'; then no 'false all-clear with unapplied saved policy'; else ok 'withholds all-clear for stale policy'; fi
out=$(run 104)
if echo "$out" | grep -q 'recorded daemon pause=75'; then no 'old history misclassified as unapplied edit'; else ok 'pre-edit history is not proof of stale current policy'; fi
printf '%s\n' '106,61,0,Not_charging,1,1,true,loop,8,1,U,310,61,38,55' >> "$W/flight"
out=$(run 99)
if echo "$out" | grep -q 'recorded daemon pause=75'; then no 'resolved mismatch reported as current'; else ok 'latest applied policy resolves mismatch'; fi
printf '%s\n' '100,62,-1800,Charging,1,1,false,loop,8,1,U,310,60,38,55' '101,63,-1800,Charging,1,1,false,loop,8,1,U,310,60,38,55' '103,63,-1800,Charging,1,1,false,cd-thr,8,1,U,310,75,38,55' > "$W/flight"
out=$(run 99)
if echo "$out" | grep -q 'in force at the time on 1 samples'; then ok 'policy mismatch does not hide earlier enforcement failures'; else no 'policy warning suppressed a real enforcement failure'; fi
out=$(run 103)
if echo "$out" | grep -q 'recorded daemon pause=75'; then no 'same-second timestamp treated as known ordering'; else ok 'same-second config/sample ordering remains unknown'; fi
echo "t-diag-policy-sync: $P passed, $F failed"
[ "$F" = 0 ]
