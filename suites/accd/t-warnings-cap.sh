#!/system/bin/sh

ID=t-warnings-cap
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ]; }

E=$(cd "$(dirname "$0")/../../install" 2>/dev/null && pwd)
[ -n "$E" ] && [ -f "$E/misc-functions.sh" ] || { no "install/misc-functions.sh not found"; fin; exit $?; }
W=$(mktemp -d 2>/dev/null) || W=${TMPDIR:-/data/local/tmp}/$ID.$$
mkdir -p "$W"
trap 'rm -rf "$W"' EXIT

eval "$(sed -n '/^warn_once_per() {/,/^}/p' "$E/misc-functions.sh" | tr -d '\r')"
command -v warn_once_per >/dev/null 2>&1 || { no "warn_once_per not found"; fin; exit $?; }
dataDir=$W; warnings=off

i=1; while [ $i -le 1500 ]; do echo "10-01 00:00 old warning $i"; i=$((i+1)); done > "$W/warnings.log"
warn_once_per cap-test 0 "newest warning"
n=$(wc -l < "$W/warnings.log")
[ "$n" -le 500 ] && ok "warnings.log is capped ($n lines)" || no "warnings.log grew to $n lines"
[ "$(tail -n 1 "$W/warnings.log" | cut -d' ' -f3-)" = "newest warning" ] && ok "the newest warning is kept last" || no "last line: $(tail -n 1 "$W/warnings.log")"
[ "$(tail -n 2 "$W/warnings.log" | head -n 1)" = "10-01 00:00 old warning 1500" ] && ok "the newest older lines are kept intact" || no "line before last: $(tail -n 2 "$W/warnings.log" | head -n 1)"
bad=$(grep -cv '^[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9] ' "$W/warnings.log")
[ "$bad" = 0 ] && ok "no partial lines" || no "$bad partial lines"

i=1; while [ $i -le 10 ]; do echo "10-01 00:00 small $i"; i=$((i+1)); done > "$W/warnings.log"
warn_once_per cap-small 0 "eleventh"
[ "$(wc -l < "$W/warnings.log")" = 11 ] && ok "a short log is left whole" || no "short log changed to $(wc -l < "$W/warnings.log") lines"


# FIELD (sweet, test53): the same locked-switch warning four times in one minute. Callers that run
# at the same moment both read the old stamp before either writes it; dropping the stamp between
# calls reproduces that.
: > "$W/warnings.log"
warn_once_per race-test 21600 "same warning"; rm -f "$W/.warn-race-test"
warn_once_per race-test 21600 "same warning"
[ "$(grep -c 'same warning' "$W/warnings.log")" = 1 ] && ok "a racing duplicate is not logged twice" || no "racing duplicate logged $(grep -c 'same warning' "$W/warnings.log") times"
warn_once_per race-other 21600 "another warning"
[ "$(wc -l < "$W/warnings.log")" = 2 ] && ok "a different warning is still logged" || no "different warning dropped"

fin
