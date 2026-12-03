#!/system/bin/sh

ID=t-boot-keeps-live-daemon
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }

ARM=${ARM:-${execDir:-/data/adb/vr25/acc}}
W=${W:-/data/local/tmp/t-boot-keep}
[ -f "$ARM/service.sh" ] || { no "no service.sh in $ARM"; fin; }

case_run() {
  rm -rf $W; mkdir -p $W/x $W/d $W/t; : > $W/out
  [ "${3-}" != 1 ] || : > $W/t/.stopped-by-user
  : > $W/x/setup-busybox.sh
  echo 'echo killed >> '"$W"'/out' > $W/x/release-lock.sh
  {
    echo "W=$W; BOOTED=$1; LIVE=$2"
    echo 'getprop(){ case "$1" in sys.boot_completed) [ -f $W/booted ] && echo 1 || { touch $W/booted; [ "$BOOTED" = 1 ] && echo 1; };; esac; }'
    echo 'sleep(){ :; }'
    echo 'pgrep(){ [ "$LIVE" = 1 ] || [ -f $W/started ]; }'
    echo 'flock(){ [ "$LIVE" != 1 ] && [ ! -f $W/started ]; }'
    echo 'start-stop-daemon(){ echo started >> $W/out; touch $W/started; }'
    sed -e "s#^TMPDIR=.*#TMPDIR=$W/t#" -e "s#^execDir=.*#execDir=$W/x#" -e "s#^dataDir=.*#dataDir=$W/d#" "$ARM/service.sh"
  } > $W/svc.sh
  ( sh $W/svc.sh ) >/dev/null 2>&1
  tr '\n' ' ' < $W/out 2>/dev/null
}

r=$(case_run 0 1)
case "$r" in "") ok "boot run with a daemon already up: kept, nothing killed, nothing started";; *) no "boot run replaced a live daemon: $r";; esac
r=$(case_run 0 0)
case "$r" in *started*) ok "boot run with no daemon: starts one";; *) no "boot run did not start a daemon: $r";; esac
r=$(case_run 1 1)
case "$r" in killed*started*) ok "explicit restart after boot: still kills and restarts";; *) no "restart path broken: $r";; esac
r=$(case_run 0 0 1)
case "$r" in "") ok "late boot run after a user stop this boot: daemon stays stopped";; *) no "late boot run restarted a daemon the user stopped: $r";; esac
r=$(case_run 1 0 1)
case "$r" in *started*) ok "explicit start after a user stop: still starts";; *) no "explicit start blocked by the stop marker: $r";; esac

S=${ROOT:-$ARM/..}/install
[ -f "$S/acca.sh" ] || S=$ARM
awk '/^    stop\)/{f=1} f&&/stopped-by-user/{print "y"; exit} f&&/;;/{exit}' "$S/acca.sh" | grep -q y \
  && ok "acca -D stop records the user stop" || no "acca -D stop does not record the user stop"
awk '/^    stop\)/{f=1} f&&/stopped-by-user/{print "y"; exit} f&&/;;/{exit}' "$S/acc.sh" | grep -q y \
  && ok "acc -D stop records the user stop" || no "acc -D stop does not record the user stop"
sed -n '1,15p' "$S/accd.sh" | grep -q 'rm -f .*stopped-by-user' \
  && ok "every daemon start clears the user stop" || no "a daemon start leaves the user stop behind"
fin
