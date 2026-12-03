#!/system/bin/sh

ID=t-resetbs-store
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ]; }

E=$(cd "$(dirname "$0")/../../install" 2>/dev/null && pwd)
[ -n "$E" ] && [ -f "$E/misc-functions.sh" ] || { no "install/misc-functions.sh not found"; fin; exit $?; }
W=$(mktemp -d 2>/dev/null) || W=${TMPDIR:-/data/local/tmp}/$ID.$$
mkdir -p "$W"
trap 'rm -rf "$W"' EXIT

eval "$(sed -n '/^resetbs() {/,/^} &>\/dev\/null/p' "$E/misc-functions.sh" | tr -d '\r')"
command -v resetbs >/dev/null 2>&1 || { no "resetbs not found"; fin; exit $?; }

L=$W/calls
is_android(){ :; }
dumpsys(){ echo "dumpsys $*" >> "$L"; }
dsys_batt(){ echo "dsys_batt $*" >> "$L"; }
rm(){ echo "rm $*" >> "$L"; }
sleep(){ :; }

# FIELD (duchamp, test62): system_server died in BatteryUsageStatsStore.removeOldSnapshotsLocked,
# 12s after an unplug with reset_batt_stats_on_unplug on. The reset posts a snapshot write to
# /data/system/battery-usage-stats; the glob removed that directory while the write was running.
for cap in 50 97; do
  : > "$L"; echo $cap > "$W/capacity"; battCapacity=$W/capacity
  resetbs
  grep -q '^dumpsys batterystats --reset$' "$L" && ok "at $cap% the stats are reset through the framework" || no "at $cap% no framework reset: $(cat "$L")"
  if grep -q '^rm .*/data/system' "$L"; then no "at $cap% resetbs deletes framework files: $(grep '^rm' "$L")"; else ok "at $cap% no framework file is deleted under system_server"; fi
done
grep -q '^dsys_batt set level 100$' "$L" && ok "near full the full-charge event is still recorded" || no "near-full level spoof missing: $(cat "$L")"

fin
