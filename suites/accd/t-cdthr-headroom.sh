#!/system/bin/sh

ID=t-cdthr-headroom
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
$(lift _hr_ma)
$(lift _hr_note)
$(lift _hr_mark)
$(lift _cdthr_room)
$(lift _cdthr_preset)
$(lift _hr_learn)
$(lift _cdthr_gone)
$(lift _cdthr_why)
$(lift _cdthr_release)
$(lift _cdthr_cycle)"
for fn in _hr_ma _hr_note _hr_mark _hr_learn _cdthr_room _cdthr_preset; do
  case "$FNS" in *"$fn() {"*) :;; *) no "accd.sh has no $fn"; fin; exit $?;; esac
done

W=${TMPDIR:-/data/local/tmp}/t-cdthr-hr.$$
mkdir -p "$W/data"
trap 'rm -rf "$W"' EXIT

learned() {
  rm -f "$W/data/.cdthr-ceiling" "$W/data/.cdthr-r" "$W/data/.cdthr-steps" "$W/data/.cdthr-preset" "$W/data/.fs-learned"
  [ -z "${CEIL:-}" ] || printf '%s\n' $CEIL > "$W/data/.cdthr-ceiling"
  [ -z "${RR:-}" ] || echo "$RR" > "$W/data/.cdthr-r"
  [ -z "${STEPS:-}" ] || printf '%s\n' "$STEPS" | tr ',' '\n' > "$W/data/.cdthr-steps"
  [ -z "${PRESET:-}" ] || : > "$W/data/.cdthr-preset"
  : > "$W/log"
}

ease() {
  learned; echo "$1" > "$W/cd"
  ( TMPDIR=$W; dataDir=$W/data; _cdthrN=$W/cd; _cdthrSet=$1; _cdthrOwned=true; _cdthrRestore=${RESTORE:-0}; _cdthrEaseT=0
    _wlog() { echo "$*" >> "$W/log"; }; present() { return 0; }; _cdthr_live() { return 0; }
    _cd_clock() { _cdNow=1000; }
    volt_now() { echo "$V"; }; current_now() { echo "-$I"; }; current_factor() { echo 1000; }
    eval "$FNS"; _cdthr_release; echo "set=$_cdthrSet node=$(cat "$W/cd")" )
}

r=$(V=4344 I=3000 ease 5)
[ "$r" = "set=7 node=7" ] && ok "no ceiling learned yet: the throttle eases as before" || no "unlearned phone changed behaviour: $r"

r=$(CEIL=4384 RR=140 STEPS="5 3000,7 3900" V=4344 I=3000 ease 5)
[ "$r" = "set=5 node=5" ] && ok "RMX3370 10-21 23:11:59: easing 5->7 at 4344 mV would cross the learned 4384 mV ceiling - held" || no "eased past the ceiling: $r"
grep -q "held at 5" "$W/log" && grep -q "4384" "$W/log" && ok "the hold names the level and the ceiling" || no "hold not explained: $(cat "$W/log")"

r=$(CEIL=4384 RR=140 STEPS="1 1500,3 2000" V=4150 I=1500 ease 1)
[ "$r" = "set=3 node=3" ] && ok "room below the ceiling: 1->3 at 4150 mV still eases" || no "blocked a safe ease: $r"

r=$(CEIL=4384 RR=140 V=4300 I=1500 ease 1)
[ "$r" = "set=1 node=1" ] && ok "unknown current at the next level is assumed 1000 mA more: 4300 mV held" || no "unknown step not treated conservatively: $r"
r=$(CEIL=4384 RR=140 V=4100 I=1500 ease 1)
[ "$r" = "set=3 node=3" ] && ok "unknown current at the next level, 4100 mV: room, eases" || no "unknown step over-blocked: $r"

r=$(CEIL=4384 V=4250 I=1500 ease 1)
[ "$r" = "set=1 node=1" ] && ok "no resistance learned yet: a conservative 150 mOhm is assumed" || no "unknown resistance: $r"

r=$(CEIL="4500 4384 4460" RR=140 STEPS="1 1500,3 2000" V=4320 I=1500 ease 1)
[ "$r" = "set=1 node=1" ] && ok "the lowest of the recent ceilings is the one obeyed" || no "ceiling choice: $r"

