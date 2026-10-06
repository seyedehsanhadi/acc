#!/system/bin/sh
# t-start-waits-for-lock - a daemon start must survive a lock still held for a few seconds by a
# process that is going away, and must not report success unless a daemon really holds the lock.
#
# FIELD (Pixel 6a, test21 install-tarball, 2 of ~30 reinstalls): service.sh --init returned 0
# (pgrep saw an accd.sh), the new daemon hit `flock -n 0 || exit 13` and died before logging a
# start, the installer then found the lock free and no daemon. Live, plugged, root; restores itself.

ID=t-start-waits-for-lock
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ]; }

T=/dev/.vr25/acc
L=$T/acc.lock
SVC=${SVC:-/data/adb/vr25/acc/service.sh}
up(){ "$T/acc" -D 2>/dev/null | grep -q " is running"; }
restart(){ (cd / && setsid nohup "$T/accd" < /dev/null > /dev/null 2>&1 &); sleep 10; }
trap 'up || restart' EXIT

[ -x "$T/acc" ] && [ -f "$SVC" ] || { no "ACC is not installed"; fin; exit 1; }

case_start() {
  "$T/acc" -D stop > /dev/null 2>&1; sleep 2
  ( flock 0 && sleep "$1" ) <> "$L" > /dev/null 2>&1 &
  sleep 1
  sh "$SVC" --init > /dev/null 2>&1; rc=$?
  sleep $(( $1 + 6 ))
  up && echo "rc=$rc up" || echo "rc=$rc down"
}

r=$(case_start 6)
case "$r" in *up) ok "a lock held 6 s by a leftover process: the new daemon still comes up ($r)";; *) no "a lock held 6 s by a leftover process leaves no daemon ($r)";; esac

r=$(case_start 40)
case "$r" in "rc=0 down") no "service.sh reported success with no daemon running ($r)";; *) ok "service.sh never reports success without a running daemon ($r)";; esac

fin
