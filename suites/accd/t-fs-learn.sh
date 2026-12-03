#!/system/bin/sh
# t-fs-learn - when a live fast-charge session drops while plugged, ACC names its own writes that
# preceded it, learns per phone which write kills the session, and eases a throttle off in steps.
#
# FIELD (RMX3370, rc26 test19): SuperVOOC 8.2 V fell to 4.5 V four seconds after
# "cooldown throttle released: cool_down <- 0 (was 1)", and the same release ended the session a
# day earlier at 56%. Three other releases kept it. Only a replug brings the session back.
#
# Fixture only: functions are cut from accd.sh / misc-functions.sh, the session is a file.

ID=t-fs-learn
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }

ARM=${ARM:-${execDir:-/data/adb/vr25/acc}}
W=${W:-/data/local/tmp/t-fs-learn}
[ -f "$ARM/accd.sh" ] && [ -f "$ARM/misc-functions.sh" ] || { no "no accd.sh/misc-functions.sh in $ARM"; fin; }

rm -rf $W; mkdir -p $W/t $W/d/logs
{
  echo "TMPDIR=$W/t; dataDir=$W/d; W=$W; cdthrSettle=0"
  echo 'date(){ case "$1" in +%s) cat $W/now;; *) command date "$@";; esac; }'
  echo 'present(){ [ ! -f $W/unplugged ]; }'
  echo '_fs_hv(){ [ -f $W/live ]; }'
  echo '_fs_live(){ [ -f $W/live ]; }'
  echo '_cdthr_live(){ [ -f $W/live ]; }'
  echo 'warn_once_per(){ :; }'
  sed -n '/^_wlog() {/,/^}/p' "$ARM/misc-functions.sh"
  for f in _fs_watch _fs_unsafe _cdthr_room _hr_mark _hr_learn _cdthr_release; do sed -n "/^  $f() {/,/^  }/p" "$ARM/accd.sh"; done
} > $W/lib.sh
. $W/lib.sh
for f in _fs_watch _fs_unsafe _cdthr_release; do command -v $f >/dev/null 2>&1 || no "accd.sh has no $f"; done
[ "$F" -eq 0 ] || fin

L=$W/t/.write-ledger
K="cooldown throttle released: cool_down <- 0"
N=$W/cd; _cdthrN=$N
echo 1000 > $W/now
tick(){ echo $(( $(cat $W/now) + $1 )) > $W/now; }
drop(){ touch $W/live; _fs_watch; _wlog "$K (was 1)"; rm -f $W/live; tick 1; _fs_watch; tick 7; _fs_watch; tick 60; }

drop
grep -q "fast charge dropped.*$K" $L && ok "a drop names the ACC write just before it" || no "drop not attributed: $(tail -1 $L)"
_fs_unsafe "$K" && no "one drop already marks the write unsafe" || ok "one drop is not yet proof"

drop
_fs_unsafe "$K" && ok "a write that ended the session twice is learned as unsafe" || no "two drops not learned: $(cat $W/d/.fs-learned 2>/dev/null)"
[ -s $W/d/logs/fs-drop-dmesg.txt ] && ok "kernel log saved at the drop" || no "no kernel log saved at the drop"

rm -f $W/d/.fs-learned
printf '%s\t%s\n' $(( $(date +%s) - 600 )) "write old/node <- 1" > $W/t/.wrecent
touch $W/live; _fs_watch; rm -f $W/live; tick 1; _fs_watch; tick 7; _fs_watch; tick 60
grep -q "fast charge dropped with no ACC write" $L && ok "a drop with no recent ACC write is not blamed on ACC" || no "old write blamed: $(tail -1 $L)"
[ ! -s $W/d/.fs-learned ] && ok "nothing learned from a drop ACC did not cause" || no "learned without cause: $(cat $W/d/.fs-learned)"

: > $W/t/.wrecent
touch $W/live $W/unplugged; _fs_watch; rm -f $W/live; _fs_watch; rm -f $W/unplugged
_fs_watch
grep -c "fast charge dropped" $L | grep -q '^3$' && ok "an unplug is not a drop" || no "unplug counted as a drop"

touch $W/live; echo 1 > $N; _cdthrSet=1; _cdthrOwned=true; _cdthrRestore=0; s=
for i in 1 2 3 4 5; do _cdthr_release; s="$s$(cat $N)"; done
[ "$s" = 35700 ] && [ "$_cdthrSet" = 0 ] && ok "a live session is eased off 1 -> 3 -> 5 -> 7 -> 0" || no "easing went $s (set=$_cdthrSet)"

rm -f $W/live; echo 1 > $N; _cdthrSet=1; _cdthrOwned=true; _cdthrRestore=0; _cdthr_release
[ "$(cat $N)" = 0 ] && [ "$_cdthrSet" = 0 ] && ok "no live session: released straight to 0" || no "dead session not released: $(cat $N)"

printf '2\t%s\n' "$K" > $W/d/.fs-learned
touch $W/live; echo 7 > $N; _cdthrSet=7; _cdthrOwned=true; _cdthrRestore=0; _cdthr_release; _cdthr_release
[ "$(cat $N)" = 7 ] && [ "$_cdthrSet" = 7 ] && ok "learned unsafe release: held at the mildest step while live" || no "unsafe release not held: $(cat $N)"
rm -f $W/live; _cdthr_release
[ "$(cat $N)" = 0 ] && ok "held step released once the session is over" || no "held step stuck: $(cat $N)"

echo 1 > $N; _cdthrSet=3; _cdthrOwned=true; _cdthrRestore=0; touch $W/live; _cdthr_release
[ "$(cat $N)" = 1 ] && [ "$_cdthrSet" = 0 ] && ok "a value the phone set itself is left alone" || no "phone value overwritten: $(cat $N)"

# A repair write after the first observed loss cannot be evidence that it caused that loss.
rm -f "$W/d/.fs-learned"; : > "$W/t/.wrecent"
_fsT=; _fsD=; _fsP=; _fsWasHv=
touch "$W/live"; _fs_watch
rm -f "$W/live"; tick 1; _fs_watch
tick 1; _wlog "write repair/node <- 1"
tick 7; _fs_watch
[ ! -s "$W/d/.fs-learned" ] && ok "post-loss repair is not learned as a cause" || no "post-loss repair incorrectly learned"

# FIELD (bramble, test58/60): a Pixel on plain USB-PD drops 9 V to 5 V whenever the native hold
# stops charging. With no oplus throttle there is nothing to learn for, and the log blamed the
# user's own current cap 21 times in one day.
_cdthrN=; : > "$W/t/.wrecent"; n0=$(grep -c "fast charge" $L)
_fsT=; _fsD=; _fsP=; _fsWasHv=
touch "$W/live"; _fs_watch; tick 1; _wlog "write main/current_max <- 1300000 (was 2000000)"
rm -f "$W/live"; tick 1; _fs_watch; tick 7; _fs_watch
[ "$(grep -c "fast charge" $L)" = "$n0" ] && ok "no oplus throttle: a voltage drop is not logged or learned" || no "non-oplus drop logged: $(tail -1 $L)"
_cdthrN=$N

fin
