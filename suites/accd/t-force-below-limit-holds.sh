#!/system/bin/sh
# Real -f arm, config writer, hooks and sensor readers. No Android services or sysfs writes.
# Set ACC to an older acc.sh to replay the same regression against that revision.
execDir=${execDir:-/data/adb/vr25/acc}
ACC=${ACC:-$execDir/acc.sh}
P=0; F=0
W=$(mktemp -d) || exit 1
trap 'rm -f "$W"/battery/* "$W"/wireless/*; rmdir "$W"/battery "$W"/wireless; rm -f "$W"/* "$W"/.[!.]*; rmdir "$W"' EXIT
mkdir "$W/battery" "$W/wireless"
export TMPDIR=$W dataDir=$W
arm=$(awk '/^  -f\|--force\|--full\)/ { f=1; next } f && /^  ;;/ { exit } f { print }' "$ACC")
[ -n "$arm" ] || exit 1
xf() {
  awk -v fn="$1" '
    !f && $0 ~ "^[ ]*" fn "\\(\\)" { f=1; indent=$0; sub(/[^ ].*/, "", indent) }
    f { print; if ($0 == indent "}") exit }
  ' "$2"
}
for fn in _ge_pause_cap _le_resume_cap _charge_once_unplugged; do
  eval "$(xf "$fn" "$execDir/accd.sh")"
done
for fn in online present_node present; do eval "$(xf "$fn" "$execDir/batt-interface.sh")"; done
batt_cap(){ echo "$LEVEL"; }
volt_now(){ echo "$MV"; }
read_status(){ echo "$STATUS"; }
cfg_lock(){ :; }
ensure_tmpdir_links(){ :; }
print_charging_enabled_until(){ :; }
print_restart_accd(){ :; }
print_hold_until_unplug(){ :; }
shell=/system/bin/sh; [ -x "$shell" ] || shell=/bin/bash
printf '#!%s\nprintf "%%s\\n" "$1" > "$TMPDIR/launched"\n' "$shell" > "$W/accd"
chmod 755 "$W/accd"
decision() {
  if _ge_pause_cap; then echo pause
  elif _le_resume_cap; then echo resume
  else echo hysteresis; fi
}
_reexec() {
  . "$W/profile"
  printf 'profile:%s:%s\n' "${capacity[3]}" "$(decision)"
  exit
}
check() {
  if [ "$2" = "$3" ]; then P=$((P+1)); echo "  PASS  $1"
  else F=$((F+1)); echo "  FAIL  $1: expected $2, got $3"; fi
}
run() { # target, profile pause/resume, level, online, presence mode, optional -a/status
  (
    . "$execDir/default-config.txt"
    capacity[3]=$2; capacity[2]=$3; config=$W/profile
    set --; . "$execDir/write-config.sh"
  ) || return 1
  cp "$W/profile" "$W/original"
  (
    set -eu
    config=$W/profile; verbose=false
    . "$config"
    set -- -f "$1" ${7-}
    eval "$arm"
  ) >/dev/null || return 1
  [ "$(cat "$W/launched")" = "$W/.acc-f-config" ] || return 1
  (
    cd "$W" || exit 1
    mtReached=false; MV=3900; STATUS=Charging
    _onlineF=$W/online; _presentF=$W/present
    [ "$6" != missing ] || _presentF=
    # Observe a connected charger before simulating the capacity pause/input cut.
    LEVEL=50; echo 1 > "$W/online"; echo 1 > "$W/present"
    if [ "$6" = armed ]; then echo 0 > "$W/online"; echo 0 > "$W/present"; fi
    if [ "$6" = samsung ]; then
      _presentF="$_presentF wireless/present"
      echo 1 > wireless/present; echo 2 > battery/online; touch battery/batt_slate_mode
    fi
    [ "$6" != idle ] || echo 0 > "$W/present"
    . "$W/.acc-f-config"
    LEVEL=$4; STATUS=${8:-Charging}; echo "$5" > "$W/online"; echo "$6" > "$W/present"
    [ "$6" != idle ] || echo 0 > "$W/present"
    [ "$6" != unreadable ] || rm -f "$W/present"
    [ "$6" != armed ] || echo 1 > "$W/present"
    if [ "$6" = samsung ]; then echo 0 > "$W/present"; echo 1 > battery/online; fi
    . "$W/.acc-f-config"
    printf 'once:%s:%s\n' "${capacity[3]}" "$(decision)"
  )
}
check 'charge below target' once:75:resume "$(run 75 85 80 70 1 1)"
check 'request made unplugged survives until connection' once:75:resume "$(run 75 85 80 70 1 armed)"
check 'pause at target' once:75:pause "$(run 75 85 80 75 1 1)"
check 'input cut is not unplug' once:75:pause "$(run 75 85 80 75 0 1)"
check 'explicit -a also survives input cut' once:75:pause "$(run 75 85 80 75 0 1 -a)"
check 'real unplug restores profile' profile:85:resume "$(run 75 85 80 75 0 0)"
check 'missing presence sensor cannot prove unplug' once:75:pause "$(run 75 85 80 75 0 missing)"
check 'idle wireless sensor cannot prove wired unplug' once:75:pause "$(run 75 85 80 75 0 idle)"
check 'unreadable presence sensor cannot prove unplug' once:75:pause "$(run 75 85 80 75 0 unreadable)"
check 'Samsung phantom receiver does not block wired unplug' profile:85:resume "$(run 75 85 80 75 0 samsung)"
check 'maintain lower target after dip' once:75:resume "$(run 75 85 80 73 1 1)"
check 'equal target restores safely' profile:85:pause "$(run 85 85 80 85 1 1)"
check '100% restores lower profile' profile:85:pause "$(run 100 85 80 100 1 1)"
check 'firmware Full restores lower profile' profile:85:pause "$(run 100 85 80 98 1 1 '' Full)"
check 'voltage profile does not undo percent target' once:75:pause "$(run 75 4200 4050 75 0 1)"
check 'unplug restores voltage profile' profile:4200:resume "$(run 75 4200 4050 75 0 0)"
check 'unplug clears session marker' absent "$(test ! -e "$W/.acc-f-config" && echo absent)"
run 75 85 80 75 0 missing >/dev/null || exit 1
(
  set -eu
  config=$W/profile; verbose=false
  . "$config"
  set -- -f 0
  eval "$arm"
) >/dev/null || exit 1
check 'cancel clears session without plug sensor' absent "$(test ! -e "$W/.acc-f-config" && echo absent)"
check 'cancel launches persistent profile' "$W/profile" "$(cat "$W/launched")"
check 'persistent profile unchanged' same "$(cmp -s "$W/profile" "$W/original" && echo same)"
echo "t-force-below-limit-holds: $P passed, $F failed"
[ "$F" = 0 ]
