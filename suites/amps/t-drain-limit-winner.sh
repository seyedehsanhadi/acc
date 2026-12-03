#!/system/bin/sh
# moto g86 5G (nice, mt6878): qpnp upper_limit held 65% by draining 215 mA while plugged. 7.3.12 kept it
# out of RECOMMENDED, but the verdict still called it "BEST ... the battery holds flat", and a Quick scan
# took it as a proven winner and stopped testing new trusted switches (6b) and the discovery layers.
# NO HARDWARE.
ID=t-drain-limit-winner
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
AMPS=${AMPS:-./amps.sh}
AWKF=${AWKF:-${0%/*}/../xf.awk}
[ -f "$AMPS" ] || { echo "$ID: amps not found (set AMPS=)"; exit 1; }
src=$(tr -d '\r' < "$AMPS")
eval "$(printf '%s\n' "$src" | sed -n '/^lvl_pick(){/p;/^q_more(){/p')"
eval "$(printf '%s\n' "$src" | awk '/^level_enf\(\)\{/{f=1} f{print} f&&/; }$/{exit}')"
eval "$(printf '%s\n' "$src" | sed -n '/^level_flat(){/p')"
eval "$(printf '%s\n' "$src" | awk -v fn=have_clean_winner -f "$AWKF")"
VBLK=$(printf '%s\n' "$src" | awk '/^log "############ VERDICT/{f=1} f{print} f&&/^log "-----------------------/{exit}')
[ "$(printf '%s\n' "$VBLK" | wc -l)" -gt 40 ] || { echo "$ID: verdict block not found"; exit 1; }
eval "verdict(){
$VBLK
}"
log(){ printf '%s\n' "$*"; }
level_writable(){ :; }
ACTIVE=1; BLINDV=0; WARN=; CUR_FROZEN=0; MODE=quick; UNKNOWN=0; WANT_UNPLUG=0; STUCKS=; REASSERT=
ACC_IDLE1=; ACC_DRAIN1=; THROTTLE=

set_case(){ LEVELOK="$1"; LVL_DRAIN="$2"; CUT="$3"; DRAIN="$4"; BYPASS=; BYPASS_HELD=; CFG_LEVEL="${1:+/x/upper_limit -1 pcap}"; }

set_case "|qpnp upper_limit" "|qpnp upper_limit" "" ""
q_more && ok "draining limit alone: Quick keeps searching" || no "draining limit alone stops the Quick search"
have_clean_winner && no "draining limit alone counts as a clean winner" || ok "draining limit alone is not a clean winner"
v=$(verdict)
case "$v" in *"holds flat"*|*"YES (BEST)"*) no "draining limit alone headlined as BEST/holds flat";; *) ok "draining limit alone not headlined as BEST";; esac
case "$v" in *DRAIN*"qpnp upper_limit"*) ok "draining limit alone named as draining";; *) no "draining limit alone not named: $(printf '%s' "$v" | head -3)";; esac
case "$v" in *"NATIVE LIMIT: the firmware stopped"*) no "cable answer claims a clean native stop";; *) ok "cable answer does not claim a clean native stop";; esac

set_case "|qpnp upper_limit" "|qpnp upper_limit" "/sys/class/power_supply/mtk-master-charger/current_max" "mtk-current_cmd"
q_more && ok "nice: cut + draining limit, Quick keeps searching for bypass" || no "nice: Quick early-exit on the draining limit"
have_clean_winner && ok "nice: the verified cut is a clean winner" || no "nice: cut lost its clean-winner status"
v=$(verdict)
case "$v" in *"holds flat"*) no "nice: verdict says the battery holds flat";; *"YES: CUT"*) ok "nice: verdict headline is the cut";; *) no "nice: unexpected headline: $(printf '%s' "$v" | sed -n 2p)";; esac

set_case "|pixel charge_stop_level" "" "" ""
q_more && no "pixel: flat native limit no longer ends the Quick search" || ok "pixel: flat native limit still ends the Quick search"
have_clean_winner && ok "pixel: flat native limit still a clean winner" || no "pixel: flat native limit lost winner status"
v=$(verdict)
case "$v" in *"YES (BEST): native firmware level-limit"*"pixel charge_stop_level"*) ok "pixel: verdict unchanged (BEST native)";; *) no "pixel verdict changed";; esac
case "$v" in *"NATIVE LIMIT: the firmware stopped"*) ok "pixel: cable answer unchanged";; *) no "pixel cable answer changed";; esac

set_case "|a drain|b flat" "|a drain" "" ""
v=$(verdict)
case "$v" in *"YES (BEST)"*"- b flat"*) case "$v" in *"- a drain"*"PARTIAL"*|*"YES (BEST)"*"- a drain"*) no "mixed: draining limit listed as BEST";; *) ok "mixed: only the flat limit is BEST";; esac;; *) no "mixed: flat limit not BEST";; esac
q_more && no "mixed: flat limit present but Quick keeps searching" || ok "mixed: flat limit ends the Quick search"

set_case "" "" "" ""
q_more && ok "nothing found: Quick keeps searching" || no "nothing found: Quick stopped"
have_clean_winner && no "nothing found: clean winner" || ok "nothing found: no clean winner"
echo "$ID: $P passed, $F failed"
[ "$F" = 0 ]
