#!/system/bin/sh
# Real wr/snap_add/recover_online, fake files and low-level writer only.
AMPS=${AMPS:?}
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
BK=$W; SNAP=$W/snap; SNLIST=$W/list; BATT=$W/battery; PSY=$W
mkdir -p "$BATT" "$W/usb"; : > "$SNAP"; : > "$SNLIST"
eval "$(sed -n '/^snap_add(){/,/^now(){/p' "$AMPS" | sed '$d')"
eval "$(sed -n '/^wr(){/,/^}/p' "$AMPS")"
eval "$(sed -n '/^recover_online(){/,/^}/p' "$AMPS")"
P=0; F=0
check(){ if "$@"; then P=$((P+1)); echo "PASS $*"; else F=$((F+1)); echo "FAIL $*"; fi; }
ex(){ test -f "$1"; }; rd(){ cat "$1" 2>/dev/null; }; read1(){ rd "$1"; }
kernel_owned_probe(){ return 1; }; mtk_current_flag(){ test "$1" = "$W/flag"; }
bl_has(){ return 1; }; log(){ echo "$*"; }; warn(){ echo "$*"; }
jrn_begin(){ test "${JOURNAL_FAIL:-0}" = 0; }; jrn_end(){ :; }
present_now(){ return 0; }; online_now(){ test "$(rd "$BATT/input_suspend")" = 0; }
over(){ return 1; }; sleep(){ :; }; getprop(){ :; }
HAVE_TO=1; TO=1; _RESTORING=0
timeout(){ shift; "$@"; }
tee(){
  # Simulate driver return codes, including a write which applied then errored.
  if test "${WRITE_MODE:-ok}" = refused; then cat >/dev/null; return 1; fi
  cat > "$1"
  test "${WRITE_MODE:-ok}" != partial
}
echo 1 > "$BATT/input_suspend"
check recover_online 1 1
check test "$(rd "$BATT/input_suspend")" = 0
check test "$(awk -F'\t' -v p="$BATT/input_suspend" '$1==p{print $2}' "$SNAP")" = 1
check wr "$BATT/input_suspend" 1
check test "$(wc -l < "$SNAP" | tr -d ' ')" = 1

echo 900 > "$W/usb/current_max"; WRITE_MODE=partial
if wr "$W/usb/current_max" 400; then F=$((F+1)); echo 'FAIL partial write reported success'; else P=$((P+1)); fi
check test "$(rd "$W/usb/current_max")" = 400
check test "$(awk -F'\t' -v p="$W/usb/current_max" '$1==p{print $2}' "$SNAP")" = 900
WRITE_MODE=ok; _RESTORING=1; JOURNAL_FAIL=1
check wr "$W/usb/current_max" 900
check test "$(rd "$W/usb/current_max")" = 900

_RESTORING=0; JOURNAL_FAIL=0; WRITE_MODE=refused
echo 1 > "$W/refused"
if wr "$W/refused" 0; then F=$((F+1)); else P=$((P+1)); fi
check test "$(rd "$W/refused")" = 1

# Snapshot failure cannot allow an unrecorded mutation; restoration of already
# saved controls must still work if the optional index/journal cannot be written.
WRITE_MODE=ok; oldsnap=$SNAP; SNAP=$W
echo 1 > "$W/new"
if wr "$W/new" 0; then F=$((F+1)); echo 'FAIL changed with unavailable snapshot'; else P=$((P+1)); fi
check test "$(rd "$W/new")" = 1
SNAP=$oldsnap; SNLIST=$W; _RESTORING=1; JOURNAL_FAIL=1
check wr "$W/usb/current_max" 900

# Write-only MTK flags keep their known safe enable; never guess an amp value.
echo '' > "$W/flag"
check wr "$W/flag" 0
if wr "$W/flag" 3000000; then F=$((F+1)); else P=$((P+1)); fi
check test "$(rd "$W/flag")" = 0
echo "snapshot-writes: $P passed, $F failed"
test "$F" = 0
