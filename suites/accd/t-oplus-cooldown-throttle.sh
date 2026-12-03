#!/system/bin/sh

ID=t-oplus-cooldown-throttle
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ]; }

execDir=${execDir:-/data/adb/vr25/acc}
AD=${AD:-$execDir/accd.sh}
[ -f "$AD" ] || { no "missing $AD"; fin; exit $?; }

lift() { awk -v f="  $1() {" '$0 == f {p=1} p {print} p && $0 == "  }" {exit}' "$AD"; }
FNS="$(lift _cd_clock)
$(lift _cdthr_rank)
$(lift _fs_unsafe)
$(lift _fs_proven)
$(lift _cdthr_room)
$(lift _hr_mark)
$(lift _hr_learn)
$(lift _cdthr_gone)
$(lift _cdthr_why)
$(lift _cdthr_release)
$(lift _cdthr_cycle)"
case "$FNS" in *_cdthr_cycle*cool_down*) :;; *) no "could not lift the throttle functions - no verdict"; fin; exit $?;; esac
grep -q '_cdthr_cycle; then continue; fi' "$AD" && ok "the cooldown loop tries the throttle before the switch cycle" || no "the cooldown loop never calls the throttle"
grep -q '\.cdthr-bad' "$AD" && grep -q 'rm -f $TMPDIR/.hvcontract $TMPDIR/.cdthr-bad' "$AD" \
  && ok "the per-plug fallback marker is cleared on unplug" || no "the fallback marker is never cleared on unplug"

W=${TMPDIR:-/data/local/tmp}/t-cdthr.$$
mkdir -p "$W/data"
trap 'rm -rf "$W"' EXIT

run() {
  _node0=$1; _live=$2; _livepost=$3; _temps=$4; _pause=$5; _cycles=$6
  echo "$_node0" > "$W/cd"; rm -f "$W/bad" "$W/log" "$W/.cdthr-bad"
  rm -f "$W/data/.fs-learned"; [ -z "${LEARN:-}" ] || printf '2	%s
' "$LEARN" > "$W/data/.fs-learned"
  if [ "${OPT:-on}" = on ]; then : > "$W/.fcguard-off"; else rm -f "$W/.fcguard-off"; fi
  (
    TMPDIR=$W; dataDir=$W/data; _cdthrN=$W/cd; _cdthrSet=${SET0:-0}; _cdthrT=${T0:-}
    eval 'temperature=(38 42 37 55)' 2>/dev/null || :
    eval 'cooldownRatio=(3 0)' 2>/dev/null || :
    _n=0
    temp_now() { set -- $_temps; shift $_n 2>/dev/null; echo "${1:-380}"; }
    _lt_pause_cap() { [ "$_pause" = below ]; }
    present() { [ "${PRES:-1}" = 1 ]; }
    _wlog() { echo "$*" >> "$W/log"; }
    flight_rec() { :; }; _fs_watch() { :; }; _cd_check() { :; }
    sleep() { [ -z "${ROMW:-}" ] || echo "$ROMW" > "$W/cd"; }
    eval "$FNS"
    _cdthr_live() { if [ "$(cat "$W/cd")" != "$_node0" ]; then [ "$_livepost" = 1 ]; else [ "$_live" = 1 ]; fi; }
    i=0; r=
    while [ $i -lt $_cycles ]; do
      _cdthr_cycle; r="$r$?"
      _n=$((_n + 1)); i=$((i + 1))
    done
    echo "rc=$r set=$_cdthrSet node=$(cat "$W/cd") bad=$([ -f "$W/bad" ] || [ -f "$W/.cdthr-bad" ] && echo yes || echo no)"
  )
}

r=$(run 0 1 1 "385" below 1)
case "$r" in "rc=0 set=3 node=3 bad=no") ok "first cycle at 38.5C throttles to level 3 and keeps fast charge";; *) no "first cycle: $r";; esac

r=$(run 0 1 1 "385 390" below 2)
case "$r" in "rc=00 set=1 node=1 bad=no") ok "still heating after a cycle: steps to level 1";; *) no "escalation: $r";; esac

r=$(run 0 1 1 "390 384" below 2)
case "$r" in "rc=00 set=3 node=3 bad=no") ok "cooling under level 3: stays at 3";; *) no "hold while cooling: $r";; esac

r=$(run 1 1 1 "390" below 1)
case "$r" in "rc=0 set=1 node=1 bad=no") ok "a stronger throttle set by the phone (1) is never weakened";; *) no "engine coexistence: $r";; esac

r=$(run 0 1 0 "390" below 1)
case "$r" in "rc=1 set=0 node=0 bad=yes") ok "if fast charge drops after the write, it is released and the plug falls back to the switch cycle";; *) no "fallback: $r";; esac
K="cooldown throttle: cool_down <- 3"
n=$(awk -F'\t' -v k="$K" '$2==k {print $1}' "$W/data/.fs-learned" 2>/dev/null)
[ "$n" = 2 ] && ok "RMX3370: a level proven to end fast charge is remembered on the first kill, not the second" || no "first proven kill not learned: count=${n:-none}"
r=$(PRES=0 run 0 1 0 "390" below 1)
[ ! -s "$W/data/.fs-learned" ] && ok "a drop because the cable was pulled teaches nothing" || no "an unplug was learned as a kill: $(cat "$W/data/.fs-learned")"