r=$(RESTORE=0 CEIL=4384 RR=140 STEPS="7 3900,0 4000" V=4380 I=3900 ease 7)
[ "$r" = "set=7 node=7" ] && ok "handing the last step back to the phone obeys the same headroom" || no "release to 0 crossed the ceiling: $r"

r=$(V=9999 I=3000 CEIL=4384 RR=140 ease 5)
[ "$r" = "set=7 node=7" ] && ok "unreadable voltage: old behaviour, no hold on a guess" || no "unreadable voltage: $r"

note() {
  ( TMPDIR=$W; dataDir=$W/data; _cdthrN=$W/cd
    _wlog() { echo "$*" >> "$W/log"; }
    current_factor() { echo 1000; }
    eval "$FNS"
    for s in $1; do
      IFS=: read -r t sv si l <<EOF
$s
EOF
      echo "$l" > "$W/cd"
      _cd_clock() { _cdNow=$t; }; volt_now() { echo "$sv"; }; current_now() { echo "-$si"; }
      case "$l" in m*) l=${l#m}; echo "$l" > "$W/cd"; _hr_note; _hr_mark ease;; *) _hr_note;; esac
    done
    e=${2:-}; [ -z "$e" ] || { _cd_clock() { _cdNow=$e; }; dmesg() { :; }; _cdthr_why; }
    : )
}

learned; note "100:4150:1500:1 106:4152:1500:1"
grep -qx "1 1500" "$W/data/.cdthr-steps" 2>/dev/null && ok "a level held for 5 s records its current" || no "step table: $(cat "$W/data/.cdthr-steps" 2>/dev/null)"

learned; note "100:4150:1500:1 101:4150:1500:m3 105:4220:2000:3"
r=$(cat "$W/data/.cdthr-r" 2>/dev/null)
[ "$r" = 140 ] && ok "resistance learned from ACC's own step: 70 mV / 500 mA = 140 mOhm" || no "resistance: '$r'"

learned; note "100:4344:3000:5 101:4344:3000:m7 104:4384:3011:7" 113
[ "$(cat "$W/data/.cdthr-ceiling" 2>/dev/null)" = 4384 ] && ok "fast charge ended 12 s after an ease: the peak since the ease is the ceiling" || no "ceiling not learned: $(cat "$W/data/.cdthr-ceiling" 2>/dev/null)"

learned; note "100:4344:3000:5 101:4344:3000:m7 104:4384:3011:7" 200
[ ! -s "$W/data/.cdthr-ceiling" ] && ok "an end long after the last ease teaches nothing" || no "learned from an unrelated end: $(cat "$W/data/.cdthr-ceiling")"

CEIL="4400 4390 4380" learned; note "100:4344:3000:5 101:4344:3000:m7 104:4370:3011:7" 113
[ "$(tr '\n' ' ' < "$W/data/.cdthr-ceiling")" = "4390 4380 4370 " ] && ok "only the last three ceilings are kept" || no "ceiling list: $(tr '\n' ' ' < "$W/data/.cdthr-ceiling")"

learned; note "100:4300:4000:0 106:4300:4000:0 200:4400:1400:0 206:4400:1400:0"
[ "$(cat "$W/data/.cdthr-steps" 2>/dev/null)" = "0 4000" ] && ok "a level keeps the highest current seen: the chip's own taper at high charge cannot shrink it" || no "step table shrank: $(cat "$W/data/.cdthr-steps" 2>/dev/null)"

relmark() {
  learned; echo 7 > "$W/cd"
  ( TMPDIR=$W; dataDir=$W/data; _cdthrN=$W/cd; _cdthrSet=7; _cdthrOwned=true; _cdthrRestore=0; _cdthrEaseT=0
    _hrV=4380; _hrI=3900
    _wlog() { echo "$*" >> "$W/log"; }; present() { return 0; }; _cdthr_live() { return 0; }; dmesg() { :; }
    _cd_clock() { _cdNow=1000; }
    eval "$FNS"; _cdthr_release
    _cd_clock() { _cdNow=1010; }; _cdthr_why; : )
  cat "$W/data/.cdthr-ceiling" 2>/dev/null
}
[ "$(relmark)" = 4380 ] && ok "RMX3370 10-05/10-06: handing the throttle back to the phone counts as an ease, so a trip right after it is learned" || no "release to the phone not learned: $(relmark)"
grep -A40 '^  _fs_watch() {' "$AD" | grep -q '_hr_learn' && ok "the generic drop detector also learns the ceiling" || no "_fs_watch never learns"

