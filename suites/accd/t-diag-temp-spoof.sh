#!/system/bin/sh

# FIELD (RMX3370, test78): AaTempSpoof held the oplus PhoneTemp at -1.0 C while the shell sensors
# read 34 C. The charger firmware took the cold-phone current step, the aged cell crossed the
# adapter full voltage and SuperVOOC ended after 5 s on every plug. The diag never said so.

ID=t-diag-temp-spoof
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ]; }

E=$(cd "$(dirname "$0")/../../install" 2>/dev/null && pwd)
[ -n "$E" ] && [ -f "$E/diag-collect.sh" ] || { no "install/diag-collect.sh not found"; fin; exit $?; }
W=$(mktemp -d 2>/dev/null) || W=${TMPDIR:-/data/local/tmp}/$ID.$$
mkdir -p "$W"
trap 'rm -rf "$W"' EXIT

eval "$(sed -n '/^_diag_temp_spoof() {/,/^}/p' "$E/diag-collect.sh" | tr -d '\r')"
command -v _diag_temp_spoof >/dev/null 2>&1 || { no "diag-collect.sh has no _diag_temp_spoof"; fin; exit $?; }

set_case(){
  printf 'Thermal Status: 0\n---- zones (type=temp) ----\nskin-therm-usr=41242\nshell_front=%s\nshell_frame=32380\nshell_back=33639\nbattery=%s\n' "$1" "$2" > "$W/th"
  printf 'captured_epoch=1\nCurrent Battery Service state:\n  level: 48\n  PhoneTemp: %s\n  temperature: %s\n' "$3" "$4" > "$W/bs"
  printf 'AAaTempSpoof  v12.0  %s\nThermal_Qualcomm870  v5.0  enabled\nacc  v2025  enabled\n' "$5" > "$W/md"
}

set_case 34617 34000 -10 340 enabled
out=$(_diag_temp_spoof "$W/th" "$W/bs" "$W/md")
case "$out" in *'PhoneTemp (vendor shell temperature) reads -1.0 C while the coolest shell sensor reads 32.4 C'*) ok "a PhoneTemp held at -1 C under 34 C shells is named";; *) no "spoofed PhoneTemp not named: $out";; esac
case "$out" in *'modules: AAaTempSpoof Thermal_Qualcomm870'*) ok "enabled thermal modules are listed";; *) no "modules not listed: $out";; esac
case "$out" in *'Android battery temperature'*) no "real battery temperature flagged: $out";; *) ok "a battery temperature that matches its sensor is not flagged";; esac

set_case 40373 36700 400 367 DISABLED
out=$(_diag_temp_spoof "$W/th" "$W/bs" "$W/md")
case "$out" in *'no temperature spoof seen'*) ok "a real PhoneTemp beside the shell sensors is clean";; *) no "clean phone flagged: $out";; esac
case "$out" in *AAaTempSpoof*) no "a disabled module listed: $out";; *) ok "disabled modules are not listed";; esac

set_case 34617 41000 340 250 enabled
out=$(_diag_temp_spoof "$W/th" "$W/bs" "$W/md")
case "$out" in *'Android battery temperature 25.0 C disagrees with the battery sensor 41.0 C'*) ok "a faked Android battery temperature is named";; *) no "battery temperature spoof not named: $out";; esac

printf 'Current Battery Service state:\n  (UPDATES STOPPED -- use \x27reset\x27 to restart)\n  PhoneTemp: 340\n  temperature: 250\n' > "$W/bs"
out=$(_diag_temp_spoof "$W/th" "$W/bs" "$W/md")
case "$out" in *'Android battery temperature'*) no "a frozen framework snapshot blamed on a spoof: $out";; *) ok "a frozen dumpsys battery (ACC mask or cooldown) is not called a spoof";; esac
set_case 34617 34 -10 340 enabled
out=$(_diag_temp_spoof "$W/th" "$W/bs" "$W/md")
case "$out" in *'Android battery temperature'*) no "a whole-degree battery zone read as millidegrees: $out";; *) ok "a battery zone in whole degrees is ignored";; esac
set_case 46000 36700 360 367 DISABLED
out=$(_diag_temp_spoof "$W/th" "$W/bs" "$W/md")
case "$out" in *'no temperature spoof seen'*) ok "one hot shell beside a real PhoneTemp is clean";; *) no "a hot shell flagged: $out";; esac
: > "$W/bs"
out=$(_diag_temp_spoof "$W/th" "$W/bs" "$W/md")
case "$out" in *'no temperature spoof seen'*) ok "a phone without PhoneTemp reports nothing";; *) no "missing fields flagged: $out";; esac

fin
