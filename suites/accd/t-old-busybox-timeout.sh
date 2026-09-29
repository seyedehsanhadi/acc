#!/system/bin/sh
# SM-G935V (SuperSU, busybox from /system/xbin): `timeout 10 flock -x 0` printed
# "timeout: can't execute '10'" and `acc -s` saved nothing. Old busybox wants `timeout -t SECS`.
# BB=<busybox binary> selects the applet set under test; run once with an old one and once modern.
execDir=${execDir:-/data/adb/vr25/acc}
BB=${BB:-/data/adb/magisk/busybox}
[ -x "$BB" ] || { echo "SKIP no busybox at $BB"; exit 0; }
W=${TMPDIR_T:-/data/local/tmp}/oldbb-$$
D=$W/bb
trap 'cd /; rm -rf "$W"' EXIT
mkdir -p "$D" || exit 2
"$BB" --install -s "$D" 2>/dev/null
[ -x "$D/ls" ] || { echo "FAIL applets not installed"; exit 2; }
sed "s|^busybox_dir=.*|busybox_dir=$D|; s|^bin_dir=.*|bin_dir=$W/nobin|" "$execDir/setup-busybox.sh" > "$W/sb.sh"
( . "$W/sb.sh" ) || { echo "FAIL setup-busybox aborted"; exit 2; }
P=0; F=0
ok(){ P=$((P+1)); echo "PASS $*"; }
no(){ F=$((F+1)); echo "FAIL $*"; }
T=$D/timeout
$T 1 true && ok 'timeout SECS PROG runs PROG' || no 'timeout SECS PROG does not run PROG'
s=$(date +%s); $T 1 sleep 5; rc=$?; e=$(( $(date +%s) - s ))
[ "$rc" != 0 ] && [ "$e" -ge 1 ] && [ "$e" -le 3 ] && ok "timeout fires (rc=$rc after ${e}s)" || no "timeout did not fire (rc=$rc after ${e}s)"
s=$(date +%s); $T -k 3 1 sleep 5; rc=$?; e=$(( $(date +%s) - s ))
[ "$rc" != 0 ] && [ "$e" -ge 1 ] && [ "$e" -le 4 ] && ok "-k form accepted (rc=$rc after ${e}s)" || no "-k form broken (rc=$rc after ${e}s)"
s=$(date +%s); $T -s KILL 1 sleep 5; rc=$?; e=$(( $(date +%s) - s ))
[ "$rc" != 0 ] && [ "$e" -ge 1 ] && [ "$e" -le 3 ] && ok "-s SIG form accepted (rc=$rc)" || no "-s SIG form broken (rc=$rc)"
export PATH=$D:$PATH
eval "$(sed -n '/^cfg_lock() {/,/^}/p' "$execDir/cfg-guard.sh")"
: > "$W/cfg"
( cfg_lock "$W/cfg" ) 2>"$W/err" && ok 'cfg_lock takes a free lock' || no "cfg_lock failed: $(cat "$W/err")"
( exec 0>>"$W/cfg.lock"; flock -x 0; sleep 14 ) & h=$!
sleep 1
s=$(date +%s); ( cfg_lock "$W/cfg" ) 2>/dev/null; rc=$?; e=$(( $(date +%s) - s ))
kill $h 2>/dev/null; wait $h 2>/dev/null
[ "$rc" != 0 ] && [ "$e" -ge 8 ] && ok "cfg_lock waits then refuses a held lock (${e}s)" || no "cfg_lock on a held lock rc=$rc after ${e}s"
echo "t-old-busybox-timeout ($("$BB" 2>&1 | head -1 | cut -d' ' -f2)): $P passed, $F failed"
[ "$F" = 0 ]
