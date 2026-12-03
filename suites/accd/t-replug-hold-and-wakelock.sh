#!/system/bin/sh
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR_T:-${TMPDIR:-/data/local/tmp}}/replug-wl.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
TMPDIR=$W
P=0; F=0
ok(){ P=$((P+1)); echo "PASS $*"; }
no(){ F=$((F+1)); echo "FAIL $*"; }
lift(){ awk -v name="$1" '$0 ~ "^ *" name "\\(\\) \\{" {match($0,/^ */); indent=substr($0,1,RLENGTH); p=1} p{print} p && $0==indent "}"{exit}' "$2"; }
for fn in _band_hold _cap_mark generic_rearm; do
  body=$(lift "$fn" "$D/accd.sh")
  [ -n "$body" ] || no "$fn missing from accd.sh"
  eval "$body"
done
body=$(lift _wl_sync "$D/accd.sh")
[ -n "$body" ] || no "_wl_sync missing from accd.sh"
eval "$(printf '%s\n' "$body" | sed "s#/sys/power#$W#g")"

level=50; pause=80; resume=30; plugged=true; hot=false; capacity[3]=80
_lt_pause_cap(){ [ "$level" -lt "$pause" ]; }
_gt_resume_cap(){ [ "$level" -gt "$resume" ]; }
_temp_hold(){ $hot; }
present(){ $plugged; }
enable_charging(){ fired=true; }

rearm(){ fired=false; nativeLimit=false; freshPlug=true; generic_rearm || :; $fired; }

offMid=true
rm -f $W/.capHold $W/.minCapMax
level=67
_band_hold && no "no hold marker: a mid-band plug must charge" || ok "no hold marker: mid-band plug charges"
rearm && ok "no hold marker: replug re-arms" || no "no hold marker: replug did not re-arm"

_cap_mark
[ "$(cat $W/.capHold)" = 80 ] && ok "the hold marker records the pause level" || no "marker holds '$(cat $W/.capHold)', want 80"
capacity[3]=90
_band_hold && no "a raised pause still held the old band" || ok "a pause change ends the old hold"
capacity[3]=80
_band_hold && ok "held at the limit, replug at 67 with resume 30 stays held" || no "replug at 67 ignored resume 30"
rearm && no "replug at 67 re-armed over a capacity hold" || ok "replug at 67 does not re-arm over a capacity hold"

level=30
_band_hold && no "at resume 30 the hold must end" || ok "at resume 30 the hold ends"
rearm && ok "replug at resume 30 re-arms" || no "replug at resume 30 did not re-arm"

level=80
_band_hold && no "at pause the band hold does not apply" || ok "at pause the band hold does not apply"

level=67; offMid=false
_band_hold && no "off_mid=false must keep the old replug charge" || ok "off_mid=false keeps the old replug charge"
offMid=true; rm -f $W/.capHold; : > $W/.minCapMax
_band_hold && ok "restart mid-band still holds (off_mid)" || no "restart mid-band no longer holds"
rm -f $W/.minCapMax

: > $W/wake_lock; : > $W/wake_unlock
battStatus=$W/status; echo Full > $W/status
nativeLimit=false; plugged=true; chDisabledByAcc=false; _wlHeld=false
_wl_sync
[ -s $W/wake_lock ] && no "a Full phone on the cable took a wakelock" || ok "Full or Not charging on the cable takes no wakelock"
echo Charging > $W/status
_wl_sync
grep -q '^accd [0-9][0-9]*$' $W/wake_lock && ok "charging below the limit holds a timed wakelock" || no "no wakelock while charging: $(cat $W/wake_lock)"
: > $W/wake_lock
chDisabledByAcc=true; _wl_sync
grep -qx accd $W/wake_unlock && ok "a cut releases the wakelock" || no "wakelock kept after the cut"
: > $W/wake_unlock
_wl_sync
[ -s $W/wake_unlock ] || [ -s $W/wake_lock ] && no "idle hold rewrites the wakelock nodes every loop" || ok "a held pause writes nothing"
chDisabledByAcc=false; _wl_sync; : > $W/wake_unlock
plugged=false; _wl_sync
grep -qx accd $W/wake_unlock && ok "unplug releases the wakelock" || no "wakelock kept after unplug"
: > $W/wake_lock
plugged=true; nativeLimit=true; _wl_sync
[ -s $W/wake_lock ] && no "firmware-limit phone took a wakelock" || ok "firmware-limit phone takes no wakelock"

src=$(grep -v '^[[:space:]]*#' "$D/accd.sh")
n=$(printf '%s\n' "$src" | grep -c '^[[:space:]]*_wl_sync$')
[ "$n" -ge 3 ] && ok "_wl_sync runs at the loop head and in both cooldown waits ($n)" || no "_wl_sync call sites: $n, want 3"
printf '%s\n' "$src" | sed -n '/^  exxit() {/,/^  }/p' | grep -q 'wake_unlock' && ok "exit releases the wakelock" || no "exit does not release the wakelock"
printf '%s\n' "$src" | grep -q '! \$_gp || _cap_mark' && ok "a capacity pause records the hold, measured before the cut" || no "a capacity pause does not record the hold"
printf '%s\n' "$src" | grep -q '_gt_resume_cap || rm -f \$TMPDIR/\.capHold' && ok "resume clears the hold in the not-charging branch" || no "resume leaves the hold, so 30 then 31 re-cuts"
printf '%s\n' "$src" | grep -q '_bhFail -lt 3 \] || { _bhFail=0; rm -f \$TMPDIR/\.capHold' && ok "an unconfirmable band cut gives up after 3 tries" || no "band cut retries forever"

printf '%s\n' "$src" | grep -A1 '^ *if _band_hold; then' | grep -q 'chDisabledByAcc' && ok "a band hold never re-cuts a cut ACC already owns" || no "band hold re-cuts every loop while already held"
printf '%s\n' "$src" | grep -A1 '^ *if _band_hold; then' | grep -q 'freshPlug' && ok "a replug re-cuts even if ACC thinks it still owns a cut" || no "a switch that resets on replug is never re-cut"
printf '%s\n' "$src" | grep -q 'if disable_charging && \${chDisabledByAcc:-false}; then' && ok "a band cut counts only when confirmed (charger mode refuses)" || no "a refused cut counts as held"
n=$(printf '%s\n' "$src" | grep -c '\[ -n "\${pause_capacity+x}" \] || ! _ge_pause_cap')
[ "$n" -eq 2 ] && ok "idle-app and cooldown pauses both guard the marker ($n)" || no "pause_capacity guard sites: $n, want 2"

echo "t-replug-hold-and-wakelock: $P passed, $F failed"
[ "$F" -eq 0 ]
