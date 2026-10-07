#!/system/bin/sh
ID=t-restart-keeps-caps
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }

ARM=${ARM:-${execDir:-/data/adb/vr25/acc}}
W=${W:-/data/local/tmp/t-restart-caps}
rm -rf $W; mkdir -p $W/t $W/d/logs
FN=$(sed -n '/^  exxit() {/,/^  }/p' "$ARM/accd.sh")
[ -n "$FN" ] || { no "could not lift exxit"; fin; }

run() {
  ( TMPDIR=$W/t; dataDir=$W/d; execDir=$W; config=$W/cfg; persistLog=false; exitCode_=
    echo x=1 > $W/cfg
    _ge_pause_cap(){ false; }; _temp_hold(){ false; }
    apply_on_plug(){ echo "restore:$1" >> $W/out; }; enable_charging(){ echo enable >> $W/out; }
    print(){ :; }; notif(){ :; }; dsys_batt(){ :; }
    eval "$FN"
    exxit 0 ) >/dev/null 2>&1
  tr '\n' ' ' < $W/out
}

: > $W/out; rm -f $W/t/.handover
r=$(run)
case "$r" in *restore:default*enable*) ok "a real stop releases ACC's caps and re-enables charging";; *) no "stop: $r";; esac

: > $W/out; touch $W/t/.handover
r=$(run)
case "$r" in *restore:*) no "restart released the caps for the gap before the new daemon: $r";; *enable*) ok "restart (handover) keeps the caps, still re-enables charging";; *) no "handover: $r";; esac

grep -q 'rm -f $TMPDIR/.handover' "$ARM/accd.sh" && ok "the new daemon clears the handover marker" || no "handover marker never cleared"
for f in service.sh acc.sh acca.sh; do
  awk '/\.handover/{h=NR} /release-lock\.sh/{if(h && NR-h<=2) f=1} END{exit !f}' "$ARM/$f" && ok "$f marks a handover before it kills the daemon" || no "$f kills without a handover marker"
done
fin
