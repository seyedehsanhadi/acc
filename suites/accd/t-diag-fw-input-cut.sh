#!/system/bin/sh

# FIELD (bramble, test60): the gauge read 41% against a 40% native stop level, the google,charger
# driver turned charger input off (online=0, cable present, ACC holding nothing), and turned it
# back on at 40% about 30 s later. Android treated each return as a new plug-in and played the
# charging sound. The diag only said "inspect current/counter trend".

ID=t-diag-fw-input-cut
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
run(){ awk -F, -v T='45 50 35 55' -v C='5 101 35 40 false' -v CM=0 -v FL="$1" "$prog" "$1"; }

# $1 ts  $2 cap  $3 status  $4 online  $5 present  $6 ACC pause flag
row(){ printf '%s,%s,4000,%s,%s,%s,%s,loop,8980000,2000000,USB_PD,213,40,50,55,%s,800000,3800000,800000\n' "$1" "$2" "$3" "$4" "$5" "$6" "$1"; }

{ t=1000
  for i in 1 2 3; do row $t 40 Idle 1 1 false; t=$((t+30)); done
  row $t 41 Idle 0 1 false; t=$((t+30))
  for i in 1 2 3; do row $t 40 Idle 1 1 false; t=$((t+30)); done
  row $t 41 Idle 0 1 false; t=$((t+30))
  row $t 41 Idle 0 1 false; t=$((t+30))
  row $t 40 Idle 1 1 false
} > "$W/native"
out=$(run "$W/native")
case "$out" in *'input    : the phone turned charger input off 2 times'*) ok "two firmware input cuts above the limit are named";; *) no "firmware input cuts not named: $(printf '%s' "$out" | grep -i 'input\|capacity')";; esac

{ t=1000
  for i in 1 2 3; do row $t 40 Idle 1 1 false; t=$((t+30)); done
  row $t 41 Idle 0 1 true; t=$((t+30))
  row $t 40 Idle 1 1 false; t=$((t+30))
  row $t 40 Discharging 0 0 false; t=$((t+30))
  row $t 40 Idle 1 1 false; t=$((t+30))
  row $t 39 Idle 0 1 false
} > "$W/other"
out=$(run "$W/other")
case "$out" in *'input    :'*) no "an ACC cut, an unplug or a drop at the limit was counted: $(printf '%s' "$out" | grep 'input ')";; *) ok "ACC cuts, unplugs and drops at or below the limit are not firmware input cuts";; esac

fin
