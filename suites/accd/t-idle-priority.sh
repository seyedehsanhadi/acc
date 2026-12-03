#!/system/bin/sh
# Redmi Note 10 Pro (sweet), Magisk, test80. A leftover /data/adb/ksu made the installer treat the
# phone as KernelSU, so `acc` never reached PATH. The idle-first pass gave each switch 8 s while the
# true bypass (battery/charging_enabled) needed ~47 s to read under 10 mA, and the class tag came
# from one sample, so the drain switch crossing 0 mA was tagged [i] and the bypass [d].
S=${0%/*}/../..
W=$(mktemp -d "${TMPDIR_T:-${TMPDIR:-/data/local/tmp}}/idlepri.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0; F=0
ok(){ P=$((P+1)); echo "PASS $*"; }
no(){ F=$((F+1)); echo "FAIL $*"; }

ks=$(tr -d '\r' < "$S/install.sh" | awk '/^_liveMagisk=false$/{p=1} p{print; if(++n==4) exit}' | sed "s#/data/adb/#$W/adb/#g")
case "$ks" in *"|| KSU=true"*) ok "root detection block found";; *) no "no _liveMagisk block in customize.sh"; ks='KSU=unknown';; esac
kdet(){ ( KSU=false; KSU_VER_CODE=${2-}; magisk(){ [ -n "$1" ] && echo "$MV"; }; ksud(){ return 1; }; MV=$1; eval "$ks"; echo $KSU ); }
mkdir -p "$W/adb/ksu/bin"
[ "$(kdet 27005)" = false ] && ok "live Magisk with a leftover ksu dir stays Magisk" || no "a leftover ksu dir still flags KernelSU on live Magisk"
[ "$(kdet '')" = true ] && ok "no live Magisk: the ksu dir still means KernelSU" || no "ksu dir ignored without Magisk"
[ "$(kdet 27005 11986)" = true ] && ok "KernelSU installer env wins over a magisk binary" || no "KSU env ignored"
rm -rf "$W/adb/ksu"
[ "$(kdet '')" = false ] && ok "no root dirs: not KernelSU" || no "KSU set with no dirs"
tr -d '\r' < "$S/install.sh" | grep -q '&& { \$_liveMagisk || { \[ ! -d /data/adb/ap \] && \[ ! -d /data/adb/ksu \]; }; } \\' \
  && ok "the overlay check also lets live Magisk past leftover dirs" || no "overlayMount still blocked by leftover dirs"

nc=$(tr -d '\r' < "$S/install/batt-interface.sh" | awk '/^not_charging\(\) \{/{p=1} p{print} p && /^\}/{exit}')
eval "$nc"
dataDir=$W/data; mkdir -p "$dataDir/logs"; TMPDIR=$W; echo 0 > "$W/ct"; curThen=$W/ct
currFile=battery/current_now; ampFactor=1000000
sleep(){ :; }
status(){
  _status=$(sed -n 1p "$W/seq"); [ -n "$_status" ] || _status=$LAST; LAST=$_status; sed -i 1d "$W/seq"
  for i in Discharging DischargingDischarging Idle IdleIdle; do [ $i != ${1-}$_status ] || return 0; done; return 1
}
ws=$dataDir/logs/working-switches.log
run(){ : > "$ws"; printf '%s\n' $2 > "$W/seq"; LAST=Charging; chargingSwitch=(sw 1 0); flip=off; _STI=$1; shift 2; not_charging "$@"; }
run 10 "Charging Idle Discharging"; grep -q '^\[d\] sw 1 0' "$ws" && ok "a drain switch crossing 0 mA is tagged [d]" || no "drain crossing tagged $(cat "$ws")"
run 10 "Charging Idle Discharging" Idle && no "idle pass adopted a drain switch" || ok "idle pass rejects a drain switch crossing 0 mA"
run 10 "Discharging Discharging Idle Idle" Idle; grep -q '^\[i\] sw 1 0' "$ws" && ok "a slow-settling bypass is tagged [i] in the idle pass" || no "bypass not tagged idle"
run 10 "Charging Charging Discharging" && grep -q '^\[d\] sw 1 0' "$ws" && ok "a plain cut still passes and is tagged [d]" || no "plain cut broke"
printf '[i] battery/sw 1 0\n[i] /sys/class/power_supply/battery/sw 1 0\n' > "$ws"; printf 'Discharging\n' > "$W/seq"; LAST=Discharging
chargingSwitch=(/sys/class/power_supply/battery/sw 1 0); flip=off; _STI=3; not_charging
[ "$(cat "$ws")" = "[d] battery/sw 1 0" ] && ok "a full-path switch is logged once, in the short form" || no "switch log: $(tr '\n' '|' < "$ws")"

mf=$(tr -d '\r' < "$S/install/misc-functions.sh")
printf '%s\n' "$mf" | grep -q 'local _idlePass=true _STI=60' && ok "idle pass waits up to 60 s per switch" || no "idle pass window still too short"
ord=$(printf '%s\n' "$mf" | grep -F "awk 'NR==FNR{if(sub(/^\[i\] */" | sed 's/^ *//')
[ -n "$ord" ] && ok "idle-first ordering found" || no "no idle-first ordering"
printf 'battery/battery_charging_enabled 1 0\nbattery/input_suspend 0 1\nbattery/charging_enabled 1 0\n' > "$W/ch-switches"
printf '[d] battery/battery_charging_enabled 1 0\n[i] battery/charging_enabled 1 0\n[i] gone/node 1 0\n' > "$ws"
eval "$ord"
[ "$(head -1 "$W/ch-switches")" = "battery/charging_enabled 1 0" ] && [ "$(wc -l < "$W/ch-switches")" -eq 3 ] \
  && ok "a switch tagged [i] is tried first, nothing added or lost" || no "order: $(tr '\n' '|' < "$W/ch-switches")"
rm -f "$ws"; cp "$W/ch-switches" "$W/before"
[ ! -s "$ws" ] || eval "$ord"
cmp -s "$W/before" "$W/ch-switches" && ok "no working-switches log: order unchanged" || no "missing log changed the list"

echo "t-idle-priority: $P passed, $F failed"
[ "$F" -eq 0 ]
