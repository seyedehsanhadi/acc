#!/system/bin/sh

ID=t-native-standby-latch
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ]; }

execDir=${execDir:-/data/adb/vr25/acc}
AD=${AD:-$execDir/accd.sh}
[ -f "$AD" ] || { no "missing $AD"; fin; exit $?; }

lift() { awk -v f="  $1() {" '$0 == f {p=1} p {print} p && $0 == "  }" {exit}' "$AD"; }
FN_STUCK=$(lift _native_standby_stuck)
FN_UNLATCH=$(lift native_unlatch)
case "$FN_STUCK" in *msc_chg*) :;; *) no "could not lift _native_standby_stuck - no verdict"; fin; exit $?;; esac
case "$FN_UNLATCH" in *_native_standby_stuck*) :;; *) no "native_unlatch does not call _native_standby_stuck"; fin; exit $?;; esac

W=${TMPDIR:-/data/local/tmp}/t-nss.$$
mkdir -p "$W/gv/MSC_CHG_DISABLE" "$W/gv/CHARGER_MODE"
trap 'rm -rf "$W"' EXIT

votes() {
  printf 'MSC_CHG_DISABLE: msc_chg en=%s val=%s #votes=11 \nMSC_CHG_DISABLE: msc_pwr_disable en=0 val=0 #votes=6 \nMSC_CHG_DISABLE: current=msc_chg v=%s \n' "$1" "$1" "$1" > "$W/gv/MSC_CHG_DISABLE/status"
  printf 'CHARGER_MODE: TCPCI en=1 val=48 #votes=9 \nCHARGER_MODE: PSP_DISABLE en=1 val=16 #votes=11 \nCHARGER_MODE: current=PSP_DISABLE v=%s d=16 \n' "$2" > "$W/gv/CHARGER_MODE/status"
}

stuck() {
  (
    ACC_GV_DIR=$W/gv; _nssOk=
    msc_fcc_init() { return 1; }
    eval "$FN_STUCK"
    _native_standby_stuck && echo yes || echo no
  )
}

votes 1 0
[ "$(stuck)" = yes ] && ok "msc_chg en=1 with the PMIC off is detected" || no "the stuck standby state was not detected"
votes 0 4
[ "$(stuck)" = no ] && ok "healthy bypass (en=0, mode 4) is left alone" || no "healthy bypass was reported as stuck"
votes 1 4
[ "$(stuck)" = no ] && ok "vote up but buck on (mode 4) is left alone" || no "a vote with the buck on was reported as stuck"
votes 0 0
[ "$(stuck)" = no ] && ok "PMIC off with the vote clear (unplugged standby) is left alone" || no "ordinary standby was reported as stuck"
rm -f "$W/gv/MSC_CHG_DISABLE/status"
[ "$(stuck)" = no ] && ok "no gvotables (non-Tensor phone) is a no-op" || no "missing gvotables were reported as stuck"

run() {
  _on=$1; _le=$2; _hot=$3; _n=$4
  : > "$W/stop"; : > "$W/start"; : > "$W/log"
  (
    ACC_GV_DIR=$W/gv; _nssOk=; _nssTries=0
    gcsl=$W/stop; gcst=$W/start
    eval 'loopDelay=(3 9)' 2>/dev/null || :
    freshPlugOnline=false; _ntHot=$_hot; _nvHeld=0
    online() { [ "$_on" = 1 ]; }
    _le_pause_cap() { [ "$_le" = 1 ]; }
    _lt_pause_cap() { return 1; }
    _le_resume_cap() { return 1; }
    _temp_hold() { return 1; }
    read_status() { echo Charging; }
    msc_fcc_init() { return 1; }
    sleep() { :; }
    _wlog() { :; }
    sync_native_limit() { echo sync >> "$W/log"; }
    eval "$FN_STUCK"
    eval "$FN_UNLATCH"
    i=0; while [ $i -lt $_n ]; do native_unlatch; i=$((i + 1)); done
    echo "tries=$_nssTries" >> "$W/log"
  )
  printf '%s/%s %s' "$(cat "$W/stop")" "$(cat "$W/start")" "$(tr '\n' ' ' < "$W/log")"
}

votes 1 0
r=$(run 1 1 0 1)
case "$r" in "100/99 sync tries=1 ") ok "stuck at the limit: stop=100, start=99, then the limit is restored";; *) no "stuck at the limit did not re-arm cleanly: $r";; esac

r=$(run 1 1 0 5)
case "$r" in *"tries=3 "*) ok "a re-arm that does not take is tried 3 times per plug, then left alone";; *) no "re-arm budget not enforced: $r";; esac

r=$(run 1 0 0 1)
case "$r" in "/ tries=0 ") ok "above the pause level nothing is written (the firmware drains to the limit by design)";; *) no "re-armed above the pause level: $r";; esac

r=$(run 1 1 1 1)
case "$r" in "/ tries=0 ") ok "a thermal hold blocks the re-arm";; *) no "re-armed during a thermal hold: $r";; esac

r=$(run 0 1 0 1)
case "$r" in "/ tries=0 ") ok "unplugged: nothing written and the budget resets";; *) no "acted while unplugged: $r";; esac

votes 0 4
r=$(run 1 1 0 1)
case "$r" in "/ tries=0 ") ok "healthy bypass at the limit: nothing written";; *) no "healthy bypass was re-armed: $r";; esac

fin
