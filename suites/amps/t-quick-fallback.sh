#!/system/bin/sh
# t-quick-fallback - three verdicts a Quick scan got wrong on a phone where Deep found the switch.
#
# FIELD (Xiaomi lancelot, mt6768 + smb1351, AMPS 7.3.3, 2026-10-05):
#   Quick deferred battery/input_suspend as an input-cut on a "USB_PD" port, current_cmd held 15 s,
#   the finalist stress test then discarded current_cmd and the scan ended "Best switch: none" with
#   the deferred switch never tested. Deep tested input_suspend and confirmed it.
#   current_cmd was discarded as REARM on "firmware overrode 12/12, charging leaked 0/12": the read
#   back never matched the written string, while charging never resumed once.
#   The CHARGER box read usb/current_max=500000 from a usb supply with online=0 while the battery
#   took 2927 mA through ac, and printed CONTRACT COLLAPSED.
#
# Fixture only: no hardware writes.

ID=t-quick-fallback
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }

for _ac in "${AMPS:-}" ./amps.sh /data/adb/vr25/acc/acc-compat.sh /data/adb/vr25/acc-data/backup/acc-compat.sh /data/local/tmp/amps.sh; do
  [ -n "$_ac" ] && [ -f "$_ac" ] && { AMPS=$_ac; break; }
done
[ -f "${AMPS:-}" ] || { no "amps not found (set AMPS=)"; fin; }
W=/data/local/tmp/t-quick-fallback; [ -d /data/local/tmp ] || W=${TMPDIR:-/tmp}/t-quick-fallback
rm -rf "$W"; mkdir -p "$W"

eval "$(sed -n '/^fstress_verdict(){/,/^fstress_thermal(){/{ /^fstress_thermal(){/!p; }' "$AMPS")"
[ "$(fstress_verdict 12 12 0 bypass 0 held)" = CLEAN ] \
  && ok "rewritten every poll but held hands-off with zero leaks: usable, the daemon re-applies it" \
  || no "zero leaks and a held hands-off window still discarded: $(fstress_verdict 12 12 0 bypass 0 held)"
[ "$(fstress_verdict 12 12 0 bypass 0 leaked)" = REARM ] \
  && ok "rewritten and charging came back hands-off: REARM" || no "a hands-off leak was not REARM"
[ "$(fstress_verdict 12 12 0 bypass 0)" = REARM ] \
  && ok "no hands-off measurement: the read-back alone still means REARM" || no "unmeasured override passed"
[ "$(fstress_verdict 12 12 0 bypass 6 held)" = LEAK ] \
  && ok "a hammer leak is a LEAK whatever the hands-off window said" || no "hammer leak masked"

PSY=$W/ps; mkdir -p $PSY/battery $PSY/ac $PSY/usb
echo Charging > $PSY/battery/status; echo -2927000 > $PSY/battery/current_now
echo 4292000 > $PSY/battery/voltage_now; echo 3000000 > $PSY/battery/constant_charge_current_max
echo Battery > $PSY/battery/type; echo 1 > $PSY/ac/online; echo Mains > $PSY/ac/type
echo 0 > $PSY/usb/online; echo 0 > $PSY/usb/present; echo USB_PD > $PSY/usb/type
echo 500000 > $PSY/usb/current_max; echo 6027000 > $PSY/usb/voltage_now
CORE="$(sed -n '/^node_unit(){/,/^}/p' "$AMPS"; grep -E '^(rd|read1|san|abs|rd_current|rd_ma|voltage_mv|voltage_uv|power_mw)\(\)' "$AMPS")"
BLOCK=$(sed -n '/^_csr()/,/^log "+===/p' "$AMPS" | sed '$d')
OUT=$( ( BATT="$PSY/battery"; CURF="$BATT/current_now"; HAVE_TO=0; STUCKS=
         eval "$CORE"; CUR_UNIT="$(node_unit "$CURF")"
         chg_now(){ echo 1; }; log(){ printf '%s\n' "$*"; }
         eval "$BLOCK" ) 2>&1 )
case "$OUT" in
  *"CONTRACT COLLAPSED"*) no "an offline usb supply's 500 mA default declared a collapse under a measured 2927 mA";;
  *) ok "no collapse claimed from an offline supply while 2927 mA flows";;
esac
case "$OUT" in *"Imax=500mA"*) no "input ceiling taken from the offline usb supply";; *) ok "input ceiling not taken from the offline usb supply";; esac

eval "$(sed -n '/^settle_reco(){/,/^}/p' "$AMPS")"
command -v settle_reco >/dev/null 2>&1 || { no "amps.sh has no settle_reco"; fin; }
log(){ :; }; FS_DEMOTED=0; RECO_LATCH=0; DEFERRED_DONE=0
printf '/x/input_suspend\t0\t1\n' > $W/deferred; BK=$W
compute_reco(){ RECO_LBL=; RECO_CLS=; SUGGEST=
  if [ -n "$BYPASS" ]; then RECO_LBL=${BYPASS#"|"}; RECO_CLS=bypass; SUGGEST="$RECO_LBL"
  elif [ -n "$DRAIN" ]; then RECO_LBL=${DRAIN#"|"}; RECO_CLS=drain; SUGGEST="$RECO_LBL"; fi; }
finalist_stress(){ case "$1" in mtk*) BYPASS=; return 1;; *) return 0;; esac; }
run_deferred(){ DEFERRED_DONE=1; DRAIN="|/x/input_suspend"; }
BYPASS="|mtk-current_cmd"; DRAIN=; compute_reco
settle_reco
[ "$RECO_LBL" = /x/input_suspend ] \
  && ok "the stress test discarded the only finalist: the deferred input-cut was tested and picked" \
  || no "deferred switch never reached after the discard (pick: '${RECO_LBL:-none}')"

fin