r=$(run 0 0 0 "390" below 1)
case "$r" in "rc=1 set=0 node=0 bad=no") ok "no fast-charge session: nothing is written";; *) no "no session: $r";; esac

r=$(OPT=off run 0 1 1 "390" below 1)
case "$r" in "rc=0 set=3 node=3 bad=no") ok "the throttle runs on every guard setting (test24)";; *) no "option off: $r";; esac

r=$(run 0 1 1 "390" above 1)
case "$r" in "rc=1 set=0 node=0 bad=no") ok "at or above the pause level: nothing is written";; *) no "above pause: $r";; esac

r=$(ROMW=5 run 0 1 1 "385" below 1)
case "$r" in "rc=0 set=3 node=3 bad=no") ok "a weaker phone level above recovery cannot undo active cooling";; *) no "ROM override during the wait: $r";; esac

r=$(ROMW=5 run 0 1 1 "370" below 1)
case "$r" in "rc=0 set=5 node=5 bad=no") ok "a weaker phone level at recovery is followed";; *) no "ROM recovery during the wait: $r";; esac

r=$(ROMW=0 run 0 1 1 "385" below 1)
case "$r" in "rc=0 set=3 node=3 bad=no") ok "the phone clearing cool_down to 0 mid-cycle is overridden back to 3";; *) no "ROM clear during the wait: $r";; esac

r=$(ROMW=1 run 0 1 1 "385" below 1)
case "$r" in "rc=0 set=3 node=1 bad=no") ok "a stronger level the phone sets mid-cycle is kept";; *) no "ROM stronger during the wait: $r";; esac

rel() {
  echo "$1" > "$W/cd"
  ( TMPDIR=$W; _cdthrN=$W/cd; _cdthrSet=$2; _cdthrT=380
    _wlog() { :; }
    eval "$FNS"
    _cdthr_release; echo "set=$_cdthrSet node=$(cat "$W/cd")" )
}
[ "$(rel 3 3)" = "set=0 node=0" ] && ok "release puts its own level back to 0" || no "release of own value: $(rel 3 3)"
[ "$(rel 5 3)" = "set=0 node=5" ] && ok "release leaves a value the phone changed meanwhile untouched" || no "release clobbered the phone's value: $(rel 5 3)"


why() { ( TMPDIR=$W; : > "$W/log"; _wlog() { echo "$*" >> "$W/log"; }
    dmesg() { printf '%s
' "$@" "[1.0] x VOOC_NOTIFY_ADAPTER_MODEL_FACTORY" "[2.0] x VOOC_NOTIFY_NORMAL_TEMP_FULL" "[2.1] x normal mode"; }
    eval "$FNS"; _cdthr_why ) ; cat "$W/log"; }
case "$(why)" in "fast charge ended (last fast-charge chip message: VOOC_NOTIFY_NORMAL_TEMP_FULL)") ok "RMX3370: the phone's own end of fast charge is named in the ledger";; *) no "end of fast charge not named: $(why)";; esac
grep -q '_cdthr_gone && { _cdthr_why;' "$AD" && ok "every place the throttle sees fast charge gone records why" || no "drop path does not call _cdthr_why"

ease() { echo 5 > "$W/cd"; rm -f "$W/data/.fs-learned"; [ -z "$1" ] || printf '2	%s
' "$1" > "$W/data/.fs-learned"
  ( TMPDIR=$W; dataDir=$W/data; _cdthrN=$W/cd; _cdthrSet=5; _cdthrEaseT=0
    _wlog() { :; }; present() { return 0; }; _cdthr_live() { return 0; }
    eval "$FNS"; _cdthr_release; echo "set=$_cdthrSet node=$(cat "$W/cd")" ); }
[ "$(ease)" = "set=7 node=7" ] && ok "the pack cooled: the throttle eases one step" || no "ease step: $(ease)"
[ "$(ease "cooldown throttle eased: cool_down <- 7")" = "set=5 node=5" ] && ok "RMX3370: an ease step that dropped fast charge twice before is not taken again" || no "learned ease step taken again: $(ease "cooldown throttle eased: cool_down <- 7")"

r=$(SET0=3 T0=385 ROMW=7 run 3 1 1 "385" below 1)
case "$r" in "rc=0 set=1 node=1 bad=no") ok "a warm plateau cannot hand cooling back to a weaker phone level";; *) no "warm follow 7: $r";; esac
r=$(LEARN="cooldown throttle eased: cool_down <- 7" SET0=3 T0=385 ROMW=7 run 3 1 1 "385" below 1)
case "$r" in "rc=0 set=1 node=1 bad=no") ok "RMX3370 screen-off: a level that ended fast charge before is never followed, ACC's level is restored";; *) no "followed a learned-unsafe level: $r";; esac

fin
