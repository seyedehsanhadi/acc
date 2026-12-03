#!/system/bin/sh

ID=t-mcc-rewrite-brake
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ]; }

E=$(cd "$(dirname "$0")/../../install" 2>/dev/null && pwd)
[ -n "$E" ] && [ -f "$E/misc-functions.sh" ] || { no "install/misc-functions.sh not found"; fin; exit $?; }
SH=/system/bin/sh; [ -x "$SH" ] || SH=sh
W=$(mktemp -d 2>/dev/null) || W=${TMPDIR:-/data/local/tmp}/$ID.$$
mkdir -p "$W"
trap 'rm -rf "$W"' EXIT
N=battery/constant_charge_current

# $1 1 = the node keeps what is written, 0 = the phone ignores the write
# $2 loop body run against apply_on_plug
run(){
  rm -rf "$W/t" "$W/ps"; mkdir -p "$W/t" "$W/ps/battery"
  echo 3800000 > "$W/ps/$N"; : > "$W/t/.mcc-custom"; : > "$W/writes"; : > "$W/warns"
  echo "$N::v000::3800000" > "$W/t/ch-curr-ctrl-files"
  {
    echo "TMPDIR=$W/t; PS=$W/ps; isAccd=true"
    echo 'applyOnPlug=(); maxChargingVoltage=(); chargingSwitch=()'
    echo "maxChargingCurrent=(2000 $N::2000000::3800000)"
    echo "write(){ _v=\$(eval echo \$1); [ \"\$(cat \"\$2\")\" != \"\$_v\" ] || return 0; echo \"\$2 <- \$_v\" >> $W/writes; [ $1 = 0 ] || echo \"\$_v\" > \"\$2\"; }"
    echo "_wlog(){ :; }; warn_once_per(){ echo \"\$1\" >> $W/warns; }"
    sed -n '/^apply_on_plug() {/,/^}/p' "$E/misc-functions.sh" | tr -d '\r'
    echo "$2"
  } > "$W/run.sh"
  $SH "$W/run.sh" >/dev/null 2>&1
  grep -c ' <- 2000000$' "$W/writes"
}
loop20='i=0; while [ $i -lt 20 ]; do apply_on_plug value >/dev/null 2>&1; i=$((i+1)); done'

n=$(run 0 "$loop20")
[ "$n" -ge 2 ] && [ "$n" -le 7 ] && ok "a cap the phone ignores is not rewritten every loop ($n writes in 20)" || no "ignored cap written $n times in 20 loops"

n=$(run 0 "$loop20; rm -f \$TMPDIR/.mcwr-* \$TMPDIR/.mccrej-*; : > $W/writes; apply_on_plug value >/dev/null 2>&1")
[ "$n" = 1 ] && ok "a new plug-in tries the cap again" || no "after the unplug reset the cap was written $n times"

run 0 "$loop20" >/dev/null
k=$(sort -u "$W/warns" | tr '\n' ' ')
[ "$k" = "mccreject-constant_charge_current " ] && ok "both brakes warn under one key, so the user reads one message" || no "warning keys: $k"

n=$(run 1 "$loop20")
[ "$n" = 1 ] && ok "a cap the node keeps is written once" || no "kept cap written $n times"

fin
