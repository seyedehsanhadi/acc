#!/system/bin/sh
# t-cdthr-rules - the cooldown throttle keeps a fast charge alive on every guard setting, never
# calls a renegotiation dip a lost session, stops fighting a phone that throttles on its own, and
# releases slowly enough for the charger to settle.
#
# FIELD (RMX3370, rc26 test23, fast-charge guard OFF): cool_down <- 3 at 16:00:08, one reading 5 s
# later fell under 7 V and ACC logged "cooldown throttle ended the fast-charge session", switched to
# the 60/30 switch cycle for the rest of the plug, yet the flight log reads 8.36 V at 16:01:49. The
# cycle then lost the session for real at 44%. Between 31% and 41% the phone set cool_down 5 three
# times and ACC wrote 1 back each time, and a release stepped 1->3->5->7->0 inside 12 s.
#
# Fixture only: functions are cut from accd.sh / misc-functions.sh, nodes and time are files.

ID=t-cdthr-rules
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }

ARM=${ARM:-${execDir:-/data/adb/vr25/acc}}
W=${W:-/data/local/tmp/t-cdthr-rules}
[ -f "$ARM/accd.sh" ] && [ -f "$ARM/misc-functions.sh" ] || { no "no accd.sh/misc-functions.sh in $ARM"; fin; }

rm -rf $W; mkdir -p $W/t $W/d/logs
{
  echo "TMPDIR=$W/t; dataDir=$W/d; W=$W"
  echo 'date(){ case "$1" in +%s) cat $W/now;; *) command date "$@";; esac; }'
  echo 'sleep(){ echo $(( $(cat $W/now) + ${1%.*} )) > $W/now; [ -f $W/seq ] && _seq_tick; :; }'
  echo '_seq_tick(){ s=$(sed -n 1p $W/seq); sed -i 1d $W/seq 2>/dev/null; case "$s" in 1) touch $W/live;; 0) rm -f $W/live;; esac; }'
  echo '_cd_clock(){ _cdNow=$(cat $W/now); }'
  echo 'present(){ [ ! -f $W/unplugged ]; }'
  echo '_fs_hv(){ [ -f $W/live ] && [ ! -f $W/nodeonly ]; }'
  echo '_fs_live(){ [ -f $W/live ]; }'
  echo '_cdthr_live(){ [ -f $W/live ]; }'
  echo 'temp_now(){ cat $W/temp; }'
  echo '_lt_pause_cap(){ :; }'
  echo '_cd_check(){ :; }'
  echo 'flight_rec(){ echo "$1" >> $W/flight; }'
  echo 'warn_once_per(){ :; }'
  echo 'temperature=(38 42 37 55); cooldownRatio=(6 3)'
  sed -n '/^_wlog() {/,/^}/p' "$ARM/misc-functions.sh"
  for f in _fs_watch _fs_unsafe _cdthr_rank _cdthr_room _hr_mark _hr_learn _cdthr_gone _cdthr_why _cdthr_release _cdthr_cycle; do sed -n "/^  $f() {/,/^  }/p" "$ARM/accd.sh"; done
} > $W/lib.sh
. $W/lib.sh
for f in _fs_watch _fs_unsafe _cdthr_release _cdthr_cycle _cdthr_gone; do command -v $f >/dev/null 2>&1 || no "accd.sh has no $f"; done
[ "$F" -eq 0 ] || fin

L=$W/t/.write-ledger
N=$W/cd
reset(){ echo 1000 > $W/now; echo 0 > $N; _cdthrN=$N; _cdthrSet=0; _cdthrOwned=true; _cdthrRestore=0; _cdthrT=; _cdthrEaseT=; rm -f $W/t/.cdthr-bad $W/seq $W/d/.fs-learned; : > $L; touch $W/live; echo 385 > $W/temp; }

reset
_cdthr_cycle; r=$?
[ "$r" = 0 ] && [ "$(cat $N)" = 3 ] && ok "guard ON (no .fcguard-off): a hot fast charge is throttled, not left hot" || no "guard ON skipped the throttle (rc=$r node=$(cat $N))"

reset; printf '0\n1\n1\n1\n1\n1\n1\n1\n' > $W/seq
_cdthr_cycle
[ ! -f $W/t/.cdthr-bad ] && [ "$(cat $N)" = 3 ] && ok "one dead reading after a throttle write is a renegotiation dip, not a lost session" || no "a dip was taken as a lost session ($(tail -1 $L))"

reset; printf '0\n0\n0\n0\n0\n0\n0\n0\n' > $W/seq
_cdthr_cycle
[ -f $W/t/.cdthr-bad ] && [ "$(cat $N)" = 0 ] && ok "dead on two readings 6 s apart: session lost, throttle released and given up" || no "a confirmed loss was not acted on (node=$(cat $N))"

