#!/system/bin/sh
# SM-F946B (q5q): wireless/present=1 with nothing attached. rc26-test2b trusted it whenever
# batt_slate_mode=1, so an unplug during a limit hold stayed "plugged" until the daemon restarted.
execDir=${execDir:-/data/adb/vr25/acc}
BI=$execDir/batt-interface.sh
SE=$execDir/state-export.sh
W=${TMPDIR_T:-/data/local/tmp}/phantom-$$
trap 'cd /; rm -rf "$W"' EXIT
for fn in online online_f present_f present_node present read_status; do
  body=$(sed -n "/^$fn() {/,/^}/p" "$BI")
  [ -n "$body" ] || { echo "FAIL missing $fn"; exit 2; }
  eval "$body"
done
P=0; F=0
setup(){
  rm -rf "$W"; mkdir -p "$W"; cd "$W" || exit 2
  unset _presentF _onlineF
  for d in ac usb wireless battery; do mkdir $d; echo 0 > $d/online; done
  echo 1 > battery/present; echo Discharging > battery/status; battStatus=battery/status
  [ "$1" = samsung ] && { echo 1 > battery/online; echo 0 > battery/batt_slate_mode; }
  echo "${2:-1}" > wireless/present
}
check(){ if present; then r=1; else r=0; fi
  [ "$r" = "$1" ] && { P=$((P+1)); echo "PASS $2"; } || { F=$((F+1)); echo "FAIL $2 (present=$r)"; }; }
setup samsung; check 0 'q5q unplugged: phantom wireless/present ignored'
echo 1 > battery/batt_slate_mode; check 0 'q5q unplugged during a slate hold (test2b failure)'
echo 0 > battery/batt_slate_mode; echo 1 > usb/online; echo 4 > battery/online; check 1 'q5q wired cable'
echo 1 > battery/batt_slate_mode; check 1 'q5q wired cable under slate cut'
setup samsung; echo 10 > battery/online; check 1 'Samsung on a wireless pad, input cut (online 0)'
setup other; check 1 'non-Samsung wireless/present=1 with online=0 is still trusted'
setup other 0; echo 1 > usb/online; check 1 'fuxi: no present, online fallback'
setup other 0; check 0 'plain unplugged phone'
if [ -f "$SE" ]; then
  _se_supply_nodes(){ ( cd "$W" && ls -1 */"$1" 2>/dev/null | grep -Ei '^ac/|^usb/|^wireless/' ); }
  rd(){ sed "s|/sys/class/power_supply/|$W/|g"; }
  body=$(sed -n '/^_se_plugged() {/,/^}/p' "$SE" | rd)
  [ -n "$body" ] || { echo 'FAIL missing _se_plugged'; exit 2; }
  eval "$body"
  setup samsung; [ "$(_se_plugged)" = false ] && { P=$((P+1)); echo 'PASS state-export mirrors present()'; } || { F=$((F+1)); echo 'FAIL state-export says plugged on q5q unplugged'; }
fi
echo "t-samsung-wireless-phantom: $P passed, $F failed"
[ "$F" = 0 ]
