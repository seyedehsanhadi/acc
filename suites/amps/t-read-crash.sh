#!/system/bin/sh
# moto g86 5G (nice, mt6878): every scan restarted the phone while LAYER S2 was only READING the
# charger folders. The gate before it had just written current_cmd "0 0" and en_power_path 1 (both
# already at those values); jrn_end deleted the in-flight journal without a sync, the reset brought
# it back, and the next scan blacklisted a write that had finished. Blocking it only moved the blame
# to the other node, ACC lost its own switch, and the read that really reset the phone ran again.
#
# NO HARDWARE. sync() snapshots the state folder; a reset puts the last snapshot back.
ID=t-read-crash
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
execDir=${execDir:-/data/adb/vr25/acc}
AMPS=${AMPS:-$execDir/amps.sh}
AWKF=${AWKF:-${0%/*}/../xf.awk}
[ -f "$AMPS" ] || { echo "$ID: amps not found (set AMPS=)"; exit 1; }
W=${W:-${TMPDIR:-/data/local/tmp}/t-read-crash.$$}
rm -rf "$W"; mkdir -p "$W" || exit 2
trap 'rm -rf "$W"' EXIT
tr -d '\r' < "$AMPS" > "$W/amps.sh"
for fn in boot_abnormal lyr_mark lyr_danger bl_in bl_has bl_add jrn_begin jrn_end survivor_check state_dump rdd_has; do
  eval "$(awk -v fn=$fn -f "$AWKF" "$W/amps.sh")"
done
eval "$(grep -E '^(DANGER_RE|DIFF_DENY)=' "$W/amps.sh")"
command -v survivor_check >/dev/null 2>&1 && command -v state_dump >/dev/null 2>&1 || { echo "$ID: could not lift functions"; exit 1; }

AMPSD=$W/st; BLF=$AMPSD/.acc-compat-blacklist; JRN=$AMPSD/.acc-compat-inflight; RCT=$AMPSD/.acc-compat-recent
LYR=$AMPSD/.acc-compat-layer; DLY=$AMPSD/.acc-compat-danger; PBL=$AMPSD/.probe-blacklist
RDM=$AMPSD/.acc-compat-reading; DRD=$AMPSD/.acc-compat-readdeny
_BLTAB=$(printf '\t'); _BLCR=$(printf '\r')
DENY_RE="$DANGER_RE"; HAVE_TO=0; TO=5; BK=$W/bk
CC=$W/proc/mtk_battery_cmd/current_cmd; EP=$W/proc/mtk_battery_cmd/en_power_path
DDIRS_ALL="$W/psy $W/proc/mtk_battery_cmd $W/plat/charger"
bootid(){ cat $W/bootid; }
getprop(){ echo "$REASON"; }
log(){ printf '%s\n' "$*" >> $W/log; }
mtk_current_flag(){ return 1; }
ex(){ [ -e "$1" ]; }; rd(){ cat "$1" 2>/dev/null; }
now(){ echo 100; }; san(){ echo "$1"; }
rd1(){ [ -e $W/dead ] && return 0; case "$1" in "$KILLER") : > $W/dead; return 0;; esac; cat "$1" 2>/dev/null; }
sync(){ [ -e $W/dead ] && return 0; rm -rf $W/durable; cp -a $AMPSD $W/durable; }
w(){ bl_has "$1" && return 1; jrn_begin "$1" "$2"; [ -e $W/dead ] || echo "$2" > "$1"; [ "${HANGW:-}" = "$1" ] && : > $W/dead; jrn_end "$1" "$2"; }
reset_phone(){ rm -rf $AMPSD; cp -a $W/durable $AMPSD; rm -f $W/dead; echo "boot-$(( $(cat $W/n) + 1 ))" > $W/bootid; echo $(( $(cat $W/n) + 1 )) > $W/n; }
fresh(){
  rm -rf $AMPSD $W/durable $W/proc $W/psy $W/plat $BK $W/dead $W/log; mkdir -p $AMPSD $BK $W/proc/mtk_battery_cmd $W/psy/battery $W/plat/charger
  echo "0 0" > $CC; echo 1 > $EP; echo 1 > $W/psy/battery/input_suspend; echo 9 > $W/plat/charger/pe_state; echo 3 > $W/plat/charger/vbat_mon
  echo 1 > $W/n; echo boot-1 > $W/bootid; sync
}
scan(){
  survivor_check
  lyr_mark S2
  w $CC "0 0"; w $EP 1
  state_dump $BK/s.tsv
  if [ -e $W/dead ]; then reset_phone; echo crash; else rm -f "$LYR"; echo done; fi
}
bl(){ [ -s $BLF ] && cut -f1 $BLF | sed "s#$W##" | tr '\n' ' '; }
rdd(){ [ -s $DRD ] && cut -f1 $DRD | sed "s#$W##" | tr '\n' ' '; }

REASON=reboot; KILLER=$W/plat/charger/vbat_mon; fresh
r1=$(scan); r2=$(scan); r3=$(scan); r4=$(scan)
got="$r1 $r2 $r3 $r4 | bl=[$(bl)] deny=[$(rdd)]"
echo "  info  reads reset the phone: $got"
case "$r2 $r3 $r4" in *crash*crash*crash*) no "every scan restarts the phone again: $got";; *) ok "the read that reset the phone is not repeated: $got";; esac
[ -z "$(bl)" ] && ok "no finished write is blacklisted for a read crash" || no "a finished write was blamed: bl=[$(bl)]"
[ "$(rdd)" = "/plat/charger " ] && ok "the folder being read is the one recorded" || no "read deny list is [$(rdd)]"
grep -q "/plat/charger" $BK/s.tsv && no "the recorded folder is still read" || ok "later dumps skip the recorded folder"
grep -q "/psy/battery/input_suspend" $BK/s.tsv && ok "the other folders are still read" || no "other folders lost"

fresh; KILLER=none; HANGW=$EP; r=$(scan); HANGW=; r2=$(scan)
[ "$r $r2" = "crash done" ] && [ "$(bl)" = "/proc/mtk_battery_cmd/en_power_path " ] && [ -z "$(rdd)" ] \
  && ok "a reset inside a write still blames that write" || no "write in flight: $r $r2 bl=[$(bl)] deny=[$(rdd)]"
r=$(scan); [ "$(bl)" = "/proc/mtk_battery_cmd/en_power_path " ] && ok "the blamed write stays blocked on the next scan" || no "blame lost: [$(bl)]"
KILLER=$W/plat/charger/vbat_mon

fresh; KILLER=$W/plat/charger/vbat_mon
survivor_check; lyr_mark S2; w $CC "0 0"; printf '%s\t%s\n' "$W/plat/charger" boot-1 > $RDM; sync
rm -f $RDM; w $CC "0 1"; : > $W/dead; reset_phone; REASON=hang_detect; survivor_check; REASON=reboot
[ "$(bl)" = "/proc/mtk_battery_cmd/current_cmd " ] && [ -z "$(rdd)" ] \
  && ok "a write after the read still owns the reset (hang_detect)" || no "write after read: bl=[$(bl)] deny=[$(rdd)]"

fresh; KILLER=$W/plat/charger/vbat_mon; printf '%s\t%s\n' "$W/psy" when > $DRD; sync
survivor_check; lyr_mark 4; w $CC "0 1"; state_dump $BK/h.tsv held; reset_phone; REASON=reboot; survivor_check
[ "$(bl)" = "/proc/mtk_battery_cmd/current_cmd " ] && [ "$(rdd)" = "/psy " ] \
  && ok "a reset while a switch is engaged still blames the switch, not the folder" || no "engaged dump: bl=[$(bl)] deny=[$(rdd)]"
grep -q "/psy/" $BK/h.tsv && no "an engaged dump read a folder on the deny list" || ok "an engaged dump also skips folders on the deny list"

fresh; KILLER=none; survivor_check; lyr_mark S2; state_dump $BK/u.tsv; : > $W/dead; reset_phone; survivor_check
[ -z "$(rdd)" ] && ok "a reset in a wait after a finished snapshot records no folder" || no "stale read marker: deny=[$(rdd)]"
KILLER=$W/plat/charger/vbat_mon

fresh; printf '%s\t%s\n' "$W/plat/charger" boot-1 > $RDM; survivor_check
[ -z "$(rdd)" ] && [ ! -e $RDM ] && ok "a marker left in the same boot (scan killed) records nothing" || no "same-boot marker: deny=[$(rdd)]"

fresh; KILLER=none; r=$(scan); r=$(scan)
[ -z "$(rdd)" ] && [ -z "$(bl)" ] && [ ! -e $RDM ] && ok "clean scans record nothing" || no "clean scan left deny=[$(rdd)] bl=[$(bl)]"

grep -q 'rm -f "$LYR" "$RDM"' "$W/amps.sh" && ok "restore() clears the read marker" || no "restore() leaves the read marker"
_cl=$(sed -n '/^    clear)/,/;;/p' "$W/amps.sh")
printf '%s\n' "$_cl" | grep -q '"$DRD"' && ok "--blacklist clear also clears the read list" || no "--blacklist clear keeps the read list"
grep -q '        read:\*)' "$W/amps.sh" && ok "--blacklist rm read:<folder> exists" || no "no way to allow a folder again"
grep -qF 'rm -f "$AMPSD/.bl-released-${2##*/}"' "$W/amps.sh" && printf '%s\n' "$_cl" | grep -qF '"$AMPSD"/.bl-released-*' \
  && ok "unblocking a switch also forgets ACC's one-time release marker" || no "a stale release marker would skip the release if the switch is blocked again"
echo "$ID: $P passed, $F failed"
[ "$F" = 0 ]
