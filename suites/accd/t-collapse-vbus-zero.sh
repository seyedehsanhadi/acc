#!/system/bin/sh
# duchamp (2311DRK48G, mt6897): the PD charge pump carries the current and the main charger's vbus
# reads 0. accd logged "contract collapsed: USB_PD advertised, vbus 0mV for 10 loops" five times while
# the battery took 4.2 A. A real collapse (curtana) sits near 5 V, never at 0.
ID=t-collapse-vbus-zero
P=0; F=0
execDir=${execDir:-/data/adb/vr25/acc}
AWKF=${AWKF:-${0%/*}/../xf.awk}
W=${W:-${TMPDIR:-/data/local/tmp}/t-collapse-vbus-zero.$$}
rm -rf "$W"; mkdir -p "$W" || exit 2
trap 'rm -rf "$W"' EXIT
tr -d '\r' < "$execDir/misc-functions.sh" > "$W/mf.sh"
tr -d '' < "$execDir/state-export.sh" > "$W/se.sh"
for fn in _se_int _se_voltage_mv; do eval "$(awk -v fn=$fn -f "$AWKF" "$W/se.sh")"; done
eval "$(awk -v fn=_mv -f "$AWKF" "$W/mf.sh")"
BLK=$(tr -d '\r' < "$execDir/accd.sh" | awk '
  index($0, "case \"${_ft:-}\" in") { f=1; ind=$0; sub(/case.*/, "", ind) }
  f { print }
  f && $0 == ind "esac" { exit }')
[ "$(printf '%s\n' "$BLK" | wc -l)" -gt 8 ] || { echo "$ID: block not found"; exit 1; }
command -v _mv >/dev/null 2>&1 || { echo "$ID: _mv not lifted"; exit 1; }
eval "det(){
$BLK
}"
read_status(){ echo "$KST"; }
_wlog(){ echo "$*" >> $W/wlog; }
run(){ _ft=$1; _fv=$2; KST=${3:-Charging}; _lowV=0; rm -f $W/wlog; i=0; while [ $i -lt 12 ]; do det; i=$((i+1)); done; [ -s $W/wlog ] && echo fired || echo quiet; }
expect(){ [ "$3" = "$2" ] && { P=$((P+1)); echo "  PASS  $1"; } || { F=$((F+1)); echo "  FAIL  $1 :: want $2 got $3"; }; }
expect "duchamp: PD, vbus reads 0 while charging"   quiet "$(run USB_PD 0)"
expect "curtana: PD collapsed to 5 V"               fired "$(run USB_PD 5018000)"
expect "HVDCP collapsed to 5 V"                     fired "$(run USB_HVDCP 4950000)"
expect "PD at 9 V"                                  quiet "$(run USB_PD 9012000)"
expect "PD 5 V but not charging"                    quiet "$(run USB_PD 5018000 'Not charging')"
expect "plain USB at 5 V"                           quiet "$(run USB 5018000)"
expect "vbus unreadable (empty)"                    quiet "$(run USB_PD '')"
echo "$ID: $P passed, $F failed"
[ "$F" = 0 ]
