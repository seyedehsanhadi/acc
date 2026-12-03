#!/system/bin/sh
# A switch write that makes the charger go away must be blamed on that switch, not on the user.
# LG V60 on a Qi pad (AMPS 7.3.15): writing wireless/charging_enabled=0 made the receiver end the
# power transfer, the next gate saw "charger OFFLINE", waited 30 s, declared "charger unplugged
# mid-run" and skipped every remaining live test, then still printed "tested 19" and IDLE_MODE=no.
ID=t-link-drop
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }
A=${AMPS:-${0%/*}/../../amps.sh}
[ -f "$A" ] || { no "amps.sh not found"; fin; }
W=$(mktemp -d "${TMPDIR_T:-${TMPDIR:-/data/local/tmp}}/linkdrop.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
SRC=$(tr -d '\r' < "$A")

g=$(printf '%s\n' "$SRC" | awk '/^gate\(\)\{/{p=1} p{print} p && /^\}/{exit}')
[ -n "$g" ] && ok "gate() extracted" || { no "gate() not found"; fin; }
eval "$g"
BK=$W/bk; mkdir -p "$BK"
log(){ echo "$*" >> "$W/log"; }
warn(){ echo "WARN $*" >> "$W/log"; }
sleep(){ :; }
reset_native_verify(){ return 0; }
med_cur(){ echo 1000000; }
abs(){ echo "${1#-}"; }
sgn(){ echo p; }
CHGDIR=p; THR=50000; BLINDV=0; TEMPF=
plugged(){ n=$(cat "$W/n" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$W/n"; [ "$n" -ge "${BACK_AT:-999}" ]; }
case_(){ : > "$W/log"; : > "$BK/dead"; echo 0 > "$W/n"; SKIPALL=0; ACTIVE=1; LINKDROP=; }

case_; LASTW_P=/sys/class/power_supply/wireless/charging_enabled; LASTW_L="wireless/charging_enabled"; LASTW_T=$(( $(date +%s) - 3 )); BACK_AT=10
gate; r=$?
[ "$r" = 0 ] && [ "$SKIPALL" = 0 ] && ok "pad re-placed after a link drop: the scan continues" || no "a link drop still ends the scan (r=$r SKIPALL=$SKIPALL)"
grep -qx /sys/class/power_supply/wireless/charging_enabled "$BK/dead" 2>/dev/null && ok "the switch that dropped the link is never tested again" || no "the link-dropping switch is not marked"
case " $LINKDROP " in *" /sys/class/power_supply/wireless/charging_enabled "*) ok "the link drop is recorded for the verdict";; *) no "LINKDROP not recorded";; esac
grep -q 'drops the charger link' "$W/log" && grep -qi 'wireless pad' "$W/log" && ok "the user is told what happened and to re-place the phone" || no "no link-drop explanation or re-place prompt"
grep -q 'unplugged mid-run' "$W/log" && no "the user was blamed for unplugging" || ok "the user is not blamed"
[ -z "$LASTW_P" ] && ok "the blame is consumed once" || no "LASTW_P left set"

case_; LASTW_P=/x/sw; LASTW_L=sw; LASTW_T=$(( $(date +%s) - 3 )); BACK_AT=999
gate; r=$?
[ "$r" != 0 ] && [ "$SKIPALL" = 1 ] && ok "a link drop with no re-place still stops live tests" || no "no re-place did not stop the live tests"
[ "$(cat "$W/n")" -ge 31 ] && ok "it waits the longer 60 s for a re-place" || no "the re-place wait is too short ($(cat "$W/n") polls)"
[ ! -s "$BK/dead" ] && [ -z "$LINKDROP" ] && ok "a charger that never comes back blames no switch" || no "a real unplug was recorded as a link drop"

case_; LASTW_P=; BACK_AT=999
gate
[ ! -s "$BK/dead" ] && grep -q 'waiting up to 30s' "$W/log" && ok "a real unplug with no recent write blames no switch" || no "a real unplug blamed a switch"

case_; LASTW_P=/x/slow; LASTW_L=slow; BACK_AT=10
gate
grep -qx /x/slow "$BK/dead" && ok "a switch whose test ran long is still blamed for the drop" || no "a long test escaped the link-drop blame"

case_; LASTW_P=/x/fine; LASTW_L=fine; LASTW_T=$(date +%s); BACK_AT=1
gate
[ -z "$LASTW_P" ] && [ ! -s "$BK/dead" ] && ok "charger still online: the previous switch is cleared, not blamed" || no "an online gate kept or blamed the last switch"

ts=$(printf '%s\n' "$SRC" | awk '/^test_switch\(\)\{/{p=1} p{print} p && /^\}/{exit}')
printf '%s\n' "$ts" | grep -B2 'wr "\$p" "\$offv" ||' | grep -q 'LASTW_P="\$p"' && ok "test_switch records the switch right before its off write" || no "test_switch does not record the last written switch"
printf '%s\n' "$SRC" | grep -A1 'if \[ "\$_gok" = 1 \] && gate; then' | grep -q 'LASTW_P=acc-group.*LIVE_N=' && ok "the ACC group write is attributed and counted" || no "the ACC group write is not attributed"
printf '%s\n' "$SRC" | grep -B1 'for f in \$GP; do wr "\$f" 0; done' | grep -q 'LASTW_P=pixel-group' && ok "the pixel group write is attributed" || no "the pixel group write is not attributed"
printf '%s\n' "$SRC" | grep -q 'in \*" \$rbn "\*|' && ok "DOUBLE-CONFIRMED matches the whole switch path, not its basename" || no "DOUBLE-CONFIRMED still matches by basename"
printf '%s\n' "$SRC" | grep -q '^log "LINKDROP='&& ok "the summary lists link-dropping switches" || no "no LINKDROP= summary line"
printf '%s\n' "$SRC" | grep 'log "IDLE_MODE=' | grep -q unknown && ok "IDLE_MODE is unknown, not no, when live tests were cut short" || no "IDLE_MODE still says no after a cut-short scan"
printf '%s\n' "$SRC" | grep -q 'tested \$(( \${LIVE_N:-0} - _lz )) of \$cz battery-FCC' && ok "the FCC count reports tests actually run" || no "FCC count still counts skipped tests"
printf '%s\n' "$SRC" | grep -q 'tested \$(( \${LIVE_N:-0} - _la )) of \$_ac switch' && ok "the ACC-list count reports tests actually run" || no "ACC-list count still counts skipped tests"
fin
