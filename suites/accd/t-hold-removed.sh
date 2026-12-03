#!/system/bin/sh

ID=t-hold-removed
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ]; }

INSTALL=$(cd "$(dirname "$0")/../../install" 2>/dev/null && pwd)
[ -n "$INSTALL" ] && [ -f "$INSTALL/accd.sh" ] || { no "install/ not found next to suites/"; fin; exit $?; }
AD=$INSTALL/accd.sh
ACC=$INSTALL/acc.sh

W=$(mktemp -d 2>/dev/null) || W=${TMPDIR:-/data/local/tmp}/t-hold-removed.$
mkdir -p "$W"
trap 'rm -rf "$W"' EXIT

CL=$(grep -F 'rm -f' "$AD" | grep -F '.hold-switch-stock' | tr -d '\r' | head -n 1)
NAMES=".hold-switch-stock .hold-test-lease .hold-auto .hold-auto-on .hold-auto-budget .hold-auto-learned .hold-auto-pending .hold-auto-rejected .hold-recovery-hot .hold-recovery-deadline .vfloat-on .vfloat-off .vfloat-bad .vfloat-stock .vfloat-learned"

seed() {
  rm -rf "$W/data" "$W/sys"
  mkdir -p "$W/data/logs" "$W/sys/charger"
  for n in $NAMES; do echo x > "$W/data/$n"; done
  echo x > "$W/data/logs/vfloat.log"
  echo 4400000 > "$W/sys/charger/constant_charge_voltage_max"
  echo 1000000 > "$W/sys/charger/constant_charge_current_max"
}

seed
[ -n "$CL" ] && ( dataDir=$W/data; TMPDIR=$W; eval "$CL" ) 2>/dev/null
left=
for n in $NAMES logs/vfloat.log; do [ -e "$W/data/$n" ] && left="$left $n"; done
[ -z "$left" ] && ok "startup cleanup removes the stale hold and vfloat state" || no "startup cleanup left:$left"

case "$CL" in
  '') no "accd.sh has no startup cleanup line for the stale hold and vfloat files" ;;
  *'<'*|*' cat '*|*' read '*|*sys/*|*ACC_PSY*|*VF_PS*) no "startup cleanup reads or touches sysfs: $CL" ;;
  *) ok "startup cleanup only removes, it never reads or touches sysfs" ;;
esac

seed
[ -n "$CL" ] && ( dataDir=$W/data; TMPDIR=$W; eval "$CL" ) 2>/dev/null
[ "$(cat "$W/sys/charger/constant_charge_voltage_max")" = 4400000 ] \
  && [ "$(cat "$W/sys/charger/constant_charge_current_max")" = 1000000 ] \
  && ok "charger float nodes are not written by the cleanup" \
  || no "cleanup changed a charger float node"

BR=$(sed -n '/^  --hold-auto|--vfloat|--hold-test)$/,/^  ;;$/p' "$ACC" | tr -d '\r')
[ -n "$BR" ] || no "acc.sh has no removed-subsystem CLI branch"
SW=$(printf 'case "$1" in\n%s\nesac\n' "$BR")
for args in "--vfloat on" "--vfloat off" "--vfloat reset" "--vfloat" "--hold-auto on" "--hold-auto off" "--hold-auto status" "--hold-auto" "--hold-test"; do
  out=$(sh -c "$SW" acc $args 2>/dev/null); rc=$?
  [ "$out" = "removed in test62" ] && [ "$rc" -eq 0 ] && ok "acc $args prints removed in test62, rc 0" || no "acc $args: rc=$rc out=[$out]"
done

hits=$(cat "$INSTALL"/*.sh | tr -d '\r' \
  | grep -E 'vfloat|hold-auto|hold_auto|hold_switch|hold-switch|hold-test|hold-ab|hold-observe|hold-assess' \
  | grep -v 'removed in test62' | grep -vF 'vfloat_uv' | grep -vF 'vfloat_mv' | grep -vxF '  --hold-auto|--vfloat|--hold-test)' | grep -vxF "$CL")
[ -z "$hits" ] && ok "install/ names no removed hold or vfloat code outside the cleanup" || no "install/ still names removed code: $hits"

fin; exit $?
