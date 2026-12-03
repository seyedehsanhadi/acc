#!/system/bin/sh
# Xperia XZ1 Compact (lilac, msm8998), AMPS 7.3.11: two saved controls ended "unresolved".
# usb/current_max refused AMPS's 0 (write-fail), then AICL moved it 1150000 -> 1125000 on its own; the
# restore wrote the stale 1150000 over the firmware's value three times and called the run incomplete.
# The SUPER layer wrote Sony's one-way battery/smart_charging_activation=1; the driver refuses 0 until
# a reboot.
# NO HARDWARE.
ID=t-restore-fw-moved
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
AMPS=${AMPS:-./amps.sh}
AWKF=${AWKF:-${0%/*}/../xf.awk}
[ -f "$AMPS" ] || { echo "$ID: amps not found (set AMPS=)"; exit 1; }
W=${W:-${TMPDIR:-/data/local/tmp}/t-restore-fw-moved.$$}
rm -rf "$W"; mkdir -p "$W" || exit 2
trap 'rm -rf "$W"' EXIT
tr -d '\r' < "$AMPS" > "$W/amps.sh"
for fn in restore_verify fw_moved super_safe; do eval "$(awk -v fn=$fn -f "$AWKF" "$W/amps.sh")"; done
eval "$(grep -E '^(DANGER_RE|SUPERDENY_RE|SHAPEDENY_RE|NAME_RE|EFFECT_RE)=' "$W/amps.sh")"
command -v restore_verify >/dev/null 2>&1 || { echo "$ID: could not lift restore_verify"; exit 1; }
BK=$W/bk; SNAP=$BK/snap.tsv; mkdir -p $BK
U=$W/usb_current_max
ex(){ [ -e "$1" ]; }; rd(){ cat "$1" 2>/dev/null; }; bl_has(){ return 1; }; DENY_RE='^$'
T=$(printf '\t')
setup(){ rm -f $BK/wr-accepted $BK/wr-refused; printf '%s\t1150000\n' "$U" > $SNAP; echo "$1" > $U; }
verdict(){ restore_verify >/dev/null 2>&1 && echo clean || echo "fail=$fail"; }

setup 1125000; printf '%s\t0\n' "$U" > $BK/wr-refused
[ "$(verdict)" = clean ] && ok "lilac: refused write, firmware moved it: not an unresolved restore" || no "lilac: firmware drift counted as unresolved ($(verdict))"
command -v fw_moved >/dev/null 2>&1 && fw_moved "$U" 1125000 && ok "lilac: restore leaves the firmware's value alone" || no "lilac: restore would write the stale saved value over the firmware's"

setup 0; printf '%s\t0\n' "$U" > $BK/wr-refused
[ "$(verdict)" = "fail=1" ] && ok "a refused write that still landed is unresolved" || no "partial apply hidden ($(verdict))"

setup 1125000; printf '%s\t0\n' "$U" > $BK/wr-refused; echo "$U" > $BK/wr-accepted
[ "$(verdict)" = "fail=1" ] && ok "a node AMPS did change stays unresolved when not back" || no "accepted write hidden ($(verdict))"

setup 1125000
[ "$(verdict)" = "fail=1" ] && ok "a node with no write record stays unresolved" || no "no-record drift hidden ($(verdict))"

setup 1150000; printf '%s\t0\n' "$U" > $BK/wr-refused
[ "$(verdict)" = clean ] && ok "value back at the saved one is clean" || no "clean restore reported $(verdict)"

S=/sys/class/power_supply/battery
super_safe $S/smart_charging_activation && no "SUPER may write the one-way smart_charging_activation" || ok "SUPER skips the one-way smart_charging_activation"
super_safe $S/smart_charging_interruption && ok "SUPER still may write smart_charging_interruption" || no "smart_charging_interruption lost"
super_safe $S/lrc_enable && ok "SUPER still may write lrc_enable" || no "lrc_enable lost"

grep -q 'printf .%s\\t%s\\n. "\$1" "\$2" >> "\$BK/wr-refused"' "$W/amps.sh" && ok "wr records refused writes" || no "wr does not record refused writes"
grep -q '>> "\$BK/wr-accepted"' "$W/amps.sh" && ok "wr records accepted writes" || no "wr does not record accepted writes"
sed -n '/^restore(){/,/^}/p' "$W/amps.sh" | grep -q 'fw_moved "\$p" "\$rb" && continue' && ok "restore replay skips firmware-moved nodes" || no "restore replay still writes firmware-moved nodes"
echo "$ID: $P passed, $F failed"
[ "$F" = 0 ]
