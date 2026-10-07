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
FNS="$(lift _cdthr_rank)
$(lift _fs_unsafe)
$(lift _cdthr_gone)
$(lift _cdthr_lock)
$(lift _cdthr_unlock)
$(lift _cdthr_release)
$(lift _cdthr_cycle)"
case "$FNS" in *_cdthr_cycle*cool_down*) :;; *) no "could not lift the throttle functions - no verdict"; fin; exit $?;; esac
grep -q '_cdthr_cycle; then continue; fi' "$AD" && ok "the cooldown loop tries the throttle before the switch cycle" || no "the cooldown loop never calls the throttle"
grep -q '\.cdthr-bad' "$AD" && grep -q 'rm -f $TMPDIR/.hvcontract $TMPDIR/.cdthr-bad' "$AD" \
  && ok "the per-plug fallback marker is cleared on unplug" || no "the fallback marker is never cleared on unplug"

W=${TMPDIR:-/data/local/tmp}/t-cdthr.$$
mkdir -p "$W/data"
chmod() { echo "$1" > "$W/mode"; }
stat() { cat "$W/mode"; }
trap 'rm -rf "$W"' EXIT

run() {
  _node0=$1; _live=$2; _livepost=$3; _temps=$4; _pause=$5; _cycles=$6
  chmod 644 "$W/cd" 2>/dev/null; rm -f "$W/.cdthr-mode"
  echo "$_node0" > "$W/cd"; rm -f "$W/bad" "$W/log" "$W/.cdthr-bad"
  if [ -n "${NOLOCK:-}" ]; then : > "$W/data/.cdthr-nolock"; else rm -f "$W/data/.cdthr-nolock"; fi
  if [ "${OPT:-on}" = on ]; then : > "$W/.fcguard-off"; else rm -f "$W/.fcguard-off"; fi
  (
    TMPDIR=$W; dataDir=$W/data; _cdthrN=$W/cd; _cdthrSet=${SET0:-0}; _cdthrT=${T0:-}
    eval 'temperature=(38 42 37 55)' 2>/dev/null || :
    eval 'cooldownRatio=(3 0)' 2>/dev/null || :
    _n=0
    temp_now() { set -- $_temps; shift $_n 2>/dev/null; echo "${1:-380}"; }
    _lt_pause_cap() { [ "$_pause" = below ]; }
    present() { return 0; }
    _wlog() { echo "$*" >> "$W/log"; }
    flight_rec() { :; }; _fs_watch() { :; }
    sleep() { [ -z "${ROMW:-}" ] || [ "$(cat "$W/mode")" = 0444 ] || echo "$ROMW" > "$W/cd"; }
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
case "$r" in "rc=0 set=0 node=1 bad=no") ok "a stronger throttle set by the phone (1) is never weakened";; *) no "engine coexistence: $r";; esac

r=$(run 0 1 0 "390" below 1)
case "$r" in "rc=1 set=0 node=0 bad=yes") ok "if fast charge drops after the write, it is released and the plug falls back to the switch cycle";; *) no "fallback: $r";; esac

r=$(run 0 0 0 "390" below 1)
case "$r" in "rc=1 set=0 node=0 bad=no") ok "no fast-charge session: nothing is written";; *) no "no session: $r";; esac

r=$(OPT=off run 0 1 1 "390" below 1)
case "$r" in "rc=0 set=3 node=3 bad=no") ok "the throttle runs on every guard setting (test24)";; *) no "option off: $r";; esac

r=$(run 0 1 1 "390" above 1)
case "$r" in "rc=1 set=0 node=0 bad=no") ok "at or above the pause level: nothing is written";; *) no "above pause: $r";; esac

r=$(NOLOCK=1 ROMW=5 run 0 1 1 "385" below 1)
case "$r" in "rc=0 set=5 node=5 bad=no") ok "a weaker level the phone sets while the pack is not heating is followed (test24, lock off)";; *) no "ROM override during the wait: $r";; esac

r=$(NOLOCK=1 ROMW=0 run 0 1 1 "385" below 1)
case "$r" in "rc=0 set=3 node=3 bad=no") ok "the phone clearing cool_down to 0 mid-cycle is overridden back to 3";; *) no "ROM clear during the wait: $r";; esac

r=$(NOLOCK=1 ROMW=1 run 0 1 1 "385" below 1)
case "$r" in "rc=0 set=3 node=1 bad=no") ok "a stronger level the phone sets mid-cycle is kept";; *) no "ROM stronger during the wait: $r";; esac

rel() {
  echo "$1" > "$W/cd"
  ( TMPDIR=$W; _cdthrN=$W/cd; _cdthrSet=$2; _cdthrT=380
    _wlog() { :; }
    eval "$FNS"
    _cdthr_release; echo "set=$_cdthrSet node=$(cat "$W/cd")" )
}
chmod 644 "$W/cd"; [ "$(rel 3 3)" = "set=0 node=0" ] && ok "release puts its own level back to 0" || no "release of own value: $(rel 3 3)"
chmod 644 "$W/cd"; [ "$(rel 5 3)" = "set=0 node=5" ] && ok "release leaves a value the phone changed meanwhile untouched" || no "release clobbered the phone's value: $(rel 5 3)"

md() { cat "$W/mode"; }
relnow() { ( TMPDIR=$W; dataDir=$W/data; _cdthrN=$W/cd; _cdthrSet=${1:-3}; _cdthrT=380
    _wlog() { :; }; present() { return 1; }; _cdthr_live() { return 1; }
    eval "$FNS"; _cdthr_release now ) >/dev/null 2>&1; }

r=$(run 0 1 1 "385" below 1)
[ "$(md)" = 0444 ] && [ "$(cat "$W/.cdthr-mode" 2>/dev/null)" = "644 $W/cd" ]   && ok "while ACC holds a level, cool_down is read-only to the phone and its mode is saved" || no "no read-only lock while throttling (mode $(md), saved '$(cat "$W/.cdthr-mode" 2>/dev/null)')"
relnow 3
[ "$(md)" = 644 ] && [ ! -f "$W/.cdthr-mode" ] && ok "release hands the node back with its own mode" || no "release left mode $(md)"

r=$(NOLOCK=1 run 0 1 1 "385" below 1)
[ "$(md)" = 644 ] && ok ".cdthr-nolock keeps the old poll-and-restore behaviour" || no ".cdthr-nolock ignored (mode $(md))"

r=$(run 0 1 0 "390" below 1)
[ "$(md)" = 644 ] && [ ! -f "$W/.cdthr-mode" ] && ok "fast charge dropped after the write: lock removed with the throttle" || no "drop left the node locked (mode $(md))"

chmod 644 "$W/cd"; echo 3 > "$W/cd"; chmod 0444 "$W/cd"; echo "644 $W/cd" > "$W/.cdthr-mode"; relnow 0
[ "$(md)" = 644 ] && [ ! -f "$W/.cdthr-mode" ] && ok "a lock left by a killed daemon is undone on the next release pass" || no "leftover lock kept (mode $(md))"

r=$(ROMW=0 run 0 1 1 "385" below 1)
case "$r" in "rc=0 set=3 node=3 bad=no") ! grep -q "phone set" "$W/log" 2>/dev/null && ok "RMX3370 screen-off: the phone's cool_down 0 never lands while ACC holds 3";; *) no "screen-off clear got through the lock: $r";; esac

fin
