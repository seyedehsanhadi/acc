#!/system/bin/sh
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR_T:-${TMPDIR:-/data/local/tmp}}/cd-timing.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0; F=0
ok(){ P=$((P+1)); echo "PASS $*"; }
no(){ F=$((F+1)); echo "FAIL $*"; }
prog=$(sed -n '/awk -F, -v T="$_cfgT"/,/^      }'"'"'/p' "$D/diag-collect.sh" | sed '1d;$d'; echo '}')
line(){ echo "$1,60,0,Idle,1,1,true,$2,5000000,1600000,USB_DCP,380,90,42,55,$3"; }
run(){ awk -F, -v T='38 42 37 55' -v C='10 101 85 90 false' -v FL="$W/flight" "$prog" "$W/flight"; }
{ line 1000 cd-hold 500; line 1030 cd-charge 530; line 1100 cd-hold 600; line 1103 cd-hold 603; line 1145 cd-charge 610; } > "$W/flight"
out=$(run)
printf '%s' "$out" | grep -q 'completed pauses=2.*30-45 s' && ok 'reports observed pause duration including suspended time' || no "pause timing missing: $out"
printf '%s' "$out" | grep -q 'physical power flow' && ok 'timing remains controller evidence, not hardware proof' || no 'timing claims physical proof'
{ line 1000 cd-hold 500; line 1005 loop 505; line 1030 cd-charge 530; line 1100 cd-hold 600; } > "$W/flight"
run | grep -q 'completed pauses=' && no 'paired interrupted or incomplete phases' || ok 'does not invent a pause end'
{ line 1000 cd-hold 500; line 1030 cd-charge 20; line 1100 cd-hold 600; line 1090 cd-charge 610; } > "$W/flight"
run | grep -q 'completed pauses=' && no 'paired across clock reset' || ok 'clock resets invalidate timing'
{ line 1000 cd-hold 500; line 1030 cd-charge 530; } > "$W/flight"
echo '1010 x start' > "$W/events"
out=$(awk -v T='38 42 37 55' -v C='10 101 85 90 false' -v FL="$W/flight" "$prog" FS=' ' "$W/events" FS=, "$W/flight")
printf '%s' "$out" | grep -q 'completed pauses=' && no 'paired across daemon restart' || ok 'daemon restart invalidates timing'
echo "t-cooldown-timing-report: $P passed, $F failed"
[ "$F" = 0 ]
