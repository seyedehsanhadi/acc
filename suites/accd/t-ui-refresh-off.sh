#!/system/bin/sh
ID=t-ui-refresh-off
M=${execDir:-/data/adb/vr25/acc}
W=${TMPDIR_T:-/data/local/tmp}/ui-refresh-off-$$
mkdir -p "$W"
trap 'rm -rf "$W"' EXIT
C=$W/config.txt
P=0; F=0
check(){ if [ "$1" = "$2" ]; then P=$((P+1)); echo "  PASS  $3"; else F=$((F+1)); echo "  FAIL  $3: <$1> expected <$2>"; fi; }
run(){ timeout -k 2 25 "$M/acca.sh" "$C" "$@" > "$W/call.log" 2>&1; }
ur(){ sed -n 's/^uiRefresh=//p' "$C"; }
NEW=$(sed -n 's/^configVerCode=//p' "$M/default-config.txt")
old(){ sed -e 's/^configVerCode=.*/configVerCode=202505180/' -e "s/^uiRefresh=.*/uiRefresh=$1/" "$M/default-config.txt" > "$C"; }

check "$(sed -n 's/^uiRefresh=//p' "$M/default-config.txt")" 0 "a fresh install publishes state on change only"

old 60; run -s language=de
check "$(ur)" 0 "an upgraded config still on the old 60s default moves to change-only"
check "$(sed -n 's/^configVerCode=//p' "$C")" "$NEW" "the upgrade stamps the new config version, so it runs once"

old 120; run -s language=de
check "$(ur)" 120 "a value the user chose (120) survives the upgrade"

old 60; run -s ui_refresh=60
check "$(ur)" 60 "an explicit ui_refresh=60 in the same call is honoured"

old 60; run -s language=de; run -s ui_refresh=60; run -s language=fr
check "$(ur)" 60 "60 chosen after the upgrade is never migrated again"

old 60; sed -i 's/^uiRefresh=.*/uiRefresh=garbage/' "$C"; run -s language=de
check "$(ur)" 0 "garbage falls back to the new default"

grep -q '_uiR=${uiRefresh:-0}' "$M/accd.sh" && P=$((P+1)) && echo "  PASS  the daemon's own fallback is change-only" \
  || { F=$((F+1)); echo "  FAIL  the daemon still falls back to a 60s heartbeat"; }

echo "$ID: $P passed, $F failed"
[ "$F" = 0 ]
