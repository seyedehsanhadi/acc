#!/system/bin/sh
# a22x (SM-A226B, mt6833): AMPS ranked batt_full_capacity first although its hold drained the battery
# 100-290 mA while plugged, and logged the MTK idle switch with en_power_path 1 0 (power path OFF).
AMPS=${AMPS:-./amps.sh}
W=${W:-${TMPDIR:-/tmp}/amps-native-drain-$$}
mkdir -p "$W" || exit 2
trap 'rm -rf "$W"' EXIT
F=0; P=0
check(){ if "$@"; then P=$((P+1)); else F=$((F+1)); echo "FAIL $*"; fi; }
src=$(tr -d '\r' < "$AMPS")
eval "$(printf '%s\n' "$src" | sed -n '/^lvl_pick(){/p;/^drain_votes(){/p;/^label_path(){/,/^  printf .%s. "\${lpp%%=\*}"; }/p')"
eval "$(printf '%s\n' "$src" | awk '/^cfg_lookup\(\)\{/{f=1} f{print} f&&/"\$_clr"; }$/{exit}')"
command -v drain_votes >/dev/null 2>&1 || echo "FAIL drain_votes missing"
command -v cfg_lookup >/dev/null 2>&1 || echo "FAIL cfg_lookup missing"

sleep(){ :; }; sgn(){ case "$1" in -*) echo n;; *) echo p;; esac; }; abs(){ echo "${1#-}"; }
ON=1; online_now(){ [ "$ON" = 1 ]; }; med_cur(){ echo "$CUR"; }
IDLE=10000; CHGDIR=p
CUR=-150000; check test "$(drain_votes 2>/dev/null)" = 3
CUR=0;       check test "$(drain_votes 2>/dev/null)" = 0
CUR=1500000; check test "$(drain_votes 2>/dev/null)" = 0
CUR=-150000; ON=0; check test "$(drain_votes 2>/dev/null)" = 0; ON=1
CHGDIR=n; CUR=150000; check test "$(drain_votes 2>/dev/null)" = 3
CHGDIR=n; CUR=-1500000; check test "$(drain_votes 2>/dev/null)" = 0

REG="$W/switches.tsv"
printf 'not-held\t-\tno-effect\tmtk-current_cmd\ncut\t/proc/mtk_battery_cmd/current_cmd 0::0 0::1\tholds-alone\tmtk-current_cmd\n' > "$REG"
ADDLINES=
check test "$(cfg_lookup mtk-current_cmd 2>/dev/null)" = "/proc/mtk_battery_cmd/current_cmd 0::0 0::1"
ADDLINES='
    battery/foo 1 0 (CUT)'
check test "$(cfg_lookup battery/foo=0 2>/dev/null)" = "battery/foo 1 0"
: > "$REG"; check test "$(cfg_lookup mtk-current_cmd 2>/dev/null)" = ""

check test "$(printf '%s\n' "$src" | grep -c 'current_cmd 0::0 0::1 /proc/mtk_battery_cmd/en_power_path 1 0 (')" = 0
check test "$(printf '%s\n' "$src" | grep -c '"mtk-current_cmd" "/proc/mtk_battery_cmd/current_cmd 0::0 0::1 (')" = 1
printf '%s\n' "$src" > "$W/src"
check sh -c 'grep -B1 "\"mtk-current_cmd\" \"/proc/mtk_battery_cmd" "$1" | grep -q "BLINDV\" = 1"' _ "$W/src"
check grep -q "prioritizeBattIdleMode=no.*drain_votes" "$W/src"
check grep -q 'reco_pick "$(lvl_pick "$le_enf"' "$W/src"
echo "amps-native-drain: $P passed, $F failed"
[ "$F" = 0 ]
