#!/system/bin/sh
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR_T:-${TMPDIR:-/data/local/tmp}}/cd-report.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0; F=0
ok(){ P=$((P+1)); echo "PASS $*"; }
no(){ F=$((F+1)); echo "FAIL $*"; }
prog=$(sed -n '/awk -F, -v T="$_cfgT"/,/^      }'"'"'/p' "$D/diag-collect.sh" | sed '1d;$d'; echo '}')
[ -n "$prog" ] || exit 2
printf '%s\n' '1000,35,-1300,Charging,1,1,false,cd-thr,8000000,1600000,USB_DCP,390,90,42,55' '1003,35,0,Idle,1,1,true,cd-hold,4800000,1600000,USB_DCP,382,90,42,55' '1033,35,-1900,Charging,1,1,true,cd-charge,8000000,1600000,USB_DCP,400,90,42,55' > "$W/flight"
out=$(awk -F, -v T='38 42 37 55' -v C='10 101 85 90 false' -v CM=0 -v FL="$W/flight" "$prog" "$W/flight")
printf '%s' "$out" | grep -q 'no basis' && no 'summary dismisses cooldown complaint below hard cutoff' || ok 'hard cutoff verdict does not dismiss cooldown complaint'
printf '%s' "$out" | grep -q 'throttle samples=1.*pause samples=1.*charge samples=1' && ok 'reports the observed cooldown methods' || no 'cooldown methods absent'
printf '%s' "$out" | grep -q '(!) state' && no 'a cooldown sample far below the limit raised a pause-state alarm' || ok 'cooldown samples below the limit raise no pause-state alarm'
printf '%s' "$out" | grep -q 'no recorded Charging state above' && ok 'below the limit the limit verdict is still given' || no 'limit verdict withheld below the limit'
dmesg(){ echo '[12.3] VOOC_NOTIFY_NORMAL_TEMP_FULL'; }
vendor=$(sed -n '/^  _V_von=/,/^  _V_cdn=/p' "$D/diag-collect.sh" | sed '$d')
out=$(eval "$vendor")
printf '%s' "$out" | grep -q 'VOOC_NOTIFY_NORMAL_TEMP_FULL' && ok 'retains vendor evidence' || no 'vendor evidence lost'
printf '%s' "$out" | grep -Eq 'not ACC|own voltage limit|replug retries' && no 'vendor message promoted to unsupported cause' || ok 'vendor message does not establish causation'
printf '%s' "$out" | grep -q '12.3' && ok 'vendor event retains kernel timestamp' || no 'vendor event timestamp discarded'
echo "t-cooldown-report: $P passed, $F failed"
[ "$F" = 0 ]