follow() {
  learned; echo 3 > "$W/cd"
  ( TMPDIR=$W; dataDir=$W/data; _cdthrN=$W/cd; _cdthrSet=3; _cdthrT=370; _cdthrOwned=true
    eval 'temperature=(38 42 37 55)' 2>/dev/null || :
    eval 'cooldownRatio=(3 0)' 2>/dev/null || :
    temp_now() { echo 370; }; _lt_pause_cap() { return 0; }; present() { return 0; }
    _wlog() { echo "$*" >> "$W/log"; }; flight_rec() { :; }; _fs_watch() { :; }; _cd_check() { :; }
    _cd_clock() { _cdNow=1000; }
    volt_now() { echo "$V"; }; current_now() { echo "-$I"; }; current_factor() { echo 1000; }
    sleep() { echo 7 > "$W/cd"; }
    eval "$FNS"
    _cdthr_live() { return 0; }
    _cdthr_cycle; echo "set=$_cdthrSet node=$(cat "$W/cd")" )
}
r=$(CEIL=4384 RR=140 STEPS="3 2000,7 3900" V=4250 I=2000 follow)
[ "$r" = "set=3 node=3" ] && ok "a weaker level the phone sets at recovery is not followed past the ceiling" || no "followed the phone past the ceiling: $r"
r=$(V=4250 I=2000 follow)
[ "$r" = "set=7 node=7" ] && ok "no ceiling learned: the phone's recovery level is followed as before" || no "following changed on an unlearned phone: $r"

preset() {
  learned; echo "$1" > "$W/cd"; [ -z "${LEARNP:-}" ] || printf '2\t%s\n' "$LEARNP" > "$W/data/.fs-learned"
  ( TMPDIR=$W; dataDir=$W/data; _cdthrN=$W/cd; _cdthrSet=0; _cdthrOwned=false; _cdthrRestore=0
    _wlog() { echo "$*" >> "$W/log"; }
    volt_now() { echo "$V"; }
    eval "$FNS"; _cdthr_preset; echo "set=$_cdthrSet node=$(cat "$W/cd") owned=$_cdthrOwned restore=$_cdthrRestore" )
}
r=$(CEIL=4384 RR=140 STEPS="1 1500,3 2000,5 3000,0 4000" V=3900 preset 0)
[ "$r" = "set=0 node=0 owned=false restore=0" ] && ok "plug-time preset is off unless opted in" || no "preset ran without opt-in: $r"
r=$(PRESET=1 CEIL=4384 RR=140 STEPS="1 1500,3 2000,5 3000,0 4000" V=3900 preset 0)
[ "$r" = "set=5 node=5 owned=true restore=0" ] && ok "opted in at 3900 mV: the weakest level that fits under the ceiling (5) is set before the plug" || no "preset choice: $r"
r=$(PRESET=1 CEIL=4384 RR=140 STEPS="1 1500,3 2000,5 3000,0 4000" V=4250 preset 0)
[ "$r" = "set=1 node=1 owned=true restore=0" ] && ok "no level fits: the strongest known level is used" || no "preset fallback: $r"
r=$(PRESET=1 RR=140 STEPS="1 1500,3 2000" V=3900 preset 0)
[ "$r" = "set=0 node=0 owned=false restore=0" ] && ok "nothing learned yet: the preset does nothing" || no "preset without a ceiling: $r"
r=$(PRESET=1 CEIL=4384 RR=140 STEPS="1 1500,3 2000,5 3000,0 4000" V=3900 preset 1)
[ "$r" = "set=0 node=1 owned=false restore=0" ] && ok "a stronger level already set by the phone is left alone" || no "preset weakened the phone's level: $r"
r=$(LEARNP="cooldown throttle: cool_down <- 5" PRESET=1 CEIL=4384 RR=140 STEPS="1 1500,3 2000,5 3000,0 4000" V=3900 preset 0)
[ "$r" = "set=0 node=0 owned=false restore=0" ] && ok "RMX3370: the preset never writes a level that ended fast charge before" || no "preset wrote a learned-unsafe level: $r"

grep -q '_cdthr_preset' "$AD" && [ "$(grep -c '_cdthr_preset' "$AD")" -ge 3 ] && ok "the preset is wired into the unplug and plug paths" || no "preset never called"

fin
