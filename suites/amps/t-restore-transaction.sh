#!/system/bin/sh
# Execute production cleanup against fake sysfs. No hardware writes.
AMPS=${AMPS:?}
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
P=0; F=0
ok(){ P=$((P+1)); echo "PASS $*"; }
no(){ F=$((F+1)); echo "FAIL $*"; }
check(){ if "$@"; then ok "$*"; else no "$*"; fi; }
mkdir -p "$W/battery" "$W/usb" "$W/main"
BK=$W; SNAP=$W/snap; SNLIST=$W/snlist; ART=$W/art; OUT=$W/report; OUTDIR=$W
BATT=$W/battery; PSY=$W; LYR=$W/layer; RCT=$W/recent
eval "$(sed -n '/^restore_verify(){/,/^restore(){/p' "$AMPS" | sed '$d')"
eval "$(sed -n '/^restore(){/,/^trap restore EXIT/p' "$AMPS" | sed '$d' | sed '/sleep 420; defaults_native/c\  RWDOG=' | sed "s@/sys/power/wake_unlock@$W/wake@g")"
ex(){ test -f "$1"; }; rd(){ cat "$1" 2>/dev/null; }; read1(){ rd "$1"; }
pclean(){ cat; }; log(){ echo "$*" >> "$OUT"; }; sync(){ :; }; sleep(){ :; }
defaults_native(){ :; }; plugged(){ test "$RECOVER" = 1; }
recover_online(){ wr "$BATT/input_suspend" 0; }
icl_repair(){ echo repair >> "$W/events"; }
acca(){ :; }
acc_to(){ echo handoff >> "$W/events"; echo 500 > "$W/usb/current_max"; }
wr(){
  echo "$1 $2" >> "$W/writes"
  test "$1" != "${REFUSE:-}" || return 1
  echo "$2" > "$1"
  if test "${DEPEND:-0}" -gt 0 && test "$1" = "$W/b"; then echo 0 > "$W/a"; fi
  if test "${DEPEND:-0}" = 2 && test "$1" = "$W/a"; then echo 0 > "$W/b"; fi
}
stage(){
  ART_READY=1
  # Old scanner publishes before cleanup; new scanner stages until cleanup completes.
  command -v restore_publish >/dev/null 2>&1 || cp "$ART.tmp" "$ART"
}
reset_case(){
  : > "$SNAP"; : > "$OUT"; : > "$W/writes"; : > "$W/events"; : > "$SNLIST"
  rm -f "$ART" "$ART.tmp" "$BK/restore-failed.tsv"
  RESTORED=0; ART_READY=0; DID=1; ACC_WAS=0; DJS_WAS=0; WATCHDOG=; REFUSE=; DEPEND=0; RECOVER=0
  SUGGEST=; PRE_ST=Charging; aconf=verified
}
saved(){ printf '%s\t%s\n' "$1" "$2" >> "$SNAP"; echo "$3" > "$1"; }
reset_case
saved "$W/usb/current_max" 1500 1500; REFUSE=$W/usb/current_max
restore
check test ! -s "$W/writes"
check test "$fail" = 0

reset_case
saved "$W/a" 1 0; saved "$W/b" 1 0; DEPEND=1
restore
check test "$fail" = 0
check test "$(rd "$W/a")" = 1
check test "$(rd "$W/b")" = 1

reset_case
saved "$W/a" 1 0; saved "$W/b" 1 0; DEPEND=2
restore
check test "$fail" -gt 0
check grep -qF "$W/a" "$OUT"

reset_case
saved "$W/a" 1 0; rm "$W/a"
restore
check test "$fail" -gt 0

reset_case
saved "$BATT/input_suspend" 1 1; RECOVER=1
echo 'Not charging' > "$BATT/status"
restore
check test "$(rd "$BATT/input_suspend")" = 1

reset_case
saved "$W/usb/current_max" 1500 0; ACC_WAS=1
restore
check test "$(tail -1 "$W/events")" = handoff
check test "$fail" = 0
check test "$(rd "$W/usb/current_max")" = 500
before=$(wc -l < "$W/events"); restore
check test "$(wc -l < "$W/events")" = "$before"

