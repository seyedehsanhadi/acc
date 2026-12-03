#!/system/bin/sh
# On a wireless charger the USB contract tuning has nothing to tune, and the per-path input limits
# (usb/, dc/, pc_port/, tcpm) belong to the charger negotiation. LG V60 on a 7.5 W Qi pad: every
# placement wrote main/current_max 5 A ("aimed for best contract, 0mV -> 0mV") and raised the
# firmware's wireless limit dc/current_max from 800 mA to 5 A.
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR_T:-${TMPDIR:-/data/local/tmp}}/wlin.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0; F=0
ok(){ P=$((P+1)); echo "PASS $*"; }
no(){ F=$((F+1)); echo "FAIL $*"; }

body=$(awk '/^_wl_only\(\) \{/{p=1} p{print} p && /^\}/{exit}' "$D/misc-functions.sh")
[ -n "$body" ] && ok "_wl_only exists in misc-functions.sh" || no "_wl_only missing from misc-functions.sh"
eval "$body"
mkdir -p "$W/ps/usb" "$W/ps/wireless" "$W/ps/dc"
cd "$W/ps" || exit 2
on(){ echo "$2" > "$1/online"; }
on usb 0; on wireless 1; on dc 1
_wl_only 2>/dev/null && ok "wireless pad, no cable: wireless-only" || no "wireless pad not recognised"
on usb 1
_wl_only 2>/dev/null && no "a cable plus pad counted as wireless-only" || ok "cable in: not wireless-only"
on usb 0; on wireless 0; on dc 1
_wl_only 2>/dev/null && ok "dc input alone (wireless on Qualcomm): wireless-only" || no "dc-only input not recognised"
on dc 0
_wl_only 2>/dev/null && no "nothing online counted as wireless" || ok "nothing online: not wireless-only"
rm -f usb/online; on wireless 1
_wl_only 2>/dev/null && ok "no usb node, pad online: wireless-only" || no "missing usb node broke the check"
rm -rf wireless dc; mkdir wls; on usb 0; on wls 1
_wl_only 2>/dev/null && ok "pad under wls/: wireless-only" || no "wls/online not recognised"
cd - >/dev/null

src=$(grep -v '^[[:space:]]*#' "$D/accd.sh")
printf '%s\n' "$src" | grep -A4 'if { { \$freshPlug && \${sawUnplug:-false}; } || \${_aimStall:-false}; }' | grep -q '! _wl_only' \
  && ok "the plug contract aim is skipped on a wireless-only input" || no "the contract aim still runs on a wireless pad"
printf '%s\n' "$src" | tr -d '\r' | grep -q '_ge_pause_cap 2>/dev/null && online 2>/dev/null && ! _wl_only; then' \
  && ok "the collapsed-input lift is skipped on a wireless-only input" || no "the input lift still fires on a wireless pad (no usb input reading there)"
for sw0 in /sys/class/power_supply/dc/input_suspend dc/input_suspend battery/input_suspend /sys/class/power_supply/battery/input_suspend /sys/devices/x/power_supply/battery/input_suspend; do
  n=input_suspend; case "/$sw0" in */battery/$n) echo "$sw0 skip";; *) echo "$sw0 keep";; esac
done > "$W/sw0"
[ "$(grep -c ' keep$' "$W/sw0")" = 2 ] && grep -q '^dc/input_suspend keep$' "$W/sw0" \
  && ! printf '%s\n' "$src" | grep -q '"\$n" = "\$sw0"' \
  && printf '%s\n' "$src" | grep -q 'case "/\$sw0" in \*/battery/\$n)' \
  && ok "the backup cut compares whole switch paths: dc/input_suspend does not hide battery/input_suspend" || no "the backup cut still drops battery/input_suspend when dc/input_suspend is the switch"

blk=$(tr -d '\r' < "$D/misc-functions.sh" | awk '/^    if \[ "\$arg" = default \] && ! \$_fvForce; then$/{p=1} p{print} p && /^    fi$/{exit}')
[ -n "$blk" ] && ok "restore block found" || no "restore block not found in apply_on_plug"
mkdir -p "$W/tmp" "$W/n/dc" "$W/n/usb" "$W/n/main" "$W/n/pc_port"
TMPDIR=$W/tmp
run(){
  : > "$W/out"
  arg=default; _fvForce=false
  for file in "$@"; do
    default=111
    eval "$blk"
    echo "$file $default" >> "$W/out"
  done
}
got(){ grep -q "^$1 $2\$" "$W/out"; }
skipped(){ ! grep -q "^$1 " "$W/out"; }
echo 800000 > "$W/n/dc/current_max"
echo 2450000 > "$W/n/usb/current_max"
echo 2400000 > "$W/n/pc_port/current_max"
echo 0 > "$W/n/main/current_max"
run "$W/n/dc/current_max" "$W/n/usb/current_max" "$W/n/pc_port/current_max" "$W/n/main/current_max"
skipped "$W/n/dc/current_max" && ok "a live wireless limit ACC never capped is left to the firmware" || no "restore raised the firmware's dc/current_max over its own value"
skipped "$W/n/usb/current_max" && ok "a live negotiated usb/current_max ACC never capped is left alone" || no "restore rewrote a negotiated usb/current_max"
skipped "$W/n/pc_port/current_max" && ok "a live pc_port limit ACC never capped is left alone" || no "restore rewrote pc_port/current_max"
got "$W/n/main/current_max" 5000000 && ok "main/current_max is still released high" || no "main/current_max release broke"
echo 500000 > "$TMPDIR/.mccw-$(echo "$W/n/dc/current_max" | sed 's#/#_#g')"
echo 500000 > "$W/n/dc/current_max"
run "$W/n/dc/current_max"
got "$W/n/dc/current_max" 5000000 && ok "a dc/current_max cap ACC wrote is released high" || no "ACC's own dc cap is no longer released"
rm -f "$TMPDIR"/.mccw-*
echo 0 > "$W/n/dc/current_max"
run "$W/n/dc/current_max"
got "$W/n/dc/current_max" 5000000 && ok "a zeroed per-path node is still lifted" || no "a zeroed node is no longer lifted"
echo 500000 > "$W/n/dc/current_max"
_BLRELEASE=1; run "$W/n/dc/current_max"; unset _BLRELEASE
got "$W/n/dc/current_max" 5000000 && ok "an explicit clear releases a cap even with its marker lost" || no "acc -c clear can strand an unmarked dc cap"
: > "$W/n/usb/current_max"
run "$W/n/usb/current_max"
got "$W/n/usb/current_max" 5000000 && ok "an unreadable per-path node still restores" || no "an empty read blocked the restore"

echo "t-wireless-input: $P passed, $F failed"
[ "$F" -eq 0 ]
