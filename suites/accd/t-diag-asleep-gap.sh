#!/system/bin/sh
# FIELD REPORT (coral, rc26-test27, 2026-10-07): 11 h plugged at a native hold, screen off. The diag said "18min with NO flight record WHILE PLUGGED -- the loop was not running"; the phone was in kernel suspend (dmesg clock 1773 s against 38796 s of uptime). Field 16 is CLOCK_MONOTONIC seconds, which stops in suspend, so a plugged gap is judged by how long the CPU was awake.

ID=t-diag-asleep-gap
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }

D=${0%/*}/../../install
[ -f "$D/diag-collect.sh" ] || D=${execDir:-/data/adb/vr25/acc}
DC=$D/diag-collect.sh
[ -f "$DC" ] || { no "diag-collect.sh not found"; fin; }
prog=$(sed -n '/awk -F, -v T="$_cfgT"/,/^      }'"'"'/p' "$DC" | sed '1d;$d'; echo '}')
[ -n "$prog" ] || { no "could not extract the flight verdict awk"; fin; }
T=${TMPDIR:-/data/local/tmp}/$ID.$$; mkdir -p "$T"
run(){ awk -F, -v T="45 50 40 55" -v C="5 101 63 67 false" -v CM=0 -v FL="$1" "$prog" "$1"; }
L(){ echo "$1,66,-1250,Discharging,1,1,false,loop,8930000,2200000,USB_PD,207,67,50,55${2:+,$2}"; }

{ L 1000 500; L 1030 530; L 2110 548; L 3190 566; L 3220 596; } > "$T/asleep.log"
out=$(run "$T/asleep.log")
printf '%s' "$out" | grep -q 'the loop was not running' \
  && no "coral: a plugged phone asleep in suspend is reported as a hung loop: $out" \
  || ok "coral: 18 min plugged gaps with 18 s of CPU awake time are not called a hang"
printf '%s' "$out" | grep -q 'sleep    : 2 plugged gaps (longest 18min' \
  && ok "the sleep is named, with the gap count and the longest gap" \
  || no "sleep not reported: $out"

{ L 1000 500; L 1030 530; L 2110 1610; L 2140 1640; } > "$T/hung.log"
run "$T/hung.log" | grep -q '18min with NO flight record WHILE PLUGGED while the CPU was awake for 18min' \
  && ok "a gap the CPU was awake for is still reported as a stalled loop" \
  || no "real stall not reported: $(run "$T/hung.log")"

{ L 1000; L 1030; L 2110; L 2140; } > "$T/legacy.log"
out=$(run "$T/legacy.log")
printf '%s' "$out" | grep -q 'the loop was not running' \
  && no "a 15-field line, which cannot tell sleep from a stall, is called a hang: $out" \
  || { printf '%s' "$out" | grep -q 'without field 16 .* not judged' \
         && ok "lines without field 16 say the gap cannot be judged" \
         || no "legacy gap not mentioned: $out"; }

{ L 1000 500; L 1030 530; L 2110 20; L 2140 50; } > "$T/reboot.log"
run "$T/reboot.log" | grep -q 'the loop was not running' \
  && no "a monotonic clock that went backwards (reboot) was read as a stall" \
  || ok "a monotonic reset across a reboot is not read as awake time"

rm -rf "$T"
fin
