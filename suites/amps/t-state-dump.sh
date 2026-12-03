#!/system/bin/sh
# duchamp (mt6897) Deep scan: state_dump forked ~11 tools per node, ~125s per dump, so LAYER 6e
# ran past the watchdog and the verified switches were never reported.
execDir=${execDir:-/data/adb/vr25/acc}
AMPS=${AMPS:-$execDir/amps.sh}
AWKF=${AWKF:-${0%/*}/../xf.awk}
W=${W:-${TMPDIR:-/data/local/tmp}/state-dump-$$}
rm -rf "$W"; mkdir -p "$W/psy/battery" "$W/psy/usb" "$W/bin"
trap 'rm -rf "$W"' EXIT
P=0; F=0
check(){ if "$@"; then P=$((P+1)); echo "PASS $*"; else F=$((F+1)); echo "FAIL $*"; fi; }
tr -d '\r' < "$AMPS" > "$W/amps"
eval "$(awk -v fn=state_dump -f "$AWKF" "$W/amps")"
eval "$(grep '^over_by()' "$W/amps")"
command -v over_by >/dev/null 2>&1 || echo "FAIL over_by missing"
eval "$(grep -E '^(DANGER_RE|DIFF_DENY)=' "$W/amps")"
DENY_RE="$DANGER_RE"; HAVE_TO=0; TO=5; DDIRS_ALL="$W/psy $W/none"
ex(){ [ -e "$1" ]; }; rd1(){ cat "$1" 2>/dev/null; }; pclean(){ LC_ALL=C tr -dc ' -~'; }
now(){ echo "${NOW:-100}"; }; san(){ echo "$1"; }
B=$W/psy/battery
echo 1 > $B/input_suspend
printf 'a|b\tc\r\n' > $B/odd
printf 'first\nsecond\n' > $B/multi
printf '0123456789012345678901234567890123456789XYZ\n' > $B/long
: > $B/empty
printf 'x\001y\n' > $B/ctrl
echo 1 > $B/ship_mode
echo 50 > $B/capacity_level
echo 0 > $W/psy/usb/input_suspend
for i in 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16 17 18 19 20; do echo $i > $B/n$i; done
state_dump "$W/out"
g(){ grep -qxF "$1" "$W/out"; }
check g "$B/input_suspend|1"
check g "$B/odd|a_b_c"
check g "$B/multi|first"
check g "$B/long|0123456789012345678901234567890123456789"
check g "$B/empty|"
check g "$B/ctrl|xy"
check g "$W/psy/usb/input_suspend|0"
check g "$B/n20|20"
check test "$(grep -c 'ship_mode\|capacity_level' "$W/out")" = 0
check test "$(wc -l < "$W/out" | tr -d ' ')" = 27
sort -u "$W/out" | cmp -s - "$W/out"; check test $? = 0
for t in sed tr cut grep; do printf '#!/bin/sh\necho x >> "%s/calls"\nexec %s "$@"\n' "$W" "$(command -v $t)" > "$W/bin/$t"; chmod +x "$W/bin/$t"; done
: > "$W/calls"; PATH="$W/bin:$PATH" state_dump "$W/out2"
check test "$(wc -l < "$W/calls" | tr -d ' ')" -le 8
check cmp -s "$W/out" "$W/out2"
START=100; MAXSEC=1800
NOW=1600; check over_by 300
NOW=1400; over_by 300; check test $? = 1
NOW=0; over_by 300; check test $? = 1
gate='ex "$TEACH_P" && ! over_by "$(( 2 * ${SD_SECS:-0} + _l6e_budget + 60 ))" && gate'
check grep -qF "$gate" "$W/amps"
wd='lim=$(( (MAXSEC + 300) / 5 ))'
check grep -qF "$wd" "$W/amps"
echo 1000 > "$W/clk"; now(){ _c=$(cat "$W/clk"); echo $((_c + 50)) > "$W/clk"; echo "$_c"; }
SD_SECS=; state_dump "$W/out3"; check test "$SD_SECS" = 50
now(){ echo 0; }; SD_SECS=7; state_dump "$W/out4"; check test "$SD_SECS" = 7
echo "amps-state-dump: $P passed, $F failed"
[ "$F" = 0 ]