reset; _cdthrSet=1; _cdthrT=390; echo 5 > $N
_cdthr_cycle
[ "$(cat $N)" = 1 ] && ok "falling but still warm: ACC keeps the cooling restriction until recovery" || no "warm throttle relaxed (node=$(cat $N))"

reset; _cdthrSet=1; _cdthrT=390; echo 370 > $W/temp; echo 5 > $N
_cdthr_cycle
[ "$(cat $N)" = 5 ] && [ "$_cdthrOwned" = false ] && ok "at recovery: ACC follows the phone without claiming its write" || no "recovered phone restriction not followed"

reset; _cdthrSet=1; _cdthrT=380; echo 5 > $N
_cdthr_cycle
[ "$(cat $N)" = 1 ] && ok "phone loosens to 5 while the pack keeps heating: ACC restores 1" || no "heating pack left at the phone's milder 5 (node=$(cat $N))"

reset; _cdthrSet=3; _cdthrT=390; echo 0 > $N
_cdthr_cycle
[ "$(cat $N)" = 3 ] && ok "phone drops the throttle to 0 while hot: ACC restores it" || no "throttle removal by the phone not restored (node=$(cat $N))"

reset; echo 3 > $N; _cdthrSet=3; _cdthrEaseT=995
_cdthr_release
[ "$(cat $N)" = 3 ] && ok "a release step waits for the charger to settle (15 s since the last change)" || no "release stepped 5 s after the last change (node=$(cat $N))"
_cdthrEaseT=980; _cdthr_release
[ "$(cat $N)" = 5 ] && ok "after 15 s the release takes one step" || no "settled release did not step (node=$(cat $N))"

reset; echo 3 > $N; _cdthrSet=3; _cdthrEaseT=1000
_cdthr_release now
[ "$(cat $N)" = 0 ] && [ "$_cdthrSet" = 0 ] && ok "release now (daemon exit) goes straight to 0 even with a live session" || no "daemon exit left cool_down at $(cat $N)"

reset; printf '2\t%s\n' "cooldown throttle: cool_down <- 3" > $W/d/.fs-learned
_cdthr_cycle; r=$?
[ "$r" != 0 ] && [ "$(cat $N)" = 0 ] && ok "a throttle write learned to end fast charge is not used" || no "learned-unsafe throttle still written (node=$(cat $N))"

reset; _fsT=; _fsD=; _fsP=
_fs_watch; rm -f $W/live; echo 1003 > $W/now; _fs_watch; touch $W/live; echo 1005 > $W/now; _fs_watch
grep -q "fast charge dropped" $L && no "a 2 s dip was logged as a drop" || ok "a 2 s dip is not a drop"
grep -q "fast charge dipped" $L && ok "the dip is still recorded" || no "the dip left no trace"

reset; _fsT=; _fsD=; _fsP=; _wlog "write x <- 1"
_fs_watch; rm -f $W/live; echo 1003 > $W/now; _fs_watch; echo 1010 > $W/now; _fs_watch
grep -q "fast charge dropped.*write x <- 1" $L && ok "dead for 7 s: a drop, attributed to the write before it" || no "a real drop was missed ($(tail -1 $L))"

reset; _fsT=; _fsD=; _fsP=
_fs_watch; chDisabledByAcc=true; _fs_watch; chDisabledByAcc=false; rm -f $W/live
echo 1010 > $W/now; _fs_watch; echo 1020 > $W/now; _fs_watch
grep -q "fast charge dropped" $L && no "renegotiation after an ACC pause called a drop at 10 s" || ok "after an ACC pause the charger gets 30 s to renegotiate"
echo 1045 > $W/now; _fs_watch
grep -q "fast charge dropped" $L && ok "still dead 35 s after the pause: a drop" || no "a session lost across a pause was never reported"

reset; _fsT=; _fsD=; _fsP=; _fsWasHv=
_fs_watch; touch $W/nodeonly; echo 1003 > $W/now; _fs_watch; echo 1010 > $W/now; _fs_watch
grep -q "fast charge dropped" $L && ok "8.4 V fell to 4.8 V while a vendor node still read non-zero: a drop" || no "a vendor node hid the loss of the high-voltage contract"
rm -f $W/nodeonly

reset; _fsT=; _fsD=; _fsP=; _fsWasHv=; touch $W/nodeonly
_fs_watch; echo 1003 > $W/now; _fs_watch; echo 1010 > $W/now; _fs_watch
grep -q "fast charge dropped" $L && no "a 5 V session the vendor node calls live was reported as dropped" || ok "a 5 V fast session (vendor node only) stays live"
rm -f $W/live; echo 1013 > $W/now; _fs_watch; echo 1020 > $W/now; _fs_watch
grep -q "fast charge dropped" $L && ok "the vendor node going to 0 ends a 5 V session" || no "end of a 5 V session missed"
rm -f $W/nodeonly

fin