# Test every member, native partner, aliases and distinct same-basename paths.
reset_case
saved "$W/usb/gate" 1 1; saved "$W/main/gate" 1 0; REFUSE=$W/main/gate
SUGGEST="$W/usb/gate 1 0 $W/main/gate 1 0"
printf 'schema=1\ndevice=fake\nsoc=fake\ncharging_switch=%s\nconf=verified\nalt1_switch=%s\nalt1_conf=verified\nalt2_switch=%s\nalt2_conf=verified\nok=1\n' "$SUGGEST" "$W/usb/gate 1 0" "$W/main/gate 1 0" > "$ART.tmp"
stage
restore
check grep -qx 'conf=needs-test' "$ART"
check grep -qx 'alt1_conf=verified' "$ART"
check grep -qx 'alt2_conf=needs-test' "$ART"
check test "$aconf" = needs-test
check test "$(tail -1 "$ART")" = ok=1

reset_case
saved "$W/charge_stop_level" 80 80; saved "$W/charge_start_level" 70 99
REFUSE=$W/charge_start_level; SUGGEST="$W/charge_stop_level 100 pcap"
printf 'schema=1\ndevice=fake\nsoc=fake\ncharging_switch=%s\nconf=verified\nok=1\n' "$SUGGEST" > "$ART.tmp"
stage
restore
check grep -qx 'conf=needs-test' "$ART"

reset_case
saved "$W/usb/gate" 1 0; REFUSE=$W/usb/gate
ln -sf "$W/usb/gate" "$W/gate-alias"
SUGGEST="$W/gate-alias 1 0"
printf 'schema=1\ndevice=fake\nsoc=fake\ncharging_switch=%s\nconf=verified\nok=1\n' "$SUGGEST" > "$ART.tmp"
stage
restore
check grep -qx 'conf=needs-test' "$ART"
# Evidence storage failure cannot leave a verified result.
reset_case
saved "$W/a" 1 0; REFUSE=$W/a; SUGGEST="$W/a 1 0"
mkdir "$BK/restore-failed.tsv"
printf 'schema=1\ndevice=fake\nsoc=fake\ncharging_switch=%s\nconf=verified\nok=1\n' "$SUGGEST" > "$ART.tmp"
stage
restore
check grep -qx 'conf=needs-test' "$ART"
rmdir "$BK/restore-failed.tsv"

# An old staged result is not this invocation's evidence.
reset_case
printf 'schema=1\ncharging_switch=stale 1 0\nconf=verified\nok=1\n' > "$ART.tmp"
DID=0
restore
check test ! -e "$ART"

reset_case
DID=0; ACC_WAS=1
restore
check test "$(tail -1 "$W/events")" = handoff

reset_case
saved "$W/a" 1 0; REFUSE=$W/a
SUGGEST="$W/a 1 0"
rm "$SNAP"
printf 'schema=1\ndevice=fake\nsoc=fake\ncharging_switch=%s\nconf=verified\nok=1\n' "$SUGGEST" > "$ART.tmp"
stage
restore
check test "$fail" -gt 0
check grep -qx 'conf=needs-test' "$ART"

reset_case
ART_READY=1; aconf=verified
restore
check test "$aconf" = needs-test
check test ! -e "$ART"

# Real daemon-state setup: installed-but-stopped must not become running.
setup_block=$(sed -n '/^ACC_WAS=0; ACC_BIN=/,/^for _dc in /p' "$AMPS" | sed '$d')
acc_to(){
  case "$2" in
    --version) echo test-version;;
    --state) echo '{}';;
    -D) [ "$#" -gt 2 ] || return "$RUN_STATE";;
  esac
  return 0
}
for RUN_STATE in 0 9; do
  state=$(eval "$setup_block"; echo "$ACC_WAS")
  if [ "$RUN_STATE" = 0 ]; then check test "$state" = 1
  else check test "$state" = 0; fi
done
RUN_STATE=124
if (eval "$setup_block"); then no 'unknown daemon state allowed scan'
else ok 'unknown daemon state stops before control probes'; fi

echo "restore-transaction: $P passed, $F failed"
test "$F" = 0
